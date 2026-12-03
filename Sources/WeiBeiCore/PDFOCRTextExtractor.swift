#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation
import PDFKit
import Vision

public struct PDFOCRLine: Equatable {
    public var text: String
    public var boundingBox: CGRect

    public init(text: String, boundingBox: CGRect) {
        self.text = text
        self.boundingBox = boundingBox
    }
}

public struct PDFOCRPage: Equatable {
    public var pageIndex: Int
    public var lines: [PDFOCRLine]

    public init(pageIndex: Int, lines: [PDFOCRLine]) {
        self.pageIndex = pageIndex
        self.lines = lines
    }

    public var text: String {
        lines.map(\.text).joined(separator: "\n")
    }
}

public enum PDFOCRPageOutcome: Equatable {
    case text(PDFOCRPage)
    case empty(pageIndex: Int)
    case failed(pageIndex: Int, reason: PDFOCRFailureReason)
}

public enum PDFOCRFailureReason: String, Equatable, Sendable {
    case invalidPage = "invalid-page"
    case rendering
    case recognition
}

/// Vision uses the displayed crop box, with its origin at the lower left.
/// PDF selections and annotations use the page's unrotated coordinates.
public struct PDFOCRPageGeometry {
    private let pageToDisplay: CGAffineTransform
    private let displayBounds: CGRect

    public init(page: PDFPage) {
        pageToDisplay = page.transform(for: .cropBox)
        displayBounds = page.bounds(for: .cropBox).applying(pageToDisplay)
    }

    public func pageRect(for box: CGRect) -> CGRect {
        CGRect(x: displayBounds.minX + box.minX * displayBounds.width,
               y: displayBounds.minY + box.minY * displayBounds.height,
               width: box.width * displayBounds.width, height: box.height * displayBounds.height)
            .applying(pageToDisplay.inverted())
    }
}

public enum PDFOCRTextExtractor {
    public static func text(from document: PDFDocument, maxPages: Int = 12) -> String? {
        let text = pages(from: document, maxPages: maxPages)
            .map { "第 \($0.pageIndex + 1) 页（OCR）\n\($0.text)" }
            .joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }

    public static func pages(from document: PDFDocument, maxPages: Int = 12) -> [PDFOCRPage] {
        let pageLimit = min(max(document.pageCount, 0), max(maxPages, 0))
        guard pageLimit > 0 else { return [] }

        return pages(from: document, pageIndexes: Array(0..<pageLimit))
    }

    public static func pages(from document: PDFDocument, pageIndexes: [Int]) -> [PDFOCRPage] {
        let pageCount = max(document.pageCount, 0)
        let indexes = Array(Set(pageIndexes))
            .filter { $0 >= 0 && $0 < pageCount }
            .sorted()

        return indexes.compactMap { index in
            guard case let .text(page) = pageOutcome(from: document, pageIndex: index) else {
                return nil
            }
            return page
        }
    }

    public static func pageOutcome(from document: PDFDocument, pageIndex: Int) -> PDFOCRPageOutcome {
        guard pageIndex >= 0,
              pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else {
            return .failed(pageIndex: pageIndex, reason: .invalidPage)
        }
        guard let image = cgImage(for: page) else {
            return .failed(pageIndex: pageIndex, reason: .rendering)
        }
        return recognizePage(image, pageIndex: pageIndex)
    }

    /// Recognize only text for which the reader needs an additional selection surface.
    public static func supplementalText(from page: PDFPage, pageIndex: Int) -> PDFOCRPageOutcome {
        let hasText = page.numberOfCharacters > 0
        if hasText && !containsImages(on: page) { return .empty(pageIndex: pageIndex) }
        let geometry = PDFOCRPageGeometry(page: page)
        guard let image = cgImage(for: page, box: .cropBox) else {
            return .failed(pageIndex: pageIndex, reason: .rendering)
        }
        // Keep the original image context for recognition. Only the resulting
        // hit regions should exclude text PDFKit already knows how to select.
        let nativeGlyphs = (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }
            .filter { !$0.isEmpty && !$0.isInfinite }
        return recognizePage(image, pageIndex: pageIndex) { box in
            let rect = geometry.pageRect(for: box)
            return nativeGlyphs.contains { glyph in
                rect.contains(CGPoint(x: glyph.midX, y: glyph.midY)) ||
                    glyph.contains(CGPoint(x: rect.midX, y: rect.midY))
            }
        }
    }

