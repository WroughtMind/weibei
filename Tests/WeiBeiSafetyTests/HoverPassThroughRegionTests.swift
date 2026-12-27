import AppKit
import SwiftUI
import XCTest
@testable import WeiBei

final class HoverPassThroughRegionTests: XCTestCase {
    @MainActor
    func testHiddenReaderTriggerFitsTheCenteredTitleAndLeavesTheDocumentClickable() throws {
        _ = NSApplication.shared
        let root = NSHostingView(rootView: Color.white.overlay(alignment: .top) {
            ImmersiveHoverTitleView(mark: "READ", title: "Lecture 6", appearanceMode: .paper) {
                Button("List") {}
            }
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }
        root.layoutSubtreeIfNeeded()

        func findProbe(in view: NSView) -> HoverPassThroughTrackingView? {
            if let probe = view as? HoverPassThroughTrackingView { return probe }
            for child in view.subviews {
                if let probe = findProbe(in: child) { return probe }
            }
            return nil
        }
        let probe = try XCTUnwrap(findProbe(in: root))
        let frame = probe.convert(probe.bounds, to: root)
        XCTAssertGreaterThan(frame.width, 0)
        XCTAssertEqual(frame.midX, root.bounds.midX, accuracy: 1)
        XCTAssertFalse(frame.contains(CGPoint(x: root.bounds.minX + 8, y: frame.midY)))
        XCTAssertFalse(frame.contains(CGPoint(x: root.bounds.maxX - 8, y: frame.midY)))
        XCTAssertNil(probe.hitTest(CGPoint(x: probe.bounds.midX, y: probe.bounds.midY)))
    }

    @MainActor
    func testHoverProbeDoesNotClaimClicks() {
        let view = HoverPassThroughTrackingView(onHoverChange: { _ in })
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 36)

        XCTAssertNil(view.hitTest(NSPoint(x: 620, y: 18)), "top-right HTML theme buttons sit under this probe")
        XCTAssertNil(view.hitTest(NSPoint(x: 12, y: 8)))
        XCTAssertNil(view.hitTest(NSPoint(x: 320, y: 35)))
    }
}
