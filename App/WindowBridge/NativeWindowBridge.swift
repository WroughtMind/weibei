import AppKit
import Combine
import UniformTypeIdentifiers

private extension NSView {
    func fromUIKit(_ p: CGPoint) -> NSPoint { NSPoint(x: bounds.minX + p.x, y: isFlipped ? bounds.minY + p.y : bounds.maxY - p.y) }
    func toUIKit(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x - bounds.minX, y: isFlipped ? p.y - bounds.minY : bounds.maxY - p.y) }
    func fromUIKit(_ r: CGRect) -> CGRect { CGRect(x: bounds.minX + r.minX, y: isFlipped ? bounds.minY + r.minY : bounds.maxY - r.maxY, width: r.width, height: r.height) }
}

private func getOrInsert<K: AnyObject, V: AnyObject>(_ table: NSMapTable<K, V>, for key: K, make: () -> V) -> V {
    if let existing = table.object(forKey: key) { return existing }
    let created = make()
    table.setObject(created, forKey: key)
    return created
}

/// Native window services and Sparkle use this bridge; content stays in Catalyst.
@objc(WeiBeiCatalystWindowBridge)
final class NativeWindowBridge: NSObject, CatalystWindowBridge {
    private static let workspaceToolbarID = NSToolbar.Identifier("weibei.workspace")
    private static let cursors: [String: NSCursor] = [
        "openHand": .openHand, "closedHand": .closedHand,
        "resizeLeftRight": .resizeLeftRight, "resizeUpDown": .resizeUpDown, "crosshair": .crosshair
    ]
    private static let materialSpecs: [String: (material: NSVisualEffectView.Material, base: CGFloat, scales: Bool)] = [
        "glassLight": (.underWindowBackground, 0.38, true), "glassDark": (.hudWindow, 0.58, true),
        "glassMist": (.popover, 1, false), "glassSlate": (.hudWindow, 1, false)
    ]

    private var mode = "paper", intensity = 1.0, fileDropRevision = 0
    private let materials = NSMapTable<NSWindow, NSVisualEffectView>.weakToStrongObjects()
    private let caches = NSMapTable<NSWindow, WindowCache>.weakToStrongObjects()
    private let toolbarVisibility = NSMapTable<NSToolbar, NSNumber>.weakToStrongObjects()
    private let toolbarAutoHide = NSMapTable<NSToolbar, WorkspaceToolbarAutoHide>.weakToStrongObjects()
    private var observers: [NSObjectProtocol] = [], activeOpenPanel: NSOpenPanel?
    private var fileDrops: [String: NativeFileDropRegistration] = [:], floatingResizeTargets: [String: FloatingResizeTarget] = [:]
    private var floatingResizeMonitor: Any?, floatingResizeSession: FloatingResizeSession?
    @MainActor private lazy var updateService = WeiBeiUpdateService()
    @MainActor private var updateObservation: AnyCancellable?
#if WEIBEI_ACCEPTANCE_CHECKS
    private var toolbarClickReceipt: [String: String] = [:]
    @MainActor func toolbarClickReceiptForCheck() -> [String: String] { toolbarClickReceipt }
    private var fileDropCheckBoard: NSPasteboard?, checkedFullScreenEntered = false, checkedFullScreenExited = false, toolbarClickCheckEventNumber = 1
    private weak var checkedFullScreenWorkspace: NSWindow?, checkedUpdateNotes: NativeUpdateNotesPopover?
#endif

