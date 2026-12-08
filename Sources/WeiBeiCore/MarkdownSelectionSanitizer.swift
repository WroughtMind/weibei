import Foundation

public enum MarkdownSelectionSanitizer {
    private static func rx(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }
    private static let preRules: [(NSRegularExpression, String)] = [(rx(#"<br\s*/?>"#, .caseInsensitive), "\n"), (rx(#"%%[\s\S]*?%%\n?"#), "")]
    private static let embedRegex = rx(#"!\[\[([^\]\n]+)\]\]"#), wikiLinkRegex = rx(#"\[\[([^\]\n]+)\]\]"#), imageRegex = rx(#"!\[([^\]\n]*)\]\([^\)\n]+\)"#)
    private static let inlineRules = [#"\[([^\]\n]+)\]\([^\)\n]+\)"#, #"==([^=\n]+)=="#, #"~~([^~\n]+)~~"#, #"`([^`\n]+)`"#, #"\^\[([^\]\n]+)\]"#].map { (rx($0), "$1") }
    private static let lineRules = [#"^\s*(?:>\s*)*(?:\\)?\[![A-Za-z][A-Za-z0-9_-]*\][+-]?\s*"#, #"^\s*>\s?"#, #"^\s*[-*+]\s+\[[ xX]\]\s*"#].map { (rx($0), "") }
    private static let postRules = [(rx(#"[ \t]+\n"#), "\n"), (rx(#"\n{2,}"#), "\n")]
    private static let imageSizeRegex = rx(#"^\d{1,4}(?:x\d{1,4})?$"#)

    public static func clean(_ text: String) -> String {
        var out = apply(preRules, to: text)
        out = replacingFields(in: out, with: embedRegex) { f in
            let target = (f.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines), label = stripSize(f.dropFirst())
            return label.isEmpty ? target : label
        }
        out = replacingFields(in: out, with: wikiLinkRegex) { f in
            let alias = f.dropFirst().joined(separator: "|").trimmingCharacters(in: .whitespacesAndNewlines)
            return alias.isEmpty ? (f.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : alias
        }
        out = replacingFields(in: out, with: imageRegex) { stripSize($0) }
        out = apply(inlineRules, to: out)
        out = out.components(separatedBy: .newlines).map { apply(lineRules, to: $0) }.joined(separator: "\n")
        return apply(postRules, to: out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func apply(_ rules: [(NSRegularExpression, String)], to text: String) -> String {
        rules.reduce(text) { $1.0.stringByReplacingMatches(in: $0, range: NSRange(location: 0, length: $0.utf16.count), withTemplate: $1.1) }
    }
    private static func replacingFields(in text: String, with regex: NSRegularExpression, transform: ([String]) -> String) -> String {
        let src = text as NSString, out = NSMutableString(string: text)
        for m in regex.matches(in: text, range: NSRange(location: 0, length: src.length)).reversed() {
            let r = m.numberOfRanges > 1 ? m.range(at: 1) : NSRange(location: NSNotFound, length: 0)
            let raw = r.location == NSNotFound ? "" : src.substring(with: r)
            out.replaceCharacters(in: m.range, with: transform(raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\|", with: "|").components(separatedBy: "|")))
        }
        return out as String
    }
    private static func stripSize<S: BidirectionalCollection>(_ fields: S) -> String where S.Element == String {
        let dropLast = fields.last.map {
            let s = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return imageSizeRegex.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
        } == true
        return (dropLast ? Array(fields.dropLast()) : Array(fields)).joined(separator: "|").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
