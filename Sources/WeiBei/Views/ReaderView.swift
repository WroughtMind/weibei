#if targetEnvironment(macCatalyst)
import UIKit
typealias ReaderOverlayView = UIView
protocol ReaderPlatformRepresentable: UIViewRepresentable {
    associatedtype PlatformView: UIView
    func makePlatformView(context: Context) -> PlatformView
    func updatePlatformView(_ view: PlatformView, context: Context)
    static func dismantlePlatformView(_ view: PlatformView, coordinator: Coordinator)
    func platformSizeThatFits(_ proposal: ProposedViewSize, view: PlatformView, context: Context) -> CGSize?
}
#else
import AppKit
typealias ReaderOverlayView = NSView
protocol ReaderPlatformRepresentable: NSViewRepresentable {
    associatedtype PlatformView: NSView
    func makePlatformView(context: Context) -> PlatformView
    func updatePlatformView(_ view: PlatformView, context: Context)
    static func dismantlePlatformView(_ view: PlatformView, coordinator: Coordinator)
    func platformSizeThatFits(_ proposal: ProposedViewSize, view: PlatformView, context: Context) -> CGSize?
}
#endif
import Foundation
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WeiBeiCore
import WebKit

extension ReaderPlatformRepresentable {
    static func dismantlePlatformView(_ view: PlatformView, coordinator: Coordinator) {}
    func platformSizeThatFits(_ proposal: ProposedViewSize, view: PlatformView, context: Context) -> CGSize? { nil }
    func proposedFillSize(_ proposal: ProposedViewSize, view: PlatformView) -> CGSize {
        let fb = view.bounds.size
        return CGSize(width: max(proposal.width ?? (fb.width > 1 ? fb.width : 1), 1), height: max(proposal.height ?? (fb.height > 1 ? fb.height : 1), 1))
    }
#if targetEnvironment(macCatalyst)
    func makeUIView(context: Context) -> PlatformView { makePlatformView(context: context) }
    func updateUIView(_ view: PlatformView, context: Context) { updatePlatformView(view, context: context) }
    static func dismantleUIView(_ view: PlatformView, coordinator: Coordinator) { dismantlePlatformView(view, coordinator: coordinator) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlatformView, context: Context) -> CGSize? { platformSizeThatFits(proposal, view: uiView, context: context) }
#else
    func makeNSView(context: Context) -> PlatformView { makePlatformView(context: context) }
    func updateNSView(_ view: PlatformView, context: Context) { updatePlatformView(view, context: context) }
    static func dismantleNSView(_ view: PlatformView, coordinator: Coordinator) { dismantlePlatformView(view, coordinator: coordinator) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlatformView, context: Context) -> CGSize? { platformSizeThatFits(proposal, view: nsView, context: context) }
#endif
}

private extension View {
    func readerLayerVisible(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
    }
}

/// 浮动标题可选的行内重命名支持：传入后标题可点击进入编辑，提交 / 取消由调用方负责。
struct HoverTitleRename { let draft: Binding<String>, isEditing: Bool, hint: String, begin, commit, cancel: () -> Void }

private struct ImmersiveTitleMaterial: ViewModifier {
    static let contentInset: CGFloat = 12, cornerRadius: CGFloat = 8
    let isDark: Bool
    var edge: Color { WeiBeiTheme.hairline.opacity(isDark ? 0.52 : 0.48) }
    var shadow: Color { Color.black.opacity(isDark ? 0.42 : 0.08) }
    var fill: Color { WeiBeiTheme.paperRaised.opacity(isDark ? 0.88 : 0.92) }
    func body(content: Content) -> some View {
        content.background { surface(RoundedRectangle(cornerRadius: Self.cornerRadius)).allowsHitTesting(false) }.shadow(color: shadow, radius: 9, y: 4)
    }
    func surface<Outline: Shape>(_ outline: Outline) -> some View { outline.fill(fill).overlay { outline.stroke(edge, lineWidth: 1) } }
}

struct ImmersiveHoverTitleView<Actions: View>: View {
    let mark: String, title: String, appearanceMode: WeiBeiAppearanceMode
    var isPinned = false, reorderRole: WorkspacePaneRole? = nil
    var alignsWithPaperTabs = false
    var titleRename: HoverTitleRename? = nil, readerTabHover: ReaderMaterialTabHover? = nil
    @ViewBuilder var actions: () -> Actions
    @State private var visible = false
    @State private var renameFieldAlive = false
    @State private var reassertingFocus = false
    @FocusState private var titleFieldFocused: Bool

    var body: some View {
        let showsTitle = visible || isPinned || titleRename?.isEditing == true
        ZStack(alignment: .top) {
            if let readerTabHover {
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            hoverMark
                            Color.clear.frame(width: 0, height: 0)
                        }.layoutPriority(1)
                        if !title.isEmpty { titleLabel(.middle).help(title) }
                    }.padding(.trailing, 8).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
                    actions().layoutPriority(1)
                }
                .padding(.horizontal, ImmersiveTitleMaterial.contentInset).contentShape(Rectangle())
                .modifier(PaneHeaderReorderModifier(role: reorderRole, liftsContent: false))
                .modifier(ReaderMaterialTabs(hover: readerTabHover, showsTitle: showsTitle))
            } else {
                titleControls.frame(height: 34).modifier(ImmersiveTitleMaterial(isDark: appearanceMode.isDark))
                    .contentShape(Rectangle())
                    .modifier(PaneHeaderReorderModifier(role: titleRename?.isEditing == true ? nil : reorderRole, liftsContent: false))
                    .readerLayerVisible(showsTitle)
            }
        }
        .modifier(ToolbarHoverRegion(identifier: "\(mark)-title-hover", controlsInteractive: showsTitle || readerTabHover?.expandedID != nil, visible: $visible))
        .padding(.top, readerTabHover == nil && !alignsWithPaperTabs ? ReaderMaterialTabs.titleOnlyTopInset : 0)
        .frame(maxWidth: .infinity, alignment: .top).fixedSize(horizontal: false, vertical: true)
        .weiBeiFadeWhenReducingMotion(visible)
        .onChange(of: titleFieldFocused) { _, focused in
            if !focused, !reassertingFocus, titleRename?.isEditing == true { titleRename?.commit() }
        }
    }

    private var titleControls: some View {
        HStack(alignment: .center, spacing: 8) {
            if let titleRename, titleRename.isEditing {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    hoverMark
                    TextField(title, text: titleRename.draft)
                        .textFieldStyle(.plain).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.ink)
                        .frame(width: 220).focused($titleFieldFocused)
                        .onSubmit(titleRename.commit).weiBeiOnExitCommand(perform: titleRename.cancel).help(titleRename.hint)
                        .onAppear {
                            renameFieldAlive = true
                            focusTitleField()
                        }
                        .onDisappear { renameFieldAlive = false }
                }.fixedSize(horizontal: true, vertical: false).transition(.opacity)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        hoverMark
                        if !title.isEmpty {
                            titleLabel(.tail).layoutPriority(-1).contentShape(Rectangle()).onTapGesture { titleRename?.begin() }.help(titleRename?.hint ?? "")
                        }
                    }.fixedSize(horizontal: true, vertical: false)
                    hoverMark
                }.frame(minWidth: 0, alignment: .leading).transition(.opacity)
            }
            actions()
        }.padding(.horizontal, ImmersiveTitleMaterial.contentInset)
    }

    private func titleLabel(_ mode: Text.TruncationMode) -> some View {
        Text(title).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1).truncationMode(mode)
    }

    private var hoverMark: some View {
        Text(mark).font(WeiBeiTypography.englishBrandFont(size: 9.8, weight: .semibold)).tracking(1.15)
            .baselineOffset(0.7).lineLimit(1).fixedSize(horizontal: true, vertical: false).foregroundStyle(WeiBeiTheme.accent.opacity(0.82))
    }

    private func focusTitleField() {
        DispatchQueue.main.async { titleFieldFocused = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard renameFieldAlive else { return }
#if !targetEnvironment(macCatalyst)
            guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
#endif
            (reassertingFocus, titleFieldFocused) = (true, false)
            DispatchQueue.main.async {
                titleFieldFocused = true
                DispatchQueue.main.async { reassertingFocus = false }
            }
        }
    }
}

extension ImmersiveHoverTitleView where Actions == EmptyView {
    init(mark: String, title: String, appearanceMode: WeiBeiAppearanceMode, reorderRole: WorkspacePaneRole? = nil) {
        self.init(mark: mark, title: title, appearanceMode: appearanceMode, reorderRole: reorderRole) { EmptyView() }
    }
}

@MainActor @Observable
final class ReaderMaterialTabHover {
    enum Region: Hashable { case stack, unfolded }
    private(set) var expandedID: String?
    private(set) var isStackHovered = false
    @ObservationIgnored private var hoveredIDs: [Region: String] = [:]
    @ObservationIgnored private var foldTask: Task<Void, Never>?

    func updateStackPresence(_ hovering: Bool) { if isStackHovered != hovering { isStackHovered = hovering } }

    func update(_ hovering: Bool, itemID: String, in region: Region) {
        if hovering {
            guard region == .stack || expandedID == itemID else { return }
            hoveredIDs[region] = itemID
            foldTask?.cancel()
            if expandedID != itemID { (hoveredIDs[.unfolded], expandedID) = (nil, itemID) }
        } else if hoveredIDs[region] == itemID {
            hoveredIDs[region] = nil
            guard expandedID == itemID, !hoveredIDs.values.contains(itemID) else { return }
            foldTask?.cancel()
            let deadline = ContinuousClock.now + .milliseconds(80)
            foldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                if !Task.isCancelled { self?.dismiss() }
            }
        }
    }

    func dismiss() {
        foldTask?.cancel()
        (foldTask, isStackHovered) = (nil, false)
        hoveredIDs.removeAll()
        if expandedID != nil { expandedID = nil }
    }
}

private struct ReaderTitlePanelLayout: Layout {
    let closeSize: CGFloat, minimumWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let controls = subviews.first else { return .zero }
        let ideal = controls.sizeThatFits(.unspecified).width
        let width = min(max(0, proposal.width ?? ideal), max(minimumWidth, ideal))
        return CGSize(width: width, height: max(34, max(controls.sizeThatFits(ProposedViewSize(width: width, height: nil)).height, closeSize) + 8))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(bounds.size))
    }
}

private struct ReaderTitlePanelContent: Equatable {
    let title: String, askedCount: Int, showsExcerpts: Bool, showsDocumentColors: Bool, textScale: CGFloat
}

@MainActor
struct ReaderMaterialTabs: ViewModifier {
    private struct SlipShape: Shape {
        func path(in rect: CGRect) -> Path {
            let cut = min(5.5, rect.width / 2), r = min(4, rect.width / 2)
            return Path { p in
                p.addLines([CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY + r)])
                p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
                p.addLines([CGPoint(x: rect.maxX - cut, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY + cut), CGPoint(x: rect.maxX, y: rect.maxY)])
                p.closeSubpath()
            }
        }
    }

    static let titleOnlyTopInset: CGFloat = 7, stripHeight: CGFloat = 28, compactControlSize: CGFloat = 24
    private static let slipWidth: CGFloat = 32
    static func minimumPaneWidth(textScale: CGFloat) -> CGFloat {
        max(slipWidth, compactControlSize * textScale) + 2 * (ImmersiveTitleMaterial.cornerRadius + ImmersiveTitleMaterial.contentInset)
    }

    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let hover: ReaderMaterialTabHover, showsTitle: Bool

    private var material: ImmersiveTitleMaterial { ImmersiveTitleMaterial(isDark: store.appearanceMode.isDark) }
    private func anim(_ animation: Animation) -> Animation? { reduceMotion ? nil : animation }

    func body(content: Content) -> some View {
        let materials = store.readerTabMaterials
        let showsGroup = (showsTitle && store.selectedMaterialItem != nil) || materials.contains { $0.id == hover.expandedID }
        let minWidth = min(320 * textScale, max(240 * textScale, Self.slipWidth + CGFloat(max(0, materials.count - 1)) * 19 + 24))
        ReaderTitlePanelLayout(closeSize: Self.compactControlSize * textScale, minimumWidth: minWidth) { content }
            .clipped().modifier(material).padding(.top, Self.stripHeight - 1)
            .background(alignment: .topLeading) { tabStrip(materials).padding(.horizontal, ImmersiveTitleMaterial.cornerRadius + 4) }
            .readerLayerVisible(showsGroup)
            .onChange(of: showsGroup) { _, visible in if !visible { hover.dismiss() } }
            .onChange(of: materials.map(\.id)) { _, ids in if let id = hover.expandedID, !ids.contains(id) { hover.dismiss() } }
            .onDisappear { hover.dismiss() }
    }

    private func tabStrip(_ materials: [StudyItem]) -> some View {
        let strongEase = anim(WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationSm))
        return GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(alignment: .bottom, spacing: hover.expandedID != nil ? 2 : (hover.isStackHovered ? -5 : -13)) {
                        ForEach(Array(materials.enumerated()), id: \.element.id) { index, item in
                            paperSlip(item, index: index, availableWidth: viewport.size.width).id(item.id)
                        }
                    }.frame(height: Self.stripHeight, alignment: .bottom).onHover { hover.updateStackPresence($0) }
                }
                .scrollIndicators(.hidden)
                .animation(anim(.spring(response: 0.26, dampingFraction: 0.82)), value: hover.expandedID)
                .animation(anim(.spring(response: 0.24, dampingFraction: 0.84)), value: hover.isStackHovered)
                .animation(strongEase, value: materials.map(\.id)).animation(strongEase, value: store.selectedItemID)
                .onChange(of: store.selectedItemID, initial: true) { _, id in if let id { scroll.scrollTo(id) } }
                .onChange(of: hover.expandedID) { _, id in
                    if let id { withAnimation(anim(.spring(response: 0.26, dampingFraction: 0.82))) { scroll.scrollTo(id, anchor: .center) } }
                }
                .onChange(of: viewport.size.width) { previous, width in
                    if width < previous, let id = hover.expandedID ?? store.selectedItemID { scroll.scrollTo(id) }
                }
            }
        }
        .frame(height: Self.stripHeight).clipped()
        .accessibilityElement(children: .contain).accessibilityLabel(store.ui("已打开的资料", "Open materials"))
    }

    private func paperSlip(_ item: StudyItem, index: Int, availableWidth: CGFloat) -> some View {
        let title = store.displayTitle(for: item), selected = item.id == store.selectedItemID, isBloomed = item.id == hover.expandedID
        let label = store.ui("关闭\(title)", "Close \(title)")
        return HStack(spacing: 2) {
            Button { store.selectReaderTab(item.id) } label: {
                ZStack(alignment: .leading) {
                    if isBloomed {
                        Text(title).weiBeiText(11.5, weight: selected ? .semibold : .medium)
                            .foregroundStyle(selected ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, selected ? 10 : 9).padding(.top, selected ? 2 : 0).transition(.opacity)
                    } else { Color.clear }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text(label)) { close(item.id) }.help(title + "\n" + store.displaySubtitle(for: item))
            if isBloomed {
                Button { close(item.id) } label: { Image(systemName: "xmark").weiBeiText(8.5, weight: .semibold) }
                    .buttonStyle(WeiBeiIconButtonStyle(size: 18)).accessibilityLabel(label).help(label)
                    .padding(.trailing, 8).transition(.scale(scale: 0.78).combined(with: .opacity))
            }
        }
        .frame(width: isBloomed ? min(184 * textScale, max(108, availableWidth - 36)) : Self.slipWidth, height: isBloomed ? 25 : (selected ? 21 : 18), alignment: .bottom)
        .background { slipPaper(selected: selected, bloomed: isBloomed).allowsHitTesting(false) }
        .opacity(hover.expandedID != nil && !isBloomed ? 0.78 : 1)
        .zIndex(isBloomed ? 12 : (selected ? 4 : Double(index) * 0.01))
        .contextMenu { Button(label) { close(item.id) } }.onHover { hover.update($0, itemID: item.id, in: .stack) }
    }

    private func slipPaper(selected: Bool, bloomed: Bool) -> some View {
        let shape = SlipShape(), isDark = store.appearanceMode.isDark
        let fold = Path { p in
            p.addLines([.zero, CGPoint(x: 5.5, y: 5.5), CGPoint(x: 0, y: 5.5)])
            p.closeSubpath()
        }
        return material.surface(shape)
            .overlay { shape.fill((selected || bloomed) ? Color.clear : Color.black.opacity(isDark ? 0.05 : 0.025)).allowsHitTesting(false) }
            .overlay(alignment: .topTrailing) {
                fold.fill(material.fill).overlay { fold.fill(Color.white.opacity(isDark ? 0.06 : 0.35)) }
                    .overlay { Path { $0.addLines([.zero, CGPoint(x: 0, y: 5.5), CGPoint(x: 5.5, y: 5.5)]) }.stroke(material.edge.opacity(0.85), lineWidth: 0.75) }
                    .shadow(color: material.shadow.opacity(0.65), radius: 1, x: -0.5, y: 0.75).frame(width: 5.5, height: 5.5)
            }
            .overlay(alignment: .topLeading) {
                if selected { Capsule().fill(WeiBeiTheme.accent.opacity(0.75)).frame(width: 7, height: 1.25).padding(.leading, 6).padding(.top, 5) }
            }
            .shadow(color: material.shadow.opacity(bloomed ? 0.85 : (selected ? 0.55 : 0.35)),
                    radius: bloomed ? 5 : 2.5, x: bloomed ? 0 : -1.5, y: 0.5)
    }

    private func close(_ id: String) {
        if hover.expandedID == id { hover.dismiss() }
        store.closeReaderTab(id)
    }
}

/// Memoizes selection-ask and remark mark JSON across SwiftUI body refreshes.
@MainActor
private final class ReaderMarksMemo {
    private struct Entry: Equatable { let id: UUID, text: String, anchor: SelectionDocumentAnchor? }
    private struct AskKey: Equatable { let itemID: String, entries: [Entry] }
    private struct RemarkKey: Equatable { let itemID: String, activeID: UUID?, revealID: UUID?, revealRecordID: UUID?, entries: [Entry] }
    private var cachedAsk: (key: AskKey, json: String)?, cachedRemark: (key: RemarkKey, json: String)?

