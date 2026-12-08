#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation
import PDFKit
import Vision

public struct PDFOCRLine: Equatable {
    public var text: String, boundingBox: CGRect
    public init(text: String, boundingBox: CGRect) { (self.text, self.boundingBox) = (text, boundingBox) }
}
public struct PDFOCRPage: Equatable {
    public var pageIndex: Int, lines: [PDFOCRLine]
    public init(pageIndex: Int, lines: [PDFOCRLine]) { (self.pageIndex, self.lines) = (pageIndex, lines) }
    public var text: String { lines.map(\.text).joined(separator: "\n") }
}
public enum PDFOCRPageOutcome: Equatable { case text(PDFOCRPage), empty(pageIndex: Int), failed(pageIndex: Int, reason: PDFOCRFailureReason) }
public enum PDFOCRFailureReason: String, Equatable, Sendable { case invalidPage = "invalid-page", rendering, recognition }

public enum PDFOCRTextExtractor {
    public static func text(from document: PDFDocument, maxPages: Int = 12) -> String? {
        let joined = pages(from: document, maxPages: maxPages).map { "第 \($0.pageIndex + 1) 页（OCR）\n\($0.text)" }.joined(separator: "\n\n")
        return joined.isEmpty ? nil : joined
    }
    public static func pages(from document: PDFDocument, maxPages: Int = 12) -> [PDFOCRPage] {
        pages(from: document, pageIndexes: Array(0..<min(max(document.pageCount, 0), max(maxPages, 0))))
    }
    public static func pages(from document: PDFDocument, pageIndexes: [Int]) -> [PDFOCRPage] {
        let count = max(document.pageCount, 0)
        return Set(pageIndexes).filter { $0 >= 0 && $0 < count }.sorted().compactMap {
            if case let .text(page) = pageOutcome(from: document, pageIndex: $0) { return page }
            return nil
        }
    }
    public static func pageOutcome(from document: PDFDocument, pageIndex: Int) -> PDFOCRPageOutcome {
        guard pageIndex >= 0, pageIndex < document.pageCount, let page = document.page(at: pageIndex) else { return .failed(pageIndex: pageIndex, reason: .invalidPage) }
        guard let image = cgImage(for: page) else { return .failed(pageIndex: pageIndex, reason: .rendering) }
        guard let lines = recognizeLines(in: image) else { return .failed(pageIndex: pageIndex, reason: .recognition) }
        return lines.isEmpty ? .empty(pageIndex: pageIndex) : .text(PDFOCRPage(pageIndex: pageIndex, lines: lines))
    }

    private static func cgImage(for page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(2.0, 1600.0 / max(bounds.width, bounds.height)), size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        #if targetEnvironment(macCatalyst)
        return page.thumbnail(of: size, for: .mediaBox).cgImage
        #else
        var rect = CGRect(origin: .zero, size: size)
        return page.thumbnail(of: size, for: .mediaBox).cgImage(forProposedRect: &rect, context: nil, hints: nil)
        #endif
    }
    private static func recognizeLines(in image: CGImage) -> [PDFOCRLine]? {
        let request = VNRecognizeTextRequest()
        (request.recognitionLevel, request.usesLanguageCorrection) = (.accurate, true)
        if #available(macOS 13.0, *) { (request.revision, request.automaticallyDetectsLanguage) = (VNRecognizeTextRequestRevision3, true) }
        else { request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"] }
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch { return nil }
        return (request.results ?? [])
            .sorted { abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02 ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { obs in
                let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return text.isEmpty || obs.boundingBox.isEmpty ? nil : PDFOCRLine(text: text, boundingBox: obs.boundingBox)
            }
    }
}
