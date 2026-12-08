import Foundation
import WeiBeiCore

enum AgentVisualizationActionRejection: Equatable {
    case emptyAction, payloadUnreadable, agentBusy(activeChat: Bool), agentRefused(String)
    func message(_ ui: (String, String) -> String) -> String {
        switch self {
        case .emptyAction: ui("这个按钮没有可执行的回答操作。", "This button has no executable response action.")
        case .payloadUnreadable: ui("互动数据无法读取，未提交回答。", "The interactive data could not be read, so nothing was submitted.")
        case .agentBusy(activeChat: true): ui("这个互动操作正在处理中。", "This interactive action is being processed.")
        case .agentBusy(activeChat: false): ui("另一条回答正在处理，请稍候。", "Another response is being processed. Please wait.")
        case .agentRefused(let detail): detail
        }
    }
}

@MainActor
extension WorkspaceStore {
    @discardableResult
    func handleAgentCredentialChange(providerID: String?) -> Bool {
        guard let providerID = providerID?.trimmingCharacters(in: .whitespacesAndNewlines), !providerID.isEmpty else {
            WeiBeiLog.workspace.info("code=unidentified_credential_change active_requests_preserved")
            return true
        }
        let affectsCurrent = providerID == AgentProviderReadiness.activeCredentialProviderID(for: self), runs = Array(agentRuns.values)
        let isKnown = affectsCurrent || AgentProviderID.allCases.contains { $0.credentialProviderID == providerID }
            || runs.contains { $0.credentialProviderID == providerID }
            || agentCredentialProfiles.contains { (try? AgentProviderEndpoint(provider: $0.provider, baseURL: $0.baseURL))?.credentialProviderID == providerID }
        guard isKnown else {
            WeiBeiLog.workspace.info("code=unknown_credential_change active_requests_preserved")
            return true
        }
        for run in runs where run.credentialProviderID?.trimmingCharacters(in: .whitespacesAndNewlines) == providerID {
            if let chatID = run.chatID {
                discardComposerPrediction(in: chatID)
                cancelAgentRequest(in: chatID)
            }
        }
        return affectsCurrent
    }

