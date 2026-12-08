import Foundation

/// 磁盘上的一个附件候选，供孤儿回收纯函数判定。
public struct MarkdownAttachmentFile: Equatable, Sendable {
    public var url: URL
    public var relativePath: String
    public var timestamp: Date
    public init(url: URL, relativePath: String, timestamp: Date) { (self.url, self.relativePath, self.timestamp) = (url, relativePath, timestamp) }
}

/// 按 markdown 引用回收无引用附件。只删「全库都未引用且超过宽限期」的附件。
public enum MarkdownAttachmentGC {
    public static let defaultGracePeriod: TimeInterval = 24 * 60 * 60
    public static let notebookAssetsDirectoryName = ".weibei-assets", appOwnedAttachmentsDirectoryName = "Attachments"

    public static func referencedRelativePaths(inMarkdownBodies bodies: [String]) -> Set<String> {
        bodies.reduce(into: Set<String>()) { $0.formUnion(referencedRelativePaths(in: $1)) }
    }

    public static func referencedRelativePaths(in markdown: String) -> Set<String> {
        var result = Set<String>(), searchStart = markdown.startIndex
        while let bang = markdown[searchStart...].range(of: "![") {
            searchStart = bang.upperBound
            guard let altEnd = markdown[searchStart...].range(of: "](") else { continue }
            var cursor = altEnd.upperBound
            while cursor < markdown.endIndex, markdown[cursor].isWhitespace { cursor = markdown.index(after: cursor) }
            guard cursor < markdown.endIndex else { break }
            let dest: Substring
            if markdown[cursor] == "<" {
                let inner = markdown.index(after: cursor)
                guard let gt = markdown[inner...].firstIndex(of: ">") else { continue }
                dest = markdown[inner..<gt]
            } else {
                let start = cursor
                while cursor < markdown.endIndex, markdown[cursor] != ")", !markdown[cursor].isWhitespace { cursor = markdown.index(after: cursor) }
                dest = markdown[start..<cursor]
            }
            let trimmed = dest.trimmingCharacters(in: .whitespacesAndNewlines), lowered = trimmed.lowercased()
            if !trimmed.isEmpty, !["http://", "https://", "data:"].contains(where: lowered.hasPrefix) {
                let normalized = normalizeReference(trimmed)
                if !normalized.isEmpty { result.insert(normalized) }
            }
        }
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
