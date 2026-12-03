#if targetEnvironment(macCatalyst)
import UIKit
private typealias ReaderRepresentable = UIViewRepresentable
typealias ReaderOverlayView = UIView
#else
import AppKit
private typealias ReaderRepresentable = NSViewRepresentable
typealias ReaderOverlayView = NSView
#endif
import Foundation
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WeiBeiCore
import WebKit



/// 浮动标题可选的行内重命名支持：传入后标题可点击进入编辑，提交 / 取消由调用方负责。
struct HoverTitleRename {
    let draft: Binding<String>
    let isEditing: Bool
    let hint: String
    let begin, commit, cancel: () -> Void
}

private struct ImmersiveTitleMaterial: ViewModifier {
    static let contentInset: CGFloat = 12
    static let cornerRadius: CGFloat = 8
    let isDark: Bool

    var edge: Color { WeiBeiTheme.hairline.opacity(isDark ? 0.52 : 0.48) }
    var shadow: Color { Color.black.opacity(isDark ? 0.42 : 0.08) }
    var fill: Color { WeiBeiTheme.paperRaised.opacity(isDark ? 0.88 : 0.92) }

    func body(content: Content) -> some View {
        content
            .background { surface(RoundedRectangle(cornerRadius: Self.cornerRadius)).allowsHitTesting(false) }
            .shadow(color: shadow, radius: 9, y: 4)
    }

    func surface<Outline: Shape>(_ outline: Outline) -> some View {
        outline
            .fill(fill)
            .overlay { outline.stroke(edge, lineWidth: 1) }
    }
}

struct ImmersiveHoverTitleView<Actions: View>: View {
    let mark: String
    let title: String
    let appearanceMode: WeiBeiAppearanceMode
    var isPinned = false
    var reorderRole: WorkspacePaneRole?
    var titleRename: HoverTitleRename?
    var readerTabHover: ReaderMaterialTabHover?
    @ViewBuilder var actions: () -> Actions

    @State private var visible = false
    @State private var hoveringProbe = false
    @State private var hoveringTitle = false
    @State private var hideTask: DispatchWorkItem?
    @FocusState private var titleFieldFocused: Bool
    /// 重命名文本框是否仍在视图树里（@State 在逃逸闭包里读到的是实时值，
    /// 而 titleRename 是值类型捕获，不能用它判断编辑是否已结束）。
    @State private var renameFieldAlive = false
    /// 重新申请焦点时的程序化 false→true 切换不应触发“失焦即提交”。
    @State private var isReassertingTitleFocus = false

    init(
        mark: String,
        title: String,
        appearanceMode: WeiBeiAppearanceMode,
        isPinned: Bool = false,
        reorderRole: WorkspacePaneRole? = nil,
        titleRename: HoverTitleRename? = nil,
        readerTabHover: ReaderMaterialTabHover? = nil,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.mark = mark
        self.title = title
        self.appearanceMode = appearanceMode
        self.isPinned = isPinned
        self.reorderRole = reorderRole
        self.titleRename = titleRename
        self.readerTabHover = readerTabHover
        self.actions = actions
    }

    var body: some View {
        let material = ImmersiveTitleMaterial(isDark: appearanceMode.isDark)
        let showsTitle = visible || isPinned || titleRename?.isEditing == true
        // CRITICAL: do NOT use maxHeight: .infinity. That expands the overlay's hit-test
        // region over the whole reader/chat pane and kills PDF/text selection + the
        // selection float capsule. Stay top-aligned and only as tall as the strip/chip;
        // parent uses .overlay(alignment: .top). The probe itself must not claim clicks:
        // imported HTML often puts theme / chrome buttons in this same 36pt band.
        ZStack(alignment: .top) {
            HoverPassThroughRegion(onHoverChange: updateProbeHover)
                .frame(maxWidth: .infinity)
                .frame(height: 36)

            if let readerTabHover {
                readerTitleControls
                    .contentShape(Rectangle())
                    .modifier(PaneHeaderReorderModifier(role: showsTitle ? reorderRole : nil, liftsContent: false))
                    .modifier(ReaderMaterialTabs(
                        hover: readerTabHover,
                        showsTitle: showsTitle,
                        onTitleHover: updateTitleHover
                    ))
            } else if showsTitle {
                titleControls
                    .frame(height: 34)
                    .modifier(material)
                    .padding(.top, 7)
                    .contentShape(Rectangle())
                    .onHover(perform: updateTitleHover)
                    // 编辑期间禁用整条拖拽重排，避免高优先级 DragGesture 劫持文本框内的点选。
                    .modifier(PaneHeaderReorderModifier(role: titleRename?.isEditing == true ? nil : reorderRole))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .weiBeiFadeWhenReducingMotion(visible)
        .onChange(of: titleFieldFocused) { _, focused in
            // 失焦视为提交；Esc 取消路径已先把 isEditing 置 false，不会误入这里。
            // 重新申请焦点的程序化 false→true 切换（isReassertingTitleFocus）也不算失焦。
            if !focused, !isReassertingTitleFocus, titleRename?.isEditing == true { titleRename?.commit() }
        }
        .onDisappear {
            hideTask?.cancel()
        }
    }

    private var readerTitleControls: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    hoverMark
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(1)
                if !title.isEmpty {
                    Text(title)
                        .weiBeiText(12, weight: .medium)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                }
            }
            .padding(.trailing, 8)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            actions()
                .layoutPriority(1)
        }
        .padding(.horizontal, ImmersiveTitleMaterial.contentInset)
    }

    private var titleControls: some View {
        HStack(alignment: .center, spacing: 8) {
            // 编辑态不走 ViewThatFits：测量候选会反复重建 NSTextField，
            // selection 被重置回文本开头，光标卡死、无法输入。
            if let titleRename, titleRename.isEditing {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    hoverMark
                    renameField(titleRename)
                }
                .fixedSize(horizontal: true, vertical: false)
                .transition(.opacity)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        hoverMark
                        if !title.isEmpty { titleView }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    hoverMark
                }
                .frame(minWidth: 0, alignment: .leading)
                .transition(.opacity)
            }
            actions()
        }
        .padding(.horizontal, ImmersiveTitleMaterial.contentInset)
    }

    private func updateProbeHover(_ hovering: Bool) {
        hoveringProbe = hovering
        updateVisibility(hovering || hoveringTitle)
    }

    private func updateTitleHover(_ hovering: Bool) {
        hoveringTitle = hovering
        updateVisibility(hovering || hoveringProbe)
    }

    private func updateVisibility(_ hovering: Bool) {
        hideTask?.cancel()
        if hovering {
            withAnimation(WeiBeiMotionTokens.easeOut.animation(WeiBeiMotionTokens.durationSmExit)) {
                visible = true
            }
            return
        }

        let task = DispatchWorkItem {
            // Editing the title keeps the bar up regardless of pointer state.
            guard !renameFieldAlive else { return }
            withAnimation(WeiBeiMotionTokens.easeIn.animation(WeiBeiMotionTokens.durationControl)) {
                visible = false
            }
        }
        hideTask = task
        // ~80ms handover grace between the probe region and the real toolbar; with the
        // fade the bar is fully gone ~200ms after the pointer leaves.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: task)
    }

    private var hoverMark: some View {
        Text(mark)
            .font(WeiBeiTypography.englishBrandFont(size: 9.8, weight: .semibold))
            .tracking(1.15)
            .baselineOffset(0.7)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(WeiBeiTheme.accent.opacity(0.82))
    }

    private func renameField(_ titleRename: HoverTitleRename) -> some View {
        TextField(title, text: titleRename.draft)
            .textFieldStyle(.plain)
            .weiBeiText(12, weight: .medium)
            .foregroundStyle(WeiBeiTheme.ink)
            .frame(width: 220)
            .focused($titleFieldFocused)
            .onSubmit(titleRename.commit)
            .weiBeiOnExitCommand(perform: titleRename.cancel)
            .help(titleRename.hint)
            .onAppear {
                renameFieldAlive = true
                focusTitleField()
            }
            .onDisappear { renameFieldAlive = false }
    }

    /// 编辑态文本框随 `.transition(.opacity)` 动画插入，onAppear 里同步设置
    /// `@FocusState` 时 NSTextField 尚未挂进窗口的响应链，焦点请求被静默丢弃；
    /// 而 `@FocusState` 内部已记录为 true，不会再重试——first responder 一直留在
    /// 笔记正文编辑器（WKWebView），键盘输入全部落进正文。这里推迟到下一
    /// runloop 再申请，并在插入动画结束后复查一次：
    /// 若窗口 first responder 仍不是文本编辑（field editor 是 NSTextView），
    /// 先置 false 再置 true 强制重新申请（重复赋 true 会被当作无变化忽略）；
    /// 程序化切换由 isReassertingTitleFocus 挡住“失焦即提交”。
    private func focusTitleField() {
        DispatchQueue.main.async { titleFieldFocused = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            // 编辑已结束（提交/取消/切换笔记）就不再去抢焦点。
            guard renameFieldAlive else { return }
            // 焦点已在某个文本框里就不再打扰用户输入。
#if !targetEnvironment(macCatalyst)
            guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
#endif
            isReassertingTitleFocus = true
            titleFieldFocused = false
            DispatchQueue.main.async {
                titleFieldFocused = true
                DispatchQueue.main.async { isReassertingTitleFocus = false }
            }
        }
    }

    private var titleView: some View {
        Text(title)
            .weiBeiText(12, weight: .medium)
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(WeiBeiTheme.secondaryInk)
            .layoutPriority(-1)
            .contentShape(Rectangle())
            .onTapGesture { titleRename?.begin() }
            .help(titleRename?.hint ?? "")
    }
}

extension ImmersiveHoverTitleView where Actions == EmptyView {
    init(mark: String, title: String, appearanceMode: WeiBeiAppearanceMode, reorderRole: WorkspacePaneRole? = nil) {
        self.mark = mark
        self.title = title
        self.appearanceMode = appearanceMode
        self.reorderRole = reorderRole
        self.actions = { EmptyView() }
    }
}

@MainActor @Observable
final class ReaderMaterialTabHover {
    enum Region: Hashable { case stack, unfolded }

    private(set) var expandedID: String?
    private(set) var isStackHovered = false
    @ObservationIgnored private var hoveredIDs: [Region: String] = [:]
    @ObservationIgnored private var foldTask: Task<Void, Never>?

    func updateStackPresence(_ hovering: Bool) {
        if isStackHovered != hovering {
            isStackHovered = hovering
        }
    }

    func update(_ hovering: Bool, itemID: String, in region: Region) {
        if hovering {
            // A departing paper may still receive hover events during its transition.
            guard region == .stack || expandedID == itemID else { return }
            hoveredIDs[region] = itemID
            foldTask?.cancel()
            if expandedID != itemID {
                hoveredIDs[.unfolded] = nil
                expandedID = itemID
            }
        } else if hoveredIDs[region] == itemID {
            hoveredIDs[region] = nil
            guard expandedID == itemID, !hoveredIDs.values.contains(itemID) else { return }
            foldTask?.cancel()
            foldTask = Task { @MainActor [weak self] in
                // Give the pointer time to cross from the exposed edge onto the paper.
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        foldTask?.cancel()
        foldTask = nil
        hoveredIDs.removeAll()
        isStackHovered = false
        if expandedID != nil { expandedID = nil }
    }
}

private struct ReaderTitlePanelLayout: Layout {
    let closeSize: CGFloat
    var minimumWidth: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let controls = subviews.first else { return .zero }
        let idealWidth = controls.sizeThatFits(.unspecified).width
        let available = max(0, proposal.width ?? idealWidth)
        let width = min(available, max(minimumWidth, idealWidth))
        let controlSize = controls.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: max(34, max(controlSize.height, closeSize) + 8))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

private struct ReaderTitlePanelContent: Equatable {
    let title: String
    let askedCount: Int
    let showsExcerpts: Bool
    let showsDocumentColors: Bool
    let textScale: CGFloat
}

@MainActor
struct ReaderMaterialTabs: ViewModifier {
    static let stripHeight: CGFloat = 28
    static let compactControlSize: CGFloat = 24
    private static let inlineCloseSize: CGFloat = 18
    private static let slipWidth: CGFloat = 32
    private static let restingSlipHeight: CGFloat = 18
    private static let selectedSlipHeight: CGFloat = 21
    private static let bloomedSlipHeight: CGFloat = 25

    static func minimumPaneWidth(textScale: CGFloat) -> CGFloat {
        let inset = ImmersiveTitleMaterial.cornerRadius + ImmersiveTitleMaterial.contentInset
        return max(slipWidth, compactControlSize * textScale) + 2 * inset
    }

    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let hover: ReaderMaterialTabHover
    let showsTitle: Bool
    let onTitleHover: (Bool) -> Void

    private var material: ImmersiveTitleMaterial {
        ImmersiveTitleMaterial(isDark: store.appearanceMode.isDark)
    }

    func body(content: Content) -> some View {
        let materials = store.readerTabMaterials
        let unfolded = materials.first { $0.id == hover.expandedID }
        let showsControls = showsTitle && store.selectedMaterialItem != nil
        let showsGroup = showsControls || unfolded != nil
        let compactStackWidth = Self.slipWidth + CGFloat(max(0, materials.count - 1)) * 19
        let minimumAnchorWidth = min(320 * textScale, max(240 * textScale, compactStackWidth + 24))

        ReaderTitlePanelLayout(
            closeSize: Self.compactControlSize * textScale,
            minimumWidth: minimumAnchorWidth
        ) {
            content
                .opacity(showsGroup ? 1 : 0)
                .allowsHitTesting(showsGroup)
                .accessibilityHidden(!showsGroup)
        }
        .clipped()
        .modifier(material)
        .padding(.top, Self.stripHeight - 1)
        .background(alignment: .topLeading) {
            tabStrip(materials, showsGroup: showsGroup)
                .padding(.horizontal, ImmersiveTitleMaterial.cornerRadius + 4)
        }
        .opacity(showsGroup ? 1 : 0)
        .offset(y: (!reduceMotion && !showsGroup) ? -5 : 0)
        .scaleEffect((!reduceMotion && !showsGroup) ? 0.985 : 1, anchor: .top)
        .allowsHitTesting(showsGroup)
        .accessibilityHidden(!showsGroup)
        .onHover { hovering in
            onTitleHover(hovering)
            if !hovering {
                hover.updateStackPresence(false)
            }
        }
        .animation(
            reduceMotion
                ? nil
                : (showsGroup
                    ? .spring(response: 0.24, dampingFraction: 0.86)
                    : WeiBeiMotionTokens.easeIn.animation(WeiBeiMotionTokens.durationControl)),
            value: showsGroup
        )
        .onChange(of: showsGroup) { _, visible in
            if !visible { hover.dismiss() }
        }
        .onChange(of: materials.map(\.id)) { _, ids in
            if let id = hover.expandedID, !ids.contains(id) { hover.dismiss() }
        }
        .onDisappear { hover.dismiss() }
    }

    private func tabStrip(_ materials: [StudyItem], showsGroup: Bool) -> some View {
        let stackSpacing: CGFloat = hover.expandedID != nil ? 2 : (hover.isStackHovered ? -5 : -13)
        return GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(alignment: .bottom, spacing: stackSpacing) {
                        ForEach(Array(materials.enumerated()), id: \.element.id) { index, item in
                            paperSlip(
                                item,
                                index: index,
                                availableWidth: viewport.size.width,
                                showsGroup: showsGroup
                            )
                            .id(item.id)
                        }
                    }
                    .frame(height: Self.stripHeight, alignment: .bottom)
                    .onHover { hover.updateStackPresence($0) }
                }
                .scrollIndicators(.hidden)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82),
                    value: hover.expandedID
                )
                .animation(
                    reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84),
                    value: hover.isStackHovered
                )
                .animation(
                    reduceMotion ? nil : WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationSm),
                    value: materials.map(\.id)
                )
                .animation(
                    reduceMotion ? nil : WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationSm),
                    value: store.selectedItemID
                )
                .onChange(of: store.selectedItemID, initial: true) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
                .onChange(of: hover.expandedID) { _, id in
                    if let id {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82)) {
                            scroll.scrollTo(id, anchor: .center)
                        }
                    }
                }
                .onChange(of: viewport.size.width) { previous, width in
                    if width < previous, let id = hover.expandedID ?? store.selectedItemID {
                        scroll.scrollTo(id)
                    }
                }
            }
        }
        .frame(height: Self.stripHeight)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(store.ui("已打开的资料", "Open materials"))
    }

    private func paperSlip(
        _ item: StudyItem,
        index: Int,
        availableWidth: CGFloat,
        showsGroup: Bool
    ) -> some View {
        let title = store.displayTitle(for: item)
        let selected = item.id == store.selectedItemID
        let isBloomed = item.id == hover.expandedID
        let maxBloomWidth = min(184 * textScale, max(108, availableWidth - 36))
        let width: CGFloat = isBloomed ? maxBloomWidth : Self.slipWidth
        let height: CGFloat = isBloomed
            ? Self.bloomedSlipHeight
            : (selected ? Self.selectedSlipHeight : Self.restingSlipHeight)
        let label = closeLabel(for: title)
        let isDimmedNeighbor = hover.expandedID != nil && !isBloomed

        return HStack(spacing: 2) {
            Button {
                store.selectReaderTab(item.id)
            } label: {
                ZStack(alignment: .leading) {
                    if isBloomed {
                        Text(title)
                            .weiBeiText(11.5, weight: selected ? .semibold : .medium)
                            .foregroundStyle(selected ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, selected ? 10 : 9)
                            .padding(.top, selected ? 2 : 0)
                            .transition(.opacity)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text(label)) { close(item.id) }
            .help(title + "\n" + store.displaySubtitle(for: item))

            if isBloomed {
                Button {
                    close(item.id)
                } label: {
                    Image(systemName: "xmark")
                        .weiBeiText(8.5, weight: .semibold)
                }
                .buttonStyle(WeiBeiIconButtonStyle(size: Self.inlineCloseSize))
                .accessibilityLabel(label)
                .help(label)
                .padding(.trailing, 8)
                .transition(.scale(scale: 0.78).combined(with: .opacity))
            }
        }
        .frame(width: width, height: height, alignment: .bottom)
        .background {
            ReaderMaterialPaper(
                material: material,
                isSelected: selected,
                isBloomed: isBloomed,
                isDark: store.appearanceMode.isDark
            )
            .allowsHitTesting(false)
        }
        .opacity(isDimmedNeighbor ? 0.78 : 1)
        .offset(y: (!reduceMotion && !showsGroup) ? 12 : 0)
        .animation(
            reduceMotion
                ? nil
                : .spring(response: 0.28, dampingFraction: 0.82)
                    .delay(showsGroup ? Double(min(index, 6)) * 0.022 : 0),
            value: showsGroup
        )
        .zIndex(isBloomed ? 12 : (selected ? 4 : Double(index) * 0.01))
        .contextMenu {
            Button(label) { close(item.id) }
        }
        .onHover { hover.update($0, itemID: item.id, in: .stack) }
    }

    private func close(_ id: String) {
        if hover.expandedID == id { hover.dismiss() }
        store.closeReaderTab(id)
    }

    private func closeLabel(for title: String) -> String {
        store.ui("关闭\(title)", "Close \(title)")
    }
}

private struct ReaderMaterialPaper: View {
    let material: ImmersiveTitleMaterial
    let isSelected: Bool
    let isBloomed: Bool
    let isDark: Bool

    private var depthOverlay: Color {
        (isSelected || isBloomed)
            ? Color.clear
            : Color.black.opacity(isDark ? 0.05 : 0.025)
    }

    var body: some View {
        let shape = ReaderMaterialPaperShape()
        material.surface(shape)
            .overlay {
                shape
                    .fill(depthOverlay)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: 5.5, y: 5.5))
                    path.addLine(to: CGPoint(x: 0, y: 5.5))
                    path.closeSubpath()
                }
                .fill(material.fill)
                .overlay {
                    Path { path in
                        path.move(to: .zero)
                        path.addLine(to: CGPoint(x: 5.5, y: 5.5))
                        path.addLine(to: CGPoint(x: 0, y: 5.5))
                        path.closeSubpath()
                    }
                    .fill(Color.white.opacity(isDark ? 0.06 : 0.35))
                }
                .overlay {
                    Path { path in
                        path.move(to: .zero)
                        path.addLine(to: CGPoint(x: 0, y: 5.5))
                        path.addLine(to: CGPoint(x: 5.5, y: 5.5))
                    }
                    .stroke(material.edge.opacity(0.85), lineWidth: 0.75)
                }
                .shadow(color: material.shadow.opacity(0.65), radius: 1, x: -0.5, y: 0.75)
                .frame(width: 5.5, height: 5.5)
            }
            .overlay(alignment: .topLeading) {
                if isSelected {
                    Capsule()
                        .fill(WeiBeiTheme.accent.opacity(0.75))
                        .frame(width: 7, height: 1.25)
                        .padding(.leading, 6)
                        .padding(.top, 5)
                }
            }
            .shadow(
                color: material.shadow.opacity(isBloomed ? 0.85 : (isSelected ? 0.55 : 0.35)),
                radius: isBloomed ? 5 : 2.5,
                x: isBloomed ? 0 : -1.5,
                y: 0.5
            )
    }
}

private struct ReaderMaterialPaperShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cut = min(5.5, rect.width / 2)
        let radius = min(4, rect.width / 2)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX + radius, y: rect.minY),
                control: CGPoint(x: rect.minX, y: rect.minY)
            )
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cut))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

struct ReaderView: View {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    var showsFloatingTitle = false
    var floatingTitleReorderRole: WorkspacePaneRole? = nil

    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @State private var materialTabHover = ReaderMaterialTabHover()
    @State private var pdfBrowseMode: PDFBrowseMode = .scroll
    @State private var pdfPageIndex = 0
    @State private var pdfPageCount = 0
    /// R6: true when the selected PDF exists on disk but PDFKit cannot parse or
    /// unlock it — the reader then shows the failure page instead of blank paper.
    @State private var pdfDocumentUnreadable = false
    @State private var pdfControlsHovering = false
    @State private var pdfControlsExpanded = false
    /// Two independent timers, two independent tokens: text auto-collapse and
    /// mouse-leave collapse. Re-entering cancels only the leave timer, so the
    /// normal auto-collapse still fires while the pointer stays on the chip.
    @State private var pdfControlsAutoCollapseToken: UUID?
    @State private var pdfControlsLeaveCollapseToken: UUID?
    @State private var pendingPDFPageIndex: Int?
    @State private var pendingPDFPageRequestID: UUID?
    @State private var pendingPDFMaterialID: String?
    @State private var pendingPDFDocumentURL: URL?
    @State private var pdfHasSelectableText: Bool?
    @State private var pdfContentRailItems: [ContentRailItem] = []
    @State private var pdfRailTargetPageIndex: Int?
    /// Page currently under the rail pointer — stale render completions (older pages)
    /// may only fill the loader cache, never replace this page's preview card.
    @State private var pdfRailHoveredPageIndex: Int?
    @State private var htmlResourceIssues: [String] = []
    @State private var htmlIssueDetailsPresented = false
    @State private var htmlContentRailItems: [ContentRailItem] = []
    @State private var htmlContentRailActiveID: String?
    @State private var htmlContentRailTarget: WebReaderContentRailTarget?
    @State private var pendingHTMLVisibleLocation: WebReaderContentRailActiveChange?
    @State private var pendingHTMLContentRailActiveCommit: Task<Void, Never>?
    @State private var markdownSnapshotItemID: String?
    @State private var markdownSnapshotRevision: UInt64?
    @State private var markdownSnapshotText: String?
    @State private var markdownSnapshotFailed = false
    @State private var plainTextPosition = ReaderPlainTextPosition()
    private var translationPreferences = ReaderTranslationPreferences()
    @State private var translationMenuPresented = false
    @State private var bilingualMaterialID: String?
    @State private var bilingualConnection: ReaderTranslationService?
    @State private var translationAttempt = UUID()
    @State private var webTranslationStatus: ReaderTranslationStatus = .idle
    @State private var pdfTranslationPage: (itemID: String, revision: UInt64, page: ReaderPDFTranslationPage)?
    @State private var pdfTranslationResult: PDFTranslationResult?
    @State private var bilingualPDFParagraphPositions: [Int: Int] = [:]
    /// Live pane size from a background probe. Zero until first real measurement.
    @State private var measuredPaneSize: CGSize = .zero

    init(
        showsFloatingTitle: Bool = false,
        floatingTitleReorderRole: WorkspacePaneRole? = nil
    ) {
        self.showsFloatingTitle = showsFloatingTitle
        self.floatingTitleReorderRole = floatingTitleReorderRole
    }

    private var supportsBilingualReading: Bool {
        guard let item = store.selectedMaterialItem, item.url != nil else { return false }
        return item.kind != .pdf || !pdfDocumentUnreadable
    }

    private var bilingualEnabled: Bool {
        bilingualMaterialID != nil && bilingualMaterialID == store.selectedMaterialItem?.id
    }

    private var pdfBilingualEnabled: Bool {
        bilingualEnabled && store.selectedMaterialItem?.kind == .pdf && supportsBilingualReading
    }