    func askJSON(for itemID: String, threads: [SelectionAskThread]) -> String {
        let key = AskKey(itemID: itemID, entries: threads.map { Entry(id: $0.id, text: $0.selectionText, anchor: $0.documentAnchor) })
        if let cachedAsk, cachedAsk.key == key { return cachedAsk.json }
        let marks = threads.map { t -> [String: Any] in
            var m: [String: Any] = ["id": t.id.uuidString, "text": t.selectionText]
            if let anchor = t.documentAnchor?.text { m["anchor"] = selectionTextAnchorJSON(anchor) }
            return m
        }
        let json = (try? JSONSerialization.data(withJSONObject: marks, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        cachedAsk = (key, json)
        return json
    }

    func remarkJSON(for itemID: String, records: [SelectionRemarkRecord], activeID: UUID?, revealRequest: ExcerptRevealRequest?) -> String {
        let key = RemarkKey(itemID: itemID, activeID: activeID, revealID: revealRequest?.id, revealRecordID: revealRequest?.recordID,
                            entries: records.map { Entry(id: $0.id, text: $0.selectionText, anchor: $0.documentAnchor) })
        if let cachedRemark, cachedRemark.key == key { return cachedRemark.json }
        let json = selectionRemarkMarksJSON(records, activeID: activeID, revealRequest: revealRequest)
        cachedRemark = (key, json)
        return json
    }
}

struct ReaderView: View {
    @State private var showsAskedSelections = false
    private struct TextMaterialLoadKey: Equatable { let itemID: String, revision: UInt64, url: URL, kind: StudyItemKind, reloadToken: Int }
    private struct TextMaterialSnapshot { let key: TextMaterialLoadKey, text: String?, passages: [CourseDocumentPassage] }
    private struct PDFTranslationRequest: Equatable { let context: ReaderTranslationContext, page: ReaderPDFTranslationPage }
    private struct PDFTranslationResult {
        let request: PDFTranslationRequest
        var translations: [Int: String] = [:], status: ReaderTranslationStatus = .translating
    }
    private struct Key3<A: Equatable, B: Equatable, C: Equatable>: Equatable { let a: A, b: B, c: C }

    private struct PDFState {
        var browseMode: PDFBrowseMode = .scroll, pageIndex = 0, pageCount = 0, documentUnreadable = false
        var controlsHovering = false, controlsExpanded = false, controlsCollapseTask: Task<Void, Never>?
        var pendingRestoration: PDFPageRestorationRequest?, hasSelectableText: Bool?
        var chapters: [ReaderPDFChapter] = [], chapterTarget: ReaderPDFChapter?
        var contentRailItems: [ContentRailItem] = [], railTargetPageIndex: Int?, railHoveredPageIndex: Int?
    }
    private struct HTMLState {
        var resourceIssues: [String] = [], issueDetailsPresented = false, contentRailItems: [ContentRailItem] = []
        var contentRailActiveID: String?, contentRailTarget: WebReaderContentRailTarget?
        var pendingVisibleLocation: WebReaderContentRailActiveChange?, pendingActiveCommit: Task<Void, Never>?
    }
    private struct TranslationState {
        var bilingualMaterialID: String?, bilingualConnection: ReaderTranslationService?
        var attempt = UUID(), webStatus: ReaderTranslationStatus = .idle
        var pdfPage: (itemID: String, revision: UInt64, page: ReaderPDFTranslationPage)?
        var pdfResult: PDFTranslationResult?, bilingualPDFParagraphPositions: [Int: Int] = [:]
    }

    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    var showsFloatingTitle = false
    var floatingTitleReorderRole: WorkspacePaneRole? = nil

    init(showsFloatingTitle: Bool = false, floatingTitleReorderRole: WorkspacePaneRole? = nil) {
        (self.showsFloatingTitle, self.floatingTitleReorderRole) = (showsFloatingTitle, floatingTitleReorderRole)
    }

    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @State private var materialTabHover = ReaderMaterialTabHover()
    @State private var marksMemo = ReaderMarksMemo()
    @State private var pdf = PDFState()
    @State private var html = HTMLState()
    @State private var tr = TranslationState()
    @State private var textSnapshot: TextMaterialSnapshot? = nil
    @State private var textReloadToken = 0
    @State private var plainTextPosition = ReaderPlainTextPosition()
    private var translationPreferences = ReaderTranslationPreferences()
    @State private var measuredPaneSize: CGSize = .zero
    @State private var markdownCommand: NoteEditorCommand? = nil

    private var textMaterialLoadKey: TextMaterialLoadKey? {
        guard let item = store.selectedMaterialItem, item.kind == .markdown || item.kind == .text, let url = item.url else { return nil }
        return TextMaterialLoadKey(itemID: item.id, revision: item.contentRevision, url: url.standardizedFileURL, kind: item.kind, reloadToken: textReloadToken)
    }

    private var supportsBilingualReading: Bool { store.selectedMaterialItem.map { $0.url != nil && ($0.kind != .pdf || !pdf.documentUnreadable) } ?? false }
    private var bilingualEnabled: Bool { tr.bilingualMaterialID != nil && tr.bilingualMaterialID == store.selectedMaterialItem?.id }
    private var pdfBilingualEnabled: Bool { bilingualEnabled && store.selectedMaterialItem?.kind == .pdf && supportsBilingualReading }
    private var pdfSearchActive: Bool { !store.effectiveReaderSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var translationService: ReaderTranslationService? { translationPreferences.service(in: store) }
    private var readerTranslationVisible: Bool {
        store.isPaneVisible(.reader) && !store.courseWorkspacePresented && !store.settingsPresented && !store.materialPickerPresented
            && !ContentRailMetrics.isRailOnly(availableWidth: measuredPaneSize.width, allowed: supportsContentRail)
    }
    private var translationContext: ReaderTranslationContext? {
        guard bilingualEnabled, supportsBilingualReading, readerTranslationVisible,
              let item = store.selectedMaterialItem, let service = translationService, !service.model.isEmpty,
              let conn = tr.bilingualConnection, service.usesSameConnection(as: conn) else { return nil }
        return ReaderTranslationContext(itemID: item.id, revision: item.contentRevision, attempt: tr.attempt, service: service)
    }
    private var visiblePDFTranslationPage: ReaderPDFTranslationPage? {
        guard let item = store.selectedMaterialItem, let s = tr.pdfPage,
              s.itemID == item.id, s.revision == item.contentRevision, s.page.index == pdf.pageIndex else { return nil }
        return s.page
    }
    private var pdfTranslationRequest: PDFTranslationRequest? {
        guard pdfBilingualEnabled, let context = translationContext, let page = visiblePDFTranslationPage else { return nil }
        return PDFTranslationRequest(context: context, page: page)
    }
    private var currentPDFTranslation: PDFTranslationResult? { tr.pdfResult?.request == pdfTranslationRequest ? tr.pdfResult : nil }
    private var bilingualPDFPage: ReaderPDFTranslationPage? {
        guard pdfBilingualEnabled, let page = visiblePDFTranslationPage, !page.translatableParagraphs.isEmpty else { return nil }
        return page
    }
    private var translationStatus: ReaderTranslationStatus {
        guard bilingualEnabled else { return .idle }
        guard let service = translationService else { return .failed(.missingConnection) }
        guard !service.model.isEmpty else { return .failed(.missingModel) }
        guard let conn = tr.bilingualConnection, service.usesSameConnection(as: conn) else { return .failed(.connectionChanged) }
        guard store.selectedMaterialItem?.kind == .pdf else { return tr.webStatus }
        guard !pdfSearchActive, let page = visiblePDFTranslationPage else { return .idle }
        return page.translatableParagraphs.isEmpty ? .noText : (currentPDFTranslation?.status ?? .translating)
    }

    private func refreshTranslation(using connection: ReaderTranslationService?) {
        (tr.bilingualConnection, tr.webStatus, tr.attempt) = (bilingualEnabled ? connection : nil, .idle, UUID())
    }

    private func setBilingualReading(_ enabled: Bool) {
        interaction.readerSelectionTranslation = nil
        if store.selectedMaterialItem?.kind == .text {
            if enabled {
                plainTextPosition.offset = plainTextPosition.captureNativeOffset?() ?? plainTextPosition.offset
                plainTextPosition.openingOffset = plainTextPosition.offset
            } else { plainTextPosition.clearBilingualDocument() }
            store.updateSelection("", source: .document)
        }
        (tr.bilingualMaterialID, tr.pdfResult, tr.pdfPage) = (enabled ? store.selectedMaterialItem?.id : nil, nil, nil)
        refreshTranslation(using: enabled ? translationService : nil)
    }

    private func translatePDFPage(_ request: PDFTranslationRequest?) async {
        guard let request, !Task.isCancelled, !pdfSearchActive, pdfTranslationRequest == request,
              currentPDFTranslation?.status != .ready, !request.page.translatableParagraphs.isEmpty else { return }
        let paragraphs = request.page.translatableParagraphs
        tr.pdfResult = PDFTranslationResult(request: request, translations: currentPDFTranslation?.translations ?? [:])
        do {
            try await Task.sleep(for: .milliseconds(220))
            guard !pdfSearchActive, pdfTranslationRequest == request else { return }
            _ = try await request.context.service.translate(paragraphs.map(\.text)) { index, translation in
                guard !Task.isCancelled, self.pdfTranslationRequest == request else { return }
                self.tr.pdfResult?.translations[paragraphs[index].id] = translation
            }
            if !Task.isCancelled, pdfTranslationRequest == request { tr.pdfResult?.status = .ready }
        } catch {
            if !Task.isCancelled, pdfTranslationRequest == request { tr.pdfResult?.status = .failed(ReaderTranslationProblem(error)) }
        }
    }

    private func loadTextMaterial(_ key: TextMaterialLoadKey?) async {
        guard let key else { return textSnapshot = nil }
        if textSnapshot?.key == key, textSnapshot?.text != nil { return }
        let url = key.url, kind = key.kind
        let loaded = await Task.detached(priority: .userInitiated) { () -> (String?, [CourseDocumentPassage]) in
            guard !Task.isCancelled,
                  let data = try? CourseProjectFileWorker.readBoundedRegularFile(at: url, maximumByteCount: CourseProjectFileWorker.markdownMaximumByteCount),
                  let text = ReaderView.decodeTextMaterial(data) else { return (nil, []) }
            return (text, kind == .markdown ? CourseDocumentSearchIndex.markdownPassages(text) : [])
        }.value
        if !Task.isCancelled { textSnapshot = TextMaterialSnapshot(key: key, text: loaded.0, passages: loaded.1) }
    }

    private var visibleSelectionTranslation: ReaderSelectionTranslationRequest? {
        guard let req = interaction.readerSelectionTranslation, let material = store.selectedMaterialItem,
              readerTranslationVisible, material.id == req.selection.itemID, material.contentRevision == req.revision else { return nil }
        return req
    }

    var body: some View {
        let item = store.selectedMaterialItem
        let asked = store.markedSelectionAskThreads(forItemID: item?.id)
        let remarks = item.map { store.selectionRemarkRecords(forItemID: $0.id) } ?? []
        let request = pdfSearchActive ? nil : pdfTranslationRequest
        let loadKey = textMaterialLoadKey

        return readerPresentation(asked: asked, remarks: remarks)
            .task(id: request) { await translatePDFPage(request) }
            .task(id: loadKey) { await loadTextMaterial(loadKey) }
            .onAppear {
                html.contentRailActiveID = store.readerLocationID
                syncSelectedMaterialLocation()
            }
            .onChange(of: store.selectedMaterialItem?.url?.standardizedFileURL) { _, url in
                guard let pending = pdf.pendingRestoration, pending.materialID == store.selectedMaterialItem?.id, pending.documentURL != url else { return }
                pdf.pendingRestoration = nil
                store.consumeReaderPDFPageRequest(pending.requestID)
            }
            .onChange(of: store.selectedMaterialItem?.contentRevision) { _, _ in
                (interaction.readerSelectionTranslation, pdf.documentUnreadable, pdf.hasSelectableText) = (nil, false, nil)
                tr.bilingualPDFParagraphPositions.removeAll()
            }
            .onChange(of: store.excerptRevealRequest) { _, reveal in if reveal != nil, pdfBilingualEnabled { setBilingualReading(false) } }
            .onChange(of: store.selectedItemID) { _, _ in handleSelectedItemChange() }
            .onChange(of: store.showReader) { _, visible in if visible, textSnapshot?.text == nil { textReloadToken &+= 1 } }
            .onChange(of: readerTranslationVisible) { _, visible in if !visible { interaction.readerSelectionTranslation = nil } }
            .onChange(of: Key3(a: pdf.pageIndex, b: store.effectiveReaderSearch, c: paneState.readerSearchNavigationRequest)) { _, _ in
                interaction.readerSelectionTranslation = nil
            }
            .onChange(of: pdf.pageCount) { _, _ in refreshPDFMetadata() }
            .onChange(of: Key3(a: store.readerTargetPageIndex, b: store.readerTargetPageRequestID, c: 0)) { _, _ in
                capturePendingPDFPageRequest()
                applyPendingPDFPageIfReady()
            }
            .onChange(of: Key3(a: store.readerTargetLocationID, b: store.readerTargetLocationTitle, c: store.readerTargetLocationRequestID)) { _, _ in
                applyPendingHTMLLocationIfReady()
            }
    }

    private func syncSelectedMaterialLocation() {
        capturePendingPDFPageRequest()
        refreshPDFMetadata()
        applyPendingHTMLLocationIfReady()
    }

    private func refreshPDFMetadata() {
        syncReaderLocationTitle()
        applyPendingPDFPageIfReady()
        rebuildPDFContentRail()
    }

    private func handleSelectedItemChange() {
        html.pendingActiveCommit?.cancel()
        html = HTMLState(contentRailActiveID: store.readerLocationID)
        let isVirtualPDF = store.selectedMaterialItem?.kind == .pdf && store.selectedMaterialItem?.url == nil
        (pdf.pageIndex, pdf.pageCount, pdf.hasSelectableText, pdf.documentUnreadable) = (0, isVirtualPDF ? 1 : 0, isVirtualPDF ? true : nil, false)
        (pdf.contentRailItems, pdf.railTargetPageIndex, pdf.railHoveredPageIndex) = ([], nil, nil)
        (pdf.chapters, pdf.chapterTarget) = ([], nil)
        tr.bilingualPDFParagraphPositions.removeAll()
        setBilingualReading(false)
        syncSelectedMaterialLocation()
    }

    private func readerPresentation(asked: [SelectionAskThread], remarks: [SelectionRemarkRecord]) -> some View {
        readerPane(asked: asked, remarks: remarks)
            .overlay(alignment: .topLeading) {
                if let request = visibleSelectionTranslation {
                    ReaderSelectionTranslationAnnotation(request: request) {
                        if interaction.readerSelectionTranslation?.id == request.id { interaction.readerSelectionTranslation = nil }
                    }.id(request.id)
                }
            }
            .readerLayerVisible(!store.materialPickerPresented)
            .overlay {
                if store.materialPickerPresented {
                    ContextualContentPicker(kind: .material).overlay(alignment: .topTrailing) {
                        Button(store.ui("返回当前文稿", "Back to current document")) {
                            store.materialPickerPresented = false
                            store.focus(.reader)
                        }
                        .buttonStyle(.plain).weiBeiText(11.5).foregroundStyle(WeiBeiTheme.secondaryInk)
                        .keyboardShortcut(.cancelAction).padding(.horizontal, 16).padding(.top, 4)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if size.width > 1, size.height > 1,
                   abs(measuredPaneSize.width - size.width) > 0.5 || abs(measuredPaneSize.height - size.height) > 0.5 { measuredPaneSize = size }
            }
            .background(Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: store.appearanceMode)))
            .foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.ink(for: store.appearanceMode)))
            .animation(WeiBeiMotion.feedback, value: pdf.browseMode)
            .animation(WeiBeiMotion.visibility(pdf.hasSelectableText != false), value: pdf.hasSelectableText)
            .overlay(alignment: .top) {
                if hasReaderPaperTabs || (canShowReaderTitle && store.selectedMaterialItem != nil) {
                    let panel = ReaderTitlePanelContent(
                        title: store.currentReferenceTitle, askedCount: asked.count,
                        showsExcerpts: remarks.first != nil, showsDocumentColors: supportsImportedDocumentColorAdaptation, textScale: textScale
                    )
                    ImmersiveHoverTitleView(
                        mark: "READ", title: panel.title, appearanceMode: store.appearanceMode,
                        reorderRole: floatingTitleReorderRole, readerTabHover: hasReaderPaperTabs ? materialTabHover : nil
                    ) { readerTitleActions(asked: asked, excerpt: remarks.first, showsDocumentColors: panel.showsDocumentColors) }
                    .animation(reduceMotion ? nil : WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationSm), value: panel)
                    .padding(.horizontal, ImmersiveTitleMaterial.cornerRadius)
#if targetEnvironment(macCatalyst)
                    .modifier(CatalystReaderToolbarSurface())
                    .modifier(CatalystPaneToolbarPlacement())
#endif
                }
            }
    }

