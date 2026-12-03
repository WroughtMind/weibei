import UIKit
import SwiftUI
import PDFKit
import WeiBeiCore

extension PDFView { var isFlipped: Bool { true } }

final class ReaderPDFView: PDFView {
    var ocrTextHit: ((CGPoint) -> UIView?)?
    var reportCurrentSelection: (() -> Void)?
    var onUserScroll: (() -> Void)?
    var handleAskUnderlineHover: ((CGPoint) -> Void)?
    var handleAskUnderlineClick: ((CGPoint) -> Bool)?
    /// X8: plain tap inside the document (not on an ask-underline) — clears the
    /// source-reference jump highlight, mirroring the AppKit mouseDown path.
    var handleTapInDocument: (() -> Void)?
    var onPointerEvent: ((CGPoint?, UIGestureRecognizer.State) -> Void)?
    private var adaptsDocumentColors = true
    private var documentAppearanceMode: WeiBeiAppearanceMode = .paper
    private lazy var pointerPan = UIPanGestureRecognizer(target: self, action: #selector(pointer(_:)))
    private lazy var documentTap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
    override init(frame: CGRect) {
        super.init(frame: frame)
        for observer in [pointerPan, documentTap] as [UIGestureRecognizer] {
            observer.cancelsTouchesInView = false
            observer.delegate = self
            addGestureRecognizer(observer)
        }
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var canBecomeFirstResponder: Bool { true }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !isHidden, isUserInteractionEnabled, bounds.contains(point), let hit = ocrTextHit?(point) {
            return hit
        }
        return super.hitTest(point, with: event)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if (gestureRecognizer === pointerPan || gestureRecognizer === documentTap),
           ocrTextHit?(gestureRecognizer.location(in: self)) != nil { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        configurePaneTopScrollEdges(in: self)
    }
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    @objc private func pointer(_ gesture: UIGestureRecognizer) {
        if gesture.state == .ended, currentSelection?.string?.isEmpty == false {
            // PDFKit can create a selection while the previous OCR text field still owns Copy.
            becomeFirstResponder()
        }
        if (gesture.state == .began || gesture.state == .changed),
           let pan = gesture as? UIPanGestureRecognizer {
            let translation = pan.translation(in: self)
            if translation.x != 0 || translation.y != 0 {
                onUserScroll?()
            }
        }
        onPointerEvent?(gesture.location(in: self), gesture.state)
        reportCurrentSelection?()
    }
    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if handleAskUnderlineClick?(point) == true { return }
        handleTapInDocument?()
        onPointerEvent?(point, .began)
        clearSelection()
        onPointerEvent?(point, .ended)
    }
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) { handleAskUnderlineHover?(gesture.location(in: self)) }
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
        adaptsDocumentColors = enabled; documentAppearanceMode = appearanceMode
        layoutDocumentView()
        func redraw(_ view: UIView) { view.setNeedsDisplay(); view.subviews.forEach(redraw) }
        redraw(self)
    }
    override func draw(_ page: PDFPage, to context: CGContext) {
        guard adaptsDocumentColors else { super.draw(page, to: context); return }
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
    init(page: PDFOCRPage, highlightedLineIndexes: Set<Int>, appearanceMode: WeiBeiAppearanceMode,
         onSelectionChange: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
        self.highlightedLineIndexes = highlightedLineIndexes
        super.init(frame: .zero)
        backgroundColor = .clear
        lines = page.lines.map { line in
            let view = OCRLine(text: line.text, box: line.boundingBox, onSelection: onSelectionChange)
            addSubview(view)
            return view
        }
        applySelectionTint(WeiBeiNativePalette.selectionFill(for: appearanceMode))
    }

    func applySelectionTint(_ tint: UIColor) {
        for (index, line) in lines.enumerated() {
            line.backgroundColor = highlightedLineIndexes.contains(index) ? tint.withAlphaComponent(0.28) : .clear
            line.tintColor = tint
        }
    }

    func setHighlights(_ indexes: Set<Int>, tint: UIColor) {
        highlightedLineIndexes = indexes
        applySelectionTint(tint)
    }

    func textHit(at point: CGPoint) -> UIView? {
        lines.first { $0.frame.contains(point) }
    }

    var hasActiveSelection: Bool {
        lines.contains { $0.isFirstResponder && !($0.selectedTextRange?.isEmpty ?? true) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layoutSubviews() {
        super.layoutSubviews()
        for line in lines {
            let box = line.box
            let rect = CGRect(x: box.minX * bounds.width, y: (1 - box.maxY) * bounds.height,
                              width: box.width * bounds.width, height: box.height * bounds.height)
            line.bounds = CGRect(origin: .zero, size: line.textSize)
            line.center = CGPoint(x: rect.midX, y: rect.midY)
            line.transform = CGAffineTransform(scaleX: rect.width / line.textSize.width,
                                               y: rect.height / line.textSize.height)
        }
    }
    private final class OCRLine: UITextView, UITextViewDelegate {
        let box: CGRect
        let textSize: CGSize
        let onSelection: (String, SelectionPopoverAnchor?, CGRect?) -> Void
        init(text: String, box: CGRect, onSelection: @escaping (String, SelectionPopoverAnchor?, CGRect?) -> Void) {
            self.box = box; self.onSelection = onSelection
            let font = UIFont.systemFont(ofSize: UIFont.systemFontSize)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            textSize = CGSize(width: ceil(width) + 1, height: ceil(font.lineHeight))
            super.init(frame: .zero, textContainer: nil)
            self.text = text; isEditable = false; isSelectable = true; isScrollEnabled = false
            self.font = font
            textContainer.maximumNumberOfLines = 1
            textContainer.lineBreakMode = .byClipping
            contentInsetAdjustmentBehavior = .never
            textColor = .clear; textContainerInset = .zero; textContainer.lineFragmentPadding = 0
            delegate = self
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let range = selectedTextRange, !range.isEmpty, let selected = self.text(in: range), let overlay = superview else {
                onSelection("", nil, nil); return
            }
            let rect = selectionRects(for: range).map(\.rect).reduce(CGRect.null) { $0.union($1) }
            guard !rect.isNull, overlay.bounds.width > 0, overlay.bounds.height > 0 else { return }
            let point = SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: rect.midX, y: rect.maxY), in: self)
            let local = convert(rect, to: overlay)
            let normalized = CGRect(x: local.minX / overlay.bounds.width, y: 1 - local.maxY / overlay.bounds.height,
                width: local.width / overlay.bounds.width, height: local.height / overlay.bounds.height)
            onSelection(selected, point, normalized)
        }
    }
}

