#if !targetEnvironment(macCatalyst)
import AppKit
#endif
import Foundation
import PDFKit
import WeiBeiCore

/// Keeps PDF open/click on the main thread cheap by avoiding full-document scans and tagged accessibility trees.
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
        Set((0..<max(document.pageCount, 0)).filter { document.page(at: $0).map(pageHasNativeText) == true })
    }

    static func ocrCandidatePageIndexes(in document: PDFDocument, maxPages: Int = 12) -> [Int] {
        let limit = min(max(document.pageCount, 0), max(maxPages, 0))
        return (0..<limit).filter { document.page(at: $0).map { !pageHasNativeText($0) } ?? false }
    }

    static func selectionText(in view: PDFView) -> String { view.currentSelection?.string ?? "" }

    static func pageIndex(for selection: PDFSelection, in view: PDFView) -> Int? {
        guard let page = selection.pages.first, let document = view.document else { return nil }
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }

    static func selectionAnchor(for selection: PDFSelection, in view: PDFView, fallbackLocalPoint: CGPoint?) -> SelectionPopoverAnchor? {
        let lines = selection.selectionsByLine().flatMap { line in
            line.pages.compactMap { page -> CGRect? in
                let rect = view.convert(line.bounds(for: page), from: page)
                return rect.isEmpty ? nil : rect
            }
        }
        guard let first = lines.first, let last = lines.last,
              let start = SelectionAnchorContentPoint.fromLocalPoint(
                  CGPoint(x: first.minX, y: view.isFlipped ? first.minY : first.maxY), in: view, selectionHeight: first.height
              ),
              var end = SelectionAnchorContentPoint.fromLocalPoint(
                  CGPoint(x: last.maxX, y: view.isFlipped ? last.maxY : last.minY), in: view, selectionHeight: last.height
              ) else { return nil }
        end.selectionHeight = max(first.height, last.height, end.y - start.y)
        guard let pointer = fallbackLocalPoint.flatMap({ SelectionAnchorContentPoint.fromLocalPoint($0, in: view) }) else { return end }
        let above = hypot(pointer.x - start.x, pointer.y - start.y) < hypot(pointer.x - end.x, pointer.y - end.y)
        return SelectionPopoverAnchor(x: pointer.x, y: above ? start.y : end.y, prefersAbove: above, selectionHeight: end.selectionHeight)
    }
}
