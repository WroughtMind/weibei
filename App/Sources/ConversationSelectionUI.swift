import UIKit
import SwiftUI
import WeiBeiCore

struct ConversationSelectionPanelProbe: UIViewRepresentable {
    let position: CGPoint?
    func makeUIView(context: Context) -> PanelView {
        let v = PanelView()
        (v.isUserInteractionEnabled, v.accessibilityElementsHidden) = (false, true)
        return v
    }
    func updateUIView(_ view: PanelView, context: Context) {
        if view.lastPosition != position {
            view.lastPosition = position
            view.setNeedsLayout()
        }
        view.reportGeometry()
    }

    final class PanelView: UIView {
        static let geometryDidChange = Notification.Name("WeiBeiConversationSelectionPanelGeometryChanged")
        private static let panels = NSHashTable<PanelView>.weakObjects()
        var lastPosition: CGPoint?
        private weak var reportedWindow: UIWindow?
        private var reportedFrame = CGRect.null

        override func didMoveToWindow() {
            super.didMoveToWindow()
            (reportedWindow, reportedFrame) = (nil, .null)
            guard window != nil else {
                Self.panels.remove(self)
                return DispatchQueue.main.async { NotificationCenter.default.post(name: Self.geometryDidChange, object: nil) }
            }
            Self.panels.add(self)
            reportGeometry()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            reportGeometry()
        }
        func reportGeometry() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let frame = window.map { self.convert(self.bounds, to: $0) } ?? .null
                guard reportedWindow !== window || reportedFrame != frame else { return }
                (reportedWindow, reportedFrame) = (window, frame)
                NotificationCenter.default.post(name: Self.geometryDidChange, object: self)
            }
        }
        static func rectangles(in view: UIView) -> [CGRect] {
            guard let window = view.window else { return [] }
            return panels.allObjects.compactMap { panel in
                guard panel.window === window, !sequence(first: panel as UIView, next: \.superview).contains(where: { $0.isHidden || $0.alpha == 0 }) else { return nil }
                let frame = panel.convert(panel.bounds, to: view)
                return frame.isEmpty || frame.isNull ? nil : frame
            }
        }
    }
}

