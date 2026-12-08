import AppKit
import Combine
import UniformTypeIdentifiers

/// Native window services and Sparkle use this bridge; content stays in Catalyst.
@objc(WeiBeiCatalystWindowBridge)
final class NativeWindowBridge: NSObject, CatalystWindowBridge {
    private var mode = "paper"
    private var intensity = 1.0
    private let materials = NSMapTable<NSWindow, NSVisualEffectView>.weakToStrongObjects()
    private var observers: [NSObjectProtocol] = []
    private var activeOpenPanel: NSOpenPanel?
    private var fileDrops: [String: NativeFileDropRegistration] = [:]
    private var floatingResizeTargets: [String: NativeFloatingResizeTarget] = [:]
    private var floatingResizeMonitor: Any?
    private var floatingResizeSession: NativeFloatingResizeSession?
#if WEIBEI_ACCEPTANCE_CHECKS
    private var toolbarClickReceipt: [String: String] = [:]
    @MainActor func toolbarClickReceiptForCheck() -> [String: String] { toolbarClickReceipt }
    private var fileDropCheckBoard: NSPasteboard?
    private weak var checkedFullScreenWorkspace: NSWindow?
    private var checkedFullScreenEntered = false
    private var checkedFullScreenExited = false
    private var fullScreenCheckNotifications: [String] = []
    private var fullScreenCheckToolbarChanges: [String] = []
    private var toolbarClickCheckEventNumber = 1
    private weak var checkedUpdateNotes: NativeUpdateNotesPopover?
    private var floatingResizeEvents: [[String: String]] = []
#endif
    private let toolbarVisibility = NSMapTable<NSToolbar, NSNumber>.weakToStrongObjects()
    private let toolbarAutoHide = NSMapTable<NSToolbar, WorkspaceToolbarAutoHide>.weakToStrongObjects()
    @MainActor private lazy var updateService = WeiBeiUpdateService()
    @MainActor private var updateObservation: AnyCancellable?

