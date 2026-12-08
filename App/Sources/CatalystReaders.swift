import UIKit
import SwiftUI
import PDFKit
import WeiBeiCore

extension PDFView { var isFlipped: Bool { true } }

extension UIView {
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

final class ReaderPDFView: PDFView {
    var reportCurrentSelection: (() -> Void)?, onUserScroll: (() -> Void)?, handleTapInDocument: (() -> Void)?
    var handleAskUnderlineHover: ((CGPoint) -> Void)?, handleAskUnderlineClick: ((CGPoint) -> Bool)?, onPointerEvent: ((CGPoint?, UIGestureRecognizer.State) -> Void)?
    private var adaptsDocumentColors = true, documentAppearanceMode: WeiBeiAppearanceMode = .paper

    override init(frame: CGRect) {
        super.init(frame: frame)
        for g in [UIPanGestureRecognizer(target: self, action: #selector(pointer(_:))), UITapGestureRecognizer(target: self, action: #selector(tap(_:))), UIHoverGestureRecognizer(target: self, action: #selector(hover(_:)))] {
            (g.cancelsTouchesInView, g.delegate) = (false, self)
            addGestureRecognizer(g)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layoutSubviews() {
        super.layoutSubviews()
        configurePaneTopScrollEdges(in: self)
    }
    override func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    @objc private func pointer(_ g: UIGestureRecognizer) {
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

final class PDFOCRPageOverlayView: UIView, UITextViewDelegate {
    private var lines: [(box: CGRect, view: UITextView)] = []
    private let highlightedLineIndexes: Set<Int>, onSelectionChange: (String, SelectionPopoverAnchor?, CGRect?) -> Void

    init(page: PDFOCRPage, highlightedLineIndexes: Set<Int>, appearanceMode: WeiBeiAppearanceMode,
         onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
        (self.highlightedLineIndexes, self.onSelectionChange) = (highlightedLineIndexes, onSelectionChange)
        super.init(frame: .zero)
        backgroundColor = .clear
        lines = page.lines.map { line in
            let v = UITextView()
            (v.text, v.isEditable, v.isSelectable, v.isScrollEnabled, v.textColor, v.textContainerInset, v.textContainer.lineFragmentPadding, v.delegate) =
                (line.text, false, true, false, .clear, .zero, 0, self)
            addSubview(v)
            return (line.boundingBox, v)
        }
        applySelectionTint(WeiBeiNativePalette.selectionFill(for: appearanceMode))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func applySelectionTint(_ tint: UIColor) {
        for (i, item) in lines.enumerated() { (item.view.backgroundColor, item.view.tintColor) = (highlightedLineIndexes.contains(i) ? tint.withAlphaComponent(0.28) : .clear, tint) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let (w, h) = (bounds.width, bounds.height)
        for (b, v) in lines {
            v.frame = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: max(24, b.width * w), height: max(12, b.height * h)).insetBy(dx: -1.5, dy: -1)
            v.font = .systemFont(ofSize: max(8, min(22, v.bounds.height * 0.72)))
        }
    }
    func textViewDidChangeSelection(_ textView: UITextView) {
        guard let (sel, rect) = textView.selectedContent else { return onSelectionChange("", nil, nil) }
        guard !rect.isNull, bounds.width > 0, bounds.height > 0 else { return }
        let loc = textView.convert(rect, to: self), (ow, oh) = (bounds.width, bounds.height)
        onSelectionChange(sel, SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: rect.midX, y: rect.maxY), in: textView),
                          CGRect(x: loc.minX / ow, y: 1 - loc.maxY / oh, width: loc.width / ow, height: loc.height / oh))
    }
}

struct SelectablePlainTextReader: UIViewRepresentable {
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
        let v = UITextView(), tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.documentTapped))
        (v.isEditable, v.isSelectable, v.backgroundColor, v.delegate, v.textContainerInset, tap.cancelsTouchesInView) =
            (false, true, .clear, context.coordinator, UIEdgeInsets(top: 50, left: 50, bottom: 50, right: 50), false)
        v.addGestureRecognizer(tap)
        configurePaneTopScrollEdges(in: v)
        updateUIView(v, context: context)
        readingPosition?.captureNativeOffset = { [weak v] in
            v.flatMap { v in v.closestPosition(to: CGPoint(x: v.textContainerInset.left, y: v.contentOffset.y + v.textContainerInset.top)).map { v.offset(from: v.beginningOfDocument, to: $0) } }
        }
        if let offset = readingPosition?.offset, offset > 0 {
            DispatchQueue.main.async { [weak v] in
                guard let v, let pos = v.position(from: v.beginningOfDocument, offset: offset) else { return }
                v.layoutIfNeeded()
                let inset = v.adjustedContentInset, y = v.caretRect(for: pos).minY - v.textContainerInset.top
                v.setContentOffset(CGPoint(x: 0, y: max(-inset.top, min(y, v.contentSize.height - v.bounds.height + inset.bottom))), animated: false)
            }
        }
        return v
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.isHidden != hidesHostedDocument { view.isHidden = hidesHostedDocument }
        let c = context.coordinator, query = ReaderSearch.cleaned(search.query), customAccent = WeiBeiThemeRuntime.customAccent
        let sourceChanged = !Self.isSameText(c.parent.text, text), research = c.query != query || sourceChanged
        let appearanceChanged = !c.initialized || c.parent.appearanceMode != appearanceMode || c.accent != customAccent
        let contentChanged = appearanceChanged || research || c.parent.underlineSnippets != underlineSnippets
        (c.parent, c.initialized, c.accent, c.suppressSelection) = (self, true, customAccent, true)
        defer { c.suppressSelection = false }
        if appearanceChanged { view.tintColor = WeiBeiNativePalette.selectionFill(for: appearanceMode) }
        let matches = research ? ReaderSearch.matches(in: text, query: query) : c.matches
        if contentChanged {
            let (sel, offset, attributed) = (view.selectedRange, view.contentOffset, styledText(matches: matches))
            view.attributedText = attributed
            if NSMaxRange(sel) <= attributed.length { view.selectedRange = sel }
            if !sourceChanged { view.setContentOffset(offset, animated: false) }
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

    private func styledText(matches: [NSRange]) -> NSAttributedString {
        let accent = WeiBeiNativePalette.accent(for: appearanceMode), ns = text as NSString
        let attr = NSMutableAttributedString(string: text, attributes: [.font: UIFont.monospacedSystemFont(ofSize: 15, weight: .regular), .foregroundColor: WeiBeiNativePalette.ink(for: appearanceMode)])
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
        var parent: SelectablePlainTextReader, initialized = false, suppressSelection = false, query = ""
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
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !suppressSelection else { return }
            guard let (txt, rect) = textView.selectedContent else { return parent.onSelectionChange("", nil) }
            let anchor = rect.isNull ? nil : SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: rect.midX, y: rect.maxY), in: textView, selectionHeight: rect.height)
            parent.onSelectionChange(txt, anchor)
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
