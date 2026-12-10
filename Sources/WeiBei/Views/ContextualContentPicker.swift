import SwiftUI
import WeiBeiCore

// Capture-only environment fixture for both accessibility presentations.
struct CapturePicker: View {
    let kind: ContextualContentKind
    @AppStorage("captureReduce") private var reduce = false
    var body: some View {
        ContextualContentPicker(kind: kind).environment(\._accessibilityReduceTransparency, reduce)
    }
}

struct ContextualContentPicker: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let kind: ContextualContentKind
    @AppStorage("weibei.commonMaterialCardTitle") private var commonMaterialTitle = ""
    @AppStorage("weibei.commonNoteCardTitle") private var commonNoteTitle = ""
    @AppStorage("weibei.commonCardColor") private var commonColor = -1
    @AppStorage(CourseCardPalette.preferenceKey) private var cardSaturation = CourseCardPalette.defaultSaturation
    @State private var search: String
    @State private var ui = (courseEntry: nil as CourseProjectEntryPresentation?, searchFocused: false, focusRequest: 0)

    init(kind: ContextualContentKind, initialSearch: String = "") { (self.kind, _search) = (kind, State(initialValue: initialSearch)) }

    private var isNote: Bool { kind == .note }
    private func copy(_ nZH: String, _ nEN: String, _ dZH: String, _ dEN: String) -> String { isNote ? store.ui(nZH, nEN) : store.ui(dZH, dEN) }
    private func importFiles(into id: UUID?) { if isNote { store.importCourseNotesFromPanel(courseID: id) } else { store.importCourseMaterialsFromPanel(courseID: id) } }
    private func clearSearchAndRefocus() { (search, ui.focusRequest) = ("", ui.focusRequest + 1) }

    private var groups: [(id: String, course: Course?, items: [StudyItem])] {
        var (byCourse, common) = ([UUID: [StudyItem]](), [StudyItem]())
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = store.allItems
            .filter { courseContextItemMatches($0, kind: kind) && (query.isEmpty || store.itemMatchesLibrarySearch($0, query: query)) }
            .map { ($0, store.noteListDisplayTitle(for: $0)) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
        for item in items {
            for id in item.storage.ownerCourseID.map({ [$0] }) ?? store.courseMembershipIndex.courseIDs(for: item.id) { byCourse[id, default: []].append(item) }
            if case .common = item.storage { common.append(item) }
        }
        let grouped: [(id: String, course: Course?, items: [StudyItem])] = store.courses.map { ($0.id.uuidString, Optional($0), byCourse[$0.id] ?? []) } + [("common", nil, common)]
        return query.isEmpty ? grouped : grouped.filter { !$0.items.isEmpty }
    }

    var body: some View {
        let groups = self.groups
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = store.appearanceMode
        let glass = mode.isGlass
        let searchFill = Color(white: mode.isDark ? 0.13 : 0.96)
            .opacity(reduceTransparency ? 1 : 0.78)
        let filtering = !query.isEmpty
        let hasAny = store.allItems.contains { courseContextItemMatches($0, kind: kind) }
        let groupCount = store.courses.count + 1
        let coursesOnlyEmpty = !filtering && !hasAny && groupCount > 1
        let cards = ForEach(groups, id: \.id) { group in
            courseBlock(course: group.course, items: group.items, showsEmptyMessage: !coursesOnlyEmpty)
        }
        GeometryReader { geo in
            let available = max(1, geo.size.width - 40)
            let width = min(available, 1140, CGFloat(groupCount) * 236 - 16)
            let columns = max(1, min(groupCount, Int((width + 16) / 200)))
            ScrollView {
                if !filtering && !hasAny && groupCount == 1 {
                    let layout = available < 260 ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                    VStack(spacing: 0) {
                        Spacer(minLength: 56)
                        emptyChrome(icon: isNote ? "note.text" : "doc.text", title: copy("还没有笔记", "No notes yet", "还没有文稿", "No documents yet"),
                                    subtitle: copy("拖入 Markdown，或直接新建。", "Create a note or drop Markdown files.", "支持 PDF、课件、HTML 与文本。", "PDF, slides, HTML, and text.")) {
                            layout {
                                Button(copy("新建笔记", "New Note", "导入文稿…", "Import Documents…")) { if isNote { store.createBlankNotebookNote(in: nil) } else { importFiles(into: nil) } }
                                    .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary))
                                Button(copy("导入…", "Import…", "新建课程", "New Course")) { if isNote { importFiles(into: nil) } else { ui.courseEntry = CourseProjectEntryPresentation() } }
                                    .buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary))
                            }.padding(.top, 6)
                            if isNote {
                                Button(store.ui("新建课程", "New Course")) { ui.courseEntry = CourseProjectEntryPresentation() }
                                    .buttonStyle(WeiBeiTextActionButtonStyle(fontSize: 12, height: 26, neutralHoverWhenInactive: true, idleOpacity: 0)).padding(.top, 2)
                            }
                        }.padding(.horizontal, 24).accessibilityIdentifier("contextual-picker-empty-library")
                        Spacer(minLength: 112)
                    }.frame(maxWidth: .infinity, minHeight: max(1, geo.size.height))
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass").weiBeiText(12).foregroundStyle(glass ? WeiBeiTheme.secondaryInk : WeiBeiTheme.tertiaryInk)
                            WeiBeiSearchField(text: $search, prompt: store.ui("搜索名称、文件名或标签", "Search titles, filenames or tags"),
                                              isFocused: $ui.searchFocused, fontSize: 12, focusRequest: ui.focusRequest,
                                              focusesOnAppear: isNote && store.notePickerPresented, drawsChrome: false, chromeHeight: 28, prominentPlaceholder: glass,
                                              onEscape: { if !search.isEmpty { clearSearchAndRefocus() } })
                            if !search.isEmpty {
                                Button(action: clearSearchAndRefocus) { Image(systemName: "xmark.circle.fill").weiBeiText(12).foregroundStyle(WeiBeiTheme.tertiaryInk) }
                                    .buttonStyle(.plain).accessibilityLabel(store.ui("清除搜索", "Clear search"))
                            }
                        }
                        .padding(.horizontal, 9).frame(width: min(width, 320), height: 30)
                        .background(glass ? searchFill : WeiBeiTheme.paperInset.opacity(0.22), in: RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius))
                        .accessibilityIdentifier("contextual-content-filter")

                        if filtering && groups.isEmpty {
                            emptyChrome(icon: "magnifyingglass", title: store.ui("找不到「\(query)」", "No results for \"\(query)\""), primary: false) {
                                Button(store.ui("清除搜索", "Clear Search"), action: clearSearchAndRefocus).buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary))
                                    .accessibilityIdentifier("contextual-picker-clear-search").padding(.top, 4)
                            }.frame(maxWidth: 300).padding(.top, 56).frame(maxWidth: .infinity)
                        } else {
                            let style = WeiBeiTextActionButtonStyle(fontSize: 12, height: 28, neutralHoverWhenInactive: true, idleOpacity: 0)
                            HStack(spacing: 12) {
                                Button(store.ui("新建课程", "New Course")) { ui.courseEntry = CourseProjectEntryPresentation() }.buttonStyle(style)
                                Button(copy("导入笔记…", "Import Notes…", "导入资料…", "Import Materials…")) { importFiles(into: nil) }.buttonStyle(style)
                            }.fixedSize(horizontal: false, vertical: true)
                            .background(glass ? WeiBeiTheme.searchPanelFill : Color.clear, in: RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if coursesOnlyEmpty {
                                Text(copy("还没有笔记", "No notes yet", "还没有文稿", "No documents yet")).weiBeiText(12).foregroundStyle(WeiBeiTheme.tertiaryInk).fixedSize(horizontal: false, vertical: true)
                            }
                            CoursePickerColumns(columns: columns, spacing: 16) { cards }
                                .animation(reduceMotion ? nil : WeiBeiMotion.layout, value: columns)
                        }
                    }
                    .frame(width: width).padding(.top, 48).padding(.bottom, 32).frame(maxWidth: .infinity)
                }
            }
        }
        .background(WeiBeiTheme.paper).onAppear { if isNote && store.notePickerPresented { ui.searchFocused = true } }
        .sheet(item: $ui.courseEntry) { _ in CourseProjectEntrySheet(cancel: { ui.courseEntry = nil }, openCourse: { _ in ui.courseEntry = nil }).environmentObject(store) }
        .accessibilityIdentifier(isNote ? "contextual-note-picker" : "contextual-material-picker")
    }

    private func emptyChrome<Actions: View>(icon: String, title: String, subtitle: String? = nil, primary: Bool = true, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: primary ? 12 : 10) {
            Image(systemName: icon).font(.system(size: primary ? 26 : 22, weight: .light)).foregroundStyle(WeiBeiTheme.tertiaryInk).accessibilityHidden(true)
            Text(title).weiBeiText(primary ? 16 : 14, weight: primary ? .semibold : .medium).foregroundStyle(WeiBeiTheme.ink).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let subtitle { Text(subtitle).weiBeiText(12.5).foregroundStyle(WeiBeiTheme.secondaryInk).lineSpacing(3).multilineTextAlignment(.center).frame(maxWidth: 280).fixedSize(horizontal: false, vertical: true) }
            actions()
        }
    }

    private func courseBlock(course: Course?, items: [StudyItem], showsEmptyMessage: Bool) -> some View {
        let defaultTitle = copy("通用笔记", "Common Notes", "通用资料", "Common Materials")
        let commonTitle = isNote ? commonNoteTitle : commonMaterialTitle
        let title = course?.title ?? (commonTitle.isEmpty ? defaultTitle : commonTitle)
        let color = course.map { CourseCardPalette.index(for: $0.colorIndex) } ?? commonColor
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).weiBeiText(14, weight: .semibold).lineLimit(2)
                Button { if isNote { store.createBlankNotebookNote(in: course?.id) } else { importFiles(into: course?.id) } } label: {
                    Image(systemName: "plus").weiBeiText(12, weight: .medium).frame(width: 24, height: 24)
                }.buttonStyle(.plain).foregroundStyle(WeiBeiTheme.ink).accessibilityLabel(copy("新建笔记", "New Note", "导入资料", "Import Materials"))
                Spacer(minLength: 0)
                CourseCardEditButton(title: title, color: color, isCommon: course == nil) { name, index in
                    if let course {
                        store.editCourseCard(course.id, title: name, colorIndex: index)
                    } else {
                        if let name {
                            let custom = name == defaultTitle ? "" : name
                            if isNote { commonNoteTitle = custom } else { commonMaterialTitle = custom }
                        }
                        if let index { commonColor = index }
                    }
                }
                .accessibilityIdentifier("edit-\(kind == .note ? "note" : "material")-card-\(course?.id.uuidString ?? "common")")
            }
            if isNote {
                Button {
                    store.notePickerPresented = false
                    store.openExcerptBook(courseID: course?.id)
                } label: {
                    Label(store.ui("摘抄本", "Excerpts"), systemImage: "text.book.closed").weiBeiText(13).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(WeiBeiTheme.ink)
            }
            if showsEmptyMessage && items.isEmpty { Text(copy("还没有笔记", "No notes yet", "还没有资料", "No materials yet")).weiBeiText(12).foregroundStyle(WeiBeiTheme.ink) }
            ForEach(items) { item in
                Button { store.openContextualItem(item.id, kind: kind) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: isNote ? "note.text" : "doc.text").weiBeiText(12)
                        Text(isNote ? store.noteListDisplayTitle(for: item) : store.displayTitle(for: item)).weiBeiText(13).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(store.noteListDisplayTitle(for: item) + "\n" + store.displaySubtitle(for: item))
                .contextMenu {
                    if isNote { NotePDFExportMenuItem(itemID: item.id) }
                    if let id = course?.id { Button(store.ui("从本课程移除", "Remove from This Course")) { store.removeItem(item.id, fromCourseID: id) } }
                    Button(store.ui("将原文件移到废纸篓…", "Move Source File to Trash…")) { store.confirmMoveItemSourceToTrash(item.id) }
                }
            }
        }
        .foregroundStyle(WeiBeiTheme.ink).padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background { CourseCardSurface(color: color, mode: store.appearanceMode, saturation: cardSaturation, cornerRadius: 8) }
        .geometryGroup()
    }
}

