import Foundation
import SwiftSoup

/// 磁盘上的一个附件候选，供孤儿回收纯函数判定。
public struct MarkdownAttachmentFile: Equatable, Sendable {
    public var url: URL
    public var relativePath: String
    public var timestamp: Date
    public init(url: URL, relativePath: String, timestamp: Date) { (self.url, self.relativePath, self.timestamp) = (url, relativePath, timestamp) }
}

/// 只有全库都未引用且超过宽限期的附件才可移到废纸篓。
public enum MarkdownAttachmentGC {
    public static let defaultGracePeriod: TimeInterval = 24 * 60 * 60
    public static let notebookAssetsDirectoryName = ".weibei-assets", appOwnedAttachmentsDirectoryName = "Attachments"

    public static func referencedRelativePaths(inMarkdownBodies bodies: [String]) -> Set<String> {
        bodies.reduce(into: Set<String>()) { $0.formUnion(referencedRelativePaths(in: $1)) }
    }

    // 表格里分隔图片说明和尺寸的竖线可能写成 \|。
    private static let embed = try! NSRegularExpression(pattern: #"!\[\[([^\]|\r\n]+?)(?:\\?\|[^\]\r\n]*)?\]\]"#)
    // 图片说明可包含括号，路径可以用尖括号包裹，也可以包含成对的圆括号。
    private static let inlineImage = try! NSRegularExpression(
        pattern: #"!\[(?:[^\[\]\\]|\\.|\[[^\]\r\n]*\])*\]\(\s*(?:<([^>\r\n]+)>|((?:\([^\s()]*\)|[^\s)])+))"#)
    // 保存时只扫描 img 的 src，跳过引号内的文字和 data-src，避免为整篇笔记构建 HTML 树。
    private static let htmlImage = try! NSRegularExpression(
        pattern: #"(?i)<img(?=\s)(?:"[^"]*"|'[^']*'|[^"'<>])*?\ssrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>]+))"#)

    public static func referencedRelativePaths(in markdown: String) -> Set<String> {
        var result = Set<String>()
        func keep(_ source: String) {
            let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty, !src.hasPrefix("//") else { return }
            if let colon = src.firstIndex(of: ":"), !src[..<colon].contains("/"), src[..<colon].lowercased() != "file" { return }
            // 魏碑写出的本地文件名可以直接包含 #，同时也要识别带查询串或锚点的图片地址。
            var path = String(src.prefix { $0 != "?" })
            if let hash = path.firstIndex(of: "#"),
               MarkdownAttachmentStore.isSupportedImageExtension((String(path[..<hash]) as NSString).pathExtension) {
                path.removeSubrange(hash...)
            }
            if !path.isEmpty { result.insert(normalizeReference(path)) }
        }

        let range = NSRange(markdown.startIndex..., in: markdown)
        func scan(_ pattern: NSRegularExpression, html: Bool = false) {
            for match in pattern.matches(in: markdown, range: range) {
                let paths = (1..<match.numberOfRanges).lazy.compactMap { Range(match.range(at: $0), in: markdown) }
                guard let path = paths.first else { continue }
                let src = String(markdown[path])
                if html, src.contains("&"), let decoded = try? Entities.unescape(src) { keep(decoded) }
                else { keep(src) }
            }
        }
        if markdown.contains("![") { scan(embed); scan(inlineImage) }
        if markdown.range(of: "<img", options: .caseInsensitive) != nil { scan(htmlImage, html: true) }
        return result
    }

    public static func urlsEligibleForDeletion(files: [MarkdownAttachmentFile], referencedRelativePaths: Set<String>, now: Date, gracePeriod: TimeInterval = defaultGracePeriod) -> [URL] {
        let refs = Set(referencedRelativePaths.flatMap(referenceKeys))
        return files.compactMap { file in
            !referenceKeys(file.relativePath).contains(where: refs.contains) && now.timeIntervalSince(file.timestamp) >= gracePeriod ? file.url : nil
        }
    }

    private static func referenceKeys(_ raw: String) -> [String] {
        let path = normalizeReference(raw)
        return path.isEmpty ? [] : [path, normalizeReference((path as NSString).lastPathComponent)]
    }

    static func normalizeReference(_ raw: String) -> String {
        var path = (raw.removingPercentEncoding ?? raw).replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        return path.lowercased()
    }
}