    required override init() {
        super.init()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let window = note.object as? NSWindow else { return }
#if WEIBEI_ACCEPTANCE_CHECKS
                if note.name == NSWindow.didEnterFullScreenNotification || note.name == NSWindow.didExitFullScreenNotification {
                    self.fullScreenCheckNotifications.append(note.name.rawValue + " "
                        + String(describing: ObjectIdentifier(window)) + " toolbar="
                        + (window.toolbar.map { String(describing: $0.identifier) } ?? "nil"))
                    if self.fullScreenCheckNotifications.count > 16 { self.fullScreenCheckNotifications.removeFirst() }
                }
                if window === self.checkedFullScreenWorkspace {
                    if note.name == NSWindow.didEnterFullScreenNotification { self.checkedFullScreenEntered = true }
                    if note.name == NSWindow.didExitFullScreenNotification { self.checkedFullScreenExited = true }
                }
#endif
                self.apply(to: window)
            })
        }
        // A Catalyst scene can acquire its NSWindow after configure(), and a
        // background/PiP window need not become key. Apply input settings too.
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow else { return }
            self.updateFileDrops()
            self.updateToolbarBackground(in: window)
            guard !window.acceptsMouseMovedEvents
                || (self.mode.hasPrefix("glass") && self.materials.object(forKey: window)?.superview == nil) else { return }
            self.apply(to: window)
        })
        for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didMiniaturizeNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if note.name == NSWindow.willCloseNotification,
                       let toolbar = (note.object as? NSWindow)?.toolbar {
                        self.unregisterWorkspaceToolbar(toolbar: toolbar)
                    }
                    if note.name == NSApplication.didResignActiveNotification
                        || (note.object as? NSWindow) === self.floatingResizeSession?.window {
                        self.finishFloatingResize()
                    }
                }
            })
        }
    }
    func configure(mode: String, intensity: Double) {
        self.mode = mode; self.intensity = intensity
        NSApp.windows.forEach(apply)
    }
    private func apply(to window: NSWindow) {
        updateFileDrops()
        // Popovers are borderless windows too; their rows need mouse-move events.
        window.acceptsMouseMovedEvents = true
        updateToolbarBackground(in: window)
        guard window.styleMask.contains(.titled), let content = window.contentView else { return }
        let glass = ["glassLight", "glassDark", "glassMist", "glassSlate"].contains(mode)
        window.isOpaque = !glass
        guard glass else {
            materials.object(forKey: window)?.removeFromSuperview()
            materials.removeObject(forKey: window)
            return
        }
        let material: NSVisualEffectView
        if let existing = materials.object(forKey: window), existing.superview === content {
            material = existing
        } else {
            material = NSVisualEffectView(frame: content.bounds)
            material.autoresizingMask = [.width, .height]
            material.blendingMode = .behindWindow
            material.state = .active
            content.addSubview(material, positioned: .below, relativeTo: nil)
            materials.setObject(material, forKey: window)
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        let fullScreen = window.styleMask.contains(.fullScreen)
        switch mode {
        case "glassLight":
            material.material = fullScreen ? .windowBackground : .underWindowBackground
            material.alphaValue = (fullScreen ? 0.88 : 0.38) * intensity
        case "glassDark":
            material.material = .hudWindow
            material.alphaValue = 0.58 * intensity
        case "glassMist":
            material.material = .popover
            material.alphaValue = 1
        case "glassSlate":
            material.material = .hudWindow
            material.alphaValue = 1
        default: break
        }
    }
#if WEIBEI_ACCEPTANCE_CHECKS
    @MainActor func postToolbarHoverForCheck(toolbar: NSObject, inside: Bool) -> [String: String] {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".businesscheck") == true,
              let toolbar = toolbar as? NSToolbar,
              let controller = toolbarAutoHide.object(forKey: toolbar),
              let workspace = NSApp.windows.first(where: { $0.toolbar === toolbar }),
              let host = controller.hoverRegion.window else { return ["queued": "false"] }
        let rect = controller.hoverRegion.convert(controller.hoverRegion.bounds, to: nil)
        let point = NSPoint(x: rect.midX, y: inside ? rect.midY : rect.minY - 40)
        let eventWindow = inside ? host : workspace
        let location = eventWindow.convertPoint(fromScreen: host.convertPoint(toScreen: point))
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: location,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: eventWindow.windowNumber, context: nil, eventNumber: 0,
            clickCount: 0, pressure: 0) else { return ["queued": "false"] }
        NSApp.postEvent(event, atStart: false)
        return ["queued": "true", "inside": String(inside), "location": NSStringFromPoint(location)]
    }

    @MainActor func toolbarAutoHideStateForCheck(toolbar: NSObject) -> [String: String] {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".businesscheck") == true,
              let toolbar = toolbar as? NSToolbar,
              let controller = toolbarAutoHide.object(forKey: toolbar),
              let window = NSApp.windows.first(where: { $0.toolbar === toolbar }) else { return [:] }
        func opacity(_ view: NSView, drawsWindowButton: Bool = false) -> CGFloat {
            var value = drawsWindowButton ? CGFloat(view.layer?.opacity ?? Float(view.alphaValue)) : view.alphaValue
            var current = view.superview
            while let item = current { value *= item.alphaValue; current = item.superview }
            return value
        }
        let views = toolbar.items.compactMap(\.view)
        let windowButtons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        var state = ["toolbar_visible": String(toolbar.isVisible),
                     "controls_visible": String(controller.controlsVisible),
                     "hover_attached": String(controller.hoverRegion.window != nil),
                     "content_layout_rect": NSStringFromRect(window.contentLayoutRect),
                     "window_buttons_hidden": String(windowButtons.count == 3 && windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) < 0.01 }),
                     "window_buttons_shown": String(windowButtons.count == 3 && windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) > 0.99 }),
                     "all_hidden": String(views.count == 3 && views.allSatisfy { opacity($0) < 0.01 }),
                     "all_shown": String(views.count == 3 && views.allSatisfy { opacity($0) > 0.99 })]
        for item in toolbar.items {
            if let view = item.view { state[item.itemIdentifier.rawValue] = String(Double(opacity(view))) }
        }
        return state
    }

    @MainActor func postToolbarClickForCheck(toolbar: NSObject, itemIdentifier: String,
                                           xFraction: Double, yFraction: Double, activateWindow: Bool,
                                           routeThroughWorkspace: Bool) -> [String: String] {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".businesscheck") == true,
              let toolbar = toolbar as? NSToolbar, toolbar.identifier == "weibei.workspace",
              xFraction.isFinite, yFraction.isFinite,
              (0...1).contains(xFraction), (0...1).contains(yFraction),
              toolbar.isVisible,
              let workspace = NSApp.windows.first(where: { $0.toolbar === toolbar }),
              workspace.isVisible, workspace.isOnActiveSpace,
              let item = toolbar.items.first(where: { $0.itemIdentifier.rawValue == itemIdentifier }),
              item.isEnabled, let view = item.view,
              !view.isHiddenOrHasHiddenAncestor, !view.bounds.isEmpty,
              let window = view.window, window.isVisible else {
            return ["queued": "false", "failure": "isolated_visible_toolbar_target_unavailable"]
        }
        let point = NSPoint(x: view.bounds.minX + view.bounds.width * CGFloat(xFraction),
                            y: view.bounds.minY + view.bounds.height * CGFloat(yFraction))
        let eventWindow = routeThroughWorkspace ? workspace : window
        let location = eventWindow.convertPoint(fromScreen: window.convertPoint(toScreen: view.convert(point, to: nil)))
        var receipt = ["queued": "false", "item": itemIdentifier,
                       "view_bounds": NSStringFromRect(view.bounds),
                       "view_frame_in_window": NSStringFromRect(view.convert(view.bounds, to: nil)),
                       "location_in_window": NSStringFromPoint(location),
                       "window_number": String(eventWindow.windowNumber),
                       "posted_to_workspace": String(routeThroughWorkspace)]
        // NSView hitTest takes a point in its superview's coordinates. Include
        // the frame hierarchy because a titlebar interceptor can precede UIKit.
        if let root = eventWindow.contentView?.superview {
            let rootPoint = root.superview?.convert(location, from: nil) ?? location
            let hit = root.hitTest(rootPoint)
            receipt["native_hit_type"] = hit.map { NSStringFromClass(type(of: $0)) } ?? "nil"
            receipt["native_hit_in_item"] = String(hit.map { $0 === view || $0.isDescendant(of: view) } ?? false)
            receipt["native_hit_frame_in_window"] = hit.map { NSStringFromRect($0.convert($0.bounds, to: nil)) } ?? "nil"
        }
        let timestamp = ProcessInfo.processInfo.systemUptime
        let eventNumber = toolbarClickCheckEventNumber
        toolbarClickCheckEventNumber &+= 2
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location,
                  modifierFlags: [], timestamp: timestamp, windowNumber: eventWindow.windowNumber,
                  context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location,
                  modifierFlags: [], timestamp: timestamp + 0.01, windowNumber: eventWindow.windowNumber,
                  context: nil, eventNumber: eventNumber + 1, clickCount: 1, pressure: 0) else {
            receipt["failure"] = "mouse_event_creation_failed"
            return receipt
        }
        // The check App owns an isolated CI desktop. Posting both events lets
        // normal dispatch and any AppKit tracking loop receive the matching up.
        receipt["workspace_key_before_click"] = String(workspace.isKeyWindow)
        if activateWindow {
            workspace.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        receipt["activated_workspace"] = String(activateWindow)
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        receipt["queued"] = "true"
        return receipt
    }

    @MainActor func updateNotesVisibleForCheck() -> Bool { checkedUpdateNotes?.isShown == true }

    @MainActor func clickUpdateNotesPageSourceForCheck() -> [String: String] {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".businesscheck") == true,
              let popover = checkedUpdateNotes, popover.isShown, popover.usesUIKitWindowCoordinates,
              let source = popover.sourceView, !source.isHiddenOrHasHiddenAncestor,
              let window = source.window, window.toolbar?.identifier == "weibei.workspace",
              window.isVisible, window.isOnActiveSpace else { return ["queued": "false"] }
        let rect = popover.positioningRect
        let center = NSPoint(x: rect.midX, y: rect.midY)
        guard source.bounds.contains(center) else { return ["queued": "false"] }
        let location = source.convert(center, to: nil)
        let number = toolbarClickCheckEventNumber
        toolbarClickCheckEventNumber &+= 2
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location,
                  modifierFlags: [], timestamp: timestamp, windowNumber: window.windowNumber,
                  context: nil, eventNumber: number, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location,
                  modifierFlags: [], timestamp: timestamp + 0.01, windowNumber: window.windowNumber,
                  context: nil, eventNumber: number + 1, clickCount: 1, pressure: 0) else {
            return ["queued": "false"]
        }
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        return ["queued": "true", "native_source_bounds": NSStringFromRect(source.bounds),
                "native_anchor_rect": NSStringFromRect(rect), "source_flipped": String(source.isFlipped),
                "native_click_location": NSStringFromPoint(location), "toolbar_visible": String(window.toolbar?.isVisible == true)]
    }

    @MainActor func setWorkspaceFullScreenForCheck(_ enabled: Bool) -> Bool {
        guard let window = checkedFullScreenWorkspace
            ?? NSApp.windows.first(where: { $0.toolbar?.identifier == "weibei.workspace" }) else { return false }
        checkedFullScreenWorkspace = window
        if window.styleMask.contains(.fullScreen) != enabled {
            checkedFullScreenEntered = false
            checkedFullScreenExited = false
            window.toggleFullScreen(nil)
        }
        return true
    }

    @MainActor func fullScreenWindowStateForCheck() -> [String: Bool] {
        let workspace = checkedFullScreenWorkspace
            ?? NSApp.windows.first(where: { $0.toolbar?.identifier == "weibei.workspace" })
        var state = ["workspace_found": workspace != nil,
                     "app_active": NSApp.isActive,
                     "workspace_entered_full_screen": checkedFullScreenEntered,
                     "workspace_exited_full_screen": checkedFullScreenExited]
        if let workspace {
            state["workspace_full_screen"] = workspace.styleMask.contains(.fullScreen)
            state["workspace_on_active_space"] = workspace.isOnActiveSpace
        }
        return state
    }

    @MainActor func fullScreenWindowDiagnosticsForCheck() -> [[String: String]] {
        NSApp.windows.map { window in
            var state = ["class": NSStringFromClass(type(of: window)),
             "window_identity": String(describing: ObjectIdentifier(window)),
             "number": String(window.windowNumber),
             "toolbar": window.toolbar.map { String(describing: $0.identifier) } ?? "",
             "toolbar_identity": window.toolbar.map { String(describing: ObjectIdentifier($0)) } ?? "",
             "parent_toolbar": window.parent?.toolbar.map { String(describing: $0.identifier) } ?? "",
             "collection_behavior": String(window.collectionBehavior.rawValue),
             "style_mask": String(window.styleMask.rawValue),
             "frame": NSStringFromRect(window.frame),
             "visible": String(window.isVisible),
             "main_thread": String(Thread.isMainThread),
             "run_loop_mode": RunLoop.current.currentMode?.rawValue ?? "nil",
             "key": String(window.isKeyWindow),
             "main": String(window.isMainWindow),
             "on_active_space": String(window.isOnActiveSpace)]
            state["delegate"] = NativeFileDropDelegate.describe(window.delegate)
            state["checked_workspace_identity"] = checkedFullScreenWorkspace.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
            state["full_screen_notifications"] = fullScreenCheckNotifications.joined(separator: "\n")
            state["toolbar_visible"] = window.toolbar.map { String($0.isVisible) } ?? "nil"
            state["toolbar_visibility_override"] = window.toolbar.flatMap {
                toolbarVisibility.object(forKey: $0).map { String($0.boolValue) }
            } ?? "nil"
            state["toolbar_visibility_changes"] = fullScreenCheckToolbarChanges.joined(separator: "\n")
            if let delegate = window.delegate as? NativeFileDropDelegate {
                state.merge(delegate.fullScreenDiagnostics) { _, new in new }
            }
            return state
        }
    }
