import Foundation
#if SWIFT_PACKAGE || targetEnvironment(macCatalyst)
import WeiBeiCore
#endif

enum ToolbarHoverTiming {
    static func delay(showing: Bool) -> Duration { showing ? .milliseconds(120) : .milliseconds(90) }
    static func duration(showing: Bool, reduceMotion: Bool = false) -> TimeInterval {
        reduceMotion ? WeiBeiMotionTokens.durationSmExit : (showing ? WeiBeiMotionTokens.durationSm : WeiBeiMotionTokens.durationControl)
    }
    static func curve(showing: Bool) -> WeiBeiMotionTokens.Cubic {
        showing ? WeiBeiMotionTokens.easeOutStrong : WeiBeiMotionTokens.easeOut
    }
}

#if !targetEnvironment(macCatalyst)
import AppKit

/// Windowed toolbar controls animate without changing the reading viewport or hit frames.
@MainActor
final class WorkspaceToolbarAutoHide {
    private static let opacityAnimation = "weibei.toolbar-opacity", navigationAnimation = "weibei.navigation-reveal"
    private struct Presentation {
        weak var view: NSView?
        let alpha: CGFloat
        let isWindowButton, installedLayer: Bool
    }

    let hoverRegion = WorkspaceToolbarHoverRegion()
    private(set) var controlsVisible = false
    var revealingUpdate = false {
        didSet {
            guard oldValue != revealingUpdate else { return }
            if revealingUpdate {
                hoverTask?.cancel()
                setVisible(true, animated: false)
            } else if !pointerInside { scheduleHover(false) }
        }
    }
    var reduceMotion: Bool { didSet { if reduceMotion, !oldValue, revealTask != nil { finishPendingWindowButtonReveal() } } }

    private weak var toolbar: NSToolbar?, window: NSWindow?, navigationView: NSView?
    private var presentations: [Presentation] = []
    private let unclippedAncestors = NSHashTable<NSView>.weakObjects()
    private var revealTask, hoverTask: Task<Void, Never>?
    private var inputMonitor: Any?
    private var navigationTravel: CGFloat = 0, fadingOutUntil: TimeInterval = 0
    private var delayingWindowButtons = false, pointerInside = false, keyboardFocused = false

    init(toolbar: NSToolbar, reduceMotion: Bool = false) {
        (self.toolbar, self.reduceMotion) = (toolbar, reduceMotion)
        hoverRegion.onHoverChange = { [weak self] in self?.setPointerInside($0) }
    }

