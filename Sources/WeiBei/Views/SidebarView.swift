import SwiftUI
import WeiBeiCore

struct SidebarView: View {
    let store: WorkspaceStore
    @ObservedObject var model: CourseSidebarModel
    @State private var librarySearchFocused = false
    @State private var courseEntry: CourseProjectEntryPresentation?
    @State private var lastBrowsedCourseID: UUID?

    private var targetCourseID: UUID? { model.browsing.courses.first { $0.id == (lastBrowsedCourseID ?? model.activeCourseID) }?.id }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").weiBeiText(12).foregroundStyle(WeiBeiTheme.tertiaryInk)
                    WeiBeiSearchField(text: Binding(get: { model.query }, set: model.updateQuery), prompt: ui("搜索课程与文件", "Search courses and files"),
                                      isFocused: $librarySearchFocused, drawsChrome: false, chromeHeight: 28)
                        .accessibilityLabel(ui("搜索课程、文稿与笔记", "Search courses, documents and notes")).frame(maxWidth: .infinity, alignment: .leading)
                    if !model.query.isEmpty {
                        Button { model.updateQuery("") } label: { Image(systemName: "xmark.circle.fill").weiBeiText(12).foregroundStyle(WeiBeiTheme.tertiaryInk) }
                            .buttonStyle(.plain).accessibilityLabel(ui("清除搜索", "Clear search"))
                    }
                }
                .padding(.horizontal, 8)
                .background(WeiBeiTheme.paperInset.opacity(0.30), in: RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous))
                sidebarPlusMenu(size: 28, iconSize: 12.5, label: ui("新建或导入", "New or import")) {
                    sidebarCourseActionItems(store: store, courseID: targetCourseID, language: model.interfaceLanguage)
                    Divider()
                    Button(ui("新建课程…", "New Course…")) { courseEntry = CourseProjectEntryPresentation() }
                    if store.courseLibraryRootURL != nil { SampleCourseButton(store: store) }
                }
                .help(ui("新建笔记、导入文稿或新建课程", "Create note, import files, or add course"))
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
            Rectangle().fill(WeiBeiTheme.hairline.opacity(0.45)).frame(height: 0.5).allowsHitTesting(false)
            CourseSidebarList(store: store, model: model, panes: store.paneState, lastBrowsedCourseID: $lastBrowsedCourseID)
        }
        .foregroundStyle(WeiBeiTheme.ink).tint(WeiBeiTheme.accent)
        .onReceive(store.paneState.$focusRequest) { _ in librarySearchFocused = store.paneState.focusedPane == .library }
        .onAppear { librarySearchFocused = store.paneState.focusedPane == .library }
        .sheet(item: $courseEntry) { _ in CourseProjectEntrySheet(cancel: { courseEntry = nil }, openCourse: { _ in courseEntry = nil }).environmentObject(store) }
    }

    private func ui(_ zh: String, _ en: String) -> String { model.interfaceLanguage.text(zh, en) }
}

