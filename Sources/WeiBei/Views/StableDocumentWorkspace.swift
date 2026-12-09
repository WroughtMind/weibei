#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import QuartzCore
import SwiftUI
import WeiBeiCore

extension Notification.Name {
    static let weiBeiDocumentDividerDragBegan = Notification.Name("WeiBeiDocumentDividerDragBegan")
    static let weiBeiDocumentDividerDragEnded = Notification.Name("WeiBeiDocumentDividerDragEnded")
}

#if !targetEnvironment(macCatalyst)
struct StableDocumentWorkspace: NSViewRepresentable {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Binding var firstSplit: CGFloat
    @Binding var secondSplit: CGFloat
    @Binding var halfSplit: CGFloat
    let registry: PersistentPaneHostRegistry
    let normalizedOrder, visibleOrder: [WorkspacePaneRole]
    let draggedRole: WorkspacePaneRole?
    let reorderReleaseVelocity: CGFloat?
    let expansionRequest: PaneExpansionRequest?
    let appearanceMode: WeiBeiAppearanceMode
    let onFramesChange: ([WorkspacePaneRole], [CGRect]) -> Void
    let onExpansionRequestHandled: (UUID) -> Void

    func makeCoordinator() -> StableDocumentSplitCoordinator {
        StableDocumentSplitCoordinator(firstSplit: $firstSplit, secondSplit: $secondSplit, halfSplit: $halfSplit)
    }

    func makeNSView(context: Context) -> StableDocumentSplitView {
        let splitView = StableDocumentSplitView()
        let roleHosts = Dictionary(uniqueKeysWithValues: WorkspacePaneRole.allCases.map {
            ($0, nativeHost(PersistentPaneHost(role: $0, registry: registry), id: "stable-document-slot-\($0.rawValue)", includeReorder: true))
        })
        splitView.install(roleHosts: roleHosts, emptyHost: nativeHost(EmptyWorkspaceLauncherView(), id: "stable-document-empty-workspace", includeReorder: false))
        context.coordinator.install(in: splitView)
        updateNSView(splitView, context: context)
        return splitView
    }