struct SelectablePlainTextReader: UIViewRepresentable {
    var text: String
    var searchQuery: String
    var searchNavigationRequest = 0
    var searchRequestedIndex = 0
    var searchSessionID = 0
    var searchReturnRequest = 0
    var onSearchResults: (String, [ReaderSearchResult], Int) -> Void = { _, _, _ in }
    var appearanceMode: WeiBeiAppearanceMode
    var hidesHostedDocument = false
    var underlineSnippets: [String]
    var readingPosition: ReaderPlainTextPosition?
    var onDocumentTap: () -> Void = {}
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false; view.isSelectable = true; view.backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.documentTapped))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        // Keep reading margins inside the scroll content so text can pass under
        // the toolbar instead of being clipped by an outer padding rectangle.
        view.textContainerInset = UIEdgeInsets(top: 50, left: 50, bottom: 50, right: 50)
        configurePaneTopScrollEdges(in: view)
        view.delegate = context.coordinator
        updateUIView(view, context: context)
        readingPosition?.captureNativeOffset = { [weak view] in
            guard let view else { return nil }
            let point = CGPoint(x: view.textContainerInset.left,
                                y: view.contentOffset.y + view.textContainerInset.top)
            guard let position = view.closestPosition(to: point) else { return nil }
            return view.offset(from: view.beginningOfDocument, to: position)
        }
        if let offset = readingPosition?.offset, offset > 0 {
            DispatchQueue.main.async { [weak view] in
                guard let view, let position = view.position(from: view.beginningOfDocument, offset: offset) else { return }
                view.layoutIfNeeded()
                let inset = view.adjustedContentInset
                let y = view.caretRect(for: position).minY - view.textContainerInset.top
                let bottom = view.contentSize.height - view.bounds.height + inset.bottom
                view.setContentOffset(CGPoint(x: 0, y: max(-inset.top, min(y, bottom))), animated: false)
            }
        }
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        view.isHidden = hidesHostedDocument
        let coordinator = context.coordinator
        let sourceChanged = coordinator.parent.text != text
        let changed = coordinator.parent.text != text || coordinator.parent.appearanceMode != appearanceMode
            || coordinator.parent.underlineSnippets != underlineSnippets || coordinator.query != ReaderSearch.cleaned(searchQuery)
            || coordinator.parent.customAccent != customAccent
            || view.attributedText.length == 0
        coordinator.parent = self
        coordinator.suppressSelection = true
        defer { coordinator.suppressSelection = false }
        view.tintColor = WeiBeiNativePalette.selectionFill(for: appearanceMode)
        if changed {
            let accent = WeiBeiNativePalette.accent(for: appearanceMode)
            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 15, weight: .regular),
                .foregroundColor: WeiBeiNativePalette.ink(for: appearanceMode)])
            for snippet in underlineSnippets {
                let needle = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                guard needle.count >= 4 else { continue }
                var search = NSRange(location: 0, length: attributed.length)
                while search.length > 0 {
                    let found = (text as NSString).range(of: needle, range: search)
                    guard found.location != NSNotFound else { break }
                    attributed.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: accent], range: found)
                    search = NSRange(location: NSMaxRange(found), length: attributed.length - NSMaxRange(found))
                }
            }
            for range in ReaderSearch.matches(in: text, query: searchQuery) {
                attributed.addAttribute(.backgroundColor, value: accent.withAlphaComponent(0.24), range: range)
            }
            let selected = view.selectedRange
            let readingOffset = view.contentOffset
            view.attributedText = attributed
            if NSMaxRange(selected) <= attributed.length { view.selectedRange = selected }
            if !sourceChanged { view.setContentOffset(readingOffset, animated: false) }
        }
        let query = ReaderSearch.cleaned(searchQuery)
        if coordinator.sessionID != searchSessionID {
            coordinator.sessionID = searchSessionID
            coordinator.searchOrigin = nil
        }
        let returned = coordinator.returnRequest != searchReturnRequest
        coordinator.returnRequest = searchReturnRequest
        if coordinator.query != query || sourceChanged {
            coordinator.query = query
            coordinator.navigationRequest = searchNavigationRequest
            coordinator.index = -1
            onSelectionChange("", nil)
            let matches = ReaderSearch.matches(in: text, query: query)
            coordinator.matches = matches
            coordinator.publish(matches, query: query)
        } else if !returned && coordinator.navigationRequest != searchNavigationRequest {
            coordinator.navigationRequest = searchNavigationRequest
            coordinator.index = min(searchRequestedIndex, max(0, coordinator.matches.count - 1))
            coordinator.publish(coordinator.matches, query: query)
            if coordinator.matches.indices.contains(coordinator.index) {
                if coordinator.searchOrigin == nil {
                    coordinator.searchOrigin = (view.contentOffset, view.selectedRange)
                }
                let match = coordinator.matches[coordinator.index]
                view.selectedRange = match; view.scrollRangeToVisible(match)
            }
        }
        if returned {
            coordinator.index = -1
            if let origin = coordinator.searchOrigin {
                view.selectedRange = origin.range
                view.setContentOffset(origin.offset, animated: false)
            }
            coordinator.searchOrigin = nil
            coordinator.publish(coordinator.matches, query: query)
        }
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectablePlainTextReader
        var suppressSelection = false
        var query = ""
        var navigationRequest = 0
        var sessionID = 0
        var returnRequest = 0
        var searchOrigin: (offset: CGPoint, range: NSRange)?
        var index = -1
        var matches: [NSRange] = []
        init(_ parent: SelectablePlainTextReader) { self.parent = parent }
        @objc func documentTapped() { parent.onDocumentTap() }
        func publish(_ matches: [NSRange], query: String) {
            let source = parent.text as NSString
            let results = matches.enumerated().map { entry -> ReaderSearchResult in
                let range = entry.element
                let prefix = source.substring(to: range.location)
                let line = prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                let snippet = ReaderSearch.snippet(in: parent.text, around: range)
                return ReaderSearchResult(id: entry.offset, pageIndex: 0, preview: snippet.text,
                    location: "第 \(line) 行", matchRange: snippet.matchRange)
            }
            parent.onSearchResults(query, results, index)
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !suppressSelection else { return }
            guard let range = textView.selectedTextRange, !range.isEmpty, let text = textView.text(in: range) else {
                parent.onSelectionChange("", nil); return
            }
            let rect = textView.selectionRects(for: range).map(\.rect).reduce(CGRect.null) { $0.union($1) }
            let anchor = rect.isNull ? nil : SelectionAnchorContentPoint.fromLocalPoint(
                CGPoint(x: rect.midX, y: rect.maxY), in: textView, selectionHeight: rect.height
            )
            parent.onSelectionChange(text, anchor)
        }
    }
}

struct EscapeKeyBridge: View {
    var isEnabled = true
    var onEscape: () -> Void
    var body: some View {
        if isEnabled {
            Button(action: onEscape) { Color.clear.frame(width: 0, height: 0) }
                .buttonStyle(.plain).keyboardShortcut(.escape, modifiers: [])
                .accessibilityHidden(true)
        }
    }
}

enum WeiBeiQuietScrollers {
    static func configureRecursively(in view: UIView, hasVerticalScroller: Bool? = nil, hasHorizontalScroller: Bool? = nil) {
        if let scroll = view as? UIScrollView {
            if let hasVerticalScroller { scroll.showsVerticalScrollIndicator = hasVerticalScroller }
            if let hasHorizontalScroller { scroll.showsHorizontalScrollIndicator = hasHorizontalScroller }
        }
        view.subviews.forEach { configureRecursively(in: $0, hasVerticalScroller: hasVerticalScroller, hasHorizontalScroller: hasHorizontalScroller) }
    }
    static func flashRecursively(in view: UIView, repeatCount: Int = 0) {
        (view as? UIScrollView)?.flashScrollIndicators()
        view.subviews.forEach { flashRecursively(in: $0) }
    }
}