#endif

    private func updateToolbarBackground(in window: NSWindow) {
        let owner = window.toolbar?.identifier == "weibei.workspace" ? window : window.parent
        guard let owner, owner.toolbar?.identifier == "weibei.workspace" else { return }
        // 不设 titlebarAppearsTransparent：macOS 27 beta 上它会吞掉窗口模式的工具栏点击（#21）。
        // 直接清标题栏背景视图的不透明度即可透明，命中链不变（2026-09-20 层级 dump 核实）。
        // 窗口模式背景在本窗口的 NSThemeFrame 下；全屏时 AppKit 把工具栏搬进独立宿主窗口。
        var roots: [NSView] = []
        if let frame = owner.contentView?.superview { roots.append(frame) }
        if let host = owner.toolbar?.items.compactMap({ $0.view?.window }).first, host !== owner,
           let content = host.contentView { roots.append(content) }
        // AppKit resets the fill's alpha during its own layout, so clear only the
        // opacity; keep its layout and the native controls intact.
        func hideBackground(_ view: NSView) {
            if NSStringFromClass(type(of: view)) == "NSTitlebarBackgroundView" {
                if view.alphaValue != 0 { view.alphaValue = 0 }
                return
            }
            view.subviews.forEach(hideBackground)
        }
        roots.forEach(hideBackground)
    }
    func pushCursor(_ name: String) {
        switch name {
        case "openHand": NSCursor.openHand.push()
        case "closedHand": NSCursor.closedHand.push()
        case "resizeLeftRight": NSCursor.resizeLeftRight.push()
        case "resizeUpDown": NSCursor.resizeUpDown.push()
        case "crosshair": NSCursor.crosshair.push()
        default: NSCursor.arrow.push()
        }
    }
    func popCursor() { NSCursor.pop() }
    func setCursor(_ name: String) {
        if name == "pointingHand" { NSCursor.pointingHand.set() }
        else { NSCursor.iBeam.set() }
    }
    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func materialWindowCount() -> Int { materials.count }
    @MainActor func presentUpdateNotes(contentItem: NSObject, anchor: NSObject,
                                      sourceRect: CGRect, size: CGSize, dark: Bool,
                                      dismissed: @MainActor @escaping () -> Void) -> NSObject? {
        guard let contentItem = contentItem as? NSToolbarItem, let content = contentItem.view else { return nil }
        let source: NSView
        let usesUIKitWindowCoordinates: Bool
        if let item = anchor as? NSToolbarItem, let view = item.view {
            source = view
            usesUIKitWindowCoordinates = false
        } else if let toolbar = anchor as? NSToolbar,
                  let view = NSApp.windows.first(where: { $0.toolbar === toolbar })?.contentView {
            source = view
            usesUIKitWindowCoordinates = true
        } else { return nil }
        guard source.window != nil else { return nil }
        let popover = NativeUpdateNotesPopover(contentItem: contentItem, content: content,
            sourceView: source, usesUIKitWindowCoordinates: usesUIKitWindowCoordinates, dismissed: dismissed)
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
    @MainActor func registerFloatingResize(id: String, toolbar: NSObject,
        accepts: @MainActor @escaping (CGPoint) -> Bool,
        changed: @MainActor @escaping (CGSize, Bool) -> Void) {
        guard let toolbar = toolbar as? NSToolbar else { return }
        unregisterFloatingResize(id: id)
        floatingResizeTargets[id] = NativeFloatingResizeTarget(toolbar: toolbar, accepts: accepts, changed: changed)
        if floatingResizeMonitor == nil {
            floatingResizeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    guard let self else { return false }
                    return self.handleFloatingResize(event) == nil
                }
                return consumed ? nil : event
            }
        }
    }
    @MainActor func unregisterFloatingResize(id: String) {
        if floatingResizeSession?.id == id { finishFloatingResize() }
        floatingResizeTargets.removeValue(forKey: id)
        if floatingResizeTargets.isEmpty, let floatingResizeMonitor {
            NSEvent.removeMonitor(floatingResizeMonitor)
            self.floatingResizeMonitor = nil
        }
    }
    /// Consume an accepted resize before AppKit can deliver its mouse-down to
    /// WebKit. Cancelling the later UIKit touch cannot undo WebKit's caret move.
    @MainActor private func handleFloatingResize(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDown {
            finishFloatingResize()
            guard !event.modifierFlags.contains(.control), let window = event.window,
                  window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
                  let toolbar = window.toolbar, let point = floatingResizePoint(event, in: window) else { return event }
#if WEIBEI_ACCEPTANCE_CHECKS
            if floatingResizeTargets.values.contains(where: { $0.toolbar === toolbar }) {
                floatingResizeEvents.append(["phase": "candidate", "timestamp": String(event.timestamp),
                    "native_point": NSStringFromPoint(event.locationInWindow), "point": NSStringFromPoint(point),
                    "window_frame": NSStringFromRect(window.frame), "content_bounds": window.contentView.map { NSStringFromRect($0.bounds) } ?? "none",
                    "content_flipped": String(window.contentView?.isFlipped == true), "swallowed": "false"])
            }
#endif
            for (id, target) in floatingResizeTargets where target.toolbar === toolbar {
                guard target.accepts(point) else { continue }
                floatingResizeSession = NativeFloatingResizeSession(id: id, window: window, start: point)
#if WEIBEI_ACCEPTANCE_CHECKS
                floatingResizeEvents.append(["phase": "began", "id": id, "timestamp": String(event.timestamp),
                    "point": NSStringFromPoint(point), "swallowed": "true"])
#endif
                target.changed(.zero, false)
                return nil
            }
            return event
        }
        guard let session = floatingResizeSession else { return event }
        guard let window = session.window, window.isVisible, !window.isMiniaturized,
              let target = floatingResizeTargets[session.id], let point = floatingResizePoint(event, in: window) else {
            finishFloatingResize()
            return nil
        }
        let translation = CGSize(width: point.x - session.start.x, height: point.y - session.start.y)
#if WEIBEI_ACCEPTANCE_CHECKS
        floatingResizeEvents.append(["phase": event.type == .leftMouseUp ? "ended" : "changed", "id": session.id,
            "timestamp": String(event.timestamp), "point": NSStringFromPoint(point),
            "translation": NSStringFromSize(translation), "swallowed": "true"])
#endif
        target.changed(translation, false)
        if event.type == .leftMouseUp { finishFloatingResize() }
        return nil
    }
    @MainActor private func floatingResizePoint(_ event: NSEvent, in window: NSWindow) -> CGPoint? {
        guard let content = window.contentView else { return nil }
        let screenPoint = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
        let point = content.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        let result = CGPoint(x: point.x - content.bounds.minX,
                             y: content.isFlipped ? point.y - content.bounds.minY : content.bounds.maxY - point.y)
        return result.x.isFinite && result.y.isFinite ? result : nil
    }
    @MainActor private func finishFloatingResize() {
        guard let session = floatingResizeSession else { return }
        floatingResizeSession = nil
#if WEIBEI_ACCEPTANCE_CHECKS
        floatingResizeEvents.append(["phase": "finished", "id": session.id,
            "timestamp": String(ProcessInfo.processInfo.systemUptime)])
#endif
        floatingResizeTargets[session.id]?.changed(.zero, true)
    }