    required override init() {
        super.init()
        func observe(_ names: [Notification.Name], _ body: @escaping (Notification) -> Void) {
            observers += names.map { NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main, using: body) }
        }
        observe([NSWindow.didBecomeKeyNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification]) { [weak self] note in
            guard let self, let win = note.object as? NSWindow else { return }
#if WEIBEI_ACCEPTANCE_CHECKS
            if win === checkedFullScreenWorkspace, note.name != NSWindow.didBecomeKeyNotification {
                if note.name == NSWindow.didEnterFullScreenNotification { checkedFullScreenEntered = true } else { checkedFullScreenExited = true }
            }
#endif
            caches.object(forKey: win)?.titlebarKey = nil
            apply(to: win, force: true)
        }
        observe([NSWindow.didUpdateNotification]) { [weak self] note in
            if let win = note.object as? NSWindow { self?.apply(to: win, force: false) }
        }
        observe([NSWindow.willCloseNotification, NSWindow.didResignKeyNotification,
                 NSWindow.didMiniaturizeNotification, NSApplication.didResignActiveNotification]) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if note.name == NSWindow.willCloseNotification, let win = note.object as? NSWindow {
                    self.caches.removeObject(forKey: win)
                    if let tb = win.toolbar { self.unregisterWorkspaceToolbar(toolbar: tb) }
                }
                if note.name == NSApplication.didResignActiveNotification || (note.object as? NSWindow) === self.floatingResizeSession?.window {
                    self.finishFloatingResize()
                }
            }
        }
    }

    func configure(mode: String, intensity: Double) {
        let changed = self.mode != mode || self.intensity != intensity
        (self.mode, self.intensity) = (mode, intensity)
        NSApp.windows.forEach { apply(to: $0, force: changed) }
    }

    private func window(for toolbar: NSToolbar) -> NSWindow? { NSApp.windows.first { $0.toolbar === toolbar } }
    private func cache(for window: NSWindow) -> WindowCache { getOrInsert(caches, for: window) { WindowCache() } }

    private func apply(to window: NSWindow, force: Bool) {
        updateToolbarBackground(in: window)
        let toolbar = window.toolbar, fullScreen = window.styleMask.contains(.fullScreen)
        let desiredVisible = toolbar.flatMap { toolbarVisibility.object(forKey: $0)?.boolValue }
        let items = toolbar?.items ?? [], attached = items.compactMap { $0.view?.window }, firstItemWindow = attached.first
        let navigation = items.first { $0.itemIdentifier.rawValue == "weibei.navigation" }?.view
        let isGlass = Self.materialSpecs[mode] != nil
        let needsStyle = !window.acceptsMouseMovedEvents || (isGlass && window.styleMask.contains(.titled) && materials.object(forKey: window)?.superview == nil)
        let toolbarID = toolbar.map(ObjectIdentifier.init), hostID = firstItemWindow.map(ObjectIdentifier.init)
        var key = SyncKey(
            toolbar: .init(size: window.frame.size, fullScreen: fullScreen, toolbarID: toolbarID,
                           visible: toolbar?.isVisible ?? false, attachedItems: attached.count, hostID: hostID, desiredVisible: desiredVisible,
                           navigationID: navigation.map(ObjectIdentifier.init), navigationFrame: navigation?.frame),
            drops: .init(delegateID: window.delegate.map(ObjectIdentifier.init), revision: fileDropRevision, toolbarID: toolbarID, hostID: hostID),
            style: .init(mode: mode, intensity: intensity, fullScreen: fullScreen))
        let entry = cache(for: window), prev = entry.syncKey
        guard force || needsStyle || prev != key else { return }

        if let toolbar, let desiredVisible, force || prev?.toolbar != key.toolbar {
            if !fullScreen, toolbar.isVisible != desiredVisible { toolbar.isVisible = desiredVisible }
            MainActor.assumeIsolated { toolbarAutoHide.object(forKey: toolbar)?.refresh(in: window) }
            key.toolbar.visible = toolbar.isVisible
        }
        if !fileDrops.isEmpty, force || prev?.drops != key.drops {
            fileDrops.values.forEach { $0.attachIfRelevant(to: window, host: firstItemWindow) }
            key.drops.delegateID = window.delegate.map(ObjectIdentifier.init)
        }
        if force || needsStyle || prev?.style != key.style { applyWindowStyle(to: window, isGlass: isGlass, fullScreen: fullScreen) }
        entry.syncKey = key
    }

    private func applyWindowStyle(to window: NSWindow, isGlass: Bool, fullScreen: Bool) {
        if !window.acceptsMouseMovedEvents { window.acceptsMouseMovedEvents = true }
        guard window.styleMask.contains(.titled), let content = window.contentView else { return }
        if window.isOpaque == isGlass { window.isOpaque = !isGlass }
        guard isGlass else {
            materials.object(forKey: window)?.removeFromSuperview()
            materials.removeObject(forKey: window)
            return
        }
        let material = materials.object(forKey: window).flatMap { $0.superview === content ? $0 : nil } ?? {
            let v = NSVisualEffectView(frame: content.bounds)
            (v.autoresizingMask, v.blendingMode, v.state) = ([.width, .height], .behindWindow, .active)
            content.addSubview(v, positioned: .below, relativeTo: nil)
            materials.setObject(v, forKey: window)
            return v
        }()
        window.backgroundColor = .clear
        if mode == "glassLight", fullScreen {
            (material.material, material.alphaValue) = (.windowBackground, 0.88 * intensity)
        } else if let spec = Self.materialSpecs[mode] {
            (material.material, material.alphaValue) = (spec.material, spec.scales ? spec.base * intensity : spec.base)
        }
    }

    private func updateToolbarBackground(in window: NSWindow) {
        guard let owner = window.toolbar?.identifier == Self.workspaceToolbarID ? window : window.parent,
              owner.toolbar?.identifier == Self.workspaceToolbarID else { return }
        let host = owner.toolbar?.items.first { $0.view?.window != nil }?.view?.window
        let key = TitlebarKey(hostID: host.map(ObjectIdentifier.init), fullScreen: owner.styleMask.contains(.fullScreen),
                              size: owner.frame.size, appearance: owner.effectiveAppearance.name,
                              itemCount: owner.toolbar?.items.count ?? 0, frameChildCount: owner.contentView?.superview?.subviews.count ?? 0)
        let entry = cache(for: owner)
        if entry.titlebarKey == key, entry.titlebarViews.allSatisfy({ $0.view?.window != nil }) {
            for ref in entry.titlebarViews where ref.view?.alphaValue != 0 { ref.view?.alphaValue = 0 }
            return
        }
        var found: [WeakNSView] = []
        func hideBackground(_ view: NSView, excluding: NSView?) {
            guard view !== excluding else { return }
            if NSStringFromClass(type(of: view)) == "NSTitlebarBackgroundView" {
                if view.alphaValue != 0 { view.alphaValue = 0 }
                found.append(WeakNSView(view: view))
                return
            }
            view.subviews.forEach { hideBackground($0, excluding: excluding) }
        }
        // Prune owner.contentView so titlebar search never traverses Catalyst/WebKit trees.
        if let frame = owner.contentView?.superview { hideBackground(frame, excluding: owner.contentView) }
        if let host, host !== owner, let content = host.contentView { hideBackground(content, excluding: nil) }
        (entry.titlebarViews, entry.titlebarKey) = (found, key)
    }

