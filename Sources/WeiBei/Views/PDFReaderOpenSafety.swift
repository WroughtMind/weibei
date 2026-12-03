#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation
import PDFKit
import WeiBeiCore

/// Keeps PDF open/click on the main thread cheap.
/// Full-document `page.string` and PDFKit's tagged accessibility tree
/// freeze the UI on multi-page papers.
enum PDFReaderOpenSafety {
#if !targetEnvironment(macCatalyst)
    static func disableAccessibilityTree(on view: PDFView) {
        view.setAccessibilityElement(false)
        view.setAccessibilityRole(.none)
        view.setAccessibilityChildren(nil)
        view.documentView?.setAccessibilityElement(false)
        view.documentView?.setAccessibilityChildren(nil)
    }

#endif

    static func pageHasNativeText(_ page: PDFPage) -> Bool {
        page.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    static func nativeTextPageIndexes(in document: PDFDocument) -> Set<Int> {
        Set((0..<max(document.pageCount, 0)).compactMap { index in
            guard let page = document.page(at: index), pageHasNativeText(page) else {
                return nil
            }
            return index
        })
    }

    static func ocrCandidatePageIndexes(
        in document: PDFDocument,
        maxPages: Int = 12
    ) -> [Int] {
        let pageLimit = min(max(document.pageCount, 0), max(maxPages, 0))
        guard pageLimit > 0 else { return [] }
        return (0..<pageLimit).filter { index in
            guard let page = document.page(at: index) else { return false }
            return !pageHasNativeText(page)
        }
    }

    static func selectionText(in view: PDFView) -> String {
        view.currentSelection?.string ?? ""
    }

    static func pageIndex(for selection: PDFSelection, in view: PDFView) -> Int? {
        guard let page = selection.pages.first, let document = view.document else { return nil }
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }

    static func selectionAnchor(
        for selection: PDFSelection,
        in view: PDFView,
        fallbackLocalPoint: CGPoint?
    ) -> SelectionPopoverAnchor? {
        let lines = selection.selectionsByLine().flatMap { line in
            line.pages.compactMap { page -> CGRect? in
                let rect = view.convert(line.bounds(for: page), from: page)
                return rect.isEmpty ? nil : rect
            }
        }
        guard let first = lines.first, let last = lines.last,
              let start = SelectionAnchorContentPoint.fromLocalPoint(
                CGPoint(x: first.minX, y: view.isFlipped ? first.minY : first.maxY), in: view, selectionHeight: first.height),
              var end = SelectionAnchorContentPoint.fromLocalPoint(
                CGPoint(x: last.maxX, y: view.isFlipped ? last.maxY : last.minY), in: view, selectionHeight: last.height) else { return nil }
        end.selectionHeight = max(first.height, last.height, end.y - start.y)
        guard let pointer = fallbackLocalPoint.flatMap({ SelectionAnchorContentPoint.fromLocalPoint($0, in: view) }) else { return end }
        let distanceToStart = hypot(pointer.x - start.x, pointer.y - start.y)
        let distanceToEnd = hypot(pointer.x - end.x, pointer.y - end.y)
        let above = distanceToStart < distanceToEnd
        return SelectionPopoverAnchor(x: pointer.x, y: above ? start.y : end.y,
                                      prefersAbove: above, selectionHeight: end.selectionHeight)
    }
}

/// PDFKit mounts this before OCR completes. Installing text or search highlights
/// in the existing page leaves the scroll position and native selection intact.
final class ReaderPDFOCRPageHost: ReaderOverlayView {
    private let page: PDFPage
    private weak var pdfView: PDFView?
    private(set) var content: PDFOCRPageOverlayView?

    init(page: PDFPage, pdfView: PDFView) {
        self.page = page
        self.pdfView = pdfView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func install(_ overlay: PDFOCRPageOverlayView) {
        content = overlay
        addSubview(overlay)
        positionContent()
    }

#if targetEnvironment(macCatalyst)
    override func layoutSubviews() {
        super.layoutSubviews()
        positionContent()
    }
#else
    override func layout() {
        super.layout()
        positionContent()
    }
#endif

    private func positionContent() {
        guard let content, let pdfView, superview != nil, !bounds.isEmpty else { return }
        // The page host can be rotated by PDFKit. Lay the recognized lines out
        // upright, exactly as Vision saw them, including on cropped/rotated PDFs.
        let rect = pdfView.convert(page.bounds(for: .cropBox), from: page)
        let origin = convert(rect.origin, from: pdfView)
        let right = convert(CGPoint(x: rect.maxX, y: rect.minY), from: pdfView)
        let top = convert(CGPoint(x: rect.minX, y: rect.maxY), from: pdfView)
        let width = hypot(right.x - origin.x, right.y - origin.y)
        let height = hypot(top.x - origin.x, top.y - origin.y)
        guard width > 0, height > 0 else { return }
#if targetEnvironment(macCatalyst)
        content.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        content.center = convert(CGPoint(x: rect.midX, y: rect.midY), from: pdfView)
        content.transform = CGAffineTransform(a: (right.x - origin.x) / width, b: (right.y - origin.y) / width,
                                              c: (top.x - origin.x) / height, d: (top.y - origin.y) / height,
                                              tx: 0, ty: 0)
#else
        content.setFrameSize(CGSize(width: width, height: height))
        content.frameRotation = atan2(right.y - origin.y, right.x - origin.x) * 180 / .pi
        content.setFrameOrigin(pdfView.isFlipped ? top : origin)
#endif
    }
}