    private var pdfSearchActive: Bool {
        !store.effectiveReaderSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var translationService: ReaderTranslationService? { translationPreferences.service(in: store) }

    private var readerTranslationVisible: Bool {
        store.isPaneVisible(.reader)
            && !store.courseWorkspacePresented && !store.settingsPresented && !store.materialPickerPresented
            && !ContentRailMetrics.isRailOnly(availableWidth: measuredPaneSize.width,
                allowed: supportsContentRail)
    }

    private var translationContext: ReaderTranslationContext? {
        guard bilingualEnabled, supportsBilingualReading, readerTranslationVisible,
              let item = store.selectedMaterialItem, let service = translationService, !service.model.isEmpty,
              let bilingualConnection, service.usesSameConnection(as: bilingualConnection) else {
            return nil
        }
        return ReaderTranslationContext(itemID: item.id, revision: item.contentRevision,
                                        attempt: translationAttempt, service: service)
    }

    private struct PDFTranslationRequest: Equatable {
        let context: ReaderTranslationContext
        let page: ReaderPDFTranslationPage
    }

    private struct PDFTranslationResult {
        let request: PDFTranslationRequest
        var translations: [Int: String] = [:]
        var status: ReaderTranslationStatus = .translating
    }

    private var pdfTranslationRequest: PDFTranslationRequest? {
        guard pdfBilingualEnabled,
              let context = translationContext, let page = visiblePDFTranslationPage else { return nil }
        return PDFTranslationRequest(context: context, page: page)
    }

    private var visiblePDFTranslationPage: ReaderPDFTranslationPage? {
        guard let item = store.selectedMaterialItem, let source = pdfTranslationPage,
              source.itemID == item.id, source.revision == item.contentRevision,
              source.page.index == pdfPageIndex else { return nil }
        return source.page
    }

    private var currentPDFTranslation: PDFTranslationResult? {
        guard let result = pdfTranslationResult, result.request == pdfTranslationRequest else { return nil }
        return result
    }

    private var bilingualPDFPage: ReaderPDFTranslationPage? {
        guard pdfBilingualEnabled,
              let page = visiblePDFTranslationPage, !page.translatableParagraphs.isEmpty else { return nil }
        return page
    }

    private var translationStatus: ReaderTranslationStatus {
        guard bilingualEnabled else { return .idle }
        guard let service = translationService else { return .failed(.missingConnection) }
        guard !service.model.isEmpty else { return .failed(.missingModel) }
        guard let bilingualConnection, service.usesSameConnection(as: bilingualConnection) else {
            return .failed(.connectionChanged)
        }
        guard store.selectedMaterialItem?.kind == .pdf else { return webTranslationStatus }
        guard !pdfSearchActive, let page = visiblePDFTranslationPage else { return .idle }
        if page.translatableParagraphs.isEmpty { return .noText }
        return currentPDFTranslation?.status ?? .translating
    }

    private func refreshTranslation(using connection: ReaderTranslationService?) {
        bilingualConnection = bilingualEnabled ? connection : nil
        webTranslationStatus = .idle
        translationAttempt = UUID()
    }

    private func retryTranslation() {
        refreshTranslation(using: translationService)
    }

    private func setBilingualReading(_ enabled: Bool) {
        interaction.readerSelectionTranslation = nil
        if store.selectedMaterialItem?.kind == .text {
            if enabled {
                plainTextPosition.offset = plainTextPosition.captureNativeOffset?() ?? plainTextPosition.offset
                plainTextPosition.openingOffset = plainTextPosition.offset
            } else {
                plainTextPosition.clearBilingualDocument()
            }
            store.updateSelection("", source: .document)
        }
        bilingualMaterialID = enabled ? store.selectedMaterialItem?.id : nil
        pdfTranslationResult = nil
        pdfTranslationPage = nil
        refreshTranslation(using: enabled ? translationService : nil)
    }

    private func translatePDFPage(_ request: PDFTranslationRequest?) async {
        guard let request, !Task.isCancelled, !pdfSearchActive,
              pdfTranslationRequest == request, currentPDFTranslation?.status != .ready else { return }
        let paragraphs = request.page.translatableParagraphs
        guard !paragraphs.isEmpty else { return }
        pdfTranslationResult = PDFTranslationResult(request: request, translations: currentPDFTranslation?.translations ?? [:])
        do {
            try await Task.sleep(for: .milliseconds(220))
            guard !pdfSearchActive, pdfTranslationRequest == request else { return }
            _ = try await request.context.service.translate(paragraphs.map(\.text)) { index, translation in
                guard !Task.isCancelled, self.pdfTranslationRequest == request else { return }
                self.pdfTranslationResult?.translations[paragraphs[index].id] = translation
            }
            guard !Task.isCancelled, pdfTranslationRequest == request else { return }
            pdfTranslationResult?.status = .ready
        } catch {
            guard !Task.isCancelled, pdfTranslationRequest == request else { return }
            pdfTranslationResult?.status = .failed(ReaderTranslationProblem(error))
        }
    }

    private var readerPane: some View {
        // Hang-proof structure:
        // NEVER put GeometryReader as an ancestor of WKWebView / PDFView.
        // Hang report 2026-08-01: GeometryReaderLayout → PlatformView.sizeThatFits →
        // Auto Layout systemLayoutSizeFittingSize blocked the main thread for ~30s when
        // global chat publish refreshed the open HTML reader. Measure pane size only via
        // background preference (sibling, not parent), matching AgentPaneView.
        let availableWidth = max(measuredPaneSize.width, 1)
        let availableHeight = max(measuredPaneSize.height, 1)
        let railOnly = ContentRailMetrics.isRailOnly(
            availableWidth: availableWidth,
            allowed: supportsContentRail
        )
        let bilingualPage = railOnly ? nil : bilingualPDFPage
        let showsBilingualPage = bilingualPage != nil && !pdfSearchActive
        return ZStack(alignment: .bottomTrailing) {
            ZStack {
                VStack(spacing: 0) {
                    readerBody
#if targetEnvironment(macCatalyst)
                        .ignoresSafeArea(.container, edges: store.selectedMaterialItem == nil || store.materialPickerPresented ? [] : .top)
#endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(showsBilingualPage ? 0 : 1)
                .allowsHitTesting(!showsBilingualPage)
                .accessibilityHidden(showsBilingualPage)

                if let bilingualPage, let item = store.selectedMaterialItem {
                    ReaderPDFBilingualPage(
                        page: bilingualPage,
                        translations: currentPDFTranslation?.translations ?? [:],
                        status: translationStatus,
                        horizontalInset: min(24, availableWidth * 0.06),
                        appearanceMode: store.appearanceMode,
                        isActive: showsBilingualPage,
                        visibleParagraphID: Binding(
                            get: { bilingualPDFParagraphPositions[bilingualPage.index] },
                            set: { if let id = $0 { bilingualPDFParagraphPositions[bilingualPage.index] = id } }
                        ),
                        onSelectionChange: { text, anchor, source in
                            guard store.selectedMaterialItem?.id == item.id else { return }
                            let title = store.displayTitle(for: item)
                            let number = bilingualPage.index + 1
                            store.updateSelection(
                                text, source: .document, anchor: anchor,
                                ownerTitle: store.ui("\(title)，第 \(number) 页", "\(title), page \(number)"),
                                isEditable: false,
                                documentAnchor: source.map { SelectionDocumentAnchor(pdf: $0) }
                            )
                        },
                        retry: retryTranslation
                    )
                    .id(bilingualPage.index)
                    .opacity(showsBilingualPage ? 1 : 0)
                    .allowsHitTesting(showsBilingualPage)
                    .accessibilityHidden(!showsBilingualPage)
                }
            }
            // Collapsed split hosts have zero width; retain the last measured reader viewport.
            .frame(width: availableWidth)
            .frame(maxHeight: .infinity)
            .opacity(railOnly ? 0 : 1)
            .allowsHitTesting(!railOnly)

            if !railOnly, store.selectedMaterialItem?.kind == .pdf {
                pdfFloatingControls
                    .padding(.trailing, 10)
                    .padding(.bottom, 12)
                    .transition(WeiBeiTransition.floating)
            } else if !railOnly, supportsBilingualReading {
                translationMenu(showsLabel: true)
                    .padding(3)
                    .weibeiEtchedBackground(
                        fill: WeiBeiTheme.paperRaised,
                        stroke: WeiBeiTheme.hairline.opacity(0.24),
                        cornerRadius: 8
                    )
                    .padding(.trailing, 10)
                    .padding(.bottom, 12)
            }

            if !railOnly, !pdfBilingualEnabled, pdfHasSelectableText == false {
                pdfTextLayerNotice
                    .padding(.leading, 14)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .transition(WeiBeiTransition.floating)
            }
        }
        .overlay(alignment: .leading) {
            if supportsContentRail {
                contentRail(isRailOnly: railOnly, availableWidth: availableWidth)
                    .frame(
                        width: railOnly ? min(ContentRailMetrics.railOnlyWidth, availableWidth) : availableWidth,
                        height: availableHeight,
                        alignment: .leading
                    )
                    .zIndex(6)
            }
        }
        .overlay(alignment: .topTrailing) {
            if store.selectedMaterialItem?.kind.isWebDocument == true, !htmlResourceIssues.isEmpty {
                Button { htmlIssueDetailsPresented.toggle() } label: {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.selectedMaterialItem?.kind.isOffice == true ? store.ui("原文位置已变化", "Source location changed") : store.ui("部分网页资源未能带入", "Some webpage resources could not be imported"))
                .help(store.selectedMaterialItem?.kind.isOffice == true ? htmlResourceIssues.joined(separator: "\n") : store.ui("部分图片、排版或交互未能加载，正文已导入。", "Some images, styles or interactions are unavailable. The document was imported."))
                .popover(isPresented: $htmlIssueDetailsPresented) {
                    VStack(alignment: .leading, spacing: 8) {
                        if store.selectedMaterialItem?.kind.isOffice == true {
                            Text(store.ui("原文位置已变化", "Source location changed")).font(.headline)
                        } else {
                            Text(store.ui("部分网页资源未能带入", "Some webpage resources could not be imported")).font(.headline)
                            Text(store.ui("正文已保存。以下配套文件未能读取，部分排版、图片或交互可能不完整：", "The document is saved. These supporting files could not be read, so some styles, images or interactions may be incomplete:"))
                        }
                        Text(htmlResourceIssues.prefix(12).joined(separator: "\n")).font(.caption)
                    }
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding().frame(maxWidth: 320)
                }
                .padding(6)
            }
        }
    }

    private var visibleSelectionTranslation: ReaderSelectionTranslationRequest? {
        guard let request = interaction.readerSelectionTranslation,
              let material = store.selectedMaterialItem,
              readerTranslationVisible,
              material.id == request.selection.itemID, material.contentRevision == request.revision else { return nil }
        return request
    }

    private var readerPresentation: some View {
        readerPane
        .overlay(alignment: .topLeading) {
            if let request = visibleSelectionTranslation {
                ReaderSelectionTranslationAnnotation(request: request) {
                    if interaction.readerSelectionTranslation?.id == request.id {
                        interaction.readerSelectionTranslation = nil
                    }
                }
                .id(request.id)
            }
        }
        // SwiftUI chrome (page controls, title, rail) follows opacity. The
        // hosted PDF / web / text views are hidden separately: glass paper is
        // clear, and those views keep drawing through a transparent list.
        .opacity(store.materialPickerPresented ? 0 : 1)
        .allowsHitTesting(!store.materialPickerPresented)
        .accessibilityHidden(store.materialPickerPresented)
        .overlay {
            if store.materialPickerPresented {
                ContextualContentPicker(kind: .material)
                    .overlay(alignment: .topTrailing) {
                        Button(store.ui("返回当前文稿", "Back to current document")) {
                            store.materialPickerPresented = false
                            store.focus(.reader)
                        }
                        .buttonStyle(.plain)
                        .weiBeiText(11.5)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .keyboardShortcut(.cancelAction)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    }
            }
        }
        .onChange(of: store.selectedMaterialItem?.id) { _, _ in
            htmlResourceIssues = []
            htmlIssueDetailsPresented = false
            translationMenuPresented = false
            bilingualPDFParagraphPositions.removeAll()
            setBilingualReading(false)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        // Width/height probe as background sibling — never parent of WKWebView/PDFView.
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: ReaderPaneSizeKey.self, value: geo.size)
            }
        }
        .onPreferenceChange(ReaderPaneSizeKey.self) { size in
            guard size.width > 1, size.height > 1 else { return }
            if abs(measuredPaneSize.width - size.width) > 0.5
                || abs(measuredPaneSize.height - size.height) > 0.5 {
                measuredPaneSize = size
            }
        }
        // Bind paper fill to the live mode so empty reader / page chrome tracks theme switches.
        .background(Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: store.appearanceMode)))
        .foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.ink(for: store.appearanceMode)))
        .animation(WeiBeiMotion.feedback, value: pdfBrowseMode)
        .animation(WeiBeiMotion.visibility(pdfHasSelectableText != false), value: pdfHasSelectableText)
        .overlay(alignment: .top) {
            if hasReaderPaperTabs || (canShowReaderTitle && store.selectedMaterialItem != nil) {
                let itemID = store.selectedMaterialItem?.id
                let asked = store.markedSelectionAskThreads(forItemID: itemID)
                let excerpt = itemID.flatMap { store.selectionRemarkRecords(forItemID: $0).first }
                let panelContent = ReaderTitlePanelContent(
                    title: floatingTitle,
                    askedCount: asked.count,
                    showsExcerpts: excerpt != nil,
                    showsDocumentColors: supportsImportedDocumentColorAdaptation,
                    textScale: textScale
                )
                ImmersiveHoverTitleView(
                    mark: "READ",
                    title: panelContent.title,
                    appearanceMode: store.appearanceMode,
                    reorderRole: floatingTitleReorderRole,
                    readerTabHover: hasReaderPaperTabs ? materialTabHover : nil
                ) {
                    readerTitleActions(asked: asked, excerpt: excerpt, showsDocumentColors: panelContent.showsDocumentColors)
                }
                // Content changes ease the shared frame and its paper strip together.
                // Divider movement stays driven by the live width proposal.
                .animation(
                    reduceMotion ? nil : WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationSm),
                    value: panelContent
                )
                .padding(.horizontal, ImmersiveTitleMaterial.cornerRadius)
            }
        }
    }

    var body: some View {
        let request = pdfSearchActive ? nil : pdfTranslationRequest
        return readerPresentation
        .task(id: request) { await translatePDFPage(request) }
        .onAppear {
            loadMarkdownSnapshot()
            syncReaderLocationTitle()
            capturePendingPDFPageRequest()
            htmlContentRailActiveID = store.readerLocationID
            applyPendingPDFPageIfReady()
            applyPendingHTMLLocationIfReady()
            rebuildPDFContentRail()
        }
        .onChange(of: store.selectedMaterialItem?.url?.standardizedFileURL) { _, _ in
            discardPendingPDFRestorationIfDocumentChanged()
        }
        .onChange(of: store.selectedMaterialItem?.contentRevision) { _, _ in
            interaction.readerSelectionTranslation = nil
            loadMarkdownSnapshot()
            pdfDocumentUnreadable = false
            bilingualPDFParagraphPositions.removeAll()
        }
        .onChange(of: store.excerptRevealRequest) { _, request in
            if request != nil, pdfBilingualEnabled { setBilingualReading(false) }
        }
        .onChange(of: store.selectedItemID) { _, _ in
            loadMarkdownSnapshot()
            pendingHTMLContentRailActiveCommit?.cancel()
            pendingHTMLContentRailActiveCommit = nil
            pdfPageIndex = 0
            pdfPageCount = store.selectedMaterialItem?.kind == .pdf && store.selectedMaterialItem?.url == nil ? 1 : 0
            pdfHasSelectableText = store.selectedMaterialItem?.kind == .pdf && store.selectedMaterialItem?.url == nil ? true : nil
            pdfDocumentUnreadable = false
            pdfContentRailItems = []
            pdfRailTargetPageIndex = nil
            pdfRailHoveredPageIndex = nil
            htmlContentRailItems = []
            htmlContentRailActiveID = store.readerLocationID
            htmlContentRailTarget = nil
            pendingHTMLVisibleLocation = nil
            syncReaderLocationTitle()
            capturePendingPDFPageRequest()
            applyPendingPDFPageIfReady()
            applyPendingHTMLLocationIfReady()
            rebuildPDFContentRail()
        }
        .onChange(of: store.showReader) { _, visible in
            if visible { loadMarkdownSnapshot() }
        }
        .onChange(of: readerTranslationVisible) { _, visible in
            if !visible { interaction.readerSelectionTranslation = nil }
        }
        .onChange(of: pdfPageIndex) { _, _ in
            interaction.readerSelectionTranslation = nil
        }
        .onChange(of: store.effectiveReaderSearch) { _, _ in
            interaction.readerSelectionTranslation = nil
        }
        .onChange(of: paneState.readerSearchNavigationRequest) { _, _ in
            interaction.readerSelectionTranslation = nil
        }
        .onChange(of: pdfPageCount) { _, _ in
            syncReaderLocationTitle()
            applyPendingPDFPageIfReady()
            rebuildPDFContentRail()
        }
        .onChange(of: store.readerTargetPageIndex) { _, target in
            capturePendingPDFPageRequest()
            applyPendingPDFPageIfReady()
        }
        .onChange(of: store.readerTargetPageRequestID) { _, _ in
            capturePendingPDFPageRequest()
            applyPendingPDFPageIfReady()
        }
        .onChange(of: store.readerTargetLocationID) { _, _ in
            applyPendingHTMLLocationIfReady()
        }
        .onChange(of: store.readerTargetLocationTitle) { _, _ in
            applyPendingHTMLLocationIfReady()
        }
        .onChange(of: store.readerTargetLocationRequestID) { _, _ in
            applyPendingHTMLLocationIfReady()
        }
    }

    private var activeRemarkID: UUID? {
        if interaction.floatingComposerMode == .remark, let id = interaction.selectionContext?.id,
           store.selectionRemarkRecords.contains(where: { $0.id == id }) { return id }
        return store.excerptRevealRequest?.recordID
    }

    private func remarkMarksJSON(for itemID: String) -> String {
        selectionRemarkMarksJSON(store.selectionRemarkRecords(forItemID: itemID),
            activeID: activeRemarkID, revealRequest: store.excerptRevealRequest)
    }

    private func selectionAskMarksJSON(for itemID: String) -> String {
        let marks = store.markedSelectionAskThreads(forItemID: itemID)
            .map { thread -> [String: Any] in
                var mark: [String: Any] = [
                    "id": thread.id.uuidString,
                    "text": thread.selectionText,
                ]
                if let anchor = thread.documentAnchor?.text {
                    var values: [String: Any] = ["startOffset": anchor.startOffset, "endOffset": anchor.endOffset]
                    if let location = anchor.location { values["location"] = location }
                    if let revision = anchor.revision { values["revision"] = revision }
                    if let order = anchor.sourceOrder { values["sourceOrder"] = order }
                    mark["anchor"] = values
                }
                return mark
            }
        // .sortedKeys keeps the output stable for identical mark data; without it
        // dictionary key order can reshuffle and defeat the dedup guard in
        // applySelectionAskMarksIfNeeded, re-firing WebKit IPC on every frame.
        guard let data = try? JSONSerialization.data(withJSONObject: Array(marks), options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private func syncReaderLocationTitle() {
        guard let item = store.selectedMaterialItem else {
            store.updateReaderLocationTitle(nil)
            return
        }
        let displayTitle = store.displayTitle(for: item)
        if item.kind.isWebDocument || item.kind == .markdown {
            if store.readerLocationTitle == nil {
                store.updateReaderLocationTitle(displayTitle)
            }
            return
        }
        let title = item.kind == .pdf
            ? store.ui("\(displayTitle)，第 \(pdfPageIndex + 1) 页", "\(displayTitle), page \(pdfPageIndex + 1)")
            : displayTitle
        store.updateReaderLocationTitle(title)
    }

    private var floatingTitle: String {
        store.currentReferenceTitle
    }

    private var canShowReaderTitle: Bool {
        showsFloatingTitle && !store.materialPickerPresented
            && measuredPaneSize.width >= ReaderMaterialTabs.minimumPaneWidth(textScale: textScale)
    }

    private var hasReaderPaperTabs: Bool {
        canShowReaderTitle && store.readerTabMaterials.count >= 2
    }

    private var supportsContentRail: Bool {
        guard let kind = store.selectedMaterialItem?.kind else { return false }
        return kind == .pdf || kind.isWebDocument
    }

    private var contentRailItems: [ContentRailItem] {
        switch store.selectedMaterialItem?.kind {
        case .pdf:
            return pdfContentRailItems
        case .html, .docx, .pptx:
            return htmlContentRailItems
        default:
            return []
        }
    }

    private var contentRailActiveID: String? {
        switch store.selectedMaterialItem?.kind {
        case .pdf:
            return Self.pdfContentRailID(pageIndex: pdfPageIndex)
        case .html, .docx, .pptx:
            return htmlContentRailActiveID
        default:
            return nil
        }
    }

    private func contentRail(isRailOnly: Bool, availableWidth: CGFloat) -> some View {
        ContentRailView(
            label: store.ui("文稿导航", "Document Navigation"),
            items: contentRailItems,
            activeID: contentRailActiveID,
            appearanceMode: store.appearanceMode,
            isRailOnly: isRailOnly,
            availableWidth: availableWidth,
            topInset: showsFloatingTitle && !isRailOnly ? 46 : 14,
            bottomInset: store.selectedMaterialItem?.kind == .pdf ? 52 : 18,
            onActivate: { activateContentRailItem($0, railOnly: isRailOnly) },
            onHover: hoverContentRailItem,
            motionPreference: store.motionPreference
        )
    }

    private func activateContentRailItem(_ item: ContentRailItem, railOnly: Bool) {
        if railOnly {
            store.requestPaneExpansion(.reader)
        }
        switch store.selectedMaterialItem?.kind {
        case .pdf:
            if let pageIndex = Self.pdfPageIndex(fromContentRailID: item.id) {
                pdfRailTargetPageIndex = pageIndex
            }
        case .html, .docx, .pptx:
            htmlContentRailTarget = WebReaderContentRailTarget(id: item.id)
        default:
            break
        }
    }

    private func hoverContentRailItem(_ item: ContentRailItem?) {
        guard store.selectedMaterialItem?.kind == .pdf,
              let item,
              let pageIndex = Self.pdfPageIndex(fromContentRailID: item.id),
              let url = store.selectedMaterialItem?.url,
              item.previewImage == nil else {
            pdfRailHoveredPageIndex = nil
            return
        }
        pdfRailHoveredPageIndex = pageIndex
        let selectedPath = url.standardizedFileURL.path
        PDFContentRailPreviewLoader.shared.load(url: url, pageIndex: pageIndex) { preview in
            guard store.selectedMaterialItem?.url?.standardizedFileURL.path == selectedPath,
                  pdfRailHoveredPageIndex == pageIndex,
                  let preview,
                  let itemIndex = pdfContentRailItems.firstIndex(where: { $0.id == item.id }) else { return }
            let fallbackTitle = store.ui("第 \(pageIndex + 1) 页", "Page \(pageIndex + 1)")
            let excerpt = preview.excerpt.isEmpty
                ? store.ui("扫描页；预览来自真实 PDF 页面。", "Scanned page; previewed from the real PDF page.")
                : preview.excerpt
            pdfContentRailItems[itemIndex] = ContentRailItem(
                id: item.id,
                position: item.position,
                level: item.level,
                title: preview.title.isEmpty ? fallbackTitle : preview.title,
                excerpt: excerpt,
                metadata: "\(pageIndex + 1) / \(max(pdfPageCount, 1)) · PDF",
                previewImage: preview.image
            )
        }
    }

    private func rebuildPDFContentRail() {
        guard store.selectedMaterialItem?.kind == .pdf, pdfPageCount > 0 else {
            pdfContentRailItems = []
            return
        }
        let denominator = max(pdfPageCount - 1, 1)
        pdfContentRailItems = (0..<pdfPageCount).map { pageIndex in
            let pageNumber = pageIndex + 1
            return ContentRailItem(
                id: Self.pdfContentRailID(pageIndex: pageIndex),
                position: CGFloat(pageIndex) / CGFloat(denominator),
                level: Self.pdfContentRailLevel(pageIndex: pageIndex, pageCount: pdfPageCount),
                title: store.ui("第 \(pageNumber) 页", "Page \(pageNumber)"),
                excerpt: store.ui("悬停以预览真实页面内容。", "Hover to preview the real page content."),
                metadata: "\(pageNumber) / \(pdfPageCount) · PDF"
            )
        }
    }

    private func applyHTMLContentRailSections(_ sections: [WebReaderContentRailSection]) {
        let items = sections.map { section in
            ContentRailItem(
                id: section.id,
                position: section.position,
                level: section.level,
                title: section.title,
                excerpt: section.excerpt,
                metadata: section.metadata
            )
        }
        htmlContentRailItems = items
        if let activeID = htmlContentRailActiveID,
           !htmlContentRailItems.contains(where: { $0.id == activeID }) {
            htmlContentRailActiveID = htmlContentRailItems.first?.id
        }
        applyPendingHTMLLocationIfReady()
    }

    private func applyHTMLContentRailActiveID(_ change: WebReaderContentRailActiveChange) {
        // Every new position supersedes pending scroll work, even if its ID is unchanged.
        pendingHTMLContentRailActiveCommit?.cancel()
        pendingHTMLContentRailActiveCommit = nil
        let id = change.id
        let hasPendingRestore = store.readerTargetLocationID != nil || store.readerTargetLocationTitle != nil
        if hasPendingRestore {
            if change.reason == .initial || change.reason == .programmatic {
                pendingHTMLVisibleLocation = change
                return
            }
            if change.reason == .scroll {
                pendingHTMLVisibleLocation = nil
                store.cancelReaderHTMLLocationTarget()
                htmlContentRailTarget = nil
            }
        }
        if change.reason == .jump {
            pendingHTMLVisibleLocation = nil
        }
        // Jump must update the rail highlight immediately. Scroll updates are
        // coalesced so fast section crossings do not re-enter WebReader updateNSView.
        if change.reason == .jump {
            if htmlContentRailActiveID != id {
                htmlContentRailActiveID = id
            }
        } else if change.reason == .scroll || change.reason == .programmatic {
            scheduleHTMLContentRailActiveID(id)
        } else if htmlContentRailActiveID != id {
            htmlContentRailActiveID = id
        }
        guard change.reason == .initial || change.reason == .scroll || change.reason == .jump || change.reason == .programmatic else { return }
        let title = change.title ?? id.flatMap { activeID in
            htmlContentRailItems.first(where: { $0.id == activeID })?.title
        } ?? Self.officeFallbackLocationTitle(
            id: id,
            kind: store.selectedMaterialItem?.kind,
            language: store.interfaceLanguage
        )
        store.updateReaderHTMLLocation(
            id: id,
            title: title,
            reason: change.reason == .jump ? "jump" : "scroll"
        )
    }

    private func scheduleHTMLContentRailActiveID(_ id: String?) {
        guard htmlContentRailActiveID != id else { return }
        pendingHTMLContentRailActiveCommit = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            pendingHTMLContentRailActiveCommit = nil
            if htmlContentRailActiveID != id {
                htmlContentRailActiveID = id
            }
        }
    }

    private func applyPendingHTMLLocationIfReady() {
        guard store.selectedMaterialItem?.kind.isWebDocument == true,
              !htmlContentRailItems.isEmpty else { return }
        if store.selectedMaterialItem?.kind.isOffice == true, let id = store.readerTargetLocationID {
            let requestID = store.readerTargetLocationRequestID
            guard htmlContentRailTarget?.requestID != requestID else { return }
            htmlContentRailTarget = WebReaderContentRailTarget(id: id, requestID: requestID)
            return
        }
        if let id = store.readerTargetLocationID, id.hasPrefix("html-block-") {
            let requestID = store.readerTargetLocationRequestID
            guard htmlContentRailTarget?.requestID != requestID else { return }
            htmlContentRailTarget = WebReaderContentRailTarget(id: id, requestID: requestID)
            return
        }
        let targetID: String?
        if let savedID = store.readerTargetLocationID,
           let savedSection = htmlContentRailItems.first(where: { $0.id == savedID }),
           store.readerTargetLocationTitle.map({
               Self.normalizedHTMLSectionTitle($0) == Self.normalizedHTMLSectionTitle(savedSection.title)
           }) ?? true {
            targetID = savedSection.id
        } else if let targetTitle = store.readerTargetLocationTitle {
            let normalizedTarget = Self.normalizedHTMLSectionTitle(targetTitle)
            let matches = htmlContentRailItems.filter {
                Self.normalizedHTMLSectionTitle($0.title) == normalizedTarget
            }
            targetID = matches.count == 1 ? matches[0].id : nil
        } else {
            targetID = nil
        }
        guard let targetID else {
            failPendingHTMLLocation(store.readerTargetLocationRequestID)
            return
        }
        let requestID = store.readerTargetLocationRequestID
        guard htmlContentRailTarget?.requestID != requestID else { return }
        htmlContentRailTarget = WebReaderContentRailTarget(id: targetID, requestID: requestID)
    }

    private func failPendingHTMLLocation(_ requestID: UUID) {
        guard store.readerTargetLocationRequestID == requestID,
              store.readerTargetLocationID != nil || store.readerTargetLocationTitle != nil else { return }
        let visibleLocation = pendingHTMLVisibleLocation
        pendingHTMLVisibleLocation = nil
        htmlContentRailTarget = nil
        let visibleTitle = visibleLocation?.title ?? visibleLocation?.id.flatMap { activeID in
            htmlContentRailItems.first(where: { $0.id == activeID })?.title
        } ?? Self.officeFallbackLocationTitle(
            id: visibleLocation?.id,
            kind: store.selectedMaterialItem?.kind,
            language: store.interfaceLanguage
        )
        store.failReaderHTMLLocationRequest(
            requestID,
            visibleID: visibleLocation?.id,
            visibleTitle: visibleTitle
        )
    }

    private static func normalizedHTMLSectionTitle(_ title: String) -> String {
        title
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .joined()
    }

    private static func officeFallbackLocationTitle(
        id: String?,
        kind: StudyItemKind?,
        language: WeiBeiInterfaceLanguage
    ) -> String? {
        guard kind == .docx,
              let id,
              let marker = id.range(of: "#p", options: .backwards),
              let index = Int(id[marker.upperBound...]) else { return nil }
        return language.text("第 \(index + 1) 段", "Paragraph \(index + 1)")
    }

    private static func pdfContentRailID(pageIndex: Int) -> String {
        "pdf-page-\(max(pageIndex, 0))"
    }

    private static func pdfPageIndex(fromContentRailID id: String) -> Int? {
        guard id.hasPrefix("pdf-page-") else { return nil }
        return Int(id.dropFirst("pdf-page-".count))
    }

    private static func pdfContentRailLevel(pageIndex: Int, pageCount: Int) -> Int {
        if pageIndex == 0 || pageIndex == pageCount - 1 { return 1 }
        if (pageIndex + 1).isMultiple(of: 10) { return 2 }
        return 4
    }

    private func readerTitleActions(
        asked: [SelectionAskThread],
        excerpt: SelectionRemarkRecord?,
        showsDocumentColors: Bool
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ContextualContentListButton(kind: .material)
                selectionAskThreadsMenu(asked)
                if let excerpt {
                    ExcerptBookButton(itemID: excerpt.itemID)
                        .transition(readerToolTransition)
                }
                if showsDocumentColors {
                    importedDocumentAdaptationControl
                        .transition(readerToolTransition)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Menu {
                Button {
                    store.showContextualBrowser(.material)
                } label: {
                    Label(store.ui("选择其他资料", "Choose another material"), systemImage: "list.bullet")
                }
                selectionAskThreadsMenu(asked)
                if let excerpt {
                    Button {
                        store.openExcerptBook(courseID: store.excerptCourseID(for: excerpt), at: excerpt.id)
                    } label: {
                        Label(store.ui("本篇摘抄", "Document excerpts"), systemImage: "text.book.closed")
                    }
                }
                if showsDocumentColors {
                    Button(action: toggleDocumentColors) {
                        Label(importedDocumentAdaptationLabel, systemImage: "eyeglasses")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(WeiBeiIconButtonStyle(size: ReaderMaterialTabs.compactControlSize))
            .accessibilityLabel(store.ui("阅读工具", "Reading tools"))
            .help(store.ui("阅读工具", "Reading tools"))
        }
    }

    private var readerToolTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        let fade = WeiBeiMotionTokens.easeOut.animation(WeiBeiMotionTokens.durationControl)
        // Start fading new tools in after the panel begins widening.
        return .asymmetric(insertion: .opacity.animation(fade.delay(0.04)), removal: .opacity.animation(fade))
    }

    private var importedDocumentAdaptationControl: some View {
        Button(action: toggleDocumentColors) {
            Image(systemName: "eyeglasses")
        }
        .buttonStyle(WeiBeiIconButtonStyle(active: adaptsSelectedDocumentColors, size: 22))
        .accessibilityLabel(Text(importedDocumentAdaptationLabel))
        .help(importedDocumentAdaptationLabel)
    }

    private func toggleDocumentColors() {
        // The PDF and HTML/Office readers share the same saved preference.
        withAnimation(WeiBeiMotion.appearance) {
            store.toggleImportedDocumentColorAdaptation()
        }
    }

    /// Top-chrome entry for past selection-ask threads (replaces the mid-document legend overlay).
    @ViewBuilder
    private func selectionAskThreadsMenu(_ threads: [SelectionAskThread]) -> some View {
        if !threads.isEmpty {
            Menu {
                ForEach(threads) { thread in
                    Button {
                        store.openSelectionAskThread(thread.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.truncatedAskMenuLabel(thread.selectionText))
                            if !thread.ownerTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(thread.ownerTitle)
                                    .weiBeiText(9.5)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(role: .destructive) {
                        store.deleteSelectionAskThread(thread.id)
                    } label: {
                        Text(store.ui("删除", "Delete"))
                    }
                }
            } label: {
                Text(store.ui("已问 · \(threads.count)", "Asked · \(threads.count)"))
                    .weiBeiText(12, weight: .semibold)
                    .foregroundStyle(WeiBeiTheme.accent.opacity(0.9))
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(WeiBeiTheme.accentSoft.opacity(0.55), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: true, vertical: false)
            .help(store.ui("打开已问选区列表", "Open asked-selection list"))
            .accessibilityLabel(Text(store.ui("已问选区", "Asked selections")))
            .transition(readerToolTransition)
        }
    }

    private static func truncatedAskMenuLabel(_ text: String, limit: Int = 28) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }

    private var supportsImportedDocumentColorAdaptation: Bool {
        guard let item = store.selectedMaterialItem, item.url != nil else { return false }
        return item.kind == .pdf || item.kind.isWebDocument
    }

    private var adaptsSelectedDocumentColors: Bool {
        store.adaptImportedDocumentColors
    }

    private var importedDocumentAdaptationLabel: String {
        if adaptsSelectedDocumentColors {
            return store.ui("显示导入文稿原始色彩", "Show Original Document Colors")
        }
        return store.ui("让导入文稿跟随魏碑阅读环境", "Adapt Document to WeiBei Reading")
    }

    private var visiblePDFPageBinding: Binding<Int> {
        Binding(
            get: { pdfPageIndex },
            set: { pageIndex in
                pdfPageIndex = pageIndex
                // PDFKit first reports page 0 while a saved page is still pending.
                // Keep that transient load state from replacing the restored target.
                guard pendingPDFRestorationRequest == nil else { return }
                setVisiblePDFPage(pageIndex)
            }
        )
    }

    private func setVisiblePDFPage(_ pageIndex: Int) {
        pdfPageIndex = pageIndex
        guard pdfPageCount > 0,
              store.selectedMaterialItem?.kind == .pdf else { return }
        store.updateReaderPageIndex(pageIndex)
        syncReaderLocationTitle()
    }

    private func applyPendingPDFPageIfReady() {
        guard let target = pendingPDFPageIndex,
              pendingPDFRestorationRequest != nil,
              store.selectedMaterialItem?.kind == .pdf,
              pdfPageCount > 0 else { return }
        // 先同步页码控件；真正消费请求必须等 PDFView 确认 currentPage。
        let plan = PDFPageJumpPlan.resolve(targetPageIndex: target, pageCount: pdfPageCount, browseMode: pdfBrowseMode)
        pdfPageIndex = plan.pageIndex
        syncReaderLocationTitle()
    }

    private var pendingPDFRestorationRequest: PDFPageRestorationRequest? {
        guard let pageIndex = pendingPDFPageIndex,
              let requestID = pendingPDFPageRequestID,
              let materialID = pendingPDFMaterialID,
              let documentURL = pendingPDFDocumentURL,
              materialID == store.selectedMaterialItem?.id,
              documentURL == store.selectedMaterialItem?.url?.standardizedFileURL else { return nil }
        return PDFPageRestorationRequest(
            pageIndex: pageIndex,
            requestID: requestID,
            materialID: materialID,
            documentURL: documentURL
        )
    }

    private func finishPDFRestoration(
        _ request: PDFPageRestorationRequest,
        visiblePageIndex: Int?,
        resolution: PDFPageRestorationFinishResolution
    ) {
        guard let capturedRequestID = pendingPDFPageRequestID,
              request.matches(
                materialID: pendingPDFMaterialID,
                documentURL: pendingPDFDocumentURL,
                requestID: capturedRequestID
              ),
              request.matches(
                materialID: store.selectedMaterialItem?.id,
                documentURL: store.selectedMaterialItem?.url,
                requestID: store.readerTargetPageRequestID
              ),
              request.matches(
                materialID: store.readerTargetPageMaterialID,
                documentURL: store.readerTargetPageDocumentURL,
                requestID: store.readerTargetPageRequestID
              ),
              resolution != .confirmed || visiblePageIndex == request.pageIndex else { return }
        pendingPDFPageIndex = nil
        pendingPDFPageRequestID = nil
        pendingPDFMaterialID = nil
        pendingPDFDocumentURL = nil
        store.consumeReaderPDFPageRequest(request.requestID)
        if let visiblePageIndex {
            pdfPageIndex = visiblePageIndex
            store.updateReaderPageIndex(visiblePageIndex)
        }
        syncReaderLocationTitle()
    }

    private func capturePendingPDFPageRequest() {
        pendingPDFPageIndex = store.readerTargetPageIndex
        pendingPDFPageRequestID = store.readerTargetPageRequestID
        pendingPDFMaterialID = store.readerTargetPageMaterialID
        pendingPDFDocumentURL = store.readerTargetPageDocumentURL
    }

    private func discardPendingPDFRestorationIfDocumentChanged() {
        guard let requestID = pendingPDFPageRequestID,
              pendingPDFMaterialID == store.selectedMaterialItem?.id,
              pendingPDFDocumentURL != store.selectedMaterialItem?.url?.standardizedFileURL else { return }
        pendingPDFPageIndex = nil
        pendingPDFPageRequestID = nil
        pendingPDFMaterialID = nil
        pendingPDFDocumentURL = nil
        store.consumeReaderPDFPageRequest(requestID)
    }

    private func translationMenu(showsLabel: Bool = false) -> some View {
        ReaderTranslationMenu(
            enabled: Binding(get: { bilingualEnabled }, set: setBilingualReading),
            presented: $translationMenuPresented,
            status: translationStatus,
            retry: retryTranslation,
            onConnectionChange: refreshTranslation(using:),
            showsLabel: showsLabel
        )
    }

    private var pdfFloatingControls: some View {
        let fillOpacity = PDFModeChipPresentation.fillOpacity(isExpanded: pdfControlsExpanded, isHovering: pdfControlsHovering)
        let controlOpacity = PDFModeChipPresentation.controlOpacity(isExpanded: pdfControlsExpanded, isHovering: pdfControlsHovering)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { pdfControls(compact: false) }
                .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 4) { pdfControls(compact: true) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(WeiBeiTheme.ink)
        .padding(3)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(WeiBeiTheme.paperRaised.opacity(pdfBilingualEnabled ? 1 : fillOpacity))
                RoundedRectangle(cornerRadius: 8)
                    .fill(.regularMaterial)
                    .opacity(pdfControlsExpanded ? 0.055 : 0.0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(WeiBeiTheme.hairline.opacity(PDFModeChipPresentation.strokeOpacity(isExpanded: pdfControlsExpanded, isHovering: pdfControlsHovering)), lineWidth: 1)
        }
        .shadow(color: WeiBeiTheme.ink.opacity(pdfControlsExpanded ? 0.045 : 0.0), radius: 7, y: 3)
        .opacity(pdfBilingualEnabled ? 1 : controlOpacity)
        .offset(x: 0)
        .scaleEffect(pdfControlsExpanded || reduceMotion ? 1 : 0.985, anchor: .trailing)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onAppear {
            schedulePDFControlsAutoCollapse(after: 0.9)
        }
        .onHover { hovering in
            withAnimation(WeiBeiMotion.hover) {
                pdfControlsHovering = hovering
            }
            if hovering {
                cancelPDFControlsLeaveCollapse()
            } else {
                schedulePDFControlsLeaveCollapse(after: 0.28)
            }
        }
        .onDisappear {
            pdfControlsAutoCollapseToken = nil
            pdfControlsLeaveCollapseToken = nil
        }
    }

    private var pdfTextLayerNotice: some View {
        HStack(spacing: 7) {
            Image(systemName: "text.viewfinder")
                .weiBeiText(12, weight: .medium)
            Text(store.ui("未检测到可选文本层", "No selectable text layer"))
                .weiBeiText(12, weight: .medium)
        }
        .foregroundStyle(WeiBeiTheme.secondaryInk)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .weibeiEtchedBackground(
            fill: WeiBeiTheme.paperRaised.opacity(0.34),
            stroke: WeiBeiTheme.hairline.opacity(0.24),
            cornerRadius: 8
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func pdfControls(compact: Bool) -> some View {
        if pdfBilingualEnabled {
            Button { setBilingualReading(false) } label: {
                if compact {
                    Image(systemName: "doc.text")
                } else {
                    Text(store.ui("PDF 原页", "Original PDF"))
                }
            }
            .weiBeiText(12, weight: .medium)
            .padding(.horizontal, compact ? 0 : 6)
            .frame(minWidth: 24, minHeight: 24)
            .accessibilityLabel(store.ui("PDF 原页", "Original PDF"))
            .help(store.ui("PDF 原页", "Original PDF"))
            if translationStatus == .translating {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(store.ui("正在翻译…", "Translating…"))
            }
        } else {
            pdfModeToggle(compact: compact)
        }
        if supportsBilingualReading {
            translationMenu(showsLabel: !compact)
        }

        if (pdfBrowseMode == .page || pdfBilingualEnabled), pdfPageCount > 1 {
            Group {
                if !compact {
                    Rectangle()
                        .fill(WeiBeiTheme.hairline.opacity(0.55))
                        .frame(width: 1, height: 16)
                        .padding(.horizontal, 2)
                }

                Button {
                    navigatePDFPage(to: PageNavigator.previous(pdfPageIndex))
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(WeiBeiIconButtonStyle(size: 22))
                .keyboardShortcut("[", modifiers: [.command, .option])
                .accessibilityLabel(Text(store.ui("上一页", "Previous page")))
                .help(store.ui("上一页", "Previous page"))

                if !compact {
                    Text(PageNavigator.display(pdfPageIndex, pageCount: pdfPageCount))
                        .weiBeiText(12, weight: .medium, design: .monospaced)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .frame(width: 50, height: 22)
                }

                Button {
                    navigatePDFPage(to: PageNavigator.next(pdfPageIndex, pageCount: pdfPageCount))
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(WeiBeiIconButtonStyle(size: 22))
                .keyboardShortcut("]", modifiers: [.command, .option])
                .accessibilityLabel(Text(store.ui("下一页", "Next page")))
                .help(store.ui("下一页", "Next page"))
            }
            .transition(WeiBeiTransition.floating)
        }
    }

    private func navigatePDFPage(to pageIndex: Int) {
        revealPDFControls()
        guard pageIndex != pdfPageIndex else { return }
        store.recordReaderPageNavigationPoint()
        if pdfBrowseMode == .scroll { pdfRailTargetPageIndex = pageIndex }
        setVisiblePDFPage(pageIndex)
    }

    private func pdfModeToggle(compact: Bool) -> some View {
        let showsLabel = !compact && showsPDFModeLabel
        return Button(action: togglePDFBrowseMode) {
            HStack(spacing: showsLabel ? 5 : 0) {
                Image(systemName: pdfBrowseMode.systemImage)
                    .weiBeiText(12, weight: .semibold)
                if showsLabel {
                    Text(pdfBrowseMode.label(language: store.interfaceLanguage))
                        .weiBeiText(12, weight: .medium)
                }
            }
            .foregroundStyle(pdfModeForeground)
            .padding(.horizontal, showsLabel ? 7 : 4)
            .frame(width: showsLabel ? nil : 18, height: 24)
            .weibeiEtchedBackground(
                fill: WeiBeiTheme.paperInset.opacity(pdfControlsActive ? 0.16 : 0.08),
                stroke: WeiBeiTheme.hairline.opacity(pdfControlsActive ? 0.58 : 0.18),
                cornerRadius: 8
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .animation(WeiBeiMotion.visibility(showsLabel), value: showsLabel)
        }
        .accessibilityLabel(Text(store.ui("切换 PDF 浏览方式，当前\(pdfBrowseMode.label(language: store.interfaceLanguage))", "Switch PDF browsing mode. Current: \(pdfBrowseMode.label(language: store.interfaceLanguage))")))
        .help(store.ui("切换到\(pdfBrowseMode.toggled.help(language: store.interfaceLanguage))", "Switch to \(pdfBrowseMode.toggled.help(language: store.interfaceLanguage))"))
    }

    private func togglePDFBrowseMode() {
        withAnimation(WeiBeiMotion.feedback) {
            pdfBrowseMode = pdfBrowseMode.toggled
        }
        revealPDFControls(collapseAfter: 0.85)
    }

    private var pdfControlsActive: Bool {
        pdfControlsExpanded
    }

    private var pdfModeForeground: Color {
        if pdfBrowseMode == .page {
            return WeiBeiTheme.accent
        }
        return WeiBeiTheme.secondaryInk
    }

    private var showsPDFModeLabel: Bool {
        PDFModeChipPresentation.showsLabel(isExpanded: pdfControlsExpanded)
    }

    private func revealPDFControls(collapseAfter delay: TimeInterval = 1.25) {
        withAnimation(WeiBeiMotion.visibility(true)) {
            pdfControlsExpanded = true
        }
        schedulePDFControlsAutoCollapse(after: delay)
    }

    private func schedulePDFControlsAutoCollapse(after delay: TimeInterval) {
        let token = UUID()
        pdfControlsAutoCollapseToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard pdfControlsAutoCollapseToken == token else { return }
            collapsePDFControlsExpandedText()
        }
    }

    private func schedulePDFControlsLeaveCollapse(after delay: TimeInterval) {
        let token = UUID()
        pdfControlsLeaveCollapseToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard pdfControlsLeaveCollapseToken == token else { return }
            collapsePDFControlsExpandedText()
        }
    }

    private func cancelPDFControlsLeaveCollapse() {
        pdfControlsLeaveCollapseToken = nil
    }

    /// Collapse only folds the expanded text back — `hovering` belongs to real
    /// onHover events exclusively and must survive any timer.
    private func collapsePDFControlsExpandedText() {
        withAnimation(WeiBeiMotion.visibility(false)) {
            pdfControlsExpanded = false
        }
    }

    @ViewBuilder
    private var readerBody: some View {
        if let item = store.selectedMaterialItem {
            switch item.kind {
            case .pdf:
                if let url = item.url {
                    if pdfDocumentUnreadable {
                        // R6: damaged or password-locked PDF — say so instead of blank paper.
                        MaterialReadFailureView(fileName: store.displayTitle(for: item), revealURL: url)
                    } else {
                    PDFReaderRepresentable(
                        url: url,
                        contentRevision: item.contentRevision,
                        browseMode: pdfBrowseMode,
                        restorationRequest: pendingPDFRestorationRequest,
                        onRestorationFinished: finishPDFRestoration,
                        searchQuery: store.effectiveReaderSearch,
                        searchTargetPageIndex: store.readerSourceHighlightPageIndex,
                        searchNavigationRequest: paneState.readerSearchNavigationRequest,
                        searchRequestedIndex: paneState.readerSearchRequestedIndex,
                        searchSessionID: paneState.readerSearchSessionID,
                        searchReturnRequest: paneState.readerSearchReturnRequest,
                        onSearchResults: { query, results, index in
                            reportSearchResults(query, results, index, for: item.id)
                        },
                        appearanceMode: store.appearanceMode,
                        adaptsDocumentColors: store.adaptImportedDocumentColors,
                        hidesHostedDocument: store.materialPickerPresented || (bilingualPDFPage != nil && !pdfSearchActive),
                        pageIndex: visiblePDFPageBinding,
                        pageCount: $pdfPageCount,
                        railTargetPageIndex: $pdfRailTargetPageIndex,
                        underlineSnippets: store.markedSelectionAskThreads(forItemID: item.id).map(\.selectionText),
                        askUnderlineMarks: store.markedSelectionAskThreads(forItemID: item.id).map {
                            (id: $0.id.uuidString, text: $0.selectionText, anchor: $0.documentAnchor)
                        },
                        onAskUnderlineActivate: { threadID, anchor in
                            if let uuid = UUID(uuidString: threadID) {
                                store.openSelectionAskThread(uuid, anchor: anchor)
                            }
                        },
                        remarkMarks: store.selectionRemarkRecords(forItemID: item.id).map {
                            (id: $0.id.uuidString, anchor: $0.documentAnchor, text: $0.selectionText)
                        },
                        activeRemarkID: activeRemarkID?.uuidString,
                        excerptRevealRequest: store.excerptRevealRequest,
                        onRemarkMarkActivate: { recordID, anchor in
                            store.openSelectionRemarkRecord(recordID, anchor: anchor)
                        },
                        onSelectableTextChange: { available in pdfHasSelectableText = available },
                        onTranslationPageChange: !pdfBilingualEnabled ? nil : { page in
                            guard store.selectedMaterialItem?.id == item.id,
                                  store.selectedMaterialItem?.contentRevision == item.contentRevision,
                                  bilingualEnabled else { return }
                            pdfTranslationPage = (item.id, item.contentRevision, page)
                        },
                        onDocumentTap: { store.clearReaderSourceHighlight() },
                        onDocumentReadabilityChange: { readable in pdfDocumentUnreadable = !readable }
                    ) { text, anchor, selectionPageIndex, documentAnchor in
                        let title = store.displayTitle(for: item)
                        let ownerTitle = store.ui("\(title)，第 \(selectionPageIndex + 1) 页", "\(title), page \(selectionPageIndex + 1)")
                        store.updateReaderLocationTitle(ownerTitle)
                        store.updateSelection(
                            text,
                            source: .document,
                            anchor: anchor,
                            ownerTitle: ownerTitle,
                            documentAnchor: documentAnchor.map { SelectionDocumentAnchor(pdf: $0) }
                        )
                    }
                    }
                } else {
                    MaterialReadFailureView(fileName: store.displayTitle(for: item))
                }
            case .html, .docx, .pptx:
                if let url = item.url {
                    WebReaderRepresentable(
                        url: url,
                        contentRevision: item.contentRevision,
                        searchQuery: store.effectiveReaderSearch,
                        searchNavigationRequest: paneState.readerSearchNavigationRequest,
                        searchRequestedIndex: paneState.readerSearchRequestedIndex,
                        searchSessionID: paneState.readerSearchSessionID,
                        searchReturnRequest: paneState.readerSearchReturnRequest,
                        onSearchResults: { query, results, index in reportSearchResults(query, results, index, for: item.id) },
                        appearanceMode: store.appearanceMode,
                        adaptsDocumentColors: store.adaptImportedDocumentColors,
                        hidesHostedDocument: store.materialPickerPresented,
                        onResourceIssuesChange: { htmlResourceIssues = $0 },
                        contentRailTarget: htmlContentRailTarget,
                        selectionAskMarks: selectionAskMarksJSON(for: item.id),
                        selectionRemarkMarks: remarkMarksJSON(for: item.id),
                        onContentRailChange: applyHTMLContentRailSections,
                        onContentRailActiveChange: applyHTMLContentRailActiveID,
                        onContentRailTargetUnavailable: { requestID in
                            guard htmlContentRailTarget?.requestID == requestID else { return }
                            failPendingHTMLLocation(requestID)
                        },
                        onSelectionAskMark: { threadID, anchor in
                            if let uuid = UUID(uuidString: threadID) {
                                store.openSelectionAskThread(uuid, anchor: anchor)
                            }
                        },
                        onSelectionRemarkMark: { recordID, anchor in
                            store.openSelectionRemarkRecord(recordID, anchor: anchor)
                        },
                        onDocumentTap: { store.clearReaderSourceHighlight() },
                        translationContext: translationContext,
                        onTranslationStatus: { webTranslationStatus = $0 },
                        interfaceLanguage: store.interfaceLanguage
                    ) { text, anchor in
                        store.updateSelection(text, source: .document, anchor: anchor)
                    }
                } else {
                    MaterialReadFailureView(fileName: store.displayTitle(for: item))
                }
            case .markdown:
                if let url = item.url {
                    if markdownSnapshotItemID == item.id,
                       markdownSnapshotRevision == item.contentRevision,
                       let text = markdownSnapshotText {
                        markdownReader(markdown: text, markdownBaseURL: url.deletingLastPathComponent())
                    } else if markdownSnapshotItemID == item.id,
                              markdownSnapshotRevision == item.contentRevision,
                              markdownSnapshotFailed {
                        MarkdownReadFailureView(fileName: url.lastPathComponent)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    MaterialReadFailureView(fileName: store.displayTitle(for: item))
                }
            case .text:
                if let url = item.url,
                   let data = try? CourseProjectFileWorker
                    .readBoundedRegularFile(
                        at: url,
                        maximumByteCount: CourseProjectFileWorker
                            .markdownMaximumByteCount
                    ),
                   let text = Self.decodeTextMaterial(data) {
                    let position = plainTextPosition.forMaterial(item.id)
                    if bilingualEnabled {
                        let document = position.bilingualDocument(url: url, revision: item.contentRevision) {
                            Self.plainTextBilingualHTML(text, revision: item.contentRevision,
                                                        openingOffset: position.openingOffset)
                        }
                        WebReaderRepresentable(
                            html: document.html,
                            htmlLoadID: document.id,
                            searchQuery: store.effectiveReaderSearch,
                            searchNavigationRequest: paneState.readerSearchNavigationRequest,
                            searchRequestedIndex: paneState.readerSearchRequestedIndex,
                            searchSessionID: paneState.readerSearchSessionID,
                            searchReturnRequest: paneState.readerSearchReturnRequest,
                            onSearchResults: { query, results, index in reportSearchResults(query, results, index, for: item.id) },
                            appearanceMode: store.appearanceMode,
                            hidesHostedDocument: store.materialPickerPresented,
                            selectionAskMarks: selectionAskMarksJSON(for: item.id),
                            onSelectionAskMark: { threadID, anchor in
                                if let uuid = UUID(uuidString: threadID) {
                                    store.openSelectionAskThread(uuid, anchor: anchor)
                                }
                            },
                            onDocumentTap: { store.clearReaderSourceHighlight() },
                            onPlainTextPositionChange: { offset in
                                if position.materialID == item.id { position.offset = offset }
                            },
                            translationContext: translationContext,
                            onTranslationStatus: { webTranslationStatus = $0 },
                            interfaceLanguage: store.interfaceLanguage
                        ) { text, anchor in
                            store.updateSelection(text, source: .document, anchor: anchor)
                        }
                    } else {
                        PlainTextReaderView(text: text, searchQuery: store.effectiveReaderSearch, appearanceMode: store.appearanceMode,
                            searchNavigationRequest: paneState.readerSearchNavigationRequest,
                            searchRequestedIndex: paneState.readerSearchRequestedIndex,
                            searchSessionID: paneState.readerSearchSessionID,
                            searchReturnRequest: paneState.readerSearchReturnRequest,
                            onSearchResults: { query, results, index in reportSearchResults(query, results, index, for: item.id) },
                            underlineSnippets: store.markedSelectionAskThreads(forItemID: item.id).map(\.selectionText),
                            readingPosition: position,
                            onDocumentTap: { store.clearReaderSourceHighlight() }) { text, anchor in
                            store.updateSelection(text, source: .document, anchor: anchor)
                        }
                        .id(item.id)
                    }
                } else {
                    MaterialReadFailureView(fileName: store.displayTitle(for: item))
                }
            }
        } else if store.selectedItem?.isNotebookNote == true {
            NotebookSelectedReaderView()
        } else {
            EmptyReaderView()
        }
    }

    private func reportSearchResults(_ query: String, _ results: [ReaderSearchResult], _ index: Int, for materialID: String) {
        guard store.selectedMaterialItem?.id == materialID,
              ReaderSearch.cleaned(store.readerSearch) == query else { return }
        paneState.adoptReaderSearchResults(results, reportedIndex: index, query: query, materialID: materialID)
    }

    private func loadMarkdownSnapshot() {
        guard let item = store.selectedMaterialItem,
              item.kind == .markdown,
              let url = item.url else {
            markdownSnapshotItemID = nil
            markdownSnapshotRevision = nil
            markdownSnapshotText = nil
            markdownSnapshotFailed = false
            return
        }
        markdownSnapshotItemID = item.id
        markdownSnapshotRevision = item.contentRevision
        guard let data = try? CourseProjectFileWorker.readBoundedRegularFile(
            at: url,
            maximumByteCount: CourseProjectFileWorker.markdownMaximumByteCount
        ), let text = Self.decodeTextMaterial(data) else {
            markdownSnapshotText = nil
            markdownSnapshotFailed = true
            return
        }
        markdownSnapshotText = text
        markdownSnapshotFailed = false
    }

    /// R6: 中文讲义常见 GBK/GB18030 编码；UTF-8 解不开时用 GB18030 再试一次，
    /// 两种都失败才按读不出来处理。
    static let gb18030TextEncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )

    static func decodeTextMaterial(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: ReaderView.gb18030TextEncoding)
    }

    private static func plainTextBilingualHTML(_ text: String, revision: UInt64, openingOffset: Int) -> String {
        var paragraphs = ""
        var offset = 0
        var lineNumber = 1
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, _, fullRange, _ in
            let escaped = (line ?? "").replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
            paragraphs += "<p data-weibei-text-offset=\"\(offset)\" data-weibei-text-line=\"\(lineNumber)\">\(escaped)</p>"
            offset += text[fullRange].utf16.count
            lineNumber += 1
        }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        body{margin:0;padding:50px min(50px,8vw);font:15px/1.2 ui-monospace,monospace}
        p{margin:0;min-height:1.2em;white-space:pre-wrap;overflow-wrap:anywhere;scroll-margin-top:50px}
        [data-weibei-reader-translation]{font-family:-apple-system,sans-serif}
        </style></head><body data-weibei-plain-text data-weibei-revision="\(revision)">\(paragraphs)
        <script>
        (() => {
          const lines = Array.from(document.querySelectorAll('p[data-weibei-text-offset]'));
          if (!lines.length) return;
          const offsetOf = line => Number(line.dataset.weibeiTextOffset);
          if (\(openingOffset) > 0) {
            lines.findLast(line => offsetOf(line) <= \(openingOffset))?.scrollIntoView({block:'start',behavior:'instant'});
          }
          let frame, lastOffset;
          window.addEventListener('scroll', () => {
            if (frame) return;
            frame = requestAnimationFrame(() => {
              frame = undefined;
              let first = 0, end = lines.length;
              const top = Math.min(50, innerHeight / 2);
              while (first < end) {
                const middle = (first + end) >> 1;
                if (lines[middle].getBoundingClientRect().bottom <= top) first = middle + 1;
                else end = middle;
              }
              const offset = offsetOf(lines[Math.min(first, lines.length - 1)]);
              if (offset === lastOffset) return;
              lastOffset = offset;
              const loadToken = document.querySelector('meta[name="weibei-reader-load-token"]')?.content;
              window.webkit.messageHandlers.plainTextPosition.postMessage({offset, loadToken});
            });
          }, {passive:true});
        })();
        </script></body></html>
        """
    }

    private func markdownReader(markdown: String, markdownBaseURL: URL?) -> some View {
        MarkdownDocumentReaderView(
            markdown: markdown,
            markdownBaseURL: markdownBaseURL,
            searchQuery: store.effectiveReaderSearch,
            searchNavigationRequest: paneState.readerSearchNavigationRequest,
            searchRequestedIndex: paneState.readerSearchRequestedIndex,
            searchSessionID: paneState.readerSearchSessionID,
            searchReturnRequest: paneState.readerSearchReturnRequest,
            onSearchResults: { query, results, index in
                guard let id = store.selectedMaterialItem?.id else { return }
                reportSearchResults(query, results, index, for: id)
            },
            appearanceMode: store.appearanceMode,
            interfaceLanguage: store.interfaceLanguage,
            selectionAskMarks: selectionAskMarksJSON(for: store.selectedMaterialItem?.id ?? ""),
            selectionRemarkMarks: remarkMarksJSON(for: store.selectedMaterialItem?.id ?? ""),
            translationContext: translationContext,
            onTranslationStatus: { webTranslationStatus = $0 },
            onWikiLink: { title in store.openOrCreateWikiNote(title: title) },
            onSourceReference: { reference in store.openSourceReference(reference) },
            onSelectionAskMark: { threadID, anchor in
                if let uuid = UUID(uuidString: threadID) {
                    store.openSelectionAskThread(uuid, anchor: anchor)
                }
            },
            onSelectionRemarkMark: { recordID, anchor in
                store.openSelectionRemarkRecord(recordID, anchor: anchor)
            }
        ) { text, anchor in
            store.updateSelection(text, source: .document, anchor: anchor)
        }
    }

}

struct WebReaderContentRailSection: Hashable {
    var id: String
    var position: CGFloat
    var level: Int
    var title: String
    var excerpt: String
    var metadata: String
}

struct WebReaderContentRailTarget: Equatable {
    var id: String
    var requestID = UUID()
}

enum WebReaderContentRailEventReason: String {
    case initial
    case resize
    case mutation
    case scroll
    case jump
    case programmatic
    case unknown
}

struct WebReaderContentRailActiveChange {
    var id: String?
    var title: String? = nil
    var reason: WebReaderContentRailEventReason
}

/// R2: 跳页请求（引用跳原文、继续上次、目录跳页）的落地计划。
/// 浏览模式保持用户当前选择；滚动模式用 rail 目标（`PDFView.go(to:)`）跳页，
/// 翻页模式只改页码。
struct PDFPageJumpPlan: Equatable {
    var browseMode: PDFBrowseMode
    var pageIndex: Int
    var railTargetPageIndex: Int?

    static func resolve(targetPageIndex: Int, pageCount: Int, browseMode: PDFBrowseMode) -> PDFPageJumpPlan {
        let resolved = min(max(targetPageIndex, 0), max(pageCount - 1, 0))
        switch browseMode {
        case .scroll:
            return PDFPageJumpPlan(browseMode: .scroll, pageIndex: resolved, railTargetPageIndex: resolved)
        case .page:
            return PDFPageJumpPlan(browseMode: .page, pageIndex: resolved, railTargetPageIndex: nil)
        }
    }
}

struct PDFPageRestorationRequest: Equatable {
    var pageIndex: Int
    var requestID: UUID
    var materialID: String
    var documentURL: URL

    init(pageIndex: Int, requestID: UUID, materialID: String, documentURL: URL) {
        self.pageIndex = pageIndex
        self.requestID = requestID
        self.materialID = materialID
        self.documentURL = documentURL.standardizedFileURL
    }

    func resolved(pageCount: Int) -> PDFPageRestorationRequest {
        PDFPageRestorationRequest(
            pageIndex: min(max(pageIndex, 0), max(pageCount - 1, 0)),
            requestID: requestID,
            materialID: materialID,
            documentURL: documentURL
        )
    }

    func matches(materialID: String?, documentURL: URL?, requestID: UUID) -> Bool {
        self.requestID == requestID
            && self.materialID == materialID
            && self.documentURL == documentURL?.standardizedFileURL
    }

    func hasSameIdentity(as other: PDFPageRestorationRequest) -> Bool {
        matches(materialID: other.materialID, documentURL: other.documentURL, requestID: other.requestID)
    }
}

struct PDFDocumentLoadIdentity: Equatable {
    var documentIdentifier: ObjectIdentifier
    var generation: Int
    var documentURL: URL

    init(documentIdentifier: ObjectIdentifier, generation: Int, documentURL: URL) {
        self.documentIdentifier = documentIdentifier
        self.generation = generation
        self.documentURL = documentURL.standardizedFileURL
    }
}

enum PDFPageRestorationAttemptResolution: Equatable {
    case jump
    case confirm
    case abandon
}

enum PDFPageRestorationFinishResolution: Equatable {
    case confirmed
    case abandoned
}

struct PDFPageRestorationAttemptState: Equatable {
    private(set) var requestID: UUID?
    private(set) var loadIdentity: PDFDocumentLoadIdentity?
    private(set) var attemptCount = 0

    mutating func resolve(
        requestID: UUID,
        loadIdentity: PDFDocumentLoadIdentity,
        currentPageIndex: Int,
        targetPageIndex: Int,
        userInitiated: Bool
    ) -> PDFPageRestorationAttemptResolution {
        if self.requestID != requestID || self.loadIdentity != loadIdentity {
            self.requestID = requestID
            self.loadIdentity = loadIdentity
            attemptCount = 0
        }
        if userInitiated { return .abandon }
        if currentPageIndex == targetPageIndex { return .confirm }
        guard attemptCount < 2 else { return .abandon }
        attemptCount += 1
        return .jump
    }

    mutating func reset() {
        requestID = nil
        loadIdentity = nil
        attemptCount = 0
    }
}

enum PDFPageRestorationEventResolution: Equatable {
    case publish
    case retry
    case confirm
    case ignore

    static func resolve(
        activeRequest: PDFPageRestorationRequest?,
        requestAtEvent: PDFPageRestorationRequest?,
        reportedPageIndex: Int,
        pageCount: Int
    ) -> PDFPageRestorationEventResolution {
        guard (0..<pageCount).contains(reportedPageIndex) else { return .ignore }
        guard let requestAtEvent else {
            return activeRequest == nil ? .publish : .ignore
        }
        guard let activeRequest,
              activeRequest.hasSameIdentity(as: requestAtEvent) else {
            return .ignore
        }
        let target = activeRequest.resolved(pageCount: pageCount).pageIndex
        return reportedPageIndex == target ? .confirm : .retry
    }
}

enum PDFBrowseMode: String, CaseIterable, Identifiable {
    case scroll
    case page

    var id: String { rawValue }

    func label(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .scroll:
            return language.text("滚动", "Scroll")
        case .page:
            return language.text("翻页", "Page")
        }
    }

    var systemImage: String {
        switch self {
        case .scroll: "arrow.up.and.down"
        case .page: "rectangle.portrait"
        }
    }

    var toggled: PDFBrowseMode {
        switch self {
        case .scroll: .page
        case .page: .scroll
        }
    }

    func help(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .scroll:
            return language.text("连续滚动浏览 PDF", "continuous PDF scrolling")
        case .page:
            return language.text("单页翻页浏览 PDF", "single-page PDF browsing")
        }
    }
}

private struct ReaderPaneSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 1, next.height > 1 {
            value = next
        }
    }
}

private enum ReaderPlatformViewSizing {
    /// Prefer the SwiftUI proposal so AppKit never walks WKWebView/PDFView Auto Layout
    /// for intrinsic fitting size (that path froze the main thread in production hangs).
    static func proposedReaderSize(
        _ proposal: ProposedViewSize,
        fallback: CGSize
    ) -> CGSize {
        let width = proposal.width ?? (fallback.width > 1 ? fallback.width : 1)
        let height = proposal.height ?? (fallback.height > 1 ? fallback.height : 1)
        return CGSize(width: max(width, 1), height: max(height, 1))
    }
}

struct PDFReaderRepresentable: ReaderRepresentable {
    var url: URL
    var contentRevision: UInt64 = 0
    var browseMode: PDFBrowseMode
    var restorationRequest: PDFPageRestorationRequest?
    var onRestorationFinished: (PDFPageRestorationRequest, Int?, PDFPageRestorationFinishResolution) -> Void
    var searchQuery: String
    var searchTargetPageIndex: Int?
    var searchNavigationRequest: Int
    var searchRequestedIndex: Int
    var searchSessionID: Int
    var searchReturnRequest: Int
    var onSearchResults: (String, [ReaderSearchResult], Int) -> Void
    var appearanceMode: WeiBeiAppearanceMode
    var adaptsDocumentColors: Bool
    /// Glass paper is clear, and PDFView ignores ancestor opacity.
    var hidesHostedDocument = false
    @Binding var pageIndex: Int
    @Binding var pageCount: Int
    @Binding var railTargetPageIndex: Int?
    var underlineSnippets: [String] = []
    /// Asked-selection marks with thread ids for hover/click reopen.
    var askUnderlineMarks: [(id: String, text: String, anchor: SelectionDocumentAnchor?)] = []
    var onAskUnderlineActivate: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    /// 记过原文标记(句末朱砂短棒):数据来自 selectionRemarkRecords,渲染在 ReaderPDFRemarkMarks。
    var remarkMarks: [(id: String, anchor: SelectionDocumentAnchor?, text: String)] = []
    var activeRemarkID: String?
    var excerptRevealRequest: ExcerptRevealRequest?
    var onRemarkMarkActivate: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onSelectableTextChange: (Bool?) -> Void = { _ in }
    var onTranslationPageChange: ((ReaderPDFTranslationPage) -> Void)?
    /// X8: fired on a plain tap/click inside the document (ask-underline hits excluded).
    var onDocumentTap: () -> Void = {}
    /// R6: false when PDFKit cannot parse or unlock the file — the host swaps in a failure page.
    var onDocumentReadabilityChange: (Bool) -> Void = { _ in }
    var onSelectionChange: (String, SelectionPopoverAnchor?, Int, PDFSelectionAnchor?) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent

    func makeCoordinator() -> Coordinator {
        Coordinator(
            pageIndex: $pageIndex,
            pageCount: $pageCount,
            onSelectableTextChange: onSelectableTextChange,
            onSelectionChange: onSelectionChange,
            onAskUnderlineActivate: onAskUnderlineActivate,
            onRemarkMarkActivate: onRemarkMarkActivate
        )
    }

#if targetEnvironment(macCatalyst)
    func makeUIView(context: Context) -> ReaderPDFView { makeReaderView(context: context) }
    func updateUIView(_ view: ReaderPDFView, context: Context) { updateReaderView(view, context: context) }
    static func dismantleUIView(_ view: ReaderPDFView, coordinator: Coordinator) { dismantleReaderView(view, coordinator: coordinator) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ReaderPDFView, context: Context) -> CGSize? {
        ReaderPlatformViewSizing.proposedReaderSize(proposal, fallback: uiView.bounds.size)
    }
#else
    func makeNSView(context: Context) -> ReaderPDFView { makeReaderView(context: context) }
    func updateNSView(_ view: ReaderPDFView, context: Context) { updateReaderView(view, context: context) }
    static func dismantleNSView(_ view: ReaderPDFView, coordinator: Coordinator) { dismantleReaderView(view, coordinator: coordinator) }
#endif

    private func makeReaderView(context: Context) -> ReaderPDFView {
        let view = ReaderPDFView()
        view.autoScales = true
        view.displayDirection = .vertical
        view.backgroundColor = WeiBeiNativePalette.paper(for: appearanceMode)
        #if !targetEnvironment(macCatalyst)
                    PDFReaderOpenSafety.disableAccessibilityTree(on: view)
#endif
        view.configureDocumentColorAdaptation(enabled: adaptsDocumentColors, appearanceMode: appearanceMode)
        DispatchQueue.main.async {
            WeiBeiQuietScrollers.configureRecursively(
                in: view,
                hasVerticalScroller: true,
                hasHorizontalScroller: false
            )
            WeiBeiQuietScrollers.flashRecursively(in: view, repeatCount: 2)
        }
        context.coordinator.observe(view)
        view.reportCurrentSelection = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.reportCurrentSelection(in: view)
        }
        view.handleAskUnderlineHover = { [weak coordinator = context.coordinator, weak view] point in
            guard let view else { return }
            coordinator?.handleAskUnderlineHover(at: point, in: view)
            coordinator?.handleRemarkMarkHover(at: point, in: view)
        }
        view.handleAskUnderlineClick = { [weak coordinator = context.coordinator, weak view] point in
            guard let view, let coordinator else { return false }
            return coordinator.handleSelectionMarkClick(at: point, in: view)
        }
        view.handleTapInDocument = { [weak coordinator = context.coordinator] in
            coordinator?.onDocumentTap()
        }
        view.onUserScroll = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.cancelRestorationForUserScroll(in: view)
        }
        return view
    }

    /// Accept the SwiftUI proposal instead of Auto Layout fittingSize on PDFKit.
    /// Same hang class as HTML WKWebView: GeometryReader → PlatformView.sizeThatFits.
#if !targetEnvironment(macCatalyst)
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ReaderPDFView,
        context: Context
    ) -> CGSize? {
        ReaderPlatformViewSizing.proposedReaderSize(proposal, fallback: nsView.bounds.size)
    }

#endif

    private func updateReaderView(_ view: ReaderPDFView, context: Context) {
        view.isHidden = hidesHostedDocument
        context.coordinator.pageIndex = $pageIndex
        context.coordinator.pageCount = $pageCount
        let paletteChanged = context.coordinator.appearanceMode != appearanceMode
            || context.coordinator.customAccent != customAccent
        context.coordinator.appearanceMode = appearanceMode
        context.coordinator.customAccent = customAccent
        context.coordinator.onSelectableTextChange = onSelectableTextChange
        context.coordinator.onSelectionChange = onSelectionChange
        context.coordinator.onSearchResults = onSearchResults
        context.coordinator.onAskUnderlineActivate = onAskUnderlineActivate
        context.coordinator.onRemarkMarkActivate = onRemarkMarkActivate
        context.coordinator.onDocumentTap = onDocumentTap
        context.coordinator.onDocumentReadabilityChange = onDocumentReadabilityChange
        context.coordinator.onRestorationFinished = onRestorationFinished
        context.coordinator.updateRestorationRequest(restorationRequest)
        view.backgroundColor = WeiBeiNativePalette.paper(for: appearanceMode)
        view.configureDocumentColorAdaptation(enabled: adaptsDocumentColors, appearanceMode: appearanceMode)

        let normalizedURL = url.standardizedFileURL
        if context.coordinator.loadedURL != normalizedURL {
            pageCount = 0
            pageIndex = 0
            context.coordinator.load(normalizedURL, revision: contentRevision, initialPage: 0, in: view)
        } else if context.coordinator.loadedRevision != contentRevision {
            context.coordinator.load(normalizedURL, revision: contentRevision, initialPage: pageIndex, in: view)
        }

        let mode: PDFDisplayMode = browseMode == .scroll ? .singlePageContinuous : .singlePage
        let modeChanged = view.displayMode != mode
        if modeChanged {
            view.displayMode = mode
            view.autoScales = true
        }

        if browseMode == .page,
           let page = view.document?.page(at: min(pageIndex, max(pageCount - 1, 0))),
           view.currentPage != page {
            view.go(to: page)
        }

        if let targetPageIndex = railTargetPageIndex,
           let page = view.document?.page(at: min(max(targetPageIndex, 0), max(pageCount - 1, 0))) {
            view.go(to: page)
            DispatchQueue.main.async {
                if railTargetPageIndex == targetPageIndex {
                    railTargetPageIndex = nil
                }
            }
        }

        context.coordinator.applyRestorationIfNeeded(in: view)

        context.coordinator.applySearch(
            searchQuery,
            targetPageIndex: searchTargetPageIndex,
            in: view,
            navigationRequest: searchNavigationRequest,
            requestedIndex: searchRequestedIndex,
            sessionID: searchSessionID,
            returnRequest: searchReturnRequest
        )
        context.coordinator.applyAskUnderlines(askUnderlineMarks.isEmpty
            ? underlineSnippets.map { (id: "", text: $0, anchor: nil) }
            : askUnderlineMarks, in: view)
        context.coordinator.applyRemarkMarks(remarkMarks, in: view)
        context.coordinator.setActiveRemark(activeRemarkID, in: view)
        context.coordinator.revealRemark(excerptRevealRequest, in: view)
        context.coordinator.updateTranslation(in: view, onPage: onTranslationPageChange)
        if paletteChanged { context.coordinator.refreshAccent(in: view) }
        DispatchQueue.main.async {
            WeiBeiQuietScrollers.configureRecursively(
                in: view,
                hasVerticalScroller: true,
                hasHorizontalScroller: false
            )
            if modeChanged {
                WeiBeiQuietScrollers.flashRecursively(in: view, repeatCount: 2)
            }
        }
    }

    private static func dismantleReaderView(_ view: ReaderPDFView, coordinator: Coordinator) {
        coordinator.suspend()
        view.reportCurrentSelection = nil
        view.onUserScroll = nil
    }

    final class Coordinator: NSObject {
        var pageIndex: Binding<Int>
        var pageCount: Binding<Int>
        var onSelectableTextChange: (Bool?) -> Void
        var onSelectionChange: (String, SelectionPopoverAnchor?, Int, PDFSelectionAnchor?) -> Void
        var onAskUnderlineActivate: (String, SelectionPopoverAnchor?) -> Void
        private var onTranslationPageChange: ((ReaderPDFTranslationPage) -> Void)?
        private var lastTranslationPage: Int?
        var appearanceMode: WeiBeiAppearanceMode = .paper
        var customAccent: WeiBeiAccentColor?
        private weak var observedView: PDFView?
        private var observer: NSObjectProtocol?
        private var pageObserver: NSObjectProtocol?
        private var eventMonitor: Any?
        private var selectionWork: DispatchWorkItem?
        private var nativeTextPageIndexes: Set<Int> = []
        private var ocrPagesByPageIndex: [Int: PDFOCRPage] = [:]
        private var visibleOCROverlays: [PDFPage: ReaderPDFOCRPageHost] = [:]
        private let ocrQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .userInitiated
            return queue
        }()
        // Only ocrQueue reads this copy. PDFKit owns the separate, displayed document.
        private var ocrDocument: PDFDocument?
        private var pendingOCR: [Int: BlockOperation] = [:]
        private var ocrHighlightedLinesByPageIndex: [Int: Set<Int>] = [:]
        private var lastSearchQuery = ""
        var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
        private struct SearchHit {
            let selection: PDFSelection?
            let pageIndex: Int
            let ocrLineIndex: Int?
            let bounds: CGRect
            let preview: String
            let matchRange: NSRange
        }
        private var searchHits: [SearchHit] = []
        private var searchResultIndex = -1
        private var lastSearchNavigationRequest = 0
        private var lastSearchSessionID = 0
        private var lastSearchReturnRequest = 0
        private var searchOrigin: PDFDestination?
        private var searchPublication = 0
        private var lastSearchTargetPageIndex: Int?
        private var loadGeneration = 0
        private(set) var loadedURL: URL?
        private var lastAppliedAskUnderlineMarks: [(id: String, text: String, anchor: SelectionDocumentAnchor?)] = []
        private var askUnderlineHits: [(threadID: String, pageIndex: Int, hitBounds: CGRect)] = []
        private var hoveredAskThreadID: String?
        var onRemarkMarkActivate: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
        var onDocumentTap: () -> Void = {}
        var onDocumentReadabilityChange: (Bool) -> Void = { _ in }
        var onRestorationFinished: (PDFPageRestorationRequest, Int?, PDFPageRestorationFinishResolution) -> Void = { _, _, _ in }
        var remarkHits: [PDFRemarkMarkHit] = []
        var hoveredRemarkRecordID: String?
        var activeRemarkRecordID: String?
        var lastExcerptRevealRequestID: UUID?
        var lastAppliedRemarkMarkSignature: String?
        private var selectionReportGate = PDFSelectionReportGate()
        private var lastPointerInView: CGPoint?
        private var restorationRequest: PDFPageRestorationRequest?
        private var restorationConfirmationWork: DispatchWorkItem?
        private var restorationAttemptState = PDFPageRestorationAttemptState()
        private let askUnderlineMarker = "weibei-selection-ask"
        private let askUnderlineHoverMarker = "weibei-selection-ask-hover"
        private var selectionAnnotations: [String: [PDFAnnotation]] = [:]

        func addSelectionAnnotation(_ annotation: PDFAnnotation, to page: PDFPage, marker: String) {
            annotation.userName = marker
            page.addAnnotation(annotation)
            selectionAnnotations[marker, default: []].append(annotation)
        }

        func removeSelectionAnnotations(marked marker: String) {
            for annotation in selectionAnnotations.removeValue(forKey: marker) ?? [] {
                annotation.page?.removeAnnotation(annotation)
            }
        }

        func refreshAccent(in view: PDFView) {
            let accent = WeiBeiNativePalette.accent(for: appearanceMode)
            let colors = [
                askUnderlineMarker: accent.withAlphaComponent(0.92),
                askUnderlineHoverMarker: accent.withAlphaComponent(0.12),
                Self.remarkMarkMarker: accent,
                Self.remarkMarkHoverMarker: accent.withAlphaComponent(0.14),
            ]
            var changedPages: Set<PDFPage> = []
            for (marker, annotations) in selectionAnnotations {
                guard let color = colors[marker] else { continue }
                for annotation in annotations {
                    annotation.color = color
                    if marker == Self.remarkMarkMarker {
                        annotation.setValue(color, forAnnotationKey: .interiorColor)
                    }
                    if let page = annotation.page { changedPages.insert(page) }
                }
            }
            for page in changedPages { view.annotationsChanged(on: page) }

            let selection = WeiBeiNativePalette.selectionFill(for: appearanceMode)
            view.currentSelection?.color = selection
            if view.highlightedSelections?.isEmpty == false {
                // PDFKit caches the drawn highlights. Reinstall them to redraw in the new color.
                view.highlightedSelections = nil
                applySearchHighlights(in: view)
            }
            for host in visibleOCROverlays.values { host.content?.applySelectionTint(selection) }
        }

        init(
            pageIndex: Binding<Int>,
            pageCount: Binding<Int>,
            onSelectableTextChange: @escaping (Bool?) -> Void,
            onSelectionChange: @escaping (String, SelectionPopoverAnchor?, Int, PDFSelectionAnchor?) -> Void,
            onAskUnderlineActivate: @escaping (String, SelectionPopoverAnchor?) -> Void,
            onRemarkMarkActivate: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
        ) {
            self.pageIndex = pageIndex
            self.pageCount = pageCount
            self.onSelectableTextChange = onSelectableTextChange
            self.onSelectionChange = onSelectionChange
            self.onAskUnderlineActivate = onAskUnderlineActivate
            self.onRemarkMarkActivate = onRemarkMarkActivate
        }

        func suspend() {
            loadGeneration += 1
            ocrQueue.cancelAllOperations()
            pendingOCR.removeAll()
            selectionWork?.cancel()
            restorationConfirmationWork?.cancel()
            restorationConfirmationWork = nil
            removeObservers()
        }

        func updateRestorationRequest(_ request: PDFPageRestorationRequest?) {
            guard restorationRequest != request else { return }
            restorationConfirmationWork?.cancel()
            restorationConfirmationWork = nil
            restorationRequest = request
            restorationAttemptState.reset()
        }

        func applyRestorationIfNeeded(in view: PDFView) {
            guard let document = view.document,
                  document.pageCount > 0,
                  let request = restorationRequest?.resolved(pageCount: document.pageCount),
                  request.documentURL == loadedURL,
                  let loadIdentity = currentLoadIdentity(for: document),
                  let currentPage = view.currentPage,
                  let targetPage = document.page(at: request.pageIndex) else { return }
            let currentPageIndex = document.index(for: currentPage)
            switch restorationAttemptState.resolve(
                requestID: request.requestID,
                loadIdentity: loadIdentity,
                currentPageIndex: currentPageIndex,
                targetPageIndex: request.pageIndex,
                userInitiated: false
            ) {
            case .jump:
                view.go(to: targetPage)
                scheduleRestorationConfirmation(request, document: document, loadIdentity: loadIdentity, in: view)
            case .confirm:
                scheduleRestorationConfirmation(request, document: document, loadIdentity: loadIdentity, in: view)
            case .abandon:
                finishRestoration(request, visiblePageIndex: currentPageIndex, resolution: .abandoned)
            }
        }

        private func scheduleRestorationConfirmation(
            _ request: PDFPageRestorationRequest,
            document: PDFDocument,
            loadIdentity: PDFDocumentLoadIdentity,
            in view: PDFView
        ) {
            guard restorationConfirmationWork == nil else { return }
            let work = DispatchWorkItem { [weak self, weak view] in
                guard let self,
                      let activeRequest = self.restorationRequest,
                      activeRequest.hasSameIdentity(as: request),
                      self.currentLoadIdentity(for: document) == loadIdentity else { return }
                self.restorationConfirmationWork = nil
                guard let view,
                      view.document === document,
                      document.pageCount > 0,
                      let currentPage = view.currentPage else { return }
                let resolvedRequest = activeRequest.resolved(pageCount: document.pageCount)
                guard document.index(for: currentPage) == resolvedRequest.pageIndex else {
                    self.applyRestorationIfNeeded(in: view)
                    return
                }
                self.finishRestoration(
                    resolvedRequest,
                    visiblePageIndex: resolvedRequest.pageIndex,
                    resolution: .confirmed
                )
            }
            restorationConfirmationWork = work
            DispatchQueue.main.async(execute: work)
        }

        func cancelRestorationForUserScroll(in view: PDFView) {
            guard let document = view.document,
                  document.pageCount > 0,
                  let request = restorationRequest?.resolved(pageCount: document.pageCount),
                  request.documentURL == loadedURL,
                  let loadIdentity = currentLoadIdentity(for: document),
                  let currentPage = view.currentPage else { return }
            let currentPageIndex = document.index(for: currentPage)
            guard restorationAttemptState.resolve(
                requestID: request.requestID,
                loadIdentity: loadIdentity,
                currentPageIndex: currentPageIndex,
                targetPageIndex: request.pageIndex,
                userInitiated: true
            ) == .abandon else { return }
            finishRestoration(request, visiblePageIndex: nil, resolution: .abandoned)
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self,
                      let view,
                      view.document === document,
                      self.currentLoadIdentity(for: document) == loadIdentity,
                      let stablePage = view.currentPage else { return }
                self.pageCount.wrappedValue = document.pageCount
                self.pageIndex.wrappedValue = document.index(for: stablePage)
            }
        }

        private func finishRestoration(
            _ request: PDFPageRestorationRequest,
            visiblePageIndex: Int?,
            resolution: PDFPageRestorationFinishResolution
        ) {
            guard restorationRequest?.hasSameIdentity(as: request) == true else { return }
            restorationConfirmationWork?.cancel()
            restorationConfirmationWork = nil
            restorationRequest = nil
            restorationAttemptState.reset()
            onRestorationFinished(request, visiblePageIndex, resolution)
        }

        private func currentLoadIdentity(for document: PDFDocument) -> PDFDocumentLoadIdentity? {
            guard let loadedURL else { return nil }
            return PDFDocumentLoadIdentity(
                documentIdentifier: ObjectIdentifier(document),
                generation: loadGeneration,
                documentURL: loadedURL
            )
        }

        var loadedRevision: UInt64 = 0

        func load(_ url: URL, revision: UInt64, initialPage: Int, in view: PDFView) {
            restorationConfirmationWork?.cancel()
            restorationConfirmationWork = nil
            restorationAttemptState.reset()
            loadGeneration += 1
            let generation = loadGeneration
            let normalizedURL = url.standardizedFileURL
            loadedURL = normalizedURL
            loadedRevision = revision
            lastTranslationPage = nil
            selectionWork?.cancel()
            ocrQueue.cancelAllOperations()
            pendingOCR.removeAll()
            ocrDocument = nil
            view.document = nil
            visibleOCROverlays.removeAll()
            ocrPagesByPageIndex.removeAll()
            ocrHighlightedLinesByPageIndex.removeAll()
            nativeTextPageIndexes = []
            searchPublication &+= 1
            searchHits = []
            searchResultIndex = -1
            searchOrigin = nil
            lastSearchQuery = ""
            lastSearchTargetPageIndex = nil
            lastAppliedAskUnderlineMarks = []
            lastAppliedRemarkMarkSignature = nil
            selectionAnnotations.removeAll()
            remarkHits = []
            hoveredRemarkRecordID = nil
            askUnderlineHits = []
            hoveredAskThreadID = nil
            onSelectableTextChange(nil)

            DispatchQueue.global(qos: .userInitiated).async {
                let document = PDFDocument(url: normalizedURL)
                // R6: nil = unparsable file; isLocked = needs a password PDFKit
                // doesn't have. Either way the reader shows a failure page.
                let isReadable = document.map { !$0.isLocked } ?? false
                let inspectionDocument = isReadable ? PDFDocument(url: normalizedURL) : nil
                let firstPageHasText = isReadable
                    ? (document.flatMap { $0.page(at: 0) }
                        .map(PDFReaderOpenSafety.pageHasNativeText) ?? false)
                    : false
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view, self.loadGeneration == generation, self.loadedURL == normalizedURL else { return }
                    self.onDocumentReadabilityChange(isReadable)
                    #if !targetEnvironment(macCatalyst)
                    PDFReaderOpenSafety.disableAccessibilityTree(on: view)
#endif
                    self.ocrDocument = document?.allowsCopying == true ? inspectionDocument : nil
                    view.pageOverlayViewProvider = self.ocrDocument == nil ? nil : self
                    view.document = document
                    #if !targetEnvironment(macCatalyst)
                    PDFReaderOpenSafety.disableAccessibilityTree(on: view)
#endif
                    view.autoScales = true
                    self.pageCount.wrappedValue = document?.pageCount ?? 0
                    if self.restorationRequest == nil {
                        let pageIndex = min(initialPage, max((document?.pageCount ?? 0) - 1, 0))
                        if pageIndex > 0, let page = document?.page(at: pageIndex) { view.go(to: page) }
                        self.pageIndex.wrappedValue = pageIndex
                    }
                    if firstPageHasText {
                        self.nativeTextPageIndexes = [0]
                    }
                    self.applyRestorationIfNeeded(in: view)
                    self.updateSelectableTextState(in: view)
                    if let inspectionDocument {
                        self.finishLoadOffMain(
                            document: inspectionDocument,
                            generation: generation,
                            in: view
                        )
                    }
                    self.reportTranslationPage(in: view)
                    if !self.lastSearchQuery.isEmpty {
                        self.applySearch(
                            self.lastSearchQuery,
                            targetPageIndex: self.lastSearchTargetPageIndex,
                            in: view,
                            force: true
                        )
                    }
                    WeiBeiQuietScrollers.flashRecursively(in: view, repeatCount: 2)
                }
            }
        }

        private func finishLoadOffMain(
            document: PDFDocument,
            generation: Int,
            in view: PDFView
        ) {
            ocrQueue.addOperation { [weak self, weak view] in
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
            let generation = loadGeneration
            let operation = BlockOperation()
            operation.queuePriority = visible ? .high : .low
            operation.addExecutionBlock { [weak self, weak view, weak operation] in
                guard let operation, !operation.isCancelled, let page = document.page(at: index) else { return }
                let result = PDFOCRTextExtractor.supplementalText(from: page, pageIndex: index)
                DispatchQueue.main.async {
                    guard let self, let view, self.loadGeneration == generation,
                          self.pendingOCR[index] === operation else { return }
                    self.pendingOCR.removeValue(forKey: index)
                    switch result {
                    case let .text(text):
                        self.ocrPagesByPageIndex[index] = text
                        if let page = view.document?.page(at: index), let host = self.visibleOCROverlays[page] {
                            self.installOCR(text, for: page, in: host)
                        }
                        if self.lastTranslationPage == index { self.lastTranslationPage = nil }
                        if !self.lastSearchQuery.isEmpty {
                            self.applySearch(self.lastSearchQuery, targetPageIndex: self.lastSearchTargetPageIndex,
                                             in: view, force: true)
                        }
                    case .empty:
                        self.ocrPagesByPageIndex[index] = PDFOCRPage(pageIndex: index, lines: [])
                    case .failed:
                        break // A later visit can retry.
                    }
                    self.updateSelectableTextState(in: view)
                    self.reportTranslationPage(in: view)
                }
            }
            pendingOCR[index] = operation
            ocrQueue.addOperation(operation)
        }

        private func updateSelectableTextState(in view: PDFView) {
            guard let document = view.document,
                  let page = view.currentPage else {
                onSelectableTextChange(nil)
                return
            }
            let index = document.index(for: page)
            guard index != NSNotFound else {
                onSelectableTextChange(nil)
                return
            }
            if pendingOCR[index] != nil && !nativeTextPageIndexes.contains(index) {
                onSelectableTextChange(nil)
                return
            }
            onSelectableTextChange(nativeTextPageIndexes.contains(index) || ocrPagesByPageIndex[index]?.lines.isEmpty == false)
        }

        func observe(_ view: PDFView) {
            removeObservers()
            observedView = view
            (view as? ReaderPDFView)?.ocrTextHit = { [weak self, weak view] point in
                guard let view, let page = view.page(for: point, nearest: false),
                      let content = self?.visibleOCROverlays[page]?.content else { return nil }
                return content.textHit(at: content.convert(point, from: view))
            }
            observer = NotificationCenter.default.addObserver(
                forName: Notification.Name.PDFViewSelectionChanged,
                object: view,
                queue: .main
            ) { [weak self] _ in
                guard let self, let view = self.observedView else { return }
                self.reportCurrentSelection(in: view)
            }
            pageObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.PDFViewPageChanged,
                object: view,
                queue: .main
            ) { [weak self] _ in
                guard let self,
                      let view = self.observedView,
                      let document = view.document,
                      let page = view.currentPage else { return }
                let reportedPageCount = document.pageCount
                let reportedPageIndex = document.index(for: page)
                let requestAtEvent = self.restorationRequest?.resolved(pageCount: reportedPageCount)
                guard let eventLoadIdentity = self.currentLoadIdentity(for: document) else { return }
                // PDFKit can notify synchronously inside updateUIView/go(to:).
                // Publish after that update, otherwise SwiftUI drops the page binding write.
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          let view = self.observedView,
                          view.document === document,
                          self.currentLoadIdentity(for: document) == eventLoadIdentity else { return }
                    switch PDFPageRestorationEventResolution.resolve(
                        activeRequest: self.restorationRequest,
                        requestAtEvent: requestAtEvent,
                        reportedPageIndex: reportedPageIndex,
                        pageCount: reportedPageCount
                    ) {
                    case .publish:
                        self.pageCount.wrappedValue = reportedPageCount
                        self.pageIndex.wrappedValue = reportedPageIndex
                    case .retry:
                        self.applyRestorationIfNeeded(in: view)
                    case .confirm:
                        if let requestAtEvent {
                            self.scheduleRestorationConfirmation(
                                requestAtEvent,
                                document: document,
                                loadIdentity: eventLoadIdentity,
                                in: view
                            )
                        }
                    case .ignore:
                        break
                    }
                    self.updateSelectableTextState(in: view)
                    self.reportTranslationPage(in: view)
                }
            }
#if targetEnvironment(macCatalyst)
            (view as? ReaderPDFView)?.onPointerEvent = { [weak self, weak view] point, phase in
                guard let self, let view else { return }
                if let point { self.lastPointerInView = point }
                if phase == .began {
                    self.selectionWork?.cancel()
                    self.selectionReportGate.beginTracking()
                    return
                }
                if phase == .ended || phase == .cancelled { self.selectionReportGate.endTracking() }
                self.reportCurrentSelection(in: view)
            }
#else
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self, weak view] event in
                guard let self, let view, event.window === view.window else { return event }
                let location = view.convert(event.locationInWindow, from: nil)
                if event.type == .leftMouseUp, self.selectionReportGate.isTracking {
                    self.selectionReportGate.endTracking()
                    if view.bounds.contains(location) {
                        self.lastPointerInView = location
                    }
                    DispatchQueue.main.async { [weak self, weak view] in
                        guard let self, let view else { return }
                        self.reportCurrentSelection(in: view)
                    }
                    return event
                }
                guard view.bounds.contains(location) else { return event }
                if event.type == .leftMouseDown {
                    view.window?.makeFirstResponder(view)
                    self.selectionReportGate.beginTracking()
                    self.lastPointerInView = location
                    return event
                }
                self.lastPointerInView = location
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view else { return }
                    self.reportCurrentSelection(in: view)
                }
                return event
            }
#endif
        }

        private func removeObservers() {
            (observedView as? ReaderPDFView)?.ocrTextHit = nil
            if let observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
            if let pageObserver {
                NotificationCenter.default.removeObserver(pageObserver)
                self.pageObserver = nil
            }
#if targetEnvironment(macCatalyst)
            (observedView as? ReaderPDFView)?.onPointerEvent = nil
#else
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
#endif
            (observedView as? ReaderPDFView)?.onUserScroll = nil
        }

        func reportCurrentSelection(in view: PDFView) {
            guard !view.isHidden else { return }
            let text = PDFReaderOpenSafety.selectionText(in: view)
            if text.isEmpty && visibleOCROverlays.values.contains(where: { $0.content?.hasActiveSelection == true }) {
                return
            }
            guard selectionReportGate.shouldPublish(
                text: text,
                now: ProcessInfo.processInfo.systemUptime
            ) else { return }
            guard let selection = view.currentSelection,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                selectionWork?.cancel()
                onSelectionChange("", nil, pageIndex.wrappedValue, nil)
                return
            }
            selection.color = WeiBeiNativePalette.selectionFill(for: appearanceMode)
            let selectionPageIndex = PDFReaderOpenSafety.pageIndex(for: selection, in: view)
                ?? pageIndex.wrappedValue
            reportSelectionAfterDragSettles(
                text: text,
                anchor: PDFReaderOpenSafety.selectionAnchor(
                    for: selection,
                    in: view,
                    fallbackLocalPoint: lastPointerInView
                ),
                pageIndex: selectionPageIndex,
                documentAnchor: view.document.map { Self.lineAnchor(for: selection, in: $0, pageIndex: selectionPageIndex) }
            )
        }

        func updateTranslation(
            in view: PDFView,
            onPage: ((ReaderPDFTranslationPage) -> Void)?
        ) {
            let wasEnabled = onTranslationPageChange != nil
            onTranslationPageChange = onPage
            guard onPage != nil else {
                lastTranslationPage = nil
                return
            }
            if !wasEnabled {
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view else { return }
                    self.reportTranslationPage(in: view)
                }
            }
        }

        private func reportTranslationPage(in view: PDFView) {
            guard let onTranslationPageChange, let document = view.document, !document.isLocked,
                  let page = view.currentPage else { return }
            let index = document.index(for: page)
            guard index != NSNotFound, index != lastTranslationPage,
                  pendingOCR[index] == nil || nativeTextPageIndexes.contains(index) else { return }
            let result = ReaderPDFTranslationPage(page: page, index: index, ocr: ocrPagesByPageIndex[index])
            // An initial text-layer check can still be running when PDFKit lays out page one.
            if !result.translatableParagraphs.isEmpty || ocrPagesByPageIndex[index] != nil || nativeTextPageIndexes.contains(index) {
                lastTranslationPage = index
            }
            onTranslationPageChange(result)
        }

        /// 把 PDFSelection 收敛成行矩形锚(页面坐标),供问/记线程与原文标记使用。
        static func lineAnchor(for selection: PDFSelection, in document: PDFDocument, pageIndex: Int) -> PDFSelectionAnchor {
            var pages: [Int: [SelectionRect]] = [:]
            for line in selection.selectionsByLine() {
                for page in line.pages {
                    let index = document.index(for: page)
                    let rect = line.bounds(for: page)
                    guard index != NSNotFound, !rect.isEmpty else { continue }
                    pages[index, default: []].append(SelectionRect(rect))
                }
            }
            let first = pages.removeValue(forKey: pageIndex) ?? []
            return PDFSelectionAnchor(pageIndex: pageIndex, lineRects: first, additionalPageRects: pages.isEmpty ? nil : pages)
        }

        private func reportSelectionAfterDragSettles(
            text: String,
            anchor: SelectionPopoverAnchor?,
            pageIndex: Int,
            documentAnchor: PDFSelectionAnchor?
        ) {
            selectionWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.observedView?.isHidden == false else { return }
                self.onSelectionChange(text, anchor, pageIndex, documentAnchor)
            }
            selectionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
        }

        func applySearch(
            _ query: String,
            targetPageIndex: Int?,
            in view: PDFView,
            force: Bool = false,
            navigationRequest: Int? = nil,
            requestedIndex: Int? = nil,
            sessionID: Int? = nil,
            returnRequest: Int? = nil
        ) {
            let query = ReaderSearch.cleaned(query)
            let queryChanged = query != lastSearchQuery || targetPageIndex != lastSearchTargetPageIndex
            let navigated = navigationRequest.map { $0 != lastSearchNavigationRequest } ?? false
            let returned = returnRequest.map { $0 != lastSearchReturnRequest } ?? false
            guard force || queryChanged || navigated || returned else { return }
            if let sessionID, sessionID != lastSearchSessionID {
                lastSearchSessionID = sessionID
                searchOrigin = nil
            }
            if let returnRequest { lastSearchReturnRequest = returnRequest }
            if let navigationRequest { lastSearchNavigationRequest = navigationRequest }
            lastSearchQuery = query
            lastSearchTargetPageIndex = targetPageIndex
            if queryChanged || returned { searchResultIndex = -1 }

            if force || queryChanged {
                searchHits = []
                if !query.isEmpty, let document = view.document {
                    for selection in document.findString(query, withOptions: [.caseInsensitive, .diacriticInsensitive]) {
                        guard let page = selection.pages.first else { continue }
                        let pageIndex = document.index(for: page)
                        guard targetPageIndex == nil || pageIndex == targetPageIndex else { continue }
                        let range = selection.range(at: 0, on: page)
                        let snippet = ReaderSearch.snippet(in: page.string ?? "", around: range)
                        searchHits.append(SearchHit(selection: selection, pageIndex: pageIndex, ocrLineIndex: nil,
                            bounds: selection.bounds(for: page), preview: snippet.text, matchRange: snippet.matchRange))
                    }
                    for ocrPage in ocrPagesByPageIndex.values {
                        guard targetPageIndex == nil || ocrPage.pageIndex == targetPageIndex,
                              let page = document.page(at: ocrPage.pageIndex) else { continue }
                        let geometry = PDFOCRPageGeometry(page: page)
                        for (lineIndex, line) in ocrPage.lines.enumerated() {
                            for match in ReaderSearch.matches(in: line.text, query: query) {
                                let snippet = ReaderSearch.snippet(in: line.text, around: match)
                                let rect = line.boundingBox
                                searchHits.append(SearchHit(selection: nil, pageIndex: ocrPage.pageIndex, ocrLineIndex: lineIndex,
                                    bounds: geometry.pageRect(for: rect),
                                    preview: snippet.text, matchRange: snippet.matchRange))
                            }
                        }
                    }
                    searchHits.sort {
                        if $0.pageIndex != $1.pageIndex { return $0.pageIndex < $1.pageIndex }
                        if $0.bounds.midY != $1.bounds.midY { return $0.bounds.midY > $1.bounds.midY }
                        return $0.bounds.minX < $1.bounds.minX
                    }
                }
            }
            if navigated, let requestedIndex {
                searchResultIndex = min(max(0, requestedIndex), max(0, searchHits.count - 1))
            }
            applySearchHighlights(in: view)
            if query.isEmpty { view.clearSelection() }
            if navigated, searchHits.indices.contains(searchResultIndex) {
                if searchOrigin == nil { searchOrigin = view.currentDestination }
                let hit = searchHits[searchResultIndex]
                if let selection = hit.selection { view.go(to: selection) }
                else if let page = view.document?.page(at: hit.pageIndex) { view.go(to: hit.bounds, on: page) }
            }
            if returned {
                if let searchOrigin {
                    view.go(to: searchOrigin)
                    if let page = searchOrigin.page, let document = view.document {
                        let index = document.index(for: page)
                        if index != NSNotFound { pageIndex.wrappedValue = index }
                    }
                }
                searchOrigin = nil
            }
            let results = searchHits.enumerated().map { entry -> ReaderSearchResult in
                let page = entry.element.pageIndex
                return ReaderSearchResult(id: entry.offset, pageIndex: page, preview: entry.element.preview,
                    location: "第 \(page + 1) 页", matchRange: entry.element.matchRange)
            }
            let index = searchResultIndex
            searchPublication &+= 1
            let publication = searchPublication
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searchPublication == publication else { return }
                self.onSearchResults(query, results, index)
            }
        }

        private func applySearchHighlights(in view: PDFView) {
            let color = WeiBeiNativePalette.selectionFill(for: appearanceMode)
            var selections: [PDFSelection] = []
            var ocrLines: [Int: Set<Int>] = [:]
            for (index, hit) in searchHits.enumerated() {
                if let selection = hit.selection {
                    selection.color = color.withAlphaComponent(index == searchResultIndex ? 0.65 : 0.22)
                    selections.append(selection)
                } else if let lineIndex = hit.ocrLineIndex {
                    ocrLines[hit.pageIndex, default: []].insert(lineIndex)
                }
            }
            view.highlightedSelections = selections.isEmpty ? nil : selections
            setOCRHighlightedLines(ocrLines, in: view)
        }

        /// Accent underlines for selection-ask history (PDF text layer).
        /// Uses per-line thin strips — never the multi-line union bounds (those look like red highlights).
        /// Anchored threads (第二刀起) draw straight from anchor rects; text search stays as fallback.
        func applyAskUnderlines(_ marks: [(id: String, text: String, anchor: SelectionDocumentAnchor?)], in view: PDFView) {
            guard let document = view.document else { return }
            let signature = marks.map { "\($0.id)|\($0.text)|\(String(describing: $0.anchor))" }
            let previous = lastAppliedAskUnderlineMarks.map { "\($0.id)|\($0.text)|\(String(describing: $0.anchor))" }
            guard signature != previous else { return }
            lastAppliedAskUnderlineMarks = marks
            askUnderlineHits = []
            hoveredAskThreadID = nil
            removeSelectionAnnotations(marked: askUnderlineMarker)
            removeSelectionAnnotations(marked: askUnderlineHoverMarker)
            let accent = WeiBeiNativePalette.accent(for: appearanceMode).withAlphaComponent(0.92)
            for mark in marks {
                if let pdf = mark.anchor?.pdf {
                    for (pageIndex, rects) in pdf.rectsByPage {
                        guard let page = document.page(at: pageIndex) else { continue }
                        for lineBounds in rects.map(\.cgRect) {
                            addAskUnderline(page: page, pageIndex: pageIndex, lineBounds: lineBounds, threadID: mark.id, accent: accent)
                        }
                    }
                    continue
                }
                let needle = mark.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard needle.count >= 4 else { continue }
                let matches = document.findString(needle, withOptions: [.caseInsensitive])
                guard matches.count == 1 else { continue }
                for selection in matches {
                    for line in selection.selectionsByLine() {
                        for page in line.pages {
                            let lineBounds = line.bounds(for: page)
                            let pageIndex = document.index(for: page)
                            addAskUnderline(page: page, pageIndex: pageIndex, lineBounds: lineBounds, threadID: mark.id, accent: accent)
                        }
                    }
                }
            }
        }

        private func addAskUnderline(
            page: PDFPage,
            pageIndex: Int,
            lineBounds: CGRect,
            threadID: String,
            accent: WeiBeiPlatformColor
        ) {
            guard lineBounds.width > 2, lineBounds.height > 0.5, pageIndex != NSNotFound else { return }
            var underlineBounds = lineBounds
            let thickness = min(2.0, max(1.15, lineBounds.height * 0.1))
            underlineBounds.origin.y = lineBounds.minY
            underlineBounds.size.height = thickness
            let annotation = PDFAnnotation(bounds: underlineBounds, forType: .underline, withProperties: nil)
            annotation.color = accent
            addSelectionAnnotation(annotation, to: page, marker: askUnderlineMarker)
            if !threadID.isEmpty {
                askUnderlineHits.append((
                    threadID: threadID,
                    pageIndex: pageIndex,
                    hitBounds: lineBounds.insetBy(dx: -2, dy: -2)
                ))
            }
        }

        func handleAskUnderlineHover(at viewPoint: CGPoint, in view: PDFView) {
            let threadID = askThreadID(at: viewPoint, in: view)
            guard threadID != hoveredAskThreadID else { return }
            hoveredAskThreadID = threadID
            applyAskUnderlineHoverHighlight(in: view)
            if threadID != nil {
#if targetEnvironment(macCatalyst)
                CatalystDesktopWindow.shared.setCursor("pointingHand")
#else
                NSCursor.pointingHand.set()
#endif
            } else {
#if targetEnvironment(macCatalyst)
                CatalystDesktopWindow.shared.setCursor("iBeam")
#else
                NSCursor.iBeam.set()
#endif
            }
        }

        @discardableResult
        func handleAskUnderlineClick(at viewPoint: CGPoint, in view: PDFView) -> Bool {
            guard let hit = askUnderlineHit(at: viewPoint, in: view) else { return false }
            // Anchor at the mark's visual center-bottom so the expanded panel docks beside it.
            guard let document = view.document,
                  let page = document.page(at: hit.pageIndex) else {
                onAskUnderlineActivate(hit.threadID, SelectionAnchorContentPoint.fromLocalPoint(viewPoint, in: view))
                return true
            }
            let localRect = view.convert(hit.hitBounds, from: page)
            let localPoint = CGPoint(x: localRect.midX, y: localRect.minY)
            let anchor = SelectionAnchorContentPoint.fromLocalPoint(localPoint, in: view)
            onAskUnderlineActivate(hit.threadID, anchor)
            return true
        }

        private func askUnderlineHit(at viewPoint: CGPoint, in view: PDFView) -> (threadID: String, pageIndex: Int, hitBounds: CGRect)? {
            guard let document = view.document,
                  let page = view.page(for: viewPoint, nearest: true) else { return nil }
            let pageIndex = document.index(for: page)
            guard pageIndex != NSNotFound else { return nil }
            let pagePoint = view.convert(viewPoint, to: page)
            return askUnderlineHits.first(where: {
                $0.pageIndex == pageIndex && $0.hitBounds.contains(pagePoint)
            })
        }

        private func askThreadID(at viewPoint: CGPoint, in view: PDFView) -> String? {
            askUnderlineHit(at: viewPoint, in: view)?.threadID
        }

        private func applyAskUnderlineHoverHighlight(in view: PDFView) {
            guard let document = view.document else { return }
            removeSelectionAnnotations(marked: askUnderlineHoverMarker)
            guard let threadID = hoveredAskThreadID else { return }
            let fill = WeiBeiNativePalette.accent(for: appearanceMode).withAlphaComponent(0.12)
            for hit in askUnderlineHits where hit.threadID == threadID {
                guard let page = document.page(at: hit.pageIndex) else { continue }
                let annotation = PDFAnnotation(bounds: hit.hitBounds, forType: .highlight, withProperties: nil)
                annotation.color = fill
                addSelectionAnnotation(annotation, to: page, marker: askUnderlineHoverMarker)
            }
        }

        private func setOCRHighlightedLines(_ highlightedLines: [Int: Set<Int>], in view: PDFView) {
            guard ocrHighlightedLinesByPageIndex != highlightedLines else { return }
            ocrHighlightedLinesByPageIndex = highlightedLines
            guard let document = view.document else { return }
            for (page, host) in visibleOCROverlays {
                host.content?.setHighlights(highlightedLines[document.index(for: page)] ?? [],
                                            tint: WeiBeiNativePalette.selectionFill(for: appearanceMode))
            }
        }

        deinit {
            suspend()
        }
    }
}

#if !targetEnvironment(macCatalyst)
final class ReaderPDFView: PDFView {
    var ocrTextHit: ((CGPoint) -> NSView?)?
    var reportCurrentSelection: (() -> Void)?
    var onUserScroll: (() -> Void)?
    var handleAskUnderlineHover: ((CGPoint) -> Void)?
    var handleAskUnderlineClick: ((CGPoint) -> Bool)?
    /// X8: plain click inside the document (not on an ask-underline) — clears the
    /// source-reference jump highlight, mirroring the Catalyst tap path.
    var handleTapInDocument: (() -> Void)?
    private var adaptsDocumentColors = true
    private var documentAppearanceMode: WeiBeiAppearanceMode = .paper
    private var trackingArea: NSTrackingArea?

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? { nil }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }

    func configureDocumentColorAdaptation(enabled: Bool, appearanceMode: WeiBeiAppearanceMode) {
        guard adaptsDocumentColors != enabled || documentAppearanceMode != appearanceMode else { return }
        adaptsDocumentColors = enabled
        documentAppearanceMode = appearanceMode
        invalidatePageRendering()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        guard adaptsDocumentColors else {
            super.draw(page, to: context)
            return
        }

        context.saveGState()
        context.setFillColor(adaptedPaperColor.cgColor)
        context.fill(page.bounds(for: displayBox))
        context.setBlendMode(.multiply)
        page.draw(with: displayBox, to: context)
        context.restoreGState()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !isHidden, bounds.contains(local), let hit = ocrTextHit?(local) { return hit }
        return super.hitTest(point)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        handleAskUnderlineHover?(point)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            onUserScroll?()
        }
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if handleAskUnderlineClick?(point) == true {
            return
        }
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

    private var adaptedPaperColor: NSColor {
        // Per-theme PDF color mask (multiply wash under page pixels).
        WeiBeiNativePalette.documentMaskFill(for: documentAppearanceMode)
    }

    private func invalidatePageRendering() {
        layoutDocumentView()
        Self.markNeedsDisplay(self)
        if let documentView {
            Self.markNeedsDisplay(documentView)
        }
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
        guard let host = overlayView as? ReaderPDFOCRPageHost, let document = view.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        visibleOCROverlays[page] = host
        if let text = ocrPagesByPageIndex[index] {
            installOCR(text, for: page, in: host)
        } else {
            requestOCR(for: index, in: view, visible: true)
        }
    }

    func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: ReaderOverlayView, for page: PDFPage) {
        guard visibleOCROverlays[page] === overlayView else { return }
        visibleOCROverlays.removeValue(forKey: page)
        if let index = view.document?.index(for: page), let pending = pendingOCR[index],
           pending.queuePriority == .high, !pending.isExecuting {
            pending.cancel()
            pendingOCR.removeValue(forKey: index)
        }
    }

    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> ReaderOverlayView? {
        ReaderPDFOCRPageHost(page: page, pdfView: view)
    }

    private func installOCR(_ ocrPage: PDFOCRPage, for page: PDFPage, in host: ReaderPDFOCRPageHost) {
        guard !ocrPage.lines.isEmpty, host.content == nil else { return }
        let index = ocrPage.pageIndex
        let geometry = PDFOCRPageGeometry(page: page)
        host.install(PDFOCRPageOverlayView(
            page: ocrPage,
            highlightedLineIndexes: ocrHighlightedLinesByPageIndex[index] ?? [],
            appearanceMode: appearanceMode
        ) { [weak self] text, anchor, normalizedRect in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard self.selectionReportGate.shouldPublish(text: text, now: now) else { return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.selectionWork?.cancel()
                self.onSelectionChange("", nil, index, nil)
                return
            }
            if self.observedView?.currentSelection != nil {
                self.observedView?.clearSelection()
            }
            let documentAnchor = normalizedRect.map {
                PDFSelectionAnchor(pageIndex: index, lineRects: [SelectionRect(geometry.pageRect(for: $0))])
            }
            self.reportSelectionAfterDragSettles(text: text, anchor: anchor, pageIndex: index, documentAnchor: documentAnchor)
        })
    }
}

#if !targetEnvironment(macCatalyst)
final class PDFOCRPageOverlayView: NSView {
    private let page: PDFOCRPage
    private var highlightedLineIndexes: Set<Int>
    private let appearanceMode: WeiBeiAppearanceMode
    private let onSelectionChange: (String, SelectionPopoverAnchor?, CGRect?) -> Void
    private var lineViews: [PDFOCRLineTextView] = []

    init(page: PDFOCRPage, highlightedLineIndexes: Set<Int>, appearanceMode: WeiBeiAppearanceMode, onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
        self.page = page
        self.highlightedLineIndexes = highlightedLineIndexes
        self.appearanceMode = appearanceMode
        self.onSelectionChange = onSelectionChange
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        installLineViews()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { false }

    override func layout() {
        super.layout()
        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        for lineView in lineViews {
            let box = lineView.normalizedBoundingBox
            let frame = CGRect(
                x: box.minX * width,
                y: box.minY * height,
                width: box.width * width,
                height: box.height * height
            )
            lineView.frame = frame
            lineView.bounds = CGRect(origin: .zero, size: lineView.textSize)
        }
    }

    private func installLineViews() {
        lineViews = page.lines.enumerated().map { lineIndex, line in
            let view = PDFOCRLineTextView(
                text: line.text,
                normalizedBoundingBox: line.boundingBox,
                isSearchHighlighted: highlightedLineIndexes.contains(lineIndex),
                appearanceMode: appearanceMode,
                onSelectionChange: onSelectionChange
            )
            addSubview(view)
            return view
        }
    }

    func applySelectionTint(_ tint: NSColor) {
        for view in lineViews { view.applySelectionTint(tint) }
    }

    func setHighlights(_ indexes: Set<Int>, tint: NSColor) {
        highlightedLineIndexes = indexes
        for (index, view) in lineViews.enumerated() { view.drawsBackground = indexes.contains(index) }
        applySelectionTint(tint)
    }

    func textHit(at point: CGPoint) -> NSView? {
        lineViews.first { $0.frame.contains(point) }
    }

    var hasActiveSelection: Bool {
        lineViews.contains { window?.firstResponder === $0 && $0.selectedRange().length > 0 }
    }
}

private final class PDFOCRLineTextView: ReaderSelectableTextView, NSTextViewDelegate {
    let normalizedBoundingBox: CGRect
    let textSize: CGSize
    private let backingStorage = NSTextStorage()
    private let selectionCallback: (String, SelectionPopoverAnchor?, CGRect?) -> Void

    init(
        text: String,
        normalizedBoundingBox: CGRect,
        isSearchHighlighted: Bool,
        appearanceMode: WeiBeiAppearanceMode,
        onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void
    ) {
        self.normalizedBoundingBox = normalizedBoundingBox
        self.selectionCallback = onSelectionChange
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let size = (text as NSString).size(withAttributes: [.font: font])
        textSize = CGSize(width: ceil(size.width) + 1, height: ceil(size.height))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: textSize)
        backingStorage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: CGRect(origin: .zero, size: textSize), textContainer: container)
        string = text
        self.font = font
        isEditable = false
        isSelectable = true
        drawsBackground = isSearchHighlighted
        wantsLayer = true
        layer?.cornerRadius = 2
        layer?.masksToBounds = true
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.size = textSize
        textContainer?.lineBreakMode = .byClipping
        textColor = .clear
        applySelectionTint(WeiBeiNativePalette.selectionFill(for: appearanceMode))
        delegate = self
    }

    func applySelectionTint(_ tint: NSColor) {
        backgroundColor = drawsBackground ? tint.withAlphaComponent(0.28) : .clear
        insertionPointColor = tint
        selectedTextAttributes = [
            .foregroundColor: NSColor.clear,
            .backgroundColor: tint
        ]
    }

    required init?(coder: NSCoder) {
        nil
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        let range = selectedRange()
        guard range.length > 0, let textRange = Range(range, in: string) else {
            selectionCallback("", nil, nil)
            return
        }
        var normalizedRect: CGRect?
        if let manager = layoutManager, let container = textContainer, let overlay = superview,
           overlay.bounds.width > 0, overlay.bounds.height > 0 {
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let glyphRect = manager.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            let rect = convert(glyphRect, to: overlay)
            normalizedRect = CGRect(x: rect.minX / overlay.bounds.width, y: rect.minY / overlay.bounds.height,
                                    width: rect.width / overlay.bounds.width, height: rect.height / overlay.bounds.height)
        }
        selectionCallback(String(string[textRange]), Self.anchor(for: range, in: self), normalizedRect)
    }

    private static func anchor(for range: NSRange, in textView: NSTextView) -> SelectionPopoverAnchor? {
        guard let window = textView.window else { return nil }
        let rect = textView.firstRect(forCharacterRange: range, actualRange: nil)
        guard !rect.isEmpty else { return nil }
        let screenPoint = CGPoint(x: rect.midX, y: rect.minY)
        return SelectionAnchorContentPoint.fromScreenPoint(screenPoint, in: window)
    }
}

#endif

final class WebReaderResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "weibeihtml"

    private let lock = NSLock()
    private var scopeID = ""
    private var rootDirectory: URL?
    private var activeRequests: Set<ObjectIdentifier> = []

    func activate(rootDirectory: URL) -> URL? {
        let scopeID = UUID().uuidString.lowercased()
        guard let root = try? CourseProjectPathPolicy.existingDirectory(rootDirectory),
              let baseURL = URL(string: "\(Self.scheme)://\(scopeID)/") else {
            deactivate()
            return nil
        }
        lock.lock()
        self.scopeID = scopeID
        self.rootDirectory = root
        activeRequests.removeAll()
        lock.unlock()
        return baseURL
    }

    func deactivate() {
        lock.lock()
        scopeID = ""
        rootDirectory = nil
        activeRequests.removeAll()
        lock.unlock()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        guard let requestURL = urlSchemeTask.request.url,
              let requestScope = requestURL.host?.lowercased(),
              let root = beginRequest(key, scopeID: requestScope) else {
            urlSchemeTask.didFailWithError(Self.unreadableResourceError)
            return
        }
        guard let fileURL = fileURL(for: requestURL, within: root) else {
            cancelRequest(key)
            urlSchemeTask.didFailWithError(Self.unreadableResourceError)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<(Data, URLResponse), Error>
            do {
                let data = try CourseProjectFileWorker.readBoundedRegularFile(
                    at: fileURL,
                    inside: root,
                    maximumByteCount: StudyItemKind.detect(from: fileURL).isOffice ? OfficeDocumentText.maximumFileBytes : CourseProjectFileWorker.markdownMaximumByteCount
                )
                let response = URLResponse(
                    url: requestURL,
                    mimeType: Self.mimeType(for: fileURL),
                    expectedContentLength: data.count,
                    textEncodingName: Self.textEncodingName(for: fileURL)
                )
                result = .success((data, response))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                guard self?.finishRequest(key, scopeID: requestScope) == true else { return }
                switch result {
                case let .success((data, response)):
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                case let .failure(error):
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        cancelRequest(key)
    }

    private func cancelRequest(_ key: ObjectIdentifier) {
        lock.lock()
        activeRequests.remove(key)
        lock.unlock()
    }

    private func beginRequest(_ key: ObjectIdentifier, scopeID requestScope: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard requestScope == scopeID, let rootDirectory else { return nil }
        activeRequests.insert(key)
        return rootDirectory
    }

    private func finishRequest(_ key: ObjectIdentifier, scopeID requestScope: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard requestScope == scopeID, activeRequests.remove(key) != nil else { return false }
        return true
    }

    private func fileURL(for requestURL: URL, within root: URL) -> URL? {
        let components = requestURL.path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains(where: { $0 == "." || $0 == ".." }) else {
            return nil
        }
        let candidate = components.reduce(root) { url, component in
            url.appendingPathComponent(String(component))
        }
        guard CourseProjectPathPolicy.contains(root, candidate, includingRoot: false) else { return nil }
        return candidate.standardizedFileURL
    }

    private static func mimeType(for url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    private static func textEncodingName(for url: URL) -> String? {
        ["css", "htm", "html", "js", "json", "mjs", "svg", "xml"].contains(url.pathExtension.lowercased())
            ? "utf-8"
            : nil
    }

    private static let unreadableResourceError = NSError(
        domain: "WeiBei.WebReaderResource",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "HTML resource is outside the active document directory."]
    )
}

enum ReaderWebSearch {
    static func restoreOrigin() -> String {
        """
        (() => {
          const origin = window.weiBeiSearchOrigin;
          window.weiBeiSearchOrigin = null;
          if (!origin) return;
          for (const item of origin.scrollers) {
            item.element.scrollTo({left:item.left, top:item.top, behavior:'instant'});
          }
          window.scrollTo({left:origin.x, top:origin.y, behavior:'instant'});
        })();
        """
    }

    static func json(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    static func results(from value: Any?) -> [ReaderSearchResult] {
        guard let rows = value as? [[String: Any]] else { return [] }
        return rows.enumerated().compactMap { index, row in
            guard let preview = row["preview"] as? String,
                  let location = row["location"] as? String,
                  let matchStart = row["matchStart"] as? Int,
                  let matchLength = row["matchLength"] as? Int else { return nil }
            return ReaderSearchResult(id: index, pageIndex: row["pageIndex"] as? Int ?? 0,
                preview: preview, location: location,
                matchRange: NSRange(location: matchStart, length: matchLength))
        }
    }

    static func script(query: String, root: String) -> String {
        #"""
        (() => {
          const query = \#(json(query));
          const officeResults = window.WeiBeiOffice?.searchResults?.(query);
          if (officeResults) return officeResults;
          const root = document.querySelector(\#(json(root))) || document.body;
          CSS.highlights.delete('weibei-search');
          CSS.highlights.delete('weibei-search-current');
          document.getElementById('weibei-search-style')?.remove();
          const style = document.createElement('style');
          style.id = 'weibei-search-style';
          style.textContent = `
            ::highlight(weibei-search) {
              background: color-mix(in srgb, var(--weibei-note-accent, var(--accent)) 24%, transparent);
            }
            ::highlight(weibei-search-current) {
              background: color-mix(in srgb, var(--weibei-note-accent, var(--accent)) 55%, transparent);
            }
          `;
          document.head.append(style);
          const hits = [], rows = [];
          if (!query) { window.weiBeiSearchHits = hits; return rows; }
          const selector = 'p,li,h1,h2,h3,h4,h5,h6,td,th,blockquote,pre,div,section,article';
          const nodes = Array.from(root.querySelectorAll(selector));
          if (!nodes.length) nodes.push(root);
          let blockIndex = 0;
          let heading = '';
          for (const block of nodes) {
            if (block.closest('script,style,nav,button,[hidden],[aria-hidden="true"],[data-weibei-annotation-ui]')) continue;
            if (block.querySelector(selector) || !block.getClientRects().length) continue;
            const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
            const parts = []; let text = '', node;
            while (node = walker.nextNode()) {
              if (!node.textContent || node.parentElement?.closest('script,style,button,[hidden],[aria-hidden="true"]')) continue;
              parts.push({node, start: text.length, end: text.length + node.textContent.length});
              text += node.textContent;
            }
            if (!text.trim()) continue;
            blockIndex++;
            if (/^H[1-6]$/.test(block.tagName) || /heading|标题/i.test(block.className)) {
              heading = text.trim().split(/[：:]/)[0].slice(0, 8);
            }
            const location = block.dataset.weibeiTextLine
              ? '第 ' + block.dataset.weibeiTextLine + ' 行'
              : heading || '段 ' + blockIndex;
            const lower = text.toLocaleLowerCase(), needle = query.toLocaleLowerCase();
            let from = 0, at;
            while ((at = lower.indexOf(needle, from)) !== -1) {
              const first = parts.find(part => part.end > at);
              const last = parts.find(part => part.end >= at + needle.length);
              if (!first || !last) break;
              const range = document.createRange();
              range.setStart(first.node, at - first.start);
              range.setEnd(last.node, at + needle.length - last.start);
              hits.push(range);
              const start = Math.max(0, at - 8), end = Math.min(text.length, at + needle.length + 32);
              const before = text.slice(start, at).replace(/\s+/g, ' ').trimStart();
              const match = text.slice(at, at + needle.length);
              const after = text.slice(at + needle.length, end).replace(/\s+/g, ' ');
              const prefix = (start ? '…' : '') + before;
              rows.push({preview: prefix + match + after + (end < text.length ? '…' : ''),
                matchStart: prefix.length, matchLength: match.length,
                location,
                pageIndex: 0});
              from = at + needle.length;
            }
          }
          window.weiBeiSearchHits = hits;
          if (hits.length) CSS.highlights.set('weibei-search', new Highlight(...hits));
          return rows;
        })();
        """#
    }

    static func activate(_ index: Int, captureOrigin: Bool = false) -> String {
        """
        (() => {
          if (\(captureOrigin ? "true" : "false")) {
            window.weiBeiSearchOrigin = {
              x: window.scrollX, y: window.scrollY,
              scrollers: Array.from(document.querySelectorAll('*'))
                .filter(el => el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1)
                .map(el => ({element: el, left: el.scrollLeft, top: el.scrollTop}))
            };
          }
          if (window.WeiBeiOffice?.isPresentation) { window.WeiBeiOffice.activateSearchResult(\(index)); return; }
          const range = window.weiBeiSearchHits?.[\(index)];
          CSS.highlights.delete('weibei-search-current');
          if (range) { CSS.highlights.set('weibei-search-current', new Highlight(range));
            range.startContainer.parentElement?.scrollIntoView({block:'center',behavior:'instant'}); }
        })();
        """
    }
}

struct WebReaderRepresentable: ReaderRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var html: String?
    var url: URL?
    var contentRevision: UInt64 = 0
    var searchQuery: String
    var searchNavigationRequest = 0
    var searchRequestedIndex = 0
    var searchSessionID = 0
    var searchReturnRequest = 0
    var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
    var appearanceMode: WeiBeiAppearanceMode
    var adaptsDocumentColors: Bool
    /// Glass paper is clear, and WKWebView ignores ancestor opacity.
    var hidesHostedDocument = false
    var contentRailTarget: WebReaderContentRailTarget?
    /// JSON array of `{id,text}` for selection-ask underline marks.
    var selectionAskMarks: String = "[]"
    var onContentRailChange: ([WebReaderContentRailSection]) -> Void
    var onContentRailActiveChange: (WebReaderContentRailActiveChange) -> Void
    var onContentRailTargetUnavailable: (UUID) -> Void = { _ in }
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    var onSelectionAskMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var selectionRemarkMarks: String = "[]"
    var onSelectionRemarkMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    /// X8: plain click in the HTML/Office document, not on an ask or remark mark.
    var onDocumentTap: () -> Void = {}

    var onResourceIssuesChange: ([String]) -> Void = { _ in }
    var onPlainTextPositionChange: (Int) -> Void = { _ in }
    var translationContext: ReaderTranslationContext?
    var onTranslationStatus: (ReaderTranslationStatus) -> Void = { _ in }
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese
    private var htmlLoadID: UUID?
    private let customAccent = WeiBeiThemeRuntime.customAccent

    private static let scriptMessageNames = [
        "htmlResourceIssues",
        "officeReady",
        "officeSourceChanged",
        "plainTextPosition",
        "selection",
        "selectionAskMark",
        "remarkMark",
        "contentRailSections",
        "contentRailActive"
    ]

    init(
        html: String,
        htmlLoadID: UUID? = nil,
        searchQuery: String = "",
        searchNavigationRequest: Int = 0,
        searchRequestedIndex: Int = 0,
        searchSessionID: Int = 0,
        searchReturnRequest: Int = 0,
        onSearchResults: @escaping (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in },
        appearanceMode: WeiBeiAppearanceMode = .paper,
        adaptsDocumentColors: Bool = true,
        hidesHostedDocument: Bool = false,
        contentRailTarget: WebReaderContentRailTarget? = nil,
        selectionAskMarks: String = "[]",
        selectionRemarkMarks: String = "[]",
        onContentRailChange: @escaping ([WebReaderContentRailSection]) -> Void = { _ in },
        onContentRailActiveChange: @escaping (WebReaderContentRailActiveChange) -> Void = { _ in },
        onContentRailTargetUnavailable: @escaping (UUID) -> Void = { _ in },
        onSelectionAskMark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onSelectionRemarkMark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onDocumentTap: @escaping () -> Void = {},
        onPlainTextPositionChange: @escaping (Int) -> Void = { _ in },
        translationContext: ReaderTranslationContext? = nil,
        onTranslationStatus: @escaping (ReaderTranslationStatus) -> Void = { _ in },
        interfaceLanguage: WeiBeiInterfaceLanguage = .chinese,
        onSelectionChange: @escaping (String, SelectionPopoverAnchor?) -> Void
    ) {
        self.html = html
        self.htmlLoadID = htmlLoadID
        self.url = nil
        self.searchQuery = searchQuery
        self.searchNavigationRequest = searchNavigationRequest
        self.searchRequestedIndex = searchRequestedIndex
        self.searchSessionID = searchSessionID
        self.searchReturnRequest = searchReturnRequest
        self.onSearchResults = onSearchResults
        self.appearanceMode = appearanceMode
        self.adaptsDocumentColors = adaptsDocumentColors
        self.hidesHostedDocument = hidesHostedDocument
        self.contentRailTarget = contentRailTarget
        self.selectionAskMarks = selectionAskMarks
        self.selectionRemarkMarks = selectionRemarkMarks
        self.onContentRailChange = onContentRailChange
        self.onContentRailActiveChange = onContentRailActiveChange
        self.onContentRailTargetUnavailable = onContentRailTargetUnavailable
        self.onSelectionAskMark = onSelectionAskMark
        self.onSelectionRemarkMark = onSelectionRemarkMark
        self.onDocumentTap = onDocumentTap
        self.onPlainTextPositionChange = onPlainTextPositionChange
        self.translationContext = translationContext
        self.onTranslationStatus = onTranslationStatus
        self.interfaceLanguage = interfaceLanguage
        self.onSelectionChange = onSelectionChange
    }

    init(
        url: URL,
        contentRevision: UInt64 = 0,
        searchQuery: String = "",
        searchNavigationRequest: Int = 0,
        searchRequestedIndex: Int = 0,
        searchSessionID: Int = 0,
        searchReturnRequest: Int = 0,
        onSearchResults: @escaping (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in },
        appearanceMode: WeiBeiAppearanceMode = .paper,
        adaptsDocumentColors: Bool = false,
        hidesHostedDocument: Bool = false,
        onResourceIssuesChange: @escaping ([String]) -> Void = { _ in },
        contentRailTarget: WebReaderContentRailTarget? = nil,
        selectionAskMarks: String = "[]",
        selectionRemarkMarks: String = "[]",
        onContentRailChange: @escaping ([WebReaderContentRailSection]) -> Void = { _ in },
        onContentRailActiveChange: @escaping (WebReaderContentRailActiveChange) -> Void = { _ in },
        onContentRailTargetUnavailable: @escaping (UUID) -> Void = { _ in },
        onSelectionAskMark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onSelectionRemarkMark: @escaping (String, SelectionPopoverAnchor?) -> Void = { _, _ in },
        onDocumentTap: @escaping () -> Void = {},
        translationContext: ReaderTranslationContext? = nil,
        onTranslationStatus: @escaping (ReaderTranslationStatus) -> Void = { _ in },
        interfaceLanguage: WeiBeiInterfaceLanguage = .chinese,
        onSelectionChange: @escaping (String, SelectionPopoverAnchor?) -> Void
    ) {
        self.html = nil
        self.onResourceIssuesChange = onResourceIssuesChange
        self.url = url
        self.contentRevision = contentRevision
        self.searchQuery = searchQuery
        self.searchNavigationRequest = searchNavigationRequest
        self.searchRequestedIndex = searchRequestedIndex
        self.searchSessionID = searchSessionID
        self.searchReturnRequest = searchReturnRequest
        self.onSearchResults = onSearchResults
        self.appearanceMode = appearanceMode
        self.adaptsDocumentColors = adaptsDocumentColors
        self.hidesHostedDocument = hidesHostedDocument
        self.contentRailTarget = contentRailTarget
        self.selectionAskMarks = selectionAskMarks
        self.selectionRemarkMarks = selectionRemarkMarks
        self.onContentRailChange = onContentRailChange
        self.onContentRailActiveChange = onContentRailActiveChange
        self.onContentRailTargetUnavailable = onContentRailTargetUnavailable
        self.onSelectionAskMark = onSelectionAskMark
        self.onSelectionRemarkMark = onSelectionRemarkMark
        self.onDocumentTap = onDocumentTap
        self.translationContext = translationContext
        self.onTranslationStatus = onTranslationStatus
        self.interfaceLanguage = interfaceLanguage
        self.onSelectionChange = onSelectionChange
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            appearanceMode: appearanceMode,
            adaptsDocumentColors: adaptsDocumentColors,
            interfaceLanguage: interfaceLanguage,
            contentRailTarget: contentRailTarget,
            onContentRailChange: onContentRailChange,
            onContentRailActiveChange: onContentRailActiveChange,
            onContentRailTargetUnavailable: onContentRailTargetUnavailable,
            onSelectionChange: onSelectionChange,
            onSelectionAskMark: onSelectionAskMark
        )
    }

#if targetEnvironment(macCatalyst)
    func makeUIView(context: Context) -> WKWebView { makeReaderView(context: context) }
    func updateUIView(_ view: WKWebView, context: Context) { updateReaderView(view, context: context) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantleReaderView(view, coordinator: coordinator) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WKWebView, context: Context) -> CGSize? {
        ReaderPlatformViewSizing.proposedReaderSize(proposal, fallback: uiView.bounds.size)
    }
#else
    func makeNSView(context: Context) -> WKWebView { makeReaderView(context: context) }
    func updateNSView(_ view: WKWebView, context: Context) { updateReaderView(view, context: context) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantleReaderView(view, coordinator: coordinator) }
#endif

    private func makeReaderView(context: Context) -> WKWebView {
        let configuration = WeiBeiWebViewConfiguration.make(surface: .reader)
        let controller = WKUserContentController()
        for name in Self.scriptMessageNames {
            controller.add(context.coordinator, name: name)
        }
        controller.addUserScript(WKUserScript(
            source: ReaderMarpControls.styleScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: Self.selectionRuntimeScript + Self.selectionScript + Self.readerRemarkMarksScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        ))
        controller.addUserScript(WKUserScript(
            source: Self.readerStyleScript(for: appearanceMode, adaptsDocumentColors: adaptsDocumentColors),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: Self.contentRailScript(language: interfaceLanguage),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: ReaderMarpControls.script(isEnglish: interfaceLanguage == .english),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: """
            (() => {
              const meta = document.querySelector('meta[name="weibei-import-missing-resources"]');
              let missing = [];
              try { missing = JSON.parse(meta?.content || "[]"); } catch (_) {}
              const loadToken = document.querySelector('meta[name="weibei-reader-load-token"]')?.content
                || document.body?.dataset.weibeiReaderLoadToken || "";
              window.webkit.messageHandlers.htmlResourceIssues.postMessage({ missing, loadToken });
            })();
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        configuration.userContentController = controller
        WeiBeiWebViewConfiguration.installConsoleErrorBridge(on: controller, surface: .reader)
        configuration.setURLSchemeHandler(
            context.coordinator.htmlResourceSchemeHandler,
            forURLScheme: WebReaderResourceSchemeHandler.scheme
        )

        let view = WKWebView(frame: .zero, configuration: configuration)
#if targetEnvironment(macCatalyst)
        view.isOpaque = false
        view.backgroundColor = .clear
        configurePaneTopScrollEdges(in: view)
#else
        view.setValue(false, forKey: "drawsBackground")
#endif
        context.coordinator.webView = view
        view.navigationDelegate = context.coordinator
        return view
    }

    /// Accept the SwiftUI proposal instead of measuring WKWebView via Auto Layout.
    /// Hang report 2026-08-01: systemLayoutSizeFittingSize on the HTML reader blocked
    /// the main thread for ~30s after global chat published WorkspaceStore updates.
#if !targetEnvironment(macCatalyst)
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: WKWebView,
        context: Context
    ) -> CGSize? {
        ReaderPlatformViewSizing.proposedReaderSize(proposal, fallback: nsView.bounds.size)
    }

#endif

    private func updateReaderView(_ view: WKWebView, context: Context) {
        context.coordinator.updateReduceMotion(reduceMotion, in: view)
        view.isHidden = hidesHostedDocument
        context.coordinator.translationContext = hidesHostedDocument ? nil : translationContext
        context.coordinator.onTranslationStatus = onTranslationStatus
        context.coordinator.searchQuery = searchQuery
        context.coordinator.searchNavigationRequest = searchNavigationRequest
        context.coordinator.searchRequestedIndex = searchRequestedIndex
        context.coordinator.searchSessionID = searchSessionID
        context.coordinator.searchReturnRequest = searchReturnRequest
        context.coordinator.onSearchResults = onSearchResults
        context.coordinator.onResourceIssuesChange = onResourceIssuesChange
#if targetEnvironment(macCatalyst)
        view.isOpaque = !adaptsDocumentColors
        view.backgroundColor = adaptsDocumentColors ? .clear : .white
#else
        view.setValue(!adaptsDocumentColors, forKey: "drawsBackground")
#endif
        context.coordinator.onContentRailChange = onContentRailChange
        context.coordinator.onContentRailActiveChange = onContentRailActiveChange
        context.coordinator.onContentRailTargetUnavailable = onContentRailTargetUnavailable
        context.coordinator.onSelectionAskMark = onSelectionAskMark
        context.coordinator.onSelectionRemarkMark = onSelectionRemarkMark
        context.coordinator.onDocumentTap = onDocumentTap
        context.coordinator.onPlainTextPositionChange = onPlainTextPositionChange
        context.coordinator.contentRailTarget = contentRailTarget
        context.coordinator.selectionAskMarks = selectionAskMarks
        context.coordinator.selectionRemarkMarks = selectionRemarkMarks
        context.coordinator.updateInterfaceLanguage(interfaceLanguage, in: view)
        if context.coordinator.appearanceMode != appearanceMode
            || context.coordinator.customAccent != customAccent
            || context.coordinator.adaptsDocumentColors != adaptsDocumentColors {
            context.coordinator.appearanceMode = appearanceMode
            context.coordinator.customAccent = customAccent
            context.coordinator.adaptsDocumentColors = adaptsDocumentColors
            view.evaluateJavaScript(Self.readerStyleScript(for: appearanceMode, adaptsDocumentColors: adaptsDocumentColors))
        }
        if let url {
            let office = StudyItemKind.detect(from: url).isOffice
            context.coordinator.snapshotsImportedHTML = !office
            let signature = "file:\(url.path):\(contentRevision)"
            if context.coordinator.loadedSignature != signature {
                context.coordinator.stopTranslationForLoad(in: view)
                context.coordinator.loadedSignature = signature
                context.coordinator.lastAppliedSelectionAskMarks = ""
                if office { context.coordinator.loadOffice(at: url, revision: contentRevision, language: interfaceLanguage, into: view) }
                else { context.coordinator.loadUTF8HTML(at: url, signature: signature, into: view) }
            } else {
                context.coordinator.scheduleSearchAndMarksApply(in: view)
            }
        } else if let html {
            context.coordinator.snapshotsImportedHTML = false
            let signature = htmlLoadID.map { "html:\($0.uuidString)" } ?? "html:\(html.hashValue)"
            if context.coordinator.loadedSignature != signature {
                context.coordinator.stopTranslationForLoad(in: view)
                view.stopLoading()
                context.coordinator.cancelHTMLLoad()
                context.coordinator.loadedSignature = signature
                context.coordinator.lastAppliedSelectionAskMarks = ""
                view.loadHTMLString(context.coordinator.taggedHTML(html), baseURL: nil)
            } else {
                context.coordinator.scheduleSearchAndMarksApply(in: view)
            }
        }
        context.coordinator.applyContentRailTarget(in: view)
        context.coordinator.updateTranslation(in: view)
    }

    private static func dismantleReaderView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.cancelHTMLLoad()
        coordinator.stopTranslationForLoad(in: view)
        unbindScriptMessages(in: view)
        view.navigationDelegate = nil
    }

    private static func unbindScriptMessages(in view: WKWebView) {
        let controller = view.configuration.userContentController
        for name in scriptMessageNames {
            controller.removeScriptMessageHandler(forName: name)
        }
    }

    private static let motionRuntimeScript: String = {
        guard let url = WeiBeiResources.bundle.url(forResource: "motion", withExtension: "js", subdirectory: "Editor"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return source + "\n"
    }()

    static let selectionRuntimeScript: String = {
        guard let url = WeiBeiResources.selectionRuntimeURL,
              let script = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("The bundled selection runtime is missing")
        }
        return script
    }()

    static let selectionScript = """
    (() => {
      let selectionReportTimer = 0;
      let selectionEndTimer = 0;
      let lastPayload = { text: "", x: null, y: null };
      // Scroll must not stream selection → WorkspaceStore. Sample 2026-08-01:
      // selectionchange during HTML scroll published selectionAnchor and froze
      // the agent pane in SelectionOverlay / LazyVStack remasure.
      let scrollQuietUntil = 0;
      let scrollQuietTimer = 0;
      const readerLoadToken = () => document.querySelector('meta[name="weibei-reader-load-token"]')?.content
        || document.body?.dataset.weibeiReaderLoadToken || "";

      function markScrollQuiet() {
        scrollQuietUntil = Date.now() + 220;
        window.clearTimeout(scrollQuietTimer);
        scrollQuietTimer = window.setTimeout(() => {
          scrollQuietUntil = 0;
        }, 240);
      }

      function reportSelection() {
        window.clearTimeout(selectionReportTimer);
        // Selection is application state; background readers may suspend animation frames.
        selectionReportTimer = window.setTimeout(() => {
          if (window.weiBeiSuppressSelectionReport) return;
          if (Date.now() < scrollQuietUntil) return;
          const selection = window.getSelection();
          const text = selection ? selection.toString().trim() : "";
          const rect = WeiBeiSelection.selectionEndpointRect(selection);
          const payload = {
            text,
            x: rect?.x ?? null,
            y: rect?.y ?? null,
            height: rect?.height ?? null,
            scrollX: window.scrollX,
            scrollY: window.scrollY,
            prefersAbove: rect?.prefersAbove ?? false,
            anchor: text ? WeiBeiSelection.domSelectionTextAnchor(selection, document.body) : null,
            loadToken: readerLoadToken()
          };
          if (
            payload.text === lastPayload.text &&
            payload.x === lastPayload.x &&
            payload.y === lastPayload.y
          ) {
            return;
          }
          lastPayload = payload;
          window.webkit.messageHandlers.selection.postMessage(payload);
        }, 16);
      }

      function reportFinishedSelection() {
        window.clearTimeout(selectionEndTimer);
        selectionEndTimer = window.setTimeout(reportSelection, Math.max(0, scrollQuietUntil - Date.now()) + 1);
      }

      document.addEventListener("selectionchange", reportSelection);
      document.addEventListener("pointerdown", (event) => {
        if (window.weiBeiSuppressSelectionReport) return;
        window.clearTimeout(selectionReportTimer);
        window.clearTimeout(selectionEndTimer);
        const target = event.target;
        const onMark = target instanceof Element && target.closest(".weibei-selection-ask-mark, .weibei-remark-mark");
        lastPayload = { text: "", x: null, y: null, clearSourceHighlight: !onMark, loadToken: readerLoadToken() };
        window.webkit.messageHandlers.selection.postMessage(lastPayload);
      }, true);
      document.addEventListener("pointerup", reportFinishedSelection);
      document.addEventListener("mouseup", reportFinishedSelection);
      document.addEventListener("keyup", reportFinishedSelection);
      document.addEventListener("touchend", reportFinishedSelection);
      window.addEventListener("wheel", markScrollQuiet, { passive: true });
      window.addEventListener("scroll", markScrollQuiet, { passive: true });
      window.addEventListener("touchmove", markScrollQuiet, { passive: true });

      // Underline spans for selection-ask history; click reopens floating Q&A.
      window.WeiBeiSelectionAskMarks = {
        apply: function(marks) {
          try {
            WeiBeiSelection.applyDOMSelectionMarks(document.body, marks, "weibei-selection-ask-mark", "data-thread-id");
            document.querySelectorAll(".weibei-selection-ask-mark").forEach((el) => {
              el.onclick = function(ev) {
                if (window.getSelection()?.toString().trim()) return;
                ev.preventDefault();
                ev.stopPropagation();
                const threadId = el.dataset.threadId || "";
                if (window.webkit?.messageHandlers?.selectionAskMark) {
                  window.webkit.messageHandlers.selectionAskMark.postMessage({
                    threadId,
                    loadToken: readerLoadToken(),
                    rect: { x: el.getBoundingClientRect().right, y: el.getBoundingClientRect().top + el.getBoundingClientRect().height / 2 }
                  });
                }
              };
            });
          } catch (e) {}
        }
      };
    })();
    """

    static func contentRailScript(language: WeiBeiInterfaceLanguage) -> String {
        motionRuntimeScript + """
    (() => {
      if (document.body?.hasAttribute('data-weibei-plain-text')) return;
      if (window.WeiBeiContentRail?.installed) {
        window.WeiBeiContentRail.scan();
        return;
      }

      const state = {
        english: \(language == .english ? "true" : "false"),
        items: [],
        activeItems: [],
        activeID: "",
        activeFrame: 0,
        scanTimer: 0,
        pendingScanReason: "initial",
        userScrollUntil: 0
      };
      const clean = (value) => String(value || "").replace(/\\s+/g, " ").trim();
      const clipped = (value, limit) => clean(value).slice(0, limit);
      const visible = (element) => {
        if (!(element instanceof Element)) return false;
        if (element.closest("nav, footer, [aria-hidden='true']")) return false;
        const style = getComputedStyle(element);
        const rect = element.getBoundingClientRect();
        return style.display !== "none" && style.visibility !== "hidden" && rect.width > 1 && rect.height > 1;
      };
      const absoluteTop = (element) => window.scrollY + element.getBoundingClientRect().top;
      const maximumScroll = () => Math.max(
        1,
        (document.scrollingElement?.scrollHeight || document.documentElement.scrollHeight || document.body.scrollHeight || 1)
          - window.innerHeight
      );
      const normalizedPosition = (element) => Math.max(0, Math.min(1, absoluteTop(element) / maximumScroll()));
      const metadata = (index, count, fallback) => fallback
        ? `HTML · ${state.english ? "Content section" : "内容段"} ${index + 1} / ${count}`
        : `HTML · ${index + 1} / ${count}`;

      const excerptAfterHeading = (heading) => {
        let cursor = heading.nextElementSibling;
        while (cursor) {
          if (/^H[1-4]$/.test(cursor.tagName) || cursor.getAttribute("role") === "heading") break;
          const candidate = cursor.matches("p, li, blockquote, figcaption, pre")
            ? cursor
            : cursor.querySelector("p, li, blockquote, figcaption, pre");
          const text = clipped(candidate?.textContent, 180);
          if (text) return text;
          cursor = cursor.nextElementSibling;
        }
        return "";
      };

      const sectionFingerprintBody = (heading, nextHeading) => {
        try {
          const range = document.createRange();
          range.setStartAfter(heading);
          if (nextHeading) {
            range.setEndBefore(nextHeading);
          } else if (document.body?.lastChild) {
            range.setEndAfter(document.body.lastChild);
          } else {
            return "";
          }
          const fragment = range.cloneContents();
          fragment.querySelectorAll?.("script, style, noscript, template").forEach((element) => element.remove());
          return clean(fragment.textContent);
        } catch (_) {
          return excerptAfterHeading(heading);
        }
      };

      const sectionLocationID = (title, body) => {
        const normalized = `${title}|${body}`
          .toLowerCase()
          .match(/[\\p{L}\\p{N}]/gu)?.join("").slice(0, 500) || "";
        const bytes = new TextEncoder().encode(normalized);
        let hash = 0x811c9dc5;
        bytes.forEach((byte) => {
          hash ^= byte;
          hash = Math.imul(hash, 0x01000193) >>> 0;
        });
        return `html-section-${hash.toString(16).padStart(8, "0")}`;
      };

      const headingSections = () => {
        const headings = Array.from(document.querySelectorAll("h1, h2, h3, h4"));
        const locationIDCounts = new Map();
        return headings
        .map((element, index) => {
          const title = clean(element.textContent);
          const baseID = sectionLocationID(title, sectionFingerprintBody(element, headings[index + 1]));
          const count = (locationIDCounts.get(baseID) || 0) + 1;
          locationIDCounts.set(baseID, count);
          const id = count === 1 ? baseID : `${baseID}-dup-${count}`;
          element.dataset.weibeiContentRailID = id;
          return { element, index, id };
        })
        .filter(({ element }) => visible(element) && clean(element.textContent))
        .map(({ element, index, id }) => {
          const explicitLevel = Number(element.getAttribute("aria-level"));
          const tagLevel = /^H[1-4]$/.test(element.tagName) ? Number(element.tagName.slice(1)) : 2;
          const level = Math.max(1, Math.min(4, Number.isFinite(explicitLevel) && explicitLevel > 0 ? explicitLevel : tagLevel));
          return {
            id,
            element,
            level,
            title: clipped(element.textContent, 72),
            excerpt: excerptAfterHeading(element),
            top: absoluteTop(element),
            position: normalizedPosition(element),
            fallback: false
          };
        });
      };

      const fallbackSections = () => {
        const root = document.querySelector("main, article") || document.body;
        const selector = "p, li, figcaption, pre";
        const locationCounts = new Map();
        const allBlocks = Array.from(document.querySelectorAll(selector))
          .filter((element) => !element.querySelector(selector))
          .filter((element) => clean(element.textContent).length > 0)
          .map((element) => {
            const text = clean(element.textContent);
            const baseID = sectionLocationID("", text).replace("html-section-", "html-block-");
            const count = (locationCounts.get(baseID) || 0) + 1;
            locationCounts.set(baseID, count);
            const id = count === 1 ? baseID : `${baseID}-dup-${count}`;
            element.dataset.weibeiContentRailID = id;
            return { element, text, id };
          });
        const blocks = allBlocks
          .filter(({ element }) => root?.contains(element) && visible(element))
          .sort((left, right) => absoluteTop(left.element) - absoluteTop(right.element));
        if (blocks.length === 0) return [];
        const activeItems = blocks.map(({ element, text, id }) => ({
          id,
          element,
          level: 4,
          title: clipped(text, 48),
          excerpt: clipped(text, 180),
          top: absoluteTop(element),
          position: normalizedPosition(element),
          fallback: true
        }));
        state.activeItems = activeItems;
        const desiredCount = Math.max(1, Math.min(24, Math.ceil(maximumScroll() / Math.max(window.innerHeight * 1.35, 640)) + 1));
        const selected = [];
        for (let index = 0; index < desiredCount; index += 1) {
          const blockIndex = desiredCount === 1
            ? 0
            : Math.round((index / (desiredCount - 1)) * (blocks.length - 1));
          const item = activeItems[blockIndex];
          if (!item || selected.some((entry) => entry.element === item.element)) continue;
          selected.push(item);
        }
        return selected;
      };

      const postSections = () => {
        const count = state.items.length;
        window.webkit?.messageHandlers?.contentRailSections?.postMessage({
          loadToken: document.querySelector('meta[name="weibei-reader-load-token"]')?.content
            || document.body?.dataset.weibeiReaderLoadToken || "",
          sections: state.items.map((item, index) => ({
            id: item.id,
            position: item.position,
            level: item.level,
            title: item.title,
            excerpt: item.excerpt,
            metadata: metadata(index, count, item.fallback)
          }))
        });
      };

      const applyActive = (requestedReason = "unknown") => {
        const now = Date.now();
        const reason = requestedReason === "scroll"
          ? (now <= state.userScrollUntil ? "scroll" : "programmatic")
          : requestedReason;
        const candidates = state.activeItems.length ? state.activeItems : state.items;
        if (candidates.length === 0) {
          if (state.activeID) {
            state.activeID = "";
            window.webkit?.messageHandlers?.contentRailActive?.postMessage({
              id: "", reason,
              loadToken: document.querySelector('meta[name="weibei-reader-load-token"]')?.content
                || document.body?.dataset.weibeiReaderLoadToken || ""
            });
          }
          return;
        }
        const readingLine = window.scrollY + window.innerHeight * 0.32;
        let active = candidates[0];
        for (const item of candidates) {
          if (item.top <= readingLine) active = item;
          else break;
        }
        if (active.id === state.activeID) return;
        state.activeID = active.id;
        window.webkit?.messageHandlers?.contentRailActive?.postMessage({
          id: active.id, title: active.title, reason,
          loadToken: document.querySelector('meta[name="weibei-reader-load-token"]')?.content
            || document.body?.dataset.weibeiReaderLoadToken || ""
        });
      };

      const updateActive = (requestedReason = "unknown") => {
        window.cancelAnimationFrame(state.activeFrame);
        state.activeFrame = window.requestAnimationFrame(() => applyActive(requestedReason));
      };

      const scan = (reason = "unknown") => {
        const headings = headingSections();
        state.activeItems = headings;
        state.items = (headings.length > 0 ? headings : fallbackSections())
          .sort((left, right) => left.top - right.top);
        postSections();
        updateActive(reason);
      };

      const scheduleScan = (reason) => {
        state.pendingScanReason = reason;
        window.clearTimeout(state.scanTimer);
        state.scanTimer = window.setTimeout(() => scan(state.pendingScanReason), 160);
      };

      const scrollTo = (id) => {
        const item = (state.activeItems.length ? state.activeItems : state.items)
          .find((candidate) => candidate.id === id);
        if (!item?.element) return false;
        window.WeiBeiMotion.scrollIntoView(item.element, {
          block: "start",
          inline: "nearest",
          viewportOffsetY: -44,
          duration: \(WeiBeiMotionTokens.durationMdExit * 1000),
          easing: "\(WeiBeiMotionTokens.easeInOut.cssTiming)",
          onFinish: () => {
            state.activeID = id;
            window.webkit?.messageHandlers?.contentRailActive?.postMessage({
              id, reason: "jump",
              loadToken: document.querySelector('meta[name="weibei-reader-load-token"]')?.content
                || document.body?.dataset.weibeiReaderLoadToken || ""
            });
          }
        });
        return true;
      };

      const markUserScrollIntent = () => {
        state.userScrollUntil = Date.now() + 900;
      };

      const markKeyboardScrollIntent = (event) => {
        const keys = ["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "];
        if (keys.includes(event.key)) markUserScrollIntent();
      };

      window.WeiBeiContentRail = {
        installed: true,
        scan: () => scan("initial"),
        setLanguage: (language) => {
          state.english = language === "english";
          postSections();
        },
        scrollTo
      };
      window.addEventListener("wheel", markUserScrollIntent, { passive: true });
      window.addEventListener("touchmove", markUserScrollIntent, { passive: true });
      window.addEventListener("pointerdown", markUserScrollIntent, { passive: true });
      window.addEventListener("keydown", markKeyboardScrollIntent, { passive: true });
      window.addEventListener("scroll", () => updateActive("scroll"), { passive: true });
      window.addEventListener("resize", () => scheduleScan("resize"), { passive: true });
      new MutationObserver(() => scheduleScan("mutation")).observe(document.body || document.documentElement, {
        childList: true,
        characterData: true,
        subtree: true
      });
      if (window.ResizeObserver) {
        new ResizeObserver(() => scheduleScan("resize")).observe(document.body || document.documentElement);
      }
      window.requestAnimationFrame(() => scan("initial"));
    })();
    """
    }

    static func readerStyleScript(for mode: WeiBeiAppearanceMode, adaptsDocumentColors: Bool = true) -> String {
        let tokens = WeiBeiNativePalette.cssHex(for: mode)
        let scheme = mode.isDark ? "dark" : "light"
        // The Office renderer preserves the document's paper even in dark app themes.
        let officeLink = weiBeiCSSColor(WeiBeiNativePalette.accent(for: .paper))
        let maskRGB = WeiBeiNativePalette.documentMaskFill(for: mode).cgColor.components!
            .prefix(3).map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
        let selectionCSS = """
            :root { --weibei-document-mask: rgb(\(maskRGB)); --weibei-note-fill: \(tokens.paperRaised); --weibei-note-ink: \(tokens.ink); --weibei-note-muted: \(tokens.muted); --weibei-note-accent: \(tokens.accent); }
            :where(#office-document) a { color: \(officeLink); }
            ::selection { background: \(tokens.selection); color: \(tokens.ink); }
            .weibei-selection-ask-mark {
              text-decoration-line: underline;
              text-decoration-color: \(tokens.accent);
              text-decoration-thickness: 1.5px;
              text-underline-offset: 3px;
              cursor: pointer;
              background: color-mix(in srgb, \(tokens.accent) 12%, transparent);
              border-radius: 2px;
            }
            .weibei-selection-ask-mark:hover {
              background: color-mix(in srgb, \(tokens.accent) 20%, transparent);
            }
            """

        let adaptiveCSS: String
        if !adaptsDocumentColors {
            adaptiveCSS = ""
        } else if mode.isDark {
            adaptiveCSS = """
            html, body { color-scheme: \(scheme); background-color: transparent !important; }
            body, main, article, section, div, p, li, blockquote, td, th, span { color: \(tokens.ink) !important; background-color: transparent !important; }
            a { color: \(tokens.link) !important; text-decoration-color: color-mix(in srgb, \(tokens.link) 55%, transparent) !important; }
            h1, h2, h3 { color: \(tokens.link) !important; }
            blockquote { border-left-color: color-mix(in srgb, \(tokens.accent) 62%, transparent) !important; background-color: color-mix(in srgb, \(tokens.accent) 10%, transparent) !important; color: \(tokens.ink) !important; }
            code { background-color: rgba(255, 255, 255, .05) !important; color: \(tokens.link) !important; }
            pre { background-color: \(tokens.paperRaised) !important; border-color: color-mix(in srgb, \(tokens.ink) 18%, transparent) !important; color: \(tokens.ink) !important; }
            table { background-color: rgba(255, 255, 255, .02) !important; }
            th { color: \(tokens.link) !important; background-color: color-mix(in srgb, \(tokens.link) 10%, transparent) !important; }
            table, th, td { border-color: color-mix(in srgb, \(tokens.ink) 18%, transparent) !important; }
            """
        } else {
            adaptiveCSS = """
            html, body { color-scheme: \(scheme); background-color: transparent !important; }
            body, main, article, section, div, p, li, blockquote, td, th, span { color: \(tokens.ink) !important; }
            [data-weibei-paper-surface] { background-color: transparent !important; }
            a { color: \(tokens.link) !important; }
            code { background-color: color-mix(in srgb, \(tokens.ink) 6%, transparent) !important; color: \(tokens.muted) !important; }
            pre { background-color: color-mix(in srgb, \(tokens.ink) 5%, transparent) !important; border-color: color-mix(in srgb, \(tokens.ink) 18%, transparent) !important; }
            table, th, td { border-color: color-mix(in srgb, \(tokens.ink) 18%, transparent) !important; }
            """
        }

        let css = selectionCSS + "\n" + adaptiveCSS
        return """
        (() => {
          const css = \(Self.json(css));
          const adaptsDocumentColors = \(adaptsDocumentColors ? "true" : "false");
          const appearance = \(Self.json(mode.webThemeName));
          let style = document.getElementById("weibei-reader-style");
          if (!style) {
            style = document.createElement("style");
            style.id = "weibei-reader-style";
            document.head.appendChild(style);
          }
          document.documentElement.dataset.weibeiTheme = adaptsDocumentColors ? appearance : "original";
          const office = document.getElementById("office-document");
          office?.toggleAttribute("data-weibei-adapts-colors", adaptsDocumentColors);
          style.textContent = office ? \(Self.json(selectionCSS)) : css;

          document.querySelectorAll("[data-weibei-paper-surface]").forEach((element) => {
            element.removeAttribute("data-weibei-paper-surface");
          });
          if (!office && adaptsDocumentColors && appearance === "paper") {
            const candidates = Array.from(document.querySelectorAll(
              "main, article, section, div, aside, header, footer, table, thead, tbody, tr, td, th"
            )).slice(0, 2500);
            candidates.forEach((element) => {
              const values = (getComputedStyle(element).backgroundColor.match(/[\\d.]+/g) || []).map(Number);
              if (values.length < 3) return;
              const rgb = values.slice(0, 3);
              if (Math.max(...rgb) <= 1.01) {
                rgb[0] *= 255;
                rgb[1] *= 255;
                rgb[2] *= 255;
              }
              const alpha = values.length > 3 ? values[3] : 1;
              const minimum = Math.min(...rgb);
              const spread = Math.max(...rgb) - minimum;
              if (alpha > 0.05 && minimum >= 238 && spread <= 18) {
                element.setAttribute("data-weibei-paper-surface", "");
              }
            });
          }
        })();
        """
    }

    private static func json(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("".utf8)
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
        var onDocumentTap: () -> Void = {}
        var onSelectionAskMark: (String, SelectionPopoverAnchor?) -> Void
        var onContentRailChange: ([WebReaderContentRailSection]) -> Void
        var onContentRailActiveChange: (WebReaderContentRailActiveChange) -> Void
        var onContentRailTargetUnavailable: (UUID) -> Void
        var contentRailTarget: WebReaderContentRailTarget?
        var loadedSignature: String?
        private var readerLoadToken = ""
        var searchQuery = ""
        var searchNavigationRequest = 0
        var searchRequestedIndex = 0
        var searchSessionID = 0
        var searchReturnRequest = 0
        var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
        private var lastSearchNavigationRequest = 0
        private var lastSearchSessionID = 0
        private var lastSearchReturnRequest = 0
        private var hasSearchOrigin = false
        private var searchResults: [ReaderSearchResult] = []
        private var searchResultIndex = -1
        var appearanceMode: WeiBeiAppearanceMode = .paper
        var adaptsDocumentColors = true
        var customAccent: WeiBeiAccentColor?
        var interfaceLanguage: WeiBeiInterfaceLanguage
        var selectionAskMarks = "[]"
        var selectionRemarkMarks = "[]"
        var onSelectionRemarkMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
        var onResourceIssuesChange: ([String]) -> Void = { _ in }
        var onPlainTextPositionChange: (Int) -> Void = { _ in }
        var translationContext: ReaderTranslationContext?
        var snapshotsImportedHTML = false
        var onTranslationStatus: (ReaderTranslationStatus) -> Void = { _ in }
        private let translation = ReaderWebTranslation()
        private var translationDocumentReady = false
        var lastAppliedSelectionRemarkMarks = ""
        var htmlReadTask: Task<Data?, Never>?
        var htmlLoadTask: Task<Void, Never>?
        var htmlLoadRequestID: UUID?
        let htmlResourceSchemeHandler = WebReaderResourceSchemeHandler()
        private var lastAppliedSearchQuery = ""
        var lastAppliedSelectionAskMarks = ""
        private var lastAppliedContentRailTargetRequestID: UUID?
        private var searchAndMarksApplyScheduled = false
        weak var webView: WKWebView?

        init(
            appearanceMode: WeiBeiAppearanceMode,
            adaptsDocumentColors: Bool,
            interfaceLanguage: WeiBeiInterfaceLanguage,
            contentRailTarget: WebReaderContentRailTarget?,
            onContentRailChange: @escaping ([WebReaderContentRailSection]) -> Void,
            onContentRailActiveChange: @escaping (WebReaderContentRailActiveChange) -> Void,
            onContentRailTargetUnavailable: @escaping (UUID) -> Void,
            onSelectionChange: @escaping (String, SelectionPopoverAnchor?) -> Void,
            onSelectionAskMark: @escaping (String, SelectionPopoverAnchor?) -> Void
        ) {
            self.appearanceMode = appearanceMode
            self.adaptsDocumentColors = adaptsDocumentColors
            self.interfaceLanguage = interfaceLanguage
            self.contentRailTarget = contentRailTarget
            self.onContentRailChange = onContentRailChange
            self.onContentRailActiveChange = onContentRailActiveChange
            self.onContentRailTargetUnavailable = onContentRailTargetUnavailable
            self.onSelectionChange = onSelectionChange
            self.onSelectionAskMark = onSelectionAskMark
        }

        func updateInterfaceLanguage(_ language: WeiBeiInterfaceLanguage, in view: WKWebView) {
            guard interfaceLanguage != language else { return }
            interfaceLanguage = language
            applyInterfaceLanguage(in: view)
        }

        func stopTranslationForLoad(in view: WKWebView) {
            translationDocumentReady = false
            translation.stop(in: view)
        }

        func updateTranslation(in view: WKWebView) {
            translation.update(in: view, context: translationDocumentReady ? translationContext : nil,
                               rootSelector: isOfficeDocument ? "#office-document" : "body",
                               snapshotImportedHTML: snapshotsImportedHTML,
                               onStatus: onTranslationStatus)
        }

        private var reduceMotion = false

        func updateReduceMotion(_ value: Bool, in view: WKWebView) {
            guard reduceMotion != value else { return }
            reduceMotion = value
            applyReduceMotion(in: view)
        }

        private func applyReduceMotion(in view: WKWebView) {
            let value = reduceMotion ? "true" : "false"
            view.evaluateJavaScript("document.documentElement.dataset.weibeiReduceMotion = '\(value)'")
        }

        private func applyInterfaceLanguage(in view: WKWebView) {
            let language = interfaceLanguage == .english ? "english" : "chinese"
            view.evaluateJavaScript("""
            (() => {
              const language = \(Self.json(language));
              window.WeiBeiMarpControls?.setLanguage(language);
              if (window.WeiBeiOffice?.setLanguage) window.WeiBeiOffice.setLanguage(language);
              else window.WeiBeiContentRail?.setLanguage?.(language);
            })();
            """)
        }

        private static let officeRuntime: String = {
            guard let url = WeiBeiResources.officeRuntimeURL,
                  let compressed = try? Data(contentsOf: url),
                  let decoded = try? (compressed as NSData).decompressed(using: .zlib),
                  let script = String(data: decoded as Data, encoding: .utf8) else {
                preconditionFailure("The bundled Office reader is missing")
            }
            return script.replacingOccurrences(of: "</script", with: "<\\/script")
        }()

        @MainActor
        func loadOffice(at url: URL, revision: UInt64, language: WeiBeiInterfaceLanguage, into view: WKWebView) {
            isOfficeDocument = true
            view.stopLoading()
            cancelHTMLLoad()
            guard let baseURL = htmlResourceSchemeHandler.activate(rootDirectory: url.deletingLastPathComponent()) else {
                view.loadHTMLString("<p>\(language.text("无法访问这份文稿，请确认文件仍在课程文件夹中。", "Cannot open this document. Check that the file is still in the course folder."))</p>", baseURL: nil)
                return
            }
            let fileURL = baseURL.appendingPathComponent(url.lastPathComponent)
            let loadToken = UUID().uuidString.lowercased()
            readerLoadToken = loadToken
            let nonce = UUID().uuidString
            let html = """
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-\(nonce)' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; font-src data: blob:; media-src data: blob:; connect-src weibeihtml:; base-uri 'none'; frame-src 'none'">
            <style>html,body{margin:0;padding:0}body{font:15px/1.7 -apple-system}#office-document{padding:16px;box-sizing:border-box;min-height:100vh}#office-document[data-weibei-adapts-colors]::after{content:"";position:fixed;inset:0;background:var(--weibei-document-mask);mix-blend-mode:multiply;pointer-events:none;z-index:2147483647}.docx-wrapper{padding:0!important;background:transparent!important}.docx-wrapper>section.docx{margin-bottom:16px;box-shadow:none!important}.office-note-trigger,.office-note header button{width:26px;height:26px;box-sizing:border-box;display:grid;place-items:center;padding:4px;border:1px solid color-mix(in srgb,var(--weibei-note-ink) 16%,transparent);border-radius:7px;color:var(--weibei-note-muted);background:rgb(from var(--weibei-note-fill) r g b / .94);cursor:pointer}.office-note-trigger{position:absolute;right:8px;box-shadow:0 1px 4px #0002}.office-note-trigger:hover,.office-note header button:hover{color:var(--weibei-note-ink)}.office-note-trigger:focus-visible,.office-note header button:focus-visible{outline:2px solid var(--weibei-note-accent);outline-offset:2px}.office-note-trigger svg,.office-note header svg{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round}.office-note{position:fixed;inset:auto;margin:0;padding:0;width:min(22rem,calc(100vw - 24px));box-sizing:border-box;overflow:hidden;border:1px solid color-mix(in srgb,var(--weibei-note-ink) 16%,transparent);border-radius:9px;background:rgb(from var(--weibei-note-fill) r g b / .97);color:var(--weibei-note-ink);box-shadow:0 8px 28px #0003;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);font:14px/1.65 -apple-system}.office-note:popover-open{display:flex;flex-direction:column}.office-note header{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 12px 8px 16px;flex-shrink:0}.office-note header strong{font-size:13px;font-weight:600}.office-note header button{border:0;background:transparent}.office-note-body{min-height:0;padding:0 16px 14px;overflow:auto;overflow-wrap:anywhere;overscroll-behavior:contain}.office-note-body>p{margin:0 0 10px}.office-note-body>p:last-child{margin-bottom:0}math{font-family:"Cambria Math","STIX Two Math",serif}</style>
            </head><body data-weibei-revision="\(revision)" data-weibei-reader-load-token="\(loadToken)"><main id="office-document"><p role="status">\(language.text("正在读取文稿…", "Reading the document…"))</p></main>
            <script nonce="\(nonce)">\(Self.officeRuntime)</script>
            <script nonce="\(nonce)">window.WeiBeiOffice.open(\(Self.json(fileURL.absoluteString)),\(Self.json(url.pathExtension.lowercased())),\(Self.json(language == .english ? "english" : "chinese")));</script>
            </body></html>
            """
            view.loadHTMLString(html, baseURL: baseURL)
        }

        @MainActor
        func loadUTF8HTML(at url: URL, signature: String, into view: WKWebView) {
            isOfficeDocument = false
            view.stopLoading()
            cancelHTMLLoad()
            let requestID = UUID()
            let loadToken = UUID().uuidString.lowercased()
            readerLoadToken = loadToken
            htmlLoadRequestID = requestID
            // S6-7：HTML 不再因大小上限拒绝；大文件异步整读。
            let readTask = Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
                    return nil
                }
                return Task.isCancelled ? nil : data
            }
            htmlReadTask = readTask
            htmlLoadTask = Task { @MainActor [weak self, weak view] in
                let data = await readTask.value
                guard !Task.isCancelled,
                      let self,
                      let view,
                      webView === view,
                      htmlLoadRequestID == requestID,
                      loadedSignature == signature else { return }
                defer {
                    if htmlLoadRequestID == requestID {
                        htmlReadTask = nil
                        htmlLoadTask = nil
                        htmlLoadRequestID = nil
                    }
                }
                guard let data,
                      var html = String(data: data, encoding: .utf8),
                      let baseURL = htmlResourceSchemeHandler.activate(
                        rootDirectory: url.deletingLastPathComponent()
                      ) else {
                    view.loadHTMLString(
                        "<p style=\"font: 15px -apple-system; padding: 24px\">无法读取这个 HTML 文件。请确认文件存在且可访问。</p>",
                        baseURL: nil
                    )
                    return
                }
                html = self.taggedHTML(html, token: loadToken)
                view.load(
                    Data(html.utf8),
                    mimeType: "text/html",
                    characterEncodingName: "utf-8",
                    baseURL: baseURL
                )
            }
        }

        func taggedHTML(_ html: String, token: String? = nil) -> String {
            isOfficeDocument = false
            let token = token ?? UUID().uuidString.lowercased()
            readerLoadToken = token
            let marker = "<meta name=\"weibei-reader-load-token\" content=\"\(token)\">"
            var tagged = html
            if let head = tagged.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
                tagged.insert(contentsOf: marker, at: head.upperBound)
            } else {
                tagged.insert(contentsOf: marker, at: tagged.startIndex)
            }
            return tagged
        }

        func cancelHTMLLoad() {
            htmlReadTask?.cancel()
            htmlLoadTask?.cancel()
            htmlReadTask = nil
            htmlLoadTask = nil
            htmlLoadRequestID = nil
            htmlResourceSchemeHandler.deactivate()
        }

        /// updateNSView re-enters on every animation frame, and each apply performs
        /// WebKit IPC whose synchronous XPC segment can block the main thread for
        /// tens of milliseconds. Coalesce per-frame requests into one async apply so
        /// the render pass never pays that cost; the dedup guards in the apply
        /// functions keep the IPC itself limited to real changes.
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

        private var isOfficeDocument = false

        func applySelectionMarksIfNeeded() {
            guard let webView else { return }
            if isOfficeDocument {
                guard selectionAskMarks != lastAppliedSelectionAskMarks || selectionRemarkMarks != lastAppliedSelectionRemarkMarks else { return }
                lastAppliedSelectionAskMarks = selectionAskMarks
                lastAppliedSelectionRemarkMarks = selectionRemarkMarks
                webView.evaluateJavaScript("window.WeiBeiOffice?.applyMarks(\(selectionAskMarks), \(selectionRemarkMarks));")
                return
            }
            if selectionAskMarks != lastAppliedSelectionAskMarks {
                lastAppliedSelectionAskMarks = selectionAskMarks
                webView.evaluateJavaScript("window.WeiBeiSelectionAskMarks && window.WeiBeiSelectionAskMarks.apply(\(selectionAskMarks));", completionHandler: nil)
            }
            if selectionRemarkMarks != lastAppliedSelectionRemarkMarks {
                lastAppliedSelectionRemarkMarks = selectionRemarkMarks
                webView.evaluateJavaScript("window.WeiBeiRemarkMarks && window.WeiBeiRemarkMarks.apply(\(selectionRemarkMarks));", completionHandler: nil)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "htmlResourceIssues", message.frameInfo.isMainFrame {
                guard let body = message.body as? [String: Any],
                      body["loadToken"] as? String == readerLoadToken else { return }
                let missing = (body["missing"] as? [String] ?? []).prefix(100).map { String($0.prefix(160)) }
                Task { @MainActor in self.onResourceIssuesChange(missing) }
                return
            }
            if message.name == "selectionAskMark",
               let body = message.body as? [String: Any],
               body["loadToken"] as? String == readerLoadToken,
               let threadID = body["threadId"] as? String, !threadID.isEmpty {
                let anchor = Self.anchor(from: body["rect"] as? [String: Any] ?? [:], in: webView)
                Task { @MainActor in self.onSelectionAskMark(threadID, anchor) }
                return
            }
            if message.name == "remarkMark",
               let body = message.body as? [String: Any],
               body["loadToken"] as? String == readerLoadToken,
               let recordID = body["recordId"] as? String, !recordID.isEmpty {
                let anchor = Self.anchor(from: body["rect"] as? [String: Any] ?? [:], in: webView)
                Task { @MainActor in self.onSelectionRemarkMark(recordID, anchor) }
                return
            }

            if message.name == "officeSourceChanged" {
                guard (message.body as? [String: Any])?["loadToken"] as? String == readerLoadToken else { return }
                onResourceIssuesChange(["原文已更新，这条摘录的原位置需要重新确认。摘录内容仍保留在笔记中。"])
                return
            }
            if message.name == "officeReady" {
                guard let body = message.body as? [String: Any],
                      body["loadToken"] as? String == readerLoadToken else { return }
                lastAppliedSelectionAskMarks = ""
                lastAppliedSelectionRemarkMarks = ""
                if body["loaded"] as? Bool == true {
                    lastAppliedSearchQuery = ""
                    lastAppliedContentRailTargetRequestID = nil
                    translationDocumentReady = true
                    if let webView {
                        applySearch(in: webView)
                        applyContentRailTarget(in: webView)
                        updateTranslation(in: webView)
                    }
                } else if body["error"] != nil {
                    translationDocumentReady = false
                    if let webView { updateTranslation(in: webView) }
                }
                applySelectionMarksIfNeeded()
                return
            }
            if message.name == "plainTextPosition" {
                guard let body = message.body as? [String: Any],
                      body["loadToken"] as? String == readerLoadToken,
                      let offset = body["offset"] as? Int, offset >= 0 else { return }
                onPlainTextPositionChange(offset)
                return
            }

            if message.name == "contentRailSections" {
                let rows: [[String: Any]]
                if let body = message.body as? [String: Any],
                   body["loadToken"] as? String == readerLoadToken,
                   let bodyRows = body["sections"] as? [[String: Any]] {
                    rows = bodyRows
                } else if let bodyRows = message.body as? [[String: Any]],
                          bodyRows.first?["loadToken"] as? String == readerLoadToken {
                    rows = bodyRows
                } else {
                    return
                }
                let sections = rows.compactMap(Self.contentRailSection(from:))
                Task { @MainActor in
                    self.onContentRailChange(sections)
                }
                return
            }

            if message.name == "contentRailActive" {
                let body = message.body as? [String: Any]
                guard body?["loadToken"] as? String == readerLoadToken else { return }
                let id = body?["id"] as? String
                let title = body?["title"] as? String
                let reason = (body?["reason"] as? String)
                    .flatMap(WebReaderContentRailEventReason.init(rawValue:)) ?? .unknown
                Task { @MainActor in
                    self.onContentRailActiveChange(
                        WebReaderContentRailActiveChange(
                            id: id?.isEmpty == false ? id : nil,
                            title: title,
                            reason: reason
                        )
                    )
                }
                return
            }

            let text: String
            let anchor: SelectionPopoverAnchor?
            if let body = message.body as? [String: Any],
               body["loadToken"] as? String == readerLoadToken,
               let bodyText = body["text"] as? String {
                text = bodyText
                anchor = Self.anchor(from: body, in: webView)
                if body["clearSourceHighlight"] as? Bool == true {
                    Task { @MainActor in self.onDocumentTap() }
                }
            } else if let bodyText = message.body as? String {
                text = bodyText
                anchor = nil
            } else {
                return
            }
            Task { @MainActor in
                self.onSelectionChange(text, anchor)
            }
        }

        private static func contentRailSection(from body: [String: Any]) -> WebReaderContentRailSection? {
            guard let id = body["id"] as? String,
                  let title = body["title"] as? String,
                  let position = (body["position"] as? NSNumber)?.doubleValue,
                  let level = (body["level"] as? NSNumber)?.intValue else { return nil }
            return WebReaderContentRailSection(
                id: id,
                position: CGFloat(position),
                level: level,
                title: title,
                excerpt: body["excerpt"] as? String ?? "",
                metadata: body["metadata"] as? String ?? "HTML"
            )
        }

        private static func anchor(from body: [String: Any], in view: WKWebView?) -> SelectionPopoverAnchor? {
            SelectionAnchorContentPoint.fromWebPayload(body, in: view)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let completedLoadToken = readerLoadToken
            webView.evaluateJavaScript(
                "document.querySelector('meta[name=\"weibei-reader-load-token\"]')?.content || document.body?.dataset.weibeiReaderLoadToken || ''"
            ) { [weak self, weak webView] value, _ in
                guard let self,
                      let webView,
                      self.webView === webView,
                      self.readerLoadToken == completedLoadToken,
                      value as? String == completedLoadToken else { return }
                self.lastAppliedSearchQuery = ""
                self.lastAppliedContentRailTargetRequestID = nil
                self.lastAppliedSelectionAskMarks = ""
                self.lastAppliedSelectionRemarkMarks = ""
                webView.evaluateJavaScript(
                    WebReaderRepresentable.readerStyleScript(
                        for: self.appearanceMode,
                        adaptsDocumentColors: self.adaptsDocumentColors
                    )
                )
                self.applyInterfaceLanguage(in: webView)
                self.applyReduceMotion(in: webView)
                self.applySearch(in: webView)
                self.applyContentRailTarget(in: webView)
                self.applySelectionMarksIfNeeded()
                if !self.isOfficeDocument {
                    self.translationDocumentReady = true
                    self.updateTranslation(in: webView)
                }
            }
        }

        func applySearch(in view: WKWebView) {
            let query = ReaderSearch.cleaned(searchQuery)
            let navigated = searchNavigationRequest != lastSearchNavigationRequest
            let returned = searchReturnRequest != lastSearchReturnRequest
            guard query != lastAppliedSearchQuery || navigated || returned else { return }
            if searchSessionID != lastSearchSessionID {
                lastSearchSessionID = searchSessionID
                hasSearchOrigin = false
            }
            lastSearchReturnRequest = searchReturnRequest
            lastSearchNavigationRequest = searchNavigationRequest
            if returned {
                lastAppliedSearchQuery = query
                searchResultIndex = -1
                let shouldRestore = hasSearchOrigin
                let navigationRequest = searchNavigationRequest
                hasSearchOrigin = false
                view.evaluateJavaScript(ReaderWebSearch.script(query: query, root: isOfficeDocument ? "#office-document" : "body")) { [weak self, weak view] value, _ in
                    guard let self, let view else { return }
                    if shouldRestore, self.searchNavigationRequest == navigationRequest {
                        view.evaluateJavaScript(ReaderWebSearch.restoreOrigin())
                    }
                    guard self.searchQuery == query else { return }
                    self.searchResults = ReaderWebSearch.results(from: value)
                    self.onSearchResults(query, self.searchResults, -1)
                }
                return
            }
            if query == lastAppliedSearchQuery {
                searchResultIndex = min(searchRequestedIndex, max(0, searchResults.count - 1))
                view.evaluateJavaScript(ReaderWebSearch.activate(searchResultIndex, captureOrigin: !hasSearchOrigin))
                hasSearchOrigin = true
                onSearchResults(query, searchResults, searchResultIndex)
                return
            }
            lastAppliedSearchQuery = query
            searchResultIndex = -1
            view.evaluateJavaScript(ReaderWebSearch.script(query: query, root: isOfficeDocument ? "#office-document" : "body")) { [weak self] value, _ in
                guard let self, self.searchQuery == query else { return }
                self.searchResults = ReaderWebSearch.results(from: value)
                self.onSearchResults(query, self.searchResults, self.searchResultIndex)
            }
        }

        func applyContentRailTarget(in view: WKWebView) {
            guard let contentRailTarget,
                  contentRailTarget.requestID != lastAppliedContentRailTargetRequestID else { return }
            let loadToken = readerLoadToken
            view.evaluateJavaScript("window.WeiBeiContentRail?.scrollTo(\(Self.json(contentRailTarget.id)))") { [weak self] value, error in
                guard let self,
                      self.readerLoadToken == loadToken,
                      self.contentRailTarget?.requestID == contentRailTarget.requestID else { return }
                if error == nil, value as? Bool == true {
                    self.lastAppliedContentRailTargetRequestID = contentRailTarget.requestID
                    return
                }
                self.lastAppliedContentRailTargetRequestID = contentRailTarget.requestID
                Task { @MainActor in
                    self.onContentRailTargetUnavailable(contentRailTarget.requestID)
                    _ = try? await view.evaluateJavaScript("window.WeiBeiContentRail?.scan()")
                }
            }
        }

        private static func json(_ value: String) -> String {
            let data = (try? JSONEncoder().encode(value)) ?? Data("".utf8)
            return String(data: data, encoding: .utf8) ?? "\"\""
        }
    }
}

private struct MarkdownDocumentReaderView: View {
    @EnvironmentObject private var store: WorkspaceStore
    var markdown: String
    var markdownBaseURL: URL?
    var searchQuery: String
    var searchNavigationRequest = 0
    var searchRequestedIndex = 0
    var searchSessionID = 0
    var searchReturnRequest = 0
    var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
    var appearanceMode: WeiBeiAppearanceMode = .paper
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese
    var selectionAskMarks: String = "[]"
    var selectionRemarkMarks: String = "[]"
    var translationContext: ReaderTranslationContext?
    var onTranslationStatus: (ReaderTranslationStatus) -> Void = { _ in }
    var onWikiLink: (String) -> Void = { _ in }
    var onSourceReference: (String) -> Void = { _ in }
    var onSelectionAskMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onSelectionRemarkMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    @State private var command: NoteEditorCommand?

    var body: some View {
        let passages = CourseDocumentSearchIndex.markdownPassages(markdown)
        RichMarkdownEditorView(
            documentID: store.selectedMaterialItem?.id ?? "",
            markdown: markdown,
            command: $command,
            isEditable: false,
            markdownBaseURL: markdownBaseURL,
            searchQuery: searchQuery,
            readerSearchNavigationRequest: searchNavigationRequest,
            readerSearchRequestedIndex: searchRequestedIndex,
            readerSearchSessionID: searchSessionID,
            readerSearchReturnRequest: searchReturnRequest,
            readerLocationID: store.readerTargetLocationID,
            readerLocationRequestID: store.readerTargetLocationRequestID,
            onReaderSearchResults: onSearchResults,
            appearanceMode: appearanceMode,
            interfaceLanguage: interfaceLanguage,
            hidesHostedDocument: store.materialPickerPresented,
            onSelectionChange: onSelectionChange,
            onAskAgentWithSelection: onSelectionChange,
            onReaderLocationApplied: { requestID in
                store.consumeReaderHTMLLocationRequest(requestID)
            },
            onReaderLocationUnavailable: { requestID, activeIndex in
                let passage = Self.passage(for: activeIndex, in: passages)
                store.failReaderHTMLLocationRequest(
                    requestID,
                    visibleID: passage?.location,
                    visibleTitle: passage?.title
                )
            },
            onActiveHeadingChange: { index in
                guard let passage = Self.passage(for: index, in: passages) else { return }
                store.updateReaderHTMLLocation(
                    id: passage.location,
                    title: passage.title,
                    reason: "scroll"
                )
            },
            onWikiLink: onWikiLink,
            onSourceReference: onSourceReference,
            onSearchResult: { _, _ in },
            selectionAskMarks: selectionAskMarks,
            onSelectionAskMark: onSelectionAskMark,
            selectionRemarkMarks: selectionRemarkMarks,
            onSelectionRemarkMark: onSelectionRemarkMark,
            translationContext: translationContext,
            onTranslationStatus: onTranslationStatus
        )
    }

    private static func passage(
        for index: Int?,
        in passages: [CourseDocumentPassage]
    ) -> CourseDocumentPassage? {
        guard let index else { return nil }
        if index == -1 {
            return passages.first(where: { $0.location == "markdown-preamble" })
        }
        let prefix = passages.contains(where: { $0.location.hasPrefix("markdown-heading-") })
            ? "markdown-heading-"
            : "markdown-block-"
        return passages.first(where: { $0.location == "\(prefix)\(index)" })
    }
}

private struct MarkdownReadFailureView: View {
    @EnvironmentObject private var store: WorkspaceStore
    var fileName: String

    var body: some View {
        ReaderStateMessage(
            title: store.ui("无法读取 Markdown", "Could not read Markdown"),
            detail: fileName,
            systemImage: "exclamationmark.triangle"
        )
    }
}

private struct MaterialReadFailureView: View {
    @EnvironmentObject private var store: WorkspaceStore
    var fileName: String
    /// R6: set when the original file exists on disk but the reader cannot parse
    /// it (e.g. damaged or password-locked PDF) — offer a way to locate the file.
    var revealURL: URL?

    var body: some View {
        ReaderStateMessage(
            title: store.ui("无法读取资料", "Could not read material"),
            detail: fileName,
            systemImage: "exclamationmark.triangle",
            action: revealURL.map { url in
                ReaderStateMessageAction(
                    title: store.ui("在访达中显示", "Reveal in Finder")
                ) {
                    store.revealMaterialFileInFinder(url)
                }
            }
        )
    }
}

private struct EmptyReaderView: View {
    var body: some View {
        ContextualContentPicker(kind: .material)
    }
}

private struct NotebookSelectedReaderView: View {
    @EnvironmentObject private var store: WorkspaceStore

    var body: some View {
        ReaderStateMessage(
            title: store.ui("当前是笔记", "This is a note"),
            detail: store.ui("阅读区只显示资料，右侧继续写作当前笔记。", "The reader shows materials only. Continue writing this note on the side."),
            systemImage: "square.and.pencil"
        )
    }
}

private struct ReaderStateMessageAction {
    var title: String
    var handler: () -> Void
}

private struct ReaderStateMessage: View {
    var title: String
    var detail: String
    var systemImage: String
    var action: ReaderStateMessageAction?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .weiBeiText(18, weight: .medium)
                .foregroundStyle(WeiBeiTheme.accent.opacity(0.62))
            Text(title)
                .weiBeiText(18, weight: .semibold, design: .serif)
                .foregroundStyle(WeiBeiTheme.ink)
            Text(detail)
                .weiBeiText(12)
                .foregroundStyle(WeiBeiTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if let action {
                Button(action.title) {
                    action.handler()
                }
                .weiBeiText(12, weight: .medium)
                .foregroundStyle(WeiBeiTheme.accent)
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WeiBeiTheme.paper)
    }
}

struct ContextualContentListButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    let kind: ContextualContentKind

    var body: some View {
        Button {
            store.showContextualBrowser(kind)
        } label: {
            Image(systemName: "list.bullet")
        }
        .buttonStyle(WeiBeiIconButtonStyle(size: 24))
        .accessibilityLabel(Text(accessibilityTitle))
        .accessibilityIdentifier(
            kind == .note
                ? "contextual-note-list-button"
                : "contextual-material-list-button"
        )
        .help(accessibilityTitle)
    }

    private var accessibilityTitle: String {
        kind == .note
            ? store.ui("选择其他笔记", "Choose another note")
            : store.ui("选择其他资料", "Choose another material")
    }
}