#if WEIBEI_ACCEPTANCE_CHECKS
    private var isBusinessCheck: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".businesscheck") == true }
    private func workspaceWindow(for toolbar: NSToolbar? = nil) -> NSWindow? {
        toolbar.flatMap(window(for:)) ?? checkedFullScreenWorkspace ?? NSApp.windows.first { $0.toolbar?.identifier == Self.workspaceToolbarID }
    }
    @MainActor private func postMouse(_ type: NSEvent.EventType, in win: NSWindow, at loc: NSPoint,
                                      time: TimeInterval = ProcessInfo.processInfo.systemUptime, num: Int = 0, clicks: Int = 0, pressure: Float = 0) -> Bool {
        guard let e = NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: time,
                                         windowNumber: win.windowNumber, context: nil, eventNumber: num, clickCount: clicks, pressure: pressure) else { return false }
        NSApp.postEvent(e, atStart: false)
        return true
    }
    @MainActor private func postClick(in win: NSWindow, at loc: NSPoint, distinctUp: Bool = true) -> Bool {
        let num = toolbarClickCheckEventNumber, now = ProcessInfo.processInfo.systemUptime
        toolbarClickCheckEventNumber &+= 2
        return postMouse(.leftMouseDown, in: win, at: loc, time: now, num: num, clicks: 1, pressure: 1)
            && postMouse(.leftMouseUp, in: win, at: loc, time: now + 0.01, num: distinctUp ? num + 1 : num, clicks: 1)
    }

    @MainActor func postWorkspaceArrowForCheck(left: Bool) -> Bool {
        guard isBusinessCheck, let win = workspaceWindow(), win.isKeyWindow else { return false }
        let text = left ? "\u{f702}" : "\u{f703}"
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [.numericPad, .function],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                              context: nil, characters: text, charactersIgnoringModifiers: text,
                                              isARepeat: false, keyCode: left ? 123 : 124) else { return false }
            NSApp.postEvent(event, atStart: false)
        }
        return true
    }

    @MainActor func postWorkspaceMoveForCheck(_ point: CGPoint) -> Bool {
        guard isBusinessCheck, let win = workspaceWindow() else { return false }
        return postMouse(.mouseMoved, in: win, at: NSPoint(x: point.x, y: win.frame.height - point.y))
    }

    @MainActor func postToolbarHoverForCheck(toolbar: NSObject, inside: Bool) -> [String: String] {
        guard isBusinessCheck, let tb = toolbar as? NSToolbar, let ctrl = toolbarAutoHide.object(forKey: tb),
              let ws = workspaceWindow(for: tb), let host = ctrl.hoverRegion.window else { return ["queued": "false"] }
        let rect = ctrl.hoverRegion.convert(ctrl.hoverRegion.bounds, to: nil), win = inside ? host : ws
        let loc = win.convertPoint(fromScreen: host.convertPoint(toScreen: NSPoint(x: rect.midX, y: inside ? rect.midY : rect.minY - 40)))
        return ["queued": String(postMouse(.mouseMoved, in: win, at: loc))]
    }

    @MainActor func toolbarAutoHideStateForCheck(toolbar: NSObject) -> [String: String] {
        guard isBusinessCheck, let tb = toolbar as? NSToolbar, let ctrl = toolbarAutoHide.object(forKey: tb),
              let win = workspaceWindow(for: tb) else { return [:] }
        func alpha(_ view: NSView, button: Bool = false) -> CGFloat {
            sequence(first: view, next: { $0.superview }).dropFirst().reduce(button ? CGFloat(view.layer?.opacity ?? Float(view.alphaValue)) : view.alphaValue) { $0 * $1.alphaValue }
        }
        func all(_ views: [NSView], button: Bool = false, _ pred: (CGFloat) -> Bool) -> String {
            "\(views.count == 3 && views.allSatisfy { pred(alpha($0, button: button)) })"
        }
        let views = tb.items.compactMap(\.view)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(win.standardWindowButton)
        return [
            "toolbar_visible": "\(tb.isVisible)", "hover_attached": "\(ctrl.hoverRegion.window != nil)",
            "navigation_width": "\(views.first?.bounds.width ?? 0)",
            "content_layout_rect": NSStringFromRect(win.contentLayoutRect),
            "window_buttons_hidden": all(buttons, button: true) { $0 < 0.01 }, "window_buttons_shown": all(buttons, button: true) { $0 > 0.99 },
            "all_hidden": all(views) { $0 < 0.01 }, "all_shown": all(views) { $0 > 0.99 }
        ]
    }

    @MainActor func postToolbarClickForCheck(toolbar: NSObject, itemIdentifier: String, xFraction: Double, yFraction: Double,
                                             activateWindow: Bool, routeThroughWorkspace: Bool) -> [String: String] {
        guard isBusinessCheck, let tb = toolbar as? NSToolbar, tb.identifier == Self.workspaceToolbarID,
              (0...1).contains(xFraction), (0...1).contains(yFraction), tb.isVisible,
              let ws = workspaceWindow(for: tb), ws.isVisible, ws.isOnActiveSpace,
              let item = tb.items.first(where: { $0.itemIdentifier.rawValue == itemIdentifier }),
              item.isEnabled, let view = item.view, !view.isHiddenOrHasHiddenAncestor, !view.bounds.isEmpty,
              let win = view.window, win.isVisible else { return ["queued": "false"] }
        let pt = NSPoint(x: view.bounds.minX + view.bounds.width * CGFloat(xFraction), y: view.bounds.minY + view.bounds.height * CGFloat(yFraction))
        let eventWin = routeThroughWorkspace ? ws : win
        let loc = eventWin.convertPoint(fromScreen: win.convertPoint(toScreen: view.convert(pt, to: nil)))
        if activateWindow {
            ws.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return ["queued": "\(postClick(in: eventWin, at: loc))"]
    }

    @MainActor func updateNotesVisibleForCheck() -> Bool { checkedUpdateNotes?.isShown == true }

    @MainActor func clickUpdateNotesPageSourceForCheck() -> [String: String] {
        guard isBusinessCheck, let pop = checkedUpdateNotes, pop.isShown, pop.usesUIKitWindowCoordinates,
              let src = pop.sourceView, !src.isHiddenOrHasHiddenAncestor, let win = src.window,
              win.toolbar?.identifier == Self.workspaceToolbarID, win.isVisible, win.isOnActiveSpace else { return ["queued": "false"] }
        let center = NSPoint(x: pop.positioningRect.midX, y: pop.positioningRect.midY)
        guard src.bounds.contains(center), postClick(in: win, at: src.convert(center, to: nil)) else { return ["queued": "false"] }
        return ["queued": "true", "native_source_bounds": NSStringFromRect(src.bounds), "toolbar_visible": "\(win.toolbar?.isVisible == true)"]
    }

    @MainActor func setWorkspaceFullScreenForCheck(_ enabled: Bool) -> Bool {
        guard let win = workspaceWindow() else { return false }
        checkedFullScreenWorkspace = win
        if win.styleMask.contains(.fullScreen) != enabled {
            (checkedFullScreenEntered, checkedFullScreenExited) = (false, false)
            win.toggleFullScreen(nil)
        }
        return true
    }

    @MainActor func fullScreenWindowStateForCheck() -> [String: Bool] {
        let ws = workspaceWindow()
        return ["workspace_found": ws != nil, "workspace_entered_full_screen": checkedFullScreenEntered,
                "workspace_exited_full_screen": checkedFullScreenExited,
                "workspace_full_screen": ws?.styleMask.contains(.fullScreen) == true,
                "workspace_on_active_space": ws?.isOnActiveSpace == true]
    }
    @MainActor func fullScreenWindowDiagnosticsForCheck() -> [[String: String]] {
        NSApp.windows.map {
            ["class": NSStringFromClass(type(of: $0)), "number": "\($0.windowNumber)", "visible": "\($0.isVisible)",
             "full_screen": "\($0.styleMask.contains(.fullScreen))", "toolbar": $0.toolbar.map { "\($0.identifier)" } ?? ""]
        }
    }
    @MainActor func floatingResizeEventsForCheck() -> [[String: String]] { [] }
    @MainActor func floatingResizeStateForCheck() -> [String: Bool] {
        ["registered": !floatingResizeTargets.isEmpty, "tracking": floatingResizeSession != nil, "monitor": floatingResizeMonitor != nil]
    }
    @MainActor func prepareFileDropCheck(id: String, urls: [URL]) -> [String: Bool] {
        finishFileDropCheck()
        let checks = fileDrops[id]?.check(urls: urls) ?? [:], board = NSPasteboard.withUniqueName()
        board.writeObjects(urls as [NSURL])
        fileDropCheckBoard = board
        return checks
    }
    @MainActor func finishFileDropCheck() {
        fileDropCheckBoard?.releaseGlobally()
        fileDropCheckBoard = nil
    }
#endif

    func pushCursor(_ name: String) { (Self.cursors[name] ?? .arrow).push() }
    func popCursor() { NSCursor.pop() }
    func setCursor(_ name: String) { (name == "pointingHand" ? NSCursor.pointingHand : .iBeam).set() }
    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func materialWindowCount() -> Int { materials.count }

    @MainActor func presentUpdateNotes(contentItem: NSObject, anchor: NSObject, sourceRect: CGRect, size: CGSize, dark: Bool,
                                       dismissed: @MainActor @escaping () -> Void) -> NSObject? {
        guard let item = contentItem as? NSToolbarItem, let content = item.view else { return nil }
        let resolved: (NSView, Bool)? = (anchor as? NSToolbarItem)?.view.map { ($0, false) }
            ?? (anchor as? NSToolbar).flatMap(window(for:))?.contentView.map { ($0, true) }
        guard let (source, usesUIKit) = resolved, source.window != nil else { return nil }
        let popover = NativeUpdateNotesPopover(contentItem: item, content: content, sourceView: source,
                                               usesUIKitWindowCoordinates: usesUIKit, dismissed: dismissed)
        popover.update(sourceRect: sourceRect, size: size, dark: dark)
        popover.show(relativeTo: popover.anchorRect(sourceRect), of: source, preferredEdge: .minY)
#if WEIBEI_ACCEPTANCE_CHECKS
        checkedUpdateNotes = popover
#endif
        return popover
    }
    @MainActor func updateUpdateNotes(_ presentation: NSObject, sourceRect: CGRect, size: CGSize, dark: Bool) {
        (presentation as? NativeUpdateNotesPopover)?.update(sourceRect: sourceRect, size: size, dark: dark)
    }
    @MainActor func dismissUpdateNotes(_ presentation: NSObject) {
        guard let popover = presentation as? NativeUpdateNotesPopover else { return }
        popover.dismissed = nil
        popover.close()
    }

    @MainActor func registerFloatingResize(id: String, toolbar: NSObject, accepts: @MainActor @escaping (CGPoint) -> Bool,
                                           changed: @MainActor @escaping (CGSize, Bool) -> Void) {
        guard let tb = toolbar as? NSToolbar else { return }
        unregisterFloatingResize(id: id)
        floatingResizeTargets[id] = FloatingResizeTarget(toolbar: tb, accepts: accepts, changed: changed)
        guard floatingResizeMonitor == nil else { return }
        floatingResizeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.handleFloatingResize(event) == nil } ? nil : event
        }
    }
    @MainActor func unregisterFloatingResize(id: String) {
        if floatingResizeSession?.id == id { finishFloatingResize() }
        floatingResizeTargets.removeValue(forKey: id)
        if floatingResizeTargets.isEmpty, let monitor = floatingResizeMonitor {
            NSEvent.removeMonitor(monitor)
            floatingResizeMonitor = nil
        }
    }

    @MainActor private func handleFloatingResize(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDown {
            finishFloatingResize()
            guard !event.modifierFlags.contains(.control), let win = event.window, win.isVisible,
                  !win.isMiniaturized, win.attachedSheet == nil, let tb = win.toolbar,
                  let pt = floatingResizePoint(event, in: win) else { return event }
            for (id, target) in floatingResizeTargets where target.toolbar === tb && target.accepts(pt) {
                floatingResizeSession = FloatingResizeSession(id: id, start: pt, window: win)
                target.changed(.zero, false)
                return nil
            }
            return event
        }
        guard let session = floatingResizeSession else { return event }
        guard let win = session.window, win.isVisible, !win.isMiniaturized,
              let target = floatingResizeTargets[session.id], let pt = floatingResizePoint(event, in: win) else {
            finishFloatingResize()
            return nil
        }
        target.changed(CGSize(width: pt.x - session.start.x, height: pt.y - session.start.y), false)
        if event.type == .leftMouseUp { finishFloatingResize() }
        return nil
    }

    @MainActor private func floatingResizePoint(_ event: NSEvent, in window: NSWindow) -> CGPoint? {
        guard let content = window.contentView else { return nil }
        let screenPt = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
        let res = content.toUIKit(content.convert(window.convertPoint(fromScreen: screenPt), from: nil))
        return res.x.isFinite && res.y.isFinite ? res : nil
    }
    @MainActor private func finishFloatingResize() {
        guard let session = floatingResizeSession else { return }
        floatingResizeSession = nil
        floatingResizeTargets[session.id]?.changed(.zero, true)
    }

    @MainActor func registerFileDrop(id: String, toolbar: NSObject, targeted: @MainActor @escaping (Bool) -> Void,
                                     receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        guard let tb = toolbar as? NSToolbar else { return }
        unregisterFileDrop(id: id)
        fileDrops[id] = NativeFileDropRegistration(toolbar: tb, targeted: targeted, receive: receive)
        fileDropRevision &+= 1
        NSApp.windows.forEach { apply(to: $0, force: false) }
    }
    @MainActor func unregisterFileDrop(id: String) {
        fileDrops.removeValue(forKey: id)?.detach()
        fileDropRevision &+= 1
    }
    @MainActor func setWorkspaceToolbarVisible(_ visible: Bool, toolbar: NSObject, reduceMotion: Bool, revealingUpdate: Bool) {
        guard let tb = toolbar as? NSToolbar else { return }
        let changed = toolbarVisibility.object(forKey: tb)?.boolValue != visible
        toolbarVisibility.setObject(NSNumber(value: visible), forKey: tb)
        let controller = getOrInsert(toolbarAutoHide, for: tb) { WorkspaceToolbarAutoHide(toolbar: tb, reduceMotion: reduceMotion) }
        controller.reduceMotion = reduceMotion
        controller.revealingUpdate = revealingUpdate
        NSApp.windows.filter { $0.toolbar === tb }.forEach { apply(to: $0, force: changed) }
    }
    @MainActor func unregisterWorkspaceToolbar(toolbar: NSObject) {
        guard let tb = toolbar as? NSToolbar else { return }
        toolbarAutoHide.object(forKey: tb)?.detach()
        toolbarAutoHide.removeObject(forKey: tb)
        toolbarVisibility.removeObject(forKey: tb)
    }
    @MainActor func observeToolbarPointer(anchor: NSObject, changed: @MainActor @escaping (CGPoint, Bool, WorkspacePointerPhase) -> Void) -> NSObject? {
        let item = anchor as? NSToolbarItem
        guard let tb = item?.toolbar ?? (anchor as? NSToolbar), let win = window(for: tb) else { return nil }
        let sample: @MainActor (NSEvent?) -> Void = { [weak self, weak win, weak item] event in
            guard let win else { return }
            let phase: WorkspacePointerPhase = switch event?.type {
            case .leftMouseDown: .press
            case .leftMouseUp: .release
            case .leftMouseDragged: .drag
            case .scrollWheel: .scroll
            default: NSEvent.pressedMouseButtons & 1 != 0 ? .drag : .move
            }
            // AppKit excludes transparent toolbar controls from hit testing. A pointer
            // that stops there won't enter SwiftUI again when the controls fade in.
            if let item {
                guard item.toolbar?.isVisible == true, let view = item.view, let host = view.window else {
                    changed(.zero, false, phase)
                    return
                }
                let loc = event?.window === host ? event!.locationInWindow : host.mouseLocationOutsideOfEventStream
                changed(view.toUIKit(view.convert(loc, from: nil)), NSApp.isActive && win.isMainWindow && win.isVisible && win.isOnActiveSpace, phase)
                return
            }
            let loc = event?.window === win ? event!.locationInWindow : win.mouseLocationOutsideOfEventStream
            let point = CGPoint(x: loc.x, y: win.frame.height - loc.y)
#if WEIBEI_ACCEPTANCE_CHECKS
            if let event, event.window === win, event.type == .leftMouseDown || event.type == .leftMouseUp {
                let phase = event.type == .leftMouseDown ? "down" : "up"
                if phase == "down" { self?.toolbarClickReceipt = [:] }
                self?.toolbarClickReceipt[phase + "_point"] = NSStringFromPoint(point)
                self?.toolbarClickReceipt[phase + "_active"] = String(NSApp.isActive && win.isKeyWindow)
            }
#endif
            let receivesPointer = event?.window === win || win.isMainWindow
            changed(point, NSApp.isActive && win.isVisible && win.isOnActiveSpace && receivesPointer, phase)
        }
        let observer = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .mouseExited, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .scrollWheel]) { event in
            MainActor.assumeIsolated { sample(event) }
            return event
        }
        guard let token = observer as? NSObject else { return nil }
        DispatchQueue.main.async { [weak token] in if token != nil { sample(nil) } }
        return token
    }
    @MainActor func removeToolbarPointerObserver(_ observer: NSObject) { NSEvent.removeMonitor(observer) }
    @MainActor private var activeDragBoard: NSPasteboard {
#if WEIBEI_ACCEPTANCE_CHECKS
        if let board = fileDropCheckBoard { return board }
#endif
        return NSPasteboard(name: .drag)
    }
    @MainActor func currentDraggedFileURLs() -> [URL] { NativeFileDropDelegate.fileURLs(from: activeDragBoard) }
    @MainActor func currentDragContainsFilePromises() -> Bool {
        !(activeDragBoard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) ?? []).isEmpty
    }

    @MainActor func presentOpenPanel(title: String, contentTypeIdentifiers: [String], allowsMultipleSelection: Bool,
                                     canChooseDirectories: Bool, canChooseFiles: Bool, presentationToolbar: NSObject?,
                                     completion: @MainActor @escaping ([URL], NSError?) -> Void) {
        func fail(_ code: Int) {
            WeiBeiLog.workspace.error("code=native_open_panel_failed reason=\(code, privacy: .public)")
            completion([], NSError(domain: "WeiBei.NativeOpenPanel", code: code))
        }
        guard activeOpenPanel == nil else { return fail(1) }
        let owner: NSWindow
        if let tb = presentationToolbar as? NSToolbar {
            let roots = NSApp.windows.filter { $0.toolbar === tb }
            guard roots.count == 1, var top = roots.first, top.isVisible else { return fail(2) }
            while let sheet = top.attachedSheet { top = sheet }
            owner = top
        } else {
            guard let key = NSApp.keyWindow, key.isVisible, !key.isMiniaturized, key.attachedSheet == nil else { return fail(3) }
            owner = key
        }
        guard !(owner is NSOpenPanel) else { return fail(4) }
        let panel = NSOpenPanel()
        (panel.title, panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection, panel.allowedContentTypes) =
            (title, canChooseDirectories, canChooseFiles, allowsMultipleSelection, contentTypeIdentifiers.map { UTType($0) ?? UTType(importedAs: $0) })
        activeOpenPanel = panel
        panel.beginSheetModal(for: owner) { [weak self] response in
            let urls = response == .OK ? panel.urls : []
            self?.activeOpenPanel = nil
            DispatchQueue.main.async { completion(urls, nil) }
        }
    }

    @MainActor func observeUpdates(_ observer: @escaping (NSDictionary) -> Void) {
        updateObservation = updateService.$status.combineLatest(
            updateService.$availableUpdate, updateService.$downloadProgress, updateService.$errorDescription
        ).combineLatest(updateService.$toolbarFocusRequest).sink { fields, focus in
            let (status, update, progress, error) = fields
            let base: [String: Any?] = [
                "status": status.rawValue, "progress": progress, "error": error, "focus": focus,
                "version": update?.version, "notes": update?.releaseNotesLines,
                "informationOnly": update?.informationOnly, "informationURL": update?.informationURL, "date": update?.publishedDate
            ]
            observer(base.compactMapValues { $0 } as NSDictionary)
        }
    }
    @MainActor func checkForUpdates() { updateService.checkForUpdates() }
    @MainActor func installAvailableUpdate(_ save: @escaping (@escaping (Bool) -> Void) -> Void) {
        updateService.prepareForInstallation = { await withCheckedContinuation { c in save { c.resume(returning: $0) } } }
        updateService.installAvailableUpdate()
    }
    deinit {
        if let floatingResizeMonitor { NSEvent.removeMonitor(floatingResizeMonitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

private struct WeakNSView { weak var view: NSView? }
private struct TitlebarKey: Equatable {
    let hostID: ObjectIdentifier?, fullScreen: Bool, size: CGSize, appearance: NSAppearance.Name?, itemCount: Int, frameChildCount: Int
}
private struct SyncKey: Equatable {
    struct ToolbarState: Equatable {
        var size: CGSize, fullScreen: Bool, toolbarID: ObjectIdentifier?, visible: Bool, attachedItems: Int, hostID: ObjectIdentifier?, desiredVisible: Bool?
        var navigationID: ObjectIdentifier?, navigationFrame: CGRect?
    }
    struct DropState: Equatable { var delegateID: ObjectIdentifier?, revision: Int, toolbarID: ObjectIdentifier?, hostID: ObjectIdentifier? }
    struct StyleState: Equatable { var mode: String, intensity: Double, fullScreen: Bool }
    var toolbar: ToolbarState, drops: DropState, style: StyleState
}
private final class WindowCache { var titlebarKey: TitlebarKey?, titlebarViews: [WeakNSView] = [], syncKey: SyncKey? }
@MainActor private struct FloatingResizeTarget {
    weak var toolbar: NSToolbar?
    let accepts: @MainActor (CGPoint) -> Bool, changed: @MainActor (CGSize, Bool) -> Void
}
private struct FloatingResizeSession {
    let id: String, start: CGPoint
    weak var window: NSWindow?
}

@MainActor private final class NativeFileDropBatch {
    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()
    private struct Slot { var files: [URL] = [], expected = 0, completed = 0 }
    private var objects: [Any], slots: [Slot], scopedURLs: [URL] = [], failures: [String] = [], directory: URL?
    private var configured = false, delivered = false
    private let receive: @MainActor ([URL], [URL], [URL], [String]) -> Void

    init(objects: [Any], receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        (self.objects, self.receive, slots) = (objects, receive, Array(repeating: Slot(), count: objects.count))
    }

    func start() {
        if objects.contains(where: { $0 is NSFilePromiseReceiver }) {
            do {
                let owned = FileManager.default.temporaryDirectory.appendingPathComponent("WeiBeiDroppedFiles-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                directory = owned
            } catch { failures.append(error.localizedDescription) }
        }
        for (i, obj) in objects.enumerated() {
            if let promise = obj as? NSFilePromiseReceiver, let directory {
                slots[i].expected = 1
                let parent = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                promise.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: Self.promiseQueue) { [self] url, error in
                    let resolved = url.resolvingSymlinksInPath().standardizedFileURL
                    let valid = error == nil && url.isFileURL && resolved.path.hasPrefix(parent) && FileManager.default.fileExists(atPath: resolved.path)
                    let message = error?.localizedDescription ?? (valid ? nil : CocoaError(.fileReadNoPermission).localizedDescription)
                    DispatchQueue.main.async { [self] in
                        guard !delivered else { return }
                        if let message { failures.append(message) } else { slots[i].files.append(url) }
                        slots[i].completed += 1
                        finishIfReady()
                    }
                }
                slots[i].expected = max(1, promise.fileNames.count)
            } else if let url = obj as? URL, url.isFileURL {
                slots[i].files = [url]
                if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
            }
        }
        configured = true
        finishIfReady()
    }

    private func finishIfReady() {
        guard configured, !delivered, slots.allSatisfy({ $0.completed >= $0.expected }) else { return }
        delivered = true
        let ownsPromised = objects.indices.contains { objects[$0] is NSFilePromiseReceiver && !slots[$0].files.isEmpty }
        if !ownsPromised, let directory { try? FileManager.default.removeItem(at: directory) }
        objects.removeAll()
        receive(slots.flatMap(\.files), scopedURLs, ownsPromised ? directory.map { [$0] } ?? [] : [], failures)
    }
}

private final class NativeFileDropRegistration {
    weak var toolbar: NSToolbar?
    let targeted: @MainActor (Bool) -> Void, receive: @MainActor ([URL], [URL], [URL], [String]) -> Void
    private let destinations = NSMapTable<NSWindow, NativeFileDropDelegate>.weakToStrongObjects()
    private static let draggedTypes: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    init(toolbar: NSToolbar, targeted: @MainActor @escaping (Bool) -> Void, receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        (self.toolbar, self.targeted, self.receive) = (toolbar, targeted, receive)
    }
    func attachIfRelevant(to window: NSWindow, host: NSWindow?) {
        guard let toolbar else { return }
        if window.toolbar === toolbar {
            attach(to: window)
            if let host, host !== window { attach(to: host) }
        } else if toolbar.items.contains(where: { $0.view?.window === window }) { attach(to: window) }
    }
    private func attach(to window: NSWindow) {
        let delegate = getOrInsert(destinations, for: window) { NativeFileDropDelegate(original: window.delegate, targeted: targeted, receive: receive) }
        guard window.delegate !== delegate else { return }
        delegate.original = window.delegate
        window.delegate = delegate
        window.registerForDraggedTypes(Self.draggedTypes)
    }
    @MainActor func detach() {
        for case let win as NSWindow in destinations.keyEnumerator().allObjects {
            if let d = destinations.object(forKey: win), win.delegate === d { win.delegate = d.original }
        }
        destinations.removeAllObjects()
        targeted(false)
    }
#if WEIBEI_ACCEPTANCE_CHECKS
    @MainActor func check(urls: [URL]) -> [String: Bool] {
        func attachAll() {
            guard let toolbar else { return }
            (NSApp.windows.filter { $0.toolbar === toolbar } + toolbar.items.compactMap { $0.view?.window }).forEach(attach(to:))
        }
        attachAll()
        let wins = destinations.keyEnumerator().allObjects.compactMap { $0 as? NSWindow }
        guard let win = wins.first(where: { $0.toolbar === toolbar }), let d = destinations.object(forKey: win) else { return [:] }
        win.delegate = d.original
        attachAll()
        let rebound = win.delegate === d, board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects(urls as [NSURL])
        let roundTrip = NativeFileDropDelegate.fileURLs(from: board) == urls
        board.clearContents()
        board.setString("pane-id", forType: .string)
        let rejectsText = NativeFileDropDelegate.fileObjects(from: board).isEmpty
        board.clearContents()
        let src = NativeFileDropCheckPromise()
        board.writeObjects([NSFilePromiseProvider(fileType: "public.plain-text", delegate: src)])
        let acceptsPromise = !NativeFileDropDelegate.fileObjects(from: board).isEmpty
        return ["registered_window": win.delegate === d, "file_urls_preserved": roundTrip, "text_rejected": rejectsText,
                "reattached_after_delegate_change": rebound, "promised_file_recognized": acceptsPromise]
    }
#endif
}

#if WEIBEI_ACCEPTANCE_CHECKS
private final class NativeFileDropCheckPromise: NSObject, NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType type: String) -> String { "file-drop-check.txt" }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(CocoaError(.fileWriteUnknown))
    }
}
#endif

