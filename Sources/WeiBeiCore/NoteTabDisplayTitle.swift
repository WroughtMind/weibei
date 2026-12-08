import Foundation

/// 笔记浮动 tab 显示名解析：自定义名 > 正文抬头 > 笔记文件名 > 正文回退。
public enum NoteTabDisplayTitle {
    public static let fallbackCharacterLimit = 20

    private static let stripRules: [(NSRegularExpression, String)] = [
        (#"^(?:[-*+]|\d+[.)])\s+"#, ""),
        (#"!\[[^\]]*\]\([^)]*\)"#, ""),
        (#"\[\[([^\]|]*)\|([^\]]*)\]\]"#, "$2"),
        (#"\[\[([^\]]*)\]\]"#, "$1"),
        (#"\[([^\]]*)\]\([^)]*\)"#, "$1"),
        (#"[*_`~]+"#, ""),
        (#"<[^>]+>"#, ""),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public static func resolve(customTitle: String?, noteTitle: String, body: String) -> String {
        normalizedCustomTitle(customTitle) ?? bodyTitleLine(from: body) ?? normalizedCustomTitle(noteTitle) ?? bodyExcerpt(from: body)
    }

    public static func bodyTitleLine(from body: String) -> String? {
        var found: String?
        forEachLine(in: body) { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return true }
            let text = strippedLine(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
            guard !text.isEmpty else { return true }
            found = String(text.prefix(fallbackCharacterLimit))
            return false
        }
        return found
    }

    public static func bodyStrictHeading(from body: String) -> String? {
        var found: String?
        forEachLine(in: body) { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return true }
            let marks = line.prefix { $0 == "#" }.count
            if marks > 0, line.dropFirst(marks).first?.isWhitespace == true {
                let text = strippedLine(line)
                if !text.isEmpty { found = String(text.prefix(fallbackCharacterLimit)) }
            }
            return false
        }
        return found
    }

    public static func bodyExcerpt(from body: String, limit: Int = fallbackCharacterLimit) -> String {
        var excerpt = ""
        forEachLine(in: body) { raw in
            let line = strippedLine(String(raw))
            guard !line.isEmpty else { return true }
            excerpt += excerpt.isEmpty ? line : " \(line)"
            return excerpt.count < limit
        }
        return String(excerpt.prefix(limit))
    }

    public static func normalizedCustomTitle(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func forEachLine(in body: String, _ visit: (Substring) -> Bool) {
        var cursor = body.startIndex
        while cursor < body.endIndex {
            var end = cursor
            while end < body.endIndex, !body[end].isNewline { end = body.index(after: end) }
            if !visit(body[cursor..<end]) { return }
            cursor = end < body.endIndex ? body.index(after: end) : end
        }
    }

    private static func strippedLine(_ rawLine: String) -> String {
        var slice = rawLine.trimmingCharacters(in: .whitespaces)[...]
        while slice.hasPrefix(">") { slice = slice.dropFirst().drop(while: \.isWhitespace) }
        let marks = slice.prefix { $0 == "#" }.count
        if marks > 0, slice.dropFirst(marks).first?.isWhitespace == true {
            slice = slice.dropFirst(marks).drop(while: \.isWhitespace)
        }
        let cleaned = stripRules.reduce(String(slice)) { text, rule in
            rule.0.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: rule.1)
        }
        return cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