    private static func recognizePage(_ image: CGImage, pageIndex: Int,
                                      coveredByNativeText: ((CGRect) -> Bool)? = nil) -> PDFOCRPageOutcome {
        guard let lines = recognizeLines(in: image, coveredByNativeText: coveredByNativeText) else {
            return .failed(pageIndex: pageIndex, reason: .recognition)
        }
        guard !lines.isEmpty else { return .empty(pageIndex: pageIndex) }
        return .text(PDFOCRPage(pageIndex: pageIndex, lines: lines))
    }

    private static func cgImage(for page: PDFPage, box: PDFDisplayBox = .mediaBox) -> CGImage? {
        let bounds = page.bounds(for: box).applying(page.transform(for: box))
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(2.0, 1600.0 / max(bounds.width, bounds.height))
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
#if targetEnvironment(macCatalyst)
        return page.thumbnail(of: size, for: box).cgImage
#else
        var rect = CGRect(origin: .zero, size: size)
        return page.thumbnail(of: size, for: box).cgImage(forProposedRect: &rect, context: nil, hints: nil)
#endif
    }

    private static func observations(in image: CGImage) -> [VNRecognizedTextObservation]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if #available(macOS 13.0, *) {
            request.revision = VNRecognizeTextRequestRevision3
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        }

        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        return request.results ?? []
    }

    private static func recognizeLines(in image: CGImage, coveredByNativeText: ((CGRect) -> Bool)?) -> [PDFOCRLine]? {
        observations(in: image)?
            .sorted { lhs, rhs in
                let yDelta = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
                return yDelta > 0.02
                    ? lhs.boundingBox.midY > rhs.boundingBox.midY
                    : lhs.boundingBox.minX < rhs.boundingBox.minX
            }
            .flatMap { observation -> [PDFOCRLine] in
                guard let candidate = observation.topCandidates(1).first, !observation.boundingBox.isEmpty else { return [] }
                let text = candidate.string
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
                guard let coveredByNativeText, coveredByNativeText(observation.boundingBox) else {
                    return [recognizedLine(candidate, range: text.startIndex..<text.endIndex,
                                           box: observation.boundingBox, image: image)]
                }
                // Vision can put image text and native text in the same line.
                // Retain contiguous image words and their measured positions.
                var lines: [PDFOCRLine] = []
                var run: Range<String.Index>?
                var bounds = CGRect.null
                func finishRun() {
                    if let run { lines.append(recognizedLine(candidate, range: run, box: bounds, image: image)) }
                    run = nil
                    bounds = .null
                }
                for word in text.split(whereSeparator: \.isWhitespace) {
                    let range = word.startIndex..<word.endIndex
                    guard let box = try? candidate.boundingBox(for: range)?.boundingBox,
                          !coveredByNativeText(box) else { finishRun(); continue }
                    run = (run?.lowerBound ?? word.startIndex)..<word.endIndex
                    bounds = bounds.union(box)
                }
                finishRun()
                return lines
            }
    }

    private static func recognizedLine(_ candidate: VNRecognizedText, range: Range<String.Index>,
                                       box: CGRect, image: CGImage) -> PDFOCRLine {
        let text = candidate.string[range]
        let original = PDFOCRLine(text: String(text), boundingBox: box)
        guard candidate.confidence < 1 else { return original }

        // A swallowed ideograph can leave its neighbour with two character cells.
        // Compare advances within this line so the check follows the typeface and zoom.
        let glyphBoxes: [CGRect] = text.indices.compactMap { index in
            guard text[index].unicodeScalars.first?.properties.isIdeographic == true,
                  let glyph = try? candidate.boundingBox(for: index..<text.index(after: index)),
                  glyph.boundingBox.width > 0 else { return nil }
            return glyph.boundingBox
        }
        guard glyphBoxes.count > 1 else { return original }
        let widths = glyphBoxes.map(\.width).sorted()
        let typicalWidth = widths[(widths.count - 1) / 2]
        let mergedBoxes = glyphBoxes.filter { ($0.width / typicalWidth).rounded() >= 2 }
        guard !mergedBoxes.isEmpty else { return original }

        let width = image.width, height = image.height
        let pixels = VNImageRectForNormalizedRect(box, width, height).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        let crop = CGRect(x: pixels.minX, y: CGFloat(height) - pixels.maxY, width: pixels.width, height: pixels.height)
        guard !pixels.isEmpty, let lineImage = image.cropping(to: crop),
              let lines = observations(in: lineImage), lines.count == 1,
              let reread = lines[0].topCandidates(1).first, reread.confidence > candidate.confidence else { return original }

        // Retain every original character. Each insertion must have its own glyph
        // position in the image area that the first read assigned to a single character.
        let corrected = reread.string
        let changes = corrected.difference(from: text)
        guard changes.removals.isEmpty, !changes.insertions.isEmpty else { return original }
        for case let .insert(offset, character, _) in changes.insertions {
            let index = corrected.index(corrected.startIndex, offsetBy: offset)
            guard character.unicodeScalars.first?.properties.isIdeographic == true,
                  let glyph = try? reread.boundingBox(for: index..<corrected.index(after: index)) else { return original }
            let local = glyph.boundingBox
            let center = CGPoint(x: (pixels.minX + local.midX * pixels.width) / CGFloat(width),
                                 y: (pixels.minY + local.midY * pixels.height) / CGFloat(height))
            let glyphWidth = local.width * pixels.width / CGFloat(width)
            guard mergedBoxes.contains(where: { $0.contains(center) && glyphWidth < $0.width }) else { return original }
        }
        return PDFOCRLine(text: corrected, boundingBox: box)
    }
}

