import Foundation
@testable import WeiBei
import WeiBeiCore
import XCTest

@MainActor
final class LibraryMigrationSafetyTests: XCTestCase {
    private struct Fixture {
        let base: URL
        let workspace: URL
        let library: URL
        let store: WorkspaceStore
    }

    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testMigrateLibraryMovesTreeAndRebinds() throws {
        let f = try makeFixture("weibei-migration-move", libraryName: "旧资料库")
        let destination = f.base.appendingPathComponent("新资料库", isDirectory: true)
        let courseID = try f.store.createCourseInLibrary(title: "迁移课")
        let noteSource = f.base.appendingPathComponent("第一讲.md")
        try "第一讲正文".write(to: noteSource, atomically: true, encoding: .utf8)
        _ = try f.store.importFileIntoCourseForSelfCheck(noteSource, courseID: courseID, role: .material)

        // The published folder may have a different identity, for example after copying to another volume.
        let courseIndex = try XCTUnwrap(f.store.courses.firstIndex { $0.id == courseID })
        f.store.courses[courseIndex].sourceRootIdentity?.volumeID &+= 1
        let result = try migrate(f.store, to: destination)

        XCTAssertEqual(result.destination.standardizedFileURL, destination.standardizedFileURL)
        let leftoverEntries = (try? FileManager.default.contentsOfDirectory(atPath: f.library.path)) ?? []
        XCTAssertTrue(leftoverEntries.isEmpty, "旧资料库目录残留：\(leftoverEntries)，当前绑定=\(f.store.courseLibraryRootPath ?? "nil")")
        XCTAssertTrue(fileExists(destination.appendingPathComponent("迁移课/.weibei/course.json")))
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, destination.standardizedFileURL)
        XCTAssertEqual(f.store.courseLibraryRootPath, destination.standardizedFileURL.path)
        let movedCourseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        XCTAssertTrue(movedCourseRoot.path.hasPrefix(destination.path))
        XCTAssertEqual(f.store.course(withID: courseID)?.sourceRootIdentity, CourseProjectFileWorker.identity(at: movedCourseRoot))
        XCTAssertEqual(f.store.courseManifestCourseID(at: movedCourseRoot), courseID)
        XCTAssertTrue(fileExists(movedCourseRoot.appendingPathComponent(".weibei/course.json")))
        let migratedItem = try XCTUnwrap(f.store.importedItems.first {
            if case .courseOwned = $0.storage { return true }
            return false
        })
        let itemURL = try XCTUnwrap(f.store.resolvedLibraryURL(for: migratedItem))
        XCTAssertTrue(itemURL.path.hasPrefix(destination.path))
        XCTAssertTrue(fileExists(itemURL))
        XCTAssertEqual(try String(contentsOf: itemURL, encoding: .utf8), "第一讲正文")
    }

    func testFailedBookmarkRestoresBothOriginalTreeAndDestinationIdentity() throws {
        let f = try makeFixture("weibei-migration-bookmark", bookmarkMaker: {
            $0.lastPathComponent == "目标" ? nil : Data($0.standardizedFileURL.path.utf8)
        })
        let destination = f.base.appendingPathComponent("目标", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let oldDestination = try XCTUnwrap(CourseProjectFileWorker.identity(at: destination))
        let id = try f.store.createCourseInLibrary(title: "迁移课")
        assertMigrationThrows(f.store, to: destination, "新库授权不可用时恢复原库和空目标") {
            if case .bookmarkUnavailable = $0 { return true }
            return false
        }
        XCTAssertEqual(CourseProjectFileWorker.identity(at: destination), oldDestination)
        XCTAssertEqual(f.store.courseManifestCourseID(at: f.library.appendingPathComponent("迁移课")), id)
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, f.library.standardizedFileURL)
        XCTAssertNil(f.store.libraryMigrationProgress)
        XCTAssertFalse(f.store.libraryLocationBusy)
    }

    func testMigrationProtectsHiddenUserFiles() throws {
        let f = try makeFixture("weibei-migration-hidden")
        let destination = f.base.appendingPathComponent("目标", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let hidden = destination.appendingPathComponent(".重要.md")
        try "原件".write(to: hidden, atomically: true, encoding: .utf8)
        let result = try migrate(f.store, to: destination)
        XCTAssertEqual(result.destination.lastPathComponent, CourseLibraryLayout.defaultFolderName)
        XCTAssertEqual(try String(contentsOf: hidden, encoding: .utf8), "原件")
    }

    func testCopyMigrationOnlyRetiresUnchangedOriginalsAfterConfirmation() async throws {
        let f = try makeFolders("weibei-migration-copy")
        let note = f.library.appendingPathComponent("笔记.md")
        try "原文".write(to: note, atomically: true, encoding: .utf8)
        let id = try XCTUnwrap(CourseProjectFileWorker.identity(at: f.library))
        let destination = f.base.appendingPathComponent("新位置", isDirectory: true)
        let bystander = f.base.appendingPathComponent("新位置-weibei-migrating")
        try "其他文稿".write(to: bystander, atomically: true, encoding: .utf8)
        var phases: [LibraryMigrationProgress] = []
        let worker = CourseProjectFileWorker()
        let receipt = try await worker.copyAndPublishLibrary(from: f.library, identity: id, to: destination) {
            phases.append($0)
        }
        XCTAssertTrue(phases.contains(.copying(0, receipt.itemCount)))
        XCTAssertTrue(phases.contains(.copying(receipt.itemCount, receipt.itemCount)))
        XCTAssertTrue(phases.contains(.checking(0, receipt.itemCount)))
        XCTAssertTrue(phases.contains(.checking(receipt.itemCount, receipt.itemCount)))
        XCTAssertEqual(try String(contentsOf: bystander, encoding: .utf8), "其他文稿")
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "原文")
        try "后来的编辑".write(to: note, atomically: true, encoding: .utf8)
        let retired = await worker.retireOriginalLibrary(receipt)
        XCTAssertFalse(retired)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "后来的编辑")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("笔记.md"), encoding: .utf8), "原文")
        let restored = await worker.undoPublication(receipt)
        XCTAssertTrue(restored)
        XCTAssertFalse(fileExists(destination))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "后来的编辑")
    }

    func testCopyMigrationRejectsRacingDestinationWithoutTouchingEitherTree() async throws {
        let f = try makeFolders("weibei-migration-race")
        let note = f.library.appendingPathComponent("笔记.md")
        try "原文".write(to: note, atomically: true, encoding: .utf8)
        let id = try XCTUnwrap(CourseProjectFileWorker.identity(at: f.library))
        let destination = f.base.appendingPathComponent("新位置", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let other = destination.appendingPathComponent("其他文件.md")
        do {
            _ = try await CourseProjectFileWorker().copyAndPublishLibrary(from: f.library, identity: id, to: destination) {
                if $0 == .moving { try? "原有文件".write(to: other, atomically: true, encoding: .utf8) }
            }
            XCTFail("复制期间目标变为非空，必须中止")
        } catch CourseProjectRootError.destinationNotEmpty {}
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "原文")
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "原有文件")
    }

    func testMigrateLibraryRejectsNestedAndLibraryItself() throws {
        let f = try makeFixture("weibei-migration-reject")
        let courseID = try f.store.createCourseInLibrary(title: "课程甲")

        assertMigrationThrows(f.store, to: f.library.appendingPathComponent("嵌套目标", isDirectory: true), "嵌套目标应被拒绝") {
            if case .destinationInsideLibrary = $0 { return true }
            return false
        }
        assertMigrationThrows(f.store, to: f.library, "库自身应被拒绝") {
            if case .destinationIsLibrary = $0 { return true }
            return false
        }
        // 所选文件夹的「魏碑资料库」子位置已经是另一个资料库时，同样拒绝。
        let withNestedLibrary = f.base.appendingPathComponent("内含资料库", isDirectory: true)
        try writeCourseManifest(at: withNestedLibrary.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true))
        assertMigrationThrows(f.store, to: withNestedLibrary, "目标下的魏碑资料库子目录已是资料库时应被拒绝") {
            if case .destinationIsLibrary = $0 { return true }
            return false
        }

        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        XCTAssertEqual(f.store.courseManifestCourseID(at: courseRoot), courseID)
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, f.library.standardizedFileURL)
        XCTAssertTrue(fileExists(courseRoot.appendingPathComponent(".weibei/course.json")))
    }

    /// 审查 L2：用户几乎选不到空文件夹。非空、又不是资料库的所选文件夹，
    /// 迁移目标改为「所选文件夹/魏碑资料库」子目录，原有内容一律不动。
    func testMigrateLibraryIntoNonEmptyFolderCreatesWeiBeiSubdirectory() throws {
        let f = try makeFixture("weibei-migration-nonempty")
        let courseID = try f.store.createCourseInLibrary(title: "课程乙")

        let nonEmpty = f.base.appendingPathComponent("非空目录", isDirectory: true)
        try FileManager.default.createDirectory(at: nonEmpty, withIntermediateDirectories: true)
        let bystander = nonEmpty.appendingPathComponent("其他文件.txt")
        try "别人的文件，不许动".write(to: bystander, atomically: true, encoding: .utf8)

        let result = try migrate(f.store, to: nonEmpty)
        let expectedDestination = nonEmpty.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true)
        XCTAssertEqual(result.destination.standardizedFileURL, expectedDestination.standardizedFileURL, "非空非库目标应迁入其下的魏碑资料库子目录")
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, expectedDestination.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: bystander, encoding: .utf8), "别人的文件，不许动")
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        XCTAssertTrue(courseRoot.path.hasPrefix(expectedDestination.path))
        XCTAssertEqual(f.store.courseManifestCourseID(at: courseRoot), courseID)
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: f.library.path)) ?? []
        XCTAssertTrue(leftover.isEmpty, "旧库目录残留：\(leftover)")
    }

    /// 审查 L2：只含 `.DS_Store` 的文件夹按「空」处理，直接迁入，不再报非空。
    func testMigrateLibraryTreatsHiddenOnlyFolderAsEmpty() throws {
        let f = try makeFixture("weibei-migration-dsstore")
        _ = try f.store.createCourseInLibrary(title: "课程丙")

        let hiddenOnly = f.base.appendingPathComponent("只有隐藏文件", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenOnly, withIntermediateDirectories: true)
        try Data("junk".utf8).write(to: hiddenOnly.appendingPathComponent(".DS_Store"))

        let result = try migrate(f.store, to: hiddenOnly)
        XCTAssertEqual(result.destination.standardizedFileURL, hiddenOnly.standardizedFileURL, "只有隐藏文件的文件夹应视为空，直接作为迁移目标")
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, hiddenOnly.standardizedFileURL)
    }

    /// 所选文件夹的「魏碑资料库」子目录已有别的可见内容时，仍报非空。
    func testMigrateLibraryRejectsOccupiedNestedSubdirectory() throws {
        let f = try makeFixture("weibei-migration-occupied-nested")
        _ = try f.store.createCourseInLibrary(title: "课程丁")

        let selected = f.base.appendingPathComponent("目标", isDirectory: true)
        let nested = selected.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "占位".write(to: selected.appendingPathComponent("已有内容.txt"), atomically: true, encoding: .utf8)
        try "不许覆盖".write(to: nested.appendingPathComponent("重要文件.md"), atomically: true, encoding: .utf8)

        assertMigrationThrows(f.store, to: selected, "子目录已有可见内容时应报非空") {
            if case .destinationNotEmpty = $0 { return true }
            return false
        }
        XCTAssertEqual(try String(contentsOf: nested.appendingPathComponent("重要文件.md"), encoding: .utf8), "不许覆盖")
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, f.library.standardizedFileURL, "失败后必须仍绑定原库")
    }

    func testMigrateLibraryAdoptsExistingLibrary() throws {
        let f = try makeFixture("weibei-migration-adopt", libraryName: "原资料库")
        let existingLibrary = f.base.appendingPathComponent("已有资料库", isDirectory: true)
        try writeCourseManifest(at: existingLibrary)

        assertMigrationThrows(f.store, to: existingLibrary, "合法库目标应改走认领而非迁移") {
            if case .destinationIsLibrary = $0 { return true }
            return false
        }
        XCTAssertTrue(fileExists(f.library))
        XCTAssertTrue(fileExists(existingLibrary.appendingPathComponent(".weibei/course.json")))
        try f.store.configureCourseLibrary(at: existingLibrary)
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, existingLibrary.standardizedFileURL)
    }

    func testMigrateLibraryFailureKeepsOriginal() throws {
        let f = try makeFixture("weibei-migration-failure")
        let courseID = try f.store.createCourseInLibrary(title: "保留课")
        let lockedParent = f.base.appendingPathComponent("只读父目录", isDirectory: true)
        let destination = lockedParent.appendingPathComponent("目标", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedParent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedParent.path) }

        assertMigrationThrows(f.store, to: destination, "只读目标应导致迁移失败") {
            if case .migrationFailed = $0 { return true }
            return false
        }
        XCTAssertFalse(f.store.libraryMigrationInFlight)
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        XCTAssertEqual(f.store.courseManifestCourseID(at: courseRoot), courseID)
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, f.library.standardizedFileURL)
        XCTAssertTrue(fileExists(courseRoot.appendingPathComponent(".weibei/course.json")))
    }

    func testMigrateLibrarySaveFailureRestoresOriginal() throws {
        struct InjectedFailure: Error {}
        let f = try makeFixture("weibei-migration-save-failure", workspaceSnapshotWriter: { data, url in
            let snapshot = try JSONDecoder().decode(PersistedWorkspace.self, from: data)
            if snapshot.courseLibraryRootPath.map({ URL(fileURLWithPath: $0).lastPathComponent == "目标" }) == true {
                throw InjectedFailure()
            }
            WorkspaceSnapshotRecovery.rotateBackups(primary: url)
            try data.write(to: url, options: .atomic)
        })
        let destination = f.base.appendingPathComponent("目标", isDirectory: true)
        let courseID = try f.store.createCourseInLibrary(title: "保留课")

        assertMigrationThrows(f.store, to: destination, "新绑定保存失败时迁移不应返回成功") {
            if case .workspaceSaveFailed = $0 { return true }
            return false
        }
        XCTAssertEqual(f.store.courseLibraryRootURL?.standardizedFileURL, f.library.standardizedFileURL)
        XCTAssertFalse(fileExists(destination))
        let courseRoot = try XCTUnwrap(f.store.courseRootURL(for: courseID))
        XCTAssertTrue(fileExists(courseRoot.appendingPathComponent(".weibei/course.json")))

        let reopened = WorkspaceStore(
            workspaceDirectory: f.workspace,
            courseRootBookmarkResolver: Self.resolveBookmark,
            courseSecurityScopeStarter: { _ in true },
            courseSecurityScopeStopper: { _ in },
            startsCourseFileMaintenance: false
        )
        XCTAssertEqual(reopened.courseLibraryRootURL?.standardizedFileURL, f.library.standardizedFileURL)
        let reopenedCourseRoot = try XCTUnwrap(reopened.courseRootURL(for: courseID))
        XCTAssertTrue(fileExists(reopenedCourseRoot.appendingPathComponent(".weibei/course.json")))
    }

    func testMigrateLibrarySuspendsAndResumesServices() throws {
        let f = try makeFixture("weibei-migration-suspend")
        let courseID = try f.store.createCourseInLibrary(title: "挂起课")
        let source = f.base.appendingPathComponent("笔记.md")
        try "原始内容".write(to: source, atomically: true, encoding: .utf8)
        let item = try f.store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .note).item
        let backingURL = try XCTUnwrap(f.store.resolvedLibraryURL(for: item))

        let commonNotes = f.library.appendingPathComponent("通用笔记", isDirectory: true)
        XCTAssertTrue(fileExists(commonNotes))

        f.store.libraryMigrationInFlight = true
        f.store.scheduleNotePersistence("迁移期间的新内容", for: item)
        f.store.flushPendingNotePersistence(for: item.id)
        XCTAssertEqual(try String(contentsOf: backingURL, encoding: .utf8), "原始内容")
        try? FileManager.default.removeItem(at: commonNotes)
        try reconcile(f.store)
        XCTAssertFalse(fileExists(commonNotes))

        f.store.libraryMigrationInFlight = false
        f.store.flushPendingNotePersistence(for: item.id)
        XCTAssertEqual(try String(contentsOf: backingURL, encoding: .utf8), "迁移期间的新内容")
        try reconcile(f.store)
        XCTAssertTrue(fileExists(commonNotes))
    }

    // MARK: - Helpers

    private nonisolated static func resolveBookmark(_ data: Data) -> CourseProjectResolvedBookmark? {
        String(data: data, encoding: .utf8).map {
            CourseProjectResolvedBookmark(url: URL(fileURLWithPath: $0), isStale: false)
        }
    }

    private func fileExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func makeFolders(_ name: String, libraryName: String = "资料库") throws -> (base: URL, workspace: URL, library: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        let workspace = base.appendingPathComponent("workspace", isDirectory: true)
        let library = base.appendingPathComponent(libraryName, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return (base, workspace, library)
    }

    private func makeFixture(
        _ name: String,
        libraryName: String = "资料库",
        bookmarkMaker: @escaping (URL) -> Data? = { Data($0.standardizedFileURL.path.utf8) },
        workspaceSnapshotWriter: @escaping @Sendable (Data, URL) throws -> Void = { data, url in
            WorkspaceSnapshotRecovery.rotateBackups(primary: url)
            try data.write(to: url, options: .atomic)
        }
    ) throws -> Fixture {
        let (base, workspace, library) = try makeFolders(name, libraryName: libraryName)
        let store = WorkspaceStore(
            workspaceDirectory: workspace,
            courseRootBookmarkMaker: bookmarkMaker,
            courseRootBookmarkResolver: Self.resolveBookmark,
            courseSecurityScopeStarter: { _ in true },
            courseSecurityScopeStopper: { _ in },
            workspaceSnapshotWriter: workspaceSnapshotWriter,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        try store.configureCourseLibrary(at: library)
        return Fixture(base: base, workspace: workspace, library: library, store: store)
    }

    private func writeCourseManifest(at dir: URL) throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".weibei", isDirectory: true), withIntermediateDirectories: true)
        try JSONEncoder().encode(CourseProjectManifest(courseID: UUID()))
            .write(to: dir.appendingPathComponent(".weibei/course.json"))
    }

    private func migrate(_ store: WorkspaceStore, to destination: URL) throws -> WorkspaceStore.LibraryMigrationResult {
        try store.waitForCourseFileOperation { try await store.migrateLibrary(to: destination) }
    }

    private func reconcile(_ store: WorkspaceStore) throws {
        try store.waitForCourseFileOperation { await store.reconcileCourseFilesNow() }
    }

    private func assertMigrationThrows(
        _ store: WorkspaceStore,
        to destination: URL,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        matching predicate: (CourseProjectRootError) -> Bool
    ) {
        XCTAssertThrowsError(try migrate(store, to: destination), message, file: file, line: line) { error in
            guard let rootError = error as? CourseProjectRootError, predicate(rootError) else {
                return XCTFail("意外的迁移错误：\(error)", file: file, line: line)
            }
        }
    }
}
