import PDFKit
import SwiftUI
import WeiBeiCore
#if targetEnvironment(macCatalyst)
import UIKit
private typealias ReaderPDFPlatformTextView = UITextView
private typealias ReaderPDFTextViewDelegate = UITextViewDelegate
#else
import AppKit
private typealias ReaderPDFPlatformTextView = NSTextView
private typealias ReaderPDFTextViewDelegate = NSTextViewDelegate
#endif

struct ReaderPDFTranslationPage: Equatable {
    struct Paragraph: Identifiable, Equatable {
        let id: Int
        var text: String, sourceRects: [SelectionRect]
    }
    let index: Int, paragraphs: [Paragraph]
    var translatableParagraphs: [Paragraph] { paragraphs.filter { $0.text.contains(where: \.isLetter) } }

    init(page: PDFPage, index: Int, ocr: PDFOCRPage?) {
        self.index = index
        var lines: [(text: String, rect: CGRect)] = (page.selection(for: page.bounds(for: .cropBox))?.selectionsByLine() ?? []).compactMap { line in
            line.string.map { ($0, line.bounds(for: page)) }
        }
        if let ocr {
            let geometry = PDFOCRPageGeometry(page: page)
            lines += ocr.lines.map { ($0.text, geometry.pageRect(for: $0.boundingBox)) }
        }
        var result: [Paragraph] = [], previous: CGRect?
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.rect.isEmpty, !text.isEmpty else { continue }
            if let prev = previous, Self.continuesParagraph(from: prev, to: line.rect), let last = result.indices.last {
                result[last].text = result[last].text.hasSuffix("\u{00AD}") ? String(result[last].text.dropLast()) + text : result[last].text + " " + text
                result[last].sourceRects.append(SelectionRect(line.rect))
            } else { result.append(Paragraph(id: result.count, text: text, sourceRects: [SelectionRect(line.rect)])) }
            previous = line.rect
        }
        paragraphs = result
    }

    private static func continuesParagraph(from prev: CGRect, to next: CGRect) -> Bool {
        let h = max(prev.height, next.height)
        return next.midY < prev.midY && min(prev.height, next.height) >= h * 0.75 && (prev.minY - next.maxY) < h * 0.65 && abs(next.minX - prev.minX) <= h * 1.5 && min(next.maxX, prev.maxX) > max(next.minX, prev.minX)
    }
}

struct ReaderPDFBilingualPage: View {
    private struct TextBlock: Equatable { let paragraphID: Int, isTranslation: Bool }
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var selectedBlock: TextBlock? = nil
    let page: ReaderPDFTranslationPage, translations: [Int: String], status: ReaderTranslationStatus
    let horizontalInset: CGFloat, appearanceMode: WeiBeiAppearanceMode, isActive: Bool
    @Binding var visibleParagraphID: Int?
    var onSelectionChange: (String, SelectionPopoverAnchor?, PDFSelectionAnchor?) -> Void, retry: () -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(page.paragraphs) { paragraph in
                    VStack(alignment: .leading, spacing: 8) {
                        selectableText(paragraph.text, in: paragraph)
                        if let translation = translations[paragraph.id] {
                            selectableText(translation, in: paragraph, isTranslation: true).padding(.leading, 12)
                                .overlay(alignment: .leading) { Rectangle().fill(WeiBeiTheme.accent.opacity(0.45)).frame(width: 2) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).id(paragraph.id)
                }
                if case let .failed(problem) = status { ReaderTranslationProblemView(problem: problem, offersSettings: true, retry: retry) }
            }
            .scrollTargetLayout().frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, horizontalInset).padding(.top, 56).padding(.bottom, 60).frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $visibleParagraphID, anchor: .top).frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: isActive) { _, active in if !active { clearSelection() } }
        .onDisappear(perform: clearSelection)
    }

    private func selectableText(_ text: String, in paragraph: ReaderPDFTranslationPage.Paragraph, isTranslation: Bool = false) -> some View {
        let block = TextBlock(paragraphID: paragraph.id, isTranslation: isTranslation), color = WeiBeiNativePalette.ink(for: appearanceMode), style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        let content = NSAttributedString(string: text, attributes: [.font: WeiBeiPlatformFont.systemFont(ofSize: 15 * textScale), .foregroundColor: isTranslation ? color.withAlphaComponent(0.78) : color, .paragraphStyle: style])
        return ReaderPDFSelectableParagraph(content: content) { text, anchor in
            if isActive, let anchor, !text.isEmpty {
                selectedBlock = block
                onSelectionChange(text, anchor, PDFSelectionAnchor(pageIndex: page.index, lineRects: paragraph.sourceRects))
            } else if selectedBlock == block { clearSelection() }
        }.onDisappear { if selectedBlock == block { clearSelection() } }
    }

    private func clearSelection() {
        guard selectedBlock != nil else { return }
        selectedBlock = nil
        onSelectionChange("", nil, nil)
    }
}

private struct ReaderPDFSelectableParagraph: ReaderPlatformRepresentable {
    let content: NSAttributedString
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makePlatformView(context: Context) -> ReaderPDFPlatformTextView {
#if targetEnvironment(macCatalyst)
        let view = UITextView()
        (view.isScrollEnabled, view.contentInsetAdjustmentBehavior, view.backgroundColor, view.textContainer.lineFragmentPadding) = (false, .never, .clear, 0)
#else
        let view = NSTextView(usingTextLayoutManager: false)
        view.drawsBackground = false
        if let tc = view.textContainer { (tc.lineFragmentPadding, tc.widthTracksTextView) = (0, true) }
#endif
        (view.isEditable, view.isSelectable, view.textContainerInset, view.delegate) = (false, true, .zero, context.coordinator)
        return view
    }

    func updatePlatformView(_ view: ReaderPDFPlatformTextView, context: Context) {
        context.coordinator.onSelectionChange = onSelectionChange
#if targetEnvironment(macCatalyst)
        guard view.attributedText?.isEqual(to: content) != true else { return }
        let selection = view.text == content.string ? view.selectedRange : nil
        view.delegate = nil
        view.attributedText = content
        if let selection { view.selectedRange = selection }
#else
        guard let storage = view.textStorage, !storage.isEqual(to: content) else { return }
        let selection = view.string == content.string ? view.selectedRange() : nil
        view.delegate = nil
        storage.setAttributedString(content)
        if let selection { view.setSelectedRange(selection) }
#endif
        view.delegate = context.coordinator
    }

    func platformSizeThatFits(_ proposal: ProposedViewSize, view: ReaderPDFPlatformTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let maxSize = CGSize(width: width, height: .greatestFiniteMagnitude)
#if targetEnvironment(macCatalyst)
        let height = view.sizeThatFits(maxSize).height
#else
        let height = content.boundingRect(with: maxSize, options: [.usesLineFragmentOrigin, .usesFontLeading]).height
#endif
        return CGSize(width: width, height: ceil(height))
    }

    final class Coordinator: NSObject, ReaderPDFTextViewDelegate {
        var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
#if targetEnvironment(macCatalyst)
        func textViewDidChangeSelection(_ view: UITextView) {
            guard let range = view.selectedTextRange, !range.isEmpty, let text = view.text(in: range) else { return onSelectionChange("", nil) }
            let rect = view.selectionRects(for: range).map(\.rect).reduce(CGRect.null) { $0.union($1) }
            onSelectionChange(text, rect.isNull ? nil : SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: rect.midX, y: rect.maxY), in: view, selectionHeight: rect.height))
        }
#else
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let (text, anchor) = readerTextViewSelection(in: view)
            onSelectionChange(text, anchor)
        }
#endif
    }
}