    private func readerPane(asked: [SelectionAskThread], remarks: [SelectionRemarkRecord]) -> some View {
        let availableWidth = max(measuredPaneSize.width, 1), availableHeight = max(measuredPaneSize.height, 1)
        let railOnly = ContentRailMetrics.isRailOnly(availableWidth: availableWidth, allowed: supportsContentRail)
        let bilingualPage = railOnly ? nil : bilingualPDFPage, showsBilingualPage = bilingualPage != nil && !pdfSearchActive
        return ZStack(alignment: .bottomTrailing) {
            ZStack {
                VStack(spacing: 0) {
                    readerBody(asked: asked, remarks: remarks)
#if targetEnvironment(macCatalyst)
                        .ignoresSafeArea(.container, edges: store.selectedMaterialItem == nil || store.materialPickerPresented ? [] : .top)
#endif
                }.frame(maxWidth: .infinity, maxHeight: .infinity).readerLayerVisible(!showsBilingualPage)

                if let bilingualPage, let item = store.selectedMaterialItem {
                    ReaderPDFBilingualPage(
                        page: bilingualPage, translations: currentPDFTranslation?.translations ?? [:],
                        status: translationStatus, horizontalInset: min(24, availableWidth * 0.06),
                        appearanceMode: store.appearanceMode, isActive: showsBilingualPage,
                        visibleParagraphID: Binding(
                            get: { tr.bilingualPDFParagraphPositions[bilingualPage.index] },
                            set: { if let id = $0 { tr.bilingualPDFParagraphPositions[bilingualPage.index] = id } }
                        ),
                        onSelectionChange: { text, anchor, source in
                            guard store.selectedMaterialItem?.id == item.id else { return }
                            store.updateSelection(text, source: .document, anchor: anchor, ownerTitle: pdfPageTitle(item, page: bilingualPage.index),
                                                  isEditable: false, documentAnchor: source.map { SelectionDocumentAnchor(pdf: $0) })
                        },
                        retry: { refreshTranslation(using: translationService) }
                    ).id(bilingualPage.index).readerLayerVisible(showsBilingualPage)
                }
            }.frame(width: availableWidth).frame(maxHeight: .infinity).opacity(railOnly ? 0 : 1).allowsHitTesting(!railOnly)

            if !railOnly {
                if store.selectedMaterialItem?.kind == .pdf {
                    pdfFloatingControls.padding(.trailing, 10).padding(.bottom, 12).transition(WeiBeiTransition.floating)
                }
                if !pdfBilingualEnabled, pdf.hasSelectableText == false {
                    HStack(spacing: 7) {
                        Image(systemName: "text.viewfinder").weiBeiText(12, weight: .medium)
                        Text(store.ui("未检测到可选文本层", "No selectable text layer")).weiBeiText(12, weight: .medium)
                    }
                    .foregroundStyle(WeiBeiTheme.secondaryInk).padding(.horizontal, 9).frame(height: 26)
                    .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.34), stroke: WeiBeiTheme.hairline.opacity(0.24), cornerRadius: 8)
                    .clipShape(RoundedRectangle(cornerRadius: 8)).allowsHitTesting(false).padding(.leading, 14).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).transition(WeiBeiTransition.floating)
                }
            }
        }
        .overlay(alignment: .leading) {
            if supportsContentRail {
                let isPDF = store.selectedMaterialItem?.kind == .pdf
                ContentRailView(
                    label: store.ui("文稿导航", "Document Navigation"),
                    items: isPDF ? pdf.contentRailItems : html.contentRailItems,
                    activeID: isPDF ? Self.pdfContentRailID(pageIndex: pdf.pageIndex) : html.contentRailActiveID,
                    appearanceMode: store.appearanceMode, isRailOnly: railOnly, availableWidth: availableWidth,
                    topInset: showsFloatingTitle && !railOnly ? 46 : 14, bottomInset: isPDF ? 52 : 18,
                    onActivate: { activateContentRailItem($0, railOnly: railOnly) },
                    onHover: hoverContentRailItem, motionPreference: store.motionPreference
                ).frame(width: railOnly ? min(ContentRailMetrics.railOnlyWidth, availableWidth) : availableWidth, height: availableHeight, alignment: .leading).zIndex(6)
            }
        }
        .overlay(alignment: .topTrailing) { htmlIssueIndicator }
    }

    @ViewBuilder
    private var htmlIssueIndicator: some View {
        if store.selectedMaterialItem?.kind.isWebDocument == true, !html.resourceIssues.isEmpty {
            let isOffice = store.selectedMaterialItem?.kind.isOffice == true
            let title = isOffice ? store.ui("原文位置已变化", "Source location changed") : store.ui("部分网页资源未能带入", "Some webpage resources could not be imported")
            Button { html.issueDetailsPresented.toggle() } label: { Circle().fill(.orange).frame(width: 7, height: 7).frame(width: 24, height: 24) }
                .buttonStyle(.plain).accessibilityLabel(title)
                .help(isOffice ? html.resourceIssues.joined(separator: "\n") : store.ui("部分图片、排版或交互未能加载，正文已导入。", "Some images, styles or interactions are unavailable. The document was imported."))
                .popover(isPresented: $html.issueDetailsPresented) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.headline)
                        if !isOffice {
                            Text(store.ui("正文已保存。以下配套文件未能读取，部分排版、图片或交互可能不完整：", "The document is saved. These supporting files could not be read, so some styles, images or interactions may be incomplete:"))
                        }
                        Text(html.resourceIssues.prefix(12).joined(separator: "\n")).font(.caption)
                    }.lineLimit(nil).fixedSize(horizontal: false, vertical: true).padding().frame(maxWidth: 320)
                }.padding(6)
        }
    }

    private var activeRemarkID: UUID? {
        if interaction.floatingComposerMode == .remark, let id = interaction.selectionContext?.id,
           store.selectionRemarkRecords.contains(where: { $0.id == id }) { return id }
        return store.excerptRevealRequest?.recordID
    }
    private func openAskThread(_ threadID: String, anchor: SelectionPopoverAnchor?) {
        if let uuid = UUID(uuidString: threadID) { store.openSelectionAskThread(uuid, anchor: anchor) }
    }
    private func pdfPageTitle(_ item: StudyItem, page: Int) -> String {
        let title = store.displayTitle(for: item)
        return store.ui("\(title)，第 \(page + 1) 页", "\(title), page \(page + 1)")
    }
    private func syncReaderLocationTitle() {
        guard let item = store.selectedMaterialItem else { return store.updateReaderLocationTitle(nil) }
        if item.kind.isWebDocument || item.kind == .markdown {
            if store.readerLocationTitle == nil { store.updateReaderLocationTitle(store.displayTitle(for: item)) }
            return
        }
        store.updateReaderLocationTitle(item.kind == .pdf ? pdfPageTitle(item, page: pdf.pageIndex) : store.displayTitle(for: item))
    }

    private var canShowReaderTitle: Bool {
        showsFloatingTitle && !store.materialPickerPresented && measuredPaneSize.width >= ReaderMaterialTabs.minimumPaneWidth(textScale: textScale)
    }
    private var hasReaderPaperTabs: Bool { canShowReaderTitle && store.hasReaderPaperTabs }
    private var supportsContentRail: Bool { store.selectedMaterialItem.map { $0.kind == .pdf || $0.kind.isWebDocument } ?? false }
    private var supportsImportedDocumentColorAdaptation: Bool {
        store.selectedMaterialItem.map { $0.url != nil && ($0.kind == .pdf || $0.kind.isWebDocument) } ?? false
    }

    private func activateContentRailItem(_ item: ContentRailItem, railOnly: Bool) {
        if railOnly { store.requestPaneExpansion(.reader) }
        if store.selectedMaterialItem?.kind == .pdf {
            if let page = Self.pdfPageIndex(fromContentRailID: item.id) { pdf.railTargetPageIndex = page }
        } else if store.selectedMaterialItem?.kind.isWebDocument == true {
            html.contentRailTarget = WebReaderContentRailTarget(id: item.id)
        }
    }

    private func hoverContentRailItem(_ item: ContentRailItem?) {
        guard store.selectedMaterialItem?.kind == .pdf, let item, let pageIndex = Self.pdfPageIndex(fromContentRailID: item.id),
              let url = store.selectedMaterialItem?.url, item.previewImage == nil else { return pdf.railHoveredPageIndex = nil }
        pdf.railHoveredPageIndex = pageIndex
        let selectedPath = url.standardizedFileURL.path
        PDFContentRailPreviewLoader.shared.load(url: url, pageIndex: pageIndex) { preview in
            guard store.selectedMaterialItem?.url?.standardizedFileURL.path == selectedPath, pdf.railHoveredPageIndex == pageIndex,
                  let preview, let idx = pdf.contentRailItems.firstIndex(where: { $0.id == item.id }) else { return }
            let n = pageIndex + 1
            pdf.contentRailItems[idx] = ContentRailItem(
                id: item.id, position: item.position, level: item.level,
                title: preview.title.isEmpty ? store.ui("第 \(n) 页", "Page \(n)") : preview.title,
                excerpt: preview.excerpt.isEmpty ? store.ui("扫描页；预览来自真实 PDF 页面。", "Scanned page; previewed from the real PDF page.") : preview.excerpt,
                metadata: "\(n) / \(max(pdf.pageCount, 1)) · PDF", previewImage: preview.image
            )
        }
    }

    private func rebuildPDFContentRail() {
        guard store.selectedMaterialItem?.kind == .pdf, pdf.pageCount > 0 else { return pdf.contentRailItems = [] }
        let denom = max(pdf.pageCount - 1, 1)
        pdf.contentRailItems = (0..<pdf.pageCount).map { i in
            let n = i + 1
            return ContentRailItem(
                id: Self.pdfContentRailID(pageIndex: i), position: CGFloat(i) / CGFloat(denom),
                level: (i == 0 || i == pdf.pageCount - 1) ? 1 : (n.isMultiple(of: 10) ? 2 : 4),
                title: store.ui("第 \(n) 页", "Page \(n)"),
                excerpt: store.ui("悬停以预览真实页面内容。", "Hover to preview the real page content."),
                metadata: "\(n) / \(pdf.pageCount) · PDF"
            )
        }
    }

    private func applyHTMLContentRailSections(_ sections: [WebReaderContentRailSection]) {
        html.contentRailItems = sections.map {
            ContentRailItem(id: $0.id, position: $0.position, level: $0.level, title: $0.title, excerpt: $0.excerpt, metadata: $0.metadata)
        }
        if let activeID = html.contentRailActiveID, !html.contentRailItems.contains(where: { $0.id == activeID }) {
            html.contentRailActiveID = html.contentRailItems.first?.id
        }
        applyPendingHTMLLocationIfReady()
    }

    private func applyHTMLContentRailActiveID(_ change: WebReaderContentRailActiveChange) {
        html.pendingActiveCommit?.cancel()
        html.pendingActiveCommit = nil
        let id = change.id
        if store.readerTargetLocationID != nil || store.readerTargetLocationTitle != nil {
            if change.reason == .initial || change.reason == .programmatic { return html.pendingVisibleLocation = change }
            if change.reason == .scroll {
                (html.pendingVisibleLocation, html.contentRailTarget) = (nil, nil)
                store.cancelReaderHTMLLocationTarget()
            }
        }
        if change.reason == .jump { html.pendingVisibleLocation = nil }
        if change.reason == .scroll || change.reason == .programmatic {
            if html.contentRailActiveID != id {
                html.pendingActiveCommit = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled else { return }
                    html.pendingActiveCommit = nil
                    if html.contentRailActiveID != id { html.contentRailActiveID = id }
                }
            }
        } else if html.contentRailActiveID != id {
            html.contentRailActiveID = id
        }
        guard [.initial, .scroll, .jump, .programmatic].contains(change.reason) else { return }
        store.updateReaderHTMLLocation(id: id, title: resolvedHTMLLocationTitle(id: id, explicitTitle: change.title), reason: change.reason == .jump ? "jump" : "scroll")
    }

    private func resolvedHTMLLocationTitle(id: String?, explicitTitle: String?) -> String? {
        explicitTitle ?? id.flatMap { aid in html.contentRailItems.first(where: { $0.id == aid })?.title } ?? {
            guard store.selectedMaterialItem?.kind == .docx, let id,
                  let marker = id.range(of: "#p", options: .backwards), let index = Int(id[marker.upperBound...]) else { return nil }
            return store.ui("第 \(index + 1) 段", "Paragraph \(index + 1)")
        }()
    }

    private func applyPendingHTMLLocationIfReady() {
        guard store.selectedMaterialItem?.kind.isWebDocument == true, !html.contentRailItems.isEmpty else { return }
        let reqID = store.readerTargetLocationRequestID
        let norm: (String) -> String = { $0.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).joined() }
        let targetID: String?
        if let id = store.readerTargetLocationID, store.selectedMaterialItem?.kind.isOffice == true || id.hasPrefix("html-block-") {
            targetID = id
        } else if let savedID = store.readerTargetLocationID, let saved = html.contentRailItems.first(where: { $0.id == savedID }),
                  store.readerTargetLocationTitle.map({ norm($0) == norm(saved.title) }) ?? true {
            targetID = saved.id
        } else if let title = store.readerTargetLocationTitle {
            let expected = norm(title), matches = html.contentRailItems.filter { norm($0.title) == expected }
            targetID = matches.count == 1 ? matches[0].id : nil
        } else {
            targetID = nil
        }
        guard let targetID else { return failPendingHTMLLocation(reqID) }
        if html.contentRailTarget?.requestID != reqID { html.contentRailTarget = WebReaderContentRailTarget(id: targetID, requestID: reqID) }
    }

    private func failPendingHTMLLocation(_ requestID: UUID) {
        guard store.readerTargetLocationRequestID == requestID,
              store.readerTargetLocationID != nil || store.readerTargetLocationTitle != nil else { return }
        let visible = html.pendingVisibleLocation
        (html.pendingVisibleLocation, html.contentRailTarget) = (nil, nil)
        store.failReaderHTMLLocationRequest(requestID, visibleID: visible?.id, visibleTitle: resolvedHTMLLocationTitle(id: visible?.id, explicitTitle: visible?.title))
    }

    private static func pdfContentRailID(pageIndex: Int) -> String { "pdf-page-\(max(pageIndex, 0))" }
    private static func pdfPageIndex(fromContentRailID id: String) -> Int? { id.hasPrefix("pdf-page-") ? Int(id.dropFirst(9)) : nil }

    private func readerTitleActions(asked: [SelectionAskThread], excerpt: SelectionRemarkRecord?, showsDocumentColors: Bool) -> some View {
        let adaptLabel = store.adaptImportedDocumentColors
            ? store.ui("显示导入文稿原始色彩", "Show Original Document Colors")
            : store.ui("让导入文稿跟随魏碑阅读环境", "Adapt Document to WeiBei Reading")
        let toggleColors = { withAnimation(WeiBeiMotion.appearance) { store.toggleImportedDocumentColorAdaptation() } }
        let fade = WeiBeiMotionTokens.easeOut.animation(WeiBeiMotionTokens.durationControl)
        let toolTransition: AnyTransition = reduceMotion ? .identity : .asymmetric(insertion: .opacity.animation(fade.delay(0.04)), removal: .opacity.animation(fade))
        let compactSize = ReaderMaterialTabs.compactControlSize * textScale
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ContextualContentListButton(kind: .material)
                selectionAskThreadsMenu(asked, transition: toolTransition)
                if let excerpt { ExcerptBookButton(itemID: excerpt.itemID).transition(toolTransition) }
                if showsDocumentColors {
#if targetEnvironment(macCatalyst)
                    CatalystReaderIconButton(symbol: "eyeglasses", title: adaptLabel, identifier: "reader-document-colors-button",
                                             active: store.adaptImportedDocumentColors, size: 22, action: toggleColors)
                        .transition(toolTransition)
#else
                    Button(action: toggleColors) { Image(systemName: "eyeglasses") }
                        .buttonStyle(WeiBeiIconButtonStyle(active: store.adaptImportedDocumentColors, size: 22))
                        .accessibilityLabel(Text(adaptLabel)).help(adaptLabel).transition(toolTransition)
#endif
                }
            }.fixedSize(horizontal: true, vertical: false)
            // Keep the native menu out of ViewThatFits' repeated size probes.
            // Only the chosen compact control needs a UIKit button.
            Color.clear.frame(width: compactSize, height: compactSize).overlay {
                Menu {
                    Button { store.showContextualBrowser(.material) } label: { Label(store.ui("选择其他资料", "Choose another material"), systemImage: "list.bullet") }
                    if !asked.isEmpty {
                        Button(store.ui("已问 · \(asked.count)", "Asked · \(asked.count)")) { showsAskedSelections = true }
                    }
                    if let excerpt {
                        Button { store.openExcerptBook(courseID: store.excerptCourseID(for: excerpt), at: excerpt.id) } label: {
                            Label(store.ui("本篇摘抄", "Document excerpts"), systemImage: "text.book.closed")
                        }
                    }
                    if showsDocumentColors { Button(action: toggleColors) { Label(adaptLabel, systemImage: "eyeglasses") } }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(WeiBeiIconButtonStyle(size: ReaderMaterialTabs.compactControlSize))
                    .accessibilityLabel(store.ui("阅读工具", "Reading tools")).help(store.ui("阅读工具", "Reading tools"))
            }
        }
        .weiBeiChoicePanel(isPresented: $showsAskedSelections, width: 320) {
            WeiBeiChoiceList(choices: asked.map {
                WeiBeiChoice(id: $0.id.uuidString, title: $0.selectionText.split(whereSeparator: \.isWhitespace).joined(separator: " "), detail: $0.ownerTitle)
            }, search: store.ui("搜索已问选区", "Search asked selections"), delete: { id in
                if let id = UUID(uuidString: id) {
                    if asked.count == 1 { showsAskedSelections = false }
                    store.deleteSelectionAskThread(id)
                }
            }) { id in
                showsAskedSelections = false
                if let id = UUID(uuidString: id) { store.openSelectionAskThread(id) }
            }
        }
    }

    @ViewBuilder
    private func selectionAskThreadsMenu(_ threads: [SelectionAskThread], transition: AnyTransition) -> some View {
        if !threads.isEmpty {
            Button { showsAskedSelections = true } label: {
                Text(store.ui("已问 · \(threads.count)", "Asked · \(threads.count)")).weiBeiText(12, weight: .semibold)
                    .foregroundStyle(WeiBeiTheme.accent).padding(.horizontal, 8).frame(height: 22)
                    .background(WeiBeiTheme.accentSoft, in: Capsule())
            }.buttonStyle(.plain).fixedSize(horizontal: true, vertical: false).accessibilityIdentifier("reader-asked-selections")
                .help(store.ui("打开已问选区列表", "Open asked-selection list"))
                .accessibilityLabel(store.ui("已问选区", "Asked selections")).transition(transition)
        }
    }

    private var activePDFRestorationRequest: PDFPageRestorationRequest? {
        guard let r = pdf.pendingRestoration, r.materialID == store.selectedMaterialItem?.id,
              r.documentURL == store.selectedMaterialItem?.url?.standardizedFileURL else { return nil }
        return r
    }
    private func setVisiblePDFPage(_ pageIndex: Int) {
        pdf.pageIndex = pageIndex
        guard pdf.pageCount > 0, store.selectedMaterialItem?.kind == .pdf else { return }
        store.updateReaderPageIndex(pageIndex)
        syncReaderLocationTitle()
    }
    private func applyPendingPDFPageIfReady() {
        guard let req = activePDFRestorationRequest, store.selectedMaterialItem?.kind == .pdf, pdf.pageCount > 0 else { return }
        pdf.pageIndex = PDFPageJumpPlan.resolve(targetPageIndex: req.pageIndex, pageCount: pdf.pageCount, browseMode: pdf.browseMode).pageIndex
        syncReaderLocationTitle()
    }
    private func finishPDFRestoration(_ request: PDFPageRestorationRequest, visiblePageIndex: Int?, resolution: PDFPageRestorationFinishResolution) {
        guard let pending = pdf.pendingRestoration, request.hasSameIdentity(as: pending),
              request.matches(materialID: store.selectedMaterialItem?.id, documentURL: store.selectedMaterialItem?.url, requestID: store.readerTargetPageRequestID),
              request.matches(materialID: store.readerTargetPageMaterialID, documentURL: store.readerTargetPageDocumentURL, requestID: store.readerTargetPageRequestID),
              resolution != .confirmed || visiblePageIndex == request.pageIndex else { return }
        pdf.pendingRestoration = nil
        store.consumeReaderPDFPageRequest(request.requestID)
        if let visiblePageIndex {
            pdf.pageIndex = visiblePageIndex
            store.updateReaderPageIndex(visiblePageIndex)
        }
        syncReaderLocationTitle()
    }
    private func capturePendingPDFPageRequest() {
        pdf.pendingRestoration = if let page = store.readerTargetPageIndex, let id = store.readerTargetPageMaterialID, let url = store.readerTargetPageDocumentURL {
            PDFPageRestorationRequest(pageIndex: page, requestID: store.readerTargetPageRequestID, materialID: id, documentURL: url)
        } else { nil }
    }

    private var pdfFloatingControls: some View {
        let shape = RoundedRectangle(cornerRadius: 8), exp = pdf.controlsExpanded, hov = pdf.controlsHovering
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { pdfControls(compact: false) }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 4) { pdfControls(compact: true) }
        }
        .buttonStyle(.plain).foregroundStyle(WeiBeiTheme.ink).padding(3)
        .background {
            shape.fill(.regularMaterial).opacity(exp ? 0.055 : 0.0)
                .background(shape.fill(WeiBeiTheme.paperRaised.opacity(pdfBilingualEnabled ? 1 : PDFModeChipPresentation.fillOpacity(isExpanded: exp, isHovering: hov))))
        }
        .clipShape(shape).overlay { shape.stroke(WeiBeiTheme.hairline.opacity(PDFModeChipPresentation.strokeOpacity(isExpanded: exp, isHovering: hov)), lineWidth: 1) }
        .shadow(color: WeiBeiTheme.ink.opacity(exp ? 0.045 : 0.0), radius: 7, y: 3)
        .opacity(pdfBilingualEnabled ? 1 : PDFModeChipPresentation.controlOpacity(isExpanded: exp, isHovering: hov))
        .scaleEffect(exp || reduceMotion ? 1 : 0.985, anchor: .trailing).contentShape(shape)
        .onAppear { schedulePDFControlsCollapse(after: 0.9) }
        .onHover { hovering in
            withAnimation(WeiBeiMotion.hover) { pdf.controlsHovering = hovering }
            if hovering { pdf.controlsCollapseTask?.cancel() } else { schedulePDFControlsCollapse(after: 0.28) }
        }
        .onDisappear { pdf.controlsCollapseTask?.cancel() }
    }

    @ViewBuilder
    private func pdfControls(compact: Bool) -> some View {
        if pdfBilingualEnabled {
            Button { setBilingualReading(false) } label: {
                if compact { Image(systemName: "doc.text") } else { Text(store.ui("PDF 原页", "Original PDF")) }
            }
            .weiBeiText(12, weight: .medium).padding(.horizontal, compact ? 0 : 6).frame(minWidth: 24, minHeight: 24)
            .accessibilityLabel(store.ui("PDF 原页", "Original PDF")).help(store.ui("PDF 原页", "Original PDF"))
            if translationStatus == .translating { ProgressView().controlSize(.small).accessibilityLabel(store.ui("正在翻译…", "Translating…")) }
        } else {
            let showsLabel = !compact && PDFModeChipPresentation.showsLabel(isExpanded: pdf.controlsExpanded)
            let modeLabel = pdf.browseMode.label(language: store.interfaceLanguage)
            Button {
                withAnimation(WeiBeiMotion.feedback) { pdf.browseMode = pdf.browseMode.toggled }
                schedulePDFControlsCollapse(after: 0.85, expand: true)
            } label: {
                HStack(spacing: showsLabel ? 5 : 0) {
                    Image(systemName: pdf.browseMode.systemImage).weiBeiText(12, weight: .semibold)
                    if showsLabel { Text(modeLabel).weiBeiText(12, weight: .medium) }
                }
                .foregroundStyle(pdf.browseMode == .page ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
                .padding(.horizontal, showsLabel ? 7 : 4).frame(width: showsLabel ? nil : 18, height: 24)
                .weibeiEtchedBackground(fill: WeiBeiTheme.paperInset.opacity(pdf.controlsExpanded ? 0.16 : 0.08),
                                        stroke: WeiBeiTheme.hairline.opacity(pdf.controlsExpanded ? 0.58 : 0.18), cornerRadius: 8)
                .contentShape(RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8))
                .animation(WeiBeiMotion.visibility(showsLabel), value: showsLabel)
            }
            .accessibilityLabel(Text(store.ui("切换 PDF 浏览方式，当前\(modeLabel)", "Switch PDF browsing mode. Current: \(modeLabel)")))
            .help(store.ui("切换到\(pdf.browseMode.toggled.help(language: store.interfaceLanguage))", "Switch to \(pdf.browseMode.toggled.help(language: store.interfaceLanguage))"))
        }
        if !pdf.chapters.isEmpty {
            Menu {
                ForEach(pdf.chapters) { chapter in
                    Button(String(repeating: "　", count: chapter.level) + chapter.title + "  ·  \(chapter.pageIndex + 1)") {
                        jumpToPage(chapter.pageIndex, chapter: chapter)
                    }
                }
            } label: {
                Image(systemName: "list.bullet.indent").frame(width: 24, height: 24)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel(store.ui("章节目录", "Table of contents")).help(store.ui("章节目录", "Table of contents"))
        }
        if pdf.pageCount > 1 {
            let arrows = pdf.browseMode == .page || pdfBilingualEnabled
            if arrows {
                pdfPageButton("chevron.left", shortcut: "[", label: store.ui("上一页", "Previous page"), to: PageNavigator.previous(pdf.pageIndex))
            }
            PDFPageInput(index: pdf.pageIndex, count: pdf.pageCount, label: store.ui("跳转到页码", "Go to page")) { jumpToPage($0) }
                .id(store.selectedMaterialItem?.id)
            if arrows {
                pdfPageButton("chevron.right", shortcut: "]", label: store.ui("下一页", "Next page"), to: PageNavigator.next(pdf.pageIndex, pageCount: pdf.pageCount))
            }
        }
    }

    private func jumpToPage(_ target: Int, chapter: ReaderPDFChapter? = nil) {
        guard (0..<pdf.pageCount).contains(target) else { return }
        schedulePDFControlsCollapse(after: 1.25, expand: true)
        store.recordReaderPageNavigationPoint()
        pdf.chapterTarget = chapter
        pdf.railTargetPageIndex = chapter == nil && pdf.browseMode == .scroll ? target : nil
        setVisiblePDFPage(target)
    }

    private func pdfPageButton(_ image: String, shortcut: KeyEquivalent, label: String, to target: Int) -> some View {
        Button {
            if target != pdf.pageIndex { jumpToPage(target) }
        } label: { Image(systemName: image) }
            .buttonStyle(WeiBeiIconButtonStyle(size: 22)).keyboardShortcut(shortcut, modifiers: [.command, .option])
            .accessibilityLabel(Text(label)).help(label)
    }

    private func schedulePDFControlsCollapse(after delay: TimeInterval, expand: Bool = false) {
        if expand { withAnimation(WeiBeiMotion.visibility(true)) { pdf.controlsExpanded = true } }
        pdf.controlsCollapseTask?.cancel()
        pdf.controlsCollapseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { withAnimation(WeiBeiMotion.visibility(false)) { pdf.controlsExpanded = false } }
        }
    }

    private func updateDocumentSelection(_ text: String, _ anchor: SelectionPopoverAnchor?) {
        store.updateSelection(text, source: .document, anchor: anchor)
    }

    @ViewBuilder
    private func readerBody(asked: [SelectionAskThread], remarks: [SelectionRemarkRecord]) -> some View {
        if let item = store.selectedMaterialItem {
            if let url = item.url {
                let clearHighlight = { store.clearReaderSourceHighlight() }
                let openRemark: (String, SelectionPopoverAnchor?) -> Void = { store.openSelectionRemarkRecord($0, anchor: $1) }
                switch item.kind {
                case .pdf:
                    if pdf.documentUnreadable {
                        materialReadFailure(detail: store.displayTitle(for: item), revealURL: url)
                    } else {
                        PDFReaderRepresentable(
                            url: url, contentRevision: item.contentRevision, browseMode: pdf.browseMode,
                            restorationRequest: activePDFRestorationRequest, onRestorationFinished: finishPDFRestoration,
                            search: ReaderSearchBridge(store: store, material: item), searchTargetPageIndex: store.readerSourceHighlightPageIndex,
                            appearanceMode: store.appearanceMode, adaptsDocumentColors: store.adaptImportedDocumentColors,
                            hidesHostedDocument: store.materialPickerPresented || (bilingualPDFPage != nil && !pdfSearchActive),
                            pageIndex: Binding(get: { pdf.pageIndex }, set: { page in
                                pdf.pageIndex = page
                                if activePDFRestorationRequest == nil { setVisiblePDFPage(page) }
                            }),
                            pageCount: $pdf.pageCount, railTargetPageIndex: $pdf.railTargetPageIndex,
                            askUnderlineMarks: asked.map { (id: $0.id.uuidString, text: $0.selectionText, anchor: $0.documentAnchor) },
                            onAskUnderlineActivate: openAskThread,
                            remarkMarks: remarks.map { (id: $0.id.uuidString, anchor: $0.documentAnchor, text: $0.selectionText) },
                            activeRemarkID: activeRemarkID?.uuidString, excerptRevealRequest: store.excerptRevealRequest,
                            onRemarkMarkActivate: openRemark, onSelectableTextChange: { pdf.hasSelectableText = $0 },
                            onTranslationPageChange: !pdfBilingualEnabled ? nil : { page in
                                if store.selectedMaterialItem?.id == item.id, store.selectedMaterialItem?.contentRevision == item.contentRevision, bilingualEnabled {
                                    tr.pdfPage = (item.id, item.contentRevision, page)
                                }
                            },
                            onDocumentTap: clearHighlight, onDocumentReadabilityChange: { pdf.documentUnreadable = !$0 },
                            chapterTarget: $pdf.chapterTarget, onChapters: { pdf.chapters = $0 }
                        ) { text, anchor, selectionPageIndex, documentAnchor in
                            let ownerTitle = pdfPageTitle(item, page: selectionPageIndex)
                            store.updateReaderLocationTitle(ownerTitle)
                            store.updateSelection(text, source: .document, anchor: anchor, ownerTitle: ownerTitle,
                                                  documentAnchor: documentAnchor.map { SelectionDocumentAnchor(pdf: $0) })
                        }
                    }
                case .html, .docx, .pptx:
                    makeWebReader(item: item, url: url, asked: asked, remarks: remarks, clearHighlight: clearHighlight, openRemark: openRemark)
                case .markdown, .text:
                    textOrMarkdownReaderBody(item: item, url: url, asked: asked, remarks: remarks, clearHighlight: clearHighlight, openRemark: openRemark)
                }
            } else {
                materialReadFailure(detail: store.displayTitle(for: item))
            }
        } else if store.selectedItem?.isNotebookNote == true {
            ReaderStateMessage(
                title: store.ui("当前是笔记", "This is a note"),
                detail: store.ui("阅读区只显示资料，右侧继续写作当前笔记。", "The reader shows materials only. Continue writing this note on the side."),
                systemImage: "square.and.pencil"
            )
        } else {
            ContextualContentPicker(kind: .material)
        }
    }

    private func makeWebReader(
        item: StudyItem, url: URL? = nil, html: String? = nil, htmlLoadID: UUID? = nil,
        asked: [SelectionAskThread], remarks: [SelectionRemarkRecord] = [],
        clearHighlight: @escaping () -> Void, openRemark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onPlainTextPositionChange: @escaping (Int) -> Void = { _ in }
    ) -> WebReaderRepresentable {
        WebReaderRepresentable(
            html: html, htmlLoadID: htmlLoadID, url: url, contentRevision: item.contentRevision, search: ReaderSearchBridge(store: store, material: item),
            appearanceMode: store.appearanceMode, adaptsDocumentColors: url != nil ? store.adaptImportedDocumentColors : nil,
            hidesHostedDocument: store.materialPickerPresented, onResourceIssuesChange: { self.html.resourceIssues = $0 },
            contentRailTarget: url != nil ? self.html.contentRailTarget : nil,
            selectionAskMarks: marksMemo.askJSON(for: item.id, threads: asked),
            selectionRemarkMarks: url != nil ? marksMemo.remarkJSON(for: item.id, records: remarks, activeID: activeRemarkID, revealRequest: store.excerptRevealRequest) : "[]",
            onContentRailChange: applyHTMLContentRailSections, onContentRailActiveChange: applyHTMLContentRailActiveID,
            onContentRailTargetUnavailable: { if self.html.contentRailTarget?.requestID == $0 { failPendingHTMLLocation($0) } },
            onSelectionAskMark: openAskThread, onSelectionRemarkMark: openRemark,
            onDocumentTap: clearHighlight, onPlainTextPositionChange: onPlainTextPositionChange,
            translationContext: translationContext, onTranslationStatus: { tr.webStatus = $0 },
            interfaceLanguage: store.interfaceLanguage, onSelectionChange: updateDocumentSelection
        )
    }

    @ViewBuilder
    private func textOrMarkdownReaderBody(
        item: StudyItem, url: URL, asked: [SelectionAskThread], remarks: [SelectionRemarkRecord],
        clearHighlight: @escaping () -> Void, openRemark: @escaping (String, SelectionPopoverAnchor?) -> Void
    ) -> some View {
        if let key = textMaterialLoadKey, let snapshot = textSnapshot, snapshot.key == key {
            if let text = snapshot.text {
                if item.kind == .markdown {
                    let passages = snapshot.passages
                    RichMarkdownEditorView(
                        documentID: item.id, markdown: text, command: $markdownCommand, isEditable: false,
                        markdownBaseURL: url.deletingLastPathComponent(), searchQuery: store.effectiveReaderSearch,
                        readerSearchNavigationRequest: paneState.readerSearchNavigationRequest, readerSearchRequestedIndex: paneState.readerSearchRequestedIndex,
                        readerSearchSessionID: paneState.readerSearchSessionID, readerSearchReturnRequest: paneState.readerSearchReturnRequest,
                        readerLocationID: store.readerTargetLocationID, readerLocationRequestID: store.readerTargetLocationRequestID,
                        onReaderSearchResults: ReaderSearchBridge(store: store, material: item).onResults,
                        appearanceMode: store.appearanceMode, interfaceLanguage: store.interfaceLanguage, hidesHostedDocument: store.materialPickerPresented,
                        onSelectionChange: updateDocumentSelection, onAskAgentWithSelection: updateDocumentSelection,
                        onReaderLocationApplied: { store.consumeReaderHTMLLocationRequest($0) },
                        onReaderLocationUnavailable: { reqID, idx in
                            let p = Self.markdownPassage(for: idx, in: passages)
                            store.failReaderHTMLLocationRequest(reqID, visibleID: p?.location, visibleTitle: p?.title)
                        },
                        onActiveHeadingChange: { idx in
                            if let p = Self.markdownPassage(for: idx, in: passages) { store.updateReaderHTMLLocation(id: p.location, title: p.title, reason: "scroll") }
                        },
                        onWikiLink: { store.openOrCreateWikiNote(title: $0) }, onSourceReference: { store.openSourceReference($0) }, onSearchResult: { _, _ in },
                        selectionAskMarks: marksMemo.askJSON(for: item.id, threads: asked), onSelectionAskMark: openAskThread,
                        selectionRemarkMarks: marksMemo.remarkJSON(for: item.id, records: remarks, activeID: activeRemarkID, revealRequest: store.excerptRevealRequest),
                        onSelectionRemarkMark: openRemark, translationContext: translationContext, onTranslationStatus: { tr.webStatus = $0 }
                    )
                } else {
                    let position = plainTextPosition.forMaterial(item.id)
                    if bilingualEnabled {
                        let doc = position.bilingualDocument(url: url, revision: item.contentRevision) {
                            Self.plainTextBilingualHTML(text, revision: item.contentRevision, openingOffset: position.openingOffset)
                        }
                        makeWebReader(item: item, html: doc.html, htmlLoadID: doc.id, asked: asked, clearHighlight: clearHighlight) {
                            if position.materialID == item.id { position.offset = $0 }
                        }
                    } else {
                        SelectablePlainTextReader(
                            text: text, search: ReaderSearchBridge(store: store, material: item),
                            appearanceMode: store.appearanceMode, hidesHostedDocument: store.materialPickerPresented,
                            underlineSnippets: asked.map(\.selectionText), readingPosition: position,
                            onDocumentTap: clearHighlight, onSelectionChange: updateDocumentSelection
                        )
#if !targetEnvironment(macCatalyst)
                            .padding(32)
#endif
                            .id(item.id)
                    }
                }
            } else {
                materialReadFailure(
                    title: item.kind == .markdown ? store.ui("无法读取 Markdown", "Could not read Markdown") : nil,
                    detail: item.kind == .markdown ? url.lastPathComponent : store.displayTitle(for: item)
                )
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private static func markdownPassage(for index: Int?, in passages: [CourseDocumentPassage]) -> CourseDocumentPassage? {
        guard let index else { return nil }
        if index == -1 { return passages.first { $0.location == "markdown-preamble" } }
        let prefix = passages.contains { $0.location.hasPrefix("markdown-heading-") } ? "markdown-heading-" : "markdown-block-"
        return passages.first { $0.location == "\(prefix)\(index)" }
    }

    private func materialReadFailure(title: String? = nil, detail: String, revealURL: URL? = nil) -> some View {
        ReaderStateMessage(
            title: title ?? store.ui("无法读取资料", "Could not read material"), detail: detail, systemImage: "exclamationmark.triangle",
            action: revealURL.map { url in (store.ui("在访达中显示", "Reveal in Finder"), { store.revealMaterialFileInFinder(url) }) }
        )
    }

    static let gb18030TextEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    static func decodeTextMaterial(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: ReaderView.gb18030TextEncoding)
    }

    private static func plainTextBilingualHTML(_ text: String, revision: UInt64, openingOffset: Int) -> String {
        var paragraphs = "", offset = 0, lineNumber = 1
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, _, fullRange, _ in
            let escaped = (line ?? "").replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            paragraphs += "<p data-weibei-text-offset=\"\(offset)\" data-weibei-text-line=\"\(lineNumber)\">\(escaped)</p>"
            (offset, lineNumber) = (offset + text[fullRange].utf16.count, lineNumber + 1)
        }
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;padding:50px min(50px,8vw);font:15px/1.2 ui-monospace,monospace}p{margin:0;min-height:1.2em;white-space:pre-wrap;overflow-wrap:anywhere;scroll-margin-top:50px}[data-weibei-reader-translation]{font-family:-apple-system,sans-serif}</style>
        </head><body data-weibei-plain-text data-weibei-revision="\(revision)">\(paragraphs)
        <script>(()=>{const lines=Array.from(document.querySelectorAll('p[data-weibei-text-offset]'));if(!lines.length)return;const offsetOf=l=>Number(l.dataset.weibeiTextOffset);if(\(openingOffset)>0){lines.findLast(l=>offsetOf(l)<=\(openingOffset))?.scrollIntoView({block:'start',behavior:'instant'});}let frame,lastOffset;window.addEventListener('scroll',()=>{if(frame)return;frame=requestAnimationFrame(()=>{frame=undefined;let first=0,end=lines.length;const top=Math.min(50,innerHeight/2);while(first<end){const m=(first+end)>>1;if(lines[m].getBoundingClientRect().bottom<=top)first=m+1;else end=m;}const offset=offsetOf(lines[Math.min(first,lines.length-1)]);if(offset===lastOffset)return;lastOffset=offset;const loadToken=document.querySelector('meta[name="weibei-reader-load-token"]')?.content;window.webkit.messageHandlers.plainTextPosition.postMessage({offset,loadToken});});},{passive:true});})();</script>
        </body></html>
        """
    }
}

struct WebReaderContentRailSection: Hashable { var id: String, position: CGFloat, level: Int, title: String, excerpt: String, metadata: String }
struct WebReaderContentRailTarget: Equatable { var id: String, requestID = UUID() }
enum WebReaderContentRailEventReason: String { case initial, resize, mutation, scroll, jump, programmatic, unknown }
struct WebReaderContentRailActiveChange {
    var id: String?
    var title: String? = nil
    var reason: WebReaderContentRailEventReason
}

struct ReaderPDFChapter: Equatable, Identifiable, Sendable {
    let id: Int
    let title: String
    let level: Int
    let pageIndex: Int
    let point: CGPoint

    static func read(_ document: PDFDocument) -> [Self] {
        guard let root = document.outlineRoot else { return [] }
        var chapters: [Self] = []
        var visited = Set<ObjectIdentifier>()
        func visit(_ parent: PDFOutline, depth: Int) {
            guard visited.insert(ObjectIdentifier(parent)).inserted else { return }
            for index in 0..<parent.numberOfChildren {
                guard let node = parent.child(at: index) else { continue }
                let title = node.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let start = chapters.count
                if !title.isEmpty, let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination,
                   let page = destination.page, page.document === document {
                    let position = document.index(for: page)
                    if (0..<document.pageCount).contains(position) {
                        chapters.append(Self(id: start, title: title, level: depth, pageIndex: position, point: destination.point))
                    }
                }
                let hasDestination = chapters.count > start
                visit(node, depth: depth + (title.isEmpty ? 0 : 1))
                // A section without its own destination opens its first navigable child.
                if !title.isEmpty, !hasDestination, chapters.count > start {
                    let child = chapters[start]
                    chapters.insert(Self(id: chapters.count, title: title, level: depth, pageIndex: child.pageIndex, point: child.point), at: start)
                }
            }
        }
        visit(root, depth: 0)
        return chapters
    }
}

private struct PDFPageInput: View {
    let index: Int
    let count: Int
    let label: String
    let jump: (Int) -> Void
    @State private var input = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("1–\(count)", text: $input)
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .focused($focused).onAppear { focused = true }
                    .foregroundStyle(!input.isEmpty && PDFPageJumpPlan.inputIndex(input, count: count) == nil ? Color.red : WeiBeiTheme.ink)
                    .onSubmit {
                        guard let page = PDFPageJumpPlan.inputIndex(input, count: count) else { focused = true; return }
                        editing = false
                        jump(page)
                    }
                    .weiBeiOnExitCommand { editing = false }
                    .onChange(of: focused) { _, active in if !active { editing = false } }
            } else {
                Button(PageNavigator.display(index, pageCount: count)) { input = ""; editing = true }
                    .foregroundStyle(WeiBeiTheme.secondaryInk)
            }
        }
        .weiBeiText(12, weight: .medium, design: .monospaced)
        .frame(minWidth: 48, idealWidth: 64, maxWidth: 92, minHeight: 24)
        .accessibilityLabel(label).help(label)
    }
}

struct PDFPageJumpPlan: Equatable {
    static func inputIndex(_ input: String, count: Int) -> Int? {
        guard let number = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)), number > 0, number <= count else { return nil }
        return number - 1
    }

    var browseMode: PDFBrowseMode, pageIndex: Int, railTargetPageIndex: Int?
    static func resolve(targetPageIndex: Int, pageCount: Int, browseMode: PDFBrowseMode) -> PDFPageJumpPlan {
        let resolved = min(max(targetPageIndex, 0), max(pageCount - 1, 0))
        return PDFPageJumpPlan(browseMode: browseMode, pageIndex: resolved, railTargetPageIndex: browseMode == .scroll ? resolved : nil)
    }
}

struct PDFPageRestorationRequest: Equatable {
    var pageIndex: Int, requestID: UUID, materialID: String, documentURL: URL
    init(pageIndex: Int, requestID: UUID, materialID: String, documentURL: URL) {
        (self.pageIndex, self.requestID, self.materialID, self.documentURL) = (pageIndex, requestID, materialID, documentURL.standardizedFileURL)
    }
    func resolved(pageCount: Int) -> PDFPageRestorationRequest {
        PDFPageRestorationRequest(pageIndex: min(max(pageIndex, 0), max(pageCount - 1, 0)), requestID: requestID, materialID: materialID, documentURL: documentURL)
    }
    func matches(materialID: String?, documentURL: URL?, requestID: UUID) -> Bool {
        self.requestID == requestID && self.materialID == materialID && self.documentURL == documentURL?.standardizedFileURL
    }
    func hasSameIdentity(as other: PDFPageRestorationRequest) -> Bool {
        matches(materialID: other.materialID, documentURL: other.documentURL, requestID: other.requestID)
    }
}

struct PDFDocumentLoadIdentity: Equatable {
    var documentIdentifier: ObjectIdentifier, generation: Int, documentURL: URL
    init(documentIdentifier: ObjectIdentifier, generation: Int, documentURL: URL) {
        (self.documentIdentifier, self.generation, self.documentURL) = (documentIdentifier, generation, documentURL.standardizedFileURL)
    }
}

enum PDFPageRestorationAttemptResolution: Equatable { case jump, confirm, abandon }
enum PDFPageRestorationFinishResolution: Equatable { case confirmed, abandoned }

struct PDFPageRestorationAttemptState: Equatable {
    private(set) var requestID: UUID?, loadIdentity: PDFDocumentLoadIdentity?, attemptCount = 0
    mutating func resolve(requestID: UUID, loadIdentity: PDFDocumentLoadIdentity, currentPageIndex: Int, targetPageIndex: Int, userInitiated: Bool) -> PDFPageRestorationAttemptResolution {
        if self.requestID != requestID || self.loadIdentity != loadIdentity {
            (self.requestID, self.loadIdentity, attemptCount) = (requestID, loadIdentity, 0)
        }
        if userInitiated { return .abandon }
        if currentPageIndex == targetPageIndex { return .confirm }
        guard attemptCount < 2 else { return .abandon }
        attemptCount += 1
        return .jump
    }
    mutating func reset() { (requestID, loadIdentity, attemptCount) = (nil, nil, 0) }
}

enum PDFPageRestorationEventResolution: Equatable {
    case publish, retry, confirm, ignore
    static func resolve(activeRequest: PDFPageRestorationRequest?, requestAtEvent: PDFPageRestorationRequest?, reportedPageIndex: Int, pageCount: Int) -> PDFPageRestorationEventResolution {
        guard (0..<pageCount).contains(reportedPageIndex) else { return .ignore }
        guard let requestAtEvent else { return activeRequest == nil ? .publish : .ignore }
        guard let activeRequest, activeRequest.hasSameIdentity(as: requestAtEvent) else { return .ignore }
        return reportedPageIndex == activeRequest.resolved(pageCount: pageCount).pageIndex ? .confirm : .retry
    }
}

enum PDFBrowseMode: String, CaseIterable, Identifiable {
    case scroll, page
    var id: String { rawValue }
    var systemImage: String { self == .scroll ? "arrow.up.and.down" : "rectangle.portrait" }
    var toggled: PDFBrowseMode { self == .scroll ? .page : .scroll }
    func label(language: WeiBeiInterfaceLanguage) -> String { self == .scroll ? language.text("滚动", "Scroll") : language.text("翻页", "Page") }
    func help(language: WeiBeiInterfaceLanguage) -> String {
        self == .scroll ? language.text("连续滚动浏览 PDF", "continuous PDF scrolling") : language.text("单页翻页浏览 PDF", "single-page PDF browsing")
    }
}

struct ReaderSearchBridge {
    var query = "", navigationRequest = 0, requestedIndex = 0, sessionID = 0, returnRequest = 0
    var onResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
}

extension ReaderSearchBridge {
    @MainActor
    init(store: WorkspaceStore, material: StudyItem) {
        let pane = store.paneState, id = material.id, revision = material.contentRevision
        let session = pane.readerSearchSessionID, navigation = pane.readerSearchNavigationRequest, back = pane.readerSearchReturnRequest
        self.init(query: store.effectiveReaderSearch, navigationRequest: navigation, requestedIndex: pane.readerSearchRequestedIndex,
                  sessionID: session, returnRequest: back) { [weak store] query, results, index in
            // Native readers can report synchronously from a SwiftUI update.
            DispatchQueue.main.async {
                guard let store, let current = store.selectedMaterialItem, current.id == id, current.contentRevision == revision,
                      ReaderSearch.cleaned(store.readerSearch) == query, pane.readerSearchSessionID == session,
                      pane.readerSearchNavigationRequest == navigation, pane.readerSearchReturnRequest == back else { return }
                pane.adoptReaderSearchResults(results, reportedIndex: index, query: query, materialID: id)
            }
        }
    }
}

private struct ReaderSearchCursor {
    struct Step { let query: String, queryChanged: Bool, navigated: Bool, returned: Bool, sessionChanged: Bool }
    var query = "", navigationRequest = 0, sessionID = 0, returnRequest = 0, resultIndex = -1

    mutating func advance(query rawQuery: String, navigationRequest: Int?, sessionID: Int?, returnRequest: Int?, extraChange: Bool = false, force: Bool = false) -> Step? {
        let cleaned = ReaderSearch.cleaned(rawQuery), queryChanged = cleaned != query || extraChange
        let navigated = navigationRequest.map { $0 != self.navigationRequest } ?? false
        let returned = returnRequest.map { $0 != self.returnRequest } ?? false
        guard force || queryChanged || navigated || returned else { return nil }
        let sessionChanged = sessionID.map { $0 != self.sessionID } ?? false
        if let sessionID { self.sessionID = sessionID }
        if let returnRequest { self.returnRequest = returnRequest }
        if let navigationRequest { self.navigationRequest = navigationRequest }
        query = cleaned
        if queryChanged || returned { resultIndex = -1 }
        return Step(query: cleaned, queryChanged: queryChanged, navigated: navigated, returned: returned, sessionChanged: sessionChanged)
    }

    @discardableResult
    mutating func select(_ requestedIndex: Int, count: Int) -> Int {
        resultIndex = min(max(0, requestedIndex), max(0, count - 1))
        return resultIndex
    }
}

private func disablePDFAccessibilityTree(_ view: PDFView) {
#if !targetEnvironment(macCatalyst)
    PDFReaderOpenSafety.disableAccessibilityTree(on: view)
#endif
}

struct PDFReaderRepresentable: ReaderPlatformRepresentable {
    var url: URL, contentRevision: UInt64 = 0, browseMode: PDFBrowseMode
    var restorationRequest: PDFPageRestorationRequest?
    var onRestorationFinished: (PDFPageRestorationRequest, Int?, PDFPageRestorationFinishResolution) -> Void
    var search = ReaderSearchBridge(), searchTargetPageIndex: Int?
    var appearanceMode: WeiBeiAppearanceMode, adaptsDocumentColors: Bool, hidesHostedDocument = false
    @Binding var pageIndex: Int
    @Binding var pageCount: Int
    @Binding var railTargetPageIndex: Int?
    var underlineSnippets: [String] = []
    var askUnderlineMarks: [(id: String, text: String, anchor: SelectionDocumentAnchor?)] = []
    var onAskUnderlineActivate: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var remarkMarks: [(id: String, anchor: SelectionDocumentAnchor?, text: String)] = []
    var activeRemarkID: String?, excerptRevealRequest: ExcerptRevealRequest?
    var onRemarkMarkActivate: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onSelectableTextChange: (Bool?) -> Void = { _ in }
    var onTranslationPageChange: ((ReaderPDFTranslationPage) -> Void)?
    var onDocumentTap: () -> Void = {}, onDocumentReadabilityChange: (Bool) -> Void = { _ in }
    var chapterTarget: Binding<ReaderPDFChapter?> = .constant(nil)
    var onChapters: ([ReaderPDFChapter]) -> Void = { _ in }
    var onSelectionChange: (String, SelectionPopoverAnchor?, Int, PDFSelectionAnchor?) -> Void
    private var customAccent: WeiBeiAccentColor? { WeiBeiThemeRuntime.customAccent }

    func makeCoordinator() -> Coordinator {
        Coordinator(pageIndex: $pageIndex, pageCount: $pageCount, onSelectableTextChange: onSelectableTextChange,
                    onSelectionChange: onSelectionChange, onAskUnderlineActivate: onAskUnderlineActivate, onRemarkMarkActivate: onRemarkMarkActivate)
    }

    func platformSizeThatFits(_ proposal: ProposedViewSize, view: ReaderPDFView, context: Context) -> CGSize? { proposedFillSize(proposal, view: view) }

    private func configureQuietScrollers(in view: ReaderPDFView, flash: Bool) {
        DispatchQueue.main.async {
            WeiBeiQuietScrollers.configureRecursively(in: view, hasVerticalScroller: true, hasHorizontalScroller: false)
            if flash { WeiBeiQuietScrollers.flashRecursively(in: view, repeatCount: 2) }
        }
    }

    func makePlatformView(context: Context) -> ReaderPDFView {
        let view = ReaderPDFView(), c = context.coordinator
        (view.autoScales, view.displayDirection, view.backgroundColor) = (true, .vertical, WeiBeiNativePalette.paper(for: appearanceMode))
        disablePDFAccessibilityTree(view)
        view.configureDocumentColorAdaptation(enabled: adaptsDocumentColors, appearanceMode: appearanceMode)
        configureQuietScrollers(in: view, flash: true)
        c.observe(view)
        view.reportCurrentSelection = { [weak c, weak view] in if let view { c?.reportCurrentSelection(in: view) } }
        view.handleAskUnderlineHover = { [weak c, weak view] point in
            guard let view else { return }
            c?.handleAskUnderlineHover(at: point, in: view)
            c?.handleRemarkMarkHover(at: point, in: view)
        }
        view.handleAskUnderlineClick = { [weak c, weak view] point in view.flatMap { c?.handleSelectionMarkClick(at: point, in: $0) } ?? false }
        view.handleTapInDocument = { [weak c] in c?.onDocumentTap() }
        view.onUserScroll = { [weak c, weak view] in if let view { c?.cancelRestorationForUserScroll(in: view) } }
        return view
    }

    func updatePlatformView(_ view: ReaderPDFView, context: Context) {
        let c = context.coordinator, paletteChanged = c.sync(from: self)
        (view.isHidden, view.backgroundColor) = (hidesHostedDocument, WeiBeiNativePalette.paper(for: appearanceMode))
        view.configureDocumentColorAdaptation(enabled: adaptsDocumentColors, appearanceMode: appearanceMode)

        // ReaderView resets the previous document in its change handlers.
        // Writing bindings here would invalidate the view during its own update.
        let normalizedURL = url.standardizedFileURL
        if c.loadedURL != normalizedURL {
            c.load(normalizedURL, revision: contentRevision, initialPage: 0, in: view)
        } else if c.loadedRevision != contentRevision {
            c.load(normalizedURL, revision: contentRevision, initialPage: pageIndex, in: view)
        }

        let mode: PDFDisplayMode = browseMode == .scroll ? .singlePageContinuous : .singlePage
        let modeChanged = view.displayMode != mode
        if modeChanged { (view.displayMode, view.autoScales) = (mode, true) }
        if browseMode == .page, let page = view.document?.page(at: min(pageIndex, max(pageCount - 1, 0))), view.currentPage != page { view.go(to: page) }
        if let target = railTargetPageIndex, let page = view.document?.page(at: min(max(target, 0), max(pageCount - 1, 0))) {
            view.go(to: page)
            DispatchQueue.main.async { if railTargetPageIndex == target { railTargetPageIndex = nil } }
        }

        if let target = chapterTarget.wrappedValue, let page = view.document?.page(at: target.pageIndex) {
            view.go(to: PDFDestination(page: page, at: target.point))
            DispatchQueue.main.async {
                if chapterTarget.wrappedValue == target { chapterTarget.wrappedValue = nil }
            }
        }
        c.applyRestorationIfNeeded(in: view)
        c.applySearch(search.query, targetPageIndex: searchTargetPageIndex, in: view, navigationRequest: search.navigationRequest,
                      requestedIndex: search.requestedIndex, sessionID: search.sessionID, returnRequest: search.returnRequest)
        c.applyAskUnderlines(askUnderlineMarks.isEmpty ? underlineSnippets.map { (id: "", text: $0, anchor: nil) } : askUnderlineMarks, in: view)
        c.applyRemarkMarks(remarkMarks, in: view)
        c.setActiveRemark(activeRemarkID, in: view)
        c.revealRemark(excerptRevealRequest, in: view)
        c.updateTranslation(in: view, onPage: onTranslationPageChange)
        if paletteChanged { c.refreshAccent(in: view) }
        configureQuietScrollers(in: view, flash: modeChanged)
    }

    static func dismantlePlatformView(_ view: ReaderPDFView, coordinator: Coordinator) {
        coordinator.suspend()
        (view.reportCurrentSelection, view.onUserScroll) = (nil, nil)
    }

    final class Coordinator: NSObject {
        private struct SearchHit { let selection: PDFSelection?, pageIndex: Int, ocrLineIndex: Int?, bounds: CGRect, preview: String, matchRange: NSRange }

        var pageIndex: Binding<Int>, pageCount: Binding<Int>
        var onSelectableTextChange: (Bool?) -> Void
        var onSelectionChange: (String, SelectionPopoverAnchor?, Int, PDFSelectionAnchor?) -> Void
        var onAskUnderlineActivate: (String, SelectionPopoverAnchor?) -> Void
        var onRemarkMarkActivate: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
        var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
        var onDocumentTap: () -> Void = {}, onDocumentReadabilityChange: (Bool) -> Void = { _ in }
        var onChapters: ([ReaderPDFChapter]) -> Void = { _ in }
        var onRestorationFinished: (PDFPageRestorationRequest, Int?, PDFPageRestorationFinishResolution) -> Void = { _, _, _ in }
        var appearanceMode: WeiBeiAppearanceMode = .paper, customAccent: WeiBeiAccentColor?
        var remarkHits: [PDFRemarkMarkHit] = [], hoveredRemarkRecordID: String?, activeRemarkRecordID: String?
        var lastExcerptRevealRequestID: UUID?, lastAppliedRemarkMarkSignature: String?, loadedRevision: UInt64 = 0
        private(set) var loadedURL: URL?

        private var onTranslationPageChange: ((ReaderPDFTranslationPage) -> Void)?, lastTranslationPage: Int?
        private weak var observedView: PDFView?
        private var notificationObservers: [NSObjectProtocol] = [], eventMonitor: Any?, selectionWork: DispatchWorkItem?
        private var nativeTextPageIndexes: Set<Int> = [], ocrPagesByPageIndex: [Int: PDFOCRPage] = [:]
        private var visibleOCROverlays: [PDFPage: ReaderPDFOCRPageHost] = [:]
        private let ocrQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .userInitiated
            return queue
        }()
        private var ocrDocument: PDFDocument?, pendingOCR: [Int: BlockOperation] = [:], lastOCRInteractionAt: TimeInterval = 0
        private var ocrHighlightedLinesByPageIndex: [Int: Set<Int>] = [:], searchCursor = ReaderSearchCursor(), searchHits: [SearchHit] = []
        private var searchOrigin: PDFDestination?, searchPublication = 0, lastSearchTargetPageIndex: Int?, loadGeneration = 0
        private var lastAppliedAskUnderlineMarks: [(id: String, text: String, anchor: SelectionDocumentAnchor?)] = []
        private var askUnderlineHits: [(threadID: String, pageIndex: Int, hitBounds: CGRect)] = [], hoveredAskThreadID: String?
        private var selectionReportGate = PDFSelectionReportGate(), lastPointerInView: CGPoint?
        private var restorationRequest: PDFPageRestorationRequest?, restorationConfirmationWork: DispatchWorkItem?
        private var restorationAttemptState = PDFPageRestorationAttemptState(), selectionAnnotations: [String: [PDFAnnotation]] = [:]
        private let askUnderlineMarker = "weibei-selection-ask", askUnderlineHoverMarker = "weibei-selection-ask-hover"

        init(pageIndex: Binding<Int>, pageCount: Binding<Int>, onSelectableTextChange: @escaping (Bool?) -> Void,
             onSelectionChange: @escaping (String, SelectionPopoverAnchor?, Int, PDFSelectionAnchor?) -> Void,
             onAskUnderlineActivate: @escaping (String, SelectionPopoverAnchor?) -> Void,
             onRemarkMarkActivate: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in }) {
            (self.pageIndex, self.pageCount, self.onSelectableTextChange) = (pageIndex, pageCount, onSelectableTextChange)
            (self.onSelectionChange, self.onAskUnderlineActivate, self.onRemarkMarkActivate) = (onSelectionChange, onAskUnderlineActivate, onRemarkMarkActivate)
        }
        deinit { suspend() }

        func addSelectionAnnotation(_ annotation: PDFAnnotation, to page: PDFPage, marker: String) {
            annotation.userName = marker
            page.addAnnotation(annotation)
            selectionAnnotations[marker, default: []].append(annotation)
        }
        func removeSelectionAnnotations(marked marker: String) {
            for a in selectionAnnotations.removeValue(forKey: marker) ?? [] { a.page?.removeAnnotation(a) }
        }

        func refreshAccent(in view: PDFView) {
            let accent = WeiBeiNativePalette.accent(for: appearanceMode)
            let colors = [askUnderlineMarker: accent.withAlphaComponent(0.92), askUnderlineHoverMarker: accent.withAlphaComponent(0.12),
                          Self.remarkMarkMarker: accent, Self.remarkMarkHoverMarker: accent.withAlphaComponent(0.14)]
            var changedPages: Set<PDFPage> = []
            for (marker, annotations) in selectionAnnotations {
                guard let color = colors[marker] else { continue }
                for a in annotations {
                    a.color = color
                    if marker == Self.remarkMarkMarker { a.setValue(color, forAnnotationKey: .interiorColor) }
                    if let page = a.page { changedPages.insert(page) }
                }
            }
            changedPages.forEach(view.annotationsChanged(on:))
            let selection = WeiBeiNativePalette.selectionFill(for: appearanceMode)
            view.currentSelection?.color = selection
            if view.highlightedSelections?.isEmpty == false {
                view.highlightedSelections = nil
                applySearchHighlights(in: view)
            }
            visibleOCROverlays.values.forEach { $0.content?.applySelectionTint(selection) }
        }

        private func cancelRestorationConfirmation() {
            restorationConfirmationWork?.cancel()
            restorationConfirmationWork = nil
        }

        func suspend() {
            loadGeneration += 1
            ocrQueue.cancelAllOperations()
            pendingOCR.removeAll()
            selectionWork?.cancel()
            cancelRestorationConfirmation()
            removeObservers()
        }

        func sync(from parent: PDFReaderRepresentable) -> Bool {
            let paletteChanged = appearanceMode != parent.appearanceMode || customAccent != parent.customAccent
            (pageIndex, pageCount, appearanceMode, customAccent) = (parent.$pageIndex, parent.$pageCount, parent.appearanceMode, parent.customAccent)
            (onSelectableTextChange, onSelectionChange, onSearchResults) = (parent.onSelectableTextChange, parent.onSelectionChange, parent.search.onResults)
            (onAskUnderlineActivate, onRemarkMarkActivate, onDocumentTap) = (parent.onAskUnderlineActivate, parent.onRemarkMarkActivate, parent.onDocumentTap)
            onChapters = parent.onChapters
            (onDocumentReadabilityChange, onRestorationFinished) = (parent.onDocumentReadabilityChange, parent.onRestorationFinished)
            if restorationRequest != parent.restorationRequest {
                cancelRestorationConfirmation()
                restorationRequest = parent.restorationRequest
                restorationAttemptState.reset()
            }
            return paletteChanged
        }

        private func activeRestorationContext(in view: PDFView) -> (document: PDFDocument, request: PDFPageRestorationRequest, loadIdentity: PDFDocumentLoadIdentity, currentPageIndex: Int)? {
            guard let doc = view.document, doc.pageCount > 0, let req = restorationRequest?.resolved(pageCount: doc.pageCount),
                  req.documentURL == loadedURL, let id = currentLoadIdentity(for: doc), let page = view.currentPage else { return nil }
            return (doc, req, id, doc.index(for: page))
        }

        func applyRestorationIfNeeded(in view: PDFView) {
            guard let ctx = activeRestorationContext(in: view), let targetPage = ctx.document.page(at: ctx.request.pageIndex) else { return }
            let action = restorationAttemptState.resolve(requestID: ctx.request.requestID, loadIdentity: ctx.loadIdentity,
                                                         currentPageIndex: ctx.currentPageIndex, targetPageIndex: ctx.request.pageIndex, userInitiated: false)
            if action == .abandon { return finishRestoration(ctx.request, visiblePageIndex: ctx.currentPageIndex, resolution: .abandoned) }
            if action == .jump { view.go(to: targetPage) }
            scheduleRestorationConfirmation(ctx.request, document: ctx.document, loadIdentity: ctx.loadIdentity, in: view)
        }

        private func scheduleRestorationConfirmation(_ request: PDFPageRestorationRequest, document: PDFDocument, loadIdentity: PDFDocumentLoadIdentity, in view: PDFView) {
            guard restorationConfirmationWork == nil else { return }
            let work = DispatchWorkItem { [weak self, weak view] in
                guard let self, let active = self.restorationRequest, active.hasSameIdentity(as: request),
                      self.currentLoadIdentity(for: document) == loadIdentity else { return }
                self.restorationConfirmationWork = nil
                guard let view, view.document === document, document.pageCount > 0, let page = view.currentPage else { return }
                let resolved = active.resolved(pageCount: document.pageCount)
                guard document.index(for: page) == resolved.pageIndex else { return self.applyRestorationIfNeeded(in: view) }
                self.finishRestoration(resolved, visiblePageIndex: resolved.pageIndex, resolution: .confirmed)
            }
            restorationConfirmationWork = work
            DispatchQueue.main.async(execute: work)
        }

        func cancelRestorationForUserScroll(in view: PDFView) {
            guard let ctx = activeRestorationContext(in: view),
                  restorationAttemptState.resolve(requestID: ctx.request.requestID, loadIdentity: ctx.loadIdentity,
                                                  currentPageIndex: ctx.currentPageIndex, targetPageIndex: ctx.request.pageIndex, userInitiated: true) == .abandon else { return }
            finishRestoration(ctx.request, visiblePageIndex: nil, resolution: .abandoned)
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.document === ctx.document, self.currentLoadIdentity(for: ctx.document) == ctx.loadIdentity,
                      let stable = view.currentPage else { return }
                (self.pageCount.wrappedValue, self.pageIndex.wrappedValue) = (ctx.document.pageCount, ctx.document.index(for: stable))
            }
        }

        private func finishRestoration(_ request: PDFPageRestorationRequest, visiblePageIndex: Int?, resolution: PDFPageRestorationFinishResolution) {
            guard restorationRequest?.hasSameIdentity(as: request) == true else { return }
            cancelRestorationConfirmation()
            restorationRequest = nil
            restorationAttemptState.reset()
            onRestorationFinished(request, visiblePageIndex, resolution)
        }

        private func currentLoadIdentity(for document: PDFDocument) -> PDFDocumentLoadIdentity? {
            loadedURL.map { PDFDocumentLoadIdentity(documentIdentifier: ObjectIdentifier(document), generation: loadGeneration, documentURL: $0) }
        }

        private func runForCurrentLoad<T>(generation: Int, in view: PDFView, work: @escaping () -> T, apply: @escaping (Coordinator, PDFView, T) -> Void) {
            DispatchQueue.global(qos: .userInitiated).async {
                let value = work()
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view, self.loadGeneration == generation else { return }
                    apply(self, view, value)
                }
            }
        }

        func load(_ url: URL, revision: UInt64, initialPage: Int, in view: PDFView) {
            cancelRestorationConfirmation()
            restorationAttemptState.reset()
            loadGeneration += 1
            let generation = loadGeneration, normalizedURL = url.standardizedFileURL
            (loadedURL, loadedRevision, lastTranslationPage, nativeTextPageIndexes) = (normalizedURL, revision, nil, [])
            selectionWork?.cancel()
            ocrQueue.cancelAllOperations()
            pendingOCR.removeAll()
            ocrDocument = nil
            view.document = nil
            (visibleOCROverlays, ocrPagesByPageIndex, ocrHighlightedLinesByPageIndex) = ([:], [:], [:])
            searchPublication &+= 1
            (searchHits, searchCursor.resultIndex, searchCursor.query, searchOrigin, lastSearchTargetPageIndex) = ([], -1, "", nil, nil)
            (lastAppliedAskUnderlineMarks, lastAppliedRemarkMarkSignature, remarkHits, hoveredRemarkRecordID, askUnderlineHits, hoveredAskThreadID) = ([], nil, [], nil, [], nil)
            selectionAnnotations.removeAll()

            runForCurrentLoad(generation: generation, in: view, work: {
                let doc = PDFDocument(url: normalizedURL), isReadable = doc.map { !$0.isLocked } ?? false
                let inspection = isReadable ? PDFDocument(url: normalizedURL) : nil
                return (doc, inspection, isReadable, isReadable && (doc?.page(at: 0).map(PDFReaderOpenSafety.pageHasNativeText) ?? false))
            }) { c, view, loaded in
                guard c.loadedURL == normalizedURL else { return }
                let (doc, inspection, isReadable, firstHasText) = loaded
                c.onChapters([])
                c.onDocumentReadabilityChange(isReadable)
                disablePDFAccessibilityTree(view)
                c.ocrDocument = doc?.allowsCopying == true ? inspection : nil
                view.pageOverlayViewProvider = c.ocrDocument == nil ? nil : c
                view.document = doc
                disablePDFAccessibilityTree(view)
                view.autoScales = true
                c.pageCount.wrappedValue = doc?.pageCount ?? 0
                if c.restorationRequest == nil {
                    let page = min(initialPage, max((doc?.pageCount ?? 0) - 1, 0))
                    if page > 0, let p = doc?.page(at: page) { view.go(to: p) }
                    c.pageIndex.wrappedValue = page
                }
                if firstHasText { c.nativeTextPageIndexes = [0] }
                c.applyRestorationIfNeeded(in: view)
                c.updateSelectableTextState(in: view)
                if let inspection { c.finishLoadOffMain(document: inspection, generation: generation, in: view) }
                c.reportTranslationPage(in: view)
                if !c.searchCursor.query.isEmpty { c.applySearch(c.searchCursor.query, targetPageIndex: c.lastSearchTargetPageIndex, in: view, force: true) }
                WeiBeiQuietScrollers.flashRecursively(in: view, repeatCount: 2)
            }
        }

        private func finishLoadOffMain(document: PDFDocument, generation: Int, in view: PDFView) {
            ocrQueue.addOperation { [weak self, weak view] in
                let chapters = ReaderPDFChapter.read(document)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.onChapters(chapters)
                }
                let nativeIndexes = PDFReaderOpenSafety.nativeTextPageIndexes(in: document)
                let prefetch = PDFReaderOpenSafety.ocrCandidatePageIndexes(in: document)
                DispatchQueue.main.async {
                    guard let self, let view, self.loadGeneration == generation else { return }
                    self.nativeTextPageIndexes = nativeIndexes
                    for index in prefetch { self.requestOCR(for: index, in: view, visible: false) }
                    self.updateSelectableTextState(in: view)
                    self.reportTranslationPage(in: view)
                }
            }
        }

        private func requestOCR(for index: Int, in view: PDFView, visible: Bool) {
            guard let document = ocrDocument, ocrPagesByPageIndex[index] == nil else { return }
            if let pending = pendingOCR[index] {
                if visible { pending.queuePriority = .high }
                return
            }
            let generation = loadGeneration, operation = BlockOperation()
            operation.queuePriority = visible ? .high : .low
            operation.addExecutionBlock { [weak self, weak view, weak operation] in
                guard let operation, !operation.isCancelled, let page = document.page(at: index) else { return }
                let result = PDFOCRTextExtractor.supplementalText(from: page, pageIndex: index)
                DispatchQueue.main.async {
                    guard let self, let view, self.loadGeneration == generation, self.pendingOCR[index] === operation else { return }
                    self.pendingOCR.removeValue(forKey: index)
                    switch result {
                    case let .text(text):
                        self.ocrPagesByPageIndex[index] = text
                        if let page = view.document?.page(at: index), let host = self.visibleOCROverlays[page] { self.installOCR(text, for: page, in: host) }
                        if self.lastTranslationPage == index { self.lastTranslationPage = nil }
                        if !self.searchCursor.query.isEmpty { self.applySearch(self.searchCursor.query, targetPageIndex: self.lastSearchTargetPageIndex, in: view, force: true) }
                    case .empty: self.ocrPagesByPageIndex[index] = PDFOCRPage(pageIndex: index, lines: [])
                    case .failed: break
                    }
                    self.updateSelectableTextState(in: view)
                    self.reportTranslationPage(in: view)
                }
            }
            pendingOCR[index] = operation
            ocrQueue.addOperation(operation)
        }

        private func updateSelectableTextState(in view: PDFView) {
            guard let doc = view.document, let page = view.currentPage else { return onSelectableTextChange(nil) }
            let idx = doc.index(for: page)
            guard idx != NSNotFound, pendingOCR[idx] == nil || nativeTextPageIndexes.contains(idx) else { return onSelectableTextChange(nil) }
            onSelectableTextChange(nativeTextPageIndexes.contains(idx) || ocrPagesByPageIndex[idx]?.lines.isEmpty == false)
        }

        func observe(_ view: PDFView) {
            removeObservers()
            observedView = view
            (view as? ReaderPDFView)?.ocrTextHit = { [weak self, weak view] point in
                guard let view, let page = view.page(for: point, nearest: false),
                      let content = self?.visibleOCROverlays[page]?.content else { return nil }
                return content.textHit(at: content.convert(point, from: view))
            }
            let nc = NotificationCenter.default
            notificationObservers = [
                nc.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self] _ in
                    if let self, let view = self.observedView { self.reportCurrentSelection(in: view) }
                },
                nc.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
                    guard let self, let view = self.observedView, let doc = view.document, let page = view.currentPage,
                          let id = self.currentLoadIdentity(for: doc) else { return }
                    let count = doc.pageCount, index = doc.index(for: page), reqAtEvent = self.restorationRequest?.resolved(pageCount: count)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let view = self.observedView, view.document === doc, self.currentLoadIdentity(for: doc) == id else { return }
                        switch PDFPageRestorationEventResolution.resolve(activeRequest: self.restorationRequest, requestAtEvent: reqAtEvent, reportedPageIndex: index, pageCount: count) {
                        case .publish: (self.pageCount.wrappedValue, self.pageIndex.wrappedValue) = (count, index)
                        case .retry: self.applyRestorationIfNeeded(in: view)
                        case .confirm: if let reqAtEvent { self.scheduleRestorationConfirmation(reqAtEvent, document: doc, loadIdentity: id, in: view) }
                        case .ignore: break
                        }
                        self.updateSelectableTextState(in: view)
                        self.reportTranslationPage(in: view)
                    }
                },
            ]
#if targetEnvironment(macCatalyst)
            (view as? ReaderPDFView)?.onOCRInteraction = { [weak self] in self?.lastOCRInteractionAt = ProcessInfo.processInfo.systemUptime }
            (view as? ReaderPDFView)?.onPointerEvent = { [weak self, weak view] point, phase in
                guard let self, let view else { return }
                if let point { self.lastPointerInView = point }
                if phase == .began {
                    if point != nil { self.lastOCRInteractionAt = 0 }
                    self.selectionWork?.cancel()
                    return self.selectionReportGate.beginTracking()
                }
                if phase == .ended || phase == .cancelled { self.selectionReportGate.endTracking() }
                self.reportCurrentSelection(in: view)
            }
#else
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self, weak view] event in
                guard let self, let view, event.window === view.window else { return event }
                let loc = view.convert(event.locationInWindow, from: nil), inBounds = view.bounds.contains(loc)
                if inBounds { self.lastPointerInView = loc }
                if event.type == .leftMouseDown {
                    guard inBounds else { return event }
                    if (view as? ReaderPDFView)?.ocrTextHit?(loc) == nil {
                        self.lastOCRInteractionAt = 0
                        view.window?.makeFirstResponder(view)
                        self.selectionReportGate.beginTracking()
                    }
                } else if (event.type == .leftMouseUp && self.selectionReportGate.isTracking) || inBounds {
                    if event.type == .leftMouseUp { self.selectionReportGate.endTracking() }
                    DispatchQueue.main.async { [weak self, weak view] in if let view { self?.reportCurrentSelection(in: view) } }
                }
                return event
            }
#endif
        }

        private func removeObservers() {
            (observedView as? ReaderPDFView)?.ocrTextHit = nil
            notificationObservers.forEach(NotificationCenter.default.removeObserver)
            notificationObservers.removeAll()
#if targetEnvironment(macCatalyst)
            (observedView as? ReaderPDFView)?.onOCRInteraction = nil
            (observedView as? ReaderPDFView)?.onPointerEvent = nil
#else
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
#endif
            (observedView as? ReaderPDFView)?.onUserScroll = nil
        }

        func reportCurrentSelection(in view: PDFView) {
            guard !view.isHidden else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let ocrInteracting = lastOCRInteractionAt > 0 && now - lastOCRInteractionAt < 0.35
            if !selectionReportGate.isTracking && ocrInteracting {
                if view.currentSelection != nil { view.clearSelection() }
                return
            }
            let text = PDFReaderOpenSafety.selectionText(in: view)
            if text.isEmpty && visibleOCROverlays.values.contains(where: { $0.content?.hasActiveSelection == true }) { return }
            guard selectionReportGate.shouldPublish(text: text, now: now) else { return }
            guard let selection = view.currentSelection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                selectionWork?.cancel()
                return onSelectionChange("", nil, pageIndex.wrappedValue, nil)
            }
            selection.color = WeiBeiNativePalette.selectionFill(for: appearanceMode)
            let pageIdx = PDFReaderOpenSafety.pageIndex(for: selection, in: view) ?? pageIndex.wrappedValue
            reportSelectionAfterDragSettles(
                text: text, anchor: PDFReaderOpenSafety.selectionAnchor(for: selection, in: view, fallbackLocalPoint: lastPointerInView),
                pageIndex: pageIdx, documentAnchor: view.document.map { Self.lineAnchor(for: selection, in: $0, pageIndex: pageIdx) }
            )
        }

        func updateTranslation(in view: PDFView, onPage: ((ReaderPDFTranslationPage) -> Void)?) {
            let wasEnabled = onTranslationPageChange != nil
            onTranslationPageChange = onPage
            guard onPage != nil else { return lastTranslationPage = nil }
            if !wasEnabled { DispatchQueue.main.async { [weak self, weak view] in if let view { self?.reportTranslationPage(in: view) } } }
        }

        private func reportTranslationPage(in view: PDFView) {
            guard let onTranslationPageChange, let doc = view.document, !doc.isLocked, let page = view.currentPage else { return }
            let idx = doc.index(for: page)
            guard idx != NSNotFound, idx != lastTranslationPage, pendingOCR[idx] == nil || nativeTextPageIndexes.contains(idx) else { return }
            let result = ReaderPDFTranslationPage(page: page, index: idx, ocr: ocrPagesByPageIndex[idx])
            if !result.translatableParagraphs.isEmpty || ocrPagesByPageIndex[idx] != nil || nativeTextPageIndexes.contains(idx) { lastTranslationPage = idx }
            onTranslationPageChange(result)
        }

        static func lineAnchor(for selection: PDFSelection, in document: PDFDocument, pageIndex: Int) -> PDFSelectionAnchor {
            var pages: [Int: [SelectionRect]] = [:]
            for line in selection.selectionsByLine() {
                for page in line.pages {
                    let idx = document.index(for: page), rect = line.bounds(for: page)
                    if idx != NSNotFound, !rect.isEmpty { pages[idx, default: []].append(SelectionRect(rect)) }
                }
            }
            let first = pages.removeValue(forKey: pageIndex) ?? []
            return PDFSelectionAnchor(pageIndex: pageIndex, lineRects: first, additionalPageRects: pages.isEmpty ? nil : pages)
        }

        private func reportSelectionAfterDragSettles(text: String, anchor: SelectionPopoverAnchor?, pageIndex: Int, documentAnchor: PDFSelectionAnchor?) {
            selectionWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                if let self, self.observedView?.isHidden == false { self.onSelectionChange(text, anchor, pageIndex, documentAnchor) }
            }
            selectionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
        }

        func applySearch(_ query: String, targetPageIndex: Int?, in view: PDFView, force: Bool = false,
                         navigationRequest: Int? = nil, requestedIndex: Int? = nil, sessionID: Int? = nil, returnRequest: Int? = nil) {
            guard let step = searchCursor.advance(query: query, navigationRequest: navigationRequest, sessionID: sessionID,
                                                  returnRequest: returnRequest, extraChange: targetPageIndex != lastSearchTargetPageIndex, force: force) else { return }
            if step.sessionChanged { searchOrigin = nil }
            lastSearchTargetPageIndex = targetPageIndex
            if force || step.queryChanged {
                searchHits = []
                if !step.query.isEmpty, let doc = view.document {
                    for sel in doc.findString(step.query, withOptions: [.caseInsensitive, .diacriticInsensitive]) {
                        guard let page = sel.pages.first else { continue }
                        let pageIdx = doc.index(for: page)
                        guard targetPageIndex == nil || pageIdx == targetPageIndex else { continue }
                        let snip = ReaderSearch.snippet(in: page.string ?? "", around: sel.range(at: 0, on: page))
                        searchHits.append(SearchHit(selection: sel, pageIndex: pageIdx, ocrLineIndex: nil, bounds: sel.bounds(for: page), preview: snip.text, matchRange: snip.matchRange))
                    }
                    for ocrPage in ocrPagesByPageIndex.values where targetPageIndex == nil || ocrPage.pageIndex == targetPageIndex {
                        guard let page = doc.page(at: ocrPage.pageIndex) else { continue }
                        let geometry = PDFOCRPageGeometry(page: page)
                        for (lineIdx, line) in ocrPage.lines.enumerated() {
                            for match in ReaderSearch.matches(in: line.text, query: step.query) {
                                let snip = ReaderSearch.snippet(in: line.text, around: match)
                                searchHits.append(SearchHit(selection: nil, pageIndex: ocrPage.pageIndex, ocrLineIndex: lineIdx,
                                                            bounds: geometry.pageRect(for: line.boundingBox), preview: snip.text, matchRange: snip.matchRange))
                            }
                        }
                    }
                    searchHits.sort {
                        $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex
                            : ($0.bounds.midY != $1.bounds.midY ? $0.bounds.midY > $1.bounds.midY : $0.bounds.minX < $1.bounds.minX)
                    }
                }
            }
            if step.navigated, let requestedIndex { searchCursor.select(requestedIndex, count: searchHits.count) }
            applySearchHighlights(in: view)
            if step.query.isEmpty { view.clearSelection() }
            if step.navigated, searchHits.indices.contains(searchCursor.resultIndex) {
                if searchOrigin == nil { searchOrigin = view.currentDestination }
                let hit = searchHits[searchCursor.resultIndex]
                if let sel = hit.selection { view.go(to: sel) }
                else if let page = view.document?.page(at: hit.pageIndex) { view.go(to: hit.bounds, on: page) }
            }
            if step.returned {
                // The page-change observer publishes the actual page for this document.
                if let origin = searchOrigin { view.go(to: origin) }
                searchOrigin = nil
            }
            let results = searchHits.enumerated().map {
                ReaderSearchResult(id: $0.offset, pageIndex: $0.element.pageIndex, preview: $0.element.preview,
                                   location: "第 \($0.element.pageIndex + 1) 页", matchRange: $0.element.matchRange)
            }
            let index = searchCursor.resultIndex
            searchPublication &+= 1
            let pub = searchPublication
            DispatchQueue.main.async { [weak self] in if let self, self.searchPublication == pub { self.onSearchResults(step.query, results, index) } }
        }

        private func applySearchHighlights(in view: PDFView) {
            let color = WeiBeiNativePalette.selectionFill(for: appearanceMode)
            var selections: [PDFSelection] = [], ocrLines: [Int: Set<Int>] = [:]
            for (idx, hit) in searchHits.enumerated() {
                if let sel = hit.selection {
                    sel.color = color.withAlphaComponent(idx == searchCursor.resultIndex ? 0.65 : 0.22)
                    selections.append(sel)
                } else if let lineIdx = hit.ocrLineIndex { ocrLines[hit.pageIndex, default: []].insert(lineIdx) }
            }
            view.highlightedSelections = selections.isEmpty ? nil : selections
            if ocrHighlightedLinesByPageIndex != ocrLines {
                ocrHighlightedLinesByPageIndex = ocrLines
                if let doc = view.document {
                    for (page, host) in visibleOCROverlays {
                        host.content?.setHighlights(ocrLines[doc.index(for: page)] ?? [], tint: color)
                    }
                }
            }
        }

        func applyAskUnderlines(_ marks: [(id: String, text: String, anchor: SelectionDocumentAnchor?)], in view: PDFView) {
            guard let doc = view.document else { return }
            let sig: ([(id: String, text: String, anchor: SelectionDocumentAnchor?)]) -> [String] = { $0.map { "\($0.id)|\($0.text)|\(String(describing: $0.anchor))" } }
            guard sig(marks) != sig(lastAppliedAskUnderlineMarks) else { return }
            (lastAppliedAskUnderlineMarks, askUnderlineHits, hoveredAskThreadID) = (marks, [], nil)
            removeSelectionAnnotations(marked: askUnderlineMarker)
            removeSelectionAnnotations(marked: askUnderlineHoverMarker)
            let accent = WeiBeiNativePalette.accent(for: appearanceMode).withAlphaComponent(0.92)
            for mark in marks {
                if let pdf = mark.anchor?.pdf {
                    for (pageIdx, rects) in pdf.rectsByPage {
                        guard let page = doc.page(at: pageIdx) else { continue }
                        rects.forEach { addAskUnderline(page: page, pageIndex: pageIdx, lineBounds: $0.cgRect, threadID: mark.id, accent: accent) }
                    }
                } else {
                    let needle = mark.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let matches = needle.count >= 4 ? doc.findString(needle, withOptions: [.caseInsensitive]) : []
                    guard matches.count == 1 else { continue }
                    for line in matches[0].selectionsByLine() {
                        for page in line.pages { addAskUnderline(page: page, pageIndex: doc.index(for: page), lineBounds: line.bounds(for: page), threadID: mark.id, accent: accent) }
                    }
                }
            }
        }

        private func addAnnotation(_ bounds: CGRect, type: PDFAnnotationSubtype, color: WeiBeiPlatformColor, to page: PDFPage, marker: String) {
            let a = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            a.color = color
            addSelectionAnnotation(a, to: page, marker: marker)
        }

        private func addAskUnderline(page: PDFPage, pageIndex: Int, lineBounds: CGRect, threadID: String, accent: WeiBeiPlatformColor) {
            guard lineBounds.width > 2, lineBounds.height > 0.5, pageIndex != NSNotFound else { return }
            addAnnotation(CGRect(x: lineBounds.minX, y: lineBounds.minY, width: lineBounds.width, height: min(2.0, max(1.15, lineBounds.height * 0.1))),
                          type: .underline, color: accent, to: page, marker: askUnderlineMarker)
            if !threadID.isEmpty { askUnderlineHits.append((threadID: threadID, pageIndex: pageIndex, hitBounds: lineBounds.insetBy(dx: -2, dy: -2))) }
        }

        func pagePoint(at viewPoint: CGPoint, in view: PDFView) -> (pageIndex: Int, point: CGPoint)? {
            guard let doc = view.document, let page = view.page(for: viewPoint, nearest: true) else { return nil }
            let idx = doc.index(for: page)
            return idx == NSNotFound ? nil : (idx, view.convert(viewPoint, to: page))
        }

        func markPopoverAnchor(pageIndex: Int, bounds: CGRect, fallback: CGPoint? = nil, in view: PDFView) -> SelectionPopoverAnchor? {
            if let page = view.document?.page(at: pageIndex) {
                let local = view.convert(bounds, from: page)
                return SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: local.midX, y: local.minY), in: view)
            }
            return fallback.flatMap { SelectionAnchorContentPoint.fromLocalPoint($0, in: view) }
        }

        func applyMarkHighlight(rectsByPage: [Int: [CGRect]], alpha: CGFloat, marker: String, in view: PDFView) {
            guard let doc = view.document else { return }
            let fill = WeiBeiNativePalette.accent(for: appearanceMode).withAlphaComponent(alpha)
            for (pageIdx, rects) in rectsByPage {
                guard let page = doc.page(at: pageIdx) else { continue }
                rects.forEach { addAnnotation($0, type: .highlight, color: fill, to: page, marker: marker) }
            }
        }

        func handleAskUnderlineHover(at viewPoint: CGPoint, in view: PDFView) {
            let threadID = askUnderlineHit(at: viewPoint, in: view)?.threadID
            guard threadID != hoveredAskThreadID else { return }
            hoveredAskThreadID = threadID
            removeSelectionAnnotations(marked: askUnderlineHoverMarker)
            if let threadID {
                let rects = Dictionary(grouping: askUnderlineHits.filter { $0.threadID == threadID }, by: \.pageIndex).mapValues { $0.map(\.hitBounds) }
                applyMarkHighlight(rectsByPage: rects, alpha: 0.12, marker: askUnderlineHoverMarker, in: view)
            }
#if targetEnvironment(macCatalyst)
            CatalystDesktopWindow.shared.setCursor(threadID != nil ? "pointingHand" : "iBeam")
#else
            (threadID != nil ? NSCursor.pointingHand : NSCursor.iBeam).set()
#endif
        }

        @discardableResult
        func handleAskUnderlineClick(at viewPoint: CGPoint, in view: PDFView) -> Bool {
            guard let hit = askUnderlineHit(at: viewPoint, in: view) else { return false }
            onAskUnderlineActivate(hit.threadID, markPopoverAnchor(pageIndex: hit.pageIndex, bounds: hit.hitBounds, fallback: viewPoint, in: view))
            return true
        }

        private func askUnderlineHit(at viewPoint: CGPoint, in view: PDFView) -> (threadID: String, pageIndex: Int, hitBounds: CGRect)? {
            pagePoint(at: viewPoint, in: view).flatMap { hit in askUnderlineHits.first { $0.pageIndex == hit.pageIndex && $0.hitBounds.contains(hit.point) } }
        }
    }
}

extension CGRect {
    func denormalized(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + minX * bounds.width, y: bounds.minY + minY * bounds.height, width: width * bounds.width, height: height * bounds.height)
    }
}

#if !targetEnvironment(macCatalyst)
final class ReaderPDFView: PDFView {
    var ocrTextHit: ((CGPoint) -> NSView?)?
    var reportCurrentSelection: (() -> Void)?, onUserScroll: (() -> Void)?, handleTapInDocument: (() -> Void)?
    var handleAskUnderlineHover: ((CGPoint) -> Void)?, handleAskUnderlineClick: ((CGPoint) -> Bool)?
    private var adaptsDocumentColors = true, documentAppearanceMode: WeiBeiAppearanceMode = .paper, trackingArea: NSTrackingArea?

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !isHidden, bounds.contains(local), let hit = ocrTextHit?(local) { return hit }
        return super.hitTest(point)
    }

    func configureDocumentColorAdaptation(enabled: Bool, appearanceMode: WeiBeiAppearanceMode) {
        guard adaptsDocumentColors != enabled || documentAppearanceMode != appearanceMode else { return }
        (adaptsDocumentColors, documentAppearanceMode) = (enabled, appearanceMode)
        layoutDocumentView()
        Self.markNeedsDisplay(self)
        if let documentView { Self.markNeedsDisplay(documentView) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        guard adaptsDocumentColors else { return super.draw(page, to: context) }
        context.saveGState()
        context.setFillColor(WeiBeiNativePalette.documentMaskFill(for: documentAppearanceMode).cgColor)
        context.fill(page.bounds(for: displayBox))
        context.setBlendMode(.multiply)
        page.draw(with: displayBox, to: context)
        context.restoreGState()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        handleAskUnderlineHover?(convert(event.locationInWindow, from: nil))
    }
    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { onUserScroll?() }
        super.scrollWheel(with: event)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if handleAskUnderlineClick?(convert(event.locationInWindow, from: nil)) == true { return }
        handleTapInDocument?()
        super.mouseDown(with: event)
        reportCurrentSelection?()
    }
    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        reportCurrentSelection?()
    }
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        reportCurrentSelection?()
    }

    private static func markNeedsDisplay(_ view: NSView) {
        view.needsDisplay = true
        view.layer?.setNeedsDisplay()
        view.subviews.forEach(markNeedsDisplay)
    }
}
#endif

extension PDFReaderRepresentable.Coordinator: PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, willDisplayOverlayView overlayView: ReaderOverlayView, for page: PDFPage) {
        guard let host = overlayView as? ReaderPDFOCRPageHost, let doc = view.document else { return }
        let idx = doc.index(for: page)
        guard idx != NSNotFound else { return }
        visibleOCROverlays[page] = host
        if let text = ocrPagesByPageIndex[idx] { installOCR(text, for: page, in: host) }
        else { requestOCR(for: idx, in: view, visible: true) }
    }
    func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: ReaderOverlayView, for page: PDFPage) {
        guard visibleOCROverlays[page] === overlayView else { return }
        visibleOCROverlays.removeValue(forKey: page)
        if let idx = view.document?.index(for: page), let pending = pendingOCR[idx], pending.queuePriority == .high, !pending.isExecuting {
            pending.cancel()
            pendingOCR.removeValue(forKey: idx)
        }
    }
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> ReaderOverlayView? { ReaderPDFOCRPageHost(page: page, pdfView: view) }

    private func installOCR(_ ocrPage: PDFOCRPage, for page: PDFPage, in host: ReaderPDFOCRPageHost) {
        guard !ocrPage.lines.isEmpty, host.content == nil else { return }
        let idx = ocrPage.pageIndex, geometry = PDFOCRPageGeometry(page: page)
        host.install(PDFOCRPageOverlayView(
            page: ocrPage, highlightedLineIndexes: ocrHighlightedLinesByPageIndex[idx] ?? [], appearanceMode: appearanceMode,
            onInteraction: { [weak self] in self?.lastOCRInteractionAt = ProcessInfo.processInfo.systemUptime }
        ) { [weak self] text, anchor, normalizedRect in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard self.selectionReportGate.shouldPublish(text: text, now: now) else { return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.selectionWork?.cancel()
                return self.onSelectionChange("", nil, idx, nil)
            }
            self.lastOCRInteractionAt = now
            if self.observedView?.currentSelection != nil { self.observedView?.clearSelection() }
            let docAnchor = normalizedRect.map { PDFSelectionAnchor(pageIndex: idx, lineRects: [SelectionRect(geometry.pageRect(for: $0))]) }
            self.reportSelectionAfterDragSettles(text: text, anchor: anchor, pageIndex: idx, documentAnchor: docAnchor)
        })
    }
}

#if !targetEnvironment(macCatalyst)
final class PDFOCRPageOverlayView: NSView {
    private var lineViews: [LineView] = []
    private var highlightedLineIndexes: Set<Int>
    var onInteraction: (() -> Void)?

    init(page: PDFOCRPage, highlightedLineIndexes: Set<Int>, appearanceMode: WeiBeiAppearanceMode,
         onInteraction: (() -> Void)? = nil,
         onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
        (self.highlightedLineIndexes, self.onInteraction) = (highlightedLineIndexes, onInteraction)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        lineViews = page.lines.enumerated().map { idx, line in
            let view = LineView(text: line.text, box: line.boundingBox, highlighted: highlightedLineIndexes.contains(idx),
                                appearanceMode: appearanceMode, onInteraction: { [weak self] in self?.onInteraction?() },
                                onSelectionChange: onSelectionChange)
            addSubview(view)
            return view
        }
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { false }

    override func layout() {
        super.layout()
        let w = max(bounds.width, 1), h = max(bounds.height, 1)
        for view in lineViews {
            let b = view.box
            view.frame = CGRect(x: b.minX * w, y: b.minY * h, width: b.width * w, height: b.height * h)
            view.bounds = CGRect(origin: .zero, size: view.textSize)
        }
    }

    func applySelectionTint(_ tint: NSColor) { lineViews.forEach { $0.applySelectionTint(tint) } }
    func setHighlights(_ indexes: Set<Int>, tint: NSColor) {
        highlightedLineIndexes = indexes
        for (idx, view) in lineViews.enumerated() { view.drawsBackground = indexes.contains(idx) }
        applySelectionTint(tint)
    }
    func textHit(at point: CGPoint) -> NSView? { lineViews.first { $0.frame.contains(point) } }
    var hasActiveSelection: Bool { lineViews.contains { window?.firstResponder === $0 && $0.selectedRange().length > 0 } }

    private final class LineView: ReaderSelectableTextView, NSTextViewDelegate {
        let box: CGRect, textSize: CGSize
        private let backingStorage = NSTextStorage()
        let onInteraction: () -> Void, selectionCallback: (String, SelectionPopoverAnchor?, CGRect?) -> Void

        init(text: String, box: CGRect, highlighted: Bool, appearanceMode: WeiBeiAppearanceMode,
             onInteraction: @escaping () -> Void,
             onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
            (self.box, self.onInteraction, self.selectionCallback) = (box, onInteraction, onSelectionChange)
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let measured = (text as NSString).size(withAttributes: [.font: font])
            textSize = CGSize(width: ceil(measured.width) + 1, height: ceil(measured.height))
            let layout = NSLayoutManager(), container = NSTextContainer(size: textSize)
            backingStorage.addLayoutManager(layout)
            layout.addTextContainer(container)
            super.init(frame: CGRect(origin: .zero, size: textSize), textContainer: container)
            (string, self.font, isEditable, isSelectable, drawsBackground, wantsLayer, textContainerInset, textColor) = (text, font, false, true, highlighted, true, .zero, .clear)
            layer?.cornerRadius = 2
            layer?.masksToBounds = true
            textContainer?.lineFragmentPadding = 0
            textContainer?.widthTracksTextView = false
            textContainer?.size = textSize
            textContainer?.lineBreakMode = .byClipping
            delegate = self
            applySelectionTint(WeiBeiNativePalette.selectionFill(for: appearanceMode))
        }
        required init?(coder: NSCoder) { nil }

        func applySelectionTint(_ tint: NSColor) {
            (backgroundColor, insertionPointColor, selectedTextAttributes) = (
                drawsBackground ? tint.withAlphaComponent(0.28) : .clear, tint, [.foregroundColor: NSColor.clear, .backgroundColor: tint]
            )
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            if window?.firstResponder === self { onInteraction() }
            let range = selectedRange()
            guard range.length > 0, let textRange = Range(range, in: string) else { return selectionCallback("", nil, nil) }
            onInteraction()
            var normalizedRect: CGRect?
            if let manager = layoutManager, let container = textContainer, let overlay = superview, overlay.bounds.width > 0, overlay.bounds.height > 0 {
                let rect = convert(manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
                    .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), to: overlay)
                normalizedRect = CGRect(x: rect.minX / overlay.bounds.width, y: rect.minY / overlay.bounds.height,
                                        width: rect.width / overlay.bounds.width, height: rect.height / overlay.bounds.height)
            }
            let anchor = window.flatMap { window -> SelectionPopoverAnchor? in
                let rect = firstRect(forCharacterRange: range, actualRange: nil)
                return rect.isEmpty ? nil : SelectionAnchorContentPoint.fromScreenPoint(CGPoint(x: rect.midX, y: rect.minY), in: window)
            }
            selectionCallback(String(string[textRange]), anchor, normalizedRect)
        }
    }
}
#endif

@MainActor
func configureReaderWebViewTransparency(_ view: WKWebView, transparent: Bool, topScrollEdges: Bool = false) {
#if targetEnvironment(macCatalyst)
    (view.isOpaque, view.backgroundColor) = (!transparent, transparent ? .clear : .white)
    if topScrollEdges { configurePaneTopScrollEdges(in: view) }
#else
    view.setValue(!transparent, forKey: "drawsBackground")
#endif
}

final class WebReaderResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "weibeihtml"
    private let lock = NSLock()
    private var scopeID = "", rootDirectory: URL?, activeRequests: Set<ObjectIdentifier> = []

    func activate(rootDirectory: URL) -> URL? {
        let scopeID = UUID().uuidString.lowercased()
        guard let root = try? CourseProjectPathPolicy.existingDirectory(rootDirectory),
              let baseURL = URL(string: "\(Self.scheme)://\(scopeID)/") else {
            deactivate()
            return nil
        }
        resetState(scopeID: scopeID, rootDirectory: root)
        return baseURL
    }

    func deactivate() { resetState(scopeID: "", rootDirectory: nil) }

    private func resetState(scopeID: String, rootDirectory: URL?) {
        lock.withLock {
            (self.scopeID, self.rootDirectory) = (scopeID, rootDirectory)
            activeRequests.removeAll()
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        guard let requestURL = urlSchemeTask.request.url, let requestScope = requestURL.host?.lowercased(),
              let root = lock.withLock({ () -> URL? in
                  guard requestScope == scopeID, let rootDirectory else { return nil }
                  activeRequests.insert(key)
                  return rootDirectory
              }) else { return urlSchemeTask.didFailWithError(Self.unreadableResourceError) }
        let components = requestURL.path.split(separator: "/", omittingEmptySubsequences: true)
        let candidate = components.reduce(root) { $0.appendingPathComponent(String($1)) }
        guard !components.isEmpty, !components.contains(where: { $0 == "." || $0 == ".." }),
              CourseProjectPathPolicy.contains(root, candidate, includingRoot: false) else {
            lock.withLock { _ = activeRequests.remove(key) }
            return urlSchemeTask.didFailWithError(Self.unreadableResourceError)
        }
        let fileURL = candidate.standardizedFileURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result<(Data, URLResponse), Error> {
                let data = try CourseProjectFileWorker.readBoundedRegularFile(
                    at: fileURL, inside: root,
                    maximumByteCount: StudyItemKind.detect(from: fileURL).isOffice ? OfficeDocumentText.maximumFileBytes : CourseProjectFileWorker.markdownMaximumByteCount
                )
                let encoding = ["css", "htm", "html", "js", "json", "mjs", "svg", "xml"].contains(fileURL.pathExtension.lowercased()) ? "utf-8" : nil
                let mime = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                return (data, URLResponse(url: requestURL, mimeType: mime, expectedContentLength: data.count, textEncodingName: encoding))
            }
            DispatchQueue.main.async {
                guard self?.lock.withLock({ requestScope == self?.scopeID && self?.activeRequests.remove(key) != nil }) == true else { return }
                switch result {
                case let .success((data, response)):
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                case let .failure(error): urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        lock.withLock { _ = activeRequests.remove(ObjectIdentifier(urlSchemeTask as AnyObject)) }
    }

    private static let unreadableResourceError = NSError(
        domain: "WeiBei.WebReaderResource", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "HTML resource is outside the active document directory."]
    )
}

enum ReaderWebSearch {
    static func restoreOrigin() -> String {
        "(()=>{const o=window.weiBeiSearchOrigin;window.weiBeiSearchOrigin=null;if(!o)return;for(const i of o.scrollers)i.element.scrollTo({left:i.left,top:i.top,behavior:'instant'});window.scrollTo({left:o.x,top:o.y,behavior:'instant'});})();"
    }
    static func json(_ value: String) -> String { ((try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }) ?? "\"\"" }

    static func results(from value: Any?) -> [ReaderSearchResult] {
        (value as? [[String: Any]] ?? []).enumerated().compactMap { index, row in
            guard let preview = row["preview"] as? String, let location = row["location"] as? String,
                  let matchStart = row["matchStart"] as? Int, let matchLength = row["matchLength"] as? Int else { return nil }
            return ReaderSearchResult(id: index, pageIndex: row["pageIndex"] as? Int ?? 0, preview: preview,
                                      location: location, matchRange: NSRange(location: matchStart, length: matchLength))
        }
    }

    static func script(query: String, root: String) -> String {
        #"""
        (() => {
          const query = \#(json(query)), officeResults = window.WeiBeiOffice?.searchResults?.(query);
          if (officeResults) return officeResults;
          const root = document.querySelector(\#(json(root))) || document.body;
          CSS.highlights.delete('weibei-search'); CSS.highlights.delete('weibei-search-current');
          document.getElementById('weibei-search-style')?.remove();
          const style = Object.assign(document.createElement('style'), { id: 'weibei-search-style', textContent: '::highlight(weibei-search){background:color-mix(in srgb,var(--weibei-note-accent,var(--accent)) 24%,transparent)}::highlight(weibei-search-current){background:color-mix(in srgb,var(--weibei-note-accent,var(--accent)) 55%,transparent)}' });
          document.head.append(style);
          const hits = [], rows = []; if (!query) { window.weiBeiSearchHits = hits; return rows; }
          const sel = 'p,li,h1,h2,h3,h4,h5,h6,td,th,blockquote,pre,div,section,article', nodes = Array.from(root.querySelectorAll(sel));
          if (!nodes.length) nodes.push(root);
          let blockIndex = 0, heading = '';
          for (const block of nodes) {
            if (block.closest('script,style,nav,button,[hidden],[aria-hidden="true"],[data-weibei-annotation-ui]') || block.querySelector(sel) || !block.getClientRects().length) continue;
            const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT), parts = []; let text = '', node;
            while (node = walker.nextNode()) {
              if (!node.textContent || node.parentElement?.closest('script,style,button,[hidden],[aria-hidden="true"]')) continue;
              parts.push({node, start: text.length, end: text.length + node.textContent.length}); text += node.textContent;
            }
            if (!text.trim()) continue;
            blockIndex++;
            if (/^H[1-6]$/.test(block.tagName) || /heading|标题/i.test(block.className)) heading = text.trim().split(/[：:]/)[0].slice(0, 8);
            const location = block.dataset.weibeiTextLine ? '第 ' + block.dataset.weibeiTextLine + ' 行' : (heading || '段 ' + blockIndex);
            const lower = text.toLocaleLowerCase(), needle = query.toLocaleLowerCase();
            for (let from = 0, at; (at = lower.indexOf(needle, from)) !== -1; from = at + needle.length) {
              const first = parts.find(p => p.end > at), last = parts.find(p => p.end >= at + needle.length); if (!first || !last) break;
              const range = document.createRange(); range.setStart(first.node, at - first.start); range.setEnd(last.node, at + needle.length - last.start);
              hits.push(range);
              const start = Math.max(0, at - 8), end = Math.min(text.length, at + needle.length + 32);
              const prefix = (start ? '…' : '') + text.slice(start, at).replace(/\s+/g, ' ').trimStart();
              rows.push({preview: prefix + text.slice(at, at + needle.length) + text.slice(at + needle.length, end).replace(/\s+/g, ' ') + (end < text.length ? '…' : ''), matchStart: prefix.length, matchLength: needle.length, location, pageIndex: 0});
            }
          }
          window.weiBeiSearchHits = hits; if (hits.length) CSS.highlights.set('weibei-search', new Highlight(...hits));
          return rows;
        })();
        """#
    }

    static func activate(_ index: Int, captureOrigin: Bool = false) -> String {
        """
        (() => {
          if (\(captureOrigin)) window.weiBeiSearchOrigin = { x: window.scrollX, y: window.scrollY, scrollers: Array.from(document.querySelectorAll('*')).filter(el => el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1).map(el => ({element: el, left: el.scrollLeft, top: el.scrollTop})) };
          if (window.WeiBeiOffice?.isPresentation) { window.WeiBeiOffice.activateSearchResult(\(index)); return; }
          const range = window.weiBeiSearchHits?.[\(index)]; CSS.highlights.delete('weibei-search-current');
          if (range) { CSS.highlights.set('weibei-search-current', new Highlight(range)); range.startContainer.parentElement?.scrollIntoView({block:'center',behavior:'instant'}); }
        })();
        """
    }
}

@MainActor
final class ReaderWebSearchSession {
    private var cursor = ReaderSearchCursor(), hasOrigin = false, results: [ReaderSearchResult] = []
    private var generation = 0
    func resetQuery() {
        generation &+= 1
        (cursor.query, cursor.resultIndex, hasOrigin, results) = ("", -1, false, [])
    }

    func apply(_ search: ReaderSearchBridge, root: String, in view: WKWebView, latestSearch: @escaping () -> ReaderSearchBridge) {
        guard let step = cursor.advance(query: search.query, navigationRequest: search.navigationRequest,
                                        sessionID: search.sessionID, returnRequest: search.returnRequest) else { return }
        if step.sessionChanged { hasOrigin = false }
        if !step.returned, !step.queryChanged {
            let idx = cursor.select(search.requestedIndex, count: results.count)
            view.evaluateJavaScript(ReaderWebSearch.activate(idx, captureOrigin: !hasOrigin))
            hasOrigin = true
            return search.onResults(step.query, results, idx)
        }
        generation &+= 1
        let request = generation, shouldRestore = step.returned && hasOrigin
        if step.returned { hasOrigin = false }
        view.evaluateJavaScript(ReaderWebSearch.script(query: step.query, root: root)) { [weak self, weak view] value, _ in
            guard let self, let view, self.generation == request else { return }
            let current = latestSearch()
            guard ReaderSearch.cleaned(current.query) == step.query, current.sessionID == search.sessionID,
                  current.navigationRequest == search.navigationRequest, current.returnRequest == search.returnRequest else { return }
            if shouldRestore { view.evaluateJavaScript(ReaderWebSearch.restoreOrigin()) }
            self.results = ReaderWebSearch.results(from: value)
            current.onResults(step.query, self.results, self.cursor.resultIndex)
        }
    }
}

struct WebReaderRepresentable: ReaderPlatformRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var html: String?, url: URL?, contentRevision: UInt64 = 0, search = ReaderSearchBridge()
    var appearanceMode: WeiBeiAppearanceMode = .paper, adaptsDocumentColors = true, hidesHostedDocument = false
    var contentRailTarget: WebReaderContentRailTarget?, selectionAskMarks = "[]", selectionRemarkMarks = "[]"
    var onContentRailChange: ([WebReaderContentRailSection]) -> Void = { _ in }
    var onContentRailActiveChange: (WebReaderContentRailActiveChange) -> Void = { _ in }
    var onContentRailTargetUnavailable: (UUID) -> Void = { _ in }
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    var onSelectionAskMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onSelectionRemarkMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onDocumentTap: () -> Void = {}, onResourceIssuesChange: ([String]) -> Void = { _ in }
    var onPlainTextPositionChange: (Int) -> Void = { _ in }
    var translationContext: ReaderTranslationContext?, onTranslationStatus: (ReaderTranslationStatus) -> Void = { _ in }
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese
    private var htmlLoadID: UUID?
    private let customAccent = WeiBeiThemeRuntime.customAccent

    private static let scriptMessageNames = [
        "htmlResourceIssues", "officeReady", "officeSourceChanged", "plainTextPosition",
        "selection", "selectionAskMark", "remarkMark", "contentRailSections", "contentRailActive"
    ]

    init(
        html: String? = nil, htmlLoadID: UUID? = nil, url: URL? = nil, contentRevision: UInt64 = 0,
        search: ReaderSearchBridge = .init(), appearanceMode: WeiBeiAppearanceMode = .paper,
        adaptsDocumentColors: Bool? = nil, hidesHostedDocument: Bool = false,
        onResourceIssuesChange: @escaping ([String]) -> Void = { _ in },
        contentRailTarget: WebReaderContentRailTarget? = nil, selectionAskMarks: String = "[]", selectionRemarkMarks: String = "[]",
        onContentRailChange: @escaping ([WebReaderContentRailSection]) -> Void = { _ in },
        onContentRailActiveChange: @escaping (WebReaderContentRailActiveChange) -> Void = { _ in },
        onContentRailTargetUnavailable: @escaping (UUID) -> Void = { _ in },
        onSelectionAskMark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onSelectionRemarkMark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onDocumentTap: @escaping () -> Void = {}, onPlainTextPositionChange: @escaping (Int) -> Void = { _ in },
        translationContext: ReaderTranslationContext? = nil, onTranslationStatus: @escaping (ReaderTranslationStatus) -> Void = { _ in },
        interfaceLanguage: WeiBeiInterfaceLanguage = .chinese,
        onSelectionChange: @escaping (String, SelectionPopoverAnchor?) -> Void
    ) {
        (self.html, self.htmlLoadID, self.url, self.contentRevision, self.search) = (html, htmlLoadID, url, contentRevision, search)
        (self.appearanceMode, self.adaptsDocumentColors, self.hidesHostedDocument) = (appearanceMode, adaptsDocumentColors ?? (url == nil), hidesHostedDocument)
        (self.onResourceIssuesChange, self.contentRailTarget, self.selectionAskMarks, self.selectionRemarkMarks) = (onResourceIssuesChange, contentRailTarget, selectionAskMarks, selectionRemarkMarks)
        (self.onContentRailChange, self.onContentRailActiveChange, self.onContentRailTargetUnavailable) = (onContentRailChange, onContentRailActiveChange, onContentRailTargetUnavailable)
        (self.onSelectionAskMark, self.onSelectionRemarkMark, self.onDocumentTap, self.onPlainTextPositionChange) = (onSelectionAskMark, onSelectionRemarkMark, onDocumentTap, onPlainTextPositionChange)
        (self.translationContext, self.onTranslationStatus, self.interfaceLanguage, self.onSelectionChange) = (translationContext, onTranslationStatus, interfaceLanguage, onSelectionChange)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func platformSizeThatFits(_ proposal: ProposedViewSize, view: WKWebView, context: Context) -> CGSize? { proposedFillSize(proposal, view: view) }

    func makePlatformView(context: Context) -> WKWebView {
        let config = WeiBeiWebViewConfiguration.make(surface: .reader), controller = WKUserContentController()
        Self.scriptMessageNames.forEach { controller.add(context.coordinator, name: $0) }
        let scripts: [(String, WKUserScriptInjectionTime, Bool)] = [
            (ReaderMarpControls.styleScript, .atDocumentStart, true),
            (Self.selectionRuntimeScript + Self.selectionScript + Self.readerRemarkMarksScript, .atDocumentEnd, false),
            (Self.readerStyleScript(for: appearanceMode, adaptsDocumentColors: adaptsDocumentColors), .atDocumentEnd, true),
            (Self.contentRailScript(language: interfaceLanguage), .atDocumentEnd, true),
            (ReaderMarpControls.script(isEnglish: interfaceLanguage == .english), .atDocumentEnd, true),
            ("(()=>{const m=document.querySelector('meta[name=\"weibei-import-missing-resources\"]');let missing=[];try{missing=JSON.parse(m?.content||'[]')}catch(_){}const loadToken=document.querySelector('meta[name=\"weibei-reader-load-token\"]')?.content||document.body?.dataset.weibeiReaderLoadToken||'';window.webkit.messageHandlers.htmlResourceIssues.postMessage({missing,loadToken})})();", .atDocumentEnd, true)
        ]
        scripts.forEach { controller.addUserScript(WKUserScript(source: $0.0, injectionTime: $0.1, forMainFrameOnly: $0.2)) }
        config.userContentController = controller
        WeiBeiWebViewConfiguration.installConsoleErrorBridge(on: controller, surface: .reader)
        config.setURLSchemeHandler(context.coordinator.htmlResourceSchemeHandler, forURLScheme: WebReaderResourceSchemeHandler.scheme)
        let view = WKWebView(frame: .zero, configuration: config)
        configureReaderWebViewTransparency(view, transparent: true, topScrollEdges: true)
        (context.coordinator.webView, view.navigationDelegate) = (view, context.coordinator)
        return view
    }

    func updatePlatformView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        let styleChanged = c.parent.appearanceMode != appearanceMode || c.parent.customAccent != customAccent || c.parent.adaptsDocumentColors != adaptsDocumentColors
        let languageChanged = c.parent.interfaceLanguage != interfaceLanguage
        (c.parent, c.contentRailTarget, view.isHidden) = (self, contentRailTarget, hidesHostedDocument)
        c.updateReduceMotion(reduceMotion, in: view)
        configureReaderWebViewTransparency(view, transparent: adaptsDocumentColors)
        if languageChanged { c.applyInterfaceLanguage(in: view) }
        if styleChanged { view.evaluateJavaScript(Self.readerStyleScript(for: appearanceMode, adaptsDocumentColors: adaptsDocumentColors)) }

        let loadIfChanged = { (sig: String, snapshotHTML: Bool, load: () -> Void) in
            c.snapshotsImportedHTML = snapshotHTML
            guard c.loadedSignature != sig else { return c.scheduleSearchAndMarksApply(in: view) }
            c.stopTranslationForLoad(in: view)
            (c.loadedSignature, c.lastAppliedSelectionAskMarks) = (sig, "")
            load()
        }
        if let url {
            let office = StudyItemKind.detect(from: url).isOffice, sig = "file:\(url.path):\(contentRevision)"
            loadIfChanged(sig, !office) {
                if office { c.loadOffice(at: url, revision: contentRevision, language: interfaceLanguage, into: view) }
                else { c.loadUTF8HTML(at: url, signature: sig, into: view) }
            }
        } else if let html {
            loadIfChanged(htmlLoadID.map { "html:\($0.uuidString)" } ?? "html:\(html.hashValue)", false) {
                view.stopLoading()
                c.cancelHTMLLoad()
                view.loadHTMLString(c.taggedHTML(html), baseURL: nil)
            }
        }
        c.applyContentRailTarget(in: view)
        c.updateTranslation(in: view)
    }

    static func dismantlePlatformView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.cancelHTMLLoad()
        coordinator.stopTranslationForLoad(in: view)
        scriptMessageNames.forEach { view.configuration.userContentController.removeScriptMessageHandler(forName: $0) }
        view.navigationDelegate = nil
    }

    private static let motionRuntimeScript: String = {
        guard let url = WeiBeiResources.bundle.url(forResource: "motion", withExtension: "js", subdirectory: "Editor"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return source + "\n"
    }()

    static let selectionRuntimeScript: String = {
        guard let url = WeiBeiResources.selectionRuntimeURL, let script = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("The bundled selection runtime is missing")
        }
        return script
    }()

    static let selectionScript = """
    (() => {
      let reportTimer = 0, endTimer = 0, quietUntil = 0, quietTimer = 0, last = { text: "", x: null, y: null };
      const token = () => document.querySelector('meta[name="weibei-reader-load-token"]')?.content || document.body?.dataset.weibeiReaderLoadToken || "";
      const markQuiet = () => { quietUntil = Date.now() + 220; clearTimeout(quietTimer); quietTimer = setTimeout(() => { quietUntil = 0; }, 240); };
      const report = () => { clearTimeout(reportTimer); reportTimer = setTimeout(() => {
        if (window.weiBeiSuppressSelectionReport || Date.now() < quietUntil) return;
        const sel = getSelection(), text = sel ? sel.toString().trim() : "", rect = WeiBeiSelection.selectionEndpointRect(sel);
        const payload = { text, x: rect?.x ?? null, y: rect?.y ?? null, height: rect?.height ?? null, scrollX, scrollY,
          prefersAbove: rect?.prefersAbove ?? false, anchor: text ? WeiBeiSelection.domSelectionTextAnchor(sel, document.body) : null, loadToken: token() };
        if (payload.text === last.text && payload.x === last.x && payload.y === last.y) return;
        last = payload; window.webkit.messageHandlers.selection.postMessage(payload);
      }, 16); };
      const finish = () => { clearTimeout(endTimer); endTimer = setTimeout(report, Math.max(0, quietUntil - Date.now()) + 1); };
      document.addEventListener("selectionchange", report);
      document.addEventListener("pointerdown", (e) => {
        if (window.weiBeiSuppressSelectionReport) return;
        clearTimeout(reportTimer); clearTimeout(endTimer);
        const onMark = e.target instanceof Element && e.target.closest(".weibei-selection-ask-mark, .weibei-remark-mark");
        last = { text: "", x: null, y: null, clearSourceHighlight: !onMark, loadToken: token() };
        window.webkit.messageHandlers.selection.postMessage(last);
      }, true);
      for (const n of ["pointerup", "mouseup", "keyup", "touchend"]) document.addEventListener(n, finish);
      for (const n of ["wheel", "scroll", "touchmove"]) addEventListener(n, markQuiet, { passive: true });
      window.WeiBeiSelectionAskMarks = { apply(marks) { try {
        WeiBeiSelection.applyDOMSelectionMarks(document.body, marks, "weibei-selection-ask-mark", "data-thread-id");
        document.querySelectorAll(".weibei-selection-ask-mark").forEach((el) => { el.onclick = (ev) => {
          if (getSelection()?.toString().trim()) return;
          ev.preventDefault(); ev.stopPropagation();
          const r = el.getBoundingClientRect();
          window.webkit?.messageHandlers?.selectionAskMark?.postMessage({ threadId: el.dataset.threadId || "", loadToken: token(), rect: { x: r.right, y: r.top + r.height / 2 } });
        }; });
      } catch (_) {} } };
    })();
    """

    static func contentRailScript(language: WeiBeiInterfaceLanguage) -> String {
        motionRuntimeScript + """
    (() => {
      if (document.body?.hasAttribute('data-weibei-plain-text')) return;
      if (window.WeiBeiContentRail?.installed) { window.WeiBeiContentRail.scan(); return; }
      const state = { english: \(language == .english), items: [], activeItems: [], activeID: "", activeFrame: 0, scanTimer: 0, pendingScanReason: "initial", userScrollUntil: 0 };
      const clean = (v) => String(v || "").replace(/\\s+/g, " ").trim(), clipped = (v, n) => clean(v).slice(0, n);
      const loadToken = () => document.querySelector('meta[name="weibei-reader-load-token"]')?.content || document.body?.dataset.weibeiReaderLoadToken || "";
      const visible = (el) => {
        if (!(el instanceof Element) || el.closest("nav, footer, [aria-hidden='true']")) return false;
        const s = getComputedStyle(el), r = el.getBoundingClientRect();
        return s.display !== "none" && s.visibility !== "hidden" && r.width > 1 && r.height > 1;
      };
      const absoluteTop = (el) => window.scrollY + el.getBoundingClientRect().top;
      const maximumScroll = () => Math.max(1, (document.scrollingElement?.scrollHeight || document.documentElement.scrollHeight || document.body.scrollHeight || 1) - window.innerHeight);
      const normalizedPosition = (el) => Math.max(0, Math.min(1, absoluteTop(el) / maximumScroll()));
      const metadata = (i, count, fb) => fb ? `HTML · ${state.english ? "Content section" : "内容段"} ${i + 1} / ${count}` : `HTML · ${i + 1} / ${count}`;
      const excerptAfterHeading = (heading) => {
        for (let cur = heading.nextElementSibling; cur; cur = cur.nextElementSibling) {
          if (/^H[1-4]$/.test(cur.tagName) || cur.getAttribute("role") === "heading") break;
          const text = clipped((cur.matches("p, li, blockquote, figcaption, pre") ? cur : cur.querySelector("p, li, blockquote, figcaption, pre"))?.textContent, 180);
          if (text) return text;
        }
        return "";
      };
      const sectionFingerprintBody = (heading, nextHeading) => {
        try {
          const range = document.createRange(); range.setStartAfter(heading);
          if (nextHeading) range.setEndBefore(nextHeading); else if (document.body?.lastChild) range.setEndAfter(document.body.lastChild); else return "";
          const frag = range.cloneContents(); frag.querySelectorAll?.("script, style, noscript, template").forEach((el) => el.remove());
          return clean(frag.textContent);
        } catch (_) { return excerptAfterHeading(heading); }
      };
      const sectionLocationID = (title, body) => {
        const norm = `${title}|${body}`.toLowerCase().match(/[\\p{L}\\p{N}]/gu)?.join("").slice(0, 500) || "";
        let hash = 0x811c9dc5;
        new TextEncoder().encode(norm).forEach((b) => { hash ^= b; hash = Math.imul(hash, 0x01000193) >>> 0; });
        return `html-section-${hash.toString(16).padStart(8, "0")}`;
      };
      const uniqueID = (counts, base) => { const n = (counts.get(base) || 0) + 1; counts.set(base, n); return n === 1 ? base : `${base}-dup-${n}`; };
      const headingSections = () => {
        const headings = Array.from(document.querySelectorAll("h1, h2, h3, h4")), counts = new Map();
        return headings.map((element, i) => {
          const id = uniqueID(counts, sectionLocationID(clean(element.textContent), sectionFingerprintBody(element, headings[i + 1])));
          element.dataset.weibeiContentRailID = id; return { element, id };
        }).filter(({ element }) => visible(element) && clean(element.textContent)).map(({ element, id }) => {
          const explicit = Number(element.getAttribute("aria-level")), tag = /^H[1-4]$/.test(element.tagName) ? Number(element.tagName.slice(1)) : 2;
          return { id, element, level: Math.max(1, Math.min(4, Number.isFinite(explicit) && explicit > 0 ? explicit : tag)),
            title: clipped(element.textContent, 72), excerpt: excerptAfterHeading(element), top: absoluteTop(element), position: normalizedPosition(element), fallback: false };
        });
      };
      const fallbackSections = () => {
        const root = document.querySelector("main, article") || document.body, sel = "p, li, figcaption, pre", counts = new Map();
        const blocks = Array.from(document.querySelectorAll(sel)).filter((el) => !el.querySelector(sel) && clean(el.textContent).length > 0).map((element) => {
          const text = clean(element.textContent), id = uniqueID(counts, sectionLocationID("", text).replace("html-section-", "html-block-"));
          element.dataset.weibeiContentRailID = id; return { element, text, id };
        }).filter(({ element }) => root?.contains(element) && visible(element)).sort((a, b) => absoluteTop(a.element) - absoluteTop(b.element));
        if (!blocks.length) return [];
        state.activeItems = blocks.map(({ element, text, id }) => ({
          id, element, level: 4, title: clipped(text, 48), excerpt: clipped(text, 180), top: absoluteTop(element), position: normalizedPosition(element), fallback: true
        }));
        const desired = Math.max(1, Math.min(24, Math.ceil(maximumScroll() / Math.max(window.innerHeight * 1.35, 640)) + 1)), selected = [];
        for (let i = 0; i < desired; i += 1) {
          const item = state.activeItems[desired === 1 ? 0 : Math.round((i / (desired - 1)) * (blocks.length - 1))];
          if (item && !selected.some((e) => e.element === item.element)) selected.push(item);
        }
        return selected;
      };
      const postSections = () => window.webkit?.messageHandlers?.contentRailSections?.postMessage({
        loadToken: loadToken(), sections: state.items.map((item, i) => ({ id: item.id, position: item.position, level: item.level, title: item.title, excerpt: item.excerpt, metadata: metadata(i, state.items.length, item.fallback) }))
      });
      const applyActive = (req = "unknown") => {
        const reason = req === "scroll" ? (Date.now() <= state.userScrollUntil ? "scroll" : "programmatic") : req;
        const candidates = state.activeItems.length ? state.activeItems : state.items;
        if (!candidates.length) { if (state.activeID) { state.activeID = ""; window.webkit?.messageHandlers?.contentRailActive?.postMessage({ id: "", reason, loadToken: loadToken() }); } return; }
        const readingLine = window.scrollY + window.innerHeight * 0.32; let active = candidates[0];
        for (const item of candidates) { if (item.top <= readingLine) active = item; else break; }
        if (active.id === state.activeID) return;
        state.activeID = active.id; window.webkit?.messageHandlers?.contentRailActive?.postMessage({ id: active.id, title: active.title, reason, loadToken: loadToken() });
      };
      const updateActive = (r = "unknown") => { window.cancelAnimationFrame(state.activeFrame); state.activeFrame = window.requestAnimationFrame(() => applyActive(r)); };
      const scan = (r = "unknown") => { const h = headingSections(); state.activeItems = h; state.items = (h.length ? h : fallbackSections()).sort((a, b) => a.top - b.top); postSections(); updateActive(r); };
      const scheduleScan = (r) => { state.pendingScanReason = r; window.clearTimeout(state.scanTimer); state.scanTimer = window.setTimeout(() => scan(state.pendingScanReason), 160); };
      const scrollTo = (id) => {
        const item = (state.activeItems.length ? state.activeItems : state.items).find((c) => c.id === id);
        if (!item?.element) return false;
        window.WeiBeiMotion.scrollIntoView(item.element, { block: "start", inline: "nearest", viewportOffsetY: -44,
          duration: \(WeiBeiMotionTokens.durationMdExit * 1000), easing: "\(WeiBeiMotionTokens.easeInOut.cssTiming)",
          onFinish: () => { state.activeID = id; window.webkit?.messageHandlers?.contentRailActive?.postMessage({ id, reason: "jump", loadToken: loadToken() }); }
        });
        return true;
      };
      const markUserScrollIntent = () => { state.userScrollUntil = Date.now() + 900; };
      window.WeiBeiContentRail = { installed: true, scan: () => scan("initial"), setLanguage: (lang) => { state.english = lang === "english"; postSections(); }, scrollTo };
      for (const name of ["wheel", "touchmove", "pointerdown"]) window.addEventListener(name, markUserScrollIntent, { passive: true });
      window.addEventListener("keydown", (e) => { if (["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "].includes(e.key)) markUserScrollIntent(); }, { passive: true });
      window.addEventListener("scroll", () => updateActive("scroll"), { passive: true });
      window.addEventListener("resize", () => scheduleScan("resize"), { passive: true });
      const root = document.body || document.documentElement;
      new MutationObserver(() => scheduleScan("mutation")).observe(root, { childList: true, characterData: true, subtree: true });
      if (window.ResizeObserver) new ResizeObserver(() => scheduleScan("resize")).observe(root);
      window.requestAnimationFrame(() => scan("initial"));
    })();
    """
    }

    static func readerStyleScript(for mode: WeiBeiAppearanceMode, adaptsDocumentColors: Bool = true) -> String {
        let t = WeiBeiNativePalette.cssHex(for: mode), officeLink = weiBeiCSSColor(WeiBeiNativePalette.accent(for: .paper))
        let maskRGB = WeiBeiNativePalette.documentMaskFill(for: mode).cgColor.components!.prefix(3).map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
        let selectionCSS = ":root{--weibei-document-mask:rgb(\(maskRGB));--weibei-note-fill:\(t.paperRaised);--weibei-note-ink:\(t.ink);--weibei-note-muted:\(t.muted);--weibei-note-accent:\(t.accent)}:where(#office-document) a{color:\(officeLink)}::selection{background:\(t.selection);color:\(t.ink)}.weibei-selection-ask-mark{text-decoration-line:underline;text-decoration-color:\(t.accent);text-decoration-thickness:1.5px;text-underline-offset:3px;cursor:pointer;background:color-mix(in srgb,\(t.accent) 12%,transparent);border-radius:2px}.weibei-selection-ask-mark:hover{background:color-mix(in srgb,\(t.accent) 20%,transparent)}"
        let adaptiveCSS = !adaptsDocumentColors ? "" : "html,body{color-scheme:\(mode.isDark ? "dark" : "light");background-color:transparent!important}body,main,article,section,div,p,li,blockquote,td,th,span{color:\(t.ink)!important;\(mode.isDark ? "background-color:transparent!important;" : "")}table,th,td{border-color:color-mix(in srgb,\(t.ink) 18%,transparent)!important}" + (mode.isDark
            ? "a{color:\(t.link)!important;text-decoration-color:color-mix(in srgb,\(t.link) 55%,transparent)!important}h1,h2,h3{color:\(t.link)!important}blockquote{border-left-color:color-mix(in srgb,\(t.accent) 62%,transparent)!important;background-color:color-mix(in srgb,\(t.accent) 10%,transparent)!important;color:\(t.ink)!important}code{background-color:rgba(255,255,255,.05)!important;color:\(t.link)!important}pre{background-color:\(t.paperRaised)!important;border-color:color-mix(in srgb,\(t.ink) 18%,transparent)!important;color:\(t.ink)!important}table{background-color:rgba(255,255,255,.02)!important}th{color:\(t.link)!important;background-color:color-mix(in srgb,\(t.link) 10%,transparent)!important}"
            : "[data-weibei-paper-surface]{background-color:transparent!important}a{color:\(t.link)!important}code{background-color:color-mix(in srgb,\(t.ink) 6%,transparent)!important;color:\(t.muted)!important}pre{background-color:color-mix(in srgb,\(t.ink) 5%,transparent)!important;border-color:color-mix(in srgb,\(t.ink) 18%,transparent)!important}")
        return """
        (() => {
          const css = \(ReaderWebSearch.json(selectionCSS + "\n" + adaptiveCSS)), adapts = \(adaptsDocumentColors), appearance = \(ReaderWebSearch.json(mode.webThemeName));
          let style = document.getElementById("weibei-reader-style");
          if (!style) { style = Object.assign(document.createElement("style"), { id: "weibei-reader-style" }); document.head.appendChild(style); }
          document.documentElement.dataset.weibeiTheme = adapts ? appearance : "original";
          const office = document.getElementById("office-document"); office?.toggleAttribute("data-weibei-adapts-colors", adapts);
          style.textContent = office ? \(ReaderWebSearch.json(selectionCSS)) : css;
          document.querySelectorAll("[data-weibei-paper-surface]").forEach((el) => el.removeAttribute("data-weibei-paper-surface"));
          if (!office && adapts && appearance === "paper") {
            Array.from(document.querySelectorAll("main,article,section,div,aside,header,footer,table,thead,tbody,tr,td,th")).slice(0, 2500).forEach((el) => {
              const v = (getComputedStyle(el).backgroundColor.match(/[\\d.]+/g) || []).map(Number); if (v.length < 3) return;
              const rgb = v.slice(0, 3).map((x) => Math.max(...v.slice(0, 3)) <= 1.01 ? x * 255 : x), alpha = v.length > 3 ? v[3] : 1, m = Math.min(...rgb);
              if (alpha > 0.05 && m >= 238 && Math.max(...rgb) - m <= 18) el.setAttribute("data-weibei-paper-surface", "");
            });
          }
        })();
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: WebReaderRepresentable, contentRailTarget: WebReaderContentRailTarget?, loadedSignature: String?
        var snapshotsImportedHTML = false, lastAppliedSelectionAskMarks = "", lastAppliedSelectionRemarkMarks = ""
        let htmlResourceSchemeHandler = WebReaderResourceSchemeHandler()
        weak var webView: WKWebView?

        private var htmlLoadTask: Task<Void, Never>?, readerLoadToken = "", translationDocumentReady = false
        private let webSearchSession = ReaderWebSearchSession(), translation = ReaderWebTranslation()
        private var lastAppliedContentRailTargetRequestID: UUID?, searchAndMarksApplyScheduled = false, reduceMotion = false, isOfficeDocument = false

        init(_ parent: WebReaderRepresentable) { (self.parent, self.contentRailTarget) = (parent, parent.contentRailTarget) }
        private func onMain(_ work: @escaping @MainActor () -> Void) { Task { @MainActor in work() } }

        func stopTranslationForLoad(in view: WKWebView) {
            translationDocumentReady = false
            translation.stop(in: view)
        }
        func updateTranslation(in view: WKWebView) {
            let ctx = parent.hidesHostedDocument ? nil : parent.translationContext
            translation.update(in: view, context: translationDocumentReady ? ctx : nil,
                               rootSelector: isOfficeDocument ? "#office-document" : "body",
                               snapshotImportedHTML: snapshotsImportedHTML, onStatus: parent.onTranslationStatus)
        }
        func updateReduceMotion(_ value: Bool, in view: WKWebView) {
            guard reduceMotion != value else { return }
            reduceMotion = value
            view.evaluateJavaScript("document.documentElement.dataset.weibeiReduceMotion = '\(value ? "true" : "false")'")
        }
        func applyInterfaceLanguage(in view: WKWebView) {
            let lang = ReaderWebSearch.json(parent.interfaceLanguage == .english ? "english" : "chinese")
            view.evaluateJavaScript("(() => { const l = \(lang); window.WeiBeiMarpControls?.setLanguage(l); if (window.WeiBeiOffice?.setLanguage) window.WeiBeiOffice.setLanguage(l); else window.WeiBeiContentRail?.setLanguage?.(l); })();")
        }

        private static let officeRuntime: String = {
            guard let url = WeiBeiResources.officeRuntimeURL, let compressed = try? Data(contentsOf: url),
                  let decoded = try? (compressed as NSData).decompressed(using: .zlib),
                  let script = String(data: decoded as Data, encoding: .utf8) else { preconditionFailure("The bundled Office reader is missing") }
            return script.replacingOccurrences(of: "</script", with: "<\\/script")
        }()

        private func beginDocumentLoad(office: Bool, in view: WKWebView) -> String {
            isOfficeDocument = office
            view.stopLoading()
            cancelHTMLLoad()
            let token = UUID().uuidString.lowercased()
            readerLoadToken = token
            return token
        }

        @MainActor
        func loadOffice(at url: URL, revision: UInt64, language: WeiBeiInterfaceLanguage, into view: WKWebView) {
            let loadToken = beginDocumentLoad(office: true, in: view)
            guard let baseURL = htmlResourceSchemeHandler.activate(rootDirectory: url.deletingLastPathComponent()) else {
                _ = view.loadHTMLString("<p>\(language.text("无法访问这份文稿，请确认文件仍在课程文件夹中。", "Cannot open this document. Check that the file is still in the course folder."))</p>", baseURL: nil)
                return
            }
            let fileURL = baseURL.appendingPathComponent(url.lastPathComponent), nonce = UUID().uuidString
            view.loadHTMLString("""
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-\(nonce)' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; font-src data: blob:; media-src data: blob:; connect-src weibeihtml:; base-uri 'none'; frame-src 'none'">
            <style>html,body{margin:0;padding:0}body{font:15px/1.7 -apple-system}#office-document{padding:16px;box-sizing:border-box;min-height:100vh}#office-document[data-weibei-adapts-colors]::after{content:"";position:fixed;inset:0;background:var(--weibei-document-mask);mix-blend-mode:multiply;pointer-events:none;z-index:2147483647}.docx-wrapper{padding:0!important;background:transparent!important}.docx-wrapper>section.docx{margin-bottom:16px;box-shadow:none!important}.office-note-trigger,.office-note header button{width:26px;height:26px;box-sizing:border-box;display:grid;place-items:center;padding:4px;border:1px solid color-mix(in srgb,var(--weibei-note-ink) 16%,transparent);border-radius:7px;color:var(--weibei-note-muted);background:rgb(from var(--weibei-note-fill) r g b / .94);cursor:pointer}.office-note-trigger{position:absolute;right:8px;box-shadow:0 1px 4px #0002}.office-note-trigger:hover,.office-note header button:hover{color:var(--weibei-note-ink)}.office-note-trigger:focus-visible,.office-note header button:focus-visible{outline:2px solid var(--weibei-note-accent);outline-offset:2px}.office-note-trigger svg,.office-note header svg{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round}.office-note{position:fixed;inset:auto;margin:0;padding:0;width:min(22rem,calc(100vw - 24px));box-sizing:border-box;overflow:hidden;border:1px solid color-mix(in srgb,var(--weibei-note-ink) 16%,transparent);border-radius:9px;background:rgb(from var(--weibei-note-fill) r g b / .97);color:var(--weibei-note-ink);box-shadow:0 8px 28px #0003;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);font:14px/1.65 -apple-system}.office-note:popover-open{display:flex;flex-direction:column}.office-note header{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 12px 8px 16px;flex-shrink:0}.office-note header strong{font-size:13px;font-weight:600}.office-note header button{border:0;background:transparent}.office-note-body{min-height:0;padding:0 16px 14px;overflow:auto;overflow-wrap:anywhere;overscroll-behavior:contain}.office-note-body>p{margin:0 0 10px}.office-note-body>p:last-child{margin-bottom:0}math{font-family:"Cambria Math","STIX Two Math",serif}</style>
            </head><body data-weibei-revision="\(revision)" data-weibei-reader-load-token="\(loadToken)"><main id="office-document"><p role="status">\(language.text("正在读取文稿…", "Reading the document…"))</p></main>
            <script nonce="\(nonce)">\(Self.officeRuntime)</script>
            <script nonce="\(nonce)">window.WeiBeiOffice.open(\(ReaderWebSearch.json(fileURL.absoluteString)),\(ReaderWebSearch.json(url.pathExtension.lowercased())),\(ReaderWebSearch.json(language == .english ? "english" : "chinese")));</script>
            </body></html>
            """, baseURL: baseURL)
        }

        @MainActor
        func loadUTF8HTML(at url: URL, signature: String, into view: WKWebView) {
            let loadToken = beginDocumentLoad(office: false, in: view)
            htmlLoadTask = Task { @MainActor [weak self, weak view] in
                let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url, options: [.mappedIfSafe]) }.value
                guard !Task.isCancelled, let self, let view, webView === view, readerLoadToken == loadToken, loadedSignature == signature else { return }
                htmlLoadTask = nil
                guard let data, let raw = String(data: data, encoding: .utf8),
                      let baseURL = htmlResourceSchemeHandler.activate(rootDirectory: url.deletingLastPathComponent()) else {
                    _ = view.loadHTMLString("<p style=\"font: 15px -apple-system; padding: 24px\">无法读取这个 HTML 文件。请确认文件存在且可访问。</p>", baseURL: nil)
                    return
                }
                view.load(Data(self.taggedHTML(raw, token: loadToken).utf8), mimeType: "text/html", characterEncodingName: "utf-8", baseURL: baseURL)
            }
        }

        func taggedHTML(_ html: String, token: String? = nil) -> String {
            let token = token ?? UUID().uuidString.lowercased()
            (isOfficeDocument, readerLoadToken) = (false, token)
            var tagged = html
            let insertion = tagged.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive])?.upperBound ?? tagged.startIndex
            tagged.insert(contentsOf: "<meta name=\"weibei-reader-load-token\" content=\"\(token)\">", at: insertion)
            return tagged
        }

        func cancelHTMLLoad() {
            htmlLoadTask?.cancel()
            htmlLoadTask = nil
            htmlResourceSchemeHandler.deactivate()
        }

        func scheduleSearchAndMarksApply(in view: WKWebView) {
            guard !searchAndMarksApplyScheduled else { return }
            searchAndMarksApplyScheduled = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                self.searchAndMarksApplyScheduled = false
                self.applySearch(in: view)
                self.applySelectionMarksIfNeeded()
            }
        }

        func applySelectionMarksIfNeeded() {
            guard let webView else { return }
            let ask = parent.selectionAskMarks, remark = parent.selectionRemarkMarks
            if isOfficeDocument {
                guard ask != lastAppliedSelectionAskMarks || remark != lastAppliedSelectionRemarkMarks else { return }
                (lastAppliedSelectionAskMarks, lastAppliedSelectionRemarkMarks) = (ask, remark)
                return webView.evaluateJavaScript("window.WeiBeiOffice?.applyMarks(\(ask), \(remark));")
            }
            if ask != lastAppliedSelectionAskMarks {
                lastAppliedSelectionAskMarks = ask
                webView.evaluateJavaScript("window.WeiBeiSelectionAskMarks?.apply(\(ask));", completionHandler: nil)
            }
            if remark != lastAppliedSelectionRemarkMarks {
                lastAppliedSelectionRemarkMarks = remark
                webView.evaluateJavaScript("window.WeiBeiRemarkMarks?.apply(\(remark));", completionHandler: nil)
            }
        }

        private func finishDocumentLoad(in view: WKWebView, applyStyleAndLanguage: Bool, enableTranslation: Bool) {
            webSearchSession.resetQuery()
            (lastAppliedContentRailTargetRequestID, lastAppliedSelectionAskMarks, lastAppliedSelectionRemarkMarks) = (nil, "", "")
            if applyStyleAndLanguage {
                view.evaluateJavaScript(WebReaderRepresentable.readerStyleScript(for: parent.appearanceMode, adaptsDocumentColors: parent.adaptsDocumentColors))
                applyInterfaceLanguage(in: view)
                view.evaluateJavaScript("document.documentElement.dataset.weibeiReduceMotion = '\(reduceMotion ? "true" : "false")'")
            }
            applySearch(in: view)
            applyContentRailTarget(in: view)
            applySelectionMarksIfNeeded()
            if enableTranslation {
                translationDocumentReady = true
                updateTranslation(in: view)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body as? [String: Any], validToken = body?["loadToken"] as? String == readerLoadToken
            switch message.name {
            case "htmlResourceIssues":
                guard message.frameInfo.isMainFrame, validToken, let body else { return }
                let missing = (body["missing"] as? [String] ?? []).prefix(100).map { String($0.prefix(160)) }
                onMain { self.parent.onResourceIssuesChange(missing) }
            case "selectionAskMark", "remarkMark":
                let isAsk = message.name == "selectionAskMark"
                guard validToken, let id = body?[isAsk ? "threadId" : "recordId"] as? String, !id.isEmpty else { return }
                let anchor = SelectionAnchorContentPoint.fromWebPayload(body?["rect"] as? [String: Any] ?? [:], in: webView)
                let handler = isAsk ? parent.onSelectionAskMark : parent.onSelectionRemarkMark
                onMain { handler(id, anchor) }
            case "officeSourceChanged":
                if validToken { parent.onResourceIssuesChange(["原文已更新，这条摘录的原位置需要重新确认。摘录内容仍保留在笔记中。"]) }
            case "officeReady":
                guard validToken, let body else { return }
                if body["loaded"] as? Bool == true {
                    if let webView { finishDocumentLoad(in: webView, applyStyleAndLanguage: false, enableTranslation: true) }
                    else { (lastAppliedSelectionAskMarks, lastAppliedSelectionRemarkMarks, translationDocumentReady) = ("", "", true) }
                } else {
                    (lastAppliedSelectionAskMarks, lastAppliedSelectionRemarkMarks) = ("", "")
                    if body["error"] != nil {
                        translationDocumentReady = false
                        if let webView { updateTranslation(in: webView) }
                    }
                    applySelectionMarksIfNeeded()
                }
            case "plainTextPosition":
                if validToken, let offset = body?["offset"] as? Int, offset >= 0 { parent.onPlainTextPositionChange(offset) }
            case "contentRailSections":
                let rows: [[String: Any]]
                if validToken, let bodyRows = body?["sections"] as? [[String: Any]] { rows = bodyRows }
                else if let bodyRows = message.body as? [[String: Any]], bodyRows.first?["loadToken"] as? String == readerLoadToken { rows = bodyRows }
                else { return }
                let sections = rows.compactMap { row -> WebReaderContentRailSection? in
                    guard let id = row["id"] as? String, let title = row["title"] as? String,
                          let pos = (row["position"] as? NSNumber)?.doubleValue, let lvl = (row["level"] as? NSNumber)?.intValue else { return nil }
                    return WebReaderContentRailSection(id: id, position: CGFloat(pos), level: lvl, title: title,
                                                       excerpt: row["excerpt"] as? String ?? "", metadata: row["metadata"] as? String ?? "HTML")
                }
                onMain { self.parent.onContentRailChange(sections) }
            case "contentRailActive":
                guard validToken else { return }
                let id = body?["id"] as? String, title = body?["title"] as? String
                let reason = (body?["reason"] as? String).flatMap(WebReaderContentRailEventReason.init(rawValue:)) ?? .unknown
                onMain { self.parent.onContentRailActiveChange(WebReaderContentRailActiveChange(id: id?.isEmpty == false ? id : nil, title: title, reason: reason)) }
            default:
                let text: String, anchor: SelectionPopoverAnchor?
                if validToken, let body, let bodyText = body["text"] as? String {
                    (text, anchor) = (bodyText, SelectionAnchorContentPoint.fromWebPayload(body, in: webView))
                    if body["clearSourceHighlight"] as? Bool == true { onMain { self.parent.onDocumentTap() } }
                } else if let bodyText = message.body as? String {
                    (text, anchor) = (bodyText, nil)
                } else { return }
                onMain { self.parent.onSelectionChange(text, anchor) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let completedLoadToken = readerLoadToken
            webView.evaluateJavaScript("document.querySelector('meta[name=\"weibei-reader-load-token\"]')?.content || document.body?.dataset.weibeiReaderLoadToken || ''") { [weak self, weak webView] value, _ in
                guard let self, let webView, self.webView === webView, self.readerLoadToken == completedLoadToken,
                      value as? String == completedLoadToken else { return }
                self.finishDocumentLoad(in: webView, applyStyleAndLanguage: true, enableTranslation: !self.isOfficeDocument)
            }
        }

        func applySearch(in view: WKWebView) {
            webSearchSession.apply(parent.search, root: isOfficeDocument ? "#office-document" : "body", in: view) { [weak self] in
                self?.parent.search ?? ReaderSearchBridge()
            }
        }

        func applyContentRailTarget(in view: WKWebView) {
            guard let target = contentRailTarget, target.requestID != lastAppliedContentRailTargetRequestID else { return }
            let loadToken = readerLoadToken
            view.evaluateJavaScript("window.WeiBeiContentRail?.scrollTo(\(ReaderWebSearch.json(target.id)))") { [weak self] value, error in
                guard let self, self.readerLoadToken == loadToken, self.contentRailTarget?.requestID == target.requestID else { return }
                self.lastAppliedContentRailTargetRequestID = target.requestID
                if error == nil, value as? Bool == true { return }
                self.onMain {
                    self.parent.onContentRailTargetUnavailable(target.requestID)
                    view.evaluateJavaScript("window.WeiBeiContentRail?.scan()")
                }
            }
        }
    }
}

private struct ReaderStateMessage: View {
    var title: String, detail: String, systemImage: String, action: (title: String, handler: () -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).weiBeiText(18, weight: .medium).foregroundStyle(WeiBeiTheme.accent.opacity(0.62))
            Text(title).weiBeiText(18, weight: .semibold, design: .serif).foregroundStyle(WeiBeiTheme.ink)
            Text(detail).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).multilineTextAlignment(.center).lineLimit(2)
            if let action {
                Button(action.title, action: action.handler).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.accent).buttonStyle(.plain).padding(.top, 4)
            }
        }.frame(maxWidth: 320).frame(maxWidth: .infinity, maxHeight: .infinity).background(WeiBeiTheme.paper)
    }
}

