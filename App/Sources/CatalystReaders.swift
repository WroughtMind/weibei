import UIKit
import WebKit
import SwiftUI
import PDFKit
import WeiBeiCore

extension PDFView { var isFlipped: Bool { true } }

extension UIView {
    func ancestor<T: UIView>(of type: T.Type) -> T? {
        var parent = superview
        while let view = parent {
            if let match = view as? T { return match }
            parent = view.superview
        }
        return nil
    }

    // Stop on the first match. A recursive lazy.compactMap(...).first can
    // evaluate the successful subtree twice at every level of the hierarchy.
    func firstViewResult<Value>(skippingHidden: Bool = false, _ match: (UIView) -> Value?) -> Value? {
        guard !skippingHidden || !isHidden else { return nil }
        if let result = match(self) { return result }
        for child in subviews {
            if let result = child.firstViewResult(skippingHidden: skippingHidden, match) { return result }
        }
        return nil
    }

    func walk(_ body: (UIView) -> Void) {
        body(self)
        subviews.forEach { $0.walk(body) }
    }
}

private extension UITextView {
    var selectedContent: (text: String, rect: CGRect)? {
        guard let r = selectedTextRange, !r.isEmpty, let txt = text(in: r) else { return nil }
        return (txt, selectionRects(for: r).map(\.rect).reduce(.null) { $0.union($1) })
    }
}

// Keep the full viewport. Let the top margin scroll away with the first
// page, without changing the page layout or the spaces between PDF pages.
@MainActor private final class ReadingTopMargin {
    private weak var target: UIScrollView?
    private var original: CGFloat = 0
    private var applied: CGFloat?

    func update(_ scroll: UIScrollView, titleScale: CGFloat?, leadingPageAtEdge: Bool = false) {
        guard scroll.window != nil, !scroll.bounds.isEmpty, titleScale != nil || applied != nil else { return }
        if target !== scroll || scroll.contentInset.top != applied {
            target = scroll
            original = scroll.contentInset.top
        }
        let systemInset = scroll.adjustedContentInset.top - scroll.contentInset.top
        let clearance = CatalystPaneToolbarPlacement.documentTop(in: scroll, titleScale: titleScale)
        let top = max(original, clearance - systemInset)
        let changed = scroll.contentInset.top != top
        let wasAtStart = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1
        if changed {
            applied = top
            scroll.contentInset.top = top
        }
        // PDFKit can reset the position to the page edge without changing
        // the inset. Correct that placement, never an in-progress scroll.
        guard (changed && wasAtStart) || (leadingPageAtEdge && titleScale != nil),
              !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating, !scroll.isZooming else { return }
        let start = -scroll.adjustedContentInset.top
        if abs(scroll.contentOffset.y - start) > 1 { scroll.contentOffset.y = start }
    }
}

final class ReadingWebView: WKWebView {
    var titleScale: CGFloat? { didSet { if titleScale != oldValue { setNeedsLayout() } } }
    private let margin = ReadingTopMargin()

    override func layoutSubviews() {
        super.layoutSubviews()
        margin.update(scrollView, titleScale: titleScale)
    }
}

