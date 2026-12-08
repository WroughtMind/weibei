import Foundation
@testable import WeiBei
import WeiBeiCore
import XCTest

/// 阶段3 容断与 iCloud 占位符专项验证（计划 §5 阶段3 第5步）。
@MainActor
final class TransientToleranceSafetyTests: XCTestCase {
    private struct Fixture {
        let base: URL
        let library: URL
        let store: WorkspaceStore

        @MainActor
        func importItem(
            courseID: UUID,
            fileName: String,
            content: String,
            role: CourseOwnedFileRole
        ) throws -> (item: StudyItem, url: URL) {
            let source = base.appendingPathComponent(fileName)
            try content.write(to: source, atomically: true, encoding: .utf8)
            let item = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: role).item
            let url = try XCTUnwrap(store.resolvedLibraryURL(for: item))
            return (item, url)
        }
    }

    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testPlaceholderLogicalNameParsing() {
        XCTAssertEqual(CourseProjectFileWorker.logicalName(forICloudPlaceholderFileName: ".讲义.md.icloud"), "讲义.md")
        XCTAssertEqual(CourseProjectFileWorker.logicalName(forICloudPlaceholderFileName: ".论文.pdf.icloud"), "论文.pdf")
        XCTAssertNil(CourseProjectFileWorker.logicalName(forICloudPlaceholderFileName: "讲义.md"))
        XCTAssertNil(CourseProjectFileWorker.logicalName(forICloudPlaceholderFileName: ".DS_Store"))
        XCTAssertNil(CourseProjectFileWorker.logicalName(forICloudPlaceholderFileName: ".icloud"))
    }

    func testEntryPresenceNeverAbsentWhenPlaceholderExists() throws {
        let base = try makeTempRoot("weibei-phase3-presence")
        let dir = base.appendingPathComponent("课程", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let logical = dir.appendingPathComponent("讲义.md")
        let placeholder = dir.appendingPathComponent(".讲义.md.icloud")
        try "占位".write(to: placeholder, atomically: true, encoding: .utf8)

        guard case .presentUnmaterialized = CourseProjectFileWorker.entryPresence(at: logical) else {
            return XCTFail("逻辑路径缺席但占位符在，应为 presentUnmaterialized")
        }
        try FileManager.default.removeItem(at: placeholder)
        guard case .absent = CourseProjectFileWorker.entryPresence(at: logical) else {
            return XCTFail("占位符删除后应为 absent")
        }
    }

    func testGrayStateNotEnteredForPlaceholder() throws {
        let f = try makeFixture("weibei-phase3-gray")
        let courseID = try f.store.createCourseInLibrary(title: "占位课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "讲义.md", content: "讲义正文", role: .material)

        // Finder 里实体被驱逐成 iCloud 占位符（内容替换为占位文件形态）。
        try replaceWithICloudPlaceholder(at: backingURL)
        try reconcile(f.store)

        XCTAssertNil(f.store.fileMissingSinceByItemID[item.id], "占位符在场不得进入灰态")
        XCTAssertNotNil(f.store.importedItems.first { $0.id == item.id }, "条目必须保留")
        XCTAssertEqual(f.store.displaySubtitle(for: item), item.subtitle)
    }

    func testStartupDigestMismatchDoesNotUnlinkNotes() throws {
        let f = try makeFixture("weibei-phase3-unlink")
        let courseID = try f.store.createCourseInLibrary(title: "断链课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "笔记.md", content: "原始正文", role: .note)

        // 外部改动：digest 与记录不符。
        try "外部修改后的内容".write(to: backingURL, atomically: true, encoding: .utf8)
        f.store.refreshRuntimeItemURLs()

        XCTAssertNotNil(f.store.importedItems.first { $0.id == item.id }?.urlPath, "笔记 digest 不符不再启动断链，路径必须保留（计划 §5 阶段3）")
    }

    func testStartupDigestMismatchDoesNotUnlinkMaterials() throws {
        let f = try makeFixture("weibei-material-unlink")
        let courseID = try f.store.createCourseInLibrary(title: "资料断链课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "讲义.txt", content: "原始讲义", role: .material)
        XCTAssertFalse(item.isNotebookNote, "前提：必须走资料路径，不能被当成笔记")
        XCTAssertNotNil(item.contentDigest, "前提：资料须带 digest，才能覆盖旧启动哈希路径")

        try "外部改过的讲义".write(to: backingURL, atomically: true, encoding: .utf8)
        f.store.refreshRuntimeItemURLs()

        XCTAssertNotNil(f.store.importedItems.first { $0.id == item.id }?.urlPath, "资料 digest 不符不得启动断链，路径必须保留（文件即真相）")
    }

    func testReconciliationAdoptsExternalMaterialContentAndRefreshesDigest() throws {
        let f = try makeFixture("weibei-material-reconcile-digest")
        let courseID = try f.store.createCourseInLibrary(title: "资料对账课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "讲义.txt", content: "原始讲义", role: .material)
        XCTAssertFalse(item.isNotebookNote, "前提：必须走资料路径")
        let originalDigest = try XCTUnwrap(item.contentDigest)

        try "外部改过的讲义，对账应采用".write(to: backingURL, atomically: true, encoding: .utf8)
        f.store.refreshRuntimeItemURLs()
        try reconcile(f.store)

        let refreshed = try XCTUnwrap(f.store.importedItems.first { $0.id == item.id })
        let adopted = try CourseProjectFileWorker.snapshotFile(at: backingURL)
        XCTAssertNotNil(refreshed.urlPath, "对账后资料仍可打开")
        XCTAssertEqual(refreshed.contentDigest, adopted.sha256, "对账须采用外部新内容并刷新 digest")
        XCTAssertNotEqual(refreshed.contentDigest, originalDigest, "外部改动后 digest 必须变化")
    }

    /// 瞬断无横幅（计划 §5 阶段3 第5步）：文件缺席/未物化场景只保留条内状态，
    /// 不再弹重要操作横幅。
    func testTransientUnavailabilityShowsNoBanner() throws {
        let f = try makeFixture("weibei-phase3-banner")
        let courseID = try f.store.createCourseInLibrary(title: "横幅课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "笔记.md", content: "正文", role: .note)
        f.store.select(itemID: item.id)
        XCTAssertEqual(f.store.activeNoteItemID, item.id, "前提：条目须为活跃笔记")

        // iCloud 瞬断形态：文件暂时缺席。
        try FileManager.default.removeItem(at: backingURL)
        f.store.setNoteFileError("无法读取原 Markdown：\(backingURL.lastPathComponent)", for: item.id)

        XCTAssertNil(f.store.importantOperationError, "文件缺席属瞬态不可用，不得弹重要操作横幅（条内状态呈现）")
        XCTAssertNotNil(f.store.noteOperationErrorsByItemID[item.id], "条内错误状态必须保留，可见性不回退")
    }

    func testWatcherRegistersExternallyAddedCourseFile() throws {
        let f = try makeFixture("weibei-watch-add")
        defer { f.store.stopCourseFileMaintenance() }
        let courseID = try f.store.createCourseInLibrary(title: "监视新增课")
        let root = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        try startWatcherAndWaitReady(f.store)

        let materials = root.appendingPathComponent(CourseLibraryLayout.courseMaterialsDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: materials, withIntermediateDirectories: true)
        let added = materials.appendingPathComponent("外部新增.txt")
        try "Finder 丢进来的讲义".write(to: added, atomically: true, encoding: .utf8)

        try waitUntil { f.store.importedItems.contains { $0.urlPath == added.path } }
        XCTAssertTrue(f.store.importedItems.contains { $0.urlPath == added.path }, "外部新增文件必须被监视对账登记")
    }

    func testWatcherAdoptsExternalCourseFileEdit() throws {
        let f = try makeFixture("weibei-watch-edit")
        defer { f.store.stopCourseFileMaintenance() }
        let courseID = try f.store.createCourseInLibrary(title: "监视改动课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "讲义.txt", content: "原始讲义", role: .material)
        XCTAssertFalse(item.isNotebookNote, "前提：必须走资料路径")
        let originalDigest = try XCTUnwrap(item.contentDigest)
        try startWatcherAndWaitReady(f.store)

        try "外部改过的讲义，监视应采用".write(to: backingURL, atomically: true, encoding: .utf8)

        try waitUntil { f.store.importedItems.first { $0.id == item.id }?.contentDigest != originalDigest }
        let refreshed = try XCTUnwrap(f.store.importedItems.first { $0.id == item.id })
        let adopted = try CourseProjectFileWorker.snapshotFile(at: backingURL)
        XCTAssertEqual(refreshed.contentDigest, adopted.sha256)
        XCTAssertNotNil(refreshed.urlPath)
    }

    func testWatcherKeepsICloudPlaceholderFromDeletion() throws {
        let f = try makeFixture("weibei-watch-icloud")
        defer { f.store.stopCourseFileMaintenance() }
        let courseID = try f.store.createCourseInLibrary(title: "监视占位课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "讲义.md", content: "讲义正文", role: .material)
        try startWatcherAndWaitReady(f.store)

        try replaceWithICloudPlaceholder(at: backingURL)

        try waitUntil {
            f.store.importedItems.contains(where: { $0.id == item.id }) && f.store.fileMissingSinceByItemID[item.id] == nil
        }
        XCTAssertNil(f.store.fileMissingSinceByItemID[item.id])
        XCTAssertNotNil(f.store.importedItems.first { $0.id == item.id })
    }

    func testWatcherMarksMissingCourseFileAsGrayWithoutWaitingFallback() throws {
        let f = try makeFixture("weibei-watch-delete")
        defer { f.store.stopCourseFileMaintenance() }
        let courseID = try f.store.createCourseInLibrary(title: "监视删除课")
        let (item, backingURL) = try f.importItem(courseID: courseID, fileName: "讲义.txt", content: "将被删的讲义", role: .material)
        try startWatcherAndWaitReady(f.store)

        try FileManager.default.removeItem(at: backingURL)

        try waitUntil { f.store.fileMissingSinceByItemID[item.id] != nil }
        XCTAssertNotNil(f.store.importedItems.first { $0.id == item.id })
    }

    // MARK: - Helpers

    private func makeTempRoot(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makeFixture(_ name: String) throws -> Fixture {
        let base = try makeTempRoot(name)
        let workspace = base.appendingPathComponent("workspace", isDirectory: true)
        let library = base.appendingPathComponent("资料库", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = WorkspaceStore(workspaceDirectory: workspace, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        try store.configureCourseLibrary(at: library)
        return Fixture(base: base, library: library, store: store)
    }

    private func replaceWithICloudPlaceholder(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        try "占位".write(to: placeholder, atomically: true, encoding: .utf8)
    }

    private func reconcile(_ store: WorkspaceStore) throws {
        try store.waitForCourseFileOperation { await store.reconcileCourseFilesNow() }
    }

    private func startWatcherAndWaitReady(_ store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) throws {
        store.startCourseFileMaintenance()
        try waitUntil(file: file, line: line) {
            store.courseFileWatchDirectoryCountForSelfCheck() > 0 && !store.courseReconciliationInFlight
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        XCTFail("监视对账未在时限内完成", file: file, line: line)
        struct Timeout: Error {}
        throw Timeout()
    }
}

/// 纯异步扫描用例独立成类：与同步 store 用例隔离，避免 XCTest 混排上下文。
final class TransientToleranceScanTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testScanRecognizesPlaceholderAsMaterialItem() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("weibei-phase3-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let courseRoot = base.appendingPathComponent("课程", isDirectory: true)
        let docsDir = courseRoot.appendingPathComponent("文稿", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try "占位".write(to: docsDir.appendingPathComponent(".讲义.md.icloud"), atomically: true, encoding: .utf8)
        try Data("%PDF-1.4\n".utf8).write(to: docsDir.appendingPathComponent(".论文.pdf.icloud"), options: [.atomic])
        try FileManager.default.createDirectory(at: docsDir.appendingPathComponent(".git"), withIntermediateDirectories: true)

        let snapshot = try await CourseProjectFileWorker().scanCourse(at: courseRoot)

        let paths = snapshot.observations.map(\.relativePath)
        XCTAssertTrue(paths.contains("文稿/讲义.md"), "占位符应还原为逻辑路径；实际：\(paths)")
        XCTAssertTrue(paths.contains("文稿/论文.pdf"))
        XCTAssertFalse(paths.contains { $0.contains(".icloud") }, "不应出现占位符原始名")
        XCTAssertFalse(paths.contains { $0.contains(".git") }, "其他隐藏目录仍应跳过")
    }
}