private func sidebarPlusMenu<Content: View>(size: CGFloat, iconSize: CGFloat, label: String, @ViewBuilder content: () -> Content) -> some View {
    Menu(content: content) {
        Image(systemName: "plus").weiBeiText(iconSize, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).frame(width: size, height: size).contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(WeiBeiTheme.secondaryInk).fixedSize().accessibilityLabel(label)
}

@ViewBuilder @MainActor
private func sidebarCourseActionItems(store: WorkspaceStore, courseID: UUID?, language: WeiBeiInterfaceLanguage) -> some View {
    Button(language.text("新建笔记", "New Note")) { store.createBlankNotebookNote(in: courseID) }
    Button(language.text("导入文稿…", "Import Documents…")) { store.importCourseMaterialsFromPanel(courseID: courseID) }
    Button(language.text("导入笔记…", "Import Notes…")) { store.importCourseNotesFromPanel(courseID: courseID) }
}

private struct SidebarFileLocation: Hashable {
    let courseID: UUID?
    let itemID: String
    let isNote: Bool
}

struct CourseSidebarList: View {
    let store: WorkspaceStore
    @ObservedObject var model: CourseSidebarModel
    @ObservedObject var panes: WorkspacePaneState
    @Binding var lastBrowsedCourseID: UUID?
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @State private var expandedCourses: Set<UUID> = []
    @State private var collapsedResults: Set<UUID> = []
    @State private var hoveredCourseID: UUID?
    @FocusState private var focusedCourse: UUID?

    private var trimmedQuery: String { model.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searching: Bool { !trimmedQuery.isEmpty }

    var body: some View {
        ZStack {
            outline(model.browsing, results: false).opacity(searching ? 0 : 1).allowsHitTesting(!searching).accessibilityHidden(searching).disabled(searching)
            if searching { outline(model.projection, results: true) }
        }
        .onAppear {
            expandedCourses = store.libraryDrawer.expandedCourseIDs ?? Set([model.activeCourseID].compactMap { $0 })
            revealImport()
        }
        .onChange(of: model.query) { _, _ in collapsedResults.removeAll() }
        .onChange(of: model.recentlyImportedItemIDs) { _, _ in revealImport() }
        .task(id: model.searchTagTaskID) { [weak store, weak model] in
            guard let requests = model?.missingTagRequestsForSearch(), !requests.isEmpty else { return }
            var batch: [(request: CourseSidebarTagRequest, meta: CourseSidebarNoteMeta)] = []
            for req in requests where !Task.isCancelled {
                guard let meta = await store?.loadSidebarNoteMeta(for: req) else { continue }
                batch.append((req, meta))
                if batch.count == 32 {
                    model?.acceptLoadedNoteMeta(batch)
                    batch.removeAll(keepingCapacity: true)
                    await Task.yield()
                }
            }
            if !Task.isCancelled, !batch.isEmpty { model?.acceptLoadedNoteMeta(batch) }
        }
    }

    private func revealImport() {
        if !model.recentlyImportedItemIDs.isEmpty, let id = model.activeCourseID {
            expandedCourses.insert(id)
            store.libraryDrawer.expandedCourseIDs = expandedCourses
        }
    }

    private func outline(_ projection: CourseSidebarProjection, results: Bool) -> some View {
        ScrollViewReader { proxy in
            List {
                ForEach(Array(projection.courses.enumerated()), id: \.element.id) { idx, row in courseRow(row, isFirst: idx == 0, results: results) }
                if !projection.courses.isEmpty && (!projection.unassignedMaterials.isEmpty || !projection.unassignedNotes.isEmpty) {
                    Rectangle().fill(WeiBeiTheme.hairline.opacity(0.45)).frame(height: 0.5).padding(.top, 10).padding(.bottom, 2)
                        .sidebarPlainRow(insets: EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)).selectionDisabled()
                }
                itemSection(ui("通用资料", "General materials"), items: projection.unassignedMaterials, opensNotebook: false, courseID: nil, results: results)
                itemSection(ui("独立笔记", "Unassigned notes"), items: projection.unassignedNotes, opensNotebook: true, courseID: nil, results: results)
                if projection.courses.isEmpty && projection.unassignedMaterials.isEmpty && projection.unassignedNotes.isEmpty {
                    Text(results ? ui("找不到「\(trimmedQuery)」", "No results for \"\(trimmedQuery)\"") : ui("还没有课程", "No courses yet"))
                        .weiBeiText(12.5).foregroundStyle(WeiBeiTheme.tertiaryInk).frame(maxWidth: .infinity, alignment: .center).padding(.top, 72)
                        .sidebarPlainRow(insets: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)).selectionDisabled()
                }
            }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 18).scrollContentBackground(.hidden).contentMargins(.vertical, 6, for: .scrollContent)
            .task(id: model.firstVisibleItemID(in: model.recentlyImportedItemIDs)) {
                guard !results, let target = model.firstVisibleItemID(in: model.recentlyImportedItemIDs) else { return }
                await Task.yield()
                let course = model.browsing.courses.first {
                    $0.id == model.activeCourseID && ($0.materials.contains { $0.id == target } || $0.notes.contains { $0.id == target })
                }
                let mats = course?.materials ?? model.browsing.unassignedMaterials
                proxy.scrollTo(SidebarFileLocation(courseID: course?.id, itemID: target, isNote: !mats.contains { $0.id == target }), anchor: .center)
            }
        }
    }

    @ViewBuilder
    private func itemSection(_ title: String, items: [CourseSidebarItemRow], opensNotebook: Bool, courseID: UUID?, results: Bool) -> some View {
        if !items.isEmpty {
            if courseID == nil || !results {
                let nested = courseID != nil
                Text(title).weiBeiText(nested ? 10.5 : 11, weight: nested ? .medium : .semibold)
                    .foregroundStyle(WeiBeiTheme.tertiaryInk.opacity(nested ? 0.85 : 1))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, nested ? 5 : 8).padding(.bottom, nested ? 1 : 3)
                    .sidebarPlainRow(insets: EdgeInsets(top: 0, leading: nested ? 47 : 14, bottom: 0, trailing: 16))
                    .selectionDisabled().accessibilityAddTraits(.isHeader)
                    .id(courseID.map { "\($0.uuidString)-\(opensNotebook ? "notes" : "materials")-header" } ?? title)
            }
            ForEach(items) { itemRow($0, opensNotebook: opensNotebook, courseID: courseID, result: results) }
        }
    }

    private func emptyRow(_ title: String, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title).foregroundStyle(WeiBeiTheme.tertiaryInk)
            Spacer(minLength: 4)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.borderless).foregroundStyle(WeiBeiTheme.accent) }
        }
        .weiBeiText(12).frame(minHeight: 28).sidebarPlainRow(insets: EdgeInsets(top: 0, leading: 47, bottom: 0, trailing: 16)).selectionDisabled()
    }

    private func toggleCourse(_ id: UUID, results: Bool) {
        lastBrowsedCourseID = id
        withAnimation(reduceMotion ? nil : WeiBeiMotion.layout) {
            if results {
                if !collapsedResults.insert(id).inserted { collapsedResults.remove(id) }
            } else {
                if !expandedCourses.insert(id).inserted { expandedCourses.remove(id) }
                store.libraryDrawer.expandedCourseIDs = expandedCourses
            }
        }
    }

    @ViewBuilder
    private func courseRow(_ row: CourseSidebarCourseRow, isFirst: Bool, results: Bool) -> some View {
        let course = row.course, expanded = results ? !collapsedResults.contains(row.id) : expandedCourses.contains(row.id)
        let totalCount = row.materialCount + row.noteCount, isHovered = hoveredCourseID == row.id
        HStack(spacing: 4) {
            Button { toggleCourse(row.id, results: results) } label: {
                HStack(spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(WeiBeiTheme.tertiaryInk).frame(width: 10)
                        Image(systemName: "book.closed.fill").weiBeiText(12.5).foregroundStyle(courseWorkspaceAccent(colorIndex: course.colorIndex)).frame(width: 14)
                    }
                    Text(course.title).weiBeiText(13.5, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focused($focusedCourse, equals: row.id)
            .accessibilityLabel(course.title).accessibilityValue(expanded ? ui("已展开", "Expanded") : ui("已收起", "Collapsed"))
            .onKeyPress(.rightArrow) {
                if !expanded { toggleCourse(row.id, results: results) }
                return .handled
            }
            .onKeyPress(.leftArrow) {
                if expanded { toggleCourse(row.id, results: results) }
                return .handled
            }
            if isHovered {
                sidebarPlusMenu(size: 22, iconSize: 11.5, label: ui("添加到此课程", "Add to course")) {
                    sidebarCourseActionItems(store: store, courseID: row.id, language: model.interfaceLanguage)
                }
            } else if totalCount > 0 {
                Text(String(totalCount)).weiBeiText(11).monospacedDigit().foregroundStyle(WeiBeiTheme.tertiaryInk)
            }
        }
        .padding(.leading, 6).padding(.trailing, 8).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous).fill(isHovered ? WeiBeiTheme.ink.opacity(0.055) : .clear) }
        .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: isHovered)
        .onHover { if $0 { hoveredCourseID = row.id } else if hoveredCourseID == row.id { hoveredCourseID = nil } }
        .contextMenu {
            sidebarCourseActionItems(store: store, courseID: row.id, language: model.interfaceLanguage)
            Divider()
            Button(ui("在访达中显示", "Show in Finder")) { store.revealCourseRoot(row.id) }
        }
        .sidebarPlainRow(insets: EdgeInsets(top: isFirst ? 2 : 8, leading: 8, bottom: 1, trailing: 8)).id(row.id)

        if expanded {
            itemSection(ui("文稿", "Documents"), items: row.materials, opensNotebook: false, courseID: row.id, results: results)
            itemSection(ui("笔记", "Notes"), items: row.notes, opensNotebook: true, courseID: row.id, results: results)
            if row.materials.isEmpty && row.notes.isEmpty {
                if results { emptyRow(ui("没有匹配内容", "No matching items")) }
                else { emptyRow(ui("还没有内容", "Empty"), actionTitle: ui("导入…", "Import…")) { store.importCourseMaterialsFromPanel(courseID: row.id) }.id("\(row.id.uuidString)-empty") }
            }
        }
    }

    private func itemRow(_ row: CourseSidebarItemRow, opensNotebook: Bool, courseID: UUID? = nil, result: Bool = false) -> some View {
        let item = row.item, nested = courseID != nil
        let opened = opensNotebook ? (panes.showNotes && model.activeNotebookItemID == item.id) : (panes.showReader && model.selectedItemID == item.id)
        let selected = opened && panes.lastContentPane == (opensNotebook ? .notes : .reader), subtitle = store.displaySubtitle(for: item)
        let statusHelp: String? = opened ? (selected ? (opensNotebook ? ui("正在编辑", "Editing") : ui("正在阅读", "Reading")) : ui("已在另一栏打开", "Open in other pane")) : nil
        let helpLines = ([row.resolvedTitle ?? item.title, subtitle] + row.tags + [statusHelp].compactMap { $0 }).filter { !$0.isEmpty }
        return Button { open(item, opensNotebook: opensNotebook, courseID: courseID) } label: {
            HStack(spacing: 6) {
                Image(systemName: opensNotebook ? "square.and.pencil" : "doc.text").weiBeiText(11)
                    .foregroundStyle(selected ? WeiBeiTheme.accent : (nested ? WeiBeiTheme.tertiaryInk : WeiBeiTheme.secondaryInk)).frame(width: 13)
                VStack(alignment: .leading, spacing: 2) {
                    highlightedTitle(row.resolvedTitle ?? item.title, match: result ? model.query : "")
                        .weiBeiText(12, weight: selected ? .medium : .regular)
                        .foregroundStyle(selected || !nested ? WeiBeiTheme.ink : WeiBeiTheme.ink.opacity(0.78)).lineLimit(1)
                    if subtitle != item.subtitle { Text(subtitle).weiBeiText(11).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1) }
                }
                if opened && !selected {
                    Spacer(minLength: 4)
                    Circle().fill(WeiBeiTheme.accent.opacity(0.55)).frame(width: 5, height: 5).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).contentShape(Rectangle()).padding(.leading, nested ? 9 : 8).padding(.trailing, 8)
        }
        .buttonStyle(SidebarRowStyle(selected: selected))
        .contextMenu {
            if opensNotebook {
                NotePDFExportMenuItem(itemID: item.id)
                let destinations = store.courses.filter { $0.id != item.storage.ownerCourseID }
                if !destinations.isEmpty, !item.isSample, item.storage.ownerCourseID != nil || store.courseIDs(for: item.id).isEmpty {
                    Menu(ui("移动到课程…", "Move to Course…")) {
                        ForEach(destinations) { target in
                            Button(target.title) { store.setCourseIDs([target.id], for: item.id) }
                        }
                    }
                }
            }
            Button(ui("在访达中显示", "Show in Finder")) { store.revealCourseFolder(containing: item.id, in: courseID) }
            if let courseID { Button(ui("从本课程移除", "Remove from This Course")) { store.removeItem(item.id, fromCourseID: courseID) } }
            Divider()
            Button(ui("将原文件移到废纸篓…", "Move Source File to Trash…")) { store.confirmMoveItemSourceToTrash(item.id) }
        }
        .accessibilityValue(opened ? (selected ? ui("当前内容", "Current") : ui("已打开", "Open")) : "")
        .help(helpLines.joined(separator: "\n"))
        .sidebarPlainRow(insets: EdgeInsets(top: 1, leading: nested ? 38 : 8, bottom: 1, trailing: 8))
        .id(SidebarFileLocation(courseID: courseID, itemID: item.id, isNote: opensNotebook))
        .task(id: row.tagRequest) { [weak store, weak model] in
            guard let req = row.tagRequest else { return }
            if req.draftToken == nil, store?.cachedSidebarNoteMeta(for: req) != nil { return }
            guard let meta = await store?.loadSidebarNoteMeta(for: req), !Task.isCancelled else { return }
            model?.acceptLoadedNoteMeta([(req, meta)])
        }
    }

    private func highlightedTitle(_ value: String, match: String) -> Text {
        guard !match.isEmpty, let range = value.range(of: match, options: [.caseInsensitive, .diacriticInsensitive]) else { return Text(value) }
        var text = AttributedString(value)
        if let hit = Range(range, in: text) { text[hit].inlinePresentationIntent = .stronglyEmphasized }
        return Text(text)
    }

    private func open(_ item: StudyItem, opensNotebook: Bool, courseID: UUID?) {
        if item.isSample {
            store.select(itemID: item.id)
            store.showLibrary = false
            return
        }
        let keepOpen = store.libraryDrawer.displaysAlongsideWorkspace
        let opened = opensNotebook ? store.openCourseNote(item.id, in: courseID, keepLibraryOpen: keepOpen) : store.openCourseMaterial(item.id, in: courseID, keepLibraryOpen: keepOpen)
        if !opened { store.revealCourseFolder(containing: item.id, in: courseID) }
    }

    private func ui(_ zh: String, _ en: String) -> String { model.interfaceLanguage.text(zh, en) }
}

private extension View {
    func sidebarPlainRow(insets: EdgeInsets) -> some View {
        self.listRowInsets(insets).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

private struct SidebarRowStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, selected: selected) }
    private struct Row: View {
        @Environment(\.weibeiReduceMotion) private var reduceMotion
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        @State private var hovered = false
        var body: some View {
            configuration.label
                .background { RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous).fill(selected ? WeiBeiTheme.accent.opacity(0.12) : (hovered ? WeiBeiTheme.ink.opacity(0.055) : .clear)) }
                .opacity(configuration.isPressed ? 0.78 : 1).animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hovered).onHover { hovered = $0 }
        }
    }
}