private final class NativeFileDropDelegate: NSObject, NSWindowDelegate, NSDraggingDestination {
    weak var original: (any NSWindowDelegate)?
    let targeted: @MainActor (Bool) -> Void, receive: @MainActor ([URL], [URL], [URL], [String]) -> Void

    init(original: (any NSWindowDelegate)?, targeted: @MainActor @escaping (Bool) -> Void, receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        (self.original, self.targeted, self.receive) = (original, targeted, receive)
        super.init()
    }
    override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original?.responds(to: selector) == true }
    override func forwardingTarget(for selector: Selector!) -> Any? { original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector) }
    static func fileURLs(from board: NSPasteboard) -> [URL] { (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [] }
    static func fileObjects(from board: NSPasteboard) -> [Any] { board.readObjects(forClasses: [NSFilePromiseReceiver.self, NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? [] }
    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let ok = !Self.fileObjects(from: sender.draggingPasteboard).isEmpty
        targeted(ok)
        return ok ? .copy : []
    }
    func draggingExited(_ sender: (any NSDraggingInfo)?) { targeted(false) }
    func draggingEnded(_ sender: any NSDraggingInfo) { targeted(false) }
    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !Self.fileObjects(from: sender.draggingPasteboard).isEmpty }
    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        targeted(false)
        let objects = Self.fileObjects(from: sender.draggingPasteboard)
        guard !objects.isEmpty else { return false }
        NativeFileDropBatch(objects: objects, receive: receive).start()
        return true
    }
}

