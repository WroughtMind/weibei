import Combine
import Foundation
@testable import WeiBei
import WeiBeiCore
import XCTest

/// 阶段1 写闸门专项验证（计划 §5 阶段1 第4步）。
@MainActor
final class WriteGateSafetyTests: XCTestCase {
    private struct Fixture {
        let base: URL
        let library: URL
        let backupRoot: URL
        let store: WorkspaceStore

        @MainActor
        func importNote(courseID: UUID, content: String, fileName: String? = nil) throws -> (item: StudyItem, url: URL) {
            let source = base.appendingPathComponent("\(fileName ?? "笔记-\(UUID().uuidString)").md")
            try content.write(to: source, atomically: true, encoding: .utf8)
            let imported = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .note)
            let url = try XCTUnwrap(store.resolvedLibraryURL(for: imported.item))
            return (imported.item, url)
        }
    }

    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testGateRefusesWriteWithoutBaseline() throws {
        let f = try makeFixture("weibei-gate-no-baseline")
        let courseID = try f.store.createCourseInLibrary(title: "闸门课")
        let (item, url) = try f.importNote(courseID: courseID, content: "原始内容")

        assertWriteRefused {
            try f.store.writeNotebookMarkdownThroughGate("新内容", itemID: item.id, url: url, expectedBaseline: nil)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "原始内容")
    }

    func testGateRefusesWhenRereadFails() throws {
        let f = try makeFixture("weibei-gate-unreadable")
        let courseID = try f.store.createCourseInLibrary(title: "闸门课")
        let (item, url) = try f.importNote(courseID: courseID, content: "原始内容")
        // 真实笔记导入会建立可信基线；本场景专门验证“没有基线且无法重读”。
        f.store.noteBackingContentDigestsByItemID[item.id] = nil

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        assertWriteRefused {
            try f.store.writeNotebookMarkdownThroughGate(
                "新内容", itemID: item.id, url: url, expectedBaseline: Self.digest(of: "任意")
            )
        }
        XCTAssertEqual(f.store.noteBackingContentDigestsByItemID[item.id] ?? "", "")
    }

    func testTwoExternalConflictsKeepBothDrafts() throws {
        let f = try makeFixture("weibei-gate-multiple-conflicts")
        let courseID = try f.store.createCourseInLibrary(title: "双冲突课")
        let noteA = try f.importNote(courseID: courseID, content: "甲基线", fileName: "甲")
        let noteB = try f.importNote(courseID: courseID, content: "乙基线", fileName: "乙")
        let cases = [
            (noteA, "甲基线", "甲外部修改", "甲待写正文"),
            (noteB, "乙基线", "乙外部修改", "乙待写正文")
        ]
        f.store.noteEditingSession.replaceDocument(with: "当前未冲突笔记")
        for (note, baseline, external, pending) in cases {
            f.store.noteBackingContentDigestsByItemID[note.item.id] = Self.digest(of: baseline)
            try external.write(to: note.url, atomically: true, encoding: .utf8)
            f.store.scheduleNotePersistence(pending, for: note.item)
            f.store.flushPendingNotePersistence(for: note.item.id)
        }
        XCTAssertEqual(f.store.noteEditingSession.documentID, "当前未冲突笔记")
        XCTAssertEqual(f.store.noteEditingSession.saveStatus, .idle)

        for (note, _, external, pending) in cases {
            XCTAssertEqual(try String(contentsOf: note.url, encoding: .utf8), external, "外部正文被待写草稿覆盖")
            XCTAssertEqual(f.store.pendingPortableNoteDraftForSelfCheck(itemID: note.item.id), pending)
            f.store.activeNotebookItemID = note.item.id
            XCTAssertEqual(f.store.noteEditorRecoveryConflict?.diskMarkdown, external)
            XCTAssertEqual(f.store.noteEditorRecoveryConflict?.checkpoint.markdown, pending)
            XCTAssertEqual(f.store.noteEditorRecoveryConflict?.checkpointIsPersisted, true)
        }
    }

    func testPersistNoteWritesWhenBaselineMatches() throws {
        let f = try makeFixture("weibei-gate-normal-write")
        let courseID = try f.store.createCourseInLibrary(title: "闸门课")
        let (item, url) = try f.importNote(courseID: courseID, content: "第一版")

        f.store.scheduleNotePersistence("第二版", for: item)
        f.store.flushPendingNotePersistence(for: item.id)

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第二版")
        XCTAssertEqual(f.store.noteBackingContentDigestsByItemID[item.id], Self.digest(of: "第二版"))
        XCTAssertEqual(f.store.lastSelfWrittenNoteDigestsByItemID[item.id], Self.digest(of: "第二版"))
    }

    func testGateAdoptsIdenticalExternalDiskContentWithoutConflict() throws {
        let f = try makeFixture("weibei-gate-identical-external-content", configureLibrary: false)
        let original = "# 原文\n\n这是原始正文。\n"
        let external = original + "\n这句来自应用外部。\n"
        let itemID = "imported:identical-external-content"
        let url = f.base.appendingPathComponent("合成笔记.md")

        try original.write(to: url, atomically: true, encoding: .utf8)
        try external.write(to: url, atomically: true, encoding: .utf8)

        XCTAssertNoThrow(
            try f.store.writeNotebookMarkdownThroughGate(
                external, itemID: itemID, url: url, expectedBaseline: Self.digest(of: original)
            ),
            "干净快照与当前磁盘正文完全一致时，旧基线不应制造外部修改冲突"
        )
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), external)
        XCTAssertEqual(f.store.noteBackingContentDigestsByItemID[itemID], Self.digest(of: external))
        XCTAssertEqual(f.store.lastSelfWrittenNoteDigestsByItemID[itemID], Self.digest(of: external))
    }

    func testRenameRewriteRoutesThroughGate() throws {
        let f = try makeFixture("weibei-gate-rename")
        let courseID = try f.store.createCourseInLibrary(title: "闸门课")
        let (item, url) = try f.importNote(courseID: courseID, content: "# 旧标题\n正文", fileName: "旧标题")

        try f.store.waitForCourseFileOperation {
            await f.store.renameNotebookNoteInTransaction(itemID: item.id, to: "新标题")
        }
        let renamedURL = url.deletingLastPathComponent().appendingPathComponent("新标题.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let content = try String(contentsOf: renamedURL, encoding: .utf8)
        XCTAssertTrue(content.contains("# 新标题"), "改名后正文抬头应更新：\(content)")
        XCTAssertTrue(content.contains("正文"))

        let renamed = try XCTUnwrap(f.store.importedItems.first { $0.id == item.id })
        let membership = try XCTUnwrap(f.store.uniqueCourseOwnedMembershipIndex(itemID: item.id, courseID: courseID))
        XCTAssertEqual(f.store.courseItemMemberships[membership].courseRelativePath, renamed.storage.relativePath)
        XCTAssertEqual(f.store.resolvedLibraryURL(for: renamed), renamedURL)
        f.store.persistNote(content + "\n继续编辑", for: renamed)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), content + "\n继续编辑")
    }

    func testCommonNoteFollowsHeadingAcrossSaveAndReopen() async throws {
        let f = try await makeRenameFixture("weibei-heading-rename")
        let source = f.base.appendingPathComponent("声音与距离.md")
        let original = "# 声音与距离\n\n原文"
        try original.write(to: source, atomically: true, encoding: .utf8)
        let imported: [StudyItem] = await withCheckedContinuation { continuation in
            f.store.importFiles([source], selectsFirstImportedItem: false, markdownAsNotes: true) {
                continuation.resume(returning: $0)
            }
        }
        let note = try XCTUnwrap(imported.first)
        let before = try XCTUnwrap(f.store.resolvedLibraryURL(for: note))
        XCTAssertTrue(f.store.openCourseNote(note.id))
        await f.store.courseNoteLoadTasksByItemID[note.id]?.value
        XCTAssertEqual(f.store.noteText, original)
        await f.store.persistNoteAsync(original + "\n第一版", for: note)
        let changed = "# 距离测量记录\n\n第二版"
        await f.store.persistNoteAsync(changed, for: note)
        let renamed = try XCTUnwrap(f.store.importedItems.first { $0.id == note.id })
        let after = before.deletingLastPathComponent().appendingPathComponent("距离测量记录.md")
        XCTAssertEqual(f.store.resolvedLibraryURL(for: renamed), after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: before.path))
        let latest = changed + "\n第三版"
        await f.store.persistNoteAsync(latest, for: renamed)
        let saved = await f.store.persistWorkspaceNow()
        XCTAssertTrue(saved)

        let reopened = WorkspaceStore(workspaceDirectory: f.base.appendingPathComponent("workspace", isDirectory: true),
                                      startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let restored = try XCTUnwrap(reopened.importedItems.first { $0.id == note.id })
        let restoredURL = try XCTUnwrap(reopened.resolvedLibraryURL(for: restored))
        XCTAssertEqual(restoredURL, after)
        XCTAssertEqual(try String(contentsOf: restoredURL, encoding: .utf8), latest)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), original)
    }

    func testRenamingSharedNoteRepairsOnlyItsOwnCourseLinks() async throws {
        let f = try await makeRenameFixture("weibei-shared-rename")
        let a = try await f.store.createCourseInLibraryAsync(title: "物理实验")
        let b = try await f.store.createCourseInLibraryAsync(title: "声学原理")
        let created = await f.store.createCourseNotebookNote(courseID: a, title: "共享笔记", markdown: "# 共享笔记\n\n原文", revealInWorkspace: false)
        let id = try XCTUnwrap(created)
        try await f.store.shareCourseOwnedItem(itemID: id, withCourseID: b)
        func link(in course: UUID) throws -> URL {
            let root = try XCTUnwrap(f.store.courseRootURL(for: course))
            let member = try XCTUnwrap(f.store.courseItemMemberships.first { $0.itemID == id && $0.courseID == course })
            return root.appendingPathComponent(try XCTUnwrap(member.courseRelativePath))
        }
        let links = try [link(in: a), link(in: b)]
        await f.store.renameNotebookNoteInTransaction(itemID: id, to: "音高与频率")
        let note = try XCTUnwrap(f.store.item(withID: id))
        for url in links { XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# 音高与频率\n\n原文") }

        await f.store.persistNoteAsync("# 音高与频率\n\n第一版", for: note)
        await f.store.persistNoteAsync("# 波的频率\n\n第二版", for: note)
        f.store.persistNote("# 纵波与横波\n\n第三版", for: note)
        let current = try XCTUnwrap(f.store.item(withID: id))
        let file = try XCTUnwrap(f.store.resolvedLibraryURL(for: current))
        XCTAssertEqual(file.lastPathComponent, "纵波与横波.md")
        for url in links {
            XCTAssertTrue(CourseProjectPathPolicy.isSame(url.resolvingSymlinksInPath(), file))
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# 纵波与横波\n\n第三版")
        }

        try FileManager.default.moveItem(at: links[0], to: f.base.appendingPathComponent("移出的入口.md"))
        try "新文件".write(to: links[0], atomically: true, encoding: .utf8)
        await f.store.renameNotebookNoteInTransaction(itemID: id, to: "波的方向")
        XCTAssertEqual(try String(contentsOf: links[0], encoding: .utf8), "新文件")
        XCTAssertEqual(try String(contentsOf: links[1], encoding: .utf8), "# 波的方向\n\n第三版")
        XCTAssertNotNil(f.store.courseRootUnavailableReason(for: a))
        XCTAssertNil(f.store.courseRootUnavailableReason(for: b))
    }

    func testRetryRestoredPendingWritesRoutesThroughGate() throws {
        let f = try makeFixture("weibei-gate-retry")
        let courseID = try f.store.createCourseInLibrary(title: "闸门课")
        let (item, url) = try f.importNote(courseID: courseID, content: "磁盘现况")

        f.store.notesByItemID[item.id] = "重启前未写完的草稿"
        f.store.pendingNoteWritesByItemID[item.id] = PendingNoteWriteState()
        f.store.retryRestoredPendingNoteWrites()

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "重启前未写完的草稿")
    }

    func testWriteVerificationFailureKeepsDraftDirtyAndVisible() throws {
        let f = try makeFixture("weibei-gate-writer-failure") { _, url in
            try "半截".write(to: url, atomically: true, encoding: .utf8)
        }
        let courseID = try f.store.createCourseInLibrary(title: "闸门课")
        let (item, url) = try f.importNote(courseID: courseID, content: "第一版", fileName: "笔记")
        f.store.noteEditingSession.replaceDocument(with: item.id)
        f.store.noteEditingSession.receive(NoteEditorDirtyChangedEvent(
            documentID: item.id,
            documentGeneration: f.store.noteEditingSession.documentGeneration,
            revision: 1,
            dirty: true
        ))

        f.store.scheduleNotePersistence("第二版", for: item)
        f.store.flushPendingNotePersistence(for: item.id)

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "半截")
        XCTAssertEqual(f.store.pendingPortableNoteDraftForSelfCheck(itemID: item.id), "第二版")
        XCTAssertTrue(f.store.noteEditingSession.dirty)
        XCTAssertEqual(f.store.noteEditingSession.saveStatus, .failed)
        XCTAssertEqual(f.store.noteBackingContentDigestsByItemID[item.id], Self.digest(of: "第一版"))
        XCTAssertNil(f.store.lastSelfWrittenNoteDigestsByItemID[item.id])
        XCTAssertEqual(f.store.importantOperationNotice, .noteWriteSafetyHold(fileName: url.lastPathComponent))
        XCTAssertTrue(f.store.importantOperationError?.contains(url.lastPathComponent) == true)
    }

    func testExplicitConflictChoiceKeepsLatestEditsWhenDiskChangesAgain() throws {
        let f = try makeFixture("weibei-conflict-latest")
        let courseID = try f.store.createCourseInLibrary(title: "冲突课")
        let note = try f.importNote(courseID: courseID, content: "磁盘原文")
        f.store.activeNotebookItemID = note.item.id
        f.store.noteEditorRecoveryConflict = conflict(itemID: note.item.id, disk: "磁盘原文", pending: "旧草稿")
        f.store.acceptNoteEditorSnapshot(NoteEditorSnapshotReadyEvent(
            requestID: "latest", documentID: note.item.id, documentGeneration: 1, revision: 2, markdown: "刚写的新草稿"
        ))
        XCTAssertEqual(f.store.noteEditorRecoveryConflict?.checkpoint.markdown, "刚写的新草稿")
        XCTAssertEqual(f.store.noteEditorRecoveryConflict?.checkpoint.metadata.baseFileDigest, Self.digest(of: "旧基线"))

        try "磁盘再次修改".write(to: note.url, atomically: true, encoding: .utf8)
        try f.store.waitForCourseFileOperation { await f.store.resolveNoteEditorRecoveryConflict(useDisk: false) }

        XCTAssertEqual(try String(contentsOf: note.url, encoding: .utf8), "刚写的新草稿")
        XCTAssertNil(f.store.noteEditorRecoveryConflict)
        let backups = try NoteBackupRing.list(itemID: note.item.id, rootURL: f.backupRoot)
        XCTAssertTrue(backups.contains { (try? String(contentsOf: $0.url, encoding: .utf8)) == "磁盘再次修改" })
    }

    func testRestoreWeiBeiContentWritesCheckpointAndClearsConflict() throws {
        let f = try makeFixture("weibei-restore-conflict")
        let courseID = try f.store.createCourseInLibrary(title: "恢复课")
        let note = try f.importNote(courseID: courseID, content: "磁盘版本")
        f.store.activeNotebookItemID = note.item.id
        f.store.noteEditorRecoveryConflict = conflict(itemID: note.item.id, disk: "磁盘版本", pending: "魏碑待写正文")

        try f.store.waitForCourseFileOperation { await f.store.resolveNoteEditorRecoveryConflict(useDisk: false) }

        XCTAssertEqual(try String(contentsOf: note.url, encoding: .utf8), "魏碑待写正文")
        XCTAssertNil(f.store.noteEditorRecoveryConflict)
        let reopened = WorkspaceStore(
            workspaceDirectory: f.base.appendingPathComponent("workspace"),
            startsCourseFileMaintenance: false
        )
        XCTAssertNil(reopened.notesByItemID[note.item.id])
    }

    func testRestoreWeiBeiContentFailureKeepsDraftAndConflict() throws {
        struct InjectedWriteFailure: Error {}
        let f = try makeFixture("weibei-restore-conflict-failure") { _, _ in throw InjectedWriteFailure() }
        let courseID = try f.store.createCourseInLibrary(title: "恢复失败课")
        let note = try f.importNote(courseID: courseID, content: "磁盘版本")
        f.store.activeNotebookItemID = note.item.id
        f.store.noteEditorRecoveryConflict = conflict(itemID: note.item.id, disk: "磁盘版本", pending: "仍须保留的正文")

        try f.store.waitForCourseFileOperation { await f.store.resolveNoteEditorRecoveryConflict(useDisk: false) }

        XCTAssertEqual(try String(contentsOf: note.url, encoding: .utf8), "磁盘版本")
        XCTAssertEqual(f.store.notesByItemID[note.item.id], "仍须保留的正文")
        XCTAssertNotNil(f.store.noteEditorRecoveryConflict)
    }

    func testCleanExternalEditAdoptsDiskWithoutExternalModificationLabel() throws {
        let f = try makeFixture("weibei-external-adopt")
        f.store.createBlankNotebookNote()
        XCTAssertNil(f.store.transientNoteStatus, "新建成功由笔记本身反馈，不弹成功横幅")
        let note = try XCTUnwrap(f.store.activeNoteItem)
        let url = try XCTUnwrap(note.url)
        try "# 外部正文\n磁盘上的新内容\n".write(to: url, atomically: true, encoding: .utf8)

        try f.store.waitForCourseFileOperation { await f.store.reconcileActiveNoteEditorWithBackingFile() }

        XCTAssertEqual(f.store.noteEditingSession.saveStatus, .idle)
        XCTAssertNotEqual(f.store.activeNoteSaveStatus, .externallyModified)
        XCTAssertNil(f.store.noteEditorRecoveryConflict)
        XCTAssertTrue(f.store.noteText.contains("磁盘上的新内容"))
    }

    func testUnchangedCourseNoteStaysVisibleOnForeground() throws {
        let f = try makeFixture("weibei-note-foreground")
        let courseID = try f.store.createCourseInLibrary(title: "写作课")
        let markdown = "# 课程笔记\n\n读到这里。\n"
        let note = try f.importNote(courseID: courseID, content: markdown)
        XCTAssertTrue(f.store.openCourseNote(note.item.id, in: courseID))
        waitForCourseNoteLoad(f.store, itemID: note.item.id)
        f.store.noteEditingSession.replaceDocument(with: note.item.id)

        try f.store.waitForCourseFileOperation {
            await f.store.reconcileActiveNoteEditorWithBackingFile()
            XCTAssertFalse(f.store.activeNoteIsLoading)
            XCTAssertEqual(f.store.noteText, markdown)
        }
    }

    func testAtomicExternalEditAdoptsDiskAfterSwitchingAwayAndBack() throws {
        let f = try makeFixture("weibei-external-adopt-after-switch")
        let courseID = try f.store.createCourseInLibrary(title: "外部修改课")
        let original = "# 合成笔记\n\n原始正文\n"
        let external = original + "\n外部修改验收：正文已从磁盘更新，界面应自动采用。\n"
        let target = try f.importNote(courseID: courseID, content: original, fileName: "合成笔记")
        let other = try f.importNote(courseID: courseID, content: "# 01\n\n另一份笔记\n", fileName: "01")

        XCTAssertTrue(f.store.openCourseNote(target.item.id, in: courseID))
        waitForCourseNoteLoad(f.store, itemID: target.item.id)
        f.store.noteEditingSession.replaceDocument(with: target.item.id)
        XCTAssertEqual(f.store.noteText, original)

        var completionPublished = false
        let observation = f.store.objectWillChange.sink {
            if f.store.activeNoteItemID == target.item.id, f.store.noteText == external, !f.store.activeNoteIsLoading {
                completionPublished = true
            }
        }
        defer { observation.cancel() }

        try external.write(to: target.url, atomically: true, encoding: .utf8)
        XCTAssertTrue(f.store.openCourseNote(other.item.id, in: courseID))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        XCTAssertTrue(f.store.openCourseNote(target.item.id, in: courseID))
        waitForCourseNoteLoad(f.store, itemID: target.item.id)

        XCTAssertFalse(f.store.activeNoteIsLoading, "返回后不能一直停在无编辑器的载入态")
        XCTAssertEqual(f.store.activeNoteItemID, target.item.id)
        XCTAssertEqual(f.store.noteText, external)
        XCTAssertTrue(completionPublished, "外部正文采用并结束读盘后必须再发布一次，否则笔记栏仍停在无编辑器的载入画面")
    }

    func testUserNamedNoteKeepsFileNameAfterHeadingSave() throws {
        let f = try makeFixture("weibei-named-note")
        f.store.notebookCreationDraft = NotebookCreationDraft(kind: .blank, sourceItemID: nil, title: "我的速记")
        f.store.confirmNotebookNoteCreation()
        let note = try XCTUnwrap(f.store.activeNoteItem)
        let originalURL = try XCTUnwrap(note.url)
        XCTAssertEqual(originalURL.deletingPathExtension().lastPathComponent, "我的速记")

        f.store.persistNote("# 另一标题\n正文", for: note)

        let current = try XCTUnwrap(f.store.importedItems.first { $0.id == note.id })
        XCTAssertEqual(current.url?.lastPathComponent, "我的速记.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "# 另一标题\n正文")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: originalURL.deletingLastPathComponent().appendingPathComponent("另一标题.md").path
        ))
    }

    // MARK: - Helpers

    private func makeRenameFixture(_ name: String) async throws -> Fixture {
        let f = try makeFixture(name, configureLibrary: false)
        try FileManager.default.createDirectory(at: f.library, withIntermediateDirectories: true)
        try await f.store.configureCourseLibraryAsync(at: f.library)
        return f
    }

    private func makeFixture(
        _ name: String,
        configureLibrary: Bool = true,
        notebookWriter: ((String, URL) throws -> Void)? = nil
    ) throws -> Fixture {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let library = base.appendingPathComponent("资料库", isDirectory: true)
        let backupRoot = base.appendingPathComponent("backups", isDirectory: true)
        let store = WorkspaceStore(
            workspaceDirectory: base.appendingPathComponent("workspace", isDirectory: true),
            notebookMarkdownWriter: notebookWriter ?? { try WorkspaceStore.writeNotebookMarkdown($0, to: $1) },
            noteBackupRootURL: backupRoot,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        if configureLibrary {
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
            try store.configureCourseLibrary(at: library)
        }
        return Fixture(base: base, library: library, backupRoot: backupRoot, store: store)
    }

    private static func digest(of text: String) -> String {
        WorkspaceStore.noteContentDigest(Data(text.utf8))
    }

    private func conflict(itemID: String, disk: String, pending: String) -> NoteEditorRecoveryConflict {
        NoteEditorRecoveryConflict(
            diskMarkdown: disk,
            checkpoint: NoteRecoveryCheckpoint(
                metadata: NoteRecoveryMetadata(
                    documentID: itemID,
                    baseFileDigest: Self.digest(of: "旧基线"),
                    checkpointDigest: Self.digest(of: pending),
                    revision: 1,
                    updatedAt: Date(),
                    dialectVersion: 1
                ),
                markdown: pending
            )
        )
    }

    private func assertWriteRefused(_ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard case NoteWriteGateError.writeRefusedKeepContent = error else {
                return XCTFail("期望 writeRefusedKeepContent，实际 \(error)", file: file, line: line)
            }
        }
    }

    private func waitForCourseNoteLoad(_ store: WorkspaceStore, itemID: String, timeout: TimeInterval = 2) {
        let deadline = Date().addingTimeInterval(timeout)
        while store.courseNoteLoadTasksByItemID[itemID] != nil, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }
}
