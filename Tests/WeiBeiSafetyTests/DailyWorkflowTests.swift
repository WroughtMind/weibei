import Combine
import XCTest
import WeiBeiCore
@testable import WeiBei

@MainActor
final class DailyWorkflowTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testGraphSharesUnusedSpaceAndKeepsSelectedNeighbors() {
        func item(_ i: Int, _ kind: CourseRelationGraphItem.Kind) -> CourseRelationGraphItem {
            let id = "\(kind.rawValue)-\(i)"
            return .init(itemID: id, kind: kind, title: id, subtitle: "", kindLabel: "", symbolName: "")
        }
        for limit in [36, 72] {
            let sources = (0...limit).map { item($0, .material) }
            let notes = (0...limit).map { item($0, .note) }
            let subject = sources[limit].itemID
            func graph(_ materials: [CourseRelationGraphItem], _ notes: [CourseRelationGraphItem],
                       _ links: [NoteSourceLink] = [], query: String = "") -> CourseRelationGraphModel {
                .init(materials: materials, notes: notes, links: links, query: query,
                      selectedNoteID: nil, selectedMaterialID: subject, showsOnlyUnlinked: false, maxVisibleNodes: limit)
            }
            XCTAssertEqual(graph(Array(sources.dropLast()), []).materials.count, limit)
            XCTAssertEqual(graph(sources, []).materials.count, limit)
            XCTAssertEqual(graph([], notes).notes.count, limit)
            XCTAssertEqual(graph(sources, [notes[0]]).materials.count, limit - 1)
            XCTAssertEqual(graph(sources, [], query: subject).materials.map(\.itemID), [subject])
            let links = notes.suffix(limit / 2 + 1).map { NoteSourceLink(noteItemID: $0.itemID, sourceItemID: subject) }
            let model = graph(sources, notes, links)
            XCTAssertEqual(model.edges.count, links.count)
            XCTAssertEqual(model.visibleNodes.count, limit)
        }
    }

    func testOpeningPreliminaryChatTitleFindsMessagesAndHonorsDismissal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(workspaceDirectory: directory, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let messages = [AgentMessage(role: .user, text: "频率", source: nil),
                        AgentMessage(role: .assistant, text: "频率与周期", source: nil)]
        let session = StudySession(title: "频率", messageCount: messages.count)
        store.studySessions = [session]
        let url = StudySessionMessageFile.fileURL(sessionID: session.id, in: directory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StudySessionMessageFile.encoder().encode(PersistedStudySessionMessages(sessionID: session.id, messages: messages)).write(to: url)
        var initial: GlobalSearchHit?
        _ = await store.searchAllCourses(currentCourseID: nil, query: "频率", chatsOnly: true) { batch in initial = batch.hits.first }
        let title = try XCTUnwrap(initial)
        XCTAssertTrue(title.pendingHistory)
        let opened = expectation(description: "initial title resolves its first message")
        let subscription = store.$chatSearch.compactMap { $0?.messageID }.first().sink { _ in opened.fulfill() }
        defer { subscription.cancel() }
        store.openGlobalSearchHit(title, query: "频率")
        await fulfillment(of: [opened], timeout: 5)
        XCTAssertEqual(store.chatSearch?.messageIDs, messages.map(\.id))
        store.openGlobalSearchHit(title, query: "频率")
        store.chatSearch = nil
        let saved = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(saved)
        XCTAssertNil(store.chatSearch)
    }

    func testGlobalSearchRanksCurrentCourseBeforeLimitingAndReadsHistoryOffMain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(workspaceDirectory: directory, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let course = Course(title: "本课"), other = Course(title: "外课")
        store.courses = [course, other]
        let messages = [AgentMessage(role: .user, text: "如何理解极限", source: nil),
                        AgentMessage(role: .assistant, text: "极限的定义", source: nil)]
        let session = StudySession(title: "讨论", relatedCourseIDs: [other.id, course.id], messageCount: messages.count)
        let url = StudySessionMessageFile.fileURL(sessionID: session.id, in: directory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StudySessionMessageFile.encoder().encode(PersistedStudySessionMessages(sessionID: session.id, messages: messages)).write(to: url)
        store.studySessions = (0...100).map { StudySession(title: "极限 \($0)", messages: [messages[0]], courseID: other.id) } + [session]
        let top = await store.searchAllCourses(currentCourseID: course.id, query: "极限", resultLimit: 1)
        XCTAssertEqual(top.hits.first?.result.sessionID, session.id)
        let outcome = await store.searchAllCourses(currentCourseID: course.id, query: "极限", currentOnly: true, chatsOnly: true)
        XCTAssertEqual(outcome.hits.count, 1)
        XCTAssertEqual(outcome.hits.first?.result.matchedMessageIDs, messages.map(\.id))
        XCTAssertTrue(store.studySession(withID: session.id)?.messages.isEmpty == true)
        XCTAssertEqual(store.lastCourseHomeSearchRanOnMainThread, false)
        var first: GlobalSearchOutcome?
        let all = await store.searchAllCourses(currentCourseID: course.id, query: "极限", onProgress: { if first == nil { first = $0 } })
        XCTAssertEqual(first?.availability, .indexing)
        XCTAssertEqual(first?.hits.count, 101)
        XCTAssertEqual(all.hits.count, 102)
        XCTAssertEqual(all.hits.first?.result.sessionID, session.id)
        var match = ChatSearch(sessionID: session.id, query: "极限", messageIDs: messages.map(\.id))
        match.move(by: -1)
        XCTAssertEqual(match.messageID, messages.first?.id)
        match.move(by: 1)
        match.move(by: 1)
        XCTAssertEqual(match.messageID, messages.last?.id)
        try Data("broken".utf8).write(to: url)
        let missing = await store.searchAllCourses(currentCourseID: course.id, query: "极限", currentOnly: true)
        XCTAssertEqual(missing.availability, .unavailable)
        XCTAssertTrue(missing.hits.isEmpty)
    }

    func testConcurrentChatsKeepTheirQuestionStreamAndCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = WorkspaceStore(workspaceDirectory: root.appendingPathComponent("Workspace"), startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        store.modelName = "test-model"
        defer { store.selfCheckAgentResponder = nil; try? FileManager.default.removeItem(at: root) }
        let started = expectation(description: "Both requests reached their own responder")
        started.expectedFulfillmentCount = 2
        store.selfCheckAgentResponder = { request in
            let run = store.agentRun
            let replyID = try XCTUnwrap(run.activeAgentReplyMessageID), chatID = try XCTUnwrap(run.chatID)
            XCTAssertNil(store.agentStreaming.activityText)
            store.applyAgentProgress(.preparing, requestID: request.id, replyMessageID: replyID, chatID: chatID)
            XCTAssertNil(store.agentStreaming.activityText)
            store.applyAgentProgress(.usingTool("search", "资料甲"), requestID: request.id, replyMessageID: replyID, chatID: chatID)
            XCTAssertTrue(store.agentStreaming.activityText?.contains("资料甲") == true)
            store.applyAgentProgress(.text("片段：" + request.question, [], []), requestID: request.id,
                                     replyMessageID: replyID, chatID: chatID)
            XCTAssertNil(store.agentStreaming.activityText)
            started.fulfill()
            try await Task.sleep(for: .milliseconds(250))
            return StudyAgentReply(text: "回答：" + request.question)
        }
        let first = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.agentDraft = "问题甲"
        XCTAssertNil(store.askAgent())
        let second = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.agentDraft = "问题乙"
        XCTAssertNil(store.askAgent())
        XCTAssertNotEqual(first.id, second.id)
        await fulfillment(of: [started], timeout: 8)
        XCTAssertTrue(store.isAgentRunning(in: first.id))
        XCTAssertTrue(store.isAgentRunning(in: second.id))
        XCTAssertTrue(store.activateStudySession(first.id, expectedCourseID: nil, expectedScopeNeedsReview: false))
        XCTAssertEqual(store.agentStreaming.text, "片段：问题甲")
        store.cancelAgentRequest()
        let secondTask = store.agentRuns[second.id]?.agentRequestTask
        await store.waitForAgentRequestsToStop()
        await secondTask?.value
        let firstMessages = try XCTUnwrap(store.studySessions.first { $0.id == first.id }).messages
        let secondMessages = try XCTUnwrap(store.studySessions.first { $0.id == second.id }).messages
        XCTAssertEqual(firstMessages.first?.text, "问题甲")
        XCTAssertEqual(firstMessages.last?.completionState, .interrupted)
        XCTAssertTrue(firstMessages.last?.text.contains("片段：问题甲") == true)
        XCTAssertEqual(secondMessages.first?.text, "问题乙")
        XCTAssertEqual(secondMessages.last?.text, "回答：问题乙")
        XCTAssertNotEqual(secondMessages.last?.completionState, .interrupted)
        let stopping = expectation(description: "Both requests ready for app exit")
        stopping.expectedFulfillmentCount = 2
        store.selfCheckAgentResponder = { request in
            stopping.fulfill()
            try await Task.sleep(for: .seconds(10))
            return StudyAgentReply(text: request.question)
        }
        store.agentDraft = "退出甲"
        XCTAssertNil(store.askAgent())
        store.activateStudySession(second.id, expectedCourseID: nil, expectedScopeNeedsReview: false)
        store.agentDraft = "退出乙"
        XCTAssertNil(store.askAgent())
        await fulfillment(of: [stopping], timeout: 8)
        store.cancelAllAgentRequests()
        await store.waitForAgentRequestsToStop()
        XCTAssertFalse(store.studySessions.flatMap(\.messages).contains { $0.completionState == .generating })
        XCTAssertFalse(store.agentRuns.values.contains { $0.agentRequestTask != nil })
        let saved = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(saved)
    }

    func testBlankNoteSearchAndResumeAcrossLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(workspaceDirectory: root.appendingPathComponent("Workspace"), startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let library = root.appendingPathComponent("资料库")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try await store.configureCourseLibraryAsync(at: library)
        store.createBlankNotebookNote()
        let note = try XCTUnwrap(store.activeNoteItem)
        XCTAssertNil(store.notebookCreationDraft)
        XCTAssertEqual(store.focusedPane, .notes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(note.url).path))
        let initialText = "开头\n" + String(repeating: "正文 ", count: 80) + "共同搜索命中词"
        store.updateNote(initialText)
        await store.persistCurrentNoteAsync()
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(note.url), encoding: .utf8), initialText)
        let result = await store.searchAllCourses(currentCourseID: nil, query: "共同搜索命中词")
        XCTAssertEqual(result.hits.first?.result.itemID, note.id)
        XCTAssertTrue(result.hits.first?.result.matchedText?.contains("共同搜索命中词") == true)
        let firstAction = AgentReplyAction(kind: .writeNote, targetItemID: note.id, proposedMarkdown: "追加甲")
        let secondAction = AgentReplyAction(kind: .writeNote, targetItemID: note.id, proposedMarkdown: "追加乙")
        let firstReply = AgentMessage(role: .assistant, text: "甲", source: nil, actions: [firstAction])
        let secondReply = AgentMessage(role: .assistant, text: "乙", source: nil, actions: [secondAction])
        store.appendAgentMessage(firstReply)
        _ = store.createStudySession(courseID: nil)
        store.appendAgentMessage(secondReply)
        async let first: Void = store.confirmAgentReplyAction(messageID: firstReply.id, actionID: firstAction.id)
        async let second: Void = store.confirmAgentReplyAction(messageID: secondReply.id, actionID: secondAction.id)
        _ = await (first, second)
        let written = try String(contentsOf: XCTUnwrap(note.url), encoding: .utf8)
        XCTAssertTrue(written.contains("追加甲"))
        XCTAssertTrue(written.contains("追加乙"))
        XCTAssertTrue(written.contains("共同搜索命中词"))
        store.captureLastWork()
        let point = try XCTUnwrap(store.lastWork)
        XCTAssertEqual(point.noteID, note.id)
        let saved = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(saved)
        let reopened = WorkspaceStore(workspaceDirectory: root.appendingPathComponent("Workspace"), startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        XCTAssertFalse(reopened.showNotes)
        XCTAssertTrue(reopened.canContinueLastWork)
        reopened.continueLastWork()
        XCTAssertEqual(reopened.activeNoteItem?.id, note.id)
        XCTAssertTrue(reopened.showNotes)
        XCTAssertTrue(reopened.agentRuns.isEmpty)

        let reopenedSaved = await reopened.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(reopenedSaved)
        let previousWorkspace = ProcessInfo.processInfo.environment["WEIBEI_WORKSPACE_DIR"]
        setenv("WEIBEI_WORKSPACE_DIR", root.appendingPathComponent("Workspace").path, 1)
        defer {
            if let previousWorkspace {
                setenv("WEIBEI_WORKSPACE_DIR", previousWorkspace, 1)
            } else {
                unsetenv("WEIBEI_WORKSPACE_DIR")
            }
        }
        let defaultLaunch = WorkspaceStore()
        XCTAssertEqual(defaultLaunch.courseLibraryRootURL?.standardizedFileURL, library.standardizedFileURL)
        XCTAssertEqual(defaultLaunch.activeNoteItem?.id, note.id)
        XCTAssertTrue(defaultLaunch.showNotes)
        XCTAssertTrue(defaultLaunch.noteText.contains("共同搜索命中词"))
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(note.url), encoding: .utf8), written)
    }
}