#if WEIBEI_ACCEPTANCE_CHECKS
    @MainActor func floatingResizeEventsForCheck() -> [[String: String]] { floatingResizeEvents }
    @MainActor func floatingResizeStateForCheck() -> [String: Bool] {
        ["registered": !floatingResizeTargets.isEmpty, "tracking": floatingResizeSession != nil, "monitor": floatingResizeMonitor != nil]
    }
#endif
    @MainActor func registerFileDrop(
        id: String, toolbar: NSObject,
        targeted: @MainActor @escaping (Bool) -> Void,
        receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void
    ) {
        guard let toolbar = toolbar as? NSToolbar else { return }
        unregisterFileDrop(id: id)
        fileDrops[id] = NativeFileDropRegistration(toolbar: toolbar, targeted: targeted, receive: receive)
        updateFileDrops()
    }
    @MainActor func unregisterFileDrop(id: String) {
        fileDrops.removeValue(forKey: id)?.detach()
    }
    @MainActor func setWorkspaceToolbarVisible(_ visible: Bool, toolbar: NSObject, reduceMotion: Bool) {
        guard let toolbar = toolbar as? NSToolbar else { return }
        toolbarVisibility.setObject(NSNumber(value: visible), forKey: toolbar)
        if let controller = toolbarAutoHide.object(forKey: toolbar) {
            controller.reduceMotion = reduceMotion
        } else {
            toolbarAutoHide.setObject(WorkspaceToolbarAutoHide(toolbar: toolbar, reduceMotion: reduceMotion), forKey: toolbar)
        }
        updateFileDrops()
    }
    @MainActor func unregisterWorkspaceToolbar(toolbar: NSObject) {
        guard let toolbar = toolbar as? NSToolbar else { return }
        toolbarAutoHide.object(forKey: toolbar)?.detach()
        toolbarAutoHide.removeObject(forKey: toolbar)
        toolbarVisibility.removeObject(forKey: toolbar)
    }
    @MainActor func observeToolbarPointer(toolbar: NSObject,
        changed: @MainActor @escaping (CGPoint, Bool) -> Void) -> NSObject? {
        guard let toolbar = toolbar as? NSToolbar,
              let window = NSApp.windows.first(where: { $0.toolbar === toolbar }) else { return nil }
        // AppKit also sees mouse movement over an embedded PDF or web view.
        // The Catalyst view checks its current bounds, including after a Space change.
        let sample: @MainActor (NSEvent?) -> Void = { [weak self, weak window] event in
            guard let window else { return }
            let location: NSPoint
            if let event, event.window === window { location = event.locationInWindow }
            else { location = window.mouseLocationOutsideOfEventStream }
            let point = CGPoint(x: location.x, y: window.frame.height - location.y)
#if WEIBEI_ACCEPTANCE_CHECKS
            if let event, event.window === window, event.type == .leftMouseDown || event.type == .leftMouseUp {
                let phase = event.type == .leftMouseDown ? "down" : "up"
                if phase == "down" { self?.toolbarClickReceipt = [:] }
                self?.toolbarClickReceipt[phase + "_point"] = NSStringFromPoint(point)
                self?.toolbarClickReceipt[phase + "_active"] = String(NSApp.isActive && window.isKeyWindow)
            }
#endif
            let receivesPointer = event?.window === window || window.isMainWindow
            changed(point, NSApp.isActive && window.isVisible && window.isOnActiveSpace && receivesPointer)
        }
        let observer = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .mouseExited, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { event in
            MainActor.assumeIsolated { sample(event) }
            return event
        }
        guard let token = observer as? NSObject else { return nil }
        DispatchQueue.main.async { [weak token] in
            if token != nil { sample(nil) }
        }
        return token
    }
    @MainActor func removeToolbarPointerObserver(_ observer: NSObject) {
        NSEvent.removeMonitor(observer)
    }
    private func updateFileDrops() {
        for window in NSApp.windows {
            guard let toolbar = window.toolbar, let visible = toolbarVisibility.object(forKey: toolbar)?.boolValue else { continue }
            // AppKit manages auto-hiding the title bar in full screen.
            if !window.styleMask.contains(.fullScreen), toolbar.isVisible != visible {
#if WEIBEI_ACCEPTANCE_CHECKS
                fullScreenCheckToolbarChanges.append(String(describing: toolbar.identifier) + " "
                    + String(toolbar.isVisible) + " -> " + String(visible)
                    + " full_screen=" + String(window.styleMask.contains(.fullScreen)))
                if fullScreenCheckToolbarChanges.count > 32 { fullScreenCheckToolbarChanges.removeFirst() }
#endif
                toolbar.isVisible = visible
            }
            MainActor.assumeIsolated { toolbarAutoHide.object(forKey: toolbar)?.refresh(in: window) }
        }
        fileDrops.values.forEach { $0.attach() }
    }
    @MainActor func currentDraggedFileURLs() -> [URL] {
#if WEIBEI_ACCEPTANCE_CHECKS
        if let board = fileDropCheckBoard { return NativeFileDropDelegate.fileURLs(from: board) }
#endif
        return NativeFileDropDelegate.fileURLs(from: NSPasteboard(name: .drag))
    }
    @MainActor func currentDragContainsFilePromises() -> Bool {
        let board: NSPasteboard
#if WEIBEI_ACCEPTANCE_CHECKS
        board = fileDropCheckBoard ?? NSPasteboard(name: .drag)
#else
        board = NSPasteboard(name: .drag)
#endif
        return !(board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) ?? []).isEmpty
    }
