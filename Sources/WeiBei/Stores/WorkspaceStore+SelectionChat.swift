import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    private func sessionIndex(_ id: UUID) -> Int? { studySessions.firstIndex { $0.id == id } }
    private func askThread(_ id: UUID) -> SelectionAskThread? { selectionAskThreads.first { $0.id == id } }
    private func ledgerURL(for sessionID: UUID) -> URL { workspaceDirectory.appendingPathComponent("NativeAgent/Ledgers/\(sessionID.uuidString.lowercased())/ledger.jsonl") }

    func conversationQuotes(in sessionID: UUID?) -> [ConversationQuoteAttachment] { sessionID.flatMap(sessionIndex).map { studySessions[$0].composerQuotes } ?? [] }
    func streaming(in sessionID: UUID?) -> AgentStreamingState { sessionID.flatMap { agentRuns[$0]?.streaming } ?? idleAgentRun.streaming }
    var isFloatingChatRunning: Bool { activeSelectionAskThreadID.map { isAgentRunning(in: $0) } ?? false }
    func selectionChatContext(_ thread: SelectionAskThread) -> SelectionContext {
        SelectionContext(id: thread.id, text: thread.selectionText, source: thread.source, ownerTitle: thread.ownerTitle, itemID: thread.itemID, isEditable: thread.source == .note, documentAnchor: thread.documentAnchor)
    }

    @discardableResult
    func addConversationQuote(_ text: String, messageID: UUID?, in sessionID: UUID) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let index = sessionIndex(sessionID),
              messageID == nil || conversationMessages(in: sessionID).contains(where: { $0.id == messageID }) else { return false }
        guard !studySessions[index].composerQuotes.contains(where: { $0.text == text && $0.messageID == messageID }) else { return true }
        studySessions[index].composerQuotes.append(ConversationQuoteAttachment(text: text, messageID: messageID))
        discardComposerPrediction(in: sessionID)
        save()
        return true
    }
    func removeConversationQuotes(_ ids: Set<UUID>, in sessionID: UUID) {
        guard !ids.isEmpty, let index = sessionIndex(sessionID) else { return }
        studySessions[index].composerQuotes.removeAll { ids.contains($0.id) }
        save()
    }
    func composerDraft(for sessionID: UUID?) -> String {
        guard let sessionID else { return "" }
        return sessionID == activeStudySessionID ? (pendingComposerDraft ?? agentDraft)
            : (sessionDrafts.textBySession[sessionID] ?? sessionIndex(sessionID).map { studySessions[$0].draft } ?? "")
    }
    func saveComposerDraft(_ draft: String, for sessionID: UUID?) {
        guard let sessionID else { return }
        // A typed draft hides the current suggestion. Only cancel work that has not finished yet.
        if !draft.isEmpty, agentRuns[sessionID]?.composerSuggestion == nil { discardComposerPrediction(in: sessionID) }
        sessionDrafts.textBySession[sessionID] = draft
        if sessionID == activeStudySessionID {
            pendingComposerDraft = draft
            if agentDraft != draft { agentDraft = draft }
        }
        save()
    }
    func replaceComposerDraft(_ draft: String, for sessionID: UUID) {
        saveComposerDraft(draft, for: sessionID)
        if let index = sessionIndex(sessionID) { studySessions[index].draft = draft }
    }
    func restoreComposerDraftIfEmpty(_ question: String, for sessionID: UUID, quotes: [ConversationQuoteAttachment] = []) {
        let cleaned = question.trimmingCharacters(in: .whitespacesAndNewlines), current = composerDraft(for: sessionID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, current.isEmpty || current == cleaned, let index = sessionIndex(sessionID) else { return }
        if current.isEmpty { replaceComposerDraft(cleaned, for: sessionID) }
        for quote in quotes where !studySessions[index].composerQuotes.contains(where: { $0.id == quote.id }) { studySessions[index].composerQuotes.append(quote) }
        if !quotes.isEmpty { save() }
    }
    func conversationMessages(in sessionID: UUID?) -> [AgentMessage] {
        guard let sessionID else { return [] }
        return sessionID == activeStudySessionID ? messages : sessionIndex(sessionID).map { studySessions[$0].messages } ?? []
    }
    func clearAutomaticSelectionAttachment() {
        if let id = automaticSelection?.id { selectionAttachments.removeAll { $0.id == id } }
        automaticSelection = nil
    }
    func updateAutomaticSelection(_ selection: SelectionContext) {
        guard showAgent else { return }
        if let prev = automaticSelection, prev.text == selection.text, prev.itemID == selection.itemID,
           prev.source == selection.source, selection.documentAnchor == nil || prev.documentAnchor == selection.documentAnchor { return }
        clearAutomaticSelectionAttachment()
        automaticSelection = selection
        selectionAttachments.append(selection)
        invalidateAgentContext()
    }

    func ensureSelectionChat(_ thread: SelectionAskThread) throws {
        if sessionIndex(thread.id) != nil {
            _ = try loadDiscussion(thread.id)
            return
        }
        var history: [AgentMessage] = []
        let targetLedger = ledgerURL(for: thread.id)
        if !thread.messageIDs.isEmpty {
            ensureAllStudySessionMessagesLoaded()
            let savedByID = Dictionary(studySessions.flatMap(\.messages).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            history = try thread.messageIDs.map { messageID in
                guard var message = savedByID[messageID] else { throw AgentConversationTargetError(message: ui("原问答尚未完整读取，内容没有改动。", "The original discussion could not be fully read. Its content is unchanged.")) }
                (message.id, message.origin) = (UUID(), AgentReplyOrigin(requestID: message.origin?.requestID ?? UUID(), chatID: thread.id, courseID: message.origin?.courseID))
                return message
            }
            try NativeAgentLedger.importConversation(history, to: targetLedger)
        } else if let parentID = thread.parentSessionID {
            let source = ledgerURL(for: parentID)
            if FileManager.default.fileExists(atPath: source.path) { try NativeAgentLedger.forkCompletedHistory(from: source, to: targetLedger) }
            else { try NativeAgentLedger.importConversation(try loadDiscussion(parentID).messages, to: targetLedger) }
        }
        let parent = thread.parentSessionID.flatMap(sessionIndex).map { studySessions[$0] }
        let session = StudySession(id: thread.id, title: thread.ownerTitle, messages: history, relatedCourseIDs: parent?.relatedCourseIDs, focusItemIDs: [thread.itemID].compactMap { $0 }, materialItemID: thread.source == .document ? thread.itemID : nil)
        studySessions.append(session)
        sessionMessagePersistence.markLoaded(session.id)
        if let index = selectionAskThreads.firstIndex(where: { $0.id == thread.id }) { selectionAskThreads[index].messageIDs = history.map(\.id) }
        save()
    }
    private func loadDiscussion(_ id: UUID) throws -> StudySession {
        guard let session = loadStudySessionForActivation(id) else { throw AgentConversationTargetError(message: ui("这段问答无法完整读取，原记录已保留。", "This discussion could not be fully read. The saved history is unchanged.")) }
        return session
    }

    func executeDiscussionTool(_ request: StudyAgentHostToolRequest, target: AgentConversationTarget, focusItemIDs: Set<String>) throws -> StudyAgentHostToolResult {
        guard sessionIndex(target.sessionID) != nil else { throw AgentConversationTargetError(message: ui("原对话已删除。", "The original conversation was deleted.")) }
        switch request {
        case let .discussionSearch(query, itemID, allChats):
            let parentID = askThread(target.sessionID)?.parentSessionID ?? target.sessionID
            let matchingThreads = selectionAskThreads.filter { itemID != nil ? $0.itemID == itemID : (allChats || $0.parentSessionID == parentID || $0.itemID.map(focusItemIDs.contains) == true) }
            for thread in matchingThreads { try ensureSelectionChat(thread) }
            let threadIDs = Set(matchingThreads.map(\.id))
            let discussions = try studySessions.compactMap { session -> StudyAgentDiscussion? in
                guard session.id != target.sessionID, session.hasChatHistory else { return nil }
                let thread = askThread(session.id)
                guard threadIDs.contains(session.id) || (thread == nil && (itemID != nil ? (session.focusItemIDs.contains(itemID!) || session.materialItemID == itemID) : (allChats || session.id == parentID))) else { return nil }
                let messages = try loadDiscussion(session.id).messages
                if let query, ![session.title, thread?.selectionText ?? "", messages.map(\.text).joined(separator: "\n")].contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return nil }
                return StudyAgentDiscussion(id: session.id, title: session.title, sourceTitle: thread?.ownerTitle, selection: thread?.selectionText, lastQuestionAt: messages.last(where: { $0.role == .user })?.createdAt)
            }.sorted { ($0.lastQuestionAt ?? .distantPast) > ($1.lastQuestionAt ?? .distantPast) }
            return StudyAgentHostToolResult(query: query ?? "", items: [], discussions: discussions)
        case let .discussionRead(chatID):
            let thread = askThread(chatID)
            if let thread { try ensureSelectionChat(thread) }
            let session = try loadDiscussion(chatID)
            let entries = conversationMessages(in: chatID).map { msg in
                var source = AgentReplySource(itemID: thread?.itemID, kind: .discussion, title: session.title, label: "", excerpt: msg.text)
                (source.discussionID, source.messageID) = (chatID, msg.id)
                return StudyAgentDiscussionMessage(role: msg.role, completionState: msg.completionState, source: source)
            }
            return StudyAgentHostToolResult(query: "", items: [], discussions: [StudyAgentDiscussion(id: chatID, title: session.title, sourceTitle: thread?.ownerTitle, selection: thread?.selectionText, messages: entries)])
        default: throw AgentConversationTargetError(message: "不是问答读取请求")
        }
    }
}
