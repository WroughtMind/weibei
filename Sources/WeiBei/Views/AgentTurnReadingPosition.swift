#if !targetEnvironment(macCatalyst)
import AppKit
#endif
import Foundation
import SwiftUI

final class AgentTurnReadingPositionModel { var passedByMessageID: [UUID: Bool] = [:] }

#if !targetEnvironment(macCatalyst)
struct AgentTurnReadingPositionProbe: NSViewRepresentable {
    var messageID: UUID, onChange: (UUID, Bool) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        (view.messageID, view.onChange) = (messageID, onChange)
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        (nsView.messageID, nsView.onChange) = (messageID, onChange)
        nsView.ensureObserversInstalled()
        nsView.report()
    }

    final class ProbeView: NSView {
        var messageID: UUID?, onChange: ((UUID, Bool) -> Void)?
        private var observers: [NSObjectProtocol] = [], lastReported: Bool?
        private weak var observedClipView: NSClipView?

        override func layout() {
            super.layout()
            ensureObserversInstalled()
            report()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ensureObserversInstalled()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            ensureObserversInstalled()
        }

        fileprivate func report() {
            guard let clipView = enclosingScrollView?.contentView, window != nil, bounds.width > 1, bounds.height > 1 else { return }
            let frameInClip = convert(bounds, to: clipView), offset = clipView.bounds.height * 0.32
            let passed = clipView.isFlipped ? frameInClip.minY <= clipView.bounds.minY + offset : frameInClip.maxY >= clipView.bounds.maxY - offset
            guard passed != lastReported, let id = messageID else { return }
            lastReported = passed
            DispatchQueue.main.async { [weak self] in self?.onChange?(id, passed) }
        }

        fileprivate func ensureObserversInstalled() {
            guard let clipView = enclosingScrollView?.contentView, observedClipView !== clipView else { return }
            observers.forEach(NotificationCenter.default.removeObserver)
            observedClipView = clipView
            clipView.postsBoundsChangedNotifications = true
            observers = [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: clipView, queue: .main) { [weak self] _ in self?.report() }
            }
            report()
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
#endif