@MainActor
final class ReaderPlainTextPosition {
    private(set) var materialID: String?
    var offset = 0
    var openingOffset = 0
    var captureNativeOffset: (() -> Int?)?
    private var document: (url: URL, revision: UInt64, offset: Int, id: UUID, html: String)?

    func forMaterial(_ id: String) -> ReaderPlainTextPosition {
        if materialID != id {
            materialID = id
            offset = 0
            openingOffset = 0
            captureNativeOffset = nil
            clearBilingualDocument()
        }
        return self
    }

    func bilingualDocument(url: URL, revision: UInt64, generate: () -> String) -> (id: UUID, html: String) {
        if let document, document.url == url, document.revision == revision, document.offset == openingOffset {
            return (document.id, document.html)
        }
        let id = UUID()
        let html = generate()
        document = (url, revision, openingOffset, id, html)
        return (id, html)
    }

    func clearBilingualDocument() {
        document = nil
    }
}

private struct PlainTextReaderView: View {
    @EnvironmentObject private var store: WorkspaceStore
    var text: String
    var searchQuery: String
    var appearanceMode: WeiBeiAppearanceMode
    var searchNavigationRequest = 0
    var searchRequestedIndex = 0
    var searchSessionID = 0
    var searchReturnRequest = 0
    var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
    /// X8: asked-selection underlines for THIS material only, filtered by the caller.
    var underlineSnippets: [String] = []
    var readingPosition: ReaderPlainTextPosition?
    var onDocumentTap: () -> Void = {}
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void

