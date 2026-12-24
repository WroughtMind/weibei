import Foundation
@testable import WeiBei
import WeiBeiCore
import XCTest

@MainActor
final class ConfirmedFileImportTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let library: URL
        let outside: URL
        let store: WorkspaceStore

        var commonMaterials: URL { library.appendingPathComponent("通用资料", isDirectory: true) }
        var commonNotes: URL { library.appendingPathComponent("通用笔记", isDirectory: true) }
        func commonMaterial(_ name: String) -> URL { commonMaterials.appendingPathComponent(name) }

        @discardableResult
        func writeOutside(_ relativePath: String, _ text: String = "source") throws -> URL {
            let url = outside.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            return url
        }

        func makeOutsideCopies(_ dirs: [String], name: String, content: String) throws -> [URL] {
            try dirs.map { try writeOutside("\($0)/\(name)", content) }
        }
    }

    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testDroppedStringFileAddressRequiresConfirmationAndPreservesSource() throws {
        let f = try makeFixture()
        let content = Data("拖入后的原始内容".utf8)
        let source = try f.writeOutside("拖入讲义.txt", "拖入后的原始内容")
        let provider = NSItemProvider(item: source.absoluteString as NSString, typeIdentifier: "public.file-url")

        XCTAssertTrue(f.store.receiveDroppedFiles([provider]))
        waitForStage(.reviewing, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [source])
        XCTAssertTrue(f.store.importedItems.isEmpty)
        confirmAndWaitIdle(in: f.store)

        let item = try XCTUnwrap(f.store.importedItems.first)
        let copied = try XCTUnwrap(f.store.resolvedLibraryURL(for: item))
        XCTAssertEqual(try Data(contentsOf: copied), content)
        XCTAssertEqual(try Data(contentsOf: source), content)
    }

    func testCancelBeforeConfirmationWritesNothing() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("讲义.txt")

        prepareAndWait([source], in: f.store)
        XCTAssertFalse(fileExists(f.commonMaterial("讲义.txt")))
        f.store.dismissConfirmedFileImport()
        XCTAssertTrue(fileExists(source))
        XCTAssertFalse(fileExists(f.commonMaterial("讲义.txt")))
    }

    func testCancellingTransferRemovesOwnedStagingAndPreservesOriginal() throws {
        let f = try makeFixture()
        let bytes = Data("不可删除的原件".utf8)
        let original = try f.writeOutside("讲义.txt", "不可删除的原件")
        let staging = try makeStagingDirectory()
        let received = staging.appendingPathComponent(original.lastPathComponent)
        try FileManager.default.copyItem(at: original, to: received)

        f.store.receiveTransferredFileResult(WeiBeiDroppedFileResult(
            urls: [received], temporaryDirectories: [staging], failures: ["另一份来源未能导出"]
        ))
        waitForStage(.reviewing, in: f.store)
        XCTAssertTrue(f.store.importedItems.isEmpty)
        XCTAssertNotNil(f.store.importantOperationError)
        f.store.dismissConfirmedFileImport()

        XCTAssertFalse(fileExists(staging))
        XCTAssertTrue(f.store.confirmedFileImportTemporaryDirectories.isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        WeiBeiDroppedFileURLs.removeTemporaryDirectories([f.outside])
        XCTAssertEqual(try Data(contentsOf: original), bytes)
    }

    func testQueuedTransferRetainsNextSourceUntilReviewAndCancellation() throws {
        let f = try makeFixture()
        let directories = try ["正在导入.txt", "下一份.txt"].map { name -> URL in
            let dir = try makeStagingDirectory()
            try Data(name.utf8).write(to: dir.appendingPathComponent(name))
            return dir
        }

        f.store.prepareConfirmedFileImport([directories[0].appendingPathComponent("正在导入.txt")], temporaryDirectories: [directories[0]])
        waitForStage(.reviewing, in: f.store)
        f.store.confirmedFileImport?.stage = .importing
        f.store.prepareConfirmedFileImport([directories[1].appendingPathComponent("下一份.txt")], temporaryDirectories: [directories[1]])
        XCTAssertEqual(f.store.pendingConfirmedFileImports.count, 1)
        XCTAssertTrue(directories.allSatisfy(fileExists))

        f.store.confirmedFileImport?.stage = .finished
        f.store.continuePendingConfirmedFileImport()
        waitForStage(.reviewing, in: f.store)
        XCTAssertFalse(fileExists(directories[0]))
        XCTAssertTrue(fileExists(directories[1]))
        XCTAssertEqual(f.store.confirmedFileImportTemporaryDirectories, [directories[1]])
        f.store.dismissConfirmedFileImport()
        XCTAssertFalse(fileExists(directories[1]))
    }

    func testPartialFailureKeepsSuccessAndRetriesOnlyFailure() throws {
        let f = try makeFixture()
        let first = try f.writeOutside("一.txt", "one")
        let second = try f.writeOutside("二.txt", "two")

        prepareAndWait([first, second], in: f.store)
        try FileManager.default.removeItem(at: second)
        confirmAndWait(.finished, in: f.store)

        let batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.importedItems.map(\.subtitle), ["一.txt"])
        XCTAssertEqual(batch.failures.map(\.sourceURL.lastPathComponent), ["二.txt"])
        XCTAssertTrue(fileExists(first))
        XCTAssertTrue(fileExists(f.commonMaterial("一.txt")))

        try Data("two".utf8).write(to: second)
        retryAndWait(in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [second])
        confirmAndWaitIdle(in: f.store)

        XCTAssertNil(f.store.confirmedFileImport)
        XCTAssertEqual(Set(f.store.importedItems.map(\.subtitle)), Set(["一.txt", "二.txt"]))
        XCTAssertEqual(f.store.recentlyImportedItemIDs.count, 2)
        XCTAssertEqual(try String(contentsOf: f.commonMaterial("一.txt")), "one")
    }

    func testStopBeforeNextTaskLeavesSourcesUntouched() throws {
        let f = try makeFixture()
        let first = try f.writeOutside("一.txt", "one")
        let second = try f.writeOutside("二.txt", "two")
        let baseline = try f.writeOutside("当前阅读.txt", "baseline")

        importAndWait([baseline], in: f.store)
        let selectedID = try XCTUnwrap(f.store.selectedMaterialItem?.id)
        f.store.readerPageIndex = 9
        f.store.readerLocationID = "停止前位置"

        prepareAndWait([first, second], in: f.store)
        f.store.confirmFileImport()
        f.store.stopConfirmedFileImport()
        waitForImportIdle(in: f.store)

        XCTAssertNil(f.store.confirmedFileImport)
        XCTAssertEqual(f.store.importedItems.map(\.subtitle), ["当前阅读.txt"])
        XCTAssertEqual(f.store.selectedMaterialItem?.id, selectedID)
        XCTAssertEqual(f.store.readerPageIndex, 9)
        XCTAssertEqual(f.store.readerLocationID, "停止前位置")
        XCTAssertTrue(f.store.transientNoteStatus?.contains("导入已停止") == true)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("2 份未导入") == true)
        XCTAssertTrue(fileExists(first))
        XCTAssertTrue(fileExists(second))
        XCTAssertFalse(fileExists(f.commonMaterial("一.txt")))
    }

    func testDockFilesJoinOneCommonBatchBeforeConfirmation() throws {
        let f = try makeFixture()
        let first = try f.writeOutside("一.txt", "one")
        let second = try f.writeOutside("二.txt", "two")

        f.store.receiveExternalFileForConfirmedImport(first)
        f.store.receiveExternalFileForConfirmedImport(second)
        waitForStage(.reviewing, in: f.store)

        let batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertNil(batch.courseID)
        XCTAssertEqual(Set(batch.sourceURLs), Set([first, second]))
        XCTAssertEqual(batch.candidates.count, 2)
        XCTAssertTrue(try directoryContents(f.commonMaterials).isEmpty)
    }

    func testCommonMarkdownStaysMaterialAfterConfirmationOpenAndMaintenance() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("阅读材料.md", "# 阅读材料\n\n正文")

        importAndWait([source], in: f.store)
        let imported = try XCTUnwrap(f.store.importedItems.first { $0.subtitle == "阅读材料.md" })
        XCTAssertEqual(imported.kind, .markdown)
        XCTAssertFalse(imported.isNotebookNote)
        XCTAssertTrue(imported.isCourseMaterial)
        XCTAssertEqual(imported.storage, .common(relativePath: "通用资料/阅读材料.md"))
        XCTAssertEqual(f.store.selectedMaterialItem?.id, imported.id)
        XCTAssertNotEqual(f.store.activeNoteItemID, imported.id)

        try f.store.waitForCourseFileOperation { await f.store.reconcileCourseFilesNow() }
        let maintained = try XCTUnwrap(f.store.importedItems.first { $0.id == imported.id })
        XCTAssertFalse(maintained.isNotebookNote)
        XCTAssertTrue(maintained.isCourseMaterial)
        XCTAssertEqual(f.store.selectedMaterialItem?.id, imported.id)
    }

    func testSingleNoteSuccessOpensNoteWithoutResultModal() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("课堂笔记.md", "# 课堂笔记\n\n正文")

        importAndWait([source], asNotes: true, in: f.store)
        let imported = try XCTUnwrap(f.store.importedItems.first { $0.subtitle == "课堂笔记.md" })
        XCTAssertNil(f.store.confirmedFileImport)
        XCTAssertTrue(imported.isNotebookNote)
        XCTAssertFalse(imported.isCourseMaterial)
        XCTAssertEqual(imported.storage, .common(relativePath: "通用笔记/课堂笔记.md"))
        XCTAssertEqual(f.store.activeNoteItemID, imported.id)
        XCTAssertNil(f.store.transientNoteStatus)
    }

    func testAllDuplicateImportPreservesReadingSelectionAndExplainsNoChange() throws {
        let f = try makeFixture()
        let existingSource = try f.writeOutside("已存在资料.txt", "same")
        let currentSource = try f.writeOutside("当前阅读资料.txt", "current")

        importAndWait([existingSource], in: f.store)
        importAndWait([currentSource], in: f.store)
        let selectedID = try XCTUnwrap(f.store.selectedMaterialItem?.id)
        f.store.readerPageIndex = 7
        f.store.readerLocationID = "保持这里"

        prepareAndWait([existingSource], in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.duplicate])
        confirmAndWaitIdle(in: f.store)

        XCTAssertEqual(f.store.selectedMaterialItem?.id, selectedID)
        XCTAssertEqual(f.store.selectedMaterialItem?.subtitle, "当前阅读资料.txt")
        XCTAssertEqual(f.store.readerPageIndex, 7)
        XCTAssertEqual(f.store.readerLocationID, "保持这里")
        XCTAssertEqual(f.store.importedItems.filter { $0.subtitle == "已存在资料.txt" }.count, 1)
        XCTAssertEqual(Set(try directoryContents(f.commonMaterials)), Set(["已存在资料.txt", "当前阅读资料.txt"]))
        XCTAssertTrue(f.store.transientNoteStatus?.contains("已存在") == true)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("未重复导入") == true)
    }

    func testMixedSuccessAndUnsupportedAutoOpensAndExplainsUnsupportedFile() throws {
        let f = try makeFixture()
        let supported = try f.writeOutside("可读.txt", "text")
        let unsupported = try f.writeOutside("原件.zip", "zip")

        importAndWait([supported, unsupported], in: f.store)
        let imported = try XCTUnwrap(f.store.importedItems.first { $0.subtitle == "可读.txt" })
        XCTAssertEqual(f.store.selectedMaterialItem?.id, imported.id)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("1 个格式不支持") == true)
        XCTAssertFalse(f.store.transientNoteStatus?.contains("已导入") == true)
        XCTAssertFalse(fileExists(f.commonMaterial("原件.zip")))
        XCTAssertTrue(fileExists(unsupported))
    }

    func testUnsupportedOnlySelectionClosesWithoutWritingOrChangingReadingSelection() throws {
        let f = try makeFixture()
        let baseline = try f.writeOutside("当前资料.txt", "baseline")
        let unsupported = try f.writeOutside("原件.zip", "zip")

        importAndWait([baseline], in: f.store)
        let selectedID = try XCTUnwrap(f.store.selectedMaterialItem?.id)

        f.store.prepareConfirmedFileImport([unsupported])
        waitForImportIdle(in: f.store)

        XCTAssertEqual(f.store.selectedMaterialItem?.id, selectedID)
        XCTAssertEqual(f.store.importedItems.count, 1)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("没有可导入的文件") == true)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("1 个格式不支持") == true)
        XCTAssertTrue(fileExists(unsupported))
        XCTAssertFalse(fileExists(f.commonMaterial("原件.zip")))
    }

    func testEmptyFolderClosesWithLightFeedbackAndNoWrite() throws {
        let f = try makeFixture()
        let emptyFolder = f.outside.appendingPathComponent("空资料夹", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)

        f.store.prepareConfirmedFileImport([emptyFolder])
        waitForImportIdle(in: f.store)

        XCTAssertTrue(f.store.importedItems.isEmpty)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("没有可导入的文件") == true)
        XCTAssertTrue(try directoryContents(f.commonMaterials).isEmpty)
        XCTAssertTrue(try directoryContents(emptyFolder).isEmpty)
    }

    func testUnavailableDestinationKeepsReviewErrorEvenWithNoCandidates() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("无法导入.txt")
        f.store.courseLibraryRootURL = nil

        f.store.prepareConfirmedFileImport([source])

        let batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.stage, .reviewing)
        XCTAssertNotNil(batch.destinationError)
        XCTAssertTrue(batch.candidates.isEmpty)
        XCTAssertNil(f.store.transientNoteStatus)
        XCTAssertTrue(fileExists(source))
        XCTAssertFalse(fileExists(f.commonMaterial("无法导入.txt")))
    }

    func testMissingSourceStaysVisibleAsRetryableFailure() throws {
        let f = try makeFixture()
        let missing = f.outside.appendingPathComponent("已移走.txt")

        prepareAndWait([missing], in: f.store)
        confirmAndWait(.finished, in: f.store)

        var batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.candidates.map(\.sourceURL), [missing])
        XCTAssertEqual(batch.failures.map(\.sourceURL), [missing])
        XCTAssertFalse(batch.failures.first?.message.isEmpty ?? true)
        XCTAssertNil(f.store.transientNoteStatus)

        retryAndWait(in: f.store)
        confirmAndWait(.finished, in: f.store)

        batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.failures.map(\.sourceURL), [missing])
        XCTAssertNil(f.store.transientNoteStatus)
        XCTAssertFalse(fileExists(f.commonMaterial("已移走.txt")))
    }

    func testUnreadableFileCanBeAttemptedAndReportsTheActualCopyFailure() throws {
        let f = try makeFixture()
        let unreadable = try f.writeOutside("暂不可读.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }

        let plan = WorkspaceStore.makeConfirmedFileImportPlan(
            urls: [unreadable], destination: f.commonMaterials, markdownOnly: false
        )
        XCTAssertEqual(plan.candidates.map(\.sourceURL), [unreadable.standardizedFileURL])
        XCTAssertTrue(plan.unavailableSourceURLs.isEmpty)
        XCTAssertTrue(plan.unsupportedNames.isEmpty)

        prepareAndWait([unreadable], in: f.store)
        confirmAndWait(.finished, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.failures.map(\.sourceURL), [unreadable])
        XCTAssertTrue(f.store.importedItems.isEmpty)
    }

    func testNestedEnumerationFailureRetriesOnlyFailedSubtreeWithoutDuplicatePollution() throws {
        let f = try makeFixture()
        let folder = f.outside.appendingPathComponent("混合资料", isDirectory: true)
        let locked = folder.appendingPathComponent("暂不可读", isDirectory: true)
        let readable = try f.writeOutside("混合资料/可读.txt", "readable")
        _ = try f.writeOutside("混合资料/暂不可读/内部.txt", "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }

        prepareAndWait([folder], in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.sourceURL), [readable.standardizedFileURL])
        XCTAssertEqual(f.store.confirmedFileImport?.failures.map(\.sourceURL), [locked.standardizedFileURL])
        confirmAndWait(.finished, in: f.store)

        var batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.importedItems.map(\.subtitle), ["可读.txt"])
        XCTAssertEqual(batch.failures.map(\.sourceURL), [locked.standardizedFileURL])
        XCTAssertEqual(batch.duplicateCount, 0)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        retryAndWait(in: f.store)
        batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.candidates.map(\.sourceURL), [locked.appendingPathComponent("内部.txt").standardizedFileURL])
        XCTAssertEqual(batch.duplicateCount, 0)
        confirmAndWaitIdle(in: f.store)

        XCTAssertEqual(Set(f.store.importedItems.map(\.subtitle)), Set(["可读.txt", "内部.txt"]))
        XCTAssertNil(f.store.transientNoteStatus)
    }

    func testDockFileOpenedDuringImportWaitsForNextBatch() throws {
        let f = try makeFixture()
        let current = try f.writeOutside("当前.txt", "current")
        let waiting = try f.writeOutside("稍后.txt", "waiting")

        prepareAndWait([current], in: f.store)
        var batch = try XCTUnwrap(f.store.confirmedFileImport)
        batch.stage = .importing
        f.store.confirmedFileImport = batch

        f.store.receiveExternalFileForConfirmedImport(waiting)

        batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.sourceURLs, [current])
        XCTAssertEqual(batch.pendingSourceURLs, [waiting])
        XCTAssertFalse(fileExists(f.commonMaterial("稍后.txt")))

        batch.stage = .finished
        f.store.confirmedFileImport = batch
        f.store.continuePendingConfirmedFileImport()
        waitForStage(.reviewing, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [waiting])
    }

    func testPendingBatchCannotSilentlyDiscardFailures() throws {
        let f = try makeFixture()
        let failed = try f.writeOutside("失败.txt", "failed")
        let waiting = try f.writeOutside("稍后.txt", "waiting")
        let failure = ConfirmedFileImportFailure(sourceURL: failed, message: "失败")
        seedFinishedBatchWithPending(failed: failed, failure: failure, waiting: waiting, in: f.store)

        f.store.continuePendingConfirmedFileImport()
        XCTAssertEqual(f.store.confirmedFileImport?.failures, [failure])
        XCTAssertEqual(f.store.confirmedFileImport?.pendingSourceURLs, [waiting])

        retryAndWait(in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [failed])
        XCTAssertEqual(f.store.confirmedFileImport?.pendingSourceURLs, [waiting])
    }

    func testPendingBatchContinuesAfterExplicitlyAbandoningFailures() throws {
        let f = try makeFixture()
        let failed = try f.writeOutside("失败.txt", "failed")
        let waiting = try f.writeOutside("稍后.txt", "waiting")
        seedFinishedBatchWithPending(
            failed: failed,
            failure: ConfirmedFileImportFailure(sourceURL: failed, message: "失败"),
            waiting: waiting,
            in: f.store
        )

        f.store.continuePendingConfirmedFileImport(abandoningFailures: true)
        waitForStage(.reviewing, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [waiting])
        XCTAssertTrue(f.store.confirmedFileImport?.failures.isEmpty == true)
    }

    func testFilePickerBatchDuringImportKeepsDestinationAndSecurityScope() throws {
        var stoppedScopes: [URL] = []
        let f = try makeFixture(securityScopeStopper: { stoppedScopes.append($0.standardizedFileURL) })
        let courseID = try f.store.createCourseInLibrary(title: "稍后导入")
        let current = try f.writeOutside("当前.txt", "current")
        let waiting = try f.writeOutside("稍后.md", "waiting")

        prepareAndWait([current], in: f.store)
        var batch = try XCTUnwrap(f.store.confirmedFileImport)
        batch.stage = .importing
        f.store.confirmedFileImport = batch

        f.store.prepareConfirmedFileImport([waiting], courseID: courseID, asNotes: true, securityScopedURLs: [waiting])
        batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.pendingSourceURLs, [waiting])
        XCTAssertTrue(stoppedScopes.isEmpty)

        batch.stage = .finished
        f.store.confirmedFileImport = batch
        f.store.continuePendingConfirmedFileImport()
        waitForStage(.reviewing, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [waiting])
        XCTAssertEqual(f.store.confirmedFileImport?.courseID, courseID)
        XCTAssertEqual(f.store.confirmedFileImport?.importsMarkdownAsNotes, true)
        XCTAssertTrue(stoppedScopes.isEmpty)

        confirmAndWaitIdle(in: f.store)
        let imported = try XCTUnwrap(f.store.importedItems.first { $0.subtitle == "稍后.md" })
        XCTAssertEqual(imported.storage, .courseOwned(ownerCourseID: courseID, relativePath: "笔记/稍后.md"))
        XCTAssertEqual(stoppedScopes, [waiting.standardizedFileURL])
    }

    func testInitialCourseFilesWaitForUnifiedConfirmation() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("课程讲义.pdf", "pdf")
        let courseID = try f.store.createCourseInLibrary(title: "确认课")
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))

        f.store.prepareInitialCourseImportAfterEntryDismissal([source], courseID: courseID)
        waitForStage(.reviewing, in: f.store)

        XCTAssertEqual(f.store.confirmedFileImport?.courseID, courseID)
        XCTAssertFalse(fileExists(courseRoot.appendingPathComponent("文稿/课程讲义.pdf")))
    }

    func testCourseBatchRevealsItsExpandedSidebarGroup() throws {
        let f = try makeFixture()
        let first = try f.writeOutside("第一讲.txt", "one")
        let second = try f.writeOutside("第二讲.txt", "two")
        let courseID = try f.store.createCourseInLibrary(title: "批量课")
        f.store.activateCourse(nil)
        f.store.librarySearch = "旧搜索"
        f.store.showLibrary = false
        f.store.courseWorkspacePresented = true

        importAndWait([first, second], courseID: courseID, in: f.store)

        XCTAssertEqual(f.store.activeCourseID, courseID)
        XCTAssertEqual(f.store.librarySearch, "")
        XCTAssertTrue(f.store.showLibrary)
        XCTAssertFalse(f.store.courseWorkspacePresented)
        XCTAssertEqual(f.store.recentlyImportedItemIDs.count, 2)
    }

    func testCollisionPlanUsesCopyKernelWithoutWriting() throws {
        let root = try makeTempDirectory("weibei-confirmed-collision")
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try createDirectories([sourceDir, destination])
        let source = sourceDir.appendingPathComponent("同名.txt")
        let existing = destination.appendingPathComponent("同名.txt")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: existing)

        XCTAssertEqual(try ImportFileCopy.collision(from: source, into: destination), .conflict(suggestedFileName: "同名 2.txt"))
        XCTAssertEqual(try directoryContents(destination), ["同名.txt"])
        try Data("old".utf8).write(to: source)
        XCTAssertEqual(try ImportFileCopy.collision(from: source, into: destination), .duplicate)
    }

    func testMarkdownOnlyPlanKeepsUnsupportedFilenameUnlocalized() throws {
        let f = try makeFixture()
        let unsupported = try f.writeOutside("讲义.pdf", "pdf")

        let plan = WorkspaceStore.makeConfirmedFileImportPlan(
            urls: [unsupported], destination: f.commonNotes, markdownOnly: true
        )
        XCTAssertTrue(plan.candidates.isEmpty)
        XCTAssertEqual(plan.unsupportedNames, ["讲义.pdf"])
    }

    func testSameNameInsideBatchIsShownAsConflictBeforeConfirmation() throws {
        let root = try makeTempDirectory("weibei-confirmed-batch-collision")
        let firstDir = root.appendingPathComponent("a", isDirectory: true)
        let secondDir = root.appendingPathComponent("b", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try createDirectories([firstDir, secondDir, destination])
        let first = firstDir.appendingPathComponent("同名.txt")
        let second = secondDir.appendingPathComponent("同名.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)

        let plan = WorkspaceStore.makeConfirmedFileImportPlan(
            urls: [first, second], destination: destination, markdownOnly: false
        )
        XCTAssertEqual(plan.candidates.count, 2)
        XCTAssertEqual(plan.candidates[0].disposition, .ready)
        XCTAssertEqual(plan.candidates[1].disposition, .conflict(suggestedFileName: "同名 2.txt"))
        XCTAssertTrue(try directoryContents(destination).isEmpty)
    }

    func testSameNameAndContentInsideBatchSkipsSecondCopy() throws {
        let f = try makeFixture()
        let files = try f.makeOutsideCopies(["a", "b"], name: "同名.txt", content: "same")

        prepareAndWait(files, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.ready, .duplicate])

        confirmAndWaitIdle(in: f.store)
        XCTAssertNil(f.store.confirmedFileImport)
        XCTAssertEqual(f.store.importedItems.filter { $0.subtitle == "同名.txt" }.count, 1)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("1 个已存在") == true)
        XCTAssertEqual(try directoryContents(f.commonMaterials), ["同名.txt"])
    }

    func testRepeatedImportMatchesRenamedCopyAndChecksItsBytesAgainAtConfirmation() throws {
        let f = try makeFixture()
        let a = try f.writeOutside("声学/实验记录.txt", "声波")
        let b = try f.writeOutside("光学/实验记录.txt", "光波")
        prepareAndWait([a, b], in: f.store)
        confirmAndWaitIdle(in: f.store)

        let second = f.commonMaterial("实验记录 2.txt")
        prepareAndWait([a, b], in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.duplicate, .duplicate])
        // The localized file order determines which source gets the numbered copy.
        let matches = try XCTUnwrap(f.store.confirmedFileImport?.candidates.filter { $0.existingCopy?.lastPathComponent == second.lastPathComponent })
        XCTAssertEqual(matches.count, 1)
        let source = try XCTUnwrap(matches.first?.sourceURL)
        let original = f.commonMaterial("实验记录.txt")
        let originalBytes = try Data(contentsOf: original)
        let numberedBytes = try Data(contentsOf: source)
        XCTAssertEqual(try Data(contentsOf: second), numberedBytes)
        XCTAssertNotEqual(originalBytes, numberedBytes)
        confirmAndWaitIdle(in: f.store)
        XCTAssertEqual(Set(try directoryContents(f.commonMaterials)), ["实验记录.txt", "实验记录 2.txt"])

        prepareAndWait([source], in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.first?.disposition, .duplicate)
        try Data("手工改动".utf8).write(to: second, options: .atomic)
        confirmAndWaitIdle(in: f.store)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
        XCTAssertEqual(try Data(contentsOf: second), Data("手工改动".utf8))
        XCTAssertEqual(try Data(contentsOf: f.commonMaterial("实验记录 3.txt")), numberedBytes)
        XCTAssertEqual(Set(try directoryContents(f.commonMaterials)), ["实验记录.txt", "实验记录 2.txt", "实验记录 3.txt"])
        XCTAssertEqual(try Data(contentsOf: a), Data("声波".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("光波".utf8))
    }

    func testNumberedCopiesHandleGapsAndIgnoreSymlinksOrUnrelatedNames() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("实验记录.txt", "光波")
        let original = f.commonMaterial("实验记录.txt")
        try Data("声波".utf8).write(to: original)
        try FileManager.default.createSymbolicLink(at: f.commonMaterial("实验记录 2.txt"), withDestinationURL: source)
        try Data("光波".utf8).write(to: f.commonMaterial("实验记录 001.txt"))
        let missing = WorkspaceStore.makeConfirmedFileImportPlan(urls: [source], destination: f.commonMaterials, markdownOnly: false)
        XCTAssertEqual(missing.candidates.first?.disposition, .conflict(suggestedFileName: "实验记录 3.txt"))
        let later = f.commonMaterial("实验记录 4.txt")
        try Data("光波".utf8).write(to: later)
        prepareAndWait([source], in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.first?.disposition, .duplicate)
        try FileManager.default.removeItem(at: later)
        confirmAndWaitIdle(in: f.store)
        XCTAssertEqual(try Data(contentsOf: f.commonMaterial("实验记录 3.txt")), Data("光波".utf8))
        XCTAssertEqual(try Data(contentsOf: original), Data("声波".utf8))
    }

    func testDuplicateSourceImportsWhenEarlierSourceDisappearsAfterReview() throws {
        let f = try makeFixture()
        let content = Data("same".utf8)
        let files = try f.makeOutsideCopies(["a", "b"], name: "同名.txt", content: "same")

        prepareAndWait(files, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.ready, .duplicate])
        try FileManager.default.removeItem(at: files[0])

        confirmAndWait(.finished, in: f.store)

        let batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.importedItems.count, 1)
        XCTAssertEqual(batch.failures.map(\.sourceURL), [files[0]])
        XCTAssertEqual(batch.duplicateCount, 0)
        XCTAssertEqual(batch.candidates[1].disposition, .ready)
        XCTAssertEqual(try Data(contentsOf: f.commonMaterial("同名.txt")), content)
        XCTAssertEqual(try Data(contentsOf: files[1]), content)

        try content.write(to: files[0])
        retryAndWait(in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.sourceURLs, [files[0]])
        confirmAndWaitIdle(in: f.store)
        XCTAssertEqual(f.store.importedItems.filter { $0.subtitle == "同名.txt" }.count, 1)
    }

    func testCourseDuplicateSourceImportsAfterRepresentativeTransactionFails() throws {
        let setup = try makeFailingRepresentativeCourseSetup(title: "重复项恢复", verifyReviewDispositions: true)
        let batch = try XCTUnwrap(setup.fixture.store.confirmedFileImport)
        XCTAssertFalse(setup.isArmed())
        XCTAssertEqual(batch.importedItems.count, 1)
        XCTAssertEqual(batch.failures.map(\.sourceURL), [setup.files[0]])
        XCTAssertEqual(batch.duplicateCount, 0)
        XCTAssertEqual(try Data(contentsOf: setup.existing), setup.existingContent)
        XCTAssertEqual(try Data(contentsOf: setup.courseRoot.appendingPathComponent("文稿/同名 2.txt")), setup.content)
        XCTAssertEqual(setup.fixture.store.courseMaterials(in: setup.courseID).count, 1)
        for file in setup.files { XCTAssertEqual(try Data(contentsOf: file), setup.content) }

        retryAndWait(in: setup.fixture.store)
        XCTAssertEqual(setup.fixture.store.confirmedFileImport?.sourceURLs, [setup.files[0]])
        XCTAssertEqual(setup.fixture.store.confirmedFileImport?.candidates.map(\.disposition), [.duplicate])
        confirmAndWaitIdle(in: setup.fixture.store)
        XCTAssertEqual(setup.fixture.store.courseMaterials(in: setup.courseID).count, 1)
        XCTAssertFalse(fileExists(setup.courseRoot.appendingPathComponent("文稿/同名 3.txt")))
        XCTAssertEqual(try Data(contentsOf: setup.existing), setup.existingContent)
        XCTAssertEqual(try Data(contentsOf: setup.courseRoot.appendingPathComponent("文稿/同名 2.txt")), setup.content)
    }

    func testRetryInAnotherCourseDoesNotSkipCopyFromPreviousDestination() throws {
        let setup = try makeFailingRepresentativeCourseSetup(title: "第一目标", verifyReviewDispositions: false)
        let store = setup.fixture.store
        let nextCourseID = try store.createCourseInLibrary(title: "第二目标")
        let nextRoot = try XCTUnwrap(store.courseRootURL(for: nextCourseID))
        XCTAssertEqual(store.confirmedFileImport?.failures.map(\.sourceURL), [setup.files[0]])
        XCTAssertEqual(try Data(contentsOf: setup.courseRoot.appendingPathComponent("文稿/同名 2.txt")), setup.content)

        retryAndWait(in: store)
        XCTAssertEqual(store.confirmedFileImport?.candidates.map(\.disposition), [.duplicate])
        store.setConfirmedFileImportDestination(courseID: nextCourseID)
        waitForStage(.reviewing, in: store)
        XCTAssertEqual(store.confirmedFileImport?.candidates.map(\.disposition), [.ready])
        confirmAndWaitIdle(in: store)

        XCTAssertEqual(try Data(contentsOf: nextRoot.appendingPathComponent("文稿/同名.txt")), setup.content)
        XCTAssertEqual(try Data(contentsOf: setup.courseRoot.appendingPathComponent("文稿/同名 2.txt")), setup.content)
        XCTAssertEqual(try Data(contentsOf: setup.existing), setup.existingContent)
        XCTAssertEqual(store.courseMaterials(in: nextCourseID).count, 1)
        for file in setup.files { XCTAssertEqual(try Data(contentsOf: file), setup.content) }
    }

    func testReviewedDuplicateImportsWhenDestinationDisappears() throws {
        let f = try makeFixture()
        let content = Data("same".utf8)
        let source = try f.writeOutside("已存在.txt", "same")
        let destination = f.commonMaterial("已存在.txt")
        try content.write(to: destination)

        prepareAndWait([source], in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.duplicate])
        try FileManager.default.removeItem(at: destination)
        confirmAndWaitIdle(in: f.store)

        XCTAssertEqual(f.store.importedItems.filter { $0.subtitle == "已存在.txt" }.count, 1)
        XCTAssertEqual(try Data(contentsOf: destination), content)
        XCTAssertEqual(try Data(contentsOf: source), content)
    }

    func testReviewedCourseDuplicateKeepsBothWhenDestinationChanges() throws {
        let f = try makeFixture()
        let courseID = try f.store.createCourseInLibrary(title: "确认后变更")
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        let content = Data("original".utf8)
        let changed = Data("external edit".utf8)
        let source = try f.writeOutside("讲义.txt", "original")
        let destination = courseRoot.appendingPathComponent("文稿/讲义.txt")
        try content.write(to: destination)

        prepareAndWait([source], courseID: courseID, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.duplicate])
        try changed.write(to: destination)
        confirmAndWaitIdle(in: f.store)

        XCTAssertEqual(try Data(contentsOf: destination), changed)
        XCTAssertEqual(try Data(contentsOf: courseRoot.appendingPathComponent("文稿/讲义 2.txt")), content)
        XCTAssertEqual(try Data(contentsOf: source), content)
    }

    func testCourseDuplicateUsesSuccessfulRenamedRepresentative() throws {
        let f = try makeFixture()
        let courseID = try f.store.createCourseInLibrary(title: "同名另存恢复")
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        let original = courseRoot.appendingPathComponent("文稿/同名.txt")
        let originalContent = Data("existing".utf8)
        try originalContent.write(to: original)
        let content = Data("same new content".utf8)
        let files = try f.makeOutsideCopies(["a", "b"], name: "同名.txt", content: "same new content")

        prepareAndWait(files, courseID: courseID, in: f.store)
        XCTAssertEqual(
            f.store.confirmedFileImport?.candidates.map(\.disposition),
            [.conflict(suggestedFileName: "同名 2.txt"), .duplicate]
        )
        confirmAndWaitIdle(in: f.store)

        XCTAssertEqual(try Data(contentsOf: original), originalContent)
        XCTAssertEqual(try Data(contentsOf: courseRoot.appendingPathComponent("文稿/同名 2.txt")), content)
        XCTAssertFalse(fileExists(courseRoot.appendingPathComponent("文稿/同名 3.txt")))
        for file in files { XCTAssertEqual(try Data(contentsOf: file), content) }
    }

    func testHTMLDuplicateUsesStoredRenamedCopyWithoutReembeddingLibraryResources() throws {
        let f = try makeFixture()
        let html = "<html><body><iframe src=\"frame.html\"></iframe></body></html>"
        let content = Data(html.utf8)
        let files = try f.makeOutsideCopies(["a", "b"], name: "页面.html", content: html)
        let original = f.commonMaterial("页面.html")
        let originalContent = Data("<html><body>different existing page</body></html>".utf8)
        try originalContent.write(to: original)
        let neighboringFrame = f.commonMaterial("frame.html")
        let frameContent = Data("<html><body>unrelated library frame</body></html>".utf8)
        try frameContent.write(to: neighboringFrame)
        let expectedImportedBytes = try XCTUnwrap(HTMLResourceImport.dataIfHTML(at: files[0]))

        prepareAndWait(files, in: f.store)
        XCTAssertEqual(
            f.store.confirmedFileImport?.candidates.map(\.disposition),
            [.conflict(suggestedFileName: "页面 2.html"), .duplicate]
        )
        confirmAndWaitIdle(in: f.store)

        let copied = f.commonMaterial("页面 2.html")
        XCTAssertEqual(try Data(contentsOf: copied), expectedImportedBytes)
        XCTAssertNotEqual(try HTMLResourceImport.dataIfHTML(at: copied), expectedImportedBytes)
        XCTAssertFalse(fileExists(f.commonMaterial("页面 3.html")))
        XCTAssertEqual(try Data(contentsOf: original), originalContent)
        XCTAssertEqual(try Data(contentsOf: neighboringFrame), frameContent)
        for file in files { XCTAssertEqual(try Data(contentsOf: file), content) }
    }

    func testInitialCourseMarkdownImportsAsMaterialOnly() throws {
        let f = try makeFixture()
        let content = Data("# 初始文稿\n\n正文".utf8)
        let source = try f.writeOutside("初始文稿.md", "# 初始文稿\n\n正文")
        let courseID = try f.store.createCourseInLibrary(title: "初始资料")

        f.store.prepareInitialCourseImportAfterEntryDismissal([source], courseID: courseID)
        waitForStage(.reviewing, in: f.store)
        XCTAssertFalse(try XCTUnwrap(f.store.confirmedFileImport).importsMarkdownAsNotes)
        confirmAndWaitIdle(in: f.store)

        let item = try XCTUnwrap(f.store.courseMaterials(in: courseID).first)
        XCTAssertFalse(item.isNotebookNote)
        XCTAssertTrue(item.isCourseMaterial)
        XCTAssertEqual(item.storage, .courseOwned(ownerCourseID: courseID, relativePath: "文稿/初始文稿.md"))
        XCTAssertTrue(f.store.courseNotes(in: courseID).isEmpty)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(f.store.resolvedLibraryURL(for: item))), content)
        XCTAssertEqual(try Data(contentsOf: source), content)
    }

    func testSameNameCollisionGroupComparesEveryEarlierContent() throws {
        let f = try makeFixture()
        let files = [
            try f.writeOutside("a/同名.txt", "A"),
            try f.writeOutside("b/同名.txt", "B"),
            try f.writeOutside("c/同名.txt", "B")
        ]

        f.store.librarySearch = "旧搜索"
        f.store.showLibrary = false
        prepareAndWait(files, in: f.store)

        XCTAssertEqual(
            f.store.confirmedFileImport?.candidates.map(\.disposition),
            [.ready, .conflict(suggestedFileName: "同名 2.txt"), .duplicate]
        )
        confirmAndWaitIdle(in: f.store)
        XCTAssertNil(f.store.confirmedFileImport)
        XCTAssertEqual(f.store.recentlyImportedItemIDs.count, 2)
        XCTAssertEqual(f.store.librarySearch, "")
        XCTAssertTrue(f.store.showLibrary)
        XCTAssertTrue(f.store.transientNoteStatus?.contains("1 个已存在") == true)
        XCTAssertEqual(Set(try directoryContents(f.commonMaterials)), Set(["同名.txt", "同名 2.txt"]))
    }

    func testSameNameHTMLUsesNormalizedImportedContentsForDuplicates() throws {
        let f = try makeFixture()
        let first = try f.writeOutside("a/同名.html", "<html><body><img src=\"甲.png\"></body></html>")
        let second = try f.writeOutside("b/同名.html", "<html><body><img src=\"乙.png\"></body></html>")
        let image = Data([0x89, 0x50, 0x4e, 0x47])
        try image.write(to: first.deletingLastPathComponent().appendingPathComponent("甲.png"))
        try image.write(to: second.deletingLastPathComponent().appendingPathComponent("乙.png"))
        XCTAssertNotEqual(try Data(contentsOf: first), try Data(contentsOf: second))

        let plan = WorkspaceStore.makeConfirmedFileImportPlan(
            urls: [first, second], destination: f.commonMaterials, markdownOnly: false
        )
        XCTAssertEqual(plan.candidates.map(\.disposition), [.ready, .duplicate])
    }

    func testMixedFolderListsRecursiveUnsupportedFilesWithoutFollowingSymlinks() throws {
        let f = try makeFixture()
        let folder = f.outside.appendingPathComponent("资料包", isDirectory: true)
        let nested = folder.appendingPathComponent("附件", isDirectory: true)
        _ = try f.writeOutside("资料包/讲义.pdf", "pdf")
        _ = try f.writeOutside("资料包/附件/原件.zip", "zip")
        let outsideSecret = f.root.appendingPathComponent("边界外.zip")
        try Data("secret".utf8).write(to: outsideSecret)
        try FileManager.default.createSymbolicLink(
            at: nested.appendingPathComponent("边界外.zip"),
            withDestinationURL: outsideSecret
        )

        prepareAndWait([folder], in: f.store)
        let batch = try XCTUnwrap(f.store.confirmedFileImport)
        XCTAssertEqual(batch.candidates.map { $0.sourceURL.lastPathComponent }, ["讲义.pdf"])
        XCTAssertEqual(batch.unsupportedNames, ["资料包/附件/原件.zip"])
        XCTAssertEqual(batch.skippedCount, 1)
    }

    func testSelectedRootDirectorySymlinkIsNotTraversed() throws {
        let f = try makeFixture()
        let outsideDirectory = f.root.appendingPathComponent("边界外目录", isDirectory: true)
        try createDirectories([outsideDirectory])
        try Data("outside".utf8).write(to: outsideDirectory.appendingPathComponent("边界外.pdf"))
        let linkedRoot = f.outside.appendingPathComponent("链接资料包", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: outsideDirectory)

        let expansion = CourseProjectFileWorker.expandedImportSelection(from: [linkedRoot], markdownOnly: false)
        XCTAssertTrue(expansion.supported.isEmpty)
        XCTAssertTrue(expansion.unsupportedNames.isEmpty)
        XCTAssertTrue(expansion.unavailableSourceURLs.isEmpty)
    }

    func testNestedDirectorySymlinkIsNotTraversed() throws {
        let f = try makeFixture()
        let selectedRoot = f.outside.appendingPathComponent("资料包", isDirectory: true)
        let outsideDirectory = f.root.appendingPathComponent("边界外目录", isDirectory: true)
        try createDirectories([selectedRoot, outsideDirectory])
        let safe = try f.writeOutside("资料包/安全.pdf", "safe")
        try Data("outside".utf8).write(to: outsideDirectory.appendingPathComponent("边界外.pdf"))
        try FileManager.default.createSymbolicLink(
            at: selectedRoot.appendingPathComponent("链接目录", isDirectory: true),
            withDestinationURL: outsideDirectory
        )

        let expansion = CourseProjectFileWorker.expandedImportSelection(from: [selectedRoot], markdownOnly: false)
        XCTAssertEqual(expansion.supported, [safe.standardizedFileURL])
        XCTAssertTrue(expansion.unsupportedNames.isEmpty)
        XCTAssertTrue(expansion.unavailableSourceURLs.isEmpty)
    }

    func testConfirmationRejectsSourceReplacedBySymbolicLink() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("讲义.txt", "preview")
        let outside = f.root.appendingPathComponent("边界外.txt")
        try Data("outside".utf8).write(to: outside)

        prepareAndWait([source], in: f.store)
        try FileManager.default.removeItem(at: source)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: outside)

        confirmAndWait(.finished, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.failures.map(\.sourceURL), [source])
        XCTAssertFalse(fileExists(f.commonMaterial("讲义.txt")))
    }

    func testConfirmationRejectsCommonDirectoryReplacedBySymbolicLink() throws {
        let f = try makeFixture()
        let source = try f.writeOutside("讲义.txt")
        let outsideDirectory = f.root.appendingPathComponent("边界外目录", isDirectory: true)
        try createDirectories([outsideDirectory])

        prepareAndWait([source], in: f.store)
        try FileManager.default.removeItem(at: f.commonMaterials)
        try FileManager.default.createSymbolicLink(at: f.commonMaterials, withDestinationURL: outsideDirectory)

        confirmAndWait(.finished, in: f.store)
        XCTAssertEqual(f.store.confirmedFileImport?.failures.map(\.sourceURL), [source])
        XCTAssertFalse(fileExists(outsideDirectory.appendingPathComponent("讲义.txt")))
    }

    // MARK: - Helpers

    private func fileExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func directoryContents(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path)
    }

    private func createDirectories(_ urls: [URL]) throws {
        for url in urls {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func makeTempDirectory(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeStagingDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeiBeiDroppedFiles-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeFailingRepresentativeCourseSetup(
        title: String,
        verifyReviewDispositions: Bool
    ) throws -> (fixture: Fixture, courseID: UUID, courseRoot: URL, existing: URL, existingContent: Data, files: [URL], content: Data, isArmed: () -> Bool) {
        var failNextStaging = false
        let f = try makeFixture { stage in
            if failNextStaging, stage == .beforeCourseFileStagingCopy {
                failNextStaging = false
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let courseID = try f.store.createCourseInLibrary(title: title)
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        let existing = courseRoot.appendingPathComponent("文稿/同名.txt")
        let existingContent = Data("different existing content".utf8)
        try existingContent.write(to: existing)
        let content = Data("same".utf8)
        let files = try f.makeOutsideCopies(["a", "b"], name: "同名.txt", content: "same")
        prepareAndWait(files, courseID: courseID, in: f.store)
        if verifyReviewDispositions {
            XCTAssertEqual(f.store.confirmedFileImport?.candidates.map(\.disposition), [.conflict(suggestedFileName: "同名 2.txt"), .duplicate])
        }
        failNextStaging = true
        confirmAndWait(.finished, in: f.store)
        return (f, courseID, courseRoot, existing, existingContent, files, content, { failNextStaging })
    }

    private func seedFinishedBatchWithPending(failed: URL, failure: ConfirmedFileImportFailure, waiting: URL, in store: WorkspaceStore) {
        store.confirmedFileImport = ConfirmedFileImportBatch(
            id: UUID(), sourceURLs: [failed], sourceFolderNames: [], courseID: nil,
            importsMarkdownAsNotes: false, stage: .importing, failures: [failure]
        )
        store.prepareConfirmedFileImport([waiting])
        store.confirmedFileImport?.stage = .finished
    }

    private func prepareAndWait(_ urls: [URL], courseID: UUID? = nil, asNotes: Bool = false, in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        store.prepareConfirmedFileImport(urls, courseID: courseID, asNotes: asNotes)
        waitForStage(.reviewing, in: store, file: file, line: line)
    }

    private func importAndWait(_ urls: [URL], courseID: UUID? = nil, asNotes: Bool = false, in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        prepareAndWait(urls, courseID: courseID, asNotes: asNotes, in: store, file: file, line: line)
        confirmAndWaitIdle(in: store, file: file, line: line)
    }

    private func retryAndWait(in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        store.retryFailedConfirmedFileImport()
        waitForStage(.reviewing, in: store, file: file, line: line)
    }

    private func confirmAndWait(_ stage: ConfirmedFileImportStage, in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        store.confirmFileImport()
        waitForStage(stage, in: store, file: file, line: line)
    }

    private func confirmAndWaitIdle(in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        store.confirmFileImport()
        waitForImportIdle(in: store, file: file, line: line)
    }

    private func waitForStage(_ stage: ConfirmedFileImportStage, in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while store.confirmedFileImport?.stage != stage, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(store.confirmedFileImport?.stage, stage, file: file, line: line)
    }

    private func waitForImportIdle(in store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while (store.confirmedFileImport != nil || store.confirmedFileImportTask != nil), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertNil(store.confirmedFileImport, file: file, line: line)
        XCTAssertNil(store.confirmedFileImportTask, file: file, line: line)
    }

    private func makeFixture(
        mutationHook: @escaping (CourseProjectMutationStage) throws -> Void = { _ in },
        securityScopeStopper: @escaping (URL) -> Void = { _ in }
    ) throws -> Fixture {
        let root = try makeTempDirectory("weibei-confirmed-import")
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let library = root.appendingPathComponent("library", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try createDirectories([workspace, library, outside])
        let store = WorkspaceStore(
            workspaceDirectory: workspace,
            courseRootBookmarkMaker: { Data($0.standardizedFileURL.path.utf8) },
            courseRootBookmarkResolver: { data in
                guard let path = String(data: data, encoding: .utf8) else { return nil }
                return CourseProjectResolvedBookmark(url: URL(fileURLWithPath: path), isStale: false)
            },
            courseSecurityScopeStarter: { _ in true },
            courseSecurityScopeStopper: securityScopeStopper,
            courseProjectMutationHook: mutationHook,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        // These fixture assertions deliberately inspect Chinese localized feedback.
        store.interfaceLanguage = .chinese
        try store.configureCourseLibrary(at: library)
        return Fixture(root: root, library: library, outside: outside, store: store)
    }
}
