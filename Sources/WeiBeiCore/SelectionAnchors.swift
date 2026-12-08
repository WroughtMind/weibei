import CoreGraphics
import Foundation

public struct SelectionRect: Codable, Hashable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
    public init(_ r: CGRect) { self.init(x: Double(r.origin.x), y: Double(r.origin.y), width: Double(r.width), height: Double(r.height)) }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public struct PDFSelectionAnchor: Codable, Hashable, Sendable {
    public var pageIndex: Int
    public var lineRects: [SelectionRect]
    public var additionalPageRects: [Int: [SelectionRect]]?
    public init(pageIndex: Int, lineRects: [SelectionRect], additionalPageRects: [Int: [SelectionRect]]? = nil) {
        (self.pageIndex, self.lineRects, self.additionalPageRects) = (pageIndex, lineRects, additionalPageRects)
    }
    public var rectsByPage: [Int: [SelectionRect]] {
        var pages = additionalPageRects ?? [:]
        pages[pageIndex] = lineRects
        return pages
    }
    public func overlaps(_ other: PDFSelectionAnchor, tolerance: Double = 2) -> Bool {
        let otherPages = other.rectsByPage
        return rectsByPage.contains { pageIndex, rects in
            guard let otherRects = otherPages[pageIndex], !otherRects.isEmpty else { return false }
            return rects.contains { a in
                let ar = a.cgRect
                return otherRects.contains { b in
                    let br = b.cgRect
                    return abs(ar.minY - br.minY) <= tolerance + max(a.height, b.height) * 0.5
                        && ar.minX < br.maxX + tolerance && br.minX < ar.maxX + tolerance
                }
            }
        }
    }
}

public struct SelectionDocumentAnchor: Codable, Hashable, Sendable {
    public var pdf: PDFSelectionAnchor?
    public var text: SelectionTextAnchor?
    public init(pdf: PDFSelectionAnchor? = nil, text: SelectionTextAnchor? = nil) { (self.pdf, self.text) = (pdf, text) }
    public func matches(_ other: SelectionDocumentAnchor?) -> Bool {
        if let text, let otherText = other?.text { return text == otherText }
        return pdf.flatMap { p in other?.pdf.map { p.overlaps($0) } } ?? false
    }
}

public struct SelectionTextAnchor: Codable, Hashable, Sendable {
    public var startOffset, endOffset: Int
    public var location: String?
    public var revision: UInt64?
    public var sourceOrder: [Int]?
    public init(startOffset: Int, endOffset: Int, location: String? = nil, revision: UInt64? = nil, sourceOrder: [Int]? = nil) {
        (self.startOffset, self.endOffset, self.location, self.revision, self.sourceOrder) = (startOffset, endOffset, location, revision, sourceOrder)
    }
}

public struct SelectionRemarkRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var selectionText, remarkText, ownerTitle: String
    public var courseID: UUID?
    public var source: SelectionSource
    public var itemID: String?
    public var documentAnchor: SelectionDocumentAnchor?
    public var createdAt: Date
    public var excerptSourceKey: String { itemID ?? ownerTitle }
    public init(
        id: UUID = UUID(), selectionText: String, remarkText: String, courseID: UUID? = nil,
        source: SelectionSource, ownerTitle: String, itemID: String? = nil,
        documentAnchor: SelectionDocumentAnchor? = nil, createdAt: Date = Date()
    ) {
        (self.id, self.selectionText, self.remarkText, self.courseID, self.source) = (id, selectionText, remarkText, courseID, source)
        (self.ownerTitle, self.itemID, self.documentAnchor, self.createdAt) = (ownerTitle, itemID, documentAnchor, createdAt)
    }
    public static func inDocumentOrder(_ left: Self, _ right: Self) -> Bool {
        func position(_ r: Self) -> (Int, Int, Double, Double) {
            if let pdf = r.documentAnchor?.pdf { return (0, pdf.pageIndex, -(pdf.lineRects.first?.y ?? 0), pdf.lineRects.first?.x ?? 0) }
            if let text = r.documentAnchor?.text { return (1, text.sourceOrder?.first ?? 0, Double(text.sourceOrder?.dropFirst().first ?? 0), Double(text.startOffset)) }
            return (2, 0, 0, 0)
        }
        let (lp, rp) = (position(left), position(right))
        return lp != rp ? lp < rp : (left.createdAt != right.createdAt ? left.createdAt < right.createdAt : left.id.uuidString < right.id.uuidString)
    }
}