#if WEIBEI_ACCEPTANCE_CHECKS
    @MainActor func prepareFileDropCheck(id: String, urls: [URL]) -> [String: Bool] {
        finishFileDropCheck()
        let checks = fileDrops[id]?.check(urls: urls) ?? [:]
        let board = NSPasteboard.withUniqueName()
        board.writeObjects(urls as [NSURL])
        fileDropCheckBoard = board
        return checks
    }
    @MainActor func finishFileDropCheck() {
        fileDropCheckBoard?.releaseGlobally()
        fileDropCheckBoard = nil
    }
#endif
    @MainActor func presentOpenPanel(
        title: String,
        contentTypeIdentifiers: [String],
        allowsMultipleSelection: Bool,
        canChooseDirectories: Bool,
        canChooseFiles: Bool,
        presentationToolbar: NSObject?,
        completion: @MainActor @escaping ([URL], NSError?) -> Void
    ) {
        guard activeOpenPanel == nil else {
            completeOpenPanelFailure(
                code: 1,
                completion: completion
            )
            return
        }
        let owner: NSWindow
        if let toolbar = presentationToolbar as? NSToolbar {
            let roots = NSApp.windows.filter { $0.toolbar === toolbar }
            guard roots.count == 1, let root = roots.first, root.isVisible else {
                completeOpenPanelFailure(
                    code: 2,
                    completion: completion
                )
                return
            }
            var presentationWindow = root
            while let sheet = presentationWindow.attachedSheet { presentationWindow = sheet }
            owner = presentationWindow
        } else {
            guard let keyWindow = NSApp.keyWindow,
                  keyWindow.isVisible,
                  !keyWindow.isMiniaturized,
                  keyWindow.attachedSheet == nil else {
                completeOpenPanelFailure(
                    code: 3,
                    completion: completion
                )
                return
            }
            owner = keyWindow
        }
        guard !(owner is NSOpenPanel) else {
            completeOpenPanelFailure(
                code: 4,
                completion: completion
            )
            return
        }

        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = canChooseDirectories
        panel.canChooseFiles = canChooseFiles
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.allowedContentTypes = contentTypeIdentifiers.map { UTType($0) ?? UTType(importedAs: $0) }
        activeOpenPanel = panel
        panel.beginSheetModal(for: owner) { [weak self] response in
            let urls = response == .OK ? panel.urls : []
            self?.activeOpenPanel = nil
            // Resume Catalyst on the next main-loop turn, after AppKit has detached the sheet.
            DispatchQueue.main.async { completion(urls, nil) }
        }
    }
    @MainActor private func completeOpenPanelFailure(
        code: Int,
        completion: @MainActor ([URL], NSError?) -> Void
    ) {
        WeiBeiLog.workspace.error("code=native_open_panel_failed reason=\(code, privacy: .public)")
        completion([], NSError(
            domain: "WeiBei.NativeOpenPanel",
            code: code
        ))
    }
    @MainActor func observeUpdates(_ observer: @escaping (NSDictionary) -> Void) {
        updateObservation = updateService.$status.combineLatest(
            updateService.$availableUpdate, updateService.$downloadProgress, updateService.$errorDescription
        ).sink { status, update, progress, error in
            var snapshot: [String: Any] = ["status": status.rawValue]
            if let update {
                snapshot["version"] = update.version
                snapshot["notes"] = update.releaseNotesLines
                snapshot["informationOnly"] = update.informationOnly
                snapshot["informationURL"] = update.informationURL
                snapshot["date"] = update.publishedDate
            }
            snapshot["progress"] = progress
            snapshot["error"] = error
            observer(snapshot as NSDictionary)
        }
    }
    @MainActor func checkForUpdates() { updateService.checkForUpdates() }
    @MainActor func installAvailableUpdate(_ save: @escaping (@escaping (Bool) -> Void) -> Void) {
        updateService.prepareForInstallation = {
            await withCheckedContinuation { continuation in
                save { continuation.resume(returning: $0) }
            }
        }
        updateService.installAvailableUpdate()
    }
    deinit {
        if let floatingResizeMonitor { NSEvent.removeMonitor(floatingResizeMonitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

@MainActor private final class NativeFloatingResizeTarget {
    weak var toolbar: NSToolbar?
    let accepts: @MainActor (CGPoint) -> Bool
    let changed: @MainActor (CGSize, Bool) -> Void
    init(toolbar: NSToolbar, accepts: @MainActor @escaping (CGPoint) -> Bool,
         changed: @MainActor @escaping (CGSize, Bool) -> Void) {
        self.toolbar = toolbar; self.accepts = accepts; self.changed = changed
    }
}
private struct NativeFloatingResizeSession {
    let id: String
    weak var window: NSWindow?
    let start: CGPoint
}

/// Own one destination for the whole promised-file drag. AppKit delivers each
/// file separately; wait for the named files before presenting a single review.
@MainActor
private final class NativeFileDropBatch {
    private var objects: [Any]
    private let receive: @MainActor ([URL], [URL], [URL], [String]) -> Void
    private var files: [[URL]]
    private var expected: [Int]
    private var completed: [Int]
    private var scopedURLs: [URL] = []
    private var failures: [String] = []
    private var directory: URL?
    private var configured = false
    private var delivered = false
    private let queue = OperationQueue()

    init(objects: [Any], receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        self.objects = objects
        self.receive = receive
        files = Array(repeating: [], count: objects.count)
        expected = Array(repeating: 0, count: objects.count)
        completed = Array(repeating: 0, count: objects.count)
        queue.qualityOfService = .userInitiated
    }

    func start() {
        let hasPromises = objects.contains { $0 is NSFilePromiseReceiver }
        if hasPromises {
            do {
                let owned = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "WeiBeiDroppedFiles-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                directory = owned
            } catch { failures.append(error.localizedDescription) }
        }
        for (index, object) in objects.enumerated() {
            if let promise = object as? NSFilePromiseReceiver {
                guard let directory else { continue }
                // A failed promise still has a reader callback, even if AppKit
                // could not obtain a filename. fileTypes is not a file count.
                expected[index] = 1
                promise.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: queue) { [self] url, error in
                    let result: Result<URL, Error>
                    if let error { result = .failure(error) }
                    else {
                        let parent = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
                        if url.isFileURL, resolved.path.hasPrefix(parent),
                           FileManager.default.fileExists(atPath: resolved.path) {
                            result = .success(url)
                        } else { result = .failure(CocoaError(.fileReadNoPermission)) }
                    }
                    DispatchQueue.main.async { [self] in
                        guard !delivered else { return }
                        switch result {
                        case .success(let url): files[index].append(url)
                        case .failure(let error): failures.append(error.localizedDescription)
                        }
                        completed[index] += 1
                        finishIfReady()
                    }
                }
                expected[index] = promise.fileNames.isEmpty ? 1 : promise.fileNames.count
            } else if let url = object as? URL, url.isFileURL {
                files[index] = [url]
                if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
            }
        }
        configured = true
        finishIfReady()
    }

    private func finishIfReady() {
        guard configured, !delivered,
              expected.indices.allSatisfy({ completed[$0] >= expected[$0] }) else { return }
        delivered = true
        let ownsPromisedFiles = objects.indices.contains {
            objects[$0] is NSFilePromiseReceiver && !files[$0].isEmpty
        }
        let retainedDirectories = ownsPromisedFiles ? directory.map { [$0] } ?? [] : []
        if !ownsPromisedFiles, let directory { try? FileManager.default.removeItem(at: directory) }
        objects.removeAll()
        receive(files.flatMap { $0 }, scopedURLs, retainedDirectories, failures)
    }
}

/// NSWindow forwards drag destination messages to its delegate. Preserve the
/// existing delegate's window behavior while handling file drags at this level.
private final class NativeFileDropRegistration {
    weak var toolbar: NSToolbar?
    let targeted: @MainActor (Bool) -> Void
    let receive: @MainActor ([URL], [URL], [URL], [String]) -> Void
    private let destinations = NSMapTable<NSWindow, NativeFileDropDelegate>.weakToStrongObjects()

    init(toolbar: NSToolbar, targeted: @MainActor @escaping (Bool) -> Void,
         receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        self.toolbar = toolbar
        self.targeted = targeted
        self.receive = receive
    }
    func attach() {
        guard let toolbar else { return }
        var windows = NSApp.windows.filter { $0.toolbar === toolbar }
        // In full screen, AppKit hosts the toolbar in a separate native window.
        for window in toolbar.items.compactMap({ $0.view?.window }) where !windows.contains(window) {
            windows.append(window)
        }
        for window in windows {
            let delegate: NativeFileDropDelegate
            if let existing = destinations.object(forKey: window) {
                guard window.delegate !== existing else { continue }
                existing.original = window.delegate
                delegate = existing
            } else {
                delegate = NativeFileDropDelegate(original: window.delegate, targeted: targeted, receive: receive)
                destinations.setObject(delegate, forKey: window)
            }
            window.delegate = delegate
            let promisedTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
            window.registerForDraggedTypes([.fileURL] + promisedTypes)
        }
    }
    @MainActor func detach() {
        for window in destinations.keyEnumerator().allObjects.compactMap({ $0 as? NSWindow }) {
            guard let delegate = destinations.object(forKey: window), window.delegate === delegate else { continue }
            window.delegate = delegate.original
        }
        destinations.removeAllObjects()
        targeted(false)
    }
#if WEIBEI_ACCEPTANCE_CHECKS
    @MainActor func check(urls: [URL]) -> [String: Bool] {
        attach()
        let windows = destinations.keyEnumerator().allObjects.compactMap { $0 as? NSWindow }
        guard let window = windows.first(where: { $0.toolbar === toolbar }),
              let delegate = destinations.object(forKey: window) else { return [:] }
        // Scene transitions may replace AppKit's original delegate. Keep the
        // registration bound and continue forwarding to the latest delegate.
        window.delegate = delegate.original
        attach()
        let rebound = window.delegate === delegate
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects(urls as [NSURL])
        let loaded = NativeFileDropDelegate.fileURLs(from: board)
        // The real Finder payload reaches AppKit as file URLs, even when
        // Catalyst would expose only content-type + Finder node providers.
        let roundTrip = loaded == urls
        board.clearContents()
        board.setString("pane-id", forType: .string)
        let rejectsText = NativeFileDropDelegate.fileObjects(from: board).isEmpty
        board.clearContents()
        let promiseSource = NativeFileDropCheckPromise()
        board.writeObjects([NSFilePromiseProvider(fileType: "public.plain-text", delegate: promiseSource)])
        let acceptsPromise = !NativeFileDropDelegate.fileObjects(from: board).isEmpty
        board.clearContents()
        board.writeObjects(urls as [NSURL])
        return ["registered_window": window.delegate === delegate,
                "file_urls_preserved": roundTrip, "text_rejected": rejectsText,
                "reattached_after_delegate_change": rebound,
                "promised_file_recognized": acceptsPromise]
    }
#endif
}

#if WEIBEI_ACCEPTANCE_CHECKS
private final class NativeFileDropCheckPromise: NSObject, NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        "file-drop-check.txt"
    }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void) {
        // Classification must not request the source's bytes before a drop.
        completionHandler(CocoaError(.fileWriteUnknown))
    }
}
#endif

