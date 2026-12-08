#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation
import PDFKit

/// Content-rail hover preview for PDF pages: thumbnail + first text lines via a latest-first serial queue.
struct PDFContentRailPreview {
    var image: WeiBeiPlatformImage
    var title: String
    var excerpt: String
}

final class PDFContentRailPreviewBox: NSObject {
    let preview: PDFContentRailPreview
    init(_ preview: PDFContentRailPreview) { self.preview = preview }
}

final class PDFContentRailPreviewLoader {
    static let shared = PDFContentRailPreviewLoader()

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "WeiBei.PDFContentRailPreview"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    private let documentCache = NSCache<NSString, PDFDocument>()
    private let previewCache = NSCache<NSString, PDFContentRailPreviewBox>()

    private init() {
        documentCache.countLimit = 3
        previewCache.countLimit = 80
        previewCache.totalCostLimit = 48 * 1024 * 1024
    }

    func load(url: URL, pageIndex: Int, completion: @escaping (PDFContentRailPreview?) -> Void) {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let docKey = "\(url.standardizedFileURL.path)#\(mtime)" as NSString
        let previewKey = "\(docKey)#page=\(pageIndex)" as NSString
        if let cached = previewCache.object(forKey: previewKey) {
            DispatchQueue.main.async { completion(cached.preview) }
            return
        }

        let op = BlockOperation()
        op.addExecutionBlock { [weak op, weak self] in
            guard let self, let op, !op.isCancelled else { return }
            let preview = self.renderPreview(url: url, pageIndex: pageIndex, docKey: docKey, previewKey: previewKey)
            if !op.isCancelled {
                DispatchQueue.main.async { completion(preview) }
            }
        }
        LatestFirstSerialQueue.enqueue(op, on: queue)
    }

    private func renderPreview(url: URL, pageIndex: Int, docKey: NSString, previewKey: NSString) -> PDFContentRailPreview? {
        let document: PDFDocument
        if let cached = documentCache.object(forKey: docKey) {
            document = cached
        } else if let loaded = PDFDocument(url: url) {
            documentCache.setObject(loaded, forKey: docKey)
            document = loaded
        } else {
            return nil
        }
        guard let page = document.page(at: pageIndex) else { return nil }
        let image = page.thumbnail(of: CGSize(width: 180, height: 240), for: .mediaBox)
        let lines = (page.string ?? "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let title = lines.first.map { String($0.prefix(52)) } ?? ""
        let bodyLines = lines.count > 1 ? lines.dropFirst() : lines[...]
        let preview = PDFContentRailPreview(image: image, title: title, excerpt: String(bodyLines.joined(separator: " ").prefix(180)))
        let cost = Int(max(1, image.size.width * image.size.height * 4))
        previewCache.setObject(PDFContentRailPreviewBox(preview), forKey: previewKey, cost: cost)
        return preview
    }
}
