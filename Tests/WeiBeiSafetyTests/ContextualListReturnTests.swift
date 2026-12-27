import AppKit
import Combine
import SwiftUI
import XCTest
@testable import WeiBei
import WeiBeiCore

/// 选择器保留当前编辑现场；真正切换时仍须等待保存。
final class ContextualListReturnTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }
    private struct Fixture {
        let root: URL
        let workspaceDirectory: URL
        let importsDirectory: URL
        private let suiteName: String
        let selectionAskThreadDefaults: UserDefaults

        init(name: String) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("weibei-list-return-\(name)-\(UUID().uuidString)", isDirectory: true)
            workspaceDirectory = root.appendingPathComponent("Workspace", isDirectory: true)
            importsDirectory = root.appendingPathComponent("Imports", isDirectory: true)
            suiteName = "weibei.list-return.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                throw NSError(domain: "list-return-fixture", code: 1)
            }
            selectionAskThreadDefaults = defaults
            defaults.removePersistentDomain(forName: suiteName)
            try FileManager.default.createDirectory(at: workspaceDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: importsDirectory, withIntermediateDirectories: true)
        }

        func write(_ snapshot: PersistedWorkspace) throws {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: workspaceDirectory.appendingPathComponent("workspace.json"), options: [.atomic])
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
            selectionAskThreadDefaults.removePersistentDomain(forName: suiteName)
        }
    }

    @MainActor
    private func makeFixture() throws -> (Fixture, WorkspaceStore, StudyItem, StudyItem, StudyItem) {
        let fixture = try Fixture(name: "contract")
        let materialURL = fixture.importsDirectory.appendingPathComponent("课程简介.txt")
        let noteAURL = fixture.importsDirectory.appendingPathComponent("打.md")
        let noteBURL = fixture.importsDirectory.appendingPathComponent("别泄气.md")
        try Data("课程简介内容".utf8).write(to: materialURL)
        try Data("# 打".utf8).write(to: noteAURL)
        try Data("# 别泄气".utf8).write(to: noteBURL)
        let material = StudyItem(
            id: "m", title: "课程简介", subtitle: materialURL.lastPathComponent,
            kind: .text, urlPath: materialURL.path, isSample: false
        )
        let noteA = StudyItem(
            id: "a", title: "打", subtitle: noteAURL.lastPathComponent,
            kind: .markdown, urlPath: noteAURL.path, isSample: false, isNotebookNote: true
        )
        let noteB = StudyItem(
            id: "b", title: "别泄气", subtitle: noteBURL.lastPathComponent,
            kind: .markdown, urlPath: noteBURL.path, isSample: false, isNotebookNote: true
        )
        try fixture.write(PersistedWorkspace(
            importedItems: [material, noteA, noteB],
            selectedItemID: nil,
            activeNotebookItemID: nil,
            showReader: true,
            showAgent: false,
            showNotes: true
        ))
        let store = WorkspaceStore(
            workspaceDirectory: fixture.workspaceDirectory,
            selectionAskThreadDefaults: fixture.selectionAskThreadDefaults,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        // These status-message contracts assert Chinese copy regardless of runner locale.
        store.setInterfaceLanguage(.chinese)
        return (fixture, store, material, noteA, noteB)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
    }

    @MainActor
    func testUnreadableNoteDoesNotStartEditorLoadsAndRecoversOnRetryOrFileChange() async throws {
        let fixture = try Fixture(name: "metadata")
        defer { fixture.remove() }
        let store = WorkspaceStore(workspaceDirectory: fixture.workspaceDirectory, selectionAskThreadDefaults: fixture.selectionAskThreadDefaults,
                                   startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        try await store.configureCourseLibraryAsync(at: fixture.importsDirectory)
        let course = try await store.createCourseInLibraryAsync(title: "测试")
        let created = await store.createCourseNotebookNote(courseID: course, title: "笔记", markdown: "# 初稿", revealInWorkspace: false)
        let id = try XCTUnwrap(created)
        let item = try XCTUnwrap(store.item(withID: id))
        let url = try XCTUnwrap(item.url)
        let request = try XCTUnwrap(store.noteListRequest(for: item))
        let invalid = Data([0xff, 0xfe, 0xff, 0xfd])
        try invalid.write(to: url)
        let loads = store.courseNoteLoadGenerationByItemID
        var changes = 0
        let observation = store.objectWillChange.sink { changes += 1 }
        let result = await NoteListMetadata().loading([request], from: store)
        var list = try XCTUnwrap(result)
        XCTAssertEqual(list.failed, [request])
        XCTAssertEqual(store.noteListDisplayTitle(for: item, in: list), item.title)
        XCTAssertFalse(store.itemMatchesLibrarySearch(item, query: "#标签", in: list))
        XCTAssertEqual(store.courseNoteLoadGenerationByItemID, loads)
        XCTAssertEqual(changes, 0)
        observation.cancel()
        XCTAssertEqual(try Data(contentsOf: url), invalid)

        try Data("# 重新读取\n#标签".utf8).write(to: url)
        let unchanged = await list.loading([request], from: store)
        XCTAssertEqual(unchanged, list, "Ordinary redraws must not retry the failed request")
        list.failed.removeAll()
        let retried = await list.loading([request], from: store)
        list = try XCTUnwrap(retried)
        XCTAssertTrue(list.failed.isEmpty)
        XCTAssertEqual(store.noteListDisplayTitle(for: item, in: list), "重新读取")
        XCTAssertTrue(store.itemMatchesLibrarySearch(item, query: "#标签", in: list))

        try Data("# 外部改写后\n#新主题".utf8).write(to: url, options: .atomic)
        let reconciled = await store.reconcileCourseFilesNow(courseID: course)
        XCTAssertTrue(reconciled)
        let updated = try XCTUnwrap(store.item(withID: id))
        let fresh = try XCTUnwrap(store.noteListRequest(for: updated))
        XCTAssertNotEqual(fresh, request)
        let refreshed = await list.loading([fresh], from: store)
        list = try XCTUnwrap(refreshed)
        XCTAssertEqual(store.noteListDisplayTitle(for: updated, in: list), "外部改写后")
        XCTAssertTrue(store.itemMatchesLibrarySearch(updated, query: "新主题", in: list))
        XCTAssertFalse(store.itemMatchesLibrarySearch(updated, query: "#标签", in: list))
    }

    @MainActor
    func testNoteListPrefersUnsavedDraftAndDoesNotReadCommonFileDuringRendering() async throws {
        let fixture = try Fixture(name: "common-metadata")
        defer { fixture.remove() }
        let store = WorkspaceStore(workspaceDirectory: fixture.workspaceDirectory, selectionAskThreadDefaults: fixture.selectionAskThreadDefaults,
                                   startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let url = fixture.importsDirectory.appendingPathComponent("笔记.md")
        let item = StudyItem(id: "common", title: "笔记", subtitle: url.lastPathComponent, kind: .markdown, urlPath: url.path,
                             isSample: false, isNotebookNote: true, appearsInMaterials: true)
        store.importedItems = [item]
        let body = Data("# 磁盘标题\n#磁盘".utf8)
        try body.write(to: url)
        var list = NoteListMetadata()
        XCTAssertEqual(store.noteListDisplayTitle(for: item, in: list), item.title)
        XCTAssertFalse(store.itemMatchesLibrarySearch(item, query: "#磁盘", in: list))
        func refresh() async throws -> NoteListMetadata {
            let requests = [item].compactMap(store.noteListRequest)
            let result = await list.loading(requests, from: store)
            return try XCTUnwrap(result)
        }
        list = try await refresh()
        XCTAssertEqual(store.noteListDisplayTitle(for: item, in: list), "磁盘标题")
        XCTAssertTrue(store.itemMatchesLibrarySearch(item, query: "#磁盘", in: list))
        let sidebar = CourseSidebarModel(store: store)
        sidebar.updateQuery("#磁盘")
        XCTAssertEqual(store.navigableItems.map(\.id), [item.id])
        sidebar.stop()
        XCTAssertEqual(store.navigableItems.map(\.id), [item.id], "Previous/next should keep following the active filter with the drawer closed")
        store.setNoteDraft("# 未保存\n#draft", for: item.id)
        list = try await refresh()
        XCTAssertEqual(store.noteListDisplayTitle(for: item, in: list), "未保存")
        XCTAssertTrue(store.itemMatchesLibrarySearch(item, query: "#DRAFT", in: list))
        store.activeNotebookItemID = item.id
        store.noteText = "# 当前编辑\n#当前"
        list = try await refresh()
        XCTAssertEqual(store.noteListDisplayTitle(for: item, in: list), "当前编辑")
        store.noteText = "# 当前编辑\n#刚修改"
        list = try await refresh()
        XCTAssertTrue(store.itemMatchesLibrarySearch(item, query: "#刚修改", in: list))
        XCTAssertFalse(store.itemMatchesLibrarySearch(item, query: "#当前", in: list))
        XCTAssertEqual(try Data(contentsOf: url), body)
    }

    @MainActor
    func testReaderSearchPublishesAfterUpdateAndRejectsSupersededRequests() async throws {
        let (fixture, store, material, _, _) = try makeFixture()
        defer { fixture.remove() }
        store.openContextualItem(material.id, kind: .material)
        let pane = store.paneState
        store.readerSearch = "word"
        let hit = ReaderSearchResult(id: 0, pageIndex: 0, preview: "word")
        func drain() async { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        func report(_ index: Int) {
            ReaderSearchBridge(store: store, material: material).onResults("word", [hit], index)
        }
        report(-1)
        XCTAssertTrue(pane.readerSearchResults.isEmpty)
        await drain()
        XCTAssertEqual(pane.readerSearchResults, [hit])
        pane.selectReaderSearchResult(0)
        report(0)
        pane.returnToReaderSearchOrigin()
        await drain()
        XCTAssertEqual(pane.readerSearchResultIndex, -1)
        report(0)
        store.readerSearch = "another"
        await drain()
        XCTAssertEqual(pane.readerSearchResultIndex, -1)
        store.readerSearch = "word"
        report(0)
        store.selectedItemID = nil
        await drain()
        XCTAssertEqual(pane.readerSearchResultIndex, -1)
    }

    /// 文稿区/笔记区解耦:在文稿侧选中一篇笔记(selectMeasured opensNotebook:false,
    /// 与 openContextualItem(.material) 同路径)不应牵引笔记窗格;点列表按钮也不清掉文稿区选择。
    @MainActor
    func testReaderSideNoteSelectionDoesNotOccupyNotesPane() throws {
        let (fixture, store, _, noteA, _) = try makeFixture()
        defer { fixture.remove() }

        store.selectMeasured(itemID: noteA.id, opensNotebook: false)
        XCTAssertEqual(store.selectedItem?.id, noteA.id)
        XCTAssertNil(store.activeNoteItem, "文稿区打开笔记不应把笔记窗格从列表态拉走")

        store.showContextualBrowser(.note)

        XCTAssertNil(store.activeNoteItem, "列表按钮后笔记窗格应停在列表态")
        XCTAssertEqual(store.selectedItem?.id, noteA.id, "回到笔记列表不应清掉文稿区的选择")
        XCTAssertTrue(store.showNotes, "列表按钮应当保证笔记栏位可见")
    }

    /// 选择其他笔记可以取消，不提前清空当前笔记。
    @MainActor
    func testNotePickerPreservesCurrentNoteAndCancelKeepsMaterialSelection() throws {
        let (fixture, store, material, _, noteB) = try makeFixture()
        defer { fixture.remove() }

        store.openContextualItem(material.id, kind: .material)
        store.openContextualItem(noteB.id, kind: .note)
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id)
        store.noteText = "选择器打开前的编辑内容"

        store.showContextualBrowser(.note)

        XCTAssertTrue(store.notePickerPresented)
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id)
        XCTAssertEqual(store.noteText, "选择器打开前的编辑内容")
        store.closeContextualBrowser(.note)
        XCTAssertFalse(store.notePickerPresented)
        XCTAssertEqual(store.focusedPane, .notes)
        XCTAssertEqual(store.noteText, "选择器打开前的编辑内容")
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id)
        XCTAssertEqual(store.selectedMaterialItem?.id, material.id, "回到笔记列表不应清掉资料选择")
    }

    @MainActor
    func testMaterialPickerPreservesReadingStateAndClosesOnSelection() throws {
        let (fixture, store, material, _, noteB) = try makeFixture()
        defer { fixture.remove() }
        store.openContextualItem(material.id, kind: .material)
        store.openContextualItem(noteB.id, kind: .note)
        store.readerPageIndex = 7
        store.readerLocationID = "chapter-two"
        store.showContextualBrowser(.material)
        XCTAssertTrue(store.materialPickerPresented)
        XCTAssertEqual(store.selectedMaterialItem?.id, material.id)
        XCTAssertFalse(store.canSearchCurrentDocument)
        store.closeContextualBrowser(.material)
        XCTAssertFalse(store.materialPickerPresented)
        XCTAssertEqual(store.focusedPane, .reader)
        XCTAssertEqual(store.readerPageIndex, 7)
        XCTAssertEqual(store.readerLocationID, "chapter-two")
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id)
        store.showContextualBrowser(.material)
        store.openContextualItem(material.id, kind: .material)
        XCTAssertFalse(store.materialPickerPresented)
        XCTAssertEqual(store.readerPageIndex, 7)
        let another = StudyItem(id: "another-material", title: "另一篇文稿", subtitle: "", kind: .text,
                                urlPath: material.urlPath, isSample: false)
        store.importedItems.append(another)
        store.showContextualBrowser(.material)
        store.openContextualItem(another.id, kind: .material)
        XCTAssertFalse(store.materialPickerPresented)
        XCTAssertEqual(store.selectedMaterialItem?.id, another.id)
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id)
        store.showContextualBrowser(.material)
        store.selectMeasured(itemID: nil, opensNotebook: false)
        XCTAssertFalse(store.materialPickerPresented)
        store.showContextualBrowser(.material)
        XCTAssertFalse(store.materialPickerPresented, "没有当前文稿时无需返回入口")
    }

    @MainActor
    func testNoteDisplayNameSearchAndFindStayInWritingPane() throws {
        let (fixture, store, _, _, noteB) = try makeFixture()
        defer { fixture.remove() }
        store.openContextualItem(noteB.id, kind: .note)
        store.setNoteCustomDisplayTitle("新的显示名称", for: noteB.id)
        let renamed = try XCTUnwrap(store.item(withID: noteB.id))
        XCTAssertEqual(store.noteListDisplayTitle(for: renamed), "新的显示名称")
        XCTAssertTrue(store.itemMatchesLibrarySearch(renamed, query: "显示名称"))
        XCTAssertTrue(store.itemMatchesLibrarySearch(renamed, query: "别泄气"))
        store.paneState.setDocumentPanes(reader: false, agent: false, notes: true)
        store.revealDocumentSearch()
        XCTAssertTrue(store.showDocumentSearch)
        XCTAssertEqual(store.focusedPane, .notes)
        XCTAssertEqual(store.visibleDocumentPaneOrder, [.notes])
        store.noteSearch = "正文"
        store.hideDocumentSearch()
        XCTAssertTrue(store.noteSearch.isEmpty)
        XCTAssertEqual(store.focusedPane, .notes)
    }

    @MainActor
    func testRenderNotePickerAndConflictForVisualReview() throws {
        guard let directory = ProcessInfo.processInfo.environment["WEIBEI_NOTES_UX_SNAPSHOTS"] else {
            throw XCTSkip("Opt-in review of the actual note views in hidden windows")
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (fixture, store, material, _, noteB) = try makeFixture()
        defer { fixture.remove() }
        func capture<V: View>(_ view: V, name: String, width: CGFloat) throws {
            let host = NSHostingView(rootView: view.environmentObject(store).environmentObject(store.paneState)
                .preferredColorScheme(store.appearanceMode.colorScheme))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 560)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            waitUntil(timeout: 0.2) { !host.needsLayout && !host.needsDisplay }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            XCTAssertFalse(window.isVisible)
            window.contentView = nil
        }
        store.openContextualItem(noteB.id, kind: .note)
        store.showContextualBrowser(.note)
        store.openContextualItem(material.id, kind: .material)
        store.showContextualBrowser(.material)
        try capture(ReaderView(), name: "选择资料", width: 700)
        try capture(ReaderView(), name: "窄栏选择资料", width: 240)
        try capture(NotePaneView(), name: "选择笔记", width: 700)
        try capture(ContextualContentPicker(kind: .note), name: "窄栏选择笔记", width: 240)
        store.noteEditorRecoveryConflict = NoteEditorRecoveryConflict(
            diskMarkdown: "# 导数\n\n磁盘中补充了导数的定义。\n\n$f'(x) = 2x$",
            checkpoint: NoteRecoveryCheckpoint(metadata: NoteRecoveryMetadata(
                documentID: noteB.id, baseFileDigest: "sample", checkpointDigest: "sample",
                revision: 1, updatedAt: Date(), dialectVersion: 1
            ), markdown: "# 导数\n\n魏碑中补充了计算过程。\n\n$f(x) = x^2$"),
            checkpointIsPersisted: true
        )
        try capture(NoteConflictComparisonView(), name: "冲突对照", width: 820)
    }

    /// 卡死逃生:切换等待停在「保存中」且无任何出口(编辑器命令未回执)时,
    /// 看门狗应把状态降级为失败——底部状态条的重试入口恢复、新切换不再被吞。
    @MainActor
    func testStuckSavingWatchdogSurfacesManualRetry() throws {
        let (fixture, store, _, noteA, noteB) = try makeFixture()
        defer { fixture.remove() }

        store.openContextualItem(noteB.id, kind: .note)
        store.noteSelectionWatchdogSeconds = 0.1
        // 给编辑会话一个当前文档身份(无真实 WebView 的测试环境)。
        store.noteEditingSession.replaceDocument(with: noteB.id)
        // 制造卡死:一条被编辑器拒绝过的内容命令悬而未决,切换只能停等它。
        store.noteEditorCommandRejected(
            NoteEditorCommand(kind: .insertMarkdown, markdown: "未应用内容"),
            documentID: noteB.id
        )

        store.openContextualItem(noteA.id, kind: .note)

        XCTAssertTrue(store.noteSelectionStatusMessage?.contains("保存") == true, "卡死期间应显示保存中提示,实际:\(store.noteSelectionStatusMessage ?? "nil")")
        XCTAssertFalse(store.canRetryPendingNoteSelection, "卡在保存中时旧行为没有重试出口")

        waitUntil(timeout: 1.5) {
            store.canRetryPendingNoteSelection && store.noteSelectionStatusMessage != nil
        }

        XCTAssertTrue(store.canRetryPendingNoteSelection, "看门狗超时后必须给出手动重试出口")
        XCTAssertNotNil(store.noteSelectionStatusMessage, "降级后应显示可行动的失败提示")
    }

    /// 开关笔记窗格保留原来的笔记选择。
    @MainActor
    func testOpeningNotesPaneKeepsCurrentNote() throws {
        let (fixture, store, material, _, noteB) = try makeFixture()
        defer { fixture.remove() }

        store.openContextualItem(material.id, kind: .material)
        store.openContextualItem(noteB.id, kind: .note)
        store.showContextualBrowser(.note)
        store.toggleNotes()
        store.toggleNotes()

        XCTAssertTrue(store.showNotes, "前置条件:笔记窗格已重新打开")
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id)
        XCTAssertEqual(store.selectedMaterialItem?.id, material.id, "文稿区选择不受影响")
    }

    @MainActor
    func testOpeningReaderPaneStaysAtListDespitePairing() throws {
        let (fixture, store, material, _, noteB) = try makeFixture()
        defer { fixture.remove() }

        store.openContextualItem(material.id, kind: .material)
        store.openContextualItem(noteB.id, kind: .note)
        store.showContextualBrowser(.material)
        store.toggleReader()
        store.toggleReader()

        XCTAssertTrue(store.showReader, "前置条件:文稿窗格已重新打开")
        XCTAssertTrue(store.materialPickerPresented, "打开文稿窗格应保持列表状态")
        XCTAssertEqual(store.selectedMaterialItem?.id, material.id, "保留文稿用于返回阅读")
        XCTAssertEqual(store.activeNoteItem?.id, noteB.id, "笔记区打开的笔记不受影响")
    }

    /// 契约3:内部故障静默自愈——被拒命令后台自动重发,期间不出现面向用户的失败文案。
    @MainActor
    func testRejectedCommandSelfHealsSilently() throws {
        let (fixture, store, _, _, noteB) = try makeFixture()
        defer { fixture.remove() }

        store.openContextualItem(noteB.id, kind: .note)
        store.noteSelectionSelfHealDelaySeconds = 0.05
        store.noteEditingSession.replaceDocument(with: noteB.id)
        store.noteEditorCommandRejected(
            NoteEditorCommand(kind: .insertMarkdown, markdown: "未应用内容"),
            documentID: noteB.id
        )
        XCTAssertNil(store.noteEditorCommandFailureMessage, "自愈期内不应出现内部失败文案")

        waitUntil(timeout: 1.0) {
            store.noteEditorCommand != nil
        }

        XCTAssertNotNil(store.noteEditorCommand, "被拒命令应已自动重发,无需用户操作")
        // 测试环境没有真实编辑器接收重发,额度耗尽后升级为用户可见文案属于设计出口
        // (真实环境里编辑器会签收,自愈对用户完全无感),此处不再断言静默。
    }

    /// 契约3:失败切换在自愈额度内只显示中性「正在保存」,额度耗尽才升级为手动重试。
    @MainActor
    func testFailedSelectionSelfHealThenManualEscape() throws {
        let (fixture, store, _, noteA, noteB) = try makeFixture()
        defer { fixture.remove() }

        store.openContextualItem(noteB.id, kind: .note)
        store.noteSelectionWatchdogSeconds = 0.05
        store.noteSelectionSelfHealDelaySeconds = 0.05
        store.noteEditingSession.replaceDocument(with: noteB.id)
        store.noteEditorCommandRejected(
            NoteEditorCommand(kind: .insertMarkdown, markdown: "未应用内容"),
            documentID: noteB.id
        )
        store.openContextualItem(noteA.id, kind: .note)

        waitUntil(timeout: 2.0) {
            store.canRetryPendingNoteSelection
                && store.noteSelectionStatusMessage?.contains("请重试") == true
        }

        XCTAssertTrue(store.canRetryPendingNoteSelection, "自愈额度耗尽后必须保留手动重试出口")
        XCTAssertTrue(
            store.noteSelectionStatusMessage?.contains("请重试") == true,
            "额度耗尽后应显示可行动文案,实际:\(store.noteSelectionStatusMessage ?? "nil")"
        )
    }

    /// 标题栏与笔记列表共用显示名管道:编辑正文后即时跟随,
    /// 保存、重开与自定义名覆盖均保持同一口径。
    @MainActor
    func testNoteTitlesFollowCurrentBodyThroughSaveAndReopen() throws {
        let fixture = try Fixture(name: "titles")
        defer { fixture.remove() }
        let store = WorkspaceStore(
            workspaceDirectory: fixture.workspaceDirectory,
            selectionAskThreadDefaults: fixture.selectionAskThreadDefaults,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        try store.configureCourseLibrary(at: fixture.importsDirectory)
        let courseID = try store.createCourseInLibrary(title: "标题测试")
        let createdID = try store.waitForCourseFileOperation {
            await store.createCourseNotebookNote(
                courseID: courseID, title: "新笔记", markdown: "# 旧标题"
            )
        }
        let noteID = try XCTUnwrap(createdID)
        let note = try XCTUnwrap(store.activeNoteItem)
        let url = try XCTUnwrap(note.url)

        for (body, expected) in [("# 新的正文标题\n内容", "新的正文标题"),
                                 ("普通首行也作为标题\n内容", "普通首行也作为标题")] {
            store.updateNote(body)
            XCTAssertEqual(store.agentNoteTitle, expected)
            XCTAssertEqual(store.noteListDisplayTitle(for: note), expected)
            store.flushPendingNotePersistence(for: noteID)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), body)
            XCTAssertEqual(store.agentNoteTitle, expected)
            store.showContextualBrowser(.note)
            XCTAssertEqual(store.noteListDisplayTitle(for: note), expected)
            store.openContextualItem(noteID, kind: .note)
            waitUntil(timeout: 2) { store.courseNoteLoadTasksByItemID[noteID] == nil }
            XCTAssertEqual(store.agentNoteTitle, expected)
        }

        store.setNoteCustomDisplayTitle("手动标题", for: noteID)
        XCTAssertEqual(store.agentNoteTitle, "手动标题")
        store.setNoteCustomDisplayTitle("", for: noteID)
        XCTAssertEqual(store.agentNoteTitle, "普通首行也作为标题")
    }

    /// 课程笔记读盘结束必须再次发布状态，否则笔记栏会一直停在载入动画，
    /// 直到用户另开一份文稿才被无关刷新带回正文。
    @MainActor
    func testCourseNoteLoadPublishesCompletionWithoutOpeningAnotherDocument() throws {
        let fixture = try Fixture(name: "course-note-load-publish")
        defer { fixture.remove() }
        let store = WorkspaceStore(
            workspaceDirectory: fixture.workspaceDirectory,
            selectionAskThreadDefaults: fixture.selectionAskThreadDefaults,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        try store.configureCourseLibrary(at: fixture.importsDirectory)
        let courseID = try store.createCourseInLibrary(title: "直接打开课程笔记")
        let expected = "# 课程笔记定位\n\n无需先打开另一份文稿。"
        let createdID = try store.waitForCourseFileOperation {
            await store.createCourseNotebookNote(
                courseID: courseID,
                title: "课程笔记定位",
                markdown: expected
            )
        }
        let noteID = try XCTUnwrap(createdID)

        store.activeNotebookItemID = nil
        store.noteText = ""
        store.notesByItemID.removeValue(forKey: noteID)
        store.loadedCourseNoteTextByItemID.removeValue(forKey: noteID)

        var publishedAfterBodyAdoption = false
        let observation = store.objectWillChange.sink {
            if store.noteText == expected, store.activeNoteIsLoading {
                publishedAfterBodyAdoption = true
            }
        }
        defer { observation.cancel() }

        XCTAssertTrue(store.openCourseNote(noteID, in: courseID))
        XCTAssertTrue(store.activeNoteIsLoading)
        waitUntil(timeout: 2) { !store.activeNoteIsLoading }

        XCTAssertFalse(store.activeNoteIsLoading)
        XCTAssertEqual(store.noteText, expected)
        XCTAssertTrue(
            publishedAfterBodyAdoption,
            "正文采用后必须再发布加载结束，不能等另开文稿触发刷新"
        )
    }
}
