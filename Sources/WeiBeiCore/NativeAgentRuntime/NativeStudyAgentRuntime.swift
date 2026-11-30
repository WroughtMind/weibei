import Foundation

public actor NativeStudyAgentRuntime: StudyAgentRuntime {
    public var model: String
    public var providerID: String?
    public var adapter: NativeLLMAdapter
    public var contextWindow: Int?
    public var hostToolHandler: StudyAgentHostToolHandler?
    public var liveStores: NativeLiveStores
    public var ledgerRoot: URL
    public var systemPromptText: String
    public var mode: NativeAgentMode
    public var delegateDepth: Int
    public var sessionTitleHandler: StudyAgentSessionTitleHandler?

    private let registry = NativeToolRegistry()
    private let loop = NativeAgentLoop()
    private var didRegisterTools = false
    private var sessionLedger: NativeAgentLedger?

    public init(
        model: String,
        adapter: NativeLLMAdapter,
        providerID: String? = nil,
        contextWindow: Int? = nil,
        ledgerRoot: URL,
        systemPromptText: String,
        hostToolHandler: StudyAgentHostToolHandler? = nil,
        liveStores: NativeLiveStores = .empty,
        mode: NativeAgentMode = .assistant,
        delegateDepth: Int = 0,
        sessionTitleHandler: StudyAgentSessionTitleHandler? = nil,
        sessionLedger: NativeAgentLedger? = nil
    ) {
        self.model = model
        self.adapter = adapter
        self.providerID = providerID
        self.contextWindow = contextWindow
        self.ledgerRoot = ledgerRoot
        self.systemPromptText = systemPromptText
        self.hostToolHandler = hostToolHandler
        self.liveStores = liveStores
        self.mode = mode
        self.delegateDepth = delegateDepth
        self.sessionTitleHandler = sessionTitleHandler
        self.sessionLedger = sessionLedger
    }

    public func respond(
        to request: StudyAgentRequest,
        progress: StudyAgentProgressHandler?
    ) async throws -> StudyAgentReply {
        try await ensureTools()
        let sessionID = request.projectScope.chatID.isEmpty
            ? request.id.uuidString.lowercased()
            : request.projectScope.chatID.lowercased()
        let ledgerURL = ledgerRoot
            .appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("ledger.jsonl")
        let ledger: NativeAgentLedger
        if let existing = sessionLedger, existing.fileURL == ledgerURL {
            ledger = existing
        } else {
            ledger = try NativeAgentLedger(fileURL: ledgerURL, allowsPersistenceFailure: true)
            sessionLedger = ledger
        }
        try await ledger.synthesizeCloserIfNeeded()
        let scope = NativeToolScope.session(request.id.uuidString)
        if liveStores.documentsRoot == nil {
            await registry.hide("create_document", scope: scope)
        }
        if delegateDepth >= NativeSubagentRunner.maximumDepth {
            await registry.hide("delegate", scope: scope)
        }
        let webSearchAvailable = providerID
            .flatMap(AgentProviderID.init(rawValue:))
            .map { NativeProviderRouting.route($0).webSearch != .none }
        var prompt = NativePromptAssembler.webiSystemPrompt(
            bundledText: systemPromptText,
            skillCatalog: liveStores.skillRegistry.catalogSummary(),
            webSearchAvailable: webSearchAvailable
        )
        if await ledger.historyWasUnavailable {
            prompt += "\n\n本次运行未能读取以往模型历史。请依据当前问题、已提供上下文及实际可用工具完成任务，不要假设缺失的对话内容。"
        }
        let meteredAdapter = self.meteredAdapter(requestID: request.id, ledgerURL: ledgerURL)
        var stores = liveStores
        if stores.startSubagent == nil {
            let adapter = self.adapter
            let model = self.model
            let providerID = self.providerID
            let contextWindow = self.contextWindow
            let systemPromptText = self.systemPromptText
            let ledgerRoot = self.ledgerRoot
            let hostToolHandler = self.hostToolHandler
            let depth = delegateDepth
            let baseStores = liveStores
            let reasoningEffort = request.reasoningEffort
            stores.startSubagent = { request in
                var next = request
                next.depth = max(request.depth, depth + 1)
                return await NativeSubagentRunner.start(
                    next,
                    adapter: adapter,
                    model: model,
                    providerID: providerID,
                    contextWindow: contextWindow,
                    systemPrompt: systemPromptText,
                    ledgerRoot: ledgerRoot,
                    hostToolHandler: hostToolHandler,
                    liveStores: baseStores,
                    reasoningEffort: reasoningEffort
                )
            }
        }
        await loop.reset()
        let result = try await loop.run(
            request: request,
            ledger: ledger,
            registry: registry,
            adapter: meteredAdapter,
            model: model,
            providerID: providerID,
            contextWindow: contextWindow,
            hostToolHandler: hostToolHandler,
            systemPrompt: prompt,
            liveStores: stores,
            mode: mode,
            progress: progress
        )
        await scheduleSessionTitleIfNeeded(
            question: request.question,
            answer: result.text,
            ledger: ledger,
            adapter: meteredAdapter
        )
        return StudyAgentReply(
            text: result.text,
            contentBlocks: result.contentBlocks,
            sources: result.sources,
            appliedMemoryUpdate: result.appliedMemoryUpdate,
            appliedProfileUpdate: result.appliedProfileUpdate,
            loadedSkills: result.loadedSkills,
            readItemIDs: result.readItemIDs,
            toolTrace: result.toolTrace
        )
    }

    public func cancel() async {
        await loop.cancel()
    }

    public func reset() async {
        await loop.reset()
    }

    public func currentSessionLedger() -> NativeAgentLedger? { sessionLedger }

    public func predictNextUserMessage(
        in messages: [AgentMessage], requestID: UUID, reasoningEffort: String?
    ) async -> String? {
        guard let ledgerURL = sessionLedger?.fileURL else { return nil }
        return await NativeComposerPrediction.generate(
            from: messages,
            model: model,
            adapter: meteredAdapter(requestID: requestID, ledgerURL: ledgerURL),
            contextWindow: contextWindow ?? adapter.contextWindow,
            reasoningEffort: reasoningEffort
        )
    }

    private func meteredAdapter(requestID: UUID, ledgerURL: URL) -> NativeMeteredLLMAdapter {
        NativeMeteredLLMAdapter(
            base: adapter, providerID: providerID, requestID: requestID,
            usageURL: ledgerURL.deletingLastPathComponent().appendingPathComponent("usage.jsonl"),
            contextWindow: contextWindow ?? adapter.contextWindow
        )
    }

    private func scheduleSessionTitleIfNeeded(
        question: String,
        answer: String,
        ledger: NativeAgentLedger,
        adapter: NativeLLMAdapter
    ) async {
        guard mode == .assistant, let handler = sessionTitleHandler else { return }
        let completedTurnCount = (await ledger.allEvents()).filter {
            $0.type == .turnEnd && $0.finishReason == .completed
        }.count
        guard NativeSessionTitle.shouldPropose(completedTurnCount: completedTurnCount) else { return }
        let trimmedAnswer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAnswer.isEmpty else { return }
        let model = self.model
        Task.detached(priority: .utility) {
            guard let title = await NativeSessionTitle.generate(
                adapter: adapter,
                model: model,
                question: question,
                answer: trimmedAnswer
            ) else { return }
            await handler(title)
        }
    }

    private func ensureTools() async throws {
        guard !didRegisterTools else { return }
        let skillRoot = try AgentResources.bundled().skillsURL
        var stores = liveStores
        if stores.skillRegistry.packs.isEmpty {
            stores.skillRegistry = try NativeSkillRegistry.load(from: skillRoot)
            liveStores = stores
        }
        await NativeBuiltinTools.registerAll(into: registry, skillRoot: skillRoot)
        didRegisterTools = true
    }

}
