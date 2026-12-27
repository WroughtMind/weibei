import UIKit
import WeiBeiCore
import Litext
import MarkdownView
import MarkdownParser

final class BlockView: UIView, UITextViewDelegate {
    private enum SelectionDisplay: Equatable { case body(NSRange), attachment(Int, NSRange) }
    private struct Card: Decodable { let title: String, prompt: String }

    let markdown = ImageMarkdownView()
    private let preparedLabel = TextLabelView(), selectionOverlay = CAShapeLayer(), revealMask = CALayer(), settledTextMask = CAShapeLayer()
    private lazy var cardTitle = UILabel()
    private lazy var draft = UITextView()
    private lazy var fold = UIButton(type: .system)
    private lazy var save = UIButton(type: .system)
    private var diagram: DiagramView?, workspaceContent: UIView?, displayedSelection: SelectionDisplay?
    private var cachedGeometry: (label: TextLabelView, text: NSAttributedString, layout: TextLabel.Layout)?
    private var overflowBars: [HorizontalScrollBar] = []
    private var lastWidth: CGFloat = 0, lastHeight: CGFloat = 0, displayedText = "", displayedWidth: CGFloat = 0
    private var revealingText: [(range: NSRange, layer: CAShapeLayer, until: CFTimeInterval)] = [], revealCleanup: DispatchWorkItem?
    private(set) var record: PreparedBlock?, isRestoringInteractionState = false
    var makeWorkspaceAttachment: ((PreparedBlock, String, @escaping (CGFloat) -> Void) -> UIView)?
    var onChange: (() -> Void)?, onLink: ((URL) -> Void)?, onSaveNote: ((String) -> Void)?
    var label: TextLabelView { preparedLabel.isHidden ? markdown.textLabelView : preparedLabel }
    var diagramRendered: Bool { diagram?.renderSucceeded == true }
    func diagramSnapshot() async throws -> UIImage? { try await diagram?.snapshot() }
    private lazy var citationTooltips = SourceCitationTooltips(
        view: self, container: { [weak self] in self }, titles: { [weak self] in self?.record?.citationTitles ?? [:] })