final class ReaderPDFView: PDFView {
    var titleScale: CGFloat? { didSet { if titleScale != oldValue { setNeedsLayout() } } }
    private let margin = ReadingTopMargin()
    private var marginUpdateScheduled = false
    private weak var pageScroll: UIScrollView?
    private var pagePosition: NSKeyValueObservation?
    var ocrTextHit: ((CGPoint) -> UIView?)?, onOCRInteraction: (() -> Void)?
    var reportCurrentSelection: (() -> Void)?, onUserScroll: (() -> Void)?, handleTapInDocument: (() -> Void)?
    var handleAskUnderlineHover: ((CGPoint) -> Void)?, handleAskUnderlineClick: ((CGPoint) -> Bool)?, onPointerEvent: ((CGPoint?, UIGestureRecognizer.State) -> Void)?
    private var adaptsDocumentColors = true, documentAppearanceMode: WeiBeiAppearanceMode = .paper
    private lazy var pointerPan = UIPanGestureRecognizer(target: self, action: #selector(pointer(_:)))
    private lazy var documentTap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        for g in [pointerPan, documentTap] as [UIGestureRecognizer] {
            (g.cancelsTouchesInView, g.delegate) = (false, self)
            addGestureRecognizer(g)
        }
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var canBecomeFirstResponder: Bool { true }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !isHidden, isUserInteractionEnabled, bounds.contains(point), let hit = ocrTextHit?(point) { return hit }
        return super.hitTest(point, with: event)
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pointerPan || gestureRecognizer === documentTap {
            var start = gestureRecognizer.location(in: self)
            if gestureRecognizer === pointerPan {
                let delta = pointerPan.translation(in: self)
                start = CGPoint(x: start.x - delta.x, y: start.y - delta.y)
            }
            if ocrTextHit?(start) != nil {
                onOCRInteraction?()
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        configurePaneTopScrollEdges(in: self)
        schedulePageMarginUpdate()
    }
    override func layoutDocumentView() {
        super.layoutDocumentView()
        schedulePageMarginUpdate()
    }
    private func schedulePageMarginUpdate() {
        // PDFKit sizes the inner scroll view and replaces its insets *after*
        // PDFView.layoutSubviews. Read the settled page, not an intermediate offset.
        guard !marginUpdateScheduled, window != nil else { return }
        marginUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            marginUpdateScheduled = false
            guard let scroll = documentView?.ancestor(of: UIScrollView.self), scroll.isDescendant(of: self),
                  let doc = document, doc.pageCount > 0, let currentPage else { return }
            if pageScroll !== scroll {
                pageScroll = scroll
                // Opening a document can move from the reserved start to the
                // PDF page after layout. Ignore ordinary scrolling and zoom.
                pagePosition = scroll.observe(\.contentOffset, options: [.old, .new]) { [weak self] view, change in
                    guard let from = change.oldValue?.y, let to = change.newValue?.y, from <= 0, to >= 0, to > from else { return }
                    MainActor.assumeIsolated {
                        guard !view.isTracking, !view.isDragging, !view.isDecelerating, !view.isZooming else { return }
                        self?.schedulePageMarginUpdate()
                    }
                }
            }
            let leadingPage = displayMode == .singlePage || doc.index(for: currentPage) == 0
            let pageTop = convert(currentPage.bounds(for: displayBox), from: currentPage).minY
            let atPageEdge = leadingPage && abs(pageTop - bounds.minY) <= 1
            margin.update(scroll, titleScale: titleScale, leadingPageAtEdge: atPageEdge)
        }
    }
    override func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    @objc private func pointer(_ g: UIGestureRecognizer) {
        if g.state == .ended, currentSelection?.string?.isEmpty == false { becomeFirstResponder() }
        if (g.state == .began || g.state == .changed), let pan = g as? UIPanGestureRecognizer, pan.translation(in: self) != .zero { onUserScroll?() }
        onPointerEvent?(g.location(in: self), g.state)
        reportCurrentSelection?()
    }
    @objc private func tap(_ g: UITapGestureRecognizer) {
        let pt = g.location(in: self)
        if handleAskUnderlineClick?(pt) == true { return }
        handleTapInDocument?()
        onPointerEvent?(pt, .began)
        clearSelection()
        onPointerEvent?(pt, .ended)
    }
    @objc private func hover(_ g: UIHoverGestureRecognizer) { handleAskUnderlineHover?(g.location(in: self)) }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        onPointerEvent?(nil, .began)
        super.pressesBegan(presses, with: event)
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesEnded(presses, with: event)
        onPointerEvent?(nil, .ended)
    }
    func configureDocumentColorAdaptation(enabled: Bool, appearanceMode: WeiBeiAppearanceMode) {
        guard adaptsDocumentColors != enabled || documentAppearanceMode != appearanceMode else { return }
        (adaptsDocumentColors, documentAppearanceMode) = (enabled, appearanceMode)
        layoutDocumentView()
        walk { $0.setNeedsDisplay() }
    }
    override func draw(_ page: PDFPage, to context: CGContext) {
        guard adaptsDocumentColors else { return super.draw(page, to: context) }
        context.saveGState()
        context.setFillColor(WeiBeiNativePalette.documentMaskFill(for: documentAppearanceMode).cgColor)
        context.fill(page.bounds(for: displayBox))
        context.setBlendMode(.multiply)
        page.draw(with: displayBox, to: context)
        context.restoreGState()
    }
}

