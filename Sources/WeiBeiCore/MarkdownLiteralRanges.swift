import Foundation
import Markdown

/// Source ranges whose spelling must survive display-only prose cleanup.
public enum AgentCitationMarkup {
    private static let referenceLimit = 300
    private static let partialReference = try? NSRegularExpression(
        pattern: #"\[(?:材料|笔记|选区|学习记录|学习记忆|会话|问答)[：:][^\]\n]{0,\#(referenceLimit)}\z"#
    )

    public static func visibleText(_ text: String, streaming: Bool) -> String {
        guard streaming else { return text }
        // Only a trailing reference can be incomplete. Match ICU's scalar count, including emoji.
        let tail = text.unicodeScalars.suffix(referenceLimit + "[学习记录：".unicodeScalars.count)
        guard tail.contains("["), let match = partialReference?.firstMatch(in: text, range: NSRange(tail.startIndex..., in: text)),
              let range = Range(match.range, in: text),
              !MarkdownLiteralRanges.ranges(in: text).contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { return text }
        return String(text[..<range.lowerBound])
    }

    private static let regex = try? NSRegularExpression(
        pattern: #"\[(材料|笔记|选区|学习记录|学习记忆|会话|问答)[：:]\s*([^\]\n]{1,\#(referenceLimit)})\]"#
    )

    public static func displayText(from text: String) -> String {
        guard let regex, text.contains("[") else { return text }
        let literals = MarkdownLiteralRanges.ranges(in: text)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).filter { match in
            !literals.contains { NSIntersectionRange($0, match.range).length > 0 }
        }
        var cleaned = text
        for match in matches.reversed() {
            if let span = Range(match.range, in: cleaned) { cleaned.removeSubrange(span) }
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : cleaned
    }
}

public enum MarkdownLiteralRanges {
    public static func ranges(in source: String) -> [NSRange] {
        nodeRanges(in: source) {
            $0 is CodeBlock || $0 is InlineCode || $0 is HTMLBlock || $0 is InlineHTML || $0 is Link || $0 is Image
        }
    }

    static func nodeRanges(in source: String, matching predicate: (any Markup) -> Bool) -> [NSRange] {
        guard !source.isEmpty else { return [] }
        let utf16 = Array(source.utf16)
        var lineOffsets = [0]
        var i = 0
        while i < utf16.count {
            if utf16[i] == 0x0A {
                i += 1
                lineOffsets.append(i)
            } else if utf16[i] == 0x0D {
                i += (i + 1 < utf16.count && utf16[i + 1] == 0x0A) ? 2 : 1
                lineOffsets.append(i)
            } else {
                i += 1
            }
        }
        lineOffsets.append(utf16.count)
        let original = source as NSString
        func offset(_ loc: SourceLocation) -> Int {
            let line = min(max(0, loc.line - 1), lineOffsets.count - 2)
            let start = lineOffsets[line]
            let text = original.substring(with: NSRange(location: start, length: lineOffsets[line + 1] - start))
            return start + String(decoding: text.utf8.prefix(max(0, loc.column - 1)), as: UTF8.self).utf16.count
        }
        var ranges: [NSRange] = []
        func visit(_ node: any Markup) {
            if predicate(node), let range = node.range {
                let start = offset(range.lowerBound)
                ranges.append(NSRange(location: start, length: offset(range.upperBound) - start))
            } else {
                node.children.forEach(visit)
            }
        }
        visit(Document(parsing: source))
        return ranges
    }
}
