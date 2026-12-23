import Foundation
import Markdown

/// Shared Chinese emphasis boundaries; code remains byte-for-byte unchanged.
public enum MarkdownEmphasisNormalizer {
    private static let emphasisRules: [(NSRegularExpression, String)] = [
        (#"([\p{L}\p{N}])(\*\*|__)(?=[\p{Ps}\p{Pi}][^*_\n]*[\p{Pe}\p{Pf}]\2)"#, "$1 $2"),
        (#"(^|[\s\p{P}])(\*\*|__)([^\s*_\n][^*_\n]*\p{P})\2(?=[^\s\p{P}])"#, "$1$2$3$2 "),
        (#"(^|[\s\p{P}])(\*\*|__)([^\s*_\n](?:[^*_\n]*?\S)?)[ \t]+\2(?=\S)"#, "$1$2$3$2"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static func normalize(_ source: String) -> String {
        emphasisRules.reduce(source) { text, rule in
            rule.0.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: rule.1)
        }
    }

    public static func prepare(_ source: String) -> (text: String, codeRanges: [NSRange]) {
        let protected = MarkdownLiteralRanges.nodeRanges(in: source) { $0 is CodeBlock || $0 is InlineCode }
            .sorted { $0.location < $1.location }
        let original = source as NSString
        var normalized = ""
        var previousEnd = 0
        var codeRanges: [NSRange] = []
        for range in protected {
            normalized += normalize(original.substring(with: NSRange(location: previousEnd, length: range.location - previousEnd)))
            codeRanges.append(NSRange(location: normalized.utf16.count, length: range.length))
            normalized += original.substring(with: range)
            previousEnd = NSMaxRange(range)
        }
        normalized += normalize(original.substring(from: previousEnd))
        return (normalized, codeRanges)
    }
}