struct ContextualContentListButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    let kind: ContextualContentKind
    var body: some View {
        let title = kind == .note ? store.ui("选择其他笔记", "Choose another note") : store.ui("选择其他资料", "Choose another material")
        let openList = { store.showContextualBrowser(kind) }
#if targetEnvironment(macCatalyst)
        if kind == .material {
            CatalystReaderIconButton(symbol: "list.bullet", title: title, identifier: "contextual-material-list-button", size: 24, action: openList)
        } else {
            Button(action: openList) { Image(systemName: "list.bullet") }
                .buttonStyle(WeiBeiIconButtonStyle(size: 24)).accessibilityLabel(Text(title))
                .accessibilityIdentifier("contextual-note-list-button").help(title)
        }
#else
        Button(action: openList) { Image(systemName: "list.bullet") }
            .buttonStyle(WeiBeiIconButtonStyle(size: 24)).accessibilityLabel(Text(title))
            .accessibilityIdentifier(kind == .note ? "contextual-note-list-button" : "contextual-material-list-button").help(title)
#endif
    }
}

@MainActor
final class ReaderPlainTextPosition {
    private(set) var materialID: String?
    var offset = 0, openingOffset = 0, captureNativeOffset: (() -> Int?)?
    private var document: (url: URL, revision: UInt64, offset: Int, id: UUID, html: String)?