    func updateNSView(_ splitView: StableDocumentSplitView, context: Context) {
        let c = context.coordinator
        (c.firstSplit, c.secondSplit, c.halfSplit) = ($firstSplit, $secondSplit, $halfSplit)
        (c.onFramesChange, c.onExpansionRequestHandled, c.reduceMotion) = (onFramesChange, onExpansionRequestHandled, reduceMotion)
        splitView.setReduceMotion(reduceMotion)
        c.update(
            state: StableDocumentLayoutState(
                normalizedOrder: WorkspacePaneRole.normalized(normalizedOrder), visibleOrder: visibleOrder,
                firstSplit: firstSplit, secondSplit: secondSplit, halfSplit: halfSplit
            ),
            draggedRole: draggedRole, reorderReleaseVelocity: reorderReleaseVelocity,
            expansionRequest: expansionRequest, in: splitView
        )
        let cgPaper = WeiBeiNativePalette.paper(for: appearanceMode).cgColor
        for view in [splitView as NSView?, splitView.emptyHost].compactMap({ $0 }) {
            view.wantsLayer = true
            view.layer?.backgroundColor = cgPaper
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StableDocumentSplitView, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite, w >= 0, h >= 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    static func dismantleNSView(_ splitView: StableDocumentSplitView, coordinator: StableDocumentSplitCoordinator) { coordinator.stop(in: splitView) }

    private func nativeHost<Content: View>(_ content: Content, id: String, includeReorder: Bool) -> NSHostingView<AnyView> {
        let base = content.environmentObject(store).environmentObject(store.paneState)
            .environmentObject(store.interaction).environmentObject(store.libraryDrawer)
        let root = includeReorder ? AnyView(base.environmentObject(store.threePaneReorder).weiBeiMotionScoped()) : AnyView(base.weiBeiMotionScoped())
        let host = NSHostingView(rootView: root)
        host.identifier = NSUserInterfaceItemIdentifier(id)
        (host.translatesAutoresizingMaskIntoConstraints, host.autoresizingMask, host.sizingOptions, host.wantsLayer) = (true, [], [], true)
        host.setContentHuggingPriority(.defaultLow, for: .horizontal)
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        host.layer?.masksToBounds = true
        return host
    }
}
#endif

struct StableDocumentLayoutState: Equatable {
    let normalizedOrder, visibleOrder: [WorkspacePaneRole]
    let firstSplit, secondSplit, halfSplit: CGFloat

    func hasSameStructure(as other: Self) -> Bool {
        normalizedOrder == other.normalizedOrder && visibleOrder == other.visibleOrder
    }
    func hasSameStoredRatios(as other: Self) -> Bool {
        abs(firstSplit - other.firstSplit) < 0.001 && abs(secondSplit - other.secondSplit) < 0.001 && abs(halfSplit - other.halfSplit) < 0.001
    }
}

#if !targetEnvironment(macCatalyst)
final class StableDocumentSplitView: NSView {
    fileprivate var roleHosts: [WorkspacePaneRole: NSHostingView<AnyView>] = [:]
    fileprivate var emptyHost: NSHostingView<AnyView>?
    fileprivate let dividerViews = [StableDocumentDividerView(), StableDocumentDividerView()]
    fileprivate weak var coordinator: StableDocumentSplitCoordinator?
    override var isFlipped: Bool { true }

    func install(roleHosts: [WorkspacePaneRole: NSHostingView<AnyView>], emptyHost: NSHostingView<AnyView>) {
        precondition(roleHosts.count == WorkspacePaneRole.allCases.count)
        (autoresizesSubviews, wantsLayer, self.roleHosts, self.emptyHost) = (false, true, roleHosts, emptyHost)
        layer?.masksToBounds = true
        addSubview(emptyHost)
        for view in WorkspacePaneRole.defaultThreePaneOrder.compactMap({ roleHosts[$0] as NSView? }) + dividerViews {
            view.isHidden = true
            addSubview(view)
        }
        assertStableOwnership()
    }

    func setReduceMotion(_ reduce: Bool) { dividerViews.forEach { if $0.reduceMotion != reduce { $0.reduceMotion = reduce } } }

    func assertStableOwnership() {
        assert(emptyHost?.superview === self && roleHosts.values.allSatisfy { $0.superview === self } && dividerViews.allSatisfy { $0.superview === self })
    }

    override func layout() {
        super.layout()
        window?.invalidateCursorRects(for: self)
        for divider in dividerViews where !divider.isHidden { window?.invalidateCursorRects(for: divider) }
        coordinator?.containerDidLayout(self)
    }
}

private final class StableDocumentDividerView: NSView {
    var onDragStart: (() -> Void)?, onDragChange: ((CGFloat) -> Void)?, onDragEnd: ((CGFloat) -> Void)?, onEqualize: (() -> Void)?
    var skipSnap = false
    var reduceMotion = false { didSet { if reduceMotion { updateAccentLine() } } }

    private var dragStartX: CGFloat?, didDrag = false
    private let accentLayer = CALayer()
    private var isHovering = false { didSet { if oldValue != isHovering { updateAccentLine() } } }
    private var isPressed = false { didSet { if oldValue != isPressed { updateAccentLine() } } }
    private var lineRect: CGRect { CGRect(x: bounds.midX - 0.5, y: 14, width: 1, height: max(0, bounds.height - 28)) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let tip = "双击均分相邻两栏；按住 Option 松手可跳过吸附。"
        setAccessibilityRole(.splitter)
        setAccessibilityHelp(tip)
        (toolTip, wantsLayer, accentLayer.opacity) = (tip, true, 0)
        layer?.addSublayer(accentLayer)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        accentLayer.frame = lineRect
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        updateAccentLine()
    }
    override func draw(_ dirtyRect: NSRect) {
        WeiBeiNativePalette.dividerFill().setFill()
        bounds.fill()
        WeiBeiNativePalette.dividerLine().setFill()
        lineRect.fill()
    }
    override func mouseEntered(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
        isHovering = true
    }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseDown(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
        isPressed = true
        if event.clickCount == 2 { onEqualize?() } else { dragStartX = event.locationInWindow.x }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let dragStartX else { return }
        if !didDrag {
            onDragStart?()
            didDrag = true
        }
        onDragChange?(event.locationInWindow.x - dragStartX)
    }
    override func mouseUp(with event: NSEvent) {
        (dragStartX, isPressed, skipSnap) = (nil, false, event.modifierFlags.contains(.option))
        if didDrag { onDragEnd?(0) }
        didDrag = false
    }

    private func updateAccentLine() {
        let target: Float = isPressed ? 1 : (isHovering ? 0.55 : 0)
        accentLayer.backgroundColor = WeiBeiNativePalette.accent().cgColor
        guard accentLayer.opacity != target else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        (anim.fromValue, anim.toValue, anim.duration, anim.timingFunction) =
            (accentLayer.presentation()?.opacity ?? accentLayer.opacity, target, WeiBeiMotionTokens.durationControl, WeiBeiMotionTokens.easeOut.mediaTiming)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        accentLayer.opacity = target
        CATransaction.commit()
        accentLayer.add(anim, forKey: "weiBeiAccentOpacity")
    }
}
#endif

final class StableDocumentSplitCoordinator {
    var firstSplit, secondSplit, halfSplit: Binding<CGFloat>
    var onFramesChange: (([WorkspacePaneRole], [CGRect]) -> Void)?
    var onExpansionRequestHandled: ((UUID) -> Void)?
    var reduceMotion = false

    private var desiredState, appliedState, pendingState: StableDocumentLayoutState?
    private var displayedVisibleOrder: [WorkspacePaneRole] = [], recentReadableWidths: [WorkspacePaneRole: CGFloat] = [:]
    private var lastContainerSize = CGSize.zero, dividerDrag: (index: Int, baseWidths: [CGFloat])?
    private var isAnimatingLayout = false, isDraggingDivider = false, isWritingStoredRatios = false
    private var pendingExpansionRequest: PaneExpansionRequest?, handledExpansionRequestID: UUID?
    private var animationSequence = 0, activeAnimationToken: Int?, previousDraggedRole: WorkspacePaneRole?

    private let dividerWidth: CGFloat = 10, railWidth = ContentRailMetrics.railOnlyWidth
    private let readableThreshold = ContentRailMetrics.readableWidth, defaultReadable = ContentRailMetrics.defaultReadableWidth
    private let layoutDuration = WeiBeiMotion.layoutDuration

    init(firstSplit: Binding<CGFloat>, secondSplit: Binding<CGFloat>, halfSplit: Binding<CGFloat>) {
        (self.firstSplit, self.secondSplit, self.halfSplit) = (firstSplit, secondSplit, halfSplit)
    }

    func install(in splitView: StableDocumentSplitView) {
        splitView.coordinator = self
        for (i, divider) in splitView.dividerViews.enumerated() {
            divider.onDragStart = { [weak self, weak splitView] in if let self, let splitView { self.beginDividerDrag(index: i, in: splitView) } }
            divider.onDragChange = { [weak self, weak splitView] d in if let self, let splitView { self.updateDividerDrag(delta: d, in: splitView) } }
            divider.onDragEnd = { [weak self, weak splitView, weak divider] v in
                if let self, let splitView { self.endDividerDrag(in: splitView, skipSnap: divider?.skipSnap ?? false, releaseVelocity: v) }
            }
            divider.onEqualize = { [weak self, weak splitView] in
                guard let self, let splitView, !self.isDraggingDivider else { return }
                self.beginDividerDrag(index: i, in: splitView)
                self.endDividerDrag(in: splitView, equalize: true)
            }
        }
    }

    func stop(in splitView: StableDocumentSplitView) {
        if isDraggingDivider {
            (dividerDrag, isDraggingDivider) = (nil, false)
            NotificationCenter.default.post(name: .weiBeiDocumentDividerDragEnded, object: splitView)
        }
        splitView.coordinator = nil
        for d in splitView.dividerViews { (d.onDragStart, d.onDragChange, d.onDragEnd, d.onEqualize) = (nil, nil, nil, nil) }
    }

    func update(
        state: StableDocumentLayoutState, draggedRole: WorkspacePaneRole?,
        reorderReleaseVelocity: CGFloat? = nil, expansionRequest: PaneExpansionRequest?, in splitView: StableDocumentSplitView
    ) {
        splitView.assertStableOwnership()
        desiredState = state
        let finishedReorder = previousDraggedRole != nil && draggedRole == nil
        previousDraggedRole = draggedRole
        for (role, host) in splitView.roleHosts { host.paneOpacity = role == draggedRole ? 0.08 : 1 }
        if let expansionRequest, expansionRequest.id != handledExpansionRequestID { pendingExpansionRequest = expansionRequest }
        guard splitView.bounds.width > 0, splitView.bounds.height > 0 else { return splitView.requestPaneLayout() }
        if isDraggingDivider { return pendingState = state }
        if let appliedState {
            if !state.hasSameStructure(as: appliedState) {
                pendingState = nil
                let velocity = finishedReorder && state.normalizedOrder != appliedState.normalizedOrder ? (reorderReleaseVelocity ?? 0) : nil
                return apply(state: state, in: splitView, animated: true, preserveCurrentWidths: true, releaseVelocity: velocity)
            }
            if isAnimatingLayout { pendingState = state }
            else if isWritingStoredRatios { self.appliedState = state }
            else if !state.hasSameStoredRatios(as: appliedState) { apply(state: state, in: splitView, animated: false, preserveCurrentWidths: false) }
        } else {
            apply(state: state, in: splitView, animated: false, preserveCurrentWidths: false)
        }
        handlePendingExpansionRequest(in: splitView)
    }

    func containerDidLayout(_ splitView: StableDocumentSplitView) {
        let size = splitView.bounds.size
        guard size.width > 0, size.height > 0, !isAnimatingLayout, !isDraggingDivider,
              appliedState == nil || abs(size.width - lastContainerSize.width) > 0.5 || abs(size.height - lastContainerSize.height) > 0.5,
              let state = desiredState else { return }
        apply(state: state, in: splitView, animated: false, preserveCurrentWidths: appliedState != nil)
        handlePendingExpansionRequest(in: splitView)
    }

    private func apply(
        state: StableDocumentLayoutState, in splitView: StableDocumentSplitView,
        animated: Bool, preserveCurrentWidths: Bool, releaseVelocity: CGFloat? = nil
    ) {
        let visibleOrder = state.visibleOrder.filter { state.normalizedOrder.contains($0) }
        let widths = paneWidths(for: visibleOrder, state: state, in: splitView, preserveCurrentWidths: preserveCurrentWidths)
        let (targetFrames, targetDividers) = layoutGeometry(order: visibleOrder, widths: widths, size: splitView.bounds.size)
        let container = CGRect(origin: .zero, size: splitView.bounds.size)
        var allFrames = targetFrames
        for role in state.normalizedOrder where targetFrames[role] == nil {
            allFrames[role] = PaneSeatMotion.closingFrame(for: role, current: splitView.roleHosts[role]?.frame, container: container)
        }
        let previousVisible = Set(displayedVisibleOrder), nextVisible = Set(visibleOrder)
        let activePrev = isAnimatingLayout ? Set(splitView.roleHosts.compactMap { $1.isHidden ? nil : $0 }) : previousVisible
        for role in activePrev.union(nextVisible) {
            guard let host = splitView.roleHosts[role] else { continue }
            if nextVisible.contains(role), !activePrev.contains(role), let target = allFrames[role] {
                host.frame = PaneSeatMotion.openingFrame(for: role, target: target)
            }
            host.isHidden = false
            if nextVisible.contains(role) { host.paneOpacity = 1 }
        }
        if nextVisible.isEmpty, let empty = splitView.emptyHost {
            (empty.isHidden, empty.paneOpacity) = (false, activePrev.isEmpty ? 1 : 0)
        }
        for (i, d) in splitView.dividerViews.enumerated() where targetDividers.indices.contains(i) && d.isHidden {
            (d.frame, d.paneOpacity, d.isHidden) = (CGRect(x: targetDividers[i].minX, y: 0, width: 0, height: targetDividers[i].height), 0, false)
        }
        (displayedVisibleOrder, appliedState, lastContainerSize) = (visibleOrder, state, splitView.bounds.size)
        let emptyTarget: CGFloat = visibleOrder.isEmpty ? 1 : 0

        guard animated && !reduceMotion else {
            cancelActiveAnimation()
            let emptyAlpha = splitView.emptyHost?.paneOpacity ?? 0
            applyFrames(roles: allFrames, dividers: targetDividers, emptyOpacity: emptyTarget, in: splitView)
            finishLayout(state: state, in: splitView, saveRatios: animated)
            if animated, visibleOrder.isEmpty != previousVisible.isEmpty, let empty = splitView.emptyHost {
                (empty.isHidden, empty.paneOpacity) = (false, previousVisible.isEmpty ? 1 : emptyAlpha)
                animatePaneLayout(duration: WeiBeiMotionTokens.durationSmExit, curve: WeiBeiMotionTokens.easeOut, changes: {
                    empty.setPane(frame: empty.frame, opacity: emptyTarget, animated: true)
                }, completion: { [weak self, weak splitView] in
                    if let self, self.displayedVisibleOrder.isEmpty == (emptyTarget == 1) { splitView?.emptyHost?.isHidden = emptyTarget == 0 }
                })
            }
            return
        }

        runTrackedAnimation(duration: releaseVelocity == nil ? layoutDuration : WeiBeiMotion.settleDuration, releaseVelocity: releaseVelocity, changes: {
            self.applyFrames(roles: allFrames, dividers: targetDividers, emptyOpacity: emptyTarget, animated: true, in: splitView)
        }) { [weak self, weak splitView] in
            guard let self, let splitView else { return }
            self.applyFrames(roles: allFrames, dividers: targetDividers, emptyOpacity: emptyTarget, in: splitView)
            self.finishLayout(state: state, in: splitView, saveRatios: true)
            self.applyPendingWork(in: splitView)
        }
    }

    private func paneWidths(for visibleOrder: [WorkspacePaneRole], state: StableDocumentLayoutState, in splitView: StableDocumentSplitView, preserveCurrentWidths: Bool) -> [CGFloat] {
        let count = visibleOrder.count
        guard count > 0 else { return [] }
        let usable = max(splitView.bounds.width - CGFloat(count - 1) * dividerWidth, 1)
        if count == 1 { return [usable] }
        if preserveCurrentWidths, appliedState != nil {
            if displayedVisibleOrder.isEmpty { return equalPaneWidths(count: count, total: usable) }
            let liveWidth: (WorkspacePaneRole) -> CGFloat? = {
                guard self.displayedVisibleOrder.contains($0), let w = splitView.roleHosts[$0]?.frame.width, w > 0.5 else { return nil }
                return w
            }
            if count > displayedVisibleOrder.count {
                let share = usable / CGFloat(count), existing = visibleOrder.compactMap(liveWidth), existingTotal = existing.reduce(0, +)
                let budget = max(0, usable - share * CGFloat(count - existing.count))
                return normalizedWidths(visibleOrder.map { liveWidth($0).flatMap { existingTotal > 0.5 ? budget * $0 / existingTotal : nil } ?? share }, total: usable)
            }
            return normalizedWidths(visibleOrder.map { liveWidth($0) ?? recentReadableWidths[$0] ?? defaultReadable }, total: usable)
        }
        if displayedVisibleOrder.isEmpty || displayedVisibleOrder.count != count { return equalPaneWidths(count: count, total: usable) }
        let minW = minimumPaneWidth(total: usable, count: count)
        if count == 2 {
            let w0 = clamped(state.halfSplit * usable, min: minW, max: usable - minW)
            return [w0, usable - w0]
        }
        let w0 = clamped(state.firstSplit * usable, min: minW, max: usable - 2 * minW)
        let w1 = clamped((state.secondSplit - state.firstSplit) * usable, min: minW, max: usable - w0 - minW)
        return [w0, w1, max(minW, usable - w0 - w1)]
    }

    private func equalPaneWidths(count: Int, total: CGFloat) -> [CGFloat] {
        let base = (total / CGFloat(count) * 100).rounded(.down) / 100
        var widths = Array(repeating: max(0, base), count: count)
        if let last = widths.indices.last { widths[last] = max(0, total - base * CGFloat(count - 1)) }
        return widths
    }

    private func normalizedWidths(_ desired: [CGFloat], total: CGFloat, minimums: [CGFloat]? = nil) -> [CGFloat] {
        guard !desired.isEmpty else { return [] }
        let mins = minimums ?? Array(repeating: minimumPaneWidth(total: total, count: desired.count), count: desired.count)
        guard desired.count == mins.count else { return desired }
        let minTotal = mins.reduce(0, +)
        if minimums != nil, minTotal > total { return normalizedWidths(mins, total: total) }
        let extraAvail = max(0, total - minTotal), extras = zip(desired, mins).map { max(0, $0 - $1) }, extraTotal = extras.reduce(0, +)
        var result = zip(mins, extras).map { $0 + (extraTotal > 0.5 ? extraAvail * $1 / extraTotal : extraAvail / CGFloat(desired.count)) }
        if let last = result.indices.last { result[last] += total - result.reduce(0, +) }
        return result
    }

    private func minimumPaneWidth(total: CGFloat, count: Int) -> CGFloat { min(railWidth, total / CGFloat(max(count, 1))) }

    private func layoutGeometry(order: [WorkspacePaneRole], widths: [CGFloat], size: CGSize) -> ([WorkspacePaneRole: CGRect], [CGRect]) {
        var roles: [WorkspacePaneRole: CGRect] = [:], dividers: [CGRect] = [], x: CGFloat = 0
        for (i, role) in order.enumerated() {
            let w = widths.indices.contains(i) ? widths[i] : 0
            roles[role] = CGRect(x: x, y: 0, width: w, height: size.height)
            x += w
            if i < order.count - 1 {
                dividers.append(CGRect(x: x, y: 0, width: dividerWidth, height: size.height))
                x += dividerWidth
            }
        }
        return (roles, dividers)
    }

    private func applyFrames(roles: [WorkspacePaneRole: CGRect], dividers: [CGRect], emptyOpacity: CGFloat?, animated: Bool = false, in splitView: StableDocumentSplitView) {
        let prevAgentW = animated ? nil : splitView.roleHosts[.agent]?.frame.width
        for (role, frame) in roles { splitView.roleHosts[role]?.setPane(frame: frame, animated: animated) }
        if let prevAgentW, let agentHost = splitView.roleHosts[.agent], abs(prevAgentW - agentHost.frame.width) > 0.5 {
#if targetEnvironment(macCatalyst)
            agentHost.requestPaneLayout()
#else
            agentHost.layoutPaneNow()
#endif
        }
        for (i, d) in splitView.dividerViews.enumerated() {
            let target = dividers.indices.contains(i) ? dividers[i] : CGRect(x: dividers.last?.maxX ?? (i == 0 ? 0 : splitView.bounds.width), y: 0, width: 0, height: splitView.bounds.height)
            d.setPane(frame: target, opacity: dividers.indices.contains(i) ? 1 : 0, animated: animated)
        }
        if let emptyOpacity { splitView.emptyHost?.setPane(frame: splitView.bounds, opacity: emptyOpacity, animated: animated) }
    }

    private func cancelActiveAnimation() { (activeAnimationToken, isAnimatingLayout) = (nil, false) }

    private func currentWidths(in splitView: StableDocumentSplitView, presented: Bool = false) -> [CGFloat] {
        displayedVisibleOrder.compactMap { splitView.roleHosts[$0].map { presented ? $0.presentedPaneWidth : $0.frame.width } }
    }

    private func finishLayout(state: StableDocumentLayoutState, in splitView: StableDocumentSplitView, saveRatios: Bool) {
        splitView.assertStableOwnership()
        let visible = Set(displayedVisibleOrder)
        for role in WorkspacePaneRole.allCases {
            if let host = splitView.roleHosts[role] { (host.isHidden, host.paneOpacity) = (!visible.contains(role), 1) }
        }
        for (i, d) in splitView.dividerViews.enumerated() {
            let hidden = i >= max(0, displayedVisibleOrder.count - 1)
            (d.isHidden, d.paneOpacity) = (hidden, hidden ? 0 : 1)
        }
        if let empty = splitView.emptyHost { (empty.isHidden, empty.paneOpacity) = (!displayedVisibleOrder.isEmpty, displayedVisibleOrder.isEmpty ? 1 : 0) }
        captureReadableWidths(in: splitView)
        if saveRatios { persistRatios(in: splitView) }
        appliedState = StableDocumentLayoutState(normalizedOrder: state.normalizedOrder, visibleOrder: state.visibleOrder,
                                                 firstSplit: firstSplit.wrappedValue, secondSplit: secondSplit.wrappedValue, halfSplit: halfSplit.wrappedValue)
        reportFrames(in: splitView)
    }

    private func applyPendingWork(in splitView: StableDocumentSplitView) {
        if let pending = pendingState {
            pendingState = nil
            if let appliedState {
                if !pending.hasSameStructure(as: appliedState) { return apply(state: pending, in: splitView, animated: true, preserveCurrentWidths: true) }
                if !isWritingStoredRatios, !pending.hasSameStoredRatios(as: appliedState) { return apply(state: pending, in: splitView, animated: false, preserveCurrentWidths: false) }
            }
        }
        handlePendingExpansionRequest(in: splitView)
        splitView.requestPaneLayout()
    }

    private func settleInteraction(in splitView: StableDocumentSplitView, persist: Bool) {
        captureReadableWidths(in: splitView)
        if persist { persistRatios(in: splitView) }
        reportFrames(in: splitView)
        applyPendingWork(in: splitView)
    }

    private func beginDividerDrag(index: Int, in splitView: StableDocumentSplitView) {
        guard displayedVisibleOrder.count > index + 1 else { return }
        var widths = currentWidths(in: splitView, presented: isAnimatingLayout)
        guard widths.count == displayedVisibleOrder.count else { return }
        if isAnimatingLayout {
            cancelActiveAnimation()
            widths = normalizedWidths(widths, total: splitView.bounds.width - CGFloat(widths.count - 1) * dividerWidth)
            splitView.roleHosts.values.forEach { $0.stopPaneAnimation() }
            splitView.dividerViews.forEach { $0.stopPaneAnimation() }
            applyVisibleWidthsImmediately(widths, in: splitView)
            if let appliedState { finishLayout(state: appliedState, in: splitView, saveRatios: false) }
        }
        captureReadableWidths(in: splitView)
        (dividerDrag, isDraggingDivider) = ((index, widths), true)
        NotificationCenter.default.post(name: .weiBeiDocumentDividerDragBegan, object: splitView)
    }

    private func updateDividerDrag(delta: CGFloat, in splitView: StableDocumentSplitView) {
        guard let drag = dividerDrag else { return }
        var widths = drag.baseWidths
        let combined = widths[drag.index] + widths[drag.index + 1], minW = minimumPaneWidth(total: combined, count: 2)
        let left = clamped(widths[drag.index] + delta, min: minW, max: combined - minW)
        (widths[drag.index], widths[drag.index + 1]) = (left, combined - left)
        applyVisibleWidthsImmediately(widths, in: splitView)
    }

    private func endDividerDrag(in splitView: StableDocumentSplitView, equalize: Bool = false, skipSnap: Bool = false, releaseVelocity: CGFloat = 0) {
        guard let drag = dividerDrag else { return }
        (dividerDrag, isDraggingDivider) = (nil, false)
        defer { NotificationCenter.default.post(name: .weiBeiDocumentDividerDragEnded, object: splitView) }
        let widths = currentWidths(in: splitView)
        let snapped = ContentRailPolicy.dividerWidths(widths, divider: drag.index, equalize: equalize, skipSnap: skipSnap)
        let settle = { [weak self, weak splitView] in if let self, let splitView { self.settleInteraction(in: splitView, persist: true) } }
        guard zip(widths, snapped).contains(where: { abs($0 - $1) > 0.5 }) else { return settle() }
        let dist = snapped[drag.index] - widths[drag.index]
        animateVisibleWidths(snapped, duration: equalize ? layoutDuration : WeiBeiMotion.settleDuration,
                             releaseVelocity: equalize ? nil : (dist == 0 ? 0 : releaseVelocity / dist), in: splitView, completion: settle)
    }

    private func applyVisibleWidthsImmediately(_ widths: [CGFloat], in splitView: StableDocumentSplitView) {
        let (roles, dividers) = layoutGeometry(order: displayedVisibleOrder, widths: widths, size: splitView.bounds.size)
        applyFrames(roles: roles, dividers: dividers, emptyOpacity: nil, in: splitView)
        reportFrames(in: splitView)
    }

    private func animateVisibleWidths(_ widths: [CGFloat], duration: TimeInterval, releaseVelocity: CGFloat? = nil, in splitView: StableDocumentSplitView, completion: @escaping () -> Void) {
        guard !reduceMotion else {
            applyVisibleWidthsImmediately(widths, in: splitView)
            return completion()
        }
        let (roles, dividers) = layoutGeometry(order: displayedVisibleOrder, widths: widths, size: splitView.bounds.size)
        let interrupted = isAnimatingLayout
        runTrackedAnimation(duration: duration, releaseVelocity: releaseVelocity, changes: {
            self.applyFrames(roles: roles, dividers: dividers, emptyOpacity: nil, animated: true, in: splitView)
        }) { [weak self, weak splitView] in
            guard let self, let splitView else { return }
            self.applyVisibleWidthsImmediately(widths, in: splitView)
            if interrupted, let state = self.appliedState { self.finishLayout(state: state, in: splitView, saveRatios: false) }
            completion()
        }
    }

    private func runTrackedAnimation(duration: TimeInterval, releaseVelocity: CGFloat?, changes: @escaping () -> Void, completion: @escaping () -> Void) {
        animationSequence += 1
        let token = animationSequence
        (activeAnimationToken, isAnimatingLayout) = (token, true)
        let finish = { [weak self] in
            guard let self, self.activeAnimationToken == token else { return }
            self.cancelActiveAnimation()
            completion()
        }
        animatePaneLayout(duration: duration, releaseVelocity: releaseVelocity, changes: changes, completion: finish)
#if !targetEnvironment(macCatalyst)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.25, execute: finish)
#endif
    }

    private func handlePendingExpansionRequest(in splitView: StableDocumentSplitView) {
        guard !isDraggingDivider, let request = pendingExpansionRequest, request.id != handledExpansionRequestID else { return }
        (pendingExpansionRequest, handledExpansionRequestID) = (nil, request.id)
        defer { onExpansionRequestHandled?(request.id) }
        let widths = currentWidths(in: splitView)
        guard let idx = displayedVisibleOrder.firstIndex(of: request.role), widths.count == displayedVisibleOrder.count else { return }
        animateVisibleWidths(expandedWidths(widths, requestedIndex: idx, role: request.role), duration: layoutDuration, in: splitView) { [weak self, weak splitView] in
            if let self, let splitView { self.settleInteraction(in: splitView, persist: false) }
        }
    }

    private func expandedWidths(_ widths: [CGFloat], requestedIndex: Int, role: WorkspacePaneRole) -> [CGFloat] {
        guard widths.indices.contains(requestedIndex), displayedVisibleOrder.count == widths.count else { return widths }
        let total = widths.reduce(0, +), minW = minimumPaneWidth(total: total, count: widths.count), others = widths.indices.filter { $0 != requestedIndex }
        let otherMins = others.map { displayedVisibleOrder[$0] == .reader ? min(readableThreshold, max(minW, total - minW * CGFloat(widths.count - 1))) : minW }
        let maxReq = max(minW, total - otherMins.reduce(0, +))
        let requested = clamped(max(widths[requestedIndex], ContentRailPolicy.expansionWidth(recentWidth: recentReadableWidths[role])), min: min(readableThreshold, maxReq), max: maxReq)
        let allocated = normalizedWidths(others.map { widths[$0] }, total: max(0, total - requested), minimums: otherMins)
        var result = widths
        result[requestedIndex] = requested
        for (offset, index) in others.enumerated() { result[index] = allocated.indices.contains(offset) ? allocated[offset] : minW }
        return result
    }

    private func captureReadableWidths(in splitView: StableDocumentSplitView) {
        for role in displayedVisibleOrder where (splitView.roleHosts[role]?.frame.width ?? 0) >= readableThreshold {
            recentReadableWidths[role] = splitView.roleHosts[role]?.frame.width
        }
    }

    private func persistRatios(in splitView: StableDocumentSplitView) {
        let widths = currentWidths(in: splitView)
        guard widths.count == displayedVisibleOrder.count, widths.count >= 2 else { return }
        let usable = max(widths.reduce(0, +), 1)
        let ratio: (CGFloat) -> CGFloat = { self.clamped($0 / usable, min: 0, max: 1) }
        isWritingStoredRatios = true
        if widths.count == 2 { halfSplit.wrappedValue = ratio(widths[0]) }
        else { (firstSplit.wrappedValue, secondSplit.wrappedValue) = (ratio(widths[0]), ratio(widths[0] + widths[1])) }
        DispatchQueue.main.async { [weak self] in self?.isWritingStoredRatios = false }
    }

    private func reportFrames(in splitView: StableDocumentSplitView) {
        let order = displayedVisibleOrder, frames = order.compactMap { splitView.roleHosts[$0]?.frame }
        if frames.count == order.count { DispatchQueue.main.async { [weak self] in self?.onFramesChange?(order, frames) } }
    }

    private func clamped(_ value: CGFloat, min: CGFloat, max: CGFloat) -> CGFloat { Swift.min(Swift.max(value, min), Swift.max(min, max)) }
}

#if targetEnvironment(macCatalyst)
private extension UIView {
    var presentedPaneWidth: CGFloat { layer.presentation()?.bounds.width ?? bounds.width }
    var paneOpacity: CGFloat { get { alpha } set { alpha = newValue } }
    func stopPaneAnimation() { layer.removeAllAnimations() }
    func requestPaneLayout() { setNeedsLayout() }
    func setPane(frame: CGRect, opacity: CGFloat? = nil, animated: Bool) {
        self.frame = frame
        if let opacity { alpha = opacity }
    }
}
#else
private extension NSView {
    var presentedPaneWidth: CGFloat { layer?.presentation()?.bounds.width ?? bounds.width }
    var paneOpacity: CGFloat { get { alphaValue } set { alphaValue = newValue } }
    func stopPaneAnimation() { layer?.removeAllAnimations() }
    func requestPaneLayout() { needsLayout = true }
    func layoutPaneNow() { layoutSubtreeIfNeeded() }
    func setPane(frame: CGRect, opacity: CGFloat? = nil, animated: Bool) {
        if animated {
            animator().frame = frame
            if let opacity { animator().alphaValue = opacity }
        } else {
            self.frame = frame
            if let opacity { alphaValue = opacity }
        }
    }
}
#endif

private func animatePaneLayout(
    duration: TimeInterval, curve: WeiBeiMotionTokens.Cubic = WeiBeiMotionTokens.easeInOut,
    releaseVelocity: CGFloat? = nil, changes: @escaping () -> Void, completion: @escaping () -> Void
) {
#if targetEnvironment(macCatalyst)
    let timing: UIView.AnimationOptions = curve.x1 == WeiBeiMotionTokens.easeOut.x1 ? .curveEaseOut : .curveEaseInOut
    let options: UIView.AnimationOptions = [timing, .beginFromCurrentState, .allowUserInteraction]
    if let releaseVelocity {
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: releaseVelocity, options: options, animations: changes) { _ in completion() }
    } else {
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: changes) { _ in completion() }
    }
#else
    NSAnimationContext.runAnimationGroup({ context in
        context.duration = duration
        context.timingFunction = (releaseVelocity == nil ? curve : WeiBeiMotionTokens.easeOutStrong).mediaTiming
        context.allowsImplicitAnimation = true
        changes()
    }, completionHandler: completion)
#endif
}
