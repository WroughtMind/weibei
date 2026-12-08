import PDFKit
import SwiftUI
import WeiBeiCore

/// 单条记过标记的命中信息：圆点热区和悬停时要高亮的整句话。
struct PDFRemarkMarkHit { var recordID: String, pageIndex: Int, hitBounds: CGRect, highlightRectsByPage: [Int: [CGRect]] }

extension PDFReaderRepresentable.Coordinator {
    static let remarkMarkMarker = "weibei-selection-remark", remarkMarkHoverMarker = "weibei-selection-remark-hover"
    private static let dotDiameter: CGFloat = 8, dotSpacing: CGFloat = 4

    func applyRemarkMarks(_ marks: [(id: String, anchor: SelectionDocumentAnchor?, text: String)], in view: PDFView) {
        guard let document = view.document else { return }
        let signature = marks.map { "\($0.id)|\(String(describing: $0.anchor))" }.joined(separator: ",")
        guard signature != lastAppliedRemarkMarkSignature else { return }
        (lastAppliedRemarkMarkSignature, remarkHits, hoveredRemarkRecordID) = (signature, [], nil)
        removeSelectionAnnotations(marked: Self.remarkMarkMarker)
        removeSelectionAnnotations(marked: Self.remarkMarkHoverMarker)

        typealias PendingDot = (recordID: String, pageIndex: Int, lineMidY: CGFloat, lineRight: CGFloat, textEndX: CGFloat, highlightRectsByPage: [Int: [CGRect]])
        let pendings: [PendingDot] = marks.compactMap { mark in
            guard let pdf = mark.anchor?.pdf, let pageIndex = pdf.rectsByPage.keys.max(), let page = document.page(at: pageIndex) else { return nil }
            let rectsByPage = pdf.rectsByPage.mapValues { $0.map(\.cgRect).filter { $0.width > 1 && $0.height > 0.5 } }
            guard let lastLine = rectsByPage[pageIndex]?.last else { return nil }
            return (mark.id, pageIndex, lastLine.midY, Self.pageLineRightEdge(containing: lastLine, in: page, document: document), lastLine.maxX, rectsByPage)
        }.sorted { $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex : $0.lineMidY < $1.lineMidY }

        var grouped: [[PendingDot]] = []
        for dot in pendings {
            if let last = grouped.last?.first, last.pageIndex == dot.pageIndex, abs(last.lineMidY - dot.lineMidY) < 4 { grouped[grouped.count - 1].append(dot) }
            else { grouped.append([dot]) }
        }

        let accent = WeiBeiNativePalette.accent(for: appearanceMode)
        for group in grouped {
            guard let page = document.page(at: group[0].pageIndex) else { continue }
            let ordered = group.sorted { $0.textEndX > $1.textEndX }
            let baseLeft = min(ordered[0].lineRight + 4, page.bounds(for: .cropBox).maxX - Self.dotDiameter - 2)
            for (slot, dot) in ordered.enumerated() {
                let dotRect = CGRect(x: baseLeft - CGFloat(slot) * (Self.dotDiameter + Self.dotSpacing),
                                     y: dot.lineMidY - Self.dotDiameter / 2, width: Self.dotDiameter, height: Self.dotDiameter)
                let annotation = PDFAnnotation(bounds: dotRect, forType: .circle, withProperties: nil), border = PDFBorder()
                (annotation.color, border.lineWidth, annotation.border) = (accent, 1.2, border)
                annotation.setValue(accent, forAnnotationKey: .interiorColor)
                addSelectionAnnotation(annotation, to: page, marker: Self.remarkMarkMarker)
                remarkHits.append(PDFRemarkMarkHit(recordID: dot.recordID, pageIndex: dot.pageIndex,
                                                   hitBounds: dotRect.insetBy(dx: -8, dy: -8), highlightRectsByPage: dot.highlightRectsByPage))
            }
        }
        applyRemarkHoverHighlight(in: view)
    }

    static func pageLineRightEdge(containing line: CGRect, in page: PDFPage, document: PDFDocument) -> CGFloat {
        guard let full = page.selection(for: page.bounds(for: .mediaBox)) else { return line.maxX }
        return full.selectionsByLine().map { $0.bounds(for: page) }
            .filter { line.midY >= $0.minY - 1 && line.midY <= $0.maxY + 1 }
            .min { abs($0.minX - line.minX) < abs($1.minX - line.minX) }?.maxX ?? line.maxX
    }

    func handleRemarkMarkHover(at viewPoint: CGPoint, in view: PDFView) {
        let recordID = remarkHit(at: viewPoint, in: view)?.recordID
        guard recordID != hoveredRemarkRecordID else { return }
        hoveredRemarkRecordID = recordID
        applyRemarkHoverHighlight(in: view)
        #if !targetEnvironment(macCatalyst)
        if recordID != nil { NSCursor.pointingHand.set() }
        #endif
    }

    @discardableResult
    func handleRemarkMarkClick(at viewPoint: CGPoint, in view: PDFView) -> Bool {
        guard let hit = remarkHit(at: viewPoint, in: view) else { return false }
        onRemarkMarkActivate(hit.recordID, markPopoverAnchor(pageIndex: hit.pageIndex, bounds: hit.hitBounds, in: view))
        return true
    }

    private func remarkHit(at viewPoint: CGPoint, in view: PDFView) -> PDFRemarkMarkHit? { pagePoint(at: viewPoint, in: view).flatMap { hit in remarkHits.first { $0.pageIndex == hit.pageIndex && $0.hitBounds.contains(hit.point) } } }

    func setActiveRemark(_ recordID: String?, in view: PDFView) {
        guard activeRemarkRecordID != recordID else { return }
        activeRemarkRecordID = recordID
        applyRemarkHoverHighlight(in: view)
    }

    func revealRemark(_ request: ExcerptRevealRequest?, in view: PDFView) {
        guard let request, request.id != lastExcerptRevealRequestID,
              let hit = remarkHits.first(where: { $0.recordID == request.recordID.uuidString }),
              let pageIndex = hit.highlightRectsByPage.keys.min(),
              let rect = hit.highlightRectsByPage[pageIndex]?.first,
              let page = view.document?.page(at: pageIndex) else { return }
        view.go(to: rect.insetBy(dx: -12, dy: -24), on: page)
        lastExcerptRevealRequestID = request.id
    }

    func handleSelectionMarkClick(at point: CGPoint, in view: PDFView) -> Bool { handleRemarkMarkClick(at: point, in: view) || handleAskUnderlineClick(at: point, in: view) }

    private func applyRemarkHoverHighlight(in view: PDFView) {
        removeSelectionAnnotations(marked: Self.remarkMarkHoverMarker)
        guard let recordID = hoveredRemarkRecordID ?? activeRemarkRecordID else { return }
        remarkHits.filter { $0.recordID == recordID }.forEach { applyMarkHighlight(rectsByPage: $0.highlightRectsByPage, alpha: 0.14, marker: Self.remarkMarkHoverMarker, in: view) }
    }
}
