#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation
import SwiftUI
import WeiBeiCore

struct ContentRailItem: Identifiable {
    let id, title, excerpt, metadata: String
    let position: CGFloat
    let level: Int
    let previewImage: WeiBeiPlatformImage?

    init(id: String, position: CGFloat, level: Int = 0, title: String, excerpt: String = "", metadata: String = "", previewImage: WeiBeiPlatformImage? = nil) {
        self.id = id
        self.position = min(max(position, 0), 1)
        self.level = max(level, 0)
        self.title = title
        self.excerpt = excerpt
        self.metadata = metadata
        self.previewImage = previewImage
    }
}

enum ContentRailMetrics {
    static let normalWidth: CGFloat = ContentRailPolicy.dormantWidth
    static let railOnlyWidth: CGFloat = normalWidth
    static let railOnlyThreshold = ContentRailPolicy.railOnlyThreshold
    static let snapThreshold = ContentRailPolicy.snapThreshold
    static let readableWidth = ContentRailPolicy.readableWidth
    static let defaultReadableWidth = ContentRailPolicy.defaultReadableWidth
    static let maxRailHeight: CGFloat = 420
    static let tickSpacing = ContentRailPolicy.tickSpacing
    static func isRailOnly(availableWidth: CGFloat, allowed: Bool) -> Bool {
        ContentRailPolicy.presentation(availableWidth: availableWidth, allowsRailOnly: allowed) == .railOnly
    }
}

enum ContentRailWaveMetrics {
    static let peakLength: CGFloat = 28
    static let influences: [CGFloat] = [1, 0.70, 0.41, 0.20]
    static func length(normal: CGFloat, stepDistance: Int) -> CGFloat {
        influences.indices.contains(stepDistance) ? normal + (peakLength - normal) * influences[stepDistance] : normal
    }
}

struct ContentRailView: View {
    let label: String
    let items: [ContentRailItem]
    let activeID: String?
    let appearanceMode: WeiBeiAppearanceMode
    let isRailOnly: Bool
    let availableWidth: CGFloat?
    let topInset, bottomInset: CGFloat
    let onActivate: (ContentRailItem) -> Void
    let onHover: (ContentRailItem?) -> Void
    let motionPreference: WeiBeiMotionPreference
    @State private var hoveredID: String?
    @State private var previewID: String?
    @GestureState private var isScrubbing = false
    @FocusState private var focusedItemID: String?
    @Environment(\.weibeiReduceMotion) private var reduceMotion

    init(
        label: String, items: [ContentRailItem], activeID: String? = nil,
        appearanceMode: WeiBeiAppearanceMode, isRailOnly: Bool = false, availableWidth: CGFloat? = nil,
        topInset: CGFloat = 0, bottomInset: CGFloat = 0,
        onActivate: @escaping (ContentRailItem) -> Void, onHover: @escaping (ContentRailItem?) -> Void = { _ in },
        motionPreference: WeiBeiMotionPreference = .system
    ) {
        (self.label, self.items, self.activeID, self.appearanceMode) = (label, items, activeID, appearanceMode)
        (self.isRailOnly, self.availableWidth, self.topInset, self.bottomInset) = (isRailOnly, availableWidth, topInset, bottomInset)
        (self.onActivate, self.onHover, self.motionPreference) = (onActivate, onHover, motionPreference)
    }