enum CourseCardPalette {
    static let preferenceKey = "weibei.courseCardSaturation"
    static let defaultSaturation = 0.68
    static let colors: [(zh: String, en: String, light: UInt32, dark: UInt32, glass: UInt32)] = [
        ("陶红", "Clay", 0xEAB5A2, 0x683C32, 0xC46A43), ("松绿", "Pine", 0xACCCA3, 0x36563B, 0x3B8052),
        ("雾蓝", "Blue", 0xAAC5E7, 0x344D6F, 0x538ECF), ("藤紫", "Violet", 0xCFB6E1, 0x584267, 0x8062C0),
        ("琥珀", "Amber", 0xEACA91, 0x66502D, 0xE7AD49), ("青碧", "Teal", 0x9ACFC6, 0x285956, 0x2FA9B0),
        ("豆沙", "Rose", 0xE9B2C7, 0x693E52, 0xCA648D), ("橄榄", "Olive", 0xCCCE94, 0x51582F, 0x9CA83E)
    ]

    static func index(for stored: Int) -> Int { (stored % colors.count + colors.count) % colors.count }

    static func tint(_ index: Int, mode: WeiBeiAppearanceMode, saturation: Double) -> Color {
        let base = WeiBeiAccentColor(platformColor: WeiBeiNativePalette.paperRaised(for: mode).withAlphaComponent(1))!
        let neutral = !colors.indices.contains(index)
        let rgb: UInt32
        if neutral {
            rgb = WeiBeiAccentColor(platformColor: WeiBeiNativePalette.ink(for: mode))!.rawValue
        } else if mode.isGlass {
            rgb = colors[index].glass
        } else {
            rgb = mode.isDark ? colors[index].dark : colors[index].light
        }
        func channel(_ value: UInt32, _ shift: Int) -> Double { Double((value >> shift) & 255) / 255 }
        let gray = 0.2126 * channel(rgb, 16) + 0.7152 * channel(rgb, 8) + 0.0722 * channel(rgb, 0)
        let strength = neutral ? 1 : pow(min(1, max(0, saturation)), mode.isDark && !mode.isGlass ? 1.5 : 1)
        let tintWeight: Double
        switch mode {
        case .glassLight: tintWeight = 0.55
        case .glassDark: tintWeight = 0.48
        case .glassMist: tintWeight = 0.44
        case .glassSlate: tintWeight = 0.38
        default: tintWeight = 0.80
        }
        let opacity = neutral ? (mode.isDark ? 0.12 : 0.09) : tintWeight
        func blended(_ shift: Int) -> Double {
            let tint = gray + (channel(rgb, shift) - gray) * strength
            return channel(base.rawValue, shift) * (1 - opacity) + tint * opacity
        }
        return Color(.sRGB, red: blended(16), green: blended(8), blue: blended(0))
    }
}