    func forMaterial(_ id: String) -> ReaderPlainTextPosition {
        if materialID != id {
            (materialID, offset, openingOffset, captureNativeOffset, document) = (id, 0, 0, nil, nil)
        }
        return self
    }

    func bilingualDocument(url: URL, revision: UInt64, generate: () -> String) -> (id: UUID, html: String) {
        if let doc = document, doc.url == url, doc.revision == revision, doc.offset == openingOffset { return (doc.id, doc.html) }
        let id = UUID(), html = generate()
        document = (url, revision, openingOffset, id, html)
        return (id, html)
    }

    func clearBilingualDocument() { document = nil }
}

#if !targetEnvironment(macCatalyst)
private func scrollReaderScrollView(_ scrollView: NSScrollView, to origin: CGPoint) {
    scrollView.contentView.scroll(to: origin)
    scrollView.reflectScrolledClipView(scrollView.contentView)
}

func readerTextViewSelection(in view: NSTextView) -> (String, SelectionPopoverAnchor?) {
    let range = view.selectedRange()
    guard range.length > 0, let stringRange = Range(range, in: view.string) else { return ("", nil) }
    return (String(view.string[stringRange]), SelectionAnchorContentPoint.fromTextRange(range, in: view))
}

private struct SelectablePlainTextReader: NSViewRepresentable {
    let text: String, search: ReaderSearchBridge, appearanceMode: WeiBeiAppearanceMode, hidesHostedDocument: Bool
    let underlineSnippets: [String], readingPosition: ReaderPlainTextPosition?
    let onDocumentTap: () -> Void, onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView(), textView = ReaderSelectableTextView()
        (scrollView.hasVerticalScroller, scrollView.drawsBackground) = (true, false)
        WeiBeiQuietScrollers.configure(scrollView, hasHorizontalScroller: false)
        (textView.isEditable, textView.isSelectable, textView.isRichText, textView.backgroundColor) = (false, true, true, .clear)
        (textView.font, textView.delegate, textView.onDocumentTap) = (.monospacedSystemFont(ofSize: 15, weight: .regular), context.coordinator, onDocumentTap)
        (textView.textContainerInset, textView.autoresizingMask) = (NSSize(width: 18, height: 18), [.width])
        textView.textContainer?.widthTracksTextView = true
        applyTheme(to: textView)
        scrollView.documentView = textView