    private var compactWidth: CGFloat { ContentRailMetrics.normalWidth }
    private var tickLeadingInset: CGFloat { 3 }
    private var previewLeadingX: CGFloat { tickLeadingInset + ContentRailWaveMetrics.peakLength + 8 }
    private var resolvedActiveID: String? { activeID ?? items.first?.id }
    private var emphasizedID: String? { hoveredID ?? focusedItemID }
    private var highlightedID: String? { emphasizedID ?? resolvedActiveID }
    private var waveMotion: Animation? { reduceMotion ? nil : WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationControl) }

    var body: some View {
        GeometryReader { geometry in
            let totalH = geometry.size.height
            let height = min(max(20, 14 + CGFloat(max(items.count - 1, 0)) * ContentRailMetrics.tickSpacing),
                             min(ContentRailMetrics.maxRailHeight, max(totalH - max(topInset, 0) - max(bottomInset, 0) - 20, 1)))
            let top = max(topInset, 0) + 10
            let centerY = min(max(top + max(totalH - top - (max(bottomInset, 0) + 10), 0) / 2, 0), max(totalH, 0))
            let previewIndex = previewID.flatMap { id in items.firstIndex(where: { $0.id == id }) }
            let previewItem = previewIndex.map { items[$0] }
            let previewAnchorY = previewIndex.map { i -> CGFloat in
                let y = centerY - height / 2 + railY(index: i, height: height)
                return totalH > 148 ? min(max(y, 74), totalH - 74) : totalH / 2
            } ?? centerY

            ZStack(alignment: .topLeading) {
                compactRail(height: height).position(x: compactWidth / 2, y: centerY)
                ContentRailFloatingPreviewBridge(label: label, item: isRailOnly ? previewItem : nil, appearanceMode: appearanceMode,
                                                 width: ContentRailPolicy.dormantPreviewWidth, reduceMotion: reduceMotion, motionPreference: motionPreference)
                    .frame(width: 1, height: 1).position(x: max(1, compactWidth - 1), y: previewAnchorY).allowsHitTesting(false)
                if !isRailOnly, let item = previewItem,
                   let width = ContentRailPolicy.previewWidth(totalWidth: availableWidth ?? geometry.size.width, previewLeadingX: previewLeadingX, isRailOnly: false) {
                    ContentRailPreviewCard(label: label, item: item, appearanceMode: appearanceMode, width: width)
                        .position(x: previewLeadingX + width / 2, y: previewAnchorY).allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading))).zIndex(20)
                }
            }
        }
        .frame(width: isRailOnly ? ContentRailMetrics.railOnlyWidth : ContentRailMetrics.normalWidth)
        .accessibilityElement(children: .contain).accessibilityLabel(Text(label))
        .animation(WeiBeiMotion.layout, value: isRailOnly)
        .animation(WeiBeiMotion.visibility(previewID != nil), value: previewID != nil)
        .weiBeiFadeWhenReducingMotion(previewID != nil)
        .onChange(of: items.map(\.id)) { _, ids in
            let idSet = Set(ids)
            if hoveredID.map({ !idSet.contains($0) }) == true || previewID.map({ !idSet.contains($0) }) == true { closePreview(immediately: true) }
            if let focusedItemID, !idSet.contains(focusedItemID) { self.focusedItemID = nil }
        }
        .onDisappear { if previewID != nil { onHover(nil) } }
    }

    private func compactRail(height: CGFloat) -> some View {
        let emphasizedIndex = emphasizedID.flatMap { id in items.firstIndex(where: { $0.id == id }) }
        let hitHeight: CGFloat = items.isEmpty ? 20 : (items.count == 1 ? min(20, height) : min(20, max(railSpacing(height: height), 1)))
        let activeKey = resolvedActiveID, highlightedKey = highlightedID
        let inactiveColor = WeiBeiTheme.secondaryInk.opacity(appearanceMode.isDark ? 0.78 : 0.58)
        return ZStack {
            if items.isEmpty {
                Rectangle().fill(WeiBeiTheme.hairline.opacity(0.64)).frame(width: 8, height: 1.5)
                    .frame(width: compactWidth - tickLeadingInset, height: 20, alignment: .leading)
                    .padding(.leading, tickLeadingInset).accessibilityLabel(Text(label))
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let active = item.id == activeKey, normal: CGFloat = active ? 8 : (item.level == 0 ? 7 : 6)
                    let length = emphasizedIndex.map { ContentRailWaveMetrics.length(normal: normal, stepDistance: abs(index - $0)) } ?? normal
                    Button { activate(item) } label: {
                        Rectangle().fill(item.id == highlightedKey ? WeiBeiTheme.accent : inactiveColor)
                            .frame(width: length, height: active ? 2 : 1.5)
                            .frame(width: compactWidth - tickLeadingInset, height: hitHeight, alignment: .leading)
                            .padding(.leading, tickLeadingInset).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focused($focusedItemID, equals: item.id)
                    .accessibilityLabel(Text("\(label)：\(item.title)")).accessibilityValue(Text(active ? "当前位置" : item.metadata)).help(item.title)
                    .animation(WeiBeiMotion.feedback, value: activeID).animation(waveMotion, value: emphasizedID)
                    .position(x: compactWidth / 2, y: railY(index: index, height: height))
                }
                let surface = Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard !isScrubbing else { return }
                        switch phase {
                        case .active(let loc): if let item = nearestItem(to: loc.y, height: height), hoveredID != item.id { beginHover(item) }
                        case .ended: closePreview(immediately: false)
                        }
                    }
                    .frame(width: compactWidth, height: height).accessibilityHidden(true).zIndex(10)
                if railSpacing(height: height) < ContentRailMetrics.tickSpacing, items.count > 1 {
                    surface.gesture(DragGesture(minimumDistance: 0)
                        .updating($isScrubbing) { _, active, _ in active = true }
                        .onChanged { value in
                            if let item = scrubItem(value, height: height), item.id != hoveredID { beginHover(item) }
                        }
                        .onEnded { value in
                            if let item = scrubItem(value, height: height) { activate(item) }
                        })
                        .onChange(of: isScrubbing) { _, active in
                            if !active, previewID != nil { closePreview(immediately: true) }
                        }
                } else {
                    surface.gesture(SpatialTapGesture().onEnded { if let item = nearestItem(to: $0.location.y, height: height) { activate(item) } })
                }
            }
        }
        .frame(width: compactWidth, height: height).contentShape(Rectangle()).weiBeiOnExitCommand { focusedItemID = nil }
    }

    private func railSpacing(height: CGFloat) -> CGFloat {
        items.count > 1 ? min(ContentRailMetrics.tickSpacing, max(height - min(7, height / 2) * 2, 0) / CGFloat(items.count - 1)) : 0
    }
    private func railY(index: Int, height: CGFloat) -> CGFloat {
        guard items.count > 1 else { return height / 2 }
        let spacing = railSpacing(height: height)
        return (height - spacing * CGFloat(items.count - 1)) / 2 + CGFloat(min(max(index, 0), items.count - 1)) * spacing
    }
    private func nearestItem(to y: CGFloat, height: CGFloat) -> ContentRailItem? {
        guard items.count > 1 else { return items.first }
        let spacing = railSpacing(height: height)
        guard spacing > 0 else { return items[0] }
        return items[min(max(Int(((y - railY(index: 0, height: height)) / spacing).rounded()), 0), items.count - 1)]
    }
    private func scrubItem(_ value: DragGesture.Value, height: CGFloat) -> ContentRailItem? {
        guard let first = nearestItem(to: value.startLocation.y, height: height),
              let start = items.firstIndex(where: { $0.id == first.id }),
              let index = ContentRailPolicy.scrubIndex(start: start, translation: value.translation.height, count: items.count) else { return nil }
        return items[index]
    }
    private func beginHover(_ item: ContentRailItem) {
        hoveredID = item.id
        if previewID != item.id { withAnimation(reduceMotion ? nil : WeiBeiMotion.visibility(true)) { previewID = item.id } }
        onHover(item)
    }
    private func closePreview(immediately: Bool) {
        hoveredID = nil
        if immediately { previewID = nil } else { withAnimation(reduceMotion ? nil : WeiBeiMotion.visibility(false)) { previewID = nil } }
        onHover(nil)
    }
    private func activate(_ item: ContentRailItem) {
        closePreview(immediately: true)
        onActivate(item)
    }
}