/// The window supplies the native blur once for the whole pane. Only the
/// card's tint and reflection travel with it when the columns rearrange.
struct CourseCardSurface: View {
    let color: Int
    let mode: WeiBeiAppearanceMode
    let saturation: Double
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let tint = CourseCardPalette.tint(color, mode: mode, saturation: saturation)
        if !mode.isGlass {
            shape.fill(tint)
        } else if mode == .glassMist || mode == .glassSlate {
            shape.fill(tint.opacity(reduceTransparency ? 1 : 0.94))
                .overlay { shape.strokeBorder(WeiBeiTheme.hairline.opacity(0.45), lineWidth: 0.5) }
        } else {
            // Leave the trailing face open to the desktop. The leading face
            // carries more dye so adjacent course colors stay identifiable.
            // Under Reduce Transparency the bevel describes the same surface
            // using opaque color, without letting the backdrop through.
            shape.fill(LinearGradient(colors: [tint.opacity(reduceTransparency ? 1 : 0.94), tint.opacity(reduceTransparency ? 1 : (mode.isDark ? 0.75 : 0.66)),
                                               tint.opacity(reduceTransparency ? 1 : (mode.isDark ? 0.66 : 0.49))],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    if reduceTransparency {
                        shape.fill(LinearGradient(colors: [.white.opacity(mode.isDark ? 0.10 : 0.14), .clear, .black.opacity(0.04)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(mode.isDark ? 0.35 : 0.65),
                                                               .white.opacity(0.05), WeiBeiTheme.hairline],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
        }
    }
}

private struct CourseCardEditButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    let title: String, color: Int, isCommon: Bool
    let save: (String?, Int?) -> Void
    @AppStorage(CourseCardPalette.preferenceKey) private var saturation = CourseCardPalette.defaultSaturation
    @State private var presented = false
    @State private var name = ""
    @State private var selected = 0
    @State private var initialName = ""
    @State private var initialColor = 0

    var body: some View {
        let edit = store.ui("编辑卡片", "Edit Card")
        Button {
            (initialName, name, initialColor, selected) = (title, title, color, color)
            presented = true
        } label: {
            Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(edit).accessibilityLabel(edit + " " + title)
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 12) {
                Text(store.ui("名称", "Name")).weiBeiText(12, weight: .semibold)
                TextField(store.ui("名称", "Name"), text: $name)
                    .textFieldStyle(.roundedBorder).onSubmit(commit).accessibilityIdentifier("card-editor-name")
                Text(store.ui("卡片颜色", "Card Color")).weiBeiText(12, weight: .semibold)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 5) {
                    ForEach(isCommon ? [-1] + Array(CourseCardPalette.colors.indices) : Array(CourseCardPalette.colors.indices), id: \.self) { i in
                        let tint = i >= 0 ? CourseCardPalette.colors[i] : nil
                        let label = tint.map { store.ui($0.zh, $0.en) } ?? store.ui("中性", "Neutral")
                        Button { selected = i } label: {
                            CourseCardSurface(color: i, mode: store.appearanceMode, saturation: saturation, cornerRadius: 5)
                                .frame(height: 24)
                                .overlay { if selected == i { Image(systemName: "checkmark").weiBeiText(12, weight: .bold).foregroundStyle(WeiBeiTheme.ink) } }
                        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
                            .accessibilityAddTraits(selected == i ? .isSelected : []).accessibilityIdentifier("card-editor-color-\(i)")
                    }
                }
                HStack {
                    Spacer()
                    Button(store.ui("取消", "Cancel")) { presented = false }.keyboardShortcut(.cancelAction)
                    Button(store.ui("保存", "Save"), action: commit)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("card-editor-save")
                }
            }
            .padding(16).frame(width: 236).foregroundStyle(WeiBeiTheme.ink)
            .background(WeiBeiTheme.paperRaised).preferredColorScheme(store.appearanceMode.colorScheme)
        }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        save(trimmed == initialName ? nil : trimmed, selected == initialColor ? nil : selected)
        presented = false
    }
}

private struct CoursePickerColumns: Layout {
    let columns: Int, spacing: CGFloat

    struct Cache {
        var width: CGFloat?
        var columns = 0
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func measure(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        guard cache.width != width || cache.columns != columns else { return }
        let columnWidth = max(1, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        var heights = Array(repeating: CGFloat.zero, count: columns)
        cache.width = width
        cache.columns = columns
        cache.frames = subviews.enumerated().map { index, subview in
            let column = index % columns
            let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let rect = CGRect(x: CGFloat(column) * (columnWidth + spacing), y: heights[column], width: columnWidth, height: size.height)
            heights[column] = rect.maxY + spacing
            return rect
        }
        cache.height = max(0, (heights.max() ?? 0) - spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 220
        measure(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(width: bounds.width, subviews: subviews, cache: &cache)
        for (view, rect) in zip(subviews, cache.frames) {
            view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }
}