        readingPosition?.captureNativeOffset = { [weak scrollView, weak textView] in
            guard let scrollView, let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return nil }
            let y = scrollView.contentView.bounds.minY + textView.textContainerInset.height
            return layout.characterIndex(for: CGPoint(x: 0, y: y - textView.textContainerOrigin.y), in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        }
        if let offset = readingPosition?.offset, offset > 0 {
            DispatchQueue.main.async { [weak scrollView, weak textView] in
                guard let scrollView, let textView, offset < textView.string.utf16.count,
                      let layout = textView.layoutManager, let container = textView.textContainer else { return }
                scrollView.layoutSubtreeIfNeeded()
                let glyph = layout.glyphRange(forCharacterRange: NSRange(location: offset, length: 1), actualCharacterRange: nil)
                let origin = scrollView.contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: 0, y: layout.boundingRect(forGlyphRange: glyph, in: container).minY),
                                                                              size: scrollView.contentView.bounds.size)).origin
                scrollReaderScrollView(scrollView, to: origin)
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        scrollView.isHidden = hidesHostedDocument
        guard let textView = scrollView.documentView as? ReaderSelectableTextView else { return }
        let c = context.coordinator, query = ReaderSearch.cleaned(search.query)
        textView.onDocumentTap = onDocumentTap
        let sourceChanged = !c.initialized || !Self.isSameText(c.parent.text, text)
        let queryChanged = !c.initialized || c.searchCursor.query != query
        let appearanceChanged = !c.initialized || c.parent.appearanceMode != appearanceMode || c.parent.customAccent != customAccent
        let snippetsChanged = !c.initialized || c.parent.underlineSnippets != underlineSnippets
        (c.parent, c.initialized) = (self, true)

        if appearanceChanged { applyTheme(to: textView) }
        let matches = (sourceChanged || queryChanged) ? ReaderSearch.matches(in: text, query: query) : c.matches
        if sourceChanged || queryChanged || appearanceChanged || snippetsChanged {
            applyAttributedText(to: textView, matches: matches, preservesReadingPosition: !sourceChanged, coordinator: c)
        }
        c.applySearch(query, matches: matches, changed: sourceChanged || queryChanged, in: textView)
    }

    private func applyAttributedText(to textView: NSTextView, matches: [NSRange], preservesReadingPosition: Bool, coordinator: Coordinator) {
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .regular), .foregroundColor: WeiBeiNativePalette.ink(for: appearanceMode)
        ])
        let accent = customAccent?.platformColor ?? WeiBeiNativePalette.defaultAccent(for: appearanceMode)
        if !underlineSnippets.isEmpty {
            let ns = text as NSString
            let underline: [NSAttributedString.Key: Any] = [.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: accent]
            for snippet in underlineSnippets {
                let needle = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                guard needle.count >= 4 else { continue }
                var loc = 0
                while loc < attributed.length {
                    let found = ns.range(of: needle, options: [], range: NSRange(location: loc, length: attributed.length - loc))
                    guard found.location != NSNotFound else { break }
                    attributed.addAttributes(underline, range: found)
                    loc = NSMaxRange(found)
                }
            }
        }
        if !matches.isEmpty {
            let highlight = accent.withAlphaComponent(0.24)
            matches.forEach { attributed.addAttribute(.backgroundColor, value: highlight, range: $0) }
        }
        let scrollView = textView.enclosingScrollView, readingOrigin = scrollView?.contentView.bounds.origin
        coordinator.withoutSelectionReports {
            let selectedRange = textView.selectedRange()
            textView.textStorage?.setAttributedString(attributed)
            if NSMaxRange(selectedRange) <= attributed.length { textView.setSelectedRange(selectedRange) }
        }
        if preservesReadingPosition, let scrollView, let readingOrigin { scrollReaderScrollView(scrollView, to: readingOrigin) }
    }

    private func applyTheme(to textView: NSTextView) {
        let ink = WeiBeiNativePalette.ink(for: appearanceMode)
        (textView.textColor, textView.insertionPointColor) = (ink, ink)
        textView.selectedTextAttributes = [.backgroundColor: WeiBeiNativePalette.selectionFill(for: appearanceMode),
                                           .foregroundColor: WeiBeiNativePalette.selectedText(for: appearanceMode)]
    }

    private static func isSameText(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs.utf8.count == rhs.utf8.count else { return false }
        let same = lhs.utf8.withContiguousStorageIfAvailable { a in
            rhs.utf8.withContiguousStorageIfAvailable { b in a.baseAddress != nil && a.baseAddress == b.baseAddress && a.count == b.count } ?? false
        } ?? false
        return same || lhs == rhs
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SelectablePlainTextReader, initialized = false, searchCursor = ReaderSearchCursor(), matches: [NSRange] = []
        private var cachedResults: [ReaderSearchResult] = [], searchOrigin: (point: CGPoint, range: NSRange)?, suppressSelectionReport = false

        init(_ parent: SelectablePlainTextReader) { self.parent = parent }

        func withoutSelectionReports(_ update: () -> Void) {
            suppressSelectionReport = true
            defer { suppressSelectionReport = false }
            update()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !suppressSelectionReport, let textView = notification.object as? NSTextView else { return }
            let (text, anchor) = readerTextViewSelection(in: textView)
            parent.onSelectionChange(text, anchor)
        }

        func applySearch(_ query: String, matches newMatches: [NSRange], changed: Bool, in textView: NSTextView) {
            let search = parent.search
            guard let step = searchCursor.advance(query: query, navigationRequest: search.navigationRequest,
                                                  sessionID: search.sessionID, returnRequest: search.returnRequest, extraChange: changed) else { return }
            if step.sessionChanged { searchOrigin = nil }
            if step.queryChanged {
                matches = newMatches
                let text = textView.string
                var iter = text.utf16.makeIterator(), offset = 0, line = 1
                cachedResults = matches.enumerated().map { idx, range in
                    if range.location < offset { (iter, offset, line) = (text.utf16.makeIterator(), 0, 1) }
                    while offset < range.location, let unit = iter.next() {
                        if unit == 10 { line += 1 }
                        offset += 1
                    }
                    let snip = ReaderSearch.snippet(in: text, around: range)
                    return ReaderSearchResult(id: idx, pageIndex: 0, preview: snip.text, location: "第 \(line) 行", matchRange: snip.matchRange)
                }
            }
            if !step.returned, step.navigated { searchCursor.select(search.requestedIndex, count: matches.count) }
            search.onResults(step.query, cachedResults, searchCursor.resultIndex)
            if step.returned {
                if let origin = searchOrigin, let scrollView = textView.enclosingScrollView {
                    withoutSelectionReports { textView.setSelectedRange(origin.range) }
                    scrollReaderScrollView(scrollView, to: origin.point)
                }
                searchOrigin = nil
                return
            }
            guard !step.query.isEmpty else { return textView.setSelectedRange(NSRange(location: 0, length: 0)) }
            parent.onSelectionChange("", nil)
            guard step.navigated, matches.indices.contains(searchCursor.resultIndex) else { return }
            if searchOrigin == nil, let clip = textView.enclosingScrollView?.contentView { searchOrigin = (clip.bounds.origin, textView.selectedRange()) }
            let range = matches[searchCursor.resultIndex]
            withoutSelectionReports { textView.setSelectedRange(range) }
            textView.scrollRangeToVisible(range)
        }
    }
}