    override init(frame: CGRect) {
        super.init(frame: frame)
        _ = citationTooltips
        [markdown, preparedLabel].forEach(addSubview)
        (preparedLabel.isSelectable, preparedLabel.delegate, markdown.throttleInterval) = (true, markdown, nil)
        markdown.linkHandler = { [weak self] payload, _, _ in
            if case let .url(url) = payload { self?.onLink?(url) }
            else if case let .string(value) = payload, let url = URL(string: value) { self?.onLink?(url) }
        }
        (selectionOverlay.fillColor, selectionOverlay.zPosition, selectionOverlay.actions) =
            (UIColor.systemOrange.withAlphaComponent(0.23).cgColor, 20, ["path": NSNull()])
        (settledTextMask.fillColor, settledTextMask.fillRule) = (UIColor.black.cgColor, .evenOdd)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func applyCardFold(_ collapsed: Bool) {
        (draft.isHidden, save.isHidden) = (collapsed, collapsed)
        fold.setTitle(collapsed ? CatalystInterfaceCopy.text("展开", "Expand") : CatalystInterfaceCopy.text("收起", "Collapse"), for: .normal)
    }
    private static func ownsContext(_ node: MarkdownBlockNode) -> Bool {
        switch node {
        case .blockquote, .thematicBreak, .codeBlock, .table: true
        default: node.children.contains(where: ownsContext)
        }
    }

    func configure(_ block: PreparedBlock, theme: MarkdownTheme) {
        saveInteractionState()
        (onChange, record, markdown.widthSensitive) = (nil, block, !block.imageSources.isEmpty || block.containsMath)
        overflowBars.forEach { $0.removeFromSuperview() }
        overflowBars.removeAll()
        workspaceContent?.removeFromSuperview()
        selectionOverlay.removeFromSuperlayer()
        (workspaceContent, cachedGeometry, lastWidth, displayedSelection, selectionOverlay.path, selectionOverlay.fillColor) =
            (nil, nil, 0, nil, nil, theme.colors.selectionBackground?.cgColor)
        subviews.forEach { $0.isHidden = true }
        switch block.kind {
        case .markdown:
            if block.preparedText == nil {
                markdown.setContentImmediately(block.content, theme: theme)
                let text = markdown.textLabelView.attributedText
                var portable = !block.containsMath && !Self.ownsContext(block.node)
                text.enumerateAttribute(.litextAttachment, in: NSRange(location: 0, length: text.length)) { v, _, _ in
                    if (v as? TextLabel.Attachment)?.view != nil { portable = false }
                }
                if portable { (block.preparedText, block.preparedLayout) = (text, TextLabel.Layout(attributedString: text)) }
            }
            if let text = block.preparedText {
                (preparedLabel.attributedText, preparedLabel.selectionBackgroundColor, preparedLabel.isHidden) = (text, .clear, false)
            } else { markdown.isHidden = false }
        case let .workspaceAttachment(identifier):
            if let content = makeWorkspaceAttachment?(block, identifier, { [weak self, weak block] height in
                guard let self, let block, record === block, height.isFinite, height > 0, abs(block.height - height) > 0.5 else { return }
                block.height = height
                onChange?()
            }) {
                workspaceContent = content
                addSubview(content)
            }
        case let .card(source):
            let cardViews: [UIView] = [cardTitle, draft, fold, save]
            if cardTitle.superview == nil {
                cardViews.forEach(addSubview)
                (cardTitle.font, cardTitle.numberOfLines) = (.systemFont(ofSize: 15, weight: .semibold), 2)
                (draft.font, draft.backgroundColor, draft.delegate, draft.accessibilityLabel) =
                    (.systemFont(ofSize: 16), .secondarySystemBackground, self, CatalystInterfaceCopy.text("摘抄草稿", "Excerpt draft"))
                fold.accessibilityIdentifier = "toggle-card"
                fold.addAction(UIAction { [weak self] _ in
                    self?.record?.collapsed.toggle()
                    self?.onChange?()
                }, for: .touchUpInside)
                save.setTitle(CatalystInterfaceCopy.text("放入笔记", "Add to note"), for: .normal)
                save.addAction(UIAction { [weak self] _ in if let text = self?.record?.draft, !text.isEmpty { self?.onSaveNote?(text) } }, for: .touchUpInside)
            }
            cardViews.forEach { $0.isHidden = false }
            applyCardFold(block.collapsed)
            do {
                let card = try JSONDecoder().decode(Card.self, from: Data(source.utf8))
                (cardTitle.text, draft.text, save.isEnabled) = ("\(card.title) · \(card.prompt)", block.draft, true)
            } catch {
                (cardTitle.text, draft.text, save.isEnabled) = (CatalystInterfaceCopy.text("摘抄内容无效：", "Excerpt content is invalid: ") + error.localizedDescription, source, false)
            }
        case let .diagram(source):
            let view = diagram ?? {
                let d = DiagramView()
                d.heightChanged = { [weak self] in self?.onChange?() }
                diagram = d
                addSubview(d)
                return d
            }()
            view.isHidden = false
            view.display(source)
        }
        accessibilityIdentifier = block.id
    }

    private static func flipped(_ r: CGRect, in h: CGFloat) -> CGRect { CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height) }