final class ConversationSelectionPressObserver: UIGestureRecognizer {
    var pressed: ((CGPoint, UIView?) -> Void)?, moved: ((CGPoint) -> Void)?, released: (() -> Void)?
    private var didMove = false
    init() {
        super.init(target: nil, action: nil)
        (cancelsTouchesInView, delaysTouchesBegan, delaysTouchesEnded) = (false, false, false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func shouldReceive(_ event: UIEvent) -> Bool { event.type == .touches && event.buttonMask.contains(.primary) && !event.modifierFlags.contains(.control) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        didMove = false
        pressed?(t.location(in: view), t.view)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        didMove = true
        moved?(t.location(in: view))
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if didMove, let t = touches.first { moved?(t.location(in: view)) }
        touchesCancelled(touches, with: event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        released?()
        state = .failed
    }
}

final class ConversationSelectionActionButton: UIButton {
    private let symbol = UIImageView(), label = UILabel()
    private var ink = UIColor.label { didSet { refreshBackground() } }
    private var pointerInside = false { didSet { refreshBackground() } }
    override var isHighlighted: Bool { didSet { refreshBackground() } }
    override var alignmentRectInsets: UIEdgeInsets { .zero }

    override init(frame: CGRect) {
        super.init(frame: frame)
        (symbol.contentMode, symbol.isUserInteractionEnabled, label.isUserInteractionEnabled) = (.scaleAspectFit, false, false)
        [symbol, label].forEach(addSubview)
        (isAccessibilityElement, layer.cornerRadius, isPointerInteractionEnabled) = (true, 6, true)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func update(title: String, symbol name: String, ink: UIColor, scale: CGFloat) {
        symbol.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12 * scale))
        (self.ink, symbol.tintColor, label.text, label.font, label.textColor, accessibilityLabel) = (ink, ink, title, .systemFont(ofSize: 12 * scale, weight: .medium), ink, title)
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let s = bounds.height / 28
        symbol.frame = CGRect(x: 6 * s, y: 7 * s, width: 14 * s, height: 14 * s)
        label.frame = CGRect(x: 25 * s, y: 0, width: bounds.width - 30 * s, height: bounds.height)
    }
    func setHovered(_ value: Bool) { pointerInside = value }
    private func refreshBackground() { backgroundColor = ink.withAlphaComponent(isHighlighted ? 0.18 : pointerInside ? 0.10 : 0) }
    @objc private func hover(_ g: UIHoverGestureRecognizer) { pointerInside = g.state == .began || g.state == .changed }
}

final class ConversationSelectionActions: UIView {
    enum CopyFeedback { case none, inActions, confirmation }

    let copyButton = ConversationSelectionActionButton(frame: .zero), quoteButton = ConversationSelectionActionButton(frame: .zero)
    private let material = UIVisualEffectView(), separator = UIView()
    private var textScale: CGFloat = 1, language: WeiBeiInterfaceLanguage = .chinese, ink = UIColor.label
    var copiedTitle: String { language.text("已复制", "Copied") }
    var copySelectedText: (() -> Void)?, quoteSelectedText: (() -> Void)?
    var copyFeedback: CopyFeedback = .none {
        didSet {
            guard copyFeedback != oldValue else { return }
            let c = copyFeedback == .confirmation
            (quoteButton.isHidden, separator.isHidden, isUserInteractionEnabled) = (c, c, !c)
            (copyButton.accessibilityIdentifier, copyButton.accessibilityTraits) =
                (c ? "conversation-selection-copy-feedback" : "conversation-selection-copy", c ? .staticText : .button)
            refreshCopyLayout()
        }
    }
    override var isHidden: Bool { didSet { if isHidden { [copyButton, quoteButton].forEach { $0.setHovered(false) } } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        (isHidden, isOpaque, accessibilityIdentifier) = (true, false, "conversation-selection-actions")
        (material.isUserInteractionEnabled, material.accessibilityElementsHidden, material.clipsToBounds, material.layer.borderWidth) = (false, true, true, 1 / UIScreen.main.scale)
        [material, copyButton, separator, quoteButton].forEach(addSubview)
        (copyButton.accessibilityIdentifier, quoteButton.accessibilityIdentifier, layer.shadowOpacity, layer.shadowRadius, layer.shadowOffset) =
            ("conversation-selection-copy", "conversation-selection-quote", 0.08, 3, CGSize(width: 0, height: 1))
        copyButton.addAction(UIAction { [weak self] _ in self?.copySelectedText?() }, for: .touchUpInside)
        quoteButton.addAction(UIAction { [weak self] _ in self?.quoteSelectedText?() }, for: .touchUpInside)
        update(appearance: .paper, language: .chinese, textScale: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(appearance: WeiBeiAppearanceMode, language: WeiBeiInterfaceLanguage, textScale: CGFloat) {
        let p = WeiBeiNativePalette.self, hairline = p.hairline(for: appearance), frosted = appearance == .glassMist || appearance == .glassSlate
        (self.textScale, self.language, ink) = (textScale, language, p.ink(for: appearance))
        let style: UIBlurEffect.Style = frosted ? (appearance.isDark ? .systemMaterialDark : .systemMaterialLight) : (appearance.isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
        (material.effect, material.contentView.backgroundColor) = appearance.isGlass ? (UIBlurEffect(style: style), p.glassBaseTint(for: appearance)) : (nil, p.paperRaised(for: appearance))
        (material.layer.borderColor, separator.backgroundColor, layer.shadowColor) = (hairline.cgColor, hairline, ink.cgColor)
        quoteButton.update(title: language.text("引用", "Quote"), symbol: "text.quote", ink: ink, scale: textScale)
        refreshCopyLayout()
    }

    private func refreshCopyLayout() {
        let copied = copyFeedback != .none
        copyButton.update(title: copied ? copiedTitle : language.text("复制", "Copy"), symbol: copied ? "checkmark" : "doc.on.doc", ink: ink, scale: textScale)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }
    private func buttonWidth(_ title: String) -> CGFloat { ceil((title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 12 * textScale, weight: .medium)]).width + 31 * textScale) }
    private var copyWidth: CGFloat { max(buttonWidth(language.text("复制", "Copy")), buttonWidth(copiedTitle)) }
    private var quoteWidth: CGFloat { buttonWidth(language.text("引用", "Quote")) }
    override var intrinsicContentSize: CGSize { CGSize(width: copyFeedback == .confirmation ? copyWidth + 8 * textScale : copyWidth + quoteWidth + 13 * textScale, height: 34 * textScale) }
    override func layoutSubviews() {
        super.layoutSubviews()
        let (w, s, r) = (copyWidth, textScale, 9 * textScale)
        copyButton.frame = CGRect(x: 4 * s, y: 3 * s, width: w, height: 28 * s)
        separator.frame = CGRect(x: w + 6 * s, y: 10 * s, width: 1 / UIScreen.main.scale, height: 14 * s)
        quoteButton.frame = CGRect(x: w + 9 * s, y: 3 * s, width: quoteWidth, height: 28 * s)
        (material.frame, material.layer.cornerRadius, layer.cornerRadius, layer.shadowPath) = (bounds, r, r, UIBezierPath(roundedRect: bounds, cornerRadius: r).cgPath)
    }

    #if WEIBEI_ACCEPTANCE_CHECKS
    var lastHitTestFailure = ""
    #endif
    func buttonsAreReachable() -> Bool {
        guard let window else { return false }
        layoutIfNeeded()
        return [copyButton, quoteButton].allSatisfy { b in
            let r = b.bounds.insetBy(dx: 1, dy: 1)
            guard !r.isEmpty else { return false }
            return [(r.midX, r.midY), (r.minX, r.minY), (r.maxX, r.minY), (r.minX, r.maxY), (r.maxX, r.maxY)].allSatisfy { x, y in
                let loc = b.convert(CGPoint(x: x, y: y), to: window), hit = window.hitTest(loc, with: nil)
                let ok = hit === b || hit?.isDescendant(of: b) == true
                #if WEIBEI_ACCEPTANCE_CHECKS
                if !ok { lastHitTestFailure = "button=\(b.accessibilityIdentifier ?? ""), bounds=\(b.bounds), point=\(loc), hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil"), window=\(window.bounds), windowHidden=\(window.isHidden), windowInteractive=\(window.isUserInteractionEnabled)" }
                #endif
                return ok
            }
        }
    }
}