    func submitAgentVisualizationAction(_ action: String, payloadJSON: String) -> AgentVisualizationActionRejection? {
        let action = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return .emptyAction }
        guard (try? JSONSerialization.jsonObject(with: Data(payloadJSON.utf8), options: .fragmentsAllowed)) != nil else { return .payloadUnreadable }
        guard agentRequestTask == nil, !isAskingAgent, !isStoppingAgent else { return .agentBusy(activeChat: isAgentRunningInActiveChat) }
        return askAgent(replayingSelections: [], visibleQuestionOverride: ui("互动操作：\(action)", "Interactive action: \(action)"), questionOverride: ui("我在互动界面中执行了「\(action)」。当前界面数据：\(payloadJSON)", "I used “\(action)” in the interactive view. Current view data: \(payloadJSON)")).map(AgentVisualizationActionRejection.agentRefused)
    }

    var canCopyReference: Bool { hasSelectionAttachments || selectionContext != nil || hasSelectedMaterial || activeNoteItem?.isNotebookNote == true }
    var copyReferenceActionTitle: String {
        if hasSelectionAttachments || selectionContext != nil { return ui("复制选区引用", "Copy selection reference") }
        return hasSelectedMaterial ? ui("复制资料引用", "Copy material reference") : ui("复制笔记引用", "Copy note reference")
    }
    var isAgentRunningInActiveChat: Bool { agentRequestTask != nil && agentRun.chatID == activeStudySessionID }
    var hasPersistedGeneratingAgentReply: Bool { messages.contains { $0.role == .assistant && $0.origin?.requestID == activeAgentRequestID } }
    var isAgentStreamingSurfaceVisible: Bool { showAgent || agentSurface == .selectionFloat }
    func isAgentRunning(in chatID: UUID) -> Bool { agentRuns[chatID]?.agentRequestTask != nil }
    func settleAgentStreamingDisplayImmediately() { if agentStreaming.displayingMessageID != nil { agentStreamingDisplayPump.settleImmediately(cumulativeText: latestAgentStreamingText) } }
    func landAgentStreamingDisplayIfHidden() { if !isAgentStreamingSurfaceVisible { landAgentStreamingDisplayImmediately() } }

    func startComposerPrediction(after replyID: UUID, in run: AgentConversationRun) {
        let generate = run.generateComposerPrediction
        run.generateComposerPrediction = nil
        guard !Task.isCancelled, let generate, let chatID = run.chatID, agentRuns[chatID] === run,
              run.composerPredictionTask == nil, canOfferComposerPrediction(after: replyID, in: chatID) else { return }
        let messages = conversationMessages(in: chatID)
        run.composerPredictionTask = Task(priority: .utility) { @MainActor [weak self, weak run] in
            defer { run?.composerPredictionTask = nil }
            guard !Task.isCancelled, let text = await generate(messages), !Task.isCancelled, let self, let run,
                  self.agentRuns[chatID] === run, self.canOfferComposerPrediction(after: replyID, in: chatID) else { return }
            run.composerSuggestion = AgentComposerSuggestion(replyID: replyID, text: text)
            self.objectWillChange.send()
        }
    }

    func composerSuggestion(in chatID: UUID?) -> AgentComposerSuggestion? {
        guard let chatID, !isAgentRunning(in: chatID), let suggestion = agentRuns[chatID]?.composerSuggestion, canOfferComposerPrediction(after: suggestion.replyID, in: chatID) else { return nil }
        return suggestion
    }

    func acceptComposerSuggestion(_ suggestion: AgentComposerSuggestion, in chatID: UUID) -> Bool {
        guard composerSuggestion(in: chatID) == suggestion else { return false }
        replaceComposerDraft(suggestion.text, for: chatID)
        return true
    }

    func discardComposerPrediction(in chatID: UUID?) {
        guard let chatID, let run = agentRuns[chatID] else { return }
        run.generateComposerPrediction = nil
        run.composerPredictionTask?.cancel()
        if run.composerSuggestion != nil {
            run.composerSuggestion = nil
            objectWillChange.send()
        }
    }

    private func canOfferComposerPrediction(after replyID: UUID, in chatID: UUID) -> Bool {
        let visible = (showAgent && activeStudySessionID == chatID) || (agentSurface == .selectionFloat && activeSelectionAskThreadID == chatID)
        guard composerPredictionsEnabled, visible, composerDraft(for: chatID).isEmpty, conversationQuotes(in: chatID).isEmpty,
              let reply = conversationMessages(in: chatID).last, reply.id == replyID, reply.role == .assistant,
              reply.completionState == .completed, reply.failureKind == nil else { return false }
        return !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func agentDisplayText(for message: AgentMessage) -> String {
        let run = (message.origin?.chatID).flatMap { agentRuns[$0] } ?? agentRun
        guard message.id == run.activeAgentReplyMessageID, message.completionState == .generating else { return message.text }
        return run.latestAgentStreamingText.isEmpty ? message.text : run.latestAgentStreamingText
    }

    func landAgentStreamingDisplayImmediately(in sessionID: UUID? = nil) {
        let run = sessionID.flatMap { agentRuns[$0] } ?? agentRun
        if run.streaming.displayingMessageID != nil { run.pump.replaceImmediately(cumulativeText: run.latestAgentStreamingText) }
    }

    func setAgentStreamingReduceMotion(_ enabled: Bool, in sessionID: UUID? = nil) {
        agentStreamingUsesReducedMotion = enabled
        if enabled { landAgentStreamingDisplayImmediately(in: sessionID) }
    }

    func displayNativeVisualization(_ visualization: AgentVisualization, blocks: [AgentMessageContentBlock], requestID: UUID, messageID: UUID, chatID: UUID) async -> NativeToolExecutionResult {
        guard !Task.isCancelled else { return NativeToolExecutionResult(text: "显示已取消。", isError: true) }
        let renderedID = historicalAgentMessageID(containingVisualization: visualization.id, in: chatID, excluding: messageID) ?? messageID, token = UUID()
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.completeNativeVisualization(messageID: renderedID, token: token, visualization: visualization, error: "互动内容未收到显示回执；界面未打开或加载超时，尚未确认展示。")
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                nativeVisualizationWaiters[renderedID] = (token, requestID, messageID, visualization, continuation)
                Task { @MainActor in await applyAgentProgress(.visualization(visualization, blocks), requestID: requestID, replyMessageID: messageID, chatID: chatID) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.completeNativeVisualization(messageID: renderedID, token: token, visualization: visualization, error: "显示已取消。") }
        }
    }

    func completeNativeVisualization(messageID: UUID, token: UUID?, visualization: AgentVisualization, error: String?) {
        guard let pending = nativeVisualizationWaiters[messageID], pending.token == token,
              pending.visualization.id == visualization.id, pending.visualization.specJSON == visualization.specJSON else { return }
        nativeVisualizationWaiters.removeValue(forKey: messageID)
        let currentRequest = studySessions.lazy.flatMap(\.messages).first(where: { $0.id == pending.replyMessageID })?.origin?.requestID
        let failure = currentRequest == pending.requestID ? error : "这次显示请求已失效。"
        pending.continuation.resume(returning: NativeToolExecutionResult(text: failure.map { "互动界面 \(visualization.id) 显示失败：" + $0 } ?? "互动界面 \(visualization.id) 已显示。", details: ["status": failure == nil ? "displayed" : "failed"], isError: failure != nil))
    }

    func dispatchStudyAgentRequest(_ request: StudyAgentRequest, provider selectedProvider: AgentProviderID, target: AgentConversationTarget, replyMessageID: UUID, hostToolHandler: @escaping StudyAgentHostToolHandler) async throws -> StudyAgentReply {
        let endpoint = try AgentProviderEndpoint(provider: selectedProvider, baseURL: agentRun.baseURL)
        agentRun.credentialProviderID = endpoint.credentialProviderID
        let model = try Self.explicitAgentModel(agentRun.modelName, language: interfaceLanguage)
        let adapter = try await NativeLLMAdapterFactory.make(provider: selectedProvider, model: model, endpoint: endpoint, authMethod: agentRun.authMethod)
        var resolvedRequest = request
        if selectedProvider == .openaiCodex {
            do {
                let levels = try await AgentAccountService.shared.reasoningLevelsForRequest(provider: selectedProvider, model: model)
                resolvedRequest.reasoningEffort = agentRun.selectionThreadID != nil ? AgentReasoningEffort.selected(nil, levels: levels, floating: true) : request.reasoningMode.effort(saved: request.reasoningEffort, levels: levels)
            } catch {
                try Task.checkCancellation()
                WeiBeiLog.workspace.info("code=reasoning_catalog_unavailable request_continued underlying=\(WeiBeiLog.code(error), privacy: .public)")
            }
        }
        let resources = try AgentResources.bundled(), run = agentRun
        let liveStores = NativeLiveStores(
            learning: { [weak self] in await self?.makeLearningContext(target: target) ?? .empty },
            profile: { [weak self] in await self?.refreshCourseProfileContext(target: target) ?? .empty },
            persistLearningUpdate: { [weak self] update in
                guard let self else { return .rejected("工作台已关闭") }
                let receipt = await self.persistNativeLearningUpdate(update, expectedContextRevision: request.contextRevision, expectedUserQuestion: request.question, target: target, messageID: replyMessageID)
                if receipt.accepted, let memUpdate = receipt.memoryUpdate { await self.updateAgentMessage(replyMessageID, in: target.sessionID) { $0.memoryUpdate = memUpdate } }
                return receipt
            },
            persistCourseProfileUpdate: { [weak self] update in
                guard let self else { return .rejected("工作台已关闭") }
                let receipt = await self.persistNativeCourseProfileUpdate(update, expectedContextRevision: request.contextRevision, target: target)
                if receipt.accepted, let profUpdate = receipt.profileUpdate { await self.updateAgentMessage(replyMessageID, in: target.sessionID) { $0.profileUpdate = profUpdate } }
                return receipt
            },
            performNoteProposal: { [weak self] p in
                guard let self else { return .rejected("工作台已关闭") }
                return await self.performNativeAgentAction(AgentReplyAction(kind: .writeNote, targetItemID: request.noteItemID, sourceItemID: request.focus?.materialItemID, proposedMarkdown: p.markdown, evidence: p.evidence, contextRevision: p.contextRevision, baselineContentDigest: request.noteBaselineContentDigest), userRequested: p.userRequested, request: request, target: target, messageID: replyMessageID)
            },
            performRelationProposal: { [weak self] p in
                guard let self else { return .rejected("工作台已关闭") }
                return await self.performNativeAgentAction(AgentReplyAction(kind: .createRelation, targetItemID: p.noteItemID, sourceItemID: p.sourceItemID, contextRevision: p.contextRevision), userRequested: p.userRequested, request: request, target: target, messageID: replyMessageID)
            },
            displayVisualization: { [weak self] visualization, blocks in
                guard let self else { return NativeToolExecutionResult(text: "工作台已关闭，互动内容未显示。", isError: true) }
                return await self.displayNativeVisualization(visualization, blocks: blocks, requestID: request.id, messageID: replyMessageID, chatID: target.sessionID)
            },
            documentsRoot: workspaceDirectory.appendingPathComponent("NativeAgent/Documents", isDirectory: true),
            skillRegistry: try NativeSkillRegistry.load(from: resources.skillsURL)
        )
        let sessionTitleHandler: StudyAgentSessionTitleHandler?
        if let s = studySessions.first(where: { $0.id == target.sessionID }),
           Self.sessionNeedsSemanticTitle(replacing: s.title, messages: s.messages, titleSetByUser: s.titleSetByUser) {
            sessionTitleHandler = { [weak self] title in await self?.applySemanticSessionTitleAndSave(title, to: target.sessionID) }
        } else {
            sessionTitleHandler = nil
        }
        let runtime = NativeStudyAgentRuntime(model: model, adapter: adapter, providerID: selectedProvider.rawValue, contextWindow: NativeProviderRouting.contextWindow(provider: selectedProvider, model: model), ledgerRoot: workspaceDirectory.appendingPathComponent("NativeAgent/Ledgers", isDirectory: true), systemPromptText: resources.systemPrompt, hostToolHandler: hostToolHandler, liveStores: liveStores, sessionTitleHandler: sessionTitleHandler, sessionLedger: run.sessionLedger)
        run.runtime = runtime
        defer { run.runtime = nil }
        do {
            let reply = try await runtime.respond(to: resolvedRequest) { [weak self] progress in
                await AgentConversationExecution.$run.withValue(run) { await self?.applyAgentProgress(progress, requestID: request.id, replyMessageID: replyMessageID, chatID: target.sessionID) }
            }
            run.sessionLedger = await runtime.currentSessionLedger()
            if composerPredictionsEnabled {
                let (requestID, effort) = (request.id, resolvedRequest.reasoningEffort)
                run.generateComposerPrediction = { await runtime.predictNextUserMessage(in: $0, requestID: requestID, reasoningEffort: effort) }
            }
            return reply
        } catch {
            run.sessionLedger = await runtime.currentSessionLedger()
            throw error
        }
    }

    static func explicitAgentModel(_ value: String, language: WeiBeiInterfaceLanguage) throws -> String {
        let model = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw AgentConversationTargetError(message: language.text("尚未选择模型。请到设置中选择，或手动输入模型 ID 后重试。", "No model is selected. Choose one in Settings, or enter a model ID manually, then try again.")) }
        return model
    }

    // MARK: - Host Tools & Source Grants

    nonisolated private static func pagedSearchResult(query: String, items: [StudyAgentHostToolItem], total: Int, offset: Int) -> StudyAgentHostToolResult {
        var page: [StudyAgentHostToolItem] = []
        for item in items {
            let candidate = StudyAgentHostToolResult(query: query, items: page + [item], total: total, nextCursor: offset + page.count + 1 < total ? String(offset + page.count + 1) : nil)
            let fits = (try? JSONEncoder().encode(candidate)).flatMap { $0.count <= 50_000 ? String(data: $0, encoding: .utf8) : nil }.map { $0.components(separatedBy: "\\n").count <= 2_000 } ?? false
            guard page.isEmpty || fits else { break }
            page.append(item)
        }
        return StudyAgentHostToolResult(query: query, items: page, total: total, nextCursor: offset + page.count < total ? String(offset + page.count) : nil)
    }

    nonisolated private static func sourceToolItem(_ source: AgentHostToolSource, passage: CourseDocumentPassage? = nil, state: CourseDocumentIndexResult? = nil, preferredCourseID: String? = nil, links: [NoteSourceLink] = []) -> StudyAgentHostToolItem {
        let courseID = preferredCourseID.flatMap { source.courseIDs.contains($0) ? $0 : nil } ?? source.courseIDs.first
        let reference = passage.map { AgentReplySource(itemID: source.item.id, courseID: courseID.flatMap(UUID.init(uuidString:)), kind: source.role == "note" ? .note : .material, title: source.title, label: "", excerpt: $0.text, pageIndex: $0.pageIndex, sectionTitle: $0.title, sectionLocationID: $0.location.isEmpty ? nil : $0.location, sectionOrdinal: $0.sectionOrdinal) }
        let linkedIDs = links.compactMap { $0.noteItemID == source.item.id ? $0.sourceItemID : ($0.sourceItemID == source.item.id ? $0.noteItemID : nil) }
        return StudyAgentHostToolItem(
            item: StudyAgentCourseItem(id: source.item.id, title: source.title, subtitle: source.subtitle, kind: source.kind, role: source.role, linkedItemIDs: linkedIDs, headings: passage?.title.map { [$0] } ?? [], tags: source.courseTitles, searchText: passage?.text ?? "", isTruncated: state?.isTruncated ?? false, indexedPageCount: state?.indexedPageCount, totalPageCount: state?.totalPageCount, uncoveredPageNumbers: state?.uncoveredPageIndexes.map { $0 + 1 } ?? [], failedPageNumbers: state?.failedPageIndexes.map { $0 + 1 } ?? [], failedPageReasons: state.map { Dictionary(uniqueKeysWithValues: $0.failedPageReasons.map { ($0.key + 1, $0.value) }) } ?? [:]),
            relativePath: source.relativePath, courseIDs: source.courseIDs, courseTitles: source.courseTitles, sourceRevision: state?.sourceRevision ?? source.projectItem.sourceRevision, source: reference, availability: state.map { String(describing: $0.availability) }
        )
    }

    nonisolated private static func scopedToolSources(_ sources: [AgentHostToolSource], scope: StudyAgentSourceScope, id: String?) -> [AgentHostToolSource] {
        sources.filter { source in
            guard agentHostToolSourceIsValid(source) else { return false }
            switch scope {
            case .library: return true
            case .material: return source.item.id == id
            case .course: return id.map { source.courseIDs.contains($0.lowercased()) } ?? false
            }
        }
    }

    nonisolated private static func sourcePageOffset(_ cursor: String?) throws -> Int {
        guard let cursor else { return 0 }
        guard let offset = Int(cursor), offset >= 0 else { throw AgentConversationTargetError(message: "目录或搜索游标无效") }
        return offset
    }

    nonisolated static func executeAgentHostTool(_ request: StudyAgentHostToolRequest, title: String, sources: [AgentHostToolSource], links: [NoteSourceLink], searchIndex: CourseDocumentSearchIndex) async throws -> StudyAgentHostToolResult {
        try Task.checkCancellation()
        switch request {
        case .discussionSearch, .discussionRead: throw AgentConversationTargetError(message: "问答读取需要会话存储")
        case let .courseMap(scope, scopeID, name, cursor, limit):
            let offset = try sourcePageOffset(cursor)
            let selected = scopedToolSources(sources, scope: scope, id: scopeID).filter { name == nil || $0.title.localizedCaseInsensitiveContains(name ?? "") }
            if scope == .material, let source = selected.first {
                let state: CourseDocumentIndexResult
                if let markdown = source.memoryText {
                    let all = CourseDocumentSearchIndex.markdownPassages(markdown).filter { !$0.location.isEmpty }
                    let entries = all.dropFirst(offset).prefix(limit).map { p -> CourseDocumentPassage in
                        var entry = p
                        entry.text = ""
                        return entry
                    }
                    state = CourseDocumentIndexResult(text: nil, isTruncated: false, nextCursor: offset + entries.count < all.count ? String(offset + entries.count) : nil, sourceRevision: CourseDocumentSearchIndex.sourceRevision(forMarkdown: markdown), passages: entries)
                } else { state = searchIndex.outlinePassages(item: source.item, offset: offset, limit: limit) }
                return StudyAgentHostToolResult(query: name ?? "", items: state.passages.map { sourceToolItem(source, passage: $0, state: state, links: links) }, nextCursor: state.nextCursor, scope: scope, scopeID: scopeID, coverage: [sourceToolItem(source, state: state)])
            }
            var result = pagedSearchResult(query: name ?? "", items: selected.dropFirst(offset).prefix(limit).map { sourceToolItem($0, links: links) }, total: selected.count, offset: offset)
            (result.scope, result.scopeID) = (scope, scopeID)
            return result
        case let .workspaceSearch(query, scope, scopeID, cursor, limit):
            let offset = try sourcePageOffset(cursor)
            var matches: [StudyAgentHostToolItem] = [], coverage: [StudyAgentHostToolItem] = []
            for source in scopedToolSources(sources, scope: scope, id: scopeID) {
                try Task.checkCancellation()
                let state = source.memoryText.map { CourseDocumentIndexResult(text: nil, isTruncated: false, sourceRevision: CourseDocumentSearchIndex.sourceRevision(forMarkdown: $0), passages: CourseDocumentSearchIndex.markdownPassages($0).compactMap { $0.excerpt(matching: query) }) } ?? searchIndex.searchPassages(item: source.item, query: query)
                guard agentHostToolSourceIsValid(source) else { continue }
                matches += state.passages.map { sourceToolItem(source, passage: $0, state: state, preferredCourseID: scope == .course ? scopeID : nil) }
                if state.isTruncated || state.availability != .ready { coverage.append(sourceToolItem(source, state: state)) }
            }
            var result = pagedSearchResult(query: query, items: Array(matches.dropFirst(offset).prefix(limit)), total: matches.count, offset: offset)
            (result.scope, result.scopeID, result.coverage) = (scope, scopeID, coverage.isEmpty ? nil : coverage)
            return result
        case let .courseRead(itemID, page, location, cursor, maximumCharacters):
            guard let source = sources.first(where: { $0.item.id == itemID }), agentHostToolSourceIsValid(source) else { throw AgentConversationTargetError(message: "资料不存在或无法读取") }
            let state = source.memoryText.map { CourseDocumentSearchIndex.readMarkdown($0, location: location, cursor: cursor, sourceID: source.item.id, maximumCharacters: maximumCharacters) } ?? searchIndex.read(item: source.item, page: page, location: location, cursor: cursor, maximumCharacters: maximumCharacters)
            guard agentHostToolSourceIsValid(source) else { throw AgentConversationTargetError(message: "资料在读取期间发生了变化") }
            return StudyAgentHostToolResult(query: "", items: state.passages.map { sourceToolItem(source, passage: $0, state: state) }, nextCursor: state.nextCursor, sourceRevision: state.sourceRevision, scope: .material, scopeID: itemID, coverage: [sourceToolItem(source, state: state)])
        case let .retryFailedPDFPages(itemID):
            guard let source = sources.first(where: { $0.item.id == itemID }), source.item.kind == .pdf, agentHostToolSourceIsValid(source) else { throw AgentConversationTargetError(message: "这份 PDF 不属于当前 Chat 的查询范围") }
            guard searchIndex.retryFailedPDFPages(in: source.item) else { throw AgentConversationTargetError(message: "这份 PDF 当前没有可重新索引的识别失败页") }
            return StudyAgentHostToolResult(query: "已开始重新索引失败页", items: [])
        case let .webOpen(url, cursor, maximumCharacters):
            let offset = max(Int(cursor ?? "") ?? 0, 0), page = try await WeiBeiWebResearchClient.open(url, cursor: offset, maximumCharacters: maximumCharacters)
            return StudyAgentHostToolResult(query: url, items: [], webPages: [page], nextCursor: page.isTruncated ? String(offset + page.text.count) : nil)
        }
    }

    nonisolated static func agentHostToolSourceIsValid(_ source: AgentHostToolSource) -> Bool { source.grants.contains(where: agentFileGrantIsValid) || agentDirectSourceIsValid(source.item) }

    nonisolated static func agentDirectSourceIsValid(_ item: StudyItem) -> Bool {
        guard let url = item.url?.standardizedFileURL, FileManager.default.isReadableFile(atPath: url.path), CourseProjectPathPolicy.isSame(url, url.resolvingSymlinksInPath().standardizedFileURL) else { return false }
        switch item.storage {
        case .common: return true
        case .bundledSample: return item.isSample
        case .courseOwned: return false
        }
    }

    nonisolated static func agentFileGrantIsValid(_ grant: AgentFileGrant) -> Bool {
        guard CourseProjectFileWorker.identity(at: grant.rootURL) == grant.rootIdentity, CourseProjectFileWorker.identity(at: grant.entryURL) == grant.entryIdentity,
              CourseProjectFileWorker.identity(at: grant.targetURL) == grant.targetIdentity, CourseProjectPathPolicy.isSame(grant.targetURL, grant.targetURL.resolvingSymlinksInPath().standardizedFileURL) else { return false }
        return grant.isShared ? CourseProjectFileWorker.symbolicLink(at: grant.entryURL, pointsTo: grant.targetURL)
            : CourseProjectPathPolicy.isSame(grant.entryURL, grant.targetURL) && CourseProjectPathPolicy.contains(grant.rootURL, grant.targetURL, includingRoot: false)
    }

    static func agentFailureMessage(for error: Error, kind: AgentFailureKind, language: WeiBeiInterfaceLanguage) -> String {
        if error is NativeAgentResourcesError { return language.text(NativeAgentResourcesError.agentComponentsIncompleteMessage, "Agent components are incomplete, so the Agent cannot start. Repair or reinstall WeiBei.") }
        return kind.userMessage(language: language, userFacingDetail: userFacingAgentFailureDetail(for: error), draftPreserved: true)
    }
}