final class PDFOCRPageOverlayView: UIView {
    private var lines: [OCRLine] = []
    private var highlightedLineIndexes: Set<Int>
    var onInteraction: (() -> Void)?

    init(page: PDFOCRPage, highlightedLineIndexes: Set<Int>, appearanceMode: WeiBeiAppearanceMode,
         onInteraction: (() -> Void)? = nil,
         onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
        (self.highlightedLineIndexes, self.onInteraction) = (highlightedLineIndexes, onInteraction)
        super.init(frame: .zero)
        backgroundColor = .clear
        lines = page.lines.map { line in
            let v = OCRLine(text: line.text, box: line.boundingBox, onInteraction: { [weak self] in self?.onInteraction?() }, onSelection: onSelectionChange)
            addSubview(v)
            return v
        }
        applySelectionTint(WeiBeiNativePalette.selectionFill(for: appearanceMode))
        // Catalyst can collapse a drag on a transformed text view to the initial
        // caret. Keep the anchor in page coordinates and resolve both ends in
        // the line's own text system. Clicks and keyboard selection stay native.
        let drag = PrimarySelectionPressObserver()
        var anchor: CGPoint?
        weak var line: OCRLine?
        drag.pressed = { [weak self] point, target in
            line = target as? OCRLine
            anchor = point
            if line != nil { self?.onInteraction?() }
        }
        drag.moved = { [weak self] point in
            guard let self, let anchor, let line, line.superview === self,
                  abs(point.x - anchor.x) > abs(point.y - anchor.y) else { return }
            line.select(from: line.convert(anchor, from: self), to: line.convert(point, from: self))
        }
        drag.released = { anchor = nil; line = nil }
        addGestureRecognizer(drag)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func applySelectionTint(_ tint: UIColor) {
        for (i, line) in lines.enumerated() { (line.backgroundColor, line.tintColor) = (highlightedLineIndexes.contains(i) ? tint.withAlphaComponent(0.28) : .clear, tint) }
    }
    func setHighlights(_ indexes: Set<Int>, tint: UIColor) {
        highlightedLineIndexes = indexes
        applySelectionTint(tint)
    }
    func textHit(at point: CGPoint) -> UIView? { lines.first { $0.frame.contains(point) } }
    var hasActiveSelection: Bool { lines.contains { $0.isFirstResponder && !($0.selectedTextRange?.isEmpty ?? true) } }
    override func layoutSubviews() {
        super.layoutSubviews()
        let (w, h) = (bounds.width, bounds.height)
        for line in lines {
            let rect = CGRect(x: line.box.minX * w, y: (1 - line.box.maxY) * h, width: line.box.width * w, height: line.box.height * h)
            line.bounds = CGRect(origin: .zero, size: line.textSize)
            line.center = CGPoint(x: rect.midX, y: rect.midY)
            line.transform = CGAffineTransform(scaleX: rect.width / line.textSize.width, y: rect.height / line.textSize.height)
        }
    }

    private final class OCRLine: UITextView, UITextViewDelegate {
        let box: CGRect, textSize: CGSize
        let onInteraction: () -> Void, onSelection: (String, SelectionPopoverAnchor?, CGRect?) -> Void

        init(text: String, box: CGRect, onInteraction: @escaping () -> Void,
             onSelection: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
            (self.box, self.onInteraction, self.onSelection) = (box, onInteraction, onSelection)
            let font = UIFont.systemFont(ofSize: UIFont.systemFontSize)
            let measured = (text as NSString).size(withAttributes: [.font: font])
            textSize = CGSize(width: ceil(measured.width) + 1, height: ceil(max(font.lineHeight, measured.height)))
            super.init(frame: .zero, textContainer: nil)
            (self.text, self.font, isEditable, isSelectable, isScrollEnabled) = (text, font, false, true, false)
            (textContainer.maximumNumberOfLines, textContainer.lineBreakMode, contentInsetAdjustmentBehavior) = (1, .byClipping, .never)
            (textColor, textContainerInset, textContainer.lineFragmentPadding, delegate) = (.clear, .zero, 0, self)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        func select(from start: CGPoint, to end: CGPoint) {
            func caret(_ x: CGFloat) -> UITextPosition? {
                if x <= bounds.minX { return beginningOfDocument }
                if x >= bounds.maxX { return endOfDocument }
                return closestPosition(to: CGPoint(x: x, y: bounds.midY))
            }
            guard let first = caret(start.x), let last = caret(end.x) else { return }
            let startIndex = offset(from: beginningOfDocument, to: first)
            let delta = offset(from: first, to: last)
            let range = NSRange(location: startIndex + min(0, delta), length: abs(delta))
            guard selectedRange != range else { return }
            if !isFirstResponder { becomeFirstResponder() }
            selectedRange = range
            textViewDidChangeSelection(self)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if isFirstResponder { onInteraction() }
            guard let (sel, rawRect) = selectedContent, let overlay = superview else {
                onSelection("", nil, nil)
                return
            }
            onInteraction()
            let rect = rawRect.isNull || rawRect.isEmpty ? bounds : rawRect
            guard !rect.isNull, overlay.bounds.width > 0, overlay.bounds.height > 0 else { return }
            let loc = convert(rect, to: overlay), (ow, oh) = (overlay.bounds.width, overlay.bounds.height)
            onSelection(sel, SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: rect.midX, y: rect.maxY), in: self),
                        CGRect(x: loc.minX / ow, y: 1 - loc.maxY / oh, width: loc.width / ow, height: loc.height / oh))
        }
    }
}

