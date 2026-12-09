import Foundation

public actor NativeAgentLoop {
    private static let stateWriteTools: Set<String> = ["weibei_note_proposal", "weibei_relation_proposal", "weibei_update_learning_memory", "weibei_course_profile_update"]
    private static let replayFamilies: Set<String> = ["openai-responses", "openai-codex-responses"]
    private var cancelled = false
    public init() {}
    public func cancel() { cancelled = true }
    public func reset() { cancelled = false }

    public func run(
        request: StudyAgentRequest, ledger: NativeAgentLedger, registry: NativeToolRegistry, adapter: NativeLLMAdapter,
        model: String, providerID: String? = nil, contextWindow: Int? = nil, hostToolHandler: StudyAgentHostToolHandler?,
        systemPrompt: String, environment: NativeSessionEnvironment = NativeSessionEnvironment(),
        liveStores: NativeLiveStores = .empty, mode: NativeAgentMode = .assistant, progress: StudyAgentProgressHandler?
    ) async throws -> NativeLoopResult {
        await progress?(.preparing)
        let existing = await ledger.allEvents(), envText = environment.modelMessage.content
        if existing.last(where: { $0.type == .environmentContext })?.text != envText { try await ledger.log(.environmentContext, text: envText) }
        let turn = (existing.compactMap(\.turn).max() ?? 0) + 1, aliasScope = NativeStateAliases.scopeKey(for: request)
        let persistedAliases = existing.reversed().first { $0.stateAliasScope == aliasScope && $0.stateAliases != nil }?.stateAliases ?? [:]
        var aliases = NativeStateAliases(request: request, persisted: persistedAliases, reservedAliases: Set(existing.compactMap(\.stateAliases).flatMap(\.values)))
        try await ledger.log(.turnStart, turn: turn, stateAliasScope: aliasScope, stateAliases: aliases.persistedSnapshot)

        let previousEvents = request.reusingLastUserMessage ? await ledger.allEvents() : []
        let originalUser = previousEvents.last { $0.type == .userMessage }.flatMap { $0.text == request.question ? $0 : nil }
        var state = TurnState(sources: request.knownSources), sourceIndex = 0
        for ev in previousEvents where ev.type == .toolResult && ev.seq > (originalUser?.seq ?? Int.max) { NativeAgentSources.fromToolText(ev.text ?? "", aliases: aliases).forEach { state.addSource($0) } }
        let selections = request.selectionSources.filter { !$0.excerpt.isEmpty }.map { s -> AgentReplySource in
            sourceIndex += 1
            return NativeAgentSources.label(s, turn: originalUser?.turn ?? turn, index: sourceIndex)
        }
        selections.forEach { state.addSource($0) }

        let referenceContext = try NativePromptAssembler.turnContext(for: request, selections: selections, aliases: aliases)
        let turnContext = referenceContext + "\n\n用户问题：\n" + request.question, userMessageEvent: NativeSessionEvent
        if let original = originalUser {
            try await ledger.replaceLastAnswer(question: request.question)
            userMessageEvent = original
        } else {
            if !referenceContext.isEmpty { try await ledger.log(.turnContext, turn: turn, text: referenceContext) }
            userMessageEvent = try await ledger.log(.userMessage, turn: turn, text: request.question)
        }

        var assetIDs = Dictionary(uniqueKeysWithValues: request.courseContext.items.map { ($0.id, $0.id) })
        for note in request.projectScope.items where note.role == "note" { if let a = aliases.noteAlias(for: note.itemID) { assetIDs[a] = note.itemID } }
        var context = NativeToolExecutionContext(request: request, mode: mode, hostToolHandler: hostToolHandler, persistentAssetIDsByContextID: assetIDs, liveStores: liveStores)
        (context.request.knownSources, context.stateAliases) = (state.sources, aliases)
        let scope = NativeToolScope.session(request.id.uuidString), tools = await registry.resolved(scope: scope)
        let completedWrites: [NativeSessionEvent] = request.reusingLastUserMessage ? (await ledger.allEvents()).filter { ev in
            guard ev.type == .toolResult, ev.seq > userMessageEvent.seq, !ev.isError, let name = ev.toolName, Self.stateWriteTools.contains(name),
                  let text = ev.text, let r = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let s = r["status"] as? String else { return false }
            return s == "saved" || s == "unchanged"
        } : []

        var pendingUnstarted: [NativeToolCall] = [], effectiveSystemPrompt = systemPrompt, webSearchDisabled = false, extractedHistorySources = false
        let promptCacheKey = (request.projectScope.chatID.isEmpty ? request.id.uuidString : request.projectScope.chatID).lowercased()
        let hasCourseMapTool = tools.contains { $0.name == "weibei_course_map" }, effectiveContextWindow = contextWindow ?? adapter.contextWindow

        do {
            var step = 0
            while true {
                step += 1
                try checkCancelled()
                let projection = aliases.projectedHistory(await ledger.deriveProjection())
                if !extractedHistorySources {
                    extractedHistorySources = true
                    for m in projection.messages where m.role == .tool && m.content.first == "{" { NativeAgentSources.fromToolText(m.content, aliases: aliases).forEach { state.addSource($0) } }
                }
                let messages = [NativeModelMessage(role: .system, content: effectiveSystemPrompt)] + (projection.environmentMessage.map { [$0] } ?? []) + projection.messages
                assert(messages.suffix(projection.messages.count).elementsEqual(projection.messages) { $0.role == $1.role && $0.content == $1.content && $0.images == $1.images }, "model-visible ⟺ logged failed")
                var llmRequest = NativeLLMRequest(model: model, messages: messages, tools: tools, reasoningEffort: request.reasoningEffort, enableNativeWebSearch: !webSearchDisabled && hasCourseMapTool, promptCacheKey: promptCacheKey)
                if let window = effectiveContextWindow, let c = try await prepareCompaction(rethrowError: nil, operation: {
                    try await NativeContextCompaction.prepareCandidate(request: llmRequest, projection: projection, adapter: adapter, contextWindow: window, turnContext: (userMessageEvent.seq, turnContext))
                }) { try await applyCompaction(c, ledger: ledger, request: &llmRequest, context: &context) }
                try await ledger.log(.stepStart, turn: turn, step: step)

                var assembler = NativeToolCallAssembler(), finish: NativeFinishReason?, replayState: Data?, stepText = "", stepUsage: NativeTokenUsage?
                var reportedSearch = false, receivedChunk = false, recoveredOverflow = false, sourceOnlyURLs: [String] = []
                let hasNonBracketSource = state.sources.contains { !$0.label.isEmpty && !$0.label.contains("]") }

                streamAttempt: while true {
                    do {
                        try checkCancelled()
                        for i in llmRequest.messages.indices where llmRequest.messages[i].replay.map({ $0.provider != providerID || $0.family != adapter.family }) == true { llmRequest.messages[i].replay = nil }
                        for try await chunk in adapter.stream(llmRequest) {
                            try checkCancelled()
                            receivedChunk = true
                            assembler.apply(chunk)
                            let logged: NativeStreamChunk = if case let .finish(reason, _) = chunk { .finish(reason: reason, replayState: nil) } else { chunk }
                            try await ledger.log(.assistantChunk, turn: turn, step: step, chunk: logged)
                            switch chunk {
                            case let .textDelta(_, text):
                                stepText += text
                                state.appendText(text, hasNonBracketSource: hasNonBracketSource)
                                await progress?(.text(state.collectedText, state.contentBlocks, state.usedSources))
                            case var .serverToolActivity(activity):
                                reportedSearch = true
                                (activity.id, activity.textOffset) = ("\(step):server:\(activity.id)", state.collectedText.count)
                                await progress?(.toolActivity(activity))
                            case let .webSearchSource(url):
                                if !reportedSearch && !sourceOnlyURLs.contains(url) {
                                    sourceOnlyURLs.append(url)
                                    await progress?(.toolActivity(.init(id: "\(step):server:sources", name: "$web_search_sources", state: .completed, sourceURLs: sourceOnlyURLs, textOffset: state.collectedText.count)))
                                }
                                if !context.currentRunSourceURLs.contains(url) { context.currentRunSourceURLs.append(url) }
                            case let .toolCallDelta(_, _, name, _): if let name { await progress?(.usingTool(name, nil)) }
                            case let .usage(usage): stepUsage = stepUsage?.merging(usage) ?? usage
                            case let .finish(reason, replay): (finish, replayState) = (reason, replay)
                            default: break
                            }
                        }
                        break streamAttempt
                    } catch let failure as NativeLLMFailure where failure.code == "web_search_unsupported" && failure.status == 400 && !failure.isContextOverflow && llmRequest.enableNativeWebSearch && !receivedChunk {
                        try checkCancelled()
                        webSearchDisabled = true
                        effectiveSystemPrompt = systemPrompt.replacingOccurrences(of: NativePromptAssembler.webSearchCapability(available: true), with: "") + "\n\n" + NativePromptAssembler.webSearchUnavailable
                        (llmRequest.enableNativeWebSearch, llmRequest.messages[0].content) = (false, effectiveSystemPrompt)
                        let activity = AgentToolActivity(id: "\(step):server:search-unavailable", name: "$web_search", state: .failed, detail: request.language.text("当前服务不支持网页搜索", "Web search is unavailable from this service"), resultSummary: request.language.text("已关闭本轮后续搜索，继续回答。", "Continuing with web search disabled for the rest of this turn."), textOffset: state.collectedText.count)
                        try await ledger.log(.assistantChunk, turn: turn, step: step, chunk: .serverToolActivity(activity))
                        await progress?(.toolActivity(activity))
                    } catch let failure as NativeLLMFailure where failure.isContextOverflow && !recoveredOverflow && !receivedChunk {
                        guard let c = try await prepareCompaction(rethrowError: failure, operation: {
                            try await NativeContextCompaction.prepareOverflowCandidate(request: llmRequest, projection: aliases.projectedHistory(await ledger.deriveProjection()), adapter: adapter, contextWindow: effectiveContextWindow, turnContext: (userMessageEvent.seq, turnContext))
                        }) else { throw failure }
                        try await applyCompaction(c, ledger: ledger, request: &llmRequest, context: &context)
                        recoveredOverflow = true
                    }
                }
                try checkCancelled()

                let replay: NativeReplayRecord? = (finish == .stop || finish == .toolCalls) && Self.replayFamilies.contains(adapter.family) ? replayState.flatMap { s in providerID.map { .init(provider: $0, family: adapter.family, model: model, items: s) } } : nil
                let completedUsage = (finish == .stop || finish == .toolCalls || finish == .length) ? stepUsage : nil
                if !stepText.isEmpty || completedUsage != nil || replay != nil { try await ledger.log(.assistantMessage, turn: turn, step: step, text: stepText, usage: completedUsage, replay: replay) }

                let callResults = (finish == .toolCalls || finish == .stop) ? assembler.callResults() : [], calls = callResults.map(\.call)
                if calls.isEmpty {
                    try await ledger.log(.stepEnd, turn: turn, step: step)
                    guard finish == .stop else {
                        try await ledger.closeTurn(turn: turn, reason: finish == .refused ? .rejected : .error)
                        let kind: AgentFailureKind = finish == .length ? .truncated : finish == .paused ? .paused : finish == .refused ? .refused : .generic
                        throw NativeLLMFailure(code: finish?.rawValue ?? "incomplete", message: kind.title(language: request.language))
                    }
                    break
                }

                pendingUnstarted = calls
                for call in calls {
                    state.toolTrace.append(call.name)
                    try await ledger.log(.toolCall, turn: turn, step: step, toolCallID: call.id, toolName: call.name, argumentsJSON: call.arguments)
                }
                for callResult in callResults {
                    let call = callResult.call
                    try checkCancelled()
                    pendingUnstarted.removeAll { $0.id == call.id }
                    let parsedArgs = callResult.failure == nil ? NativeToolCallAssembler.parseJSONObject(call.arguments) : nil, displayArgs = parsedArgs ?? [:]
                    func emitActivity(_ res: NativeToolExecutionResult? = nil) async {
                        await progress?(.toolActivity(NativeToolActivityPresentation.activity(id: "\(step):\(call.id)", name: call.name, arguments: displayArgs, context: context, result: res, textOffset: state.collectedText.count)))
                    }
                    await emitActivity()
                    var result = await executeCall(callResult, parsedArgs: parsedArgs, completedWrites: completedWrites, registry: registry, context: context, scope: scope)
                    if let refreshed = result.stateAliases { (aliases, context.stateAliases) = (refreshed, refreshed) }
                    NativeAgentSources.attach(to: &result, name: call.name, turn: turn, index: &sourceIndex)
                    state.applySideEffects(name: call.name, result: result, contextRevision: request.contextRevision, context: &context)
                    if call.name == "render_ui", !result.isError, let vizID = result.details["id"] as? String, let idx = state.visualizationIndex(id: vizID), case let .visualization(viz) = state.contentBlocks[idx] {
                        if state.contentBlocks.count == 1, !state.collectedText.isEmpty { state.contentBlocks.insert(.text(state.collectedText), at: 0) }
                        result = await liveStores.displayVisualization?(viz, state.contentBlocks) ?? .init(text: "互动内容已生成，但当前没有显示界面，尚未展示。", isError: true)
                    }
                    try await ledger.log(.toolResult, turn: turn, step: step, text: result.text, toolCallID: call.id, toolName: call.name, isError: result.isError, image: result.image, stateAliasScope: aliasScope, stateAliases: aliases.persistedSnapshot)
                    await emitActivity(result)
                }
                try await ledger.log(.stepEnd, turn: turn, step: step)
            }
            try await ledger.closeTurn(turn: turn, reason: .completed)
            return state.loopResult()
        } catch where error is CancellationError || (error as? NativeLLMFailure)?.code == "cancelled" {
            try await balanceCancellation(ledger: ledger, turn: turn, pending: pendingUnstarted)
            throw (error as? NativeLLMFailure) ?? NativeLLMFailure(code: "cancelled", message: "cancelled")
        }
    }

    private func checkCancelled() throws { if cancelled || Task.isCancelled { throw CancellationError() } }

    private func prepareCompaction(rethrowError: Error?, operation: () async throws -> NativeContextCompactionCandidate?) async throws -> NativeContextCompactionCandidate? {
        do { return try await operation() }
        catch where error is CancellationError || (error as? NativeLLMFailure)?.code == "cancelled" { throw error }
        catch {
            if let rethrowError { throw rethrowError }
            return nil
        }
    }

    private func applyCompaction(_ c: NativeContextCompactionCandidate, ledger: NativeAgentLedger, request: inout NativeLLMRequest, context: inout NativeToolExecutionContext) async throws {
        try checkCancelled()
        try await ledger.log(.contextCompaction, summary: c.summary, firstKeptSeq: c.firstKeptSeq)
        (request, context.loadedSkillIDs) = (c.request, [])
    }

    private func executeCall(_ callResult: (call: NativeToolCall, failure: NativeLLMFailure?), parsedArgs: [String: Any]?, completedWrites: [NativeSessionEvent], registry: NativeToolRegistry, context: NativeToolExecutionContext, scope: NativeToolScope) async -> NativeToolExecutionResult {
        let call = callResult.call
        if let failure = callResult.failure { return .init(text: failure.localizedDescription, isError: true) }
        if call.name == "$web_search" { return .init(text: call.arguments) }
        if let prev = completedWrites.last(where: { $0.toolName == call.name }) { return .init(text: "此前的操作已经完成；重新生成保留这些写入，不重复执行。原始回执：\n" + (prev.text ?? "")) }
        do { return try await registry.execute(.init(name: call.name, argumentsJSON: call.arguments, callID: call.id), parsedArguments: parsedArgs, context: context, scope: scope) }
        catch { return .init(text: error.localizedDescription, isError: true) }
    }

    private func balanceCancellation(ledger: NativeAgentLedger, turn: Int, pending: [NativeToolCall]) async throws {
        for call in pending { try await ledger.log(.toolResult, turn: turn, text: "not executed: cancelled", toolCallID: call.id, toolName: call.name, isError: true) }
        try await ledger.closeTurn(turn: turn, reason: .cancelled)
    }

    private struct TurnState {
        var collectedText = "", sources: [AgentReplySource], seenLabels: Set<String>, usedSources: [AgentReplySource] = []
        var toolTrace: [String] = [], readItemIDs: [String] = [], loadedSkills: [StudyAgentLoadedSkill] = [], contentBlocks: [AgentMessageContentBlock] = []
        var appliedMemoryUpdate: AgentReplyMemoryUpdate?
        var appliedProfileUpdate: AgentReplyProfileUpdate?

        init(sources: [AgentReplySource]) { (self.sources, seenLabels) = (sources, Set(sources.map(\.label))) }
        mutating func addSource(_ source: AgentReplySource) { if seenLabels.insert(source.label).inserted { sources.append(source) } }

        mutating func appendText(_ text: String, hasNonBracketSource: Bool) {
            collectedText += text
            if !contentBlocks.isEmpty {
                if case let .text(prev)? = contentBlocks.last { contentBlocks[contentBlocks.count - 1] = .text(prev + text) } else { contentBlocks.append(.text(text)) }
            }
            if !sources.isEmpty && (hasNonBracketSource || text.contains("]")) { usedSources = NativeAgentSources.used(in: collectedText, available: sources) }
        }

        func visualizationIndex(id: String) -> Int? { contentBlocks.firstIndex { if case let .visualization(v) = $0 { return v.id == id } else { return false } } }

        mutating func applySideEffects(name: String, result: NativeToolExecutionResult, contextRevision: String, context: inout NativeToolExecutionContext) {
            guard !result.isError else { return }
            let d = result.details
            if let note = d["persistedNote"] as? StudyAgentPersistedNoteRef { context.request.confirmedNotes.append(note) }
            func applied(_ key: String, _ idKey: String) -> (ids: [UUID], summary: String, texts: [String])? {
                guard let a = d[key] as? [String: Any], let ids = (a[idKey] as? [String])?.compactMap(UUID.init(uuidString:)), !ids.isEmpty else { return nil }
                return (ids, a["summary"] as? String ?? "", a["texts"] as? [String] ?? [])
            }
            switch name {
            case "weibei_course_read", "weibei_search_workspace", "weibei_read_discussion":
                let payload = result.decodedHostResult
                for source in payload.map({ NativeAgentSources.fromPayload($0, aliases: context.aliases) }) ?? [] {
                    if seenLabels.insert(source.label).inserted {
                        sources.append(source)
                        context.request.knownSources.append(source)
                    }
                    if name == "weibei_course_read", let id = source.itemID, !readItemIDs.contains(id) { readItemIDs.append(id) }
                }
                if name == "weibei_read_discussion" { for m in (payload?.discussions ?? []).flatMap({ $0.messages ?? [] }) where m.role == .user { context.userEvidence[m.source.label] = m.source.excerpt } }
            case "weibei_web_open": for link in (result.decodedHostResult?.webPages ?? []).flatMap(\.links) where !context.currentRunSourceURLs.contains(link) { context.currentRunSourceURLs.append(link) }
            case "weibei_read_learning_memory": context.lastReadMemoryRevision = (d["memoryRevision"] as? NSNumber)?.uint64Value
            case "weibei_update_learning_memory": if let u = applied("appliedMemoryUpdate", "memoryIDs") { appliedMemoryUpdate = .init(memoryIDs: u.ids, summary: u.summary) }
            case "weibei_course_profile_update": if let u = applied("appliedProfileUpdate", "entryIDs") { appliedProfileUpdate = .init(entryIDs: u.ids, summary: u.summary, texts: u.texts) }
            case "render_ui":
                if let id = d["id"] as? String, let spec = d["spec"], let data = try? JSONSerialization.data(withJSONObject: spec) {
                    let block = AgentMessageContentBlock.visualization(.init(id: id, specJSON: String(decoding: data, as: UTF8.self)))
                    if let idx = visualizationIndex(id: id) { contentBlocks[idx] = block } else { contentBlocks.append(block) }
                }
            case "load_skill":
                if let l = d["loaded"] as? [String: Any], let id = l["id"] as? String, let n = l["name"] as? String, let sha = l["sha256"] as? String, let rel = l["relativePath"] as? String {
                    context.loadedSkillIDs.insert(id)
                    let s = StudyAgentLoadedSkill(id: id, name: n, version: l["version"] as? String ?? "1.0.0", sha256: sha, byteCount: l["byteCount"] as? Int ?? 0, relativePath: rel, loadedAtContextRevision: contextRevision)
                    if let idx = loadedSkills.firstIndex(where: { $0.id == s.id }) { loadedSkills[idx] = s } else { loadedSkills.append(s) }
                }
            default: break
            }
            if !collectedText.isEmpty && !sources.isEmpty { usedSources = NativeAgentSources.used(in: collectedText, available: sources) }
        }

        func loopResult() -> NativeLoopResult {
            .init(text: collectedText, contentBlocks: contentBlocks, sources: NativeAgentSources.used(in: collectedText, available: sources), toolTrace: toolTrace, appliedMemoryUpdate: appliedMemoryUpdate, appliedProfileUpdate: appliedProfileUpdate, loadedSkills: loadedSkills, readItemIDs: readItemIDs)
        }
    }
}

public struct NativeLoopResult: Sendable {
    public var text: String
    public var contentBlocks: [AgentMessageContentBlock]
    public var sources: [AgentReplySource]
    public var toolTrace: [String]
    public var appliedMemoryUpdate: AgentReplyMemoryUpdate?
    public var appliedProfileUpdate: AgentReplyProfileUpdate?
    public var loadedSkills: [StudyAgentLoadedSkill]
    public var readItemIDs: [String]
}
