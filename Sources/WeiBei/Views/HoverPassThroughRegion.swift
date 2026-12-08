import SwiftUI

/// The probe follows the resting layout of the controls, even while they are
/// transparent. It never owns clicks on the reading surface.
struct ToolbarHoverRegion: ViewModifier {
    let identifier: String
    var topEdgeInset: CGFloat = 0
    @Binding var visible: Bool
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @State private var inside = false
    @State private var crossedAt = ContinuousClock.now
    @State private var fadeOutEnds = ContinuousClock.now

    func body(content: Content) -> some View {
        content
            .background {
#if targetEnvironment(macCatalyst)
                HoverPassThroughRegion(topEdgeInset: topEdgeInset, identifier: identifier, onHoverChange: pointerChanged)
#else
                HoverPassThroughRegion(identifier: identifier, onHoverChange: pointerChanged)
#endif
            }
            .task(id: crossedAt) {
                guard inside != visible else { return }
                // A returning pointer can still see the controls during a fade.
                // Reverse that fade immediately, even after the leave grace.
                let reversingFade = inside && crossedAt < fadeOutEnds
                if !reversingFade {
                    let deadline = crossedAt + ToolbarHoverTiming.delay(showing: inside)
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

    private func pointerChanged(_ isInside: Bool) {
        guard inside != isInside else { return }
        crossedAt = .now
        inside = isInside
    }
}

#if !targetEnvironment(macCatalyst)
import AppKit

/// Hover probe that never wins hit-testing. Clicks fall through to the
/// document underneath (HTML controls, PDF selection, note editor).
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
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let activeTrackingArea {
            removeTrackingArea(activeTrackingArea)
        }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        let trackingArea = NSTrackingArea(rect: .zero, options: options, owner: self)
        addTrackingArea(trackingArea)
        activeTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange(false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

#endif