struct SelectablePlainTextReader: UIViewRepresentable {
    @Environment(\.weiBeiTextScale) private var textScale

    @EnvironmentObject private var interaction: WorkspaceInteractionState

    private final class ReadingTextView: UITextView {
        private var laidOutWidth: CGFloat = 0
        var titleScale: CGFloat? { didSet { if oldValue != titleScale { setNeedsLayout() } } }
        override func layoutSubviews() {
            let edge = min(50, (bounds.width * 0.075).rounded())
            let clearance = CatalystPaneToolbarPlacement.documentTop(in: self, titleScale: titleScale)
            let top = max(50, clearance - adjustedContentInset.top)
            let reflow = laidOutWidth != bounds.width || top != textContainerInset.top
            laidOutWidth = bounds.width
            if edge > 0, textContainerInset.left != edge || textContainerInset.top != top {
                textContainerInset = UIEdgeInsets(top: top, left: edge, bottom: textContainerInset.bottom, right: edge)
            }
            super.layoutSubviews()
            if reflow { (delegate as? Coordinator)?.repositionSelection(in: self) }
        }
    }

    var text: String
    var search: ReaderSearchBridge
    var appearanceMode: WeiBeiAppearanceMode
    var hidesHostedDocument = false
    var underlineSnippets: [String]
    var readingPosition: ReaderPlainTextPosition?
    var onDocumentTap: () -> Void = {}
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let v = ReadingTextView(), tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.documentTapped))
        (v.isEditable, v.isSelectable, v.backgroundColor, v.delegate, v.textContainerInset, tap.cancelsTouchesInView) =
            (false, true, .clear, context.coordinator, UIEdgeInsets(top: 50, left: 50, bottom: 50, right: 50), false)
        v.addGestureRecognizer(tap)
        configurePaneTopScrollEdges(in: v)
        updateUIView(v, context: context)
        readingPosition?.captureNativeOffset = { [weak v] in
            v.flatMap { v in v.closestPosition(to: CGPoint(x: v.textContainerInset.left, y: v.contentOffset.y + v.textContainerInset.top)).map { v.offset(from: v.beginningOfDocument, to: $0) } }
        }
        if let offset = readingPosition?.offset, offset > 0 {
            DispatchQueue.main.async { [weak v] in if let v { Self.restore(offset, in: v) } }
        }
        return v
    }

    func updateUIView(_ view: UITextView, context: Context) {
        (view as? ReadingTextView)?.titleScale = context.environment.documentHoverTitleScale
        if view.isHidden != hidesHostedDocument { view.isHidden = hidesHostedDocument }
        let c = context.coordinator, query = ReaderSearch.cleaned(search.query), customAccent = WeiBeiThemeRuntime.customAccent
        let sourceChanged = !Self.isSameText(c.parent.text, text), research = c.query != query || sourceChanged
        let appearanceChanged = !c.initialized || c.parent.appearanceMode != appearanceMode || c.accent != customAccent
        let scaleChanged = c.initialized && c.textScale != textScale
        let contentChanged = appearanceChanged || scaleChanged || research || c.parent.underlineSnippets != underlineSnippets
        (c.parent, c.initialized, c.accent, c.suppressSelection, c.textScale) = (self, true, customAccent, true, textScale)
        defer { c.suppressSelection = false }
        if appearanceChanged { view.tintColor = WeiBeiNativePalette.selectionFill(for: appearanceMode) }
        let matches = research ? ReaderSearch.matches(in: text, query: query) : c.matches
        if contentChanged {
            let (sel, offset, attributed) = (view.selectedRange, view.contentOffset, styledText(matches: matches))
            let position = scaleChanged && !sourceChanged ? readingPosition?.captureNativeOffset?() : nil
            view.attributedText = attributed
            if NSMaxRange(sel) <= attributed.length { view.selectedRange = sel }
            if let position { Self.restore(position, in: view) }
            else if !sourceChanged { view.setContentOffset(offset, animated: false) }
            if scaleChanged && !research { c.repositionSelection(in: view) }
        }
        if c.sessionID != search.sessionID { (c.sessionID, c.searchOrigin) = (search.sessionID, nil) }
        let returned = c.returnRequest != search.returnRequest
        c.returnRequest = search.returnRequest
        if research {
            (c.query, c.navigationRequest, c.index, c.matches) = (query, search.navigationRequest, -1, matches)
            onSelectionChange("", nil)
            c.publish(rebuild: true)
        } else if !returned && c.navigationRequest != search.navigationRequest {
            (c.navigationRequest, c.index) = (search.navigationRequest, min(search.requestedIndex, max(0, c.matches.count - 1)))
            c.publish()
            if c.matches.indices.contains(c.index) {
                c.searchOrigin = c.searchOrigin ?? (view.contentOffset, view.selectedRange)
                view.selectedRange = c.matches[c.index]
                view.scrollRangeToVisible(c.matches[c.index])
            }
        }
        if returned {
            if let o = c.searchOrigin {
                view.selectedRange = o.range
                view.setContentOffset(o.offset, animated: false)
            }
            (c.index, c.searchOrigin) = (-1, nil)
            c.publish()
        }
    }

    private static func restore(_ offset: Int, in view: UITextView) {
        guard let pos = view.position(from: view.beginningOfDocument, offset: offset) else { return }
        view.layoutIfNeeded()
        let inset = view.adjustedContentInset, y = view.caretRect(for: pos).minY - view.textContainerInset.top
        view.setContentOffset(CGPoint(x: 0, y: max(-inset.top, min(y, view.contentSize.height - view.bounds.height + inset.bottom))), animated: false)
    }

    private func styledText(matches: [NSRange]) -> NSAttributedString {
        let accent = WeiBeiNativePalette.accent(for: appearanceMode), ns = text as NSString
        let font = UIFont.monospacedSystemFont(ofSize: 15 * textScale, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = (font.pointSize * 0.35).rounded()
        let attr = NSMutableAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: WeiBeiNativePalette.ink(for: appearanceMode)
        ])
        let style: [NSAttributedString.Key: Any] = [.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: accent]
        for needle in underlineSnippets.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where needle.count >= 4 {
            var loc = 0
            while loc < attr.length {
                let r = ns.range(of: needle, range: NSRange(location: loc, length: attr.length - loc))
                guard r.location != NSNotFound else { break }
                attr.addAttributes(style, range: r)
                loc = NSMaxRange(r)
            }
        }
        matches.forEach { attr.addAttribute(.backgroundColor, value: accent.withAlphaComponent(0.24), range: $0) }
        return attr
    }

    private static func isSameText(_ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count && ((a.utf8.withContiguousStorageIfAvailable { l in
            b.utf8.withContiguousStorageIfAvailable { r in l.baseAddress != nil && l.baseAddress == r.baseAddress && l.count == r.count } ?? false
        } ?? false) || a == b)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectablePlainTextReader, initialized = false, suppressSelection = false, query = "", textScale: CGFloat = 1
        var navigationRequest = 0, sessionID = 0, returnRequest = 0, index = -1, accent = WeiBeiThemeRuntime.customAccent
        var searchOrigin: (offset: CGPoint, range: NSRange)?, matches: [NSRange] = []
        private var cachedResults: [ReaderSearchResult] = []
        init(_ parent: SelectablePlainTextReader) { self.parent = parent }
        @objc func documentTapped() { parent.onDocumentTap() }
        func publish(rebuild: Bool = false) {
            if rebuild {
                var iter = parent.text.utf16.makeIterator(), offset = 0, line = 1
                cachedResults = matches.enumerated().map { idx, range in
                    if range.location < offset { (iter, offset, line) = (parent.text.utf16.makeIterator(), 0, 1) }
                    while offset < range.location, let unit = iter.next() {
                        if unit == 10 { line += 1 }
                        offset += 1
                    }
                    let s = ReaderSearch.snippet(in: parent.text, around: range)
                    return ReaderSearchResult(id: idx, pageIndex: 0, preview: s.text, location: "第 \(line) 行", matchRange: s.matchRange)
                }
            }
            parent.search.onResults(query, cachedResults, index)
        }
        private var selectionID: UUID?
        private var repositionPending = false

        private func anchor(_ rect: CGRect, in view: UITextView) -> SelectionPopoverAnchor? {
            guard !rect.isNull else { return nil }
            return SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: rect.midX, y: rect.maxY), in: view, selectionHeight: rect.height)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !suppressSelection else { return }
            selectionID = nil
            guard let (txt, rect) = textView.selectedContent else { return parent.onSelectionChange("", nil) }
            parent.onSelectionChange(txt, anchor(rect, in: textView))
            selectionID = parent.interaction.selectionContext?.id
        }

        // Layout may move an unchanged range without a selection callback.
        // Move only its existing menu, never create a new selection or attachment.
        func repositionSelection(in view: UITextView) {
            guard selectionID != nil, view.selectedRange.length > 0, !repositionPending else { return }
            repositionPending = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self else { return }
                repositionPending = false
                let state = parent.interaction
                guard let view, view.window != nil, !view.isHidden, let selectionID,
                      state.selectionContext?.id == selectionID, state.selectionContext?.source == .document,
                      state.agentSurface == .selectionFloat, state.selectionAnchor != nil,
                      !state.keepFloatingSelectionForAnswer, !state.pinnedFloatingAgent,
                      let (_, rect) = view.selectedContent, let point = anchor(rect, in: view) else { return }
                state.selectionAnchor = point
            }
        }
    }
}

struct EscapeKeyBridge: View {
    var isEnabled = true
    var onEscape: () -> Void
    var body: some View {
        if isEnabled { Button(action: onEscape) { Color.clear.frame(width: 0, height: 0) }.buttonStyle(.plain).keyboardShortcut(.escape, modifiers: []).accessibilityHidden(true) }
    }
}

enum WeiBeiQuietScrollers {
    static func configureRecursively(in view: UIView, hasVerticalScroller: Bool? = nil, hasHorizontalScroller: Bool? = nil) {
        view.walk { v in
            guard let s = v as? UIScrollView else { return }
            if let v = hasVerticalScroller { s.showsVerticalScrollIndicator = v }
            if let h = hasHorizontalScroller { s.showsHorizontalScrollIndicator = h }
        }
    }
    static func flashRecursively(in view: UIView, repeatCount: Int = 0) { view.walk { ($0 as? UIScrollView)?.flashScrollIndicators() } }
}
