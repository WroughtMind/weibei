import SwiftUI
import WeiBeiCore

/// The probe follows the resting layout of the controls, even while they are
/// transparent. It never owns clicks on the reading surface.
struct ToolbarHoverRegion: ViewModifier {
    let identifier: String
    var fullScreenEdgeInset: CGFloat? = nil
    var activationHeight: CGFloat? = nil
    var slipHeight: CGFloat = 0
    var controlsInteractive: Bool
    @Binding var visible: Bool
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    private enum Target { case probe, controls }
    @State private var targets: Set<Target> = []
    @State private var crossedAt = ContinuousClock.now
    @State private var fadeOutEnds = ContinuousClock.now

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                // Pane probes track the whole surface, including native buttons.
                // A tab removed under the pointer can lose SwiftUI's exit event.
                // Only the full-screen workspace bar needs a separate edge handoff.
                if activationHeight == nil { pointerChanged(.controls, inside: inside) }
            }
            .allowsHitTesting(controlsInteractive)
            .background(alignment: .bottom) {
                // Hidden tabs are document space. Once revealed, the whole surface
                // stays active from the title through the last close button.
                let height = controlsInteractive ? nil : activationHeight
#if targetEnvironment(macCatalyst)
                HoverPassThroughRegion(fullScreenEdgeInset: fullScreenEdgeInset, identifier: identifier, toolbarVisible: controlsInteractive, slipHeight: slipHeight) {
                    pointerChanged(.probe, inside: $0)
                }
                .frame(height: height).allowsHitTesting(false)
#else
                HoverPassThroughRegion(identifier: identifier) { pointerChanged(.probe, inside: $0) }
                    .frame(height: height)
#endif
            }
            .task(id: crossedAt) {
                let inside = !targets.isEmpty
                guard inside != visible else { return }
                // A returning pointer can still see the controls during a fade.
                // Reverse that fade immediately, even after the leave grace.
                let reversingFade = inside && crossedAt < fadeOutEnds
                if !reversingFade {
                    var delay = ToolbarHoverTiming.delay(showing: inside)
#if targetEnvironment(macCatalyst)
                    // The Catalyst probe already waited for a steady pointer. Keep a
                    // short exit grace while crossing from the title to a paper tab.
                    if activationHeight != nil { delay = inside ? .zero : .seconds(WeiBeiMotionTokens.durationSmExit) }
#endif
                    let deadline = crossedAt + delay
                    try? await Task.sleep(until: deadline, clock: .continuous)
                }
                guard !Task.isCancelled else { return }
                let duration = ToolbarHoverTiming.duration(showing: inside, reduceMotion: reduceMotion)
                if !inside { fadeOutEnds = .now + .seconds(duration) }
                let animation = ToolbarHoverTiming.curve(showing: inside)
                    .animation(duration)
                withAnimation(reduceMotion ? nil : animation) { visible = inside }
            }
    }

    private func pointerChanged(_ target: Target, inside: Bool) {
        guard targets.contains(target) != inside else { return }
        let wasEmpty = targets.isEmpty
        if inside { targets.insert(target) } else { targets.remove(target) }
        // A newly interactive button can take hover from the underlying document.
        if wasEmpty != targets.isEmpty { crossedAt = .now }
    }
}

#if !targetEnvironment(macCatalyst)
import AppKit

struct HoverPassThroughRegion: NSViewRepresentable {
    var identifier: String? = nil
    var onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverPassThroughTrackingView {
        HoverPassThroughTrackingView(onHoverChange: onHoverChange)
    }

    func updateNSView(_ view: HoverPassThroughTrackingView, context: Context) {
        view.onHoverChange = onHoverChange
        view.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
    }
}

final class HoverPassThroughTrackingView: NSView {
    var onHoverChange: (Bool) -> Void
    private var activeTrackingArea: NSTrackingArea?

    init(onHoverChange: @escaping (Bool) -> Void) {
        self.onHoverChange = onHoverChange
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let activeTrackingArea { removeTrackingArea(activeTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        activeTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange(false) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