private struct ContentRailPreviewCard: View {
    let label: String
    let item: ContentRailItem
    let appearanceMode: WeiBeiAppearanceMode
    let width: CGFloat

    var body: some View {
        let showsImage = item.previewImage != nil && width >= ContentRailPolicy.previewImageMinimumWidth
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(alignment: .top, spacing: showsImage ? 12 : 0) {
            if showsImage, let image = item.previewImage {
                Image(weiBeiNativeImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 88, height: 112).clipped().accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(label).weiBeiText(9.5, weight: .semibold).tracking(0.7).foregroundStyle(WeiBeiTheme.accent.opacity(0.78)).lineLimit(1)
                Text(item.title).weiBeiText(13, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if !item.excerpt.isEmpty {
                    Text(item.excerpt).weiBeiText(12).lineSpacing(3).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(showsImage ? 3 : 4).frame(maxWidth: .infinity, alignment: .leading)
                }
                if !item.metadata.isEmpty {
                    Text(item.metadata).weiBeiText(10.5, weight: .medium, design: .monospaced).foregroundStyle(WeiBeiTheme.tertiaryInk).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12).frame(width: width, alignment: .leading).background(WeiBeiTheme.paperRaised)
        .overlay { shape.stroke(WeiBeiTheme.hairline.opacity(0.82), lineWidth: 1) }.clipShape(shape)
        .shadow(color: WeiBeiTheme.ink.opacity(appearanceMode.isDark ? 0.22 : 0.08), radius: 8, y: 4).accessibilityHidden(true)
    }
}

#if !targetEnvironment(macCatalyst)
private struct ContentRailFloatingPreviewBridge: NSViewRepresentable {
    let label: String
    let item: ContentRailItem?
    let appearanceMode: WeiBeiAppearanceMode
    let width: CGFloat
    let reduceMotion: Bool
    let motionPreference: WeiBeiMotionPreference

    func makeNSView(context: Context) -> AnchorView { AnchorView(frame: .zero) }
    static func dismantleNSView(_ view: AnchorView, coordinator: Void) { view.removePreview() }

    func updateNSView(_ view: AnchorView, context: Context) {
        guard let item else { return view.dismiss(reduceMotion: reduceMotion) }
        view.update(label: label, item: item, appearanceMode: appearanceMode, width: width, reduceMotion: reduceMotion, motionPreference: motionPreference)
    }

    final class AnchorView: NSView {
        private var hostingView: ContentRailPassthroughHostingView?
        private var updateGen = 0, dismissGen = 0, isDismissing = false

        func update(label: String, item: ContentRailItem, appearanceMode: WeiBeiAppearanceMode, width: CGFloat, reduceMotion: Bool, motionPreference: WeiBeiMotionPreference) {
            (updateGen, dismissGen) = (updateGen + 1, dismissGen + 1)
            let gen = updateGen
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.updateGen, let contentView = self.window?.contentView, let container = contentView.superview else { return }
                let card = AnyView(ContentRailPreviewCard(label: label, item: item, appearanceMode: appearanceMode, width: width)
                    .preferredColorScheme(appearanceMode.colorScheme).weiBeiMotionScoped(preference: motionPreference))
                let hosting = self.hostingView ?? {
                    let v = ContentRailPassthroughHostingView(rootView: card)
                    v.wantsLayer = true
                    v.layer?.backgroundColor = NSColor.clear.cgColor
                    v.layer?.zPosition = 1_000
                    self.hostingView = v
                    return v
                }()
                hosting.rootView = card
                let isNew = hosting.superview !== container, isReturning = self.isDismissing
                self.isDismissing = false
                if isNew {
                    hosting.removeFromSuperview()
                    hosting.alphaValue = 0
                    container.addSubview(hosting, positioned: .above, relativeTo: contentView)
                } else if isReturning {
                    let current = hosting.layer?.presentation()?.opacity ?? Float(hosting.alphaValue)
                    hosting.layer?.removeAnimation(forKey: "opacity")
                    hosting.alphaValue = CGFloat(current)
                }
                hosting.frame.size = NSSize(width: width, height: max(132, hosting.fittingSize.height))
                let anchor = self.convert(NSPoint(x: self.bounds.midX, y: self.bounds.midY), to: container), inset: CGFloat = 8
                hosting.frame.origin = NSPoint(
                    x: min(max(anchor.x + 4, inset), max(inset, container.bounds.maxX - hosting.frame.width - inset)),
                    y: min(max(anchor.y - hosting.frame.height / 2, inset), max(inset, container.bounds.maxY - hosting.frame.height - inset))
                )
                if isNew || isReturning {
                    self.fade(hosting, to: 1, duration: reduceMotion ? WeiBeiMotionTokens.durationSmExit : WeiBeiMotionTokens.durationSm, curve: WeiBeiMotionTokens.easeOut)
                }
            }
        }

        func dismiss(reduceMotion: Bool) {
            updateGen += 1
            guard !isDismissing, let hosting = hostingView else { return }
            dismissGen += 1
            let gen = dismissGen
            isDismissing = true
            fade(hosting, to: 0, duration: WeiBeiMotionTokens.durationSmExit, curve: reduceMotion ? WeiBeiMotionTokens.easeOut : WeiBeiMotionTokens.easeIn) { [weak self, weak hosting] in
                if let self, let hosting, self.dismissGen == gen, self.hostingView === hosting { self.removePreview() }
            }
        }

        func removePreview() {
            (updateGen, dismissGen, isDismissing) = (updateGen + 1, dismissGen + 1, false)
            hostingView?.removeFromSuperview()
            hostingView = nil
        }

        private func fade(_ view: NSView, to alpha: CGFloat, duration: TimeInterval, curve: WeiBeiMotionTokens.Cubic, completion: (() -> Void)? = nil) {
            NSAnimationContext.runAnimationGroup({ ctx in
                (ctx.duration, ctx.timingFunction) = (duration, curve.mediaTiming)
                view.animator().alphaValue = alpha
            }, completionHandler: completion)
        }
    }
}

private final class ContentRailPassthroughHostingView: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var mouseDownCanMoveWindow: Bool { false }
}
#else
private struct ContentRailFloatingPreviewBridge: UIViewRepresentable {
    let label: String
    let item: ContentRailItem?
    let appearanceMode: WeiBeiAppearanceMode
    let width: CGFloat
    let reduceMotion: Bool
    let motionPreference: WeiBeiMotionPreference