    /// Fade only newly appended glyphs; settled text is never redrawn with lower opacity.
    func revealAppendedText(animated: Bool, reduceMotion: Bool = false) {
        var current = label.attributedText.string
        while let tail = current.last, tail == "\n" || tail == "\r" { current.removeLast() }
        let previous = displayedText
        defer { (displayedText, displayedWidth) = (current, bounds.width) }
        guard animated, !preparedLabel.isHidden else { return finishTextReveal() }
        guard current != previous else { return }
        guard current.hasPrefix(previous), displayedWidth == 0 || displayedWidth == bounds.width else { return finishTextReveal() }
        let range = NSRange(location: previous.utf16.count, length: current.utf16.count - previous.utf16.count)
        guard range.length > 0 else { return }
        let now = CACurrentMediaTime(), duration = reduceMotion ? WeiBeiMotionTokens.durationSmExit : WeiBeiMotionTokens.durationSm
        revealingText.removeAll { $0.until <= now }
        let layer = CAShapeLayer()
        layer.fillColor = UIColor.black.cgColor
        revealingText.append((range, layer, now + duration))
        let settled = CGMutablePath()
        settled.addRect(preparedLabel.bounds)
        withoutLayerActions {
            (revealMask.frame, settledTextMask.frame) = (preparedLabel.bounds, preparedLabel.bounds)
            for item in revealingText {
                let rects = layout(for: label).rects(for: item.range).map { Self.flipped($0, in: bounds.height) }
                let path = CGMutablePath()
                path.addRects(rects)
                settled.addRects(rects)
                (item.layer.frame, item.layer.path) = (preparedLabel.bounds, path)
            }
            (settledTextMask.path, revealMask.sublayers, preparedLabel.layer.mask) = (settled, [settledTextMask] + revealingText.map(\.layer), revealMask)
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration, fade.timingFunction) = (0, 1, duration, WeiBeiMotionTokens.easeOut.mediaTiming)
        layer.add(fade, forKey: "stream-reveal")
        revealCleanup?.cancel()
        revealCleanup = DispatchWorkItem { [weak self] in self?.finishTextReveal() }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: revealCleanup!)
    }

    private func finishTextReveal() {
        revealCleanup?.cancel()
        (revealCleanup, preparedLabel.layer.mask, revealMask.sublayers) = (nil, nil, nil)
        revealingText.removeAll()
    }

    func measure(width: CGFloat) -> CGFloat {
        guard let record else { return 1 }
        if lastWidth != width { (cachedGeometry, lastWidth) = (nil, width) }
        switch record.kind {
        case .markdown:
            if !preparedLabel.isHidden { preparedLabel.preferredMaxLayoutWidth = width } else { markdown.contentWidth = width }
            let h = preparedLabel.isHidden ? markdown.boundingSize(for: width).height : preparedLabel.intrinsicContentSize.height
            installSize(width: width, height: max(24, ceil(h)))
            // Tables and code have intrinsic heights. Reserve the track under the
            // last row instead of covering text or using the next paragraph's gap.
            switch record.node {
            case .table, .codeBlock:
                if let scroll = scrollViews(in: markdown).first(where: { $0.bounds.width > 0 && $0.contentSize.width > $0.bounds.width + 1 }) {
                    let bottom = ceil(scroll.convert(scroll.bounds, to: self).maxY) + HorizontalScrollBar.thickness
                    if bottom > lastHeight { installSize(width: width, height: bottom) }
                }
            default: break
            }
            return lastHeight
        case .workspaceAttachment: lastHeight = max(1, record.height)
        case .card:
            lastHeight = record.collapsed ? 48 : 204
            applyCardFold(record.collapsed)
        case .diagram: lastHeight = max(180, diagram?.measuredHeight ?? 200)
        }
        frame.size = CGSize(width: width, height: lastHeight)
        setNeedsLayout()
        return lastHeight
    }

    private func syncMarkdownFrame(width: CGFloat, layoutNow: Bool = false) {
        if preparedLabel.isHidden {
            if layoutNow { markdown.contentWidth = width }
            markdown.frame = bounds
        } else {
            (preparedLabel.frame, preparedLabel.preferredMaxLayoutWidth) = (bounds, width)
        }
        if layoutNow { (preparedLabel.isHidden ? markdown : preparedLabel).layoutIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let record else { return }
        if bounds.width != lastWidth { (cachedGeometry, lastWidth) = (nil, bounds.width) }
        if displayedWidth != 0, displayedWidth != bounds.width { finishTextReveal() }
        switch record.kind {
        case .markdown:
            syncMarkdownFrame(width: bounds.width)
            if preparedLabel.isHidden {
                markdown.layoutIfNeeded()
                let scrollers = scrollViews(in: markdown)
                if overflowBars.count != scrollers.count || zip(overflowBars, scrollers).contains(where: { $0.scroll !== $1 }) {
                    overflowBars.forEach { $0.removeFromSuperview() }
                    overflowBars = scrollers.map(HorizontalScrollBar.init)
                    overflowBars.forEach(addSubview)
                }
                overflowBars.forEach { $0.update() }
            }
        case .card:
            (cardTitle.frame, fold.frame, draft.frame, save.frame) = (
                CGRect(x: 12, y: 8, width: bounds.width - 84, height: 34), CGRect(x: bounds.width - 64, y: 8, width: 52, height: 32),
                CGRect(x: 12, y: 48, width: bounds.width - 24, height: 104), CGRect(x: 12, y: 162, width: 160, height: 32))
        case .diagram: diagram?.frame = bounds
        case .workspaceAttachment: workspaceContent?.frame = bounds
        }
        if displayedSelection != nil {
            label.layoutIfNeeded()
            markdown.layoutIfNeeded()
            updateSelectionOverlay()
        }
    }

    func installSize(width: CGFloat, height: CGFloat) {
        (lastWidth, lastHeight, frame.size) = (width, height, CGSize(width: width, height: height))
        syncMarkdownFrame(width: width, layoutNow: true)
        setNeedsLayout()
    }
    func textViewDidChange(_ textView: UITextView) { record?.draft = textView.text }

    func saveInteractionState() {
        guard let record, record.renderedView === self, case .markdown = record.kind, preparedLabel.isHidden else { return }
        (record.horizontalOffsets, record.attachmentSelections) = (scrollViews(in: markdown).map(\.contentOffset.x), attachmentLabels.map(\.selectionRange))
    }
    func restoreInteractionState() {
        guard let record else { return }
        isRestoringInteractionState = true
        defer { isRestoringInteractionState = false }
        markdown.layoutIfNeeded()
        zip(scrollViews(in: markdown), record.horizontalOffsets).forEach { scroll, x in
            scroll.contentOffset.x = min(max(0, x), max(0, scroll.contentSize.width - scroll.bounds.width))
        }
        zip(attachmentLabels, record.attachmentSelections).forEach { $0.selectionRange = $1 }
    }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView, stopOnMatch: Bool = false) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { stopOnMatch ? [$0] : [$0] + descendants(type, in: $0) } ?? descendants(type, in: $0, stopOnMatch: stopOnMatch) }
    }
    var attachmentLabels: [TextLabelView] { descendants(TextLabelView.self, in: markdown).filter { $0 !== markdown.textLabelView } }
    func scrollViews(in view: UIView) -> [UIScrollView] { descendants(UIScrollView.self, in: view, stopOnMatch: true) }

    private func layout(for target: TextLabelView) -> TextLabel.Layout {
        if target === label, let prepared = record?.preparedLayout {
            prepared.containerSize = bounds.size
            return prepared
        }
        if cachedGeometry?.label !== target || cachedGeometry?.text.isEqual(to: target.attributedText) != true {
            cachedGeometry = (target, target.attributedText, TextLabel.Layout(attributedString: target.attributedText))
        }
        cachedGeometry!.layout.containerSize = target.bounds.size
        return cachedGeometry!.layout
    }
    func character(at point: CGPoint) -> Int { layout(for: label).nearestTextIndex(at: CGPoint(x: point.x, y: bounds.height - point.y)) ?? 0 }
    func firstMatch(_ query: String) -> CGRect? {
        for target in [label] + attachmentLabels {
            let range = (target.attributedText.string as NSString).range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
            guard range.location != NSNotFound, let match = layout(for: target).rects(for: range).first else { continue }
            let rect = Self.flipped(match, in: target.bounds.height)
            var parent = target.superview
            while let view = parent, view !== self {
                if let scroll = view as? UIScrollView { scroll.scrollRectToVisible(target.convert(rect, to: scroll), animated: false) }
                parent = view.superview
            }
            return target.convert(rect, to: self)
        }
        return nil
    }
    func rect(for character: Int) -> CGRect? {
        let len = label.attributedText.length
        guard len > 0, let r = layout(for: label).rects(for: NSRange(location: min(character, len - 1), length: 1)).first else { return nil }
        return Self.flipped(r, in: bounds.height)
    }
    func displaySelection(_ range: NSRange?) { applyDisplay(range.flatMap { $0.length > 0 ? .body($0) : nil }) }
    func displayAttachmentSelection(at index: Int, range: NSRange) { applyDisplay(.attachment(index, range)) }
    private func applyDisplay(_ next: SelectionDisplay?) {
        guard next != displayedSelection else { return }
        displayedSelection = next
        updateSelectionOverlay()
    }
    private static func clamped(_ range: NSRange, length: Int) -> NSRange? {
        guard range.location >= 0, range.location < length, range.length > 0 else { return nil }
        return NSRange(location: range.location, length: min(range.length, length - range.location))
    }
    private func activeSelection() -> (label: TextLabelView, rects: [CGRect])? {
        let target: (TextLabelView, NSRange)? = switch displayedSelection {
        case let .body(r): (label, r)
        case let .attachment(i, r): attachmentLabels.indices.contains(i) ? (attachmentLabels[i], r) : nil
        case nil: nil
        }
        guard let (sel, range) = target, let safe = Self.clamped(range, length: sel.attributedText.length) else { return nil }
        return (sel, layout(for: sel).rects(for: safe).map { Self.flipped($0, in: sel.bounds.height) })
    }
    var displayedSelectionRects: [CGRect] {
        guard let (sel, rects) = activeSelection() else { return [] }
        let clip = sequence(first: sel as UIView, next: { $0.superview }).dropFirst().prefix { $0 !== self }
            .filter(\.clipsToBounds).reduce(bounds) { $0.intersection($1.convert($1.bounds, to: self)) }
        return rects.compactMap {
            let v = sel.convert($0, to: self).intersection(clip)
            return v.isEmpty || v.isNull ? nil : v
        }
    }
    private func updateSelectionOverlay() {
        selectionOverlay.path = nil
        selectionOverlay.removeFromSuperlayer()
        guard let (sel, rects) = activeSelection() else { return }
        finishTextReveal()
        let path = CGMutablePath()
        path.addRects(rects.map { sel === label ? sel.convert($0, to: self) : $0 })
        selectionOverlay.path = path
        (sel === label ? layer : sel.layer).addSublayer(selectionOverlay)
    }
    static func plainText(in label: TextLabelView, range: NSRange? = nil) -> String {
        let len = label.attributedText.length
        guard let safe = clamped(range ?? NSRange(location: 0, length: len), length: len) else { return "" }
        let res = NSMutableAttributedString(attributedString: label.attributedText.attributedSubstring(from: safe))
        res.enumerateAttribute(.litextAttachment, in: NSRange(location: 0, length: res.length), options: .reverse) { v, r, _ in
            guard let attachment = v as? TextLabel.Attachment else { return }
            if let latex = res.attribute(.init("mathLatexContent"), at: r.location, effectiveRange: nil) as? String {
                res.replaceCharacters(in: r, with: "$\(latex)$")
            } else {
                res.replaceCharacters(in: r, with: attachment.attributedStringRepresentation())
            }
        }
        return res.string
    }
    func copyText(range: NSRange? = nil) -> String {
        if let record, case .markdown = record.kind, let source = record.node.attachmentText {
            guard let range else { return source }
            let text = label.attributedText
            guard let safe = Self.clamped(range, length: text.length) else { return "" }
            if safe.length == text.length { return source }
            var containsAttachment = false
            text.enumerateAttribute(.litextAttachment, in: safe) { item, _, stop in
                guard item is TextLabel.Attachment else { return }
                containsAttachment = true
                stop.pointee = true
            }
            if containsAttachment { return source }
        }
        return switch record?.kind {
        case .markdown: Self.plainText(in: label, range: range)
        case let .card(source): record!.draft.isEmpty ? source : record!.draft
        case let .diagram(source): source
        case .workspaceAttachment: CatalystInterfaceCopy.text("[互动内容]", "[interactive content]")
        case nil: ""
        }
    }
}