private final class NativeFileDropDelegate: NSObject, NSWindowDelegate, NSDraggingDestination {
#if WEIBEI_ACCEPTANCE_CHECKS
    weak var original: (any NSWindowDelegate)? {
        didSet {
            if original !== oldValue {
                originalChanges.append(Self.describe(oldValue) + " -> " + Self.describe(original))
                if originalChanges.count > 16 { originalChanges.removeFirst() }
            }
        }
    }
    private var originalChanges: [String] = []
    private var fullScreenQueries: [String: String] = [:]
    private var fullScreenForwards: [String: String] = [:]
    static func describe(_ delegate: AnyObject?) -> String {
        guard let delegate else { return "nil" }
        return String(reflecting: type(of: delegate)) + " " + String(describing: ObjectIdentifier(delegate))
    }
    var fullScreenDiagnostics: [String: String] {
        ["file_drop_original_delegate": Self.describe(original),
         "file_drop_original_changes": originalChanges.joined(separator: "\n"),
         "file_drop_full_screen_queries": fullScreenQueries.keys.sorted().map { $0 + ": " + fullScreenQueries[$0]! }.joined(separator: "\n"),
         "file_drop_full_screen_forwards": fullScreenForwards.keys.sorted().map { $0 + ": " + fullScreenForwards[$0]! }.joined(separator: "\n")]
    }
#else
    weak var original: (any NSWindowDelegate)?
#endif
    let targeted: @MainActor (Bool) -> Void
    let receive: @MainActor ([URL], [URL], [URL], [String]) -> Void
    init(original: (any NSWindowDelegate)?, targeted: @MainActor @escaping (Bool) -> Void,
         receive: @MainActor @escaping ([URL], [URL], [URL], [String]) -> Void) {
        self.original = original; self.targeted = targeted; self.receive = receive
        super.init()
#if WEIBEI_ACCEPTANCE_CHECKS
        originalChanges = [Self.describe(original)]
#endif
    }
    override func responds(to selector: Selector!) -> Bool {
#if WEIBEI_ACCEPTANCE_CHECKS
        let response = super.responds(to: selector) || original?.responds(to: selector) == true
        if let selector {
            let name = NSStringFromSelector(selector)
            if name.contains("FullScreen") {
                fullScreenQueries[name] = String(response) + " " + Self.describe(original)
            }
        }
        return response
#else
        return super.responds(to: selector) || original?.responds(to: selector) == true
#endif
    }
    override func forwardingTarget(for selector: Selector!) -> Any? {
#if WEIBEI_ACCEPTANCE_CHECKS
        let target = original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        if let selector {
            let name = NSStringFromSelector(selector)
            if name.contains("FullScreen") {
                fullScreenForwards[name] = target.map { Self.describe($0 as AnyObject) } ?? "nil"
            }
        }
        return target
#else
        return original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
#endif
    }
    static func fileURLs(from board: NSPasteboard) -> [URL] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    // Read one representation per item. A promised file may also publish an
    // address; prefer its promised bytes rather than receiving it twice.
    static func fileObjects(from board: NSPasteboard) -> [Any] {
        board.readObjects(forClasses: [NSFilePromiseReceiver.self, NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) ?? []
    }
    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = !Self.fileObjects(from: sender.draggingPasteboard).isEmpty
        targeted(accepted)
        return accepted ? .copy : []
    }
    func draggingExited(_ sender: (any NSDraggingInfo)?) { targeted(false) }
    func draggingEnded(_ sender: any NSDraggingInfo) { targeted(false) }
    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !Self.fileObjects(from: sender.draggingPasteboard).isEmpty
    }
    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { receiveDrop(from: sender.draggingPasteboard) }
    @MainActor func receiveDrop(from board: NSPasteboard) -> Bool {
        targeted(false)
        let objects = Self.fileObjects(from: board)
        guard !objects.isEmpty else { return false }
        NativeFileDropBatch(objects: objects, receive: receive).start()
        return true
    }
}

