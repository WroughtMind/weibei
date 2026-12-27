import Foundation
@testable import WeiBei
import WeiBeiCore
import XCTest

final class OnboardingCourseTests: XCTestCase {
    func testPreferredLanguageFollowsTheFirstChineseOrEnglishPreference() {
        XCTAssertEqual(WeiBeiInterfaceLanguage.matchingPreferredLanguages(["zh-Hant-TW", "en"]), .chinese)
        XCTAssertEqual(WeiBeiInterfaceLanguage.matchingPreferredLanguages(["en-US", "zh-Hans"]), .english)
        XCTAssertEqual(WeiBeiInterfaceLanguage.matchingPreferredLanguages(["ja-JP"]), .english)
    }

    func testPublicVersionLineOmitsCommitWhileDiagnosticsKeepIt() {
        let info = WeiBeiAppBuildInfo(version: "1.2.3", build: "20260924.0100.00", commit: "abcdef123456", isDirty: true)
        XCTAssertEqual(info.displayLine, "1.2.3 (20260924.0100.00)")
        XCTAssertFalse(info.displayLine.contains("abcdef12"))
        XCTAssertTrue(info.diagnosticLine.contains("abcdef12"))
        XCTAssertTrue(info.diagnosticLine.contains("dirty"))
    }

    func testFeedbackClipboardAndDraftRespectVersionOptOutAndSpecialCharacters() throws {
        var draft = FeedbackDraft(title: " 公式 & 图 ", body: "段落 A+B #1\n完结", includeVersion: false)
        let version = "魏碑 1 · macOS 26"
        let report = draft.report(version: version)
        XCTAssertEqual(report, draft.body)
        XCTAssertEqual(draft.clipboardText(version: version), "公式 & 图\n\n\(report)")
        let url = try XCTUnwrap(WeiBeiFeedbackLink.prefilled(title: draft.trimmedTitle, body: report))
        XCTAssertFalse(url.absoluteString.contains("+"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.last?.value, report)
        draft.includeVersion = true
        XCTAssertEqual(draft.report(version: version), report + "\n\n" + version)
        XCTAssertTrue(draft.clipboardText(version: version).hasSuffix(draft.report(version: version)))
    }

    func testFeedbackLinkPrefillsTitleAndBodyWithoutALabel() throws {
        let url = try XCTUnwrap(WeiBeiFeedbackLink.prefilled(title: "打不开", body: "步骤\n第二行"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "github.com")
        XCTAssertEqual(components.path, "/WroughtMind/weibei/issues/new")
        let items = components.queryItems ?? []
        XCTAssertEqual(items.map(\.name), ["title", "body"])
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "打不开")
        XCTAssertEqual(items.first { $0.name == "body" }?.value, "步骤\n第二行")
    }

    func testCourseCreationErrorsKeepTheRealReasonInBothLanguages() {
        XCTAssertTrue(CourseProjectRootError.rootMustNotExist.userFacingDescription(language: .chinese).contains("已经存在"))
        XCTAssertTrue(CourseProjectRootError.rootMustNotExist.userFacingDescription(language: .english).localizedCaseInsensitiveContains("already exists"))
        XCTAssertTrue(CourseProjectRootError.dangerousRoot.userFacingDescription(language: .chinese).contains("文稿"))
        XCTAssertTrue(CourseProjectRootError.dangerousRoot.userFacingDescription(language: .english).contains("Documents"))
        XCTAssertEqual(
            CourseProjectRootError.rootMustNotExist.errorDescription,
            CourseProjectRootError.rootMustNotExist.userFacingDescription(language: .chinese)
        )
    }

    func testGlobalSearchAvailabilityIgnoresOtherCoursesAndKnownMissingItems() {
        XCTAssertEqual(
            CourseSearchAvailability.decide(
                countedItemIDs: ["current"],
                states: ["current": .ready, "other": .unavailable]
            ),
            .ready
        )
        XCTAssertEqual(
            CourseSearchAvailability.decide(countedItemIDs: [], states: ["missing": .unavailable]),
            .ready
        )
        XCTAssertEqual(
            CourseSearchAvailability.decide(countedItemIDs: ["current"], states: [:]),
            .unavailable
        )
        XCTAssertEqual(
            CourseSearchAvailability.decide(countedItemIDs: ["current"], states: ["current": .indexing]),
            .indexing
        )
    }

    @MainActor
    func testSavedInterfaceLanguageIsNotReplacedByTheSystemPreference() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(
            workspaceDirectory: root.appendingPathComponent("Workspace"),
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        store.setInterfaceLanguage(.english)
        let saved = try store.waitForCourseFileOperation { await store.flushPendingWorkspaceSaveAsync() }
        XCTAssertTrue(saved)
        let reopened = WorkspaceStore(
            workspaceDirectory: root.appendingPathComponent("Workspace"),
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        XCTAssertEqual(reopened.interfaceLanguage, .english)
    }

    @MainActor
    func testOpeningAReaderSearchSelectsTheFirstMatchOnce() {
        let pane = WorkspacePaneState()
        pane.pendingFirstReaderMatch = true
        pane.adoptReaderSearchResults(
            [ReaderSearchResult(id: 0, pageIndex: 1, preview: "命中")],
            reportedIndex: -1,
            query: "命中",
            materialID: "material"
        )
        XCTAssertEqual(pane.readerSearchResultIndex, 0)
        XCTAssertEqual(pane.readerSearchNavigationRequest, 1)
        XCTAssertFalse(pane.pendingFirstReaderMatch)
        pane.adoptReaderSearchResults(
            [ReaderSearchResult(id: 0, pageIndex: 1, preview: "命中")],
            reportedIndex: -1,
            query: "命中",
            materialID: "material"
        )
        XCTAssertEqual(pane.readerSearchResultIndex, -1)
        XCTAssertEqual(pane.readerSearchNavigationRequest, 1)
    }

    @MainActor
    func testSampleCourseReopen() async throws {
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("Workspace")
        let library = root.appendingPathComponent("Library")
        let store = WorkspaceStore(workspaceDirectory: workspace, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try await store.configureCourseLibraryAsync(at: library)
        store.startCourseFileMaintenance()
        defer { store.stopCourseFileMaintenance() }
        let courseID = try await store.openSampleCourse()
        let pdf = try XCTUnwrap(store.selectedMaterialItem)
        let note = try XCTUnwrap(store.activeNoteItem)
        XCTAssertEqual(store.linkedSourceIDs(for: note.id), [pdf.id])
        let folder = try XCTUnwrap(note.url?.deletingLastPathComponent())
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".weibei-assets/harmonic-wave-plate.png").path))
        XCTAssertEqual(Set(store.excerpts(in: courseID).compactMap { $0.documentAnchor?.pdf?.pageIndex }), [0, 1])
        XCTAssertTrue(store.showReader && store.showNotes && !store.showAgent)
        let url = try XCTUnwrap(note.url)
        try "自己的学习笔记".write(to: url, atomically: true, encoding: .utf8)
        let reopened = try await store.openSampleCourse()
        XCTAssertEqual(reopened, courseID)
        XCTAssertEqual(store.excerpts(in: courseID).count, 2)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "自己的学习笔记")
    }

    @MainActor
    func testExistingUserFolderIsNotAdoptedAsSample() async throws {
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(workspaceDirectory: root.appendingPathComponent("Workspace"), startsCourseFileMaintenance: false)
        let library = root.appendingPathComponent("Library")
        let existing = library.appendingPathComponent(WorkspaceStore.sampleCourseTitle)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        let original = existing.appendingPathComponent("自己的文件.txt")
        try "我的课程".write(to: original, atomically: true, encoding: .utf8)
        try await store.configureCourseLibraryAsync(at: library)
        let before = try FileManager.default.contentsOfDirectory(atPath: existing.path).sorted()
        do {
            try await store.openSampleCourse()
            XCTFail("不能将用户目录当作示例课")
        } catch CourseProjectRootError.rootMustNotExist {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: existing.path).sorted(), before)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "我的课程")
    }
}