    func refresh(in window: NSWindow) {
        let items = toolbar?.items.compactMap(\.view).filter { $0.window != nil } ?? []
        guard let toolbar, toolbar.isVisible, !window.styleMask.contains(.fullScreen),
              let host = items.first?.window, let root = host.contentView?.superview else {
            detach()
            return
        }
        self.window = window
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap(window.standardWindowButton).filter { $0.window === host }
        let hostItems = items.filter { $0.window === host }, attached = hostItems + buttons
        guard !attached.isEmpty else { return }

        let bounds = attached.reduce(NSRect.null) { $0.union($1.convert($1.bounds, to: root)) }
        let nativeH = host === window ? max(0, window.frame.height - window.contentLayoutRect.maxY) : 0
        let height = min(root.bounds.height, max(nativeH, root.isFlipped ? bounds.maxY - root.bounds.minY : root.bounds.maxY - bounds.minY))
        let region = NSRect(x: root.bounds.minX, y: root.isFlipped ? root.bounds.minY : root.bounds.maxY - height, width: root.bounds.width, height: height)

        let roots = hostItems.map { view -> NSView in
            var candidate = view
            while let parent = candidate.superview, parent !== root, parent !== host.contentView,
                  region.insetBy(dx: -1, dy: -1).contains(parent.convert(parent.bounds, to: root)),
                  !buttons.contains(where: { $0.isDescendant(of: parent) }) { candidate = parent }
            return candidate
        }
        let controls = roots.reduce(into: [NSView]()) { acc, v in
            if !acc.contains(where: { $0 === v }), !roots.contains(where: { $0 !== v && v.isDescendant(of: $0) }) { acc.append(v) }
        }
        if revealingUpdate && !controlsVisible { setVisible(true, animated: false) }
        replaceControls(controls + buttons, windowButtons: buttons)

        let nextNav = toolbar.items.first { $0.itemIdentifier.rawValue == "weibei.navigation" }?.view.flatMap { $0.window === host ? $0 : nil }
        if navigationView !== nextNav { finishPendingWindowButtonReveal { self.navigationView = nextNav } }
        navigationTravel = nextNav.flatMap { n in buttons.first.map { max(0, n.convert(n.bounds, to: root).minX - $0.convert($0.bounds, to: root).minX) } } ?? 0
        if hoverRegion.superview !== root {
            hoverRegion.removeFromSuperview()
            root.addSubview(hoverRegion, positioned: .above, relativeTo: nil)
        }
        if hoverRegion.frame != region { hoverRegion.frame = region }
        if inputMonitor == nil {
            inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown]) { [weak self] in self?.handleLocalEvent($0) ?? $0 }
        }
    }

    func setPointerInside(_ inside: Bool) {
        guard inside != pointerInside || keyboardFocused else { return }
        (pointerInside, keyboardFocused) = (inside, false)
        scheduleHover(inside)
    }

    func shouldDeliverMouseDown(at locationInWindow: NSPoint) -> Bool {
        let lightsWereHidden = !controlsVisible || delayingWindowButtons
        if !controlsVisible {
            hoverTask?.cancel()
            setVisible(true, animated: false)
        }
        return !lightsWereHidden || !presentations.contains { item in
            guard item.isWindowButton, let view = item.view else { return false }
            return view.bounds.contains(view.convert(locationInWindow, from: nil))
        }
    }

    func detach() {
        cancelReveal()
        hoverTask?.cancel()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        hoverRegion.removeFromSuperview()
        presentations.forEach(restore)
        presentations.removeAll()
        (navigationView, fadingOutUntil, hoverTask, inputMonitor, pointerInside, keyboardFocused, controlsVisible, window) = (nil, 0, nil, nil, false, false, false, nil)
    }

    private var hasToolbarFocus: Bool {
        guard let responder = hoverRegion.window?.firstResponder as? NSView else { return false }
        return presentations.contains { $0.view.map { responder === $0 || responder.isDescendant(of: $0) } ?? false }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard let eventWindow = event.window, eventWindow === window || eventWindow === hoverRegion.window else { return event }
        if event.type != .keyDown {
            guard let host = hoverRegion.window else { return event }
            let hostPoint = host.convertPoint(fromScreen: eventWindow.convertPoint(toScreen: event.locationInWindow))
            let inside = hoverRegion.bounds.contains(hoverRegion.convert(hostPoint, from: nil))
            setPointerInside(inside)
            let clicked = event.type == .leftMouseDown || event.type == .rightMouseDown
            if inside && clicked && !shouldDeliverMouseDown(at: hostPoint) { return nil }
            return event
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            keyboardFocused = hasToolbarFocus
            if keyboardFocused { setVisible(true, animated: false) } else if !pointerInside { scheduleHover(false) }
        }
        return event
    }

    private func scheduleHover(_ inside: Bool) {
        hoverTask?.cancel()
        guard !revealingUpdate, controlsVisible != inside else { return }
        if inside && CACurrentMediaTime() < fadingOutUntil {
            setVisible(true)
            return
        }
        let deadline = ContinuousClock.now + ToolbarHoverTiming.delay(showing: inside)
        hoverTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self, self.pointerInside == inside else { return }
            if !inside && self.keyboardFocused && self.hasToolbarFocus { return }
            self.setVisible(inside)
        }
    }

    private func replaceControls(_ controls: [NSView], windowButtons: [NSView]) {
        presentations.filter { item in !controls.contains { $0 === item.view } }.forEach(restore)
        presentations = controls.map { view in
            if let existing = presentations.first(where: { $0.view === view }) { return existing }
            let isButton = windowButtons.contains { $0 === view }, installedLayer = view.layer == nil && !view.wantsLayer
            let item = Presentation(view: view, alpha: view.alphaValue, isWindowButton: isButton, installedLayer: installedLayer)
            if installedLayer { view.wantsLayer = true }
            applyOpacity(controlsVisible && !(isButton && delayingWindowButtons) ? item.alpha : 0, to: item)
            return item
        }
    }

    private func setVisible(_ visible: Bool, animated: Bool = true) {
        guard controlsVisible != visible || !animated else { return }
        controlsVisible = visible
        cancelReveal()
        guard animated else {
            for item in presentations {
                item.view?.layer?.removeAnimation(forKey: Self.opacityAnimation)
                applyOpacity(visible ? item.alpha : 0, to: item)
            }
            return
        }
        if !visible {
            fadingOutUntil = CACurrentMediaTime() + ToolbarHoverTiming.duration(showing: false, reduceMotion: reduceMotion)
            fade(presentations, visible: false)
            return
        }
        guard !reduceMotion, CACurrentMediaTime() >= fadingOutUntil, beginNavigationSlide() else {
            fade(presentations, visible: true)
            return
        }
        delayingWindowButtons = true
        fade(presentations.filter { !$0.isWindowButton }, visible: true)
        let delay = WeiBeiMotionTokens.durationSm - WeiBeiMotionTokens.durationControl
        revealTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            delayingWindowButtons = false
            fade(presentations.filter(\.isWindowButton), visible: true)
            try? await Task.sleep(for: .seconds(WeiBeiMotionTokens.durationSmExit - delay))
            if !Task.isCancelled { cancelReveal() }
        }
    }

    private func finishPendingWindowButtonReveal(_ update: (() -> Void)? = nil) {
        let wasDelaying = delayingWindowButtons
        cancelReveal()
        update?()
        if wasDelaying { fade(presentations.filter(\.isWindowButton), visible: true) }
    }
    private static func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
    private static func makeAnimation(keyPath: String, from: Any, to: Any, duration: TimeInterval, curve: WeiBeiMotionTokens.Cubic, additive: Bool = false) -> CABasicAnimation {
        let anim = CABasicAnimation(keyPath: keyPath)
        (anim.fromValue, anim.toValue, anim.duration, anim.isAdditive) = (from, to, duration, additive)
        anim.timingFunction = CAMediaTimingFunction(controlPoints: Float(curve.x1), Float(curve.y1), Float(curve.x2), Float(curve.y2))
        return anim
    }
    private func fade(_ items: [Presentation], visible: Bool) {
        let curve = ToolbarHoverTiming.curve(showing: visible), duration = ToolbarHoverTiming.duration(showing: visible, reduceMotion: reduceMotion)
        Self.withoutActions {
            for item in items {
                guard let view = item.view else { continue }
                let target = visible ? item.alpha : 0
                let current = view.layer?.presentation()?.opacity ?? (item.isWindowButton ? view.layer?.opacity : nil) ?? Float(view.alphaValue)
                applyOpacity(target, to: item)
                view.layer?.add(Self.makeAnimation(keyPath: "opacity", from: current, to: Float(target), duration: duration, curve: curve), forKey: Self.opacityAnimation)
            }
        }
    }
    private func applyOpacity(_ alpha: CGFloat, to item: Presentation) {
        guard let view = item.view else { return }
        if item.isWindowButton { Self.withoutActions { view.layer?.opacity = Float(alpha) } } else { view.alphaValue = alpha }
    }
    private func restore(_ item: Presentation) {
        guard let view = item.view else { return }
        view.layer?.removeAnimation(forKey: Self.opacityAnimation)
        applyOpacity(item.alpha, to: item)
        if item.installedLayer { view.wantsLayer = false }
    }
    private func beginNavigationSlide() -> Bool {
        guard let navigationView, navigationTravel > 0, let root = hoverRegion.superview, let host = navigationView.window else { return false }
        if navigationView.layer == nil { navigationView.wantsLayer = true }
        guard let layer = navigationView.layer else { return false }
        var ancestor = navigationView.superview
        while let view = ancestor, view !== root, view !== host.contentView,
              hoverRegion.frame.insetBy(dx: -1, dy: -1).contains(view.convert(view.bounds, to: root)) {
            if view.clipsToBounds {
                view.clipsToBounds = false
                unclippedAncestors.add(view)
            }
            ancestor = view.superview
        }
        layer.add(Self.makeAnimation(keyPath: "transform.translation.x", from: -navigationTravel, to: 0,
                                     duration: WeiBeiMotionTokens.durationSmExit, curve: WeiBeiMotionTokens.easeOutStrong, additive: true),
                  forKey: Self.navigationAnimation)
        return true
    }
    private func cancelReveal() {
        revealTask?.cancel()
        (revealTask, delayingWindowButtons) = (nil, false)
        navigationView?.layer?.removeAnimation(forKey: Self.navigationAnimation)
        unclippedAncestors.allObjects.forEach { $0.clipsToBounds = true }
        unclippedAncestors.removeAllObjects()
    }
}

@MainActor
final class WorkspaceToolbarHoverRegion: NSView {
    var onHoverChange: ((Bool) -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { if NSEvent.pressedMouseButtons == 0 { onHoverChange?(true) } }
    override func mouseMoved(with event: NSEvent) { if NSEvent.pressedMouseButtons == 0 { onHoverChange?(true) } }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
