import Foundation

public actor NativeStudyAgentRuntime: StudyAgentRuntime {
    public var model, systemPromptText: String
    public var providerID: String?
    public var adapter: NativeLLMAdapter
    public var contextWindow: Int?
    public var hostToolHandler: StudyAgentHostToolHandler?
    public var liveStores: NativeLiveStores
    public var ledgerRoot: URL
    public var mode: NativeAgentMode
    public var delegateDepth: Int
    public var sessionTitleHandler: StudyAgentSessionTitleHandler?

    private let registry = NativeToolRegistry(), loop = NativeAgentLoop()
    private var didRegisterTools = false, sessionLedger: NativeAgentLedger?

    public init(
        model: String, adapter: NativeLLMAdapter, providerID: String? = nil, contextWindow: Int? = nil, ledgerRoot: URL, systemPromptText: String,
        hostToolHandler: StudyAgentHostToolHandler? = nil, liveStores: NativeLiveStores = .empty, mode: NativeAgentMode = .assistant,
        delegateDepth: Int = 0, sessionTitleHandler: StudyAgentSessionTitleHandler? = nil, sessionLedger: NativeAgentLedger? = nil
    ) {
        (self.model, self.adapter, self.providerID, self.contextWindow, self.ledgerRoot, self.systemPromptText) = (model, adapter, providerID, contextWindow, ledgerRoot, systemPromptText)
        (self.hostToolHandler, self.liveStores, self.mode, self.delegateDepth, self.sessionTitleHandler, self.sessionLedger) = (hostToolHandler, liveStores, mode, delegateDepth, sessionTitleHandler, sessionLedger)
    }

    public func respond(to request: StudyAgentRequest, progress: StudyAgentProgressHandler?) async throws -> StudyAgentReply {
        if !didRegisterTools {
            let skillRoot = try AgentResources.bundled().skillsURL
            if liveStores.skillRegistry.packs.isEmpty { liveStores.skillRegistry = try NativeSkillRegistry.load(from: skillRoot) }
            await NativeBuiltinTools.registerAll(into: registry, skillRoot: skillRoot)
            didRegisterTools = true
        }
        let sessionID = (request.projectScope.chatID.isEmpty ? request.id.uuidString : request.projectScope.chatID).lowercased()
        let ledgerURL = ledgerRoot.appendingPathComponent(sessionID, isDirectory: true).appendingPathComponent("ledger.jsonl")
        let ledger: NativeAgentLedger
        if let existing = sessionLedger, existing.fileURL == ledgerURL { ledger = existing } else {
            ledger = try NativeAgentLedger(fileURL: ledgerURL, allowsPersistenceFailure: true)
            sessionLedger = ledger
        }
        try await ledger.synthesizeCloserIfNeeded()
        let scope = NativeToolScope.session(request.id.uuidString)
        if liveStores.documentsRoot == nil { await registry.hide("create_document", scope: scope) }
        if delegateDepth >= NativeSubagentRunner.maximumDepth { await registry.hide("delegate", scope: scope) }

        let webSearch = providerID.flatMap(AgentProviderID.init(rawValue:)).map { NativeProviderRouting.route($0).webSearch != .none }
        var prompt = NativePromptAssembler.webiSystemPrompt(bundledText: systemPromptText, skillCatalog: liveStores.skillRegistry.catalogSummary(), webSearchAvailable: webSearch)
        if await ledger.historyWasUnavailable { prompt += "\n\n本次运行未能读取以往模型历史。请依据当前问题、已提供上下文及实际可用工具完成任务，不要假设缺失的对话内容。" }
        let metered = meteredAdapter(requestID: request.id, ledgerURL: ledgerURL)
        var stores = liveStores
        if stores.startSubagent == nil {
            let cfg = (adapter, model, providerID, contextWindow, systemPromptText, ledgerRoot, hostToolHandler, delegateDepth, liveStores, request.reasoningEffort)
            stores.startSubagent = { sub in
                var next = sub
                next.depth = max(sub.depth, cfg.7 + 1)
                return await NativeSubagentRunner.start(next, adapter: cfg.0, model: cfg.1, providerID: cfg.2, contextWindow: cfg.3, systemPrompt: cfg.4, ledgerRoot: cfg.5, hostToolHandler: cfg.6, liveStores: cfg.8, reasoningEffort: cfg.9)
            }
        }
        await loop.reset()
        let r = try await loop.run(request: request, ledger: ledger, registry: registry, adapter: metered, model: model, providerID: providerID, contextWindow: contextWindow, hostToolHandler: hostToolHandler, systemPrompt: prompt, liveStores: stores, mode: mode, progress: progress)
        if mode == .assistant, let handler = sessionTitleHandler {
            let completed = (await ledger.allEvents()).filter { $0.type == .turnEnd && $0.finishReason == .completed }.count
            let trimmed = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if NativeSessionTitle.shouldPropose(completedTurnCount: completed), !trimmed.isEmpty {
                let model = self.model
                Task.detached(priority: .utility) { if let title = await NativeSessionTitle.generate(adapter: metered, model: model, question: request.question, answer: trimmed) { await handler(title) } }
            }
        }
        return StudyAgentReply(text: r.text, contentBlocks: r.contentBlocks, sources: r.sources, appliedMemoryUpdate: r.appliedMemoryUpdate, appliedProfileUpdate: r.appliedProfileUpdate, loadedSkills: r.loadedSkills, readItemIDs: r.readItemIDs, toolTrace: r.toolTrace)
    }

    public func cancel() async { await loop.cancel() }
    public func reset() async { await loop.reset() }
    public func currentSessionLedger() -> NativeAgentLedger? { sessionLedger }

    public func predictNextUserMessage(in messages: [AgentMessage], requestID: UUID, reasoningEffort: String?) async -> String? {
        guard let ledgerURL = sessionLedger?.fileURL else { return nil }
        return await NativeComposerPrediction.generate(from: messages, model: model, adapter: meteredAdapter(requestID: requestID, ledgerURL: ledgerURL), contextWindow: contextWindow ?? adapter.contextWindow, reasoningEffort: reasoningEffort)
    }

    private func meteredAdapter(requestID: UUID, ledgerURL: URL) -> NativeMeteredLLMAdapter {
        .init(base: adapter, providerID: providerID, requestID: requestID, usageURL: ledgerURL.deletingLastPathComponent().appendingPathComponent("usage.jsonl"), contextWindow: contextWindow ?? adapter.contextWindow)
    }
}
