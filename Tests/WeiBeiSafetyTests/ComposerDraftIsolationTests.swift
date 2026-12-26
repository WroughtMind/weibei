import AppKit
import SwiftUI
import XCTest
@testable import WeiBei
import WeiBeiCore

final class ComposerDraftIsolationTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    @MainActor
    func testReasoningPreferenceIsRememberedPerModel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keys = ["agentReasoningModes", "agentReasoningMappings", "agentReasoningEfforts"]
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            try? FileManager.default.removeItem(at: root)
        }
        let profile = UUID(), modelKey = profile.uuidString + ":gpt-5.6-sol"
        defaults.set([modelKey: "think"], forKey: "agentReasoningModes")
        defaults.set([modelKey + ":think": "high", modelKey + ":flash": "medium",
                      profile.uuidString + ":gpt-5.1:flash": "medium"], forKey: "agentReasoningMappings")
        defaults.removeObject(forKey: "agentReasoningEfforts")
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        store.agentProviderID = .openai
        store.activeAgentProfileID = profile
        store.modelName = "gpt-5.6-sol"
        XCTAssertEqual(store.agentReasoningEffort, "high")
        store.agentReasoningEffort = "max"
        store.modelName = "gpt-5.1"
        XCTAssertEqual(store.agentReasoningEffort, "medium")
        store.modelName = "gpt-5.6-sol"
        XCTAssertEqual(store.agentReasoningEffort, "max")
        store.activeAgentProfileID = UUID()
        XCTAssertEqual(store.agentReasoningEffort, "low")
        store.activeAgentProfileID = profile
        let reopened = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        reopened.agentProviderID = .openai
        reopened.activeAgentProfileID = profile
        reopened.modelName = "gpt-5.6-sol"
        XCTAssertEqual(reopened.agentReasoningEffort, "max")
        store.modelName = "gpt-4.1"
        XCTAssertNil(store.agentReasoningEffort)
    }

    @MainActor
    func testUnsentComposerDraftSurvivesSwitchingChats() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeiBeiComposerDraft-\(UUID().uuidString)", isDirectory: true)
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.appendAgentMessage(AgentMessage(role: .user, text: "占位", source: nil))
        store.saveComposerDraft("还没发出去的问题", for: first.id)

        let second = try XCTUnwrap(store.createStudySession(courseID: nil))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(store.agentDraft, "")

        XCTAssertTrue(
            store.activateStudySession(
                first.id,
                expectedCourseID: nil,
                expectedScopeNeedsReview: false
            )
        )
        XCTAssertEqual(store.agentDraft, "还没发出去的问题")
        XCTAssertEqual(store.composerDraft(for: first.id), "还没发出去的问题")
    }

    @MainActor
    func testFollowUpUsesTheVisibleDraftWhileTheNoteEditorHasNotAnswered() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("资料库", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = WorkspaceStore(workspaceDirectory: root.appendingPathComponent("workspace"),
                                   startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        try await store.configureCourseLibraryAsync(at: library)
        let file = root.appendingPathComponent("实验.md")
        try "原笔记".write(to: file, atomically: true, encoding: .utf8)
        let items: [StudyItem] = await withCheckedContinuation { continuation in
            store.importFiles([file], selectsFirstImportedItem: false, markdownAsNotes: true) { continuation.resume(returning: $0) }
        }
        let note = try XCTUnwrap(items.first)
        store.activeNotebookItemID = note.id
        let editor = store.noteEditingSession
        editor.replaceDocument(with: note.id)
        XCTAssertTrue(editor.receive(NoteEditorDirtyChangedEvent(
            documentID: note.id, documentGeneration: editor.documentGeneration, revision: 1, dirty: true)))
        var pending: NoteEditorSnapshotRequest?
        let token = editor.bindSnapshotRequestHandler { pending = $0 }
        defer { editor.unbindSnapshotRequestHandler(token); store.selfCheckAgentResponder = nil }
        XCTAssertTrue(editor.requestSnapshot(persists: false))
        let snapshot = try XCTUnwrap(pending)

        store.modelName = "test-model"
        let id = try XCTUnwrap(store.createStudySession(courseID: nil)).id
        var submitted: [String] = []
        store.selfCheckAgentResponder = { request in
            submitted.append(request.question)
            return StudyAgentReply(text: "回答 " + request.question)
        }
        let questions = ["半径和直径有什么关系？", "把刚才那句话说简单点。"]
        for question in questions {
            store.agentDraft = question
            store.submitAgentDraft(sessionID: id)
            await store.agentRuns[id]?.agentRequestTask?.value
            XCTAssertEqual(store.messages.last?.text, "回答 " + question)
        }
        XCTAssertEqual(submitted, questions)
        XCTAssertTrue(editor.dirty)
        XCTAssertTrue(editor.receive(NoteEditorSnapshotReadyEvent(
            requestID: snapshot.requestID ?? snapshot.commandID, documentID: snapshot.documentID,
            documentGeneration: snapshot.documentGeneration, revision: 1, markdown: "未完成的笔记")))
    }

    @MainActor
    func testEmptyChatDraftDoesNotShadowProgrammaticAgentDraft() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeiBeiComposerDraftEmpty-\(UUID().uuidString)", isDirectory: true)
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.appendAgentMessage(AgentMessage(role: .user, text: "第一段", source: nil))
        let second = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.appendAgentMessage(AgentMessage(role: .user, text: "第二段", source: nil))
        XCTAssertTrue(
            store.activateStudySession(
                first.id,
                expectedCourseID: nil,
                expectedScopeNeedsReview: false
            )
        )
        XCTAssertTrue(
            store.activateStudySession(
                second.id,
                expectedCourseID: nil,
                expectedScopeNeedsReview: false
            )
        )
        XCTAssertEqual(store.agentDraft, "")
        store.saveComposerDraft("", for: second.id)
        store.agentDraft = "从课程首页继续当前全局 Chat"
        XCTAssertEqual(
            store.composerDraft(for: second.id),
            "从课程首页继续当前全局 Chat"
        )
    }

    @MainActor
    func testPredictionStaysSeparateUntilAcceptedAsAnEditableDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = "agentComposerPredictionsEnabled"
        let preference = UserDefaults.standard.object(forKey: key)
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true)
        defer {
            UserDefaults.standard.set(preference, forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        store.showAgent = true
        store.composerPredictionsEnabled = true
        let session = try XCTUnwrap(store.createStudySession(courseID: nil))
        let reply = AgentMessage(role: .assistant, text: "时间复杂度是 O(n)", source: nil)
        store.appendAgentMessage(AgentMessage(role: .user, text: "这个循环跑几遍啊", source: nil))
        store.appendAgentMessage(reply)
        let history = store.conversationMessages(in: session.id)
        let run = AgentConversationRun(chatID: session.id)
        store.agentRuns[session.id] = run
        run.generateComposerPrediction = { messages in
            XCTAssertEqual(messages, history)
            return "那要是套两层循环呢"
        }

        store.startComposerPrediction(after: reply.id, in: run)
        let task = try XCTUnwrap(run.composerPredictionTask)
        await task.value
        let suggestion = try XCTUnwrap(store.composerSuggestion(in: session.id))
        XCTAssertEqual(store.composerDraft(for: session.id), "")
        store.saveComposerDraft("我自己打的字", for: session.id)
        XCTAssertNil(store.composerSuggestion(in: session.id))
        XCTAssertFalse(store.acceptComposerSuggestion(suggestion, in: session.id))
        XCTAssertEqual(store.composerDraft(for: session.id), "我自己打的字")
        store.saveComposerDraft("", for: session.id)
        XCTAssertEqual(store.composerSuggestion(in: session.id), suggestion)
        XCTAssertTrue(store.acceptComposerSuggestion(suggestion, in: session.id))
        XCTAssertEqual(store.composerDraft(for: session.id), suggestion.text)
        XCTAssertNil(store.composerSuggestion(in: session.id))
        XCTAssertEqual(store.conversationMessages(in: session.id), history)
        store.saveComposerDraft("", for: session.id)
        XCTAssertNil(store.composerSuggestion(in: session.id))
        XCTAssertFalse(store.acceptComposerSuggestion(suggestion, in: session.id))
    }

    @MainActor
    func testLatePredictionCannotReplaceTypedDraftOrAppearInAnotherChat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = "agentComposerPredictionsEnabled"
        let preference = UserDefaults.standard.object(forKey: key)
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true)
        defer {
            UserDefaults.standard.set(preference, forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        store.showAgent = true
        store.composerPredictionsEnabled = true
        let first = try XCTUnwrap(store.createStudySession(courseID: nil))
        let reply = AgentMessage(role: .assistant, text: "第一段的回答", source: nil)
        store.appendAgentMessage(AgentMessage(role: .user, text: "第一段的问题", source: nil))
        store.appendAgentMessage(reply)
        let run = AgentConversationRun(chatID: first.id)
        store.agentRuns[first.id] = run
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<String?, Never>?
        run.generateComposerPrediction = { _ in
            await withCheckedContinuation {
                finish = $0
                signal.yield(())
                signal.finish()
            }
        }

        store.startComposerPrediction(after: reply.id, in: run)
        let task = try XCTUnwrap(run.composerPredictionTask)
        var progress = started.makeAsyncIterator()
        _ = await progress.next()
        store.saveComposerDraft("我自己写的问题", for: first.id)
        let second = store.createStudySession(courseID: nil)
        finish?.resume(returning: "上一段对话的建议")
        await task.value

        let secondID = try XCTUnwrap(second?.id)
        XCTAssertNotEqual(first.id, secondID)
        XCTAssertNil(store.composerSuggestion(in: secondID))
        XCTAssertEqual(store.composerDraft(for: secondID), "")
        XCTAssertTrue(store.activateStudySession(first.id, expectedCourseID: nil, expectedScopeNeedsReview: false))
        XCTAssertNil(store.composerSuggestion(in: first.id))
        XCTAssertEqual(store.composerDraft(for: first.id), "我自己写的问题")
    }

    func testFinalizedMarkdownHeightCacheEvictsLeastRecentlyUsed() {
        AgentFinalizedMarkdownHeightCache.resetForTesting()
        defer { AgentFinalizedMarkdownHeightCache.resetForTesting() }

        for index in 0..<(AgentFinalizedMarkdownHeightCache.capacity + 8) {
            AgentFinalizedMarkdownHeightCache.store(
                CGFloat(40 + index),
                for: "key-\(index)"
            )
        }
        XCTAssertEqual(
            AgentFinalizedMarkdownHeightCache.storedKeyCountForTesting,
            AgentFinalizedMarkdownHeightCache.capacity
        )
        XCTAssertNil(AgentFinalizedMarkdownHeightCache.height(for: "key-0"))
        XCTAssertNotNil(
            AgentFinalizedMarkdownHeightCache.height(
                for: "key-\(AgentFinalizedMarkdownHeightCache.capacity + 7)"
            )
        )
    }

    @MainActor
    func testClearingFloatingReferencesPreservesMainSelectionsAndQuotes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let mainID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        store.showAgent = true
        store.selectedItemID = "reading"
        store.updateSelection("主对话的选区", source: .document, anchor: SelectionPopoverAnchor(x: 200, y: 100))
        let selection = try XCTUnwrap(store.selectionAttachments.first)
        store.askSelection()
        let floatingID = try XCTUnwrap(store.activeSelectionAskThreadID)
        XCTAssertTrue(store.addConversationQuote("主对话引用", messageID: nil, in: mainID))
        XCTAssertTrue(store.addConversationQuote("浮窗引用一", messageID: nil, in: floatingID))
        XCTAssertTrue(store.addConversationQuote("浮窗引用二", messageID: nil, in: floatingID))

        let displayed = store.conversationQuotes(in: floatingID).map(ComposerContextItem.quote)
        ComposerContextItem.remove(displayed, from: store, in: floatingID)

        XCTAssertTrue(store.conversationQuotes(in: floatingID).isEmpty)
        XCTAssertEqual(store.selectionAttachments, [selection])
        XCTAssertEqual(store.conversationQuotes(in: mainID).map(\.text), ["主对话引用"])
        let mainQuote = try XCTUnwrap(store.conversationQuotes(in: mainID).first)
        ComposerContextItem.remove([.selection(selection), .quote(mainQuote)], from: store, in: mainID)
        XCTAssertTrue(store.selectionAttachments.isEmpty)
        XCTAssertTrue(store.conversationQuotes(in: mainID).isEmpty)
    }

    @MainActor
    func testSelectionReferenceOpensCitedPageOfSameNamedPDF() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let original = StudyItem(id: "original", title: "讲义", subtitle: "", kind: .pdf, urlPath: nil, isSample: false)
        let other = StudyItem(id: "other", title: "讲义", subtitle: "", kind: .pdf, urlPath: nil, isSample: false)
        store.importedItems = [other, original]
        store.openContextualItem(original.id, kind: .material)
        store.updateReaderPageIndex(8)
        store.openContextualItem(other.id, kind: .material)

        XCTAssertTrue(store.openSourceReference("讲义，第 6 页", itemID: original.id))
        XCTAssertEqual(store.selectedMaterialItem?.id, original.id)
        XCTAssertEqual(store.readerTargetPageIndex, 5)

        store.importedItems = [other]
        XCTAssertFalse(store.openSourceReference("讲义，第 6 页", itemID: original.id))
    }

    @MainActor
    func testComposerContextStripFoldsOverflowCleanly() {
        let previews = [
            "作者提议的延迟接受…",
            "如果允许选民有任意…",
            "指的是投票理论中的…",
            "reference domain（不受…",
        ]
        XCTAssertEqual(ComposerContextStrip.visibleChipCount(for: Array(previews.prefix(2)), availableWidth: 260, textScale: 1), 2)
        XCTAssertEqual(ComposerContextStrip.visibleChipCount(for: previews, availableWidth: 220, textScale: 1), 1)
        XCTAssertEqual(ComposerContextStrip.visibleChipCount(for: previews, availableWidth: 295, textScale: 1), 2)
        XCTAssertEqual(ComposerContextStrip.visibleChipCount(for: previews, availableWidth: 380, textScale: 1), 2)
        XCTAssertEqual(ComposerContextStrip.visibleChipCount(for: previews, availableWidth: 560, textScale: 1), 3)
        XCTAssertEqual(ComposerContextStrip.visibleChipCount(for: previews, availableWidth: 960, textScale: 1), 4)
        XCTAssertEqual(ComposerContextStrip.visibleIndices(selectionCount: 1, quoteCount: 2, visibleCount: 2), [0, 2])
        XCTAssertEqual(ComposerContextStrip.visibleIndices(selectionCount: 2, quoteCount: 2, visibleCount: 2), [1, 3])
        XCTAssertEqual(ComposerContextStrip.visibleIndices(selectionCount: 0, quoteCount: 3, visibleCount: 2), [1, 2])
    }
}