private class ReaderSelectableTextView: NSTextView {
    var onDocumentTap: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onDocumentTap()
        super.mouseDown(with: event)
    }
}

struct EscapeKeyBridge: NSViewRepresentable {
    var isEnabled = true
    var onEscape: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(isEnabled: isEnabled, onEscape: onEscape) }
    func makeNSView(context: Context) -> NSView {
        context.coordinator.installMonitor()
        return NSView()
    }
    func updateNSView(_ view: NSView, context: Context) { (context.coordinator.isEnabled, context.coordinator.onEscape) = (isEnabled, onEscape) }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.removeMonitor() }

    final class Coordinator {
        var isEnabled: Bool, onEscape: () -> Void
        private var monitor: Any?
        init(isEnabled: Bool, onEscape: @escaping () -> Void) { (self.isEnabled, self.onEscape) = (isEnabled, onEscape) }

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let hasSheet = [event.window, NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }.contains { $0.sheetParent != nil || $0.attachedSheet != nil }
                guard event.keyCode == 53, let self,
                      Self.shouldHandleEscape(isEnabled: self.isEnabled, hasModalWindow: NSApp.modalWindow != nil, hasActiveSheet: hasSheet) else { return event }
                self.onEscape()
                return nil
            }
        }
        static func shouldHandleEscape(isEnabled: Bool, hasModalWindow: Bool, hasActiveSheet: Bool) -> Bool {
            isEnabled && !hasModalWindow && !hasActiveSheet
        }
        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