extension PDFOCRTextExtractor {
    private struct PDFImageScan {
        var found = false
        var activeForms: Set<CGPDFStreamRef> = []
        var resources: CGPDFContentStreamRef?
    }

    public static func containsImages(on page: PDFPage?) -> Bool {
        guard let page = page?.pageRef else { return true }
        var scan = PDFImageScan()
        scanPDFImages(CGPDFContentStreamCreateWithPage(page), state: &scan)
        return scan.found
    }

    private static func scanPDFImages(
        _ content: CGPDFContentStreamRef, inheritedResources: CGPDFContentStreamRef? = nil, state: inout PDFImageScan
    ) {
        let previousResources = state.resources
        state.resources = inheritedResources ?? content
        defer { state.resources = previousResources; CGPDFContentStreamRelease(content) }
        guard let operators = CGPDFOperatorTableCreate() else { state.found = true; return }
        defer { CGPDFOperatorTableRelease(operators) }
        CGPDFOperatorTableSetCallback(operators, "BI") { scanner, info in
            guard let info else { return }
            info.assumingMemoryBound(to: PDFImageScan.self).pointee.found = true
            CGPDFScannerStop(scanner)
        }
        CGPDFOperatorTableSetCallback(operators, "Do") { scanner, info in
            guard let info else { return }
            let state = info.assumingMemoryBound(to: PDFImageScan.self)
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            let parent = CGPDFScannerGetContentStream(scanner)
            guard let resources = state.pointee.resources,
                  let object = CGPDFContentStreamGetResource(resources, "XObject", name) else { return }
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream else { return }
            guard let dictionary = CGPDFStreamGetDictionary(stream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
            switch String(cString: subtype) {
            case "Image": state.pointee.found = true
            case "Form":
                if state.pointee.activeForms.insert(stream).inserted {
                    defer { state.pointee.activeForms.remove(stream) }
                    var resources: CGPDFDictionaryRef?
                    _ = CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
                    PDFOCRTextExtractor.scanPDFImages(
                        CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, parent),
                        inheritedResources: resources == nil ? state.pointee.resources : nil, state: &state.pointee)
                }
            default: break
            }
            if state.pointee.found { CGPDFScannerStop(scanner) }
        }
        withUnsafeMutablePointer(to: &state) { pointer in
            let scanner = CGPDFScannerCreate(content, operators, pointer)
            defer { CGPDFScannerRelease(scanner) }
            if !CGPDFScannerScan(scanner) { pointer.pointee.found = true }
        }
    }
}
