import AppKit
import XCTest
@testable import WeiBei

final class WorkspaceToolbarAutoHideTests: XCTestCase {
    @MainActor
    private final class ToolbarItems: NSObject, NSToolbarDelegate {
        let identifiers = ["weibei.navigation", "panes", "settings"].map { NSToolbarItem.Identifier($0) }
        var navigationWidth: NSLayoutConstraint?
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            let item = NSToolbarItem(itemIdentifier: identifier)
            let button = NSButton(title: identifier.rawValue, target: nil, action: nil)
            button.frame = NSRect(x: 0, y: 0, width: 90, height: 28)
            // Keep the fixture's size fixed before AppKit's deferred toolbar
            // layout; text fitting is independent of the visibility behavior.
            let width = button.widthAnchor.constraint(equalToConstant: 90)
            if identifier == identifiers.first { navigationWidth = width }
            NSLayoutConstraint.activate([width, button.heightAnchor.constraint(equalToConstant: 28)])
            item.view = button
            return item
        }
    }

    @MainActor
    func testNavigationGrowthKeepsNewRightEdgeClickableAndReadingAreaStable() async throws {
        let items = ToolbarItems()
        let (window, toolbar, controller) = makeWindow(items)
        defer { controller.detach(); window.close() }
        let navigation = try XCTUnwrap(toolbar.items.first?.view)
        let width = try XCTUnwrap(items.navigationWidth)
        let readingRect = window.contentLayoutRect
        controller.revealingUpdate = true
        XCTAssertTrue(controller.controlsVisible)
        for newWidth in [120, 190, 90] as [CGFloat] {
            width.constant = newWidth
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            controller.refresh(in: window)
            XCTAssertEqual(navigation.bounds.width, newWidth, accuracy: 1)
            let point = navigation.convert(NSPoint(x: newWidth - 1, y: navigation.bounds.midY), to: nil)
            let region = controller.hoverRegion
            XCTAssertTrue(region.bounds.contains(region.convert(point, from: nil)))
            XCTAssertNil(region.hitTest(region.convert(point, from: nil)))
            XCTAssertTrue(controller.shouldDeliverMouseDown(at: point))
            XCTAssertGreaterThan(opacity(navigation), 0.99)
            XCTAssertEqual(window.contentLayoutRect, readingRect)
        }
        controller.setPointerInside(true)
        controller.revealingUpdate = false
        XCTAssertTrue(controller.controlsVisible)
        controller.setPointerInside(false)
        try await waitForVisibility(false, of: controller)
        XCTAssertLessThan(opacity(navigation), 0.01)
        controller.revealingUpdate = true
        XCTAssertGreaterThan(opacity(navigation), 0.99)
        controller.revealingUpdate = false
        try await waitForVisibility(false, of: controller)
    }

    @MainActor
    private func makeWindow(_ delegate: ToolbarItems) -> (NSWindow, NSToolbar, WorkspaceToolbarAutoHide) {
        _ = NSApplication.shared
        // Build native chrome without ordering a window onto the user's desktop.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: UUID().uuidString)
        toolbar.delegate = delegate
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let controller = WorkspaceToolbarAutoHide(toolbar: toolbar)
        controller.refresh(in: window)
        return (window, toolbar, controller)
    }

    @MainActor
    private func opacity(_ view: NSView, drawsWindowButton: Bool = false) -> CGFloat {
        var result = drawsWindowButton ? CGFloat(view.layer?.opacity ?? Float(view.alphaValue)) : view.alphaValue
        var current = view.superview
        while let value = current { result *= value.alphaValue; current = value.superview }
        return result
    }

    @MainActor
    private func animations(in view: NSView) -> [CABasicAnimation] {
        guard let layer = view.layer else { return [] }
        return (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) as? CABasicAnimation }
    }

    @MainActor
    private func waitForVisibility(_ visible: Bool, of controller: WorkspaceToolbarAutoHide) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while controller.controlsVisible != visible && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(controller.controlsVisible, visible)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 0.6, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testAllControlsHideTogetherWithoutMovingReadingArea() async throws {
        let items = ToolbarItems()
        let (window, toolbar, controller) = makeWindow(items)
        defer { controller.detach(); window.close() }
        let views = toolbar.items.compactMap(\.view)
        XCTAssertEqual(views.count, 3)
        let windowButtons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        XCTAssertEqual(windowButtons.count, 3)
        XCTAssertNotNil(controller.hoverRegion.superview)
        let readingRect = window.contentLayoutRect
        let frames = views.map { $0.convert($0.bounds, to: nil) }
        XCTAssertTrue(views.allSatisfy { opacity($0) < 0.01 })
        XCTAssertTrue(windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) < 0.01 })
        XCTAssertTrue(windowButtons.allSatisfy { $0.alphaValue > 0.99 },
                      "The hidden lights still reserve their slots in AppKit layout")
        let windowButtonsRight = try XCTUnwrap(windowButtons.map { $0.convert($0.bounds, to: nil).maxX }.max())
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(frames.first).minX, windowButtonsRight)

        controller.setPointerInside(true)
        XCTAssertFalse(controller.controlsVisible)
        controller.setPointerInside(false)
        try await Task.sleep(for: ToolbarHoverTiming.delay(showing: true) + .milliseconds(50))
        XCTAssertFalse(controller.controlsVisible, "A crossing must cancel the pending reveal")

        controller.setPointerInside(true)
        try await waitForVisibility(true, of: controller)
        let navigation = try XCTUnwrap(views.first)
        XCTAssertTrue(animations(in: navigation).contains { $0.keyPath == "transform.translation.x" })
        XCTAssertTrue(windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) < 0.01 },
                      "Traffic lights wait for the navigation to clear")
        XCTAssertTrue(windowButtons.allSatisfy { $0.layer != nil }, "The first reveal needs a drawable layer before any light becomes visible")
        XCTAssertEqual(views.map { $0.convert($0.bounds, to: nil) }, frames)
        await waitUntil(timeout: 0.5) {
            views.allSatisfy { opacity($0) > 0.99 }
                && windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) > 0.99 }
        }
        XCTAssertTrue(views.allSatisfy { opacity($0) > 0.99 })
        XCTAssertTrue(windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) > 0.99 })
        XCTAssertEqual(window.contentLayoutRect, readingRect)
        XCTAssertEqual(views.map { $0.convert($0.bounds, to: nil) }, frames)

        controller.setPointerInside(false)
        await waitUntil(timeout: 0.6) {
            views.allSatisfy { opacity($0) < 0.01 }
                && windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) < 0.01 }
        }
        XCTAssertTrue(views.allSatisfy { opacity($0) < 0.01 })
        XCTAssertTrue(windowButtons.allSatisfy { opacity($0, drawsWindowButton: true) < 0.01 },
                      "Settings and window controls must follow the same hide rule")
        XCTAssertTrue(toolbar.isVisible, "Hiding the native toolbar would change the safe area")
        XCTAssertEqual(window.contentLayoutRect, readingRect)
        XCTAssertEqual(views.map { $0.convert($0.bounds, to: nil) }, frames)
    }

    @MainActor
    func testClickDuringDwellRevealsHiddenWindowButtonsBeforeTheyCanAct() throws {
        let items = ToolbarItems()
        let (window, _, controller) = makeWindow(items)
        defer { controller.detach(); window.close() }
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let location = close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil)
        controller.setPointerInside(true)
        XCTAssertFalse(controller.shouldDeliverMouseDown(at: location))
        XCTAssertTrue(controller.controlsVisible)
        XCTAssertTrue(controller.shouldDeliverMouseDown(at: location))
    }

    @MainActor
    func testReducingMotionDuringRevealFadesNativeButtonsInPlace() async throws {
        let items = ToolbarItems()
        let (window, toolbar, controller) = makeWindow(items)
        defer { controller.detach(); window.close() }
        let navigation = try XCTUnwrap(toolbar.items.first?.view)
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))

        controller.setPointerInside(true)
        try await waitForVisibility(true, of: controller)
        controller.reduceMotion = true

        XCTAssertFalse(animations(in: navigation).contains { $0.keyPath == "transform.translation.x" })
        let fade = try XCTUnwrap(animations(in: close).first { $0.keyPath == "opacity" })
        XCTAssertEqual(fade.fromValue as? Float, 0)
        XCTAssertEqual(fade.toValue as? Float, 1)
        XCTAssertGreaterThan(opacity(close, drawsWindowButton: true), 0.99)
    }

    @MainActor
    func testReentryCancelsPendingHideAndDetachRestoresChrome() async throws {
        let items = ToolbarItems()
        let (window, toolbar, controller) = makeWindow(items)
        defer { controller.detach(); window.close() }
        controller.setPointerInside(true)
        try await waitForVisibility(true, of: controller)
        controller.setPointerInside(false)
        controller.setPointerInside(true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(controller.controlsVisible)
        XCTAssertTrue(toolbar.items.compactMap(\.view).allSatisfy { opacity($0) > 0.99 })
        controller.setPointerInside(false)
        try await waitForVisibility(false, of: controller)
        controller.setPointerInside(true)
        XCTAssertTrue(controller.controlsVisible, "Reversing a fade must not wait through another dwell")
        XCTAssertFalse(animations(in: try XCTUnwrap(toolbar.items.first?.view)).contains { $0.keyPath == "transform.translation.x" })
        controller.setPointerInside(false)
        controller.detach()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(controller.hoverRegion.superview)
        XCTAssertTrue(toolbar.items.compactMap(\.view).allSatisfy { opacity($0) > 0.99 })
    }

    @MainActor
    func testHoverRegionPassesClicksAndKeepsWindowDragArea() {
        let region = WorkspaceToolbarHoverRegion(frame: NSRect(x: 0, y: 0, width: 700, height: 40))
        XCTAssertNil(region.hitTest(NSPoint(x: 20, y: 20)))
        XCTAssertNil(region.hitTest(NSPoint(x: 350, y: 20)))
        XCTAssertNil(region.hitTest(NSPoint(x: 680, y: 20)))
    }
}