    final class AnchorView: UIView {
        var host: CatalystHostingView?
        var generation = 0
        func dismiss() {
            host?.removeFromSuperview()
            host = nil
        }
    }

    func makeUIView(context: Context) -> AnchorView { AnchorView() }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.generation += 1
        let gen = view.generation
        guard let item else { return view.dismiss() }
        DispatchQueue.main.async { [weak view] in
            guard let view, gen == view.generation, let parent = view.window?.rootViewController?.view else { return }
            let root = ContentRailPreviewCard(label: label, item: item, appearanceMode: appearanceMode, width: width).weiBeiMotionScoped(preference: motionPreference)
            let host = view.host ?? {
                let created = CatalystHostingView(root)
                created.isUserInteractionEnabled = false
                view.host = created
                parent.addSubview(created)
                return created
            }()
            host.controller.rootView = AnyView(root)
            let size = host.controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)), anchor = view.convert(view.bounds, to: parent)
            host.frame = CGRect(x: min(max(8, anchor.maxX + 12), parent.bounds.width - width - 8),
                                y: min(max(8, anchor.midY - size.height / 2), max(8, parent.bounds.height - size.height - 8)),
                                width: width, height: size.height)
        }
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Void) {
        view.generation += 1
        view.dismiss()
    }
}
#endif
