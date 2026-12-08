import AppKit
import Combine
import SwiftUI
import XCTest
@testable import WeiBei
import WeiBeiCore

final class SidebarPerformanceTests: XCTestCase {
    private var asyncStoreFixture: (store: WorkspaceStore, root: URL)?

    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    override func tearDownWithError() throws {
        let root = asyncStoreFixture?.root
        asyncStoreFixture = nil
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    @MainActor
    private func requireAsyncStoreFixture() -> (store: WorkspaceStore, root: URL) {
        if let existing = asyncStoreFixture { return existing }
        let created = makeStore(itemCount: 0)
        asyncStoreFixture = created
        return created
    }

    @MainActor
    func testGlassDrawerUsesMaterialOnlyWhileOpen() {
        let fixture = makeStore(itemCount: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.store.setAppearanceMode(.glassDark)
        let (drawer, window) = makeDrawer()

        XCTAssertFalse(drawer.glassMaterialVisibleForTesting)
        drawer.apply(isOpen: true, store: fixture.store, animated: false)
        XCTAssertTrue(drawer.glassMaterialVisibleForTesting)
        drawer.apply(isOpen: false, store: fixture.store, animated: false)
        XCTAssertFalse(drawer.glassMaterialVisibleForTesting)
        withExtendedLifetime(window) {}
    }

    @MainActor
    func testClosedDrawerReleasesObservationTreeAndIgnoresUnrelatedState() {
        let fixture = makeStore(itemCount: 540)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let (drawer, window) = makeDrawer()
        drawer.apply(isOpen: true, store: fixture.store, animated: false)

        guard let model = drawer.sidebarModelForTesting else {
            return XCTFail("opening the drawer must create one sidebar model")
        }
        XCTAssertEqual(drawer.activeSidebarHostCountForTesting, 1)
        let buildsBeforeUnrelatedChanges = model.projectionBuildCountForTesting

        fixture.store.agentDraft = "不应唤醒课程目录"
        fixture.store.showAgent.toggle()
        fixture.store.focusedPane = .agent
        pumpMainRunLoop(for: 0.02)

        XCTAssertEqual(
            model.projectionBuildCountForTesting,
            buildsBeforeUnrelatedChanges,
            "chat and pane chrome changes must not rebuild an open course directory"
        )

        drawer.apply(isOpen: false, store: fixture.store, animated: true)
        waitUntil(timeout: 1.0) {
            drawer.activeSidebarHostCountForTesting == 0 && drawer.sidebarModelForTesting == nil
        }

        XCTAssertEqual(drawer.activeSidebarHostCountForTesting, 0)
        XCTAssertNil(drawer.sidebarModelForTesting)
        let buildsAfterClose = model.projectionBuildCountForTesting
        fixture.store.selectedItemID = "after-sidebar-close"
        fixture.store.importedItems.append(
            StudyItem(
                id: "after-sidebar-close",
                title: "关闭后资料",
                subtitle: "closed.txt",
                kind: .text,
                urlPath: nil,
                isSample: false
            )
        )
        pumpMainRunLoop(for: 0.02)
        XCTAssertNil(model.selectedItemID)
        XCTAssertEqual(model.projectionBuildCountForTesting, buildsAfterClose)
        withExtendedLifetime(window) {}
    }

    @MainActor
    func testRapidReopenIgnoresStaleCloseCompletionThenFinalCloseReleases() {
        let fixture = makeStore(itemCount: 540)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (drawer, window) = makeDrawer()
        drawer.apply(isOpen: true, store: fixture.store, animated: false)

        let initialModel: CourseSidebarModel
        let initialIdentity: ObjectIdentifier
        guard let model = drawer.sidebarModelForTesting else {
            return XCTFail("opening the drawer must create one sidebar model")
        }
        initialModel = model
        initialIdentity = ObjectIdentifier(model)

        drawer.apply(isOpen: false, store: fixture.store, animated: true)
        drawer.apply(isOpen: true, store: fixture.store, animated: true)
        // Wait past the 0.25s close animation duration to prove stale close completion does not unload.
        pumpMainRunLoop(for: 0.28)

        do {
            guard let reopenedModel = drawer.sidebarModelForTesting else {
                return XCTFail("a stale close completion must not unload the reopened drawer")
            }
            XCTAssertEqual(ObjectIdentifier(reopenedModel), initialIdentity)
            XCTAssertEqual(drawer.activeSidebarHostCountForTesting, 1)
        }

        drawer.apply(isOpen: false, store: fixture.store, animated: true)
        waitUntil(timeout: 1.0) {
            drawer.activeSidebarHostCountForTesting == 0 && drawer.sidebarModelForTesting == nil
        }

        XCTAssertEqual(drawer.activeSidebarHostCountForTesting, 0)
        XCTAssertNil(drawer.sidebarModelForTesting)
        let buildsAfterClose = initialModel.projectionBuildCountForTesting
        fixture.store.selectedItemID = "after-final-close"
        pumpMainRunLoop(for: 0.02)
        XCTAssertNil(initialModel.selectedItemID)
        XCTAssertEqual(initialModel.projectionBuildCountForTesting, buildsAfterClose)
        withExtendedLifetime(window) {}
    }

    @MainActor
    func testLibrarySearchFiltersSidebarWithoutInvalidatingWorkspaceStore() {
        let fixture = makeStore(itemCount: 0)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.store.importedItems = [
            StudyItem(
                id: "sidebar-search-apple",
                title: "苹果材料",
                subtitle: "apple.txt",
                kind: .text,
                urlPath: nil,
                isSample: false
            ),
            StudyItem(
                id: "sidebar-search-banana",
                title: "香蕉材料",
                subtitle: "banana.txt",
                kind: .text,
                urlPath: nil,
                isSample: false
            ),
        ]
        let model = CourseSidebarModel(store: fixture.store)
        XCTAssertEqual(
            model.unassignedMaterials.map(\.item.title),
            ["苹果材料", "香蕉材料"]
        )

        // Finish the launch save before attributing notifications to search.
        XCTAssertTrue(fixture.store.flushPendingWorkspaceSave())
        var workspaceChanges = 0
        let workspaceObservation = fixture.store.objectWillChange.sink {
            workspaceChanges += 1
        }
        var drawerChanges = 0
        let drawerObservation = fixture.store.libraryDrawer.objectWillChange.sink {
            drawerChanges += 1
        }
        let buildsBeforeSearch = model.projectionBuildCountForTesting

        model.updateQuery("香蕉")
        waitUntil { model.projectionBuildCountForTesting > buildsBeforeSearch }

        XCTAssertEqual(
            workspaceChanges,
            0,
            "sidebar search must not invalidate the whole workspace"
        )
        XCTAssertEqual(
            drawerChanges,
            0,
            "sidebar search must not invalidate drawer chrome such as the top bar"
        )
        XCTAssertEqual(
            model.unassignedMaterials.map(\.item.title),
            ["香蕉材料"],
            "sidebar search must still rebuild and filter the sidebar projection"
        )
        XCTAssertGreaterThan(
            model.projectionBuildCountForTesting,
            buildsBeforeSearch
        )
        withExtendedLifetime((workspaceObservation, drawerObservation, model)) {}
    }

    @MainActor
    func testRecentBatchClearsExistingSearchAndTargetsFirstVisibleRow() {
        let fixture = makeStore(itemCount: 0)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let course = Course(title: "批量课")
        let courseMaterial = StudyItem(
            id: "recent-course-material",
            title: "课程文稿",
            subtitle: "course.txt",
            kind: .text,
            urlPath: nil,
            isSample: false
        )
        let courseNote = StudyItem(
            id: "recent-course-note",
            title: "课程笔记",
            subtitle: "course-note.md",
            kind: .markdown,
            urlPath: nil,
            isSample: false,
            isNotebookNote: true
        )
        let commonMaterial = StudyItem(
            id: "recent-common-material",
            title: "通用资料",
            subtitle: "common.txt",
            kind: .text,
            urlPath: nil,
            isSample: false
        )
        let commonNote = StudyItem(
            id: "recent-common-note",
            title: "独立笔记",
            subtitle: "common-note.md",
            kind: .markdown,
            urlPath: nil,
            isSample: false,
            isNotebookNote: true
        )
        fixture.store.courses = [course]
        fixture.store.importedItems = [courseMaterial, courseNote, commonMaterial, commonNote]
        fixture.store.courseItemMemberships = [
            CourseItemMembership(courseID: course.id, itemID: courseMaterial.id),
            CourseItemMembership(courseID: course.id, itemID: courseNote.id),
        ]
        fixture.store.activeCourseID = course.id
        let model = CourseSidebarModel(store: fixture.store)

        XCTAssertEqual(
            model.firstVisibleItemID(in: [courseNote.id, courseMaterial.id]),
            courseMaterial.id
        )
        XCTAssertEqual(
            model.firstVisibleItemID(in: [commonNote.id, commonMaterial.id]),
            commonMaterial.id
        )

        model.updateQuery("不会匹配")
        waitUntil { model.unassignedMaterials.isEmpty }
        fixture.store.librarySearch = ""
        fixture.store.recentlyImportedItemIDs = [commonMaterial.id, commonNote.id]
        waitUntil {
            model.query.isEmpty
                && model.firstVisibleItemID(in: model.recentlyImportedItemIDs) == commonMaterial.id
        }

        XCTAssertEqual(model.query, "")
        XCTAssertEqual(model.recentlyImportedItemIDs, [commonMaterial.id, commonNote.id])
        XCTAssertEqual(
            model.firstVisibleItemID(in: model.recentlyImportedItemIDs),
            commonMaterial.id
        )
    }

    @MainActor
    func testDrawerEscapeClearsSearchBeforeDismissal() {
        let fixture = makeStore(itemCount: 0)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = CourseSidebarModel(store: fixture.store)
        var dismissCount = 0

        model.updateQuery("QA_SEARCH")
        model.handleEscape { dismissCount += 1 }

        XCTAssertEqual(model.query, "")
        XCTAssertEqual(fixture.store.librarySearch, "")
        XCTAssertEqual(dismissCount, 0, "first Escape must only clear a non-empty drawer search")

        model.handleEscape { dismissCount += 1 }

        XCTAssertEqual(dismissCount, 1, "second Escape may dismiss after the drawer search is empty")
        withExtendedLifetime(model) {}
    }

    @MainActor
    func testFourthActiveNoteTagRemainsSearchableAfterRealLoad() async throws {
        let fixture = requireAsyncStoreFixture()
        let note = StudyItem(
            id: "sidebar-four-tag-note",
            title: "四标签笔记",
            subtitle: "four-tags.md",
            kind: .markdown,
            urlPath: nil,
            isSample: false,
            isNotebookNote: true
        )
        fixture.store.importedItems = [note]
        fixture.store.activeNotebookItemID = note.id
        fixture.store.noteText = "#alpha #beta #gamma #zeta"
        let model = CourseSidebarModel(store: fixture.store)

        model.updateQuery("#zeta")
        let request = try XCTUnwrap(model.missingTagRequestsForSearch().first)
        let loadedMeta = await fixture.store.loadSidebarNoteMeta(for: request)
        let meta = try XCTUnwrap(loadedMeta)
        XCTAssertEqual(meta.tags, ["#alpha", "#beta", "#gamma", "#zeta"])

        model.acceptLoadedNoteMeta([(request, meta)])
        await waitUntilAsync { model.unassignedNotes.first?.tags == meta.tags }

        let row = try XCTUnwrap(model.unassignedNotes.first)
        XCTAssertEqual(row.item.id, note.id, "the fourth tag must keep the note searchable")
        XCTAssertEqual(row.tags, meta.tags, "the projection must retain every loaded tag")
    }

    @MainActor
    func testLegacyExternalNoteWithoutStoredIdentityStillLoadsTags() async throws {
        let fixture = requireAsyncStoreFixture()
        let noteURL = fixture.root.appendingPathComponent("legacy-note.md")
        try Data("#legacy-tag".utf8).write(to: noteURL)
        let note = StudyItem(
            id: "sidebar-legacy-note",
            title: "旧外部笔记",
            subtitle: noteURL.lastPathComponent,
            kind: .markdown,
            urlPath: noteURL.path,
            isSample: false,
            isNotebookNote: true,
            storage: .common(relativePath: "")
        )
        fixture.store.importedItems = [note]

        let request = fixture.store.sidebarTagRequest(for: note, draftToken: nil)
        let meta = await fixture.store.loadSidebarNoteMeta(for: request)

        XCTAssertEqual(meta?.tags, ["#legacy-tag"])

        let model = CourseSidebarModel(store: fixture.store)
        try Data("#edited-tag".utf8).write(to: noteURL)
        model.stop()

        let reloadedMeta = await fixture.store.loadSidebarNoteMeta(for: request)
        XCTAssertEqual(reloadedMeta?.tags, ["#edited-tag"])
    }

    @MainActor
    func testNoteBodyEditsDoNotRebuildSidebarUntilTitleLineChanges() async throws {
        let fixture = requireAsyncStoreFixture()
        let note = StudyItem(
            id: "sidebar-title-signature-note",
            title: "草稿.md",
            subtitle: "draft.md",
            kind: .markdown,
            urlPath: nil,
            isSample: false,
            isNotebookNote: true
        )
        fixture.store.importedItems = [note]
        fixture.store.activeNotebookItemID = note.id
        fixture.store.noteText = "# 货币银行学\n\n第一章"
        let model = CourseSidebarModel(store: fixture.store)
        await Task.yield()

        let buildsAfterOpen = model.projectionBuildCountForTesting
        fixture.store.noteText = "# 货币银行学\n\n第一章 正文改了，标题没变"
        // Wait past CourseSidebarModel's 120ms noteText debounce to prove no rebuild fires.
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(
            model.projectionBuildCountForTesting,
            buildsAfterOpen,
            "editing below the title line must not rebuild the course directory"
        )

        let titleChanged = expectation(description: "sidebar rebuilt for the new title")
        let titleObservation = model.objectWillChange.prefix(1).sink {
            titleChanged.fulfill()
        }
        defer { titleObservation.cancel() }
        fixture.store.noteText = "# 利率原理\n\n第一章 正文改了，标题没变"
        await fulfillment(of: [titleChanged], timeout: 3)
        XCTAssertGreaterThan(
            model.projectionBuildCountForTesting,
            buildsAfterOpen,
            "changing the title line must rebuild so the sidebar name can follow"
        )

        let expectedTitle = NoteTabDisplayTitle.bodyTitleLine(from: fixture.store.noteText)
        XCTAssertEqual(expectedTitle, "利率原理")
        let row = try XCTUnwrap(model.unassignedNotes.first)
        let request = try XCTUnwrap(row.tagRequest)
        let metadataApplied = expectation(description: "sidebar applied the loaded title")
        let metadataObservation = model.objectWillChange.prefix(1).sink {
            metadataApplied.fulfill()
        }
        defer { metadataObservation.cancel() }
        model.acceptLoadedNoteMeta([(
            request,
            CourseSidebarNoteMeta(tags: [], resolvedTitle: expectedTitle)
        )])
        await fulfillment(of: [metadataApplied], timeout: 3)
        XCTAssertEqual(
            model.unassignedNotes.first?.resolvedTitle,
            expectedTitle,
            "sidebar display name must follow the new title line"
        )
        withExtendedLifetime(model) {}
    }

    @MainActor
    func testDraftChangesInvalidateCachedTags() {
        let state = CourseSidebarTagState()
        let note = StudyItem(
            id: "sidebar-draft-cache-note",
            title: "草稿缓存笔记",
            subtitle: "draft.md",
            kind: .markdown,
            urlPath: nil,
            isSample: false,
            isNotebookNote: true
        )
        let request = state.request(
            for: note,
            activeNoteItemID: nil,
            draftToken: nil
        )
        state.cache(CourseSidebarNoteMeta(tags: ["#stale"], resolvedTitle: nil), for: request)

        state.noteDraftChanged(itemID: note.id, exists: true)

        XCTAssertNil(state.cachedMeta(for: request))
    }

    @MainActor
    private func makeStore(itemCount: Int) -> (store: WorkspaceStore, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeiBeiSidebarPerformance-\(UUID().uuidString)", isDirectory: true)
        let store = WorkspaceStore(
            workspaceDirectory: root,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        store.importedItems = (0..<itemCount).map { index in
            StudyItem(
                id: "sidebar-material-\(index)",
                title: "资料 \(index)",
                subtitle: "资料-\(index).txt",
                kind: .text,
                urlPath: nil,
                isSample: false
            )
        }
        return (store, root)
    }

    @MainActor
    private func makeDrawer() -> (drawer: CourseDrawerContainerView, window: NSWindow) {
        let frame = NSRect(x: 0, y: 0, width: 1_200, height: 760)
        let drawer = CourseDrawerContainerView(frame: frame)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = drawer
        return (drawer, window)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 1.0, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
    }

    @MainActor
    private func waitUntilAsync(timeout: TimeInterval = 1.0, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    private func pumpMainRunLoop(for duration: TimeInterval = 0.02) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
    }
}
