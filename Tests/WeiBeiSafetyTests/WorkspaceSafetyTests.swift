import Combine
import Darwin
import Foundation
import XCTest
import ZIPFoundation
@testable import WeiBei
import WeiBeiCore

final class WorkspaceSafetyTests: XCTestCase {
    private var asyncStoreFixture: (store: WorkspaceStore, root: URL)?

    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        precondition(Thread.isMainThread)
        asyncStoreFixture = MainActor.assumeIsolated {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("WorkspaceAsyncSafety-\(UUID().uuidString)")
            return (
                WorkspaceStore(
                    workspaceDirectory: root.appendingPathComponent("workspace", isDirectory: true),
                    startsAtBlankEntries: true,
                    startsCourseFileMaintenance: false
                ),
                root
            )
        }
    }

    override func tearDownWithError() throws {
        let root = asyncStoreFixture?.root
        asyncStoreFixture = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    @MainActor
    func testImportedFileIdentitySafety() throws {
        try ImportedIdentitySelfCheck.run()
    }

    @MainActor
    func testCourseProjectDataSafety() throws {
        try CourseProjectRootSelfCheck.run()
    }

    @MainActor
    func testAgentReadsDiscoveredCourseMaterial() throws {
        let root = makeTempRoot("WeiBeiAgentSource")
        let library = root.appendingPathComponent("资料库")
        let materialDir = library.appendingPathComponent("经济学机制设计与应用/文稿")
        try FileManager.default.createDirectory(at: materialDir, withIntermediateDirectories: true)
        let body = "Plurality winner: A; Condorcet winner: B; Ranked-choice winner: C"
        try Data(body.utf8).write(to: materialDir.appendingPathComponent("02 Voting.txt"))

        let store = makeStore(at: root.appendingPathComponent("workspace"))
        try store.configureCourseLibrary(at: library)
        let courseIndex = try XCTUnwrap(store.courses.firstIndex { $0.title == "经济学机制设计与应用" })
        let courseID = store.courses[courseIndex].id
        let itemIndex = try XCTUnwrap(store.importedItems.firstIndex { $0.title == "02 Voting" })
        let item = store.importedItems[itemIndex]
        let cachedRootIdentity = try XCTUnwrap(store.courses[courseIndex].sourceRootIdentity)
        let cachedFileIdentity = try XCTUnwrap(item.importedFileIdentity)
        store.selectedItemID = item.id
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(item.url), encoding: .utf8), body)

        for (rootIdentity, fileIdentity) in [
            (cachedRootIdentity, cachedFileIdentity), (nil, cachedFileIdentity),
            (cachedRootIdentity, nil), (nil, nil)
        ] {
            store.courses[courseIndex].sourceRootIdentity = rootIdentity
            store.importedItems[itemIndex].importedFileIdentity = fileIdentity
            for scope in [courseID, nil] {
                let read = try store.agentHostReadForSelfCheck(courseID: scope, itemID: item.id)
                XCTAssertTrue(read.items.contains { $0.item.id == item.id && $0.item.searchText.contains(body) })
                let map = try store.agentHostMapForSelfCheck(courseID: scope)
                XCTAssertTrue(map.items.contains { $0.item.id == item.id })
                let search = try store.agentHostSearchForSelfCheck(courseID: scope, query: "Condorcet")
                XCTAssertEqual(search.items.map(\.item.id), [item.id])
            }
        }
        store.discoverTopLevelCourseFolders()
        XCTAssertNotNil(store.courses[courseIndex].sourceRootIdentity)
    }

    @MainActor
    func testFileRevisionTracksContentAcrossAtomicSave() throws {
        for isCommon in [true, false] {
            let (root, _, store) = try makeLibraryStore("WeiBeiContentRevision")
            let source = root.appendingPathComponent("讲义.txt")
            let contents = Data("原文摘录的位置不变".utf8)
            try contents.write(to: source)
            let courseID = try store.createCourseInLibrary(title: "课程")
            let itemID = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material).item.id
            if isCommon { try store.promoteCourseOwnedItemToCommonForSelfCheck(itemID: itemID) }

            let original = try XCTUnwrap(store.importedItems.first { $0.id == itemID })
            let target = try XCTUnwrap(original.url)
            XCTAssertNotNil(original.contentDigest)

            try contents.write(to: target, options: .atomic)
            try store.reconcileCourseFilesForSelfCheck()
            let saved = try XCTUnwrap(store.importedItems.first { $0.id == itemID })
            XCTAssertNotEqual(saved.importedFileIdentity, original.importedFileIdentity)
            XCTAssertEqual(saved.contentDigest, original.contentDigest)
            XCTAssertEqual(saved.contentRevision, original.contentRevision, "相同内容的原子保存不应让原文摘录失效")

            let renamed = target.deletingLastPathComponent().appendingPathComponent("讲义改名.txt")
            try FileManager.default.moveItem(at: target, to: renamed)
            try store.reconcileCourseFilesForSelfCheck()
            let moved = try XCTUnwrap(store.importedItems.first { $0.id == itemID })
            XCTAssertEqual(moved.url, renamed)
            XCTAssertEqual(moved.contentRevision, original.contentRevision)

            try Data("原文已经发生修改".utf8).write(to: renamed, options: .atomic)
            try store.reconcileCourseFilesForSelfCheck()
            let edited = try XCTUnwrap(store.importedItems.first { $0.id == itemID })
            XCTAssertNotEqual(edited.contentDigest, original.contentDigest)
            XCTAssertEqual(edited.contentRevision, original.contentRevision + 1)
        }
    }

    @MainActor
    func testOfficeCourseImportExportAndReopen() throws {
        let (root, _, store) = try makeLibraryStore("WeiBeiOfficeCourse")
        let destination = root.appendingPathComponent("接收资料库")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let courseID = try store.createCourseInLibrary(title: "Office 课程")
        let otherCourseID = try store.createCourseInLibrary(title: "共享课程")

        var originals: [String: (StudyItemKind, Data)] = [:]
        for kind in [StudyItemKind.docx, .pptx] {
            let data = try makeMinimalOfficeArchive(kind: kind)
            let source = root.appendingPathComponent("课程.\(kind.rawValue)")
            try data.write(to: source)
            let item = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material).item
            XCTAssertEqual(item.kind, kind)
            originals[item.id] = (kind, data)
            // The same format check also protects common material references.
            try store.shareCourseOwnedItemForSelfCheck(itemID: item.id, withCourseID: otherCourseID)
        }
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let exportedRoot = destination.appendingPathComponent("导出课程")
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseID, to: exportedRoot)
        let exportedState = try JSONDecoder().decode(
            CoursePortableState.self,
            from: Data(contentsOf: exportedRoot.appendingPathComponent(".weibei/course-state.json"))
        )
        XCTAssertEqual(Set(exportedState.items.map(\.itemID)), Set(originals.keys))

        let reopened = makeStore(at: root.appendingPathComponent("reopened"))
        try reopened.configureCourseLibrary(at: destination)
        XCTAssertEqual(try reopened.adoptCourseFolder(at: exportedRoot, title: "Office 课程"), courseID)
        for (id, original) in originals {
            let item = try XCTUnwrap(
                reopened.importedItems.first { $0.id == id },
                "expected \(id); restored \(reopened.importedItems.map { $0.id + ":" + $0.kind.rawValue })"
            )
            XCTAssertEqual(item.kind, original.0)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.url)), original.1)
            XCTAssertEqual(try OfficeDocumentText.sections(in: original.1, kind: item.kind).first?.text, "课程原文")
        }
        XCTAssertTrue(reopened.flushPendingWorkspaceSave())
    }

    @MainActor
    func testPortableCourseStateRetryUsesFolderTruth() throws {
        try CourseProjectRootSelfCheck.runPortableCourseStateRetryOnly()
    }

    @MainActor
    func testBackgroundWorkspacePersistence() throws {
        try CourseProjectRootSelfCheck.runBackgroundWorkspacePersistenceOnly()
    }

    @MainActor
    func testFirstWorkspaceSaveFailureIsVisible() throws {
        let store = makeStore(at: makeTempRoot("WeiBeiWorkspaceFailure")) { _, _ in
            throw NSError(domain: "底层写盘原因", code: 1, userInfo: [NSLocalizedDescriptionKey: "/private/secret 写失败"])
        }
        store.noteText = "尚未写入的正文"

        XCTAssertFalse(store.flushPendingWorkspaceSave())
        XCTAssertEqual(store.noteText, "尚未写入的正文")
        XCTAssertEqual(store.workspaceSaveFailure?.kind, .workspaceChangesUnwritten)
        XCTAssertEqual(store.lastPersistState, .failed)
        XCTAssertFalse(store.workspaceSaveError?.contains("/private/secret") == true)
    }

    @MainActor
    func testRetryingCourseMemoryEditKeepsTheNewTextAcrossBothCopiesAndReopen() async throws {
        let directory = makeTempRoot("WeiBeiMemoryRetry")
        let library = directory.appendingPathComponent("Library", isDirectory: true)
        let workspace = directory.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let writes = SnapshotSaveSwitch(failsBeforeWrite: false)
        func open() -> WorkspaceStore {
            WorkspaceStore(workspaceDirectory: workspace,
                           courseSecurityScopeStarter: { $0.resolvingSymlinksInPath().standardizedFileURL == library.resolvingSymlinksInPath().standardizedFileURL },
                           courseSecurityScopeStopper: { _ in },
                           workspaceSnapshotWriter: { try writes.write($0, to: $1) },
                           startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        }
        let store = open()
        try await store.configureCourseLibraryAsync(at: library)
        let id = try await store.createCourseInLibraryAsync(title: "复习")
        let scope = LearningMemoryScope.course(id)
        let memory = LearningMemoryEntry(kind: .confusion, text: "旧内容", evidence: "原文", origin: .agentInference)
        store.learningMemoryStates = [ScopedLearningMemoryState(scope: scope, revision: 1, entries: [memory])]
        let initial = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(initial)
        let file = try XCTUnwrap(store.courseRootURL(for: id)).appendingPathComponent(".weibei/course-state.json")
        let original = try Data(contentsOf: file)
        writes.preventWrites()
        let edited = await store.updateLearningMemory(memory.id, in: scope, kind: .progress, text: "新内容")
        XCTAssertFalse(edited)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(store.learningMemoryEntries(in: scope).first?.text, "新内容")
        writes.allowWrites()
        let retried = await store.updateLearningMemory(memory.id, in: scope, kind: .progress, text: "新内容")
        XCTAssertTrue(retried)
        let portable = try JSONDecoder().decode(CoursePortableState.self, from: Data(contentsOf: file))
        XCTAssertEqual(portable.learningMemoryState?.entries.first?.text, "新内容")
        let reopened = open()
        XCTAssertNil(reopened.importantOperationError)
        XCTAssertEqual(reopened.courseRootURL(for: id), store.courseRootURL(for: id))
        XCTAssertEqual(reopened.learningMemoryEntries(in: scope).first?.text, "新内容")
    }

    @MainActor
    func testPersistStateTracksPendingFailedAndRetryRecovery() async throws {
        let saveSwitch = SnapshotSaveSwitch(failsBeforeWrite: true)
        let store = makeStore(at: makeTempRoot("WeiBeiPersistState")) { try saveSwitch.write($0, to: $1) }
        let pendingItem = StudyItem(
            id: "pending-note", title: "草稿", subtitle: "draft.md",
            kind: .markdown, urlPath: nil, isSample: false, isNotebookNote: true
        )
        store.pendingNotePersistenceByItemID[pendingItem.id] = WorkspaceStore.PendingNotePersistence(item: pendingItem, markdown: "debounce")
        XCTAssertEqual(store.lastPersistState, .pending)
        store.pendingNotePersistenceByItemID.removeAll()
        XCTAssertEqual(store.lastPersistState, .saved)

        store.noteText = "尚未写入的正文"
        let saved = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertFalse(saved)
        XCTAssertEqual(store.noteText, "尚未写入的正文")
        XCTAssertEqual(store.lastPersistState, .failed)
        XCTAssertEqual(store.workspaceSaveFailure?.kind, .workspaceChangesUnwritten)

        saveSwitch.allowWrites()
        let retried = await store.retryWorkspaceSave()
        XCTAssertTrue(retried)
        XCTAssertEqual(store.noteText, "尚未写入的正文")
        XCTAssertEqual(store.lastPersistState, .saved)
        XCTAssertNil(store.workspaceSaveFailure)
    }

    @MainActor
    func testNativeAgentRejectsAndRollsBackWhenWorkspaceWriteFails() throws {
        let root = makeTempRoot("WeiBeiNativePersist")
        let saveSwitch = SnapshotSaveSwitch(failsBeforeWrite: false)
        let store = makeStore(at: root.appendingPathComponent("workspace")) { try saveSwitch.write($0, to: $1) }
        let library = root.appendingPathComponent("资料库")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "真实回执课")
        let session = try XCTUnwrap(store.createStudySession(courseID: courseID))
        _ = try store.appendPortableCourseMessageForSelfCheck(courseID: courseID, text: "回滚前已保存的问题")
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let target = WorkspaceStore.AgentConversationTarget(sessionID: session.id, workingDirectory: root, courseID: courseID)
        let learningBefore = store.makeLearningContext(target: target)
        let profileBefore = store.refreshCourseProfileContext(target: target)

        saveSwitch.armNextPostWriteFailure()
        let learningReceipt = try store.waitForCourseFileOperation {
            await store.persistNativeLearningUpdate(
                StudyAgentLearningUpdate(
                    contextRevision: "test-context",
                    memoryRevision: learningBefore.memoryRevision,
                    entries: [StudyAgentMemoryUpdateEntry(
                        kind: .confusion, text: "还不理解费雪方程",
                        evidence: "[用户：本轮] 我还不理解费雪方程", origin: .userStatement
                    )]
                ),
                expectedContextRevision: "test-context", expectedUserQuestion: "我还不理解费雪方程",
                target: target, messageID: UUID()
            )
        }
        saveSwitch.armNextPostWriteFailure()
        let profileReceipt = try store.waitForCourseFileOperation {
            await store.persistNativeCourseProfileUpdate(
                StudyAgentCourseProfileUpdate(
                    contextRevision: "test-context",
                    profileRevision: profileBefore.revision,
                    checkpoint: "userRequested",
                    entries: [StudyAgentCourseProfileUpdateEntry(kind: .concept, text: "用户自述：还没有掌握费雪方程")]
                ),
                expectedContextRevision: "test-context", target: target
            )
        }

        XCTAssertFalse(learningReceipt.accepted)
        XCTAssertFalse(profileReceipt.accepted)
        XCTAssertEqual(store.makeLearningContext(target: target), learningBefore)
        XCTAssertEqual(store.refreshCourseProfileContext(target: target), profileBefore)
        let reopened = makeStore(at: root.appendingPathComponent("workspace"), startsAtBlankEntries: false)
        XCTAssertEqual(reopened.makeLearningContext(target: target), learningBefore)
        XCTAssertEqual(reopened.refreshCourseProfileContext(target: target), profileBefore)
    }

    @MainActor
    func testSharedConversionRejectsConcurrentPortableState() throws {
        try CourseProjectRootSelfCheck.runSharedConversionConflictOnly()
    }

    @MainActor
    func testSharedRemovalCleanupFailureIsTruthful() throws {
        try CourseProjectRootSelfCheck.runSharedRemovalCleanupFailureOnly()
    }

    @MainActor
    func testAgentSelectionPreservesFullText() {
        let store = makeStore(at: makeTempRoot("WeiBeiFullSelection"))
        store.interfaceLanguage = .chinese
        let selection = String(repeating: "作者先交代事实，再比较两种解释，并用反例说明结论成立的边界。", count: 120)

        store.showAgent = true
        store.updateSelection(selection, source: .document, ownerTitle: "课堂原文")

        XCTAssertEqual(store.selectionContext?.text, selection)
        XCTAssertEqual(store.selectionAttachments.first?.text, selection)
        XCTAssertEqual(store.agentSelectionText, "片段 1（来源：课堂原文）：\n\(selection)")
    }

    @MainActor
    func testAgentSelectionKeepsIndependentFragments() {
        let store = makeStore(at: makeTempRoot("WeiBeiSelectionFragments"))
        store.interfaceLanguage = .chinese
        let selections = (1...12).map {
            SelectionContext(text: "课堂摘录 \($0)", source: .document, ownerTitle: "资料 \($0)")
        }
        selections.forEach { store.addSelectionAttachment($0) }

        let expected = selections.enumerated()
            .map { "片段 \($0.offset + 1)（来源：\($0.element.ownerTitle)）：\n\($0.element.text)" }
            .joined(separator: "\n\n")
        XCTAssertEqual(store.agentSelectionText, expected)
    }

    @MainActor
    func testSelectionRemarkHistoryKeepsOlderRecordsAndPersistsThem() throws {
        let root = makeTempRoot("WeiBeiSelectionRemarks")
        let store = makeStore(at: root)
        let existing = (0..<200).map {
            SelectionRemarkRecord(selectionText: "旧札记原文 \($0)", remarkText: "旧札记 \($0)", source: .document, ownerTitle: "课堂资料")
        }
        store.selectionRemarkRecords = existing
        store.selectionContext = SelectionContext(text: "新札记原文", source: .document, ownerTitle: "课堂资料")

        XCTAssertTrue(saveRemark("新札记", in: store))
        XCTAssertEqual(store.selectionRemarkRecords.count, 201)
        XCTAssertEqual(store.selectionRemarkRecords.last?.id, existing.last?.id)
        XCTAssertTrue(selectionRemarkMarksJSON(store.selectionRemarkRecords).contains(existing.last!.id.uuidString))

        let reopened = makeStore(at: root, startsAtBlankEntries: false)
        XCTAssertEqual(reopened.selectionRemarkRecords.map(\.id), store.selectionRemarkRecords.map(\.id))
    }

    @MainActor
    func testSelectionAskHistoryKeepsOlderThreads() throws {
        let store = makeStore(at: makeTempRoot("WeiBeiSelectionAsks"))
        let existing = (0..<80).map {
            SelectionAskThread(selectionText: "旧问题选区 \($0)", source: .document, ownerTitle: "课堂资料")
        }
        store.selectionAskThreads = existing

        _ = try store.beginOrReuseSelectionAskThread(
            for: SelectionContext(text: "新问题选区", source: .document, ownerTitle: "课堂资料")
        )
        XCTAssertEqual(store.selectionAskThreads.count, 81)
        XCTAssertEqual(store.selectionAskThreads.last?.id, existing.last?.id)
    }

    @MainActor
    func testGlobalMemoryDedupKeepsIdentifierAndRevision() async throws {
        let fixture = try XCTUnwrap(asyncStoreFixture)
        let store = fixture.store
        let session = try XCTUnwrap(store.createStudySession(courseID: nil))
        let target = WorkspaceStore.AgentConversationTarget(sessionID: session.id, workingDirectory: fixture.root, courseID: nil)
        var update = StudyAgentLearningUpdate(
            contextRevision: "r1",
            memoryRevision: store.makeLearningContext(target: target).memoryRevision,
            entries: [StudyAgentMemoryUpdateEntry(
                kind: .preference, text: "喜欢先举例",
                evidence: "[用户：本轮] 我一直喜欢先举例", origin: .userStatement
            )]
        )
        let first = await store.persistNativeLearningUpdate(
            update, expectedContextRevision: "r1", expectedUserQuestion: "我一直喜欢先举例", target: target, messageID: UUID()
        )
        XCTAssertEqual(first.status, .saved, first.message)

        let before = store.makeLearningContext(target: target)
        update.memoryRevision = before.memoryRevision
        let second = await store.persistNativeLearningUpdate(
            update, expectedContextRevision: "r1", expectedUserQuestion: "我一直喜欢先举例", target: target, messageID: UUID()
        )
        XCTAssertEqual(second.status, .unchanged, second.message)
        XCTAssertEqual(first.memoryUpdate?.memoryIDs, second.memoryUpdate?.memoryIDs)
        XCTAssertEqual(store.makeLearningContext(target: target).memoryRevision, before.memoryRevision)
        XCTAssertEqual(store.makeLearningContext(target: target).memories.count, 1)

        update.memoryRevision = 0
        let conflict = await store.persistNativeLearningUpdate(
            update, expectedContextRevision: "r1", expectedUserQuestion: "我一直喜欢先举例", target: target, messageID: UUID()
        )
        XCTAssertEqual(conflict.status, .rejected)
        XCTAssertTrue(conflict.message.contains("重新读取"))
    }

    @MainActor
    func testLearningContextIncludesEverySavedMemory() throws {
        let root = makeTempRoot("WeiBeiLearningContext")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let courseID = UUID()
        let memories = (0...200).map {
            LearningMemoryEntry(kind: .summary, text: "学习记忆 \($0)", evidence: "[用户：历史] 学习记忆 \($0)", origin: .userStatement)
        }
        let snapshot = PersistedWorkspace(
            courses: [Course(id: courseID, title: "课程")],
            learningMemoryStates: [ScopedLearningMemoryState(scope: .course(courseID), revision: 1, entries: memories)],
            learningMemoryScopeMigrationVersion: 1
        )
        try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent("workspace.json"), options: .atomic)

        let store = makeStore(at: root, startsAtBlankEntries: false)
        let context = store.makeLearningContext(
            target: WorkspaceStore.AgentConversationTarget(sessionID: UUID(), workingDirectory: root, courseID: courseID)
        )
        XCTAssertEqual(context.memories.count, memories.count)
        XCTAssertEqual(Set(context.memories.map(\.id)), Set(memories.map(\.id)))
    }

    @MainActor
    func testCourseProfileKeepsFullTextBeyondPreviousEntryBoundary() async throws {
        // 落盘回执要求课程携带状态真实写入，夹具必须有真实课程根目录。
        let (root, store, courseID) = try await makeAsyncCourseFixture()
        let target = WorkspaceStore.AgentConversationTarget(sessionID: UUID(), workingDirectory: root, courseID: courseID)
        let seedReceipt = await store.persistNativeCourseProfileUpdate(
            StudyAgentCourseProfileUpdate(
                contextRevision: "course-profile-seed",
                profileRevision: store.refreshCourseProfileContext(target: target).revision,
                checkpoint: "userRequested",
                entries: (0..<200).map { StudyAgentCourseProfileUpdateEntry(kind: .concept, text: "用户自述：已有认识 \($0)") }
            ),
            expectedContextRevision: "course-profile-seed", target: target
        )
        XCTAssertTrue(seedReceipt.accepted, seedReceipt.message)
        XCTAssertEqual(store.courseKnowledgeProfiles.first?.entries.count, 200)

        let fullText = "用户自述：" + String(repeating: "这段课程认识需要完整保存。", count: 100)
        let receipt = await store.persistNativeCourseProfileUpdate(
            StudyAgentCourseProfileUpdate(
                contextRevision: "course-profile-full-text",
                profileRevision: store.refreshCourseProfileContext(target: target).revision,
                checkpoint: "userRequested",
                entries: [StudyAgentCourseProfileUpdateEntry(kind: .concept, text: fullText)]
            ),
            expectedContextRevision: "course-profile-full-text", target: target
        )
        XCTAssertTrue(receipt.accepted, receipt.message)
        XCTAssertEqual(store.courseKnowledgeProfiles.first?.entries.count, 201)
        XCTAssertEqual(store.courseKnowledgeProfiles.first?.entries.last?.text, fullText)
    }

    @MainActor
    func testBulkLearningMemoryUpdatesAndResolutionsSurviveReopening() async throws {
        let fixture = try XCTUnwrap(asyncStoreFixture)
        let store = fixture.store
        let session = try XCTUnwrap(store.createStudySession(courseID: nil))
        let target = WorkspaceStore.AgentConversationTarget(sessionID: session.id, workingDirectory: fixture.root, courseID: nil)
        let question = "请记录这些学习目标"
        let goals = (1...13).map { "学习目标 \($0)" }
        let created = await store.persistNativeLearningUpdate(
            StudyAgentLearningUpdate(
                contextRevision: "bulk-memory",
                memoryRevision: store.makeLearningContext(target: target).memoryRevision,
                entries: goals.map {
                    StudyAgentMemoryUpdateEntry(kind: .goal, text: $0, evidence: "[用户：本轮] \(question)", origin: .userStatement)
                }
            ),
            expectedContextRevision: "bulk-memory", expectedUserQuestion: question, target: target, messageID: UUID()
        )
        XCTAssertTrue(created.accepted, created.message)
        let memoryIDs = try XCTUnwrap(created.memoryUpdate?.memoryIDs)
        XCTAssertEqual(memoryIDs.count, goals.count)

        let reopened = makeStore(at: fixture.root.appendingPathComponent("workspace"))
        let saved = reopened.learningMemoryEntries(in: .global)
        XCTAssertEqual(Set(saved.map(\.text)), Set(goals))
        XCTAssertEqual(Set(saved.map(\.id)), Set(memoryIDs))
        XCTAssertTrue(saved.allSatisfy { $0.status == .active })

        let resolved = await reopened.persistNativeLearningUpdate(
            StudyAgentLearningUpdate(
                contextRevision: "resolve-bulk-memory",
                memoryRevision: reopened.makeLearningContext(target: target).memoryRevision,
                resolutions: saved.map {
                    StudyAgentMemoryResolution(memoryID: $0.id.uuidString, text: $0.text, evidence: "[用户：本轮] 这些学习目标都已完成")
                }
            ),
            expectedContextRevision: "resolve-bulk-memory", expectedUserQuestion: "这些学习目标都已完成", target: target, messageID: UUID()
        )
        XCTAssertTrue(resolved.accepted, resolved.message)
        XCTAssertEqual(Set(resolved.memoryUpdate?.memoryIDs ?? []), Set(memoryIDs))

        let restored = makeStore(at: fixture.root.appendingPathComponent("workspace"))
        let completed = restored.learningMemoryEntries(in: .global)
        XCTAssertEqual(Set(completed.map(\.id)), Set(memoryIDs))
        XCTAssertEqual(Set(completed.map(\.text)), Set(goals))
        XCTAssertTrue(completed.allSatisfy { $0.status == .resolved && $0.resolutionEvidence != nil })
    }

    @MainActor
    func testLearningUpdateKeepsFullSessionSummaryAndNextSteps() async throws {
        // 落盘回执要求课程携带状态真实写入，夹具必须有真实课程根目录。
        let (root, store, courseID) = try await makeAsyncCourseFixture()
        let session = try XCTUnwrap(store.createStudySession(courseID: courseID))
        let target = WorkspaceStore.AgentConversationTarget(sessionID: session.id, workingDirectory: root, courseID: courseID)
        let summary = String(repeating: "完整会话摘要。", count: 400)
        let next = (1...5).map { "完整下一步 \($0) " + String(repeating: "内容", count: 180) }
        let receipt = await store.persistNativeLearningUpdate(
            StudyAgentLearningUpdate(
                contextRevision: "session-summary-full-text",
                memoryRevision: store.makeLearningContext(target: target).memoryRevision,
                sessionSummary: summary,
                suggestedNext: [],
                entries: [
                    StudyAgentMemoryUpdateEntry(kind: .progress, text: "用户要求记录当前进度", evidence: "[用户：本轮] 请记录当前进度", origin: .userStatement),
                    StudyAgentMemoryUpdateEntry(kind: .nextStep, text: next[0], evidence: "[用户：本轮] 请记录当前进度", origin: .userStatement)
                ]
            ),
            expectedContextRevision: "session-summary-full-text", expectedUserQuestion: "请记录当前进度",
            target: target, messageID: UUID()
        )
        XCTAssertTrue(receipt.accepted, receipt.message)
        XCTAssertEqual(store.studySessions.first { $0.id == session.id }?.summary, summary)
        // 下一步通过 nextStep 记忆条目完整持久化；flow.suggestedNext 死链已删。
        let nextStepEntry = store.learningMemoryEntries(in: .course(courseID)).first { $0.kind == .nextStep }
        XCTAssertEqual(nextStepEntry?.text, next[0])
    }

    @MainActor
    func testAgentStreamingStateDoesNotInvalidateWorkspaceStore() {
        let store = makeStore(at: makeTempRoot("WeiBeiStreamingState"))
        var workspaceChanges = 0
        var streamingChanges = 0
        let workspaceObs = store.objectWillChange.sink { workspaceChanges += 1 }
        let streamingObs = store.agentStreaming.objectWillChange.sink { streamingChanges += 1 }

        store.agentStreaming.text = "第一段"
        store.agentStreaming.activityText = "正在组织回答"

        XCTAssertEqual(workspaceChanges, 0)
        XCTAssertEqual(streamingChanges, 2)
        withExtendedLifetime((workspaceObs, streamingObs)) {}
    }

    @MainActor
    func testManualSessionTitlePersistsAndSurvivesFirstQuestionNaming() throws {
        let firstQuestion = AgentMessage(role: .user, text: "请帮我解释利率为什么变化", source: nil)
        let root = makeTempRoot("WeiBeiSessionTitle")
        let store = makeStore(at: root)
        let session = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.messages = [firstQuestion]
        store.syncActiveStudySession(titleSeed: firstQuestion.text)
        XCTAssertTrue(store.renameStudySession(session.id, title: "我的利率课"))
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let reopened = makeStore(at: root, startsAtBlankEntries: false)
        XCTAssertTrue(reopened.activateStudySession(session.id, expectedCourseID: nil, expectedScopeNeedsReview: false))
        reopened.messages = [firstQuestion]
        reopened.syncActiveStudySession(titleSeed: firstQuestion.text)
        let reopenedSession = try XCTUnwrap(reopened.activeStudySession)
        XCTAssertEqual(reopenedSession.title, "我的利率课")
        XCTAssertTrue(reopenedSession.titleSetByUser)
    }

    @MainActor
    func testSemanticSessionTitleOnlyReplacesFirstTurnFallback() throws {
        let firstQuestion = AgentMessage(role: .user, text: "请帮我解释利率为什么变化", source: nil)
        let secondQuestion = AgentMessage(role: .user, text: "再举个例子", source: nil)

        XCTAssertEqual(WorkspaceStore.semanticSessionTitle(from: "利率变化机制", replacing: firstQuestion.text, messages: [firstQuestion]), "利率变化机制")
        XCTAssertNil(WorkspaceStore.semanticSessionTitle(from: "利率变化机制", replacing: "用户手动命名", messages: [firstQuestion]))
        XCTAssertEqual(WorkspaceStore.semanticSessionTitle(from: "利率变化机制", replacing: firstQuestion.text, messages: [firstQuestion, secondQuestion]), "利率变化机制")
        XCTAssertNil(WorkspaceStore.semanticSessionTitle(from: "WeiBei", replacing: firstQuestion.text, messages: [firstQuestion]))
        XCTAssertNil(WorkspaceStore.semanticSessionTitle(from: "利率变化机制", replacing: firstQuestion.text, messages: [firstQuestion], titleSetByUser: true))

        let root = makeTempRoot("WeiBeiSemanticTitle")
        let store = makeStore(at: root)
        let session = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.messages = [firstQuestion]
        store.syncActiveStudySession(titleSeed: firstQuestion.text)
        XCTAssertTrue(store.applySemanticSessionTitle("利率变化机制", to: session.id))
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let reopened = makeStore(at: root, startsAtBlankEntries: false)
        XCTAssertEqual(reopened.studySessions.first(where: { $0.id == session.id })?.title, "利率变化机制")
        XCTAssertEqual(reopened.studySessions.first(where: { $0.id == session.id })?.titleSetByUser, false)
    }

    func testReaderSearchResultNavigationAndContext() {
        XCTAssertEqual(ReaderSearch.matchIndex(current: -1, step: 1, count: 3), 0)
        XCTAssertEqual(ReaderSearch.matchIndex(current: -1, step: -1, count: 3), 2)
        XCTAssertEqual(ReaderSearch.matchIndex(current: 0, step: -1, count: 3), 2)
        XCTAssertEqual(ReaderSearch.matchIndex(current: 2, step: 1, count: 3), 0)
        XCTAssertEqual(ReaderSearch.matchIndex(current: 0, step: 1, count: 0), 0)

        let text = String(repeating: "前文", count: 40) + "购买 A\n接着购买 B" + String(repeating: "后文", count: 40)
        let preview = ReaderSearch.preview(in: text, around: (text as NSString).range(of: "购买 B"))
        XCTAssertTrue(preview.contains("购买 B"))
        XCTAssertFalse(preview.contains("\n"))
        XCTAssertTrue(preview.hasPrefix("…"))
        XCTAssertTrue(preview.hasSuffix("…"))
        XCTAssertEqual(ReaderSearch.preview(in: text, around: NSRange(location: NSNotFound, length: 0)), "")

        let adjacent = "购买 A，购买 B；购买 C"
        let matches = ReaderSearch.matches(in: adjacent, query: "购买")
        XCTAssertEqual(matches.count, 3)
        for match in matches {
            let snippet = ReaderSearch.snippet(in: adjacent, around: match)
            XCTAssertEqual((snippet.text as NSString).substring(with: snippet.matchRange), "购买")
        }
        let pdfTextLayer = "评价是否真实、是否足够多。\n.\n.\n.\n.\n平台经济学"
        let pdfSnippet = ReaderSearch.snippet(in: pdfTextLayer, around: (pdfTextLayer as NSString).range(of: "真实"))
        XCTAssertFalse(pdfSnippet.text.contains(". ."))
        XCTAssertEqual((pdfSnippet.text as NSString).substring(with: pdfSnippet.matchRange), "真实")
        XCTAssertEqual(ReaderSearch.matches(in: "苹果 APPLE", query: "apple").count, 1)
    }

    func testCommandFFindsAndCommandBRemainsAnEditingShortcut() {
        XCTAssertEqual(AppShortcutCatalog.action(matching: AppShortcutChord(key: "f", modifiers: .command), overrides: [:]), .searchInMaterial)
        XCTAssertNil(AppShortcutCatalog.action(matching: AppShortcutChord(key: "b", modifiers: .command), overrides: [:]))
    }

    func testStoredShortcutConflictIsPreservedAndNotExecutable() throws {
        let defaults = UserDefaults.standard
        let original = defaults.data(forKey: AppShortcutCatalog.defaultsKey)
        defer {
            if let original { defaults.set(original, forKey: AppShortcutCatalog.defaultsKey) }
            else { defaults.removeObject(forKey: AppShortcutCatalog.defaultsKey) }
        }
        let conflict = AppShortcutID.newConversation.defaultChord
        defaults.set(try JSONEncoder().encode([AppShortcutID.courseIndex.rawValue: conflict]), forKey: AppShortcutCatalog.defaultsKey)

        let loaded = AppShortcutCatalog.loadOverrides()
        XCTAssertEqual(loaded[.courseIndex], conflict)
        XCTAssertNil(AppShortcutCatalog.action(matching: conflict, overrides: loaded))
        XCTAssertNil(AppShortcutCatalog.executableChord(for: .courseIndex, overrides: loaded))
        XCTAssertNil(AppShortcutCatalog.executableChord(for: .newConversation, overrides: loaded))
    }

    @MainActor
    func testOpeningWorkspacePreservesMarkdownDraftLineBreaks() throws {
        let root = makeTempRoot("WeiBeiMarkdownBreaks")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let markdown = "前文\n- <br />示例"
        try JSONEncoder().encode(PersistedWorkspace(notesByItemID: ["draft": markdown]))
            .write(to: root.appendingPathComponent("workspace.json"))

        let store = makeStore(at: root, startsAtBlankEntries: false)
        XCTAssertEqual(store.notesByItemID["draft"], markdown)
    }

    @MainActor
    func testPaneAndInteractionStateDoNotInvalidateWorkspaceStore() {
        let store = makeStore(at: makeTempRoot("WeiBeiPaneState"))
        var workspaceChanges = 0
        var paneChanges = 0
        var interactionChanges = 0
        let workspaceObs = store.objectWillChange.sink { workspaceChanges += 1 }
        let paneObs = store.paneState.objectWillChange.sink { paneChanges += 1 }
        let interactionObs = store.interaction.objectWillChange.sink { interactionChanges += 1 }

        store.showReader = false
        store.showAgent = false
        store.showNotes = true
        store.paneState.setDocumentPanes(reader: store.showReader, agent: true, notes: true)
        store.focusedPane = .agent
        store.focusRequest += 1
        store.showDocumentSearch = true

        store.selectionContext = SelectionContext(text: "选区", source: .document, ownerTitle: "资料")
        store.pinnedFloatingAgent = true
        store.keepFloatingSelectionForAnswer = true
        store.agentSurface = .selectionFloat
        store.selectionAnchor = SelectionPopoverAnchor(x: 12, y: 24)

        XCTAssertEqual(workspaceChanges, 0, "pane/interaction chrome must not forward to WorkspaceStore")
        XCTAssertGreaterThan(paneChanges, 0)
        XCTAssertGreaterThan(interactionChanges, 0)
        // A multi-pane update batches notes and agent into one publish (not two).
        let beforeRight = paneChanges
        store.paneState.setDocumentPanes(reader: store.showReader, agent: false, notes: false)
        XCTAssertEqual(paneChanges, beforeRight + 1)
        withExtendedLifetime((workspaceObs, paneObs, interactionObs)) {}
    }

    // MARK: - Helpers

    private final class SnapshotSaveSwitch: @unchecked Sendable {
        struct InjectedFailure: Error {}
        private let lock = NSLock()
        private var failsBeforeWrite: Bool
        private var failsAfterNextWrite = false

        init(failsBeforeWrite: Bool) { self.failsBeforeWrite = failsBeforeWrite }
        func preventWrites() { lock.withLock { failsBeforeWrite = true } }
        func allowWrites() { lock.withLock { failsBeforeWrite = false } }
        func armNextPostWriteFailure() { lock.withLock { failsAfterNextWrite = true } }

        func write(_ data: Data, to url: URL) throws {
            if lock.withLock({ failsBeforeWrite }) { throw InjectedFailure() }
            WorkspaceSnapshotRecovery.rotateBackups(primary: url)
            try data.write(to: url, options: .atomic)
            let shouldFail = lock.withLock {
                defer { failsAfterNextWrite = false }
                return failsAfterNextWrite
            }
            if shouldFail {
                throw InjectedFailure()
            }
        }
    }

    private func makeTempRoot(_ prefix: String) -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor
    private func makeStore(
        at dir: URL,
        startsAtBlankEntries: Bool = true,
        snapshotWriter: (@Sendable (Data, URL) throws -> Void)? = nil
    ) -> WorkspaceStore {
        if let snapshotWriter {
            return WorkspaceStore(
                workspaceDirectory: dir,
                workspaceSnapshotWriter: snapshotWriter,
                startsAtBlankEntries: startsAtBlankEntries,
                startsCourseFileMaintenance: false
            )
        }
        return WorkspaceStore(
            workspaceDirectory: dir,
            startsAtBlankEntries: startsAtBlankEntries,
            startsCourseFileMaintenance: false
        )
    }

    @MainActor
    private func makeLibraryStore(_ prefix: String) throws -> (root: URL, library: URL, store: WorkspaceStore) {
        let root = makeTempRoot(prefix)
        let library = root.appendingPathComponent("资料库")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = makeStore(at: root.appendingPathComponent("workspace"))
        try store.configureCourseLibrary(at: library)
        return (root, library, store)
    }

    @MainActor
    private func makeAsyncCourseFixture() async throws -> (root: URL, store: WorkspaceStore, courseID: UUID) {
        let fixture = try XCTUnwrap(asyncStoreFixture)
        let library = fixture.root.appendingPathComponent("资料库", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try await fixture.store.configureCourseLibraryAsync(at: library)
        let courseID = try await fixture.store.createCourseInLibraryAsync(title: "课程")
        return (fixture.root, fixture.store, courseID)
    }

    private func makeMinimalOfficeArchive(kind: StudyItemKind) throws -> Data {
        let ns = "http://schemas.openxmlformats.org"
        let rel = "\(ns)/officeDocument/2006/relationships"
        let main = kind == .docx ? "word/document.xml" : "ppt/presentation.xml"
        let parts = [
            "[Content_Types].xml": "<Types xmlns=\"\(ns)/package/2006/content-types\"><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/></Types>",
            "_rels/.rels": "<Relationships xmlns=\"\(ns)/package/2006/relationships\"><Relationship Id=\"main\" Type=\"\(rel)/officeDocument\" Target=\"\(main)\"/></Relationships>",
            "word/document.xml": "<w:document xmlns:w=\"\(ns)/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:t>课程原文</w:t></w:r></w:p></w:body></w:document>",
            "ppt/presentation.xml": "<p:presentation xmlns:p=\"\(ns)/presentationml/2006/main\" xmlns:r=\"\(rel)\"><p:sldIdLst><p:sldId id=\"256\" r:id=\"slide\"/></p:sldIdLst></p:presentation>",
            "ppt/_rels/presentation.xml.rels": "<Relationships xmlns=\"\(ns)/package/2006/relationships\"><Relationship Id=\"slide\" Type=\"\(rel)/slide\" Target=\"slides/slide1.xml\"/></Relationships>",
            "ppt/slides/slide1.xml": "<p:sld xmlns:p=\"\(ns)/presentationml/2006/main\" xmlns:a=\"\(ns)/drawingml/2006/main\"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>课程原文</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"
        ]
        let zip = try Archive(data: Data(), accessMode: .create)
        for (path, xml) in parts {
            let bytes = Data(xml.utf8)
            try zip.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count)) { offset, count in
                bytes.subdata(in: Int(offset)..<(Int(offset) + count))
            }
        }
        return try XCTUnwrap(zip.data)
    }
}