    var body: some View {
        SelectablePlainTextReader(
            text: text,
            searchQuery: searchQuery,
            searchNavigationRequest: searchNavigationRequest,
            searchRequestedIndex: searchRequestedIndex,
            searchSessionID: searchSessionID,
            searchReturnRequest: searchReturnRequest,
            onSearchResults: onSearchResults,
            appearanceMode: appearanceMode,
            hidesHostedDocument: store.materialPickerPresented,
            underlineSnippets: underlineSnippets,
            readingPosition: readingPosition,
            onDocumentTap: onDocumentTap,
            onSelectionChange: onSelectionChange
        )
#if !targetEnvironment(macCatalyst)
            .padding(32)
#endif
    }
}

#if !targetEnvironment(macCatalyst)
private struct SelectablePlainTextReader: NSViewRepresentable {
    var text: String
    var searchQuery: String
    var searchNavigationRequest = 0
    var searchRequestedIndex = 0
    var searchSessionID = 0
    var searchReturnRequest = 0
    var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
    var appearanceMode: WeiBeiAppearanceMode
    var hidesHostedDocument = false
    var underlineSnippets: [String]
    var readingPosition: ReaderPlainTextPosition?
    var onDocumentTap: () -> Void = {}
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectionChange: onSelectionChange)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        WeiBeiQuietScrollers.configure(scrollView, hasHorizontalScroller: false)
        scrollView.drawsBackground = false

        let textView = ReaderSelectableTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        textView.backgroundColor = .clear
        applyTheme(to: textView)
        applyAttributedText(to: textView, coordinator: context.coordinator)
        textView.delegate = context.coordinator
        textView.onDocumentTap = onDocumentTap
        textView.textContainerInset = NSSize(width: 18, height: 18)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        readingPosition?.captureNativeOffset = { [weak scrollView, weak textView] in
            guard let scrollView, let textView,
                  let layout = textView.layoutManager, let container = textView.textContainer else { return nil }
            let y = scrollView.contentView.bounds.minY + textView.textContainerInset.height
            let point = CGPoint(x: 0, y: y - textView.textContainerOrigin.y)
            return layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        }
        if let offset = readingPosition?.offset, offset > 0 {
            DispatchQueue.main.async { [weak scrollView, weak textView] in
                guard let scrollView, let textView, offset < textView.string.utf16.count,
                      let layout = textView.layoutManager, let container = textView.textContainer else { return }
                scrollView.layoutSubtreeIfNeeded()
                let glyph = layout.glyphRange(forCharacterRange: NSRange(location: offset, length: 1),
                                              actualCharacterRange: nil)
                let y = layout.boundingRect(forGlyphRange: glyph, in: container).minY
                let origin = scrollView.contentView.constrainBoundsRect(
                    CGRect(origin: CGPoint(x: 0, y: y), size: scrollView.contentView.bounds.size)
                ).origin
                scrollView.contentView.scroll(to: origin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        scrollView.isHidden = hidesHostedDocument
        guard let textView = scrollView.documentView as? ReaderSelectableTextView else { return }
        textView.onDocumentTap = onDocumentTap
        context.coordinator.onSearchResults = onSearchResults
        context.coordinator.navigationRequest = searchNavigationRequest
        context.coordinator.requestedIndex = searchRequestedIndex
        context.coordinator.sessionID = searchSessionID
        context.coordinator.returnRequest = searchReturnRequest
        applyTheme(to: textView)
        applyAttributedText(to: textView, coordinator: context.coordinator)
        context.coordinator.applySearch(searchQuery, in: textView)
    }

    private func applyAttributedText(
        to textView: NSTextView,
        coordinator: Coordinator
    ) {
        let ink = WeiBeiNativePalette.ink(for: appearanceMode)
        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .regular),
                .foregroundColor: ink,
            ]
        )
        let full = NSRange(location: 0, length: attributed.length)
        let accent = customAccent?.platformColor ?? WeiBeiNativePalette.defaultAccent(for: appearanceMode)
        for snippet in underlineSnippets {
            let needle = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
            guard needle.count >= 4 else { continue }
            var search = full
            while search.length > 0 {
                let found = (attributed.string as NSString).range(of: needle, options: [], range: search)
                guard found.location != NSNotFound else { break }
                attributed.addAttributes(
                    [
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: accent,
                    ],
                    range: found
                )
                let next = found.location + found.length
                search = NSRange(location: next, length: max(0, attributed.length - next))
            }
        }
        for range in ReaderSearch.matches(in: text, query: searchQuery) {
            attributed.addAttribute(.backgroundColor, value: accent.withAlphaComponent(0.24), range: range)
        }
        guard !textView.attributedString().isEqual(to: attributed) else { return }
        let scrollView = textView.enclosingScrollView
        let readingOrigin = scrollView?.contentView.bounds.origin
        let preservesReadingPosition = textView.string == text
        coordinator.withoutSelectionReports {
            let selectedRange = textView.selectedRange()
            textView.textStorage?.setAttributedString(attributed)
            if NSMaxRange(selectedRange) <= attributed.length {
                textView.setSelectedRange(selectedRange)
            }
        }
        if preservesReadingPosition, let scrollView, let readingOrigin {
            scrollView.contentView.scroll(to: readingOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func applyTheme(to textView: NSTextView) {
        textView.textColor = WeiBeiNativePalette.ink(for: appearanceMode)
        textView.insertionPointColor = WeiBeiNativePalette.ink(for: appearanceMode)
        textView.selectedTextAttributes = [
            .backgroundColor: WeiBeiNativePalette.selectionFill(for: appearanceMode),
            .foregroundColor: WeiBeiNativePalette.selectedText(for: appearanceMode)
        ]
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
        var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
        var navigationRequest = 0
        var requestedIndex = 0
        var sessionID = 0
        var returnRequest = 0
        private var lastNavigationRequest = 0
        private var lastSessionID = 0
        private var lastReturnRequest = 0
        private var searchOrigin: (point: CGPoint, range: NSRange)?
        private var matches: [NSRange] = []
        private var resultIndex = -1
        private var lastSearchQuery = ""
        private var lastSearchText = ""
        private var suppressSelectionReport = false

        init(onSelectionChange: @escaping (String, SelectionPopoverAnchor?) -> Void) {
            self.onSelectionChange = onSelectionChange
        }

        func withoutSelectionReports(_ update: () -> Void) {
            suppressSelectionReport = true
            defer { suppressSelectionReport = false }
            update()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !suppressSelectionReport else { return }
            guard let textView = notification.object as? NSTextView else { return }
            let range = textView.selectedRange()
            guard range.length > 0, let stringRange = Range(range, in: textView.string) else {
                onSelectionChange("", nil)
                return
            }
            onSelectionChange(String(textView.string[stringRange]), Self.anchor(for: range, in: textView))
        }

        private static func anchor(for range: NSRange, in textView: NSTextView) -> SelectionPopoverAnchor? {
            SelectionAnchorContentPoint.fromTextRange(range, in: textView)
        }

        func applySearch(_ query: String, in textView: NSTextView) {
            let query = ReaderSearch.cleaned(query)
            let changed = query != lastSearchQuery || textView.string != lastSearchText
            let navigated = navigationRequest != lastNavigationRequest
            let returned = returnRequest != lastReturnRequest
            guard changed || navigated || returned else { return }
            if sessionID != lastSessionID {
                lastSessionID = sessionID
                searchOrigin = nil
            }
            lastReturnRequest = returnRequest
            lastNavigationRequest = navigationRequest
            if changed {
                lastSearchQuery = query
                lastSearchText = textView.string
                matches = ReaderSearch.matches(in: textView.string, query: query)
                resultIndex = -1
            }
            if returned { resultIndex = -1 }
            else if navigated { resultIndex = min(requestedIndex, max(0, matches.count - 1)) }
            let source = textView.string as NSString
            let results = matches.enumerated().map { entry -> ReaderSearchResult in
                let range = entry.element
                let line = source.substring(to: range.location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                let snippet = ReaderSearch.snippet(in: textView.string, around: range)
                return ReaderSearchResult(id: entry.offset, pageIndex: 0, preview: snippet.text,
                    location: "第 \(line) 行", matchRange: snippet.matchRange)
            }
            onSearchResults(query, results, resultIndex)
            if returned {
                if let searchOrigin, let scrollView = textView.enclosingScrollView {
                    withoutSelectionReports { textView.setSelectedRange(searchOrigin.range) }
                    scrollView.contentView.scroll(to: searchOrigin.point)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
                searchOrigin = nil
                return
            }
            guard !query.isEmpty else {
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                return
            }
            onSelectionChange("", nil)
            guard navigated, matches.indices.contains(resultIndex) else { return }
            if searchOrigin == nil, let clipView = textView.enclosingScrollView?.contentView {
                searchOrigin = (clipView.bounds.origin, textView.selectedRange())
            }
            let range = matches[resultIndex]
            suppressSelectionReport = true
            textView.setSelectedRange(range)
            suppressSelectionReport = false
            textView.scrollRangeToVisible(range)
        }
    }
}

private class ReaderSelectableTextView: NSTextView {
    var onDocumentTap: () -> Void = {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onDocumentTap()
        super.mouseDown(with: event)
    }
}

struct EscapeKeyBridge: NSViewRepresentable {
    var isEnabled = true
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onEscape: onEscape)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        var isEnabled: Bool
        var onEscape: () -> Void
        private var monitor: Any?

        init(isEnabled: Bool, onEscape: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onEscape = onEscape
        }

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let relevantWindows = [event.window, NSApp.keyWindow, NSApp.mainWindow]
                    .compactMap { $0 }
                let hasActiveSheet = relevantWindows.contains {
                    $0.sheetParent != nil || $0.attachedSheet != nil
                }
                guard event.keyCode == 53,
                      let self,
                      Self.shouldHandleEscape(
                          isEnabled: self.isEnabled,
                          hasModalWindow: NSApp.modalWindow != nil,
                          hasActiveSheet: hasActiveSheet
                      ) else { return event }
                self.onEscape()
                return nil
            }
        }

        static func shouldHandleEscape(
            isEnabled: Bool,
            hasModalWindow: Bool,
            hasActiveSheet: Bool
        ) -> Bool {
            isEnabled && !hasModalWindow && !hasActiveSheet
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

#endif