@MainActor private final class NativeUpdateNotesPopover: NSPopover, NSPopoverDelegate {
    private let contentItem: NSToolbarItem
    private var deactivationObserver: NSObjectProtocol?
    weak var sourceView: NSView?
    let usesUIKitWindowCoordinates: Bool
    var dismissed: (@MainActor () -> Void)?

    init(contentItem: NSToolbarItem, content: NSView, sourceView: NSView, usesUIKitWindowCoordinates: Bool, dismissed: @MainActor @escaping () -> Void) {
        (self.contentItem, self.sourceView, self.usesUIKitWindowCoordinates, self.dismissed) = (contentItem, sourceView, usesUIKitWindowCoordinates, dismissed)
        super.init()
        (behavior, animates, delegate) = (.applicationDefined, false, self)
        let ctrl = ContentController()
        (ctrl.view, ctrl.cancel) = (content, { [weak self] in self?.close() })
        contentViewController = ctrl
        deactivationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.close() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    deinit { if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) } }
    func update(sourceRect: CGRect, size: CGSize, dark: Bool) {
        guard sourceView?.window != nil else { return close() }
        if contentSize != size { contentSize = size }
        let rect = anchorRect(sourceRect), appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if isShown, positioningRect != rect { positioningRect = rect }
        if self.appearance != appearance { self.appearance = appearance }
    }
    func anchorRect(_ rect: CGRect) -> CGRect { usesUIKitWindowCoordinates ? (sourceView?.fromUIKit(rect) ?? rect) : rect }
    func popoverDidClose(_ notification: Notification) {
        let cb = dismissed
        dismissed = nil
        cb?()
    }
    private final class ContentController: NSViewController {
        var cancel: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { cancel?() }
    }
}
