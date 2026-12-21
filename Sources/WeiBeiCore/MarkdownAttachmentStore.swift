import Foundation
import ImageIO
import UniformTypeIdentifiers
#if targetEnvironment(macCatalyst)
import QuickLookThumbnailing
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct MarkdownAttachment: Equatable, Sendable {
    public var src, alt: String
    public init(src: String, alt: String) { (self.src, self.alt) = (src, alt) }
}

public enum MarkdownAttachmentStore {
    public static let maximumImageByteCount = 20 * 1_024 * 1_024, maximumDecodedPixelCount = 40_000_000,
        saveMaximumImageByteCount = 200 * 1_024 * 1_024, maximumAnimatedImageByteCount = 50 * 1_024 * 1_024, downscaledImageLongEdge = 4096
    private static let invalidStemChars = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
    private static let svgAttrRegex = try! NSRegularExpression(pattern: #"\b([A-Za-z][A-Za-z0-9:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
    private static let mimeByExt = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "tif": "image/tiff", "tiff": "image/tiff", "heic": "image/heic"]
    private static let extByMIME = ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "image/tiff": "tiff", "image/heic": "heic"]
    struct StoredImage { let data: Data, fileExtension: String? }

    public static func attachmentError(code: Int, message: String) -> NSError {
        NSError(domain: "WeiBei.MarkdownAttachment", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
    public static func saveClipboardImage(_ data: Data, attachmentDirectory: URL, markdownBaseURLString: String) throws -> MarkdownAttachment {
        guard data.count <= saveMaximumImageByteCount else { throw attachmentError(code: 5, message: "图片文件过大") }
        guard let (source, _, mime) = decodeImageSource(data) else { throw attachmentError(code: 4, message: "无法读取剪贴板图片") }
        if let ext = extByMIME[mime], mime != "image/tiff" {
            return try save(data: data, originalName: "pasted-image." + ext, mime: mime,
                            attachmentDirectory: attachmentDirectory, markdownBaseURLString: markdownBaseURLString)
        }
        // macOS 截图也可能只提供 TIFF。转换前先沿用大图缩放策略。
        let image = largestFramePixelCount(source) > maximumDecodedPixelCount ? downscaledThumbnail(source)
            : CGImageSourceCreateImageAtIndex(source, 0, nil)
        guard let image, let png = encodedImage(image, typeIdentifier: UTType.png.identifier) else {
            throw attachmentError(code: 4, message: "无法转换剪贴板图片")
        }
        return try save(data: png, originalName: "pasted-image.png", mime: "image/png",
                        attachmentDirectory: attachmentDirectory, markdownBaseURLString: markdownBaseURLString)
    }

    public static func save(dataURL: String, originalName: String, mime: String, attachmentDirectory: URL, markdownBaseURLString: String) throws -> MarkdownAttachment {
        guard let comma = dataURL.firstIndex(of: ",") else { throw attachmentError(code: 1, message: "图片数据缺少 data URL 头部") }
        let encoded = dataURL[dataURL.index(after: comma)...]
        guard encoded.utf8.count <= ((saveMaximumImageByteCount + 2) / 3) * 4 else { throw attachmentError(code: 3, message: "图片数据过大") }
        guard dataURL[..<comma].contains(";base64"), let data = Data(base64Encoded: String(encoded)) else { throw attachmentError(code: 2, message: "图片数据不是有效的 base64") }
        return try save(data: data, originalName: originalName, mime: mime, attachmentDirectory: attachmentDirectory, markdownBaseURLString: markdownBaseURLString)
    }
    public static func save(data: Data, originalName: String, mime: String, attachmentDirectory: URL, markdownBaseURLString: String) throws -> MarkdownAttachment {
        let stored = try prepareImageForStorage(data: data, suggestedMIMEType: mime)
        try FileManager.default.createDirectory(at: attachmentDirectory, withIntermediateDirectories: true)
        let ext = stored.fileExtension ?? fileExtension(originalName: originalName, mime: mime)
        let rawStem = originalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "image" : URL(fileURLWithPath: originalName).deletingPathExtension().lastPathComponent
        let stem = safeFileStem(rawStem, fallback: "image", limit: 72)
        let target = (1...).lazy.map { attachmentDirectory.appendingPathComponent($0 == 1 ? "\(stem).\(ext)" : "\(stem)-\($0).\(ext)") }.first { !FileManager.default.fileExists(atPath: $0.path) }!
        try stored.data.write(to: target, options: [.atomic])
        return MarkdownAttachment(src: relativePath(to: target, markdownBaseURLString: markdownBaseURLString), alt: stem.replacingOccurrences(of: "-", with: " "))
    }

    static func prepareImageForStorage(data: Data, suggestedMIMEType: String?) throws -> StoredImage {
        if looksLikeSVG(data: data, suggestedMIMEType: suggestedMIMEType) { return try rasterizedSVG(data: data) }
        guard data.count <= saveMaximumImageByteCount else { throw attachmentError(code: 5, message: "图片文件过大") }
        let undecodable = attachmentError(code: 4, message: "图片文件已损坏或无法解码")
        guard let (source, frameCount, mimeType) = decodeImageSource(data) else { throw undecodable }
        if frameCount > 1 {
            guard data.count <= maximumAnimatedImageByteCount else { throw attachmentError(code: 6, message: "动图文件超过 50 MB 上限") }
            guard largestFramePixelCount(source) <= maximumDecodedPixelCount else { throw attachmentError(code: 7, message: "动图单帧尺寸过大") }
            return StoredImage(data: data, fileExtension: nil)
        }
        guard data.count > maximumImageByteCount || largestFramePixelCount(source) > maximumDecodedPixelCount else { return StoredImage(data: data, fileExtension: nil) }
        guard let thumbnail = downscaledThumbnail(source) else { throw undecodable }
        let formats: [(UTType, String)] = (["image/jpeg", "image/heic", "image/heif"].contains(mimeType) ? [] : [(.png, "png")]) + [(.jpeg, "jpg")]
        if let result = formats.lazy.compactMap({ type, ext in encodedImage(thumbnail, typeIdentifier: type.identifier).flatMap { $0.count <= maximumImageByteCount ? StoredImage(data: $0, fileExtension: ext) : nil } }).first { return result }
        throw attachmentError(code: 8, message: "图片过大，无法收纳")
    }
    static func looksLikeSVG(data: Data, suggestedMIMEType: String?) -> Bool {
        suggestedMIMEType?.lowercased() == "image/svg+xml" || String(decoding: data.prefix(4_096), as: UTF8.self).lowercased().contains("<svg")
    }
    static func rasterizedSVG(data: Data) throws -> StoredImage {
        let undecodable = attachmentError(code: 4, message: "SVG 图片无法解码")
        guard var image = cgImageByRasterizingSVG(data) else { throw undecodable }
        if max(image.width, image.height) > downscaledImageLongEdge {
            guard let raw = encodedImage(image, typeIdentifier: UTType.png.identifier),
                  let fitted = downscaledThumbnail(CGImageSourceCreateWithData(raw as CFData, nil)) else { throw undecodable }
            image = fitted
        }
        guard let png = encodedImage(image, typeIdentifier: UTType.png.identifier) else { throw undecodable }
        return StoredImage(data: png, fileExtension: "png")
    }
    static func cgImageByRasterizingSVG(_ data: Data) -> CGImage? {
        #if targetEnvironment(macCatalyst)
        guard let size = svgPointSize(data) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("svg")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        let req = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: max(UIScreen.main.scale, 1), representationTypes: .thumbnail)
        final class Slot { var image: CGImage? }
        let slot = Slot(), sem = DispatchSemaphore(value: 0)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            slot.image = rep?.cgImage
            sem.signal()
        }
        return sem.wait(timeout: .now() + 10) == .success ? slot.image : nil
        #elseif canImport(AppKit)
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        #else
        return nil
        #endif
    }
    static func svgPointSize(_ data: Data) -> CGSize? {
        let text = String(decoding: data.prefix(16_384), as: UTF8.self)
        guard let start = text.range(of: "<svg", options: .caseInsensitive), let end = text[start.lowerBound...].range(of: ">") else { return nil }
        let tag = String(text[start.lowerBound..<end.lowerBound])
        let viewBox = svgAttribute("viewBox", in: tag)?.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap(Double.init)
        let vb = viewBox?.count == 4 ? viewBox : nil
        func length(_ name: String, relativeTo view: Double?) -> Double? {
            guard let raw = svgAttribute(name, in: tag)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return view }
            if raw.hasSuffix("%"), let view, let pct = Double(raw.dropLast()) { return view * pct / 100 }
            return Double(raw.prefix(while: { $0.isNumber || $0 == "." || $0 == "-" })).flatMap { $0 > 0 ? $0 : nil }
        }
        guard let w = length("width", relativeTo: vb?[2]), let h = length("height", relativeTo: vb?[3]), w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }
    static func svgAttribute(_ name: String, in tag: String) -> String? {
        svgAttrRegex.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)).first {
            Range($0.range(at: 1), in: tag).map { tag[$0].lowercased() == name.lowercased() } == true
        }.flatMap { Range($0.range(at: 2).location != NSNotFound ? $0.range(at: 2) : $0.range(at: 3), in: tag) }.map { String(tag[$0]) }
    }
    static func largestFramePixelCount(_ source: CGImageSource) -> Int {
        (0..<CGImageSourceGetCount(source)).reduce(0) { largest, index in
            guard largest < Int.max, let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return Int.max }
            let (pixels, overflow) = w.multipliedReportingOverflow(by: h)
            return overflow ? Int.max : max(largest, pixels)
        }
    }
    static func downscaledThumbnail(_ source: CGImageSource?) -> CGImage? {
        source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: downscaledImageLongEdge] as CFDictionary) }
    }
    static func encodedImage(_ image: CGImage, typeIdentifier: String) -> Data? {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, typeIdentifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, (typeIdentifier == UTType.jpeg.identifier ? [kCGImageDestinationLossyCompressionQuality: 0.85] : [:]) as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (output as Data) : nil
    }

    public static func markdownImage(for attachment: MarkdownAttachment) -> String {
        let alt = attachment.alt.replacingOccurrences(of: #"[\[\]\n]"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return "![\(alt.isEmpty ? "image" : alt)](\(attachment.src.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")))"
    }
    public static func safeFileStem(_ value: String, fallback: String = "未命名", limit: Int = 80) -> String {
        let stem = value.components(separatedBy: invalidStemChars).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "-")
        return stem.isEmpty ? fallback : String(stem.prefix(limit))
    }
    public static func fileExtension(originalName: String, mime: String) -> String {
        let ext = URL(fileURLWithPath: originalName).pathExtension.lowercased()
        return isSupportedImageExtension(ext) ? ext : (extByMIME[mime.lowercased()] ?? "png")
    }
    public static func isSupportedImageExtension(_ value: String) -> Bool { mimeByExt[value.lowercased()] != nil }
    public static func mimeType(forFileExtension value: String) -> String { mimeByExt[value.lowercased()] ?? "image/png" }
    public static func validatedImageMIMEType(data: Data, suggestedMIMEType: String?, allowsSVG: Bool) -> String? {
        guard data.count <= maximumAnimatedImageByteCount else { return nil }
        if allowsSVG, suggestedMIMEType?.lowercased() == "image/svg+xml" {
            return data.count <= maximumImageByteCount && looksLikeSVG(data: data, suggestedMIMEType: nil) ? "image/svg+xml" : nil
        }
        guard let (source, frames, mimeType) = decodeImageSource(data), largestFramePixelCount(source) <= maximumDecodedPixelCount,
              data.count <= (frames > 1 ? maximumAnimatedImageByteCount : maximumImageByteCount) else { return nil }
        return mimeType
    }
    public static func relativePath(to target: URL, markdownBaseURLString: String) -> String {
        guard let baseURL = URL(string: markdownBaseURLString), baseURL.isFileURL else { return target.path }
        let basePath = baseURL.standardizedFileURL.path, targetPath = target.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : "\(basePath)/"
        return targetPath.hasPrefix(prefix) ? String(targetPath.dropFirst(prefix.count)) : target.path
    }
    private static func decodeImageSource(_ data: Data) -> (CGImageSource, Int, String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0, let type = CGImageSourceGetType(source), let mime = UTType(type as String)?.preferredMIMEType, mime.hasPrefix("image/") else { return nil }
        return (source, count, mime)
    }
}