/// Reading content must not install the modal dismissal layer that consumes
/// the first real click on a Catalyst toolbar button.
@MainActor private final class NativeUpdateNotesPopover: NSPopover, NSPopoverDelegate {
    private let contentItem: NSToolbarItem
    private var deactivationObserver: NSObjectProtocol?
    weak var sourceView: NSView?
    let usesUIKitWindowCoordinates: Bool
    var dismissed: (@MainActor () -> Void)?

    init(contentItem: NSToolbarItem, content: NSView, sourceView: NSView,
         usesUIKitWindowCoordinates: Bool, dismissed: @MainActor @escaping () -> Void) {
        self.contentItem = contentItem
        self.sourceView = sourceView
        self.usesUIKitWindowCoordinates = usesUIKitWindowCoordinates
        self.dismissed = dismissed
        super.init()
        behavior = .applicationDefined
        animates = false
        delegate = self
        let controller = ContentController()
        controller.view = content
        controller.cancel = { [weak self] in self?.close() }
        contentViewController = controller
        deactivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.close() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    deinit {
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
    }
    func update(sourceRect: CGRect, size: CGSize, dark: Bool) {
        guard sourceView?.window != nil else { close(); return }
        if contentSize != size { contentSize = size }
        // Before show(relativeTo:of:preferredEdge:), AppKit has no anchor edge.
        let rect = anchorRect(sourceRect)
        if isShown, positioningRect != rect { positioningRect = rect }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if self.appearance != appearance { self.appearance = appearance }
    }
    func anchorRect(_ rect: CGRect) -> CGRect {
        guard usesUIKitWindowCoordinates, let sourceView else { return rect }
        let bounds = sourceView.bounds
        return CGRect(x: bounds.minX + rect.minX,
            y: sourceView.isFlipped ? bounds.minY + rect.minY : bounds.maxY - rect.maxY,
            width: rect.width, height: rect.height)
    }
    func popoverDidClose(_ notification: Notification) {
        let callback = dismissed
        dismissed = nil
        callback?()
    }
    private final class ContentController: NSViewController {
        var cancel: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { cancel?() }
    }
}