/// A mouse and keyboard alternative to horizontal scrolling. The hit area stays
/// at the bottom edge of the attachment, outside its text selection gestures.
@MainActor
final class HorizontalScrollBar: UIControl {
    weak var scroll: UIScrollView?
    private let track = CALayer(), thumb = CALayer()
    private var offset: NSKeyValueObservation?, size: NSKeyValueObservation?
    private var grabOffset: CGFloat = 0
    static let thickness: CGFloat = 12

    init(_ view: UIScrollView) {
        scroll = view
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "chat-horizontal-scroll"
        accessibilityLabel = CatalystInterfaceCopy.text("横向滚动", "Scroll horizontally")
        accessibilityHint = CatalystInterfaceCopy.text("点按或拖动滚动条，也可以使用左右方向键", "Click, drag, or use the left and right arrows")
        view.showsHorizontalScrollIndicator = false
        view.panGestureRecognizer.allowedScrollTypesMask = .all
        track.addSublayer(thumb)
        layer.addSublayer(track)
        offset = view.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } }
        size = view.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } }
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update() {
        guard let scroll, let host = superview else { return }
        let viewport = scroll.convert(scroll.bounds, to: host)
        let width = viewport.width, content = scroll.contentSize.width
        let hidden = width <= 0 || content <= width + 1 || viewport.height < Self.thickness
        if isHidden != hidden { isHidden = hidden }
        guard !hidden else { return }
        let progress = min(1, max(0, scroll.contentOffset.x / (content - width)))
        let length = min(width, max(Self.thickness * 2, width * width / content))
        let ink = UIColor.label.resolvedColor(with: scroll.traitCollection)
        let h: CGFloat = isHighlighted || isFocused ? 5 : 3
        withoutLayerActions {
            let y = min(viewport.maxY, host.bounds.height - Self.thickness)
            let target = CGRect(x: viewport.minX, y: y, width: width, height: Self.thickness)
            if frame != target { frame = target }
            track.frame = CGRect(x: 0, y: floor((bounds.height - h) / 2), width: width, height: h)
            thumb.frame = CGRect(x: progress * (width - length), y: 0, width: length, height: h)
            (track.cornerRadius, thumb.cornerRadius) = (h / 2, h / 2)
            track.backgroundColor = ink.withAlphaComponent(0.08).cgColor
            thumb.backgroundColor = ink.withAlphaComponent(isHighlighted || isFocused ? 0.62 : 0.34).cgColor
        }
        let value = "\(Int((100 * progress).rounded()))%"
        if accessibilityValue != value { accessibilityValue = value }
    }

    @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        isHighlighted = recognizer.state == .began || recognizer.state == .changed
        update()
    }
    override var canBecomeFirstResponder: Bool { !isHidden }
    override var canBecomeFocused: Bool { !isHidden }
    override var keyCommands: [UIKeyCommand]? {
        [.priority(UIKeyCommand.inputLeftArrow, action: #selector(arrow(_:))),
         .priority(UIKeyCommand.inputRightArrow, action: #selector(arrow(_:)))]
    }
    @objc private func arrow(_ command: UIKeyCommand) {
        step(command.input == UIKeyCommand.inputLeftArrow ? -1 : 1)
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let key = presses.first?.key,
              key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty,
              key.keyCode == .keyboardLeftArrow || key.keyCode == .keyboardRightArrow else {
            return super.pressesBegan(presses, with: event)
        }
        step(key.keyCode == .keyboardLeftArrow ? -1 : 1)
    }
    override func accessibilityIncrement() { step(1) }
    override func accessibilityDecrement() { step(-1) }
    private func step(_ direction: CGFloat) {
        guard let scroll else { return }
        move(to: scroll.contentOffset.x + direction * scroll.bounds.width / 2)
    }
    private func move(to x: CGFloat) {
        guard let scroll else { return }
        scroll.contentOffset.x = max(0, min(x, scroll.contentSize.width - scroll.bounds.width))
    }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        _ = becomeFirstResponder()
        let x = touch.location(in: self).x
        let onThumb = thumb.frame.minX...thumb.frame.maxX ~= x
        grabOffset = onThumb ? x - thumb.frame.minX : thumb.frame.width / 2
        return continueTracking(touch, with: event)
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let travel = bounds.width - thumb.frame.width
        guard let scroll, travel > 0 else { return false }
        let progress = (touch.location(in: self).x - grabOffset) / travel
        move(to: progress * (scroll.contentSize.width - scroll.bounds.width))
        return true
    }
}
