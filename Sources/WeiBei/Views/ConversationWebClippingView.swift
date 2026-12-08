#if !targetEnvironment(macCatalyst)
import AppKit
import WebKit

/// Shared clipping container for embedded chat WebViews: forwards vertical wheel to the outer ScrollView.
final class ConversationWebClippingView: NSView {
    let webView: WKWebView
    var onViewportLayout: ((CGSize) -> Void)?
    private var scrollWheelMonitor: Any?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        (wantsLayer, webView.wantsLayer) = (true, true)
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        webView.layer?.masksToBounds = true
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    deinit { removeScrollWheelMonitor() }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        syncClippingAfterHierarchyChange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateScrollWheelMonitor()
        syncClippingAfterHierarchyChange()
    }

    override func layout() {
        super.layout()
        webView.frame = bounds
        onViewportLayout?(bounds.size)
        refreshViewportClipping()
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX), let outer = nearestScrollView() { return outer.scrollWheel(with: event) }
        super.scrollWheel(with: event)
    }

    @discardableResult
    func forwardScrollWheel(_ event: NSEvent, in eventWindow: NSWindow?, at locationInWindow: NSPoint) -> Bool {
        guard eventWindow === window, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
              let contentView = window?.contentView,
              let hit = contentView.hitTest(contentView.convert(locationInWindow, from: nil)),
              hit === self || hit.isDescendant(of: self),
              let outer = nearestScrollView() else { return false }
        outer.scrollWheel(with: event)
        return true
    }

    func refreshViewportClipping() {
        enforceScrollClipping()
        webView.layer?.mask = nil
        webView.isHidden = false
    }

    private func syncClippingAfterHierarchyChange() {
        webView.isHidden = false
        enforceScrollClipping()
        DispatchQueue.main.async { [weak self] in self?.enforceScrollClipping() }
    }

    private func updateScrollWheelMonitor() {
        guard window != nil else { return removeScrollWheelMonitor() }
        guard scrollWheelMonitor == nil else { return }
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.forwardScrollWheel(event, in: event.window, at: event.locationInWindow) == true ? nil : event
        }
    }

    private func removeScrollWheelMonitor() {
        guard let scrollWheelMonitor else { return }
        NSEvent.removeMonitor(scrollWheelMonitor)
        self.scrollWheelMonitor = nil
    }

    private func nearestScrollView() -> NSScrollView? { sequence(first: superview, next: { $0?.superview }).compactMap { $0 as? NSScrollView }.first }

    private func enforceScrollClipping() {
        guard let clip = sequence(first: superview, next: { $0?.superview })
            .compactMap({ ($0 as? NSClipView) ?? ($0 as? NSScrollView)?.contentView }).first else { return }
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
    }
}
#endif
