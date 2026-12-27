import Foundation
import WeiBeiCore

/// Normalizes formula delimiters and common model output for Markdown renderers.
enum AgentChatKaTeXMarkdown {
    private static let inlineMath = try? NSRegularExpression(pattern: #"(?<![\\\d$])\$(?=\S)([^\r\n$]+?)(?<=\S)(?<!\\)\$(?!\d)"#)
    private static let singleLineDisplayMath = try? NSRegularExpression(pattern: #"^[ \t]*\$\$([^$\n]+)\$\$[ \t]*$"#, options: [.anchorsMatchLines])
    private static let bracketMultiLineMath = try? NSRegularExpression(pattern: #"\[\s*\n([\s\S]*?\\[A-Za-z]+[\s\S]*?)\n\s*\]"#)
    private static let bracketSingleLineMath = try? NSRegularExpression(pattern: #"(?m)^\[\s*([^\n\]]*?\\[A-Za-z]+[^\n\]]*?)\]\s*$"#)
    private static let hatSpacedArgument = try? NSRegularExpression(pattern: #"\\hat\s+([A-Za-z\\]+)"#)
    private static let hatGluedArgument = try? NSRegularExpression(pattern: #"\\hat(?!\{)(\\[A-Za-z]+|[A-Za-z])"#)
    private static let unsupportedUnderbrace = try? NSRegularExpression(pattern: #"(\\underbrace)(?=\s*\{)"#)

    private static let mathMarkers = CharacterSet(charactersIn: "\\$")

    static func formatted(_ text: String) -> String {
        // Most streaming updates are prose. Check for either math introducer in a single scan.
        guard text.rangeOfCharacter(from: mathMarkers) != nil else { return text }
        return protectInlineMath(prepare(text))
    }

    static func prepare(_ raw: String) -> String {
        let hasBackslash = raw.contains("\\")
        let hasBracket = hasBackslash && raw.contains("["), hasHat = hasBackslash && raw.contains("\\hat")
        let hasUnderbrace = hasBackslash && raw.contains("\\underbrace")
        guard hasBracket || hasHat || hasUnderbrace || raw.contains("$$") else { return raw }

        var text = raw
        var literals: [NSRange]? = nil
        if hasBracket {
            text = replaceMatches(in: text, regex: bracketMultiLineMath, trim: .whitespacesAndNewlines, literals: &literals) { "$$\n\($0)\n$$" }
            text = replaceMatches(in: text, regex: bracketSingleLineMath, trim: .whitespacesAndNewlines, literals: &literals) { "$$\($0)$$" }
        }
        if text.contains("$$") { text = expandDisplayMath(text, literals: &literals) }
        if hasHat {
            text = replaceMatches(in: text, regex: hatSpacedArgument, trim: .whitespacesAndNewlines, literals: &literals) { "\\hat{\($0)}" }
            text = replaceMatches(in: text, regex: hatGluedArgument, trim: .whitespacesAndNewlines, literals: &literals) { "\\hat{\($0)}" }
        }
        if hasUnderbrace { text = replaceMatches(in: text, regex: unsupportedUnderbrace, literals: &literals) { _ in #"\underline"# } }
        return text
    }

    static func protectInlineMath(_ text: String) -> String {
        guard text.contains("$") else { return text }
        var literals: [NSRange]? = nil
        return replaceMatches(in: text, regex: inlineMath, literals: &literals) { "\\(\($0)\\)" }
    }

    static func expandSingleLineDisplayMath(in text: String) -> String {
        guard text.contains("$$") else { return text }
        var literals: [NSRange]? = nil
        return expandDisplayMath(text, literals: &literals)
    }

    private static func expandDisplayMath(_ text: String, literals: inout [NSRange]?) -> String {
        #if DEBUG
        assert(displayMathExpansionSelfCheckPassed, "single-line $$ expansion self-check failed")
        #endif
        return replaceMatches(in: text, regex: singleLineDisplayMath, trim: .whitespaces, literals: &literals) { "$$\n\($0)\n$$" }
    }

    #if DEBUG
    private static let displayMathExpansionSelfCheckPassed: Bool = {
        var literals: [NSRange]? = nil
        let expanded = replaceMatches(in: "前文\n\n$$a + b$$\n\n后文 $c$ 与 $$d$$ 行内混排", regex: singleLineDisplayMath, trim: .whitespaces, literals: &literals) { "$$\n\($0)\n$$" }
        return expanded.contains("$$\na + b\n$$") && expanded.contains("与 $$d$$ 行内混排")
    }()
    #endif

    /// Fast O(N) literal scanner for inline/fenced code spans; falls back to swift-markdown only if HTML, links, or indented code blocks exist.
    private static func fastLiteralRanges(in text: String) -> [NSRange] {
        var needsFullParser = false
        var hasBacktick = false
        var spaces = 0, sawBracket = false
        var prev: UInt8 = 0
        for byte in text.utf8 {
            if byte == 0x7E || byte == 0x3C || byte == 0x09 {
                needsFullParser = true
                break
            }
            if byte == 0x60 { hasBacktick = true }
            if byte == 0x20 {
                spaces += 1
                if spaces == 4 {
                    needsFullParser = true
                    break
                }
            } else {
                spaces = 0
                if byte == 0x5B {
                    sawBracket = true
                } else if sawBracket && prev == 0x5D && (byte == 0x28 || byte == 0x3A) {
                    needsFullParser = true
                    break
                }
            }
            prev = byte
        }
        if needsFullParser { return MarkdownLiteralRanges.ranges(in: text).filter { $0.length > 0 } }
        guard hasBacktick else { return [] }
        let units = Array(text.utf16)
        let n = units.count
        var ranges: [NSRange] = []
        var i = 0
        var atLineStart = true
        while i < n {
            let u = units[i]
            if u == 0x0A || u == 0x0D {
                atLineStart = true
                i += 1
                continue
            }
            if atLineStart && u == 0x20 {
                i += 1
                continue
            }
            if u == 0x60 {
                let start = i
                var ticks = 0
                while i < n && units[i] == 0x60 {
                    ticks += 1
                    i += 1
                }
                if atLineStart && ticks >= 3 {
                    while i < n && units[i] != 0x0A { i += 1 }
                    if i < n { i += 1 }
                    while i < n {
                        var j = i
                        while j < n && units[j] == 0x20 { j += 1 }
                        var closeTicks = 0
                        while j < n && units[j] == 0x60 {
                            closeTicks += 1
                            j += 1
                        }
                        if closeTicks >= ticks {
                            while j < n && units[j] == 0x20 { j += 1 }
                            if j == n || units[j] == 0x0A || units[j] == 0x0D {
                                i = j
                                break
                            }
                        }
                        while i < n && units[i] != 0x0A { i += 1 }
                        if i < n { i += 1 }
                    }
                    ranges.append(NSRange(location: start, length: i - start))
                    atLineStart = true
                    continue
                }
                var j = i
                var foundClose = false
                while j < n {
                    if units[j] == 0x60 {
                        var closeTicks = 0
                        while j < n && units[j] == 0x60 {
                            closeTicks += 1
                            j += 1
                        }
                        if closeTicks == ticks {
                            ranges.append(NSRange(location: start, length: j - start))
                            i = j
                            foundClose = true
                            break
                        }
                    } else {
                        j += 1
                    }
                }
                if !foundClose { i = start + ticks }
                atLineStart = false
                continue
            }
            atLineStart = false
            i += 1
        }
        return ranges
    }

    private static func replaceMatches(
        in text: String, regex: NSRegularExpression?, trim: CharacterSet? = nil,
        literals: inout [NSRange]?, transform: (String) -> String
    ) -> String {
        let utf16 = text.utf16
        guard let regex else { return text }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: utf16.count))
        guard !matches.isEmpty else { return text }
        var litRanges = literals ?? fastLiteralRanges(in: text)
        literals = litRanges

        var output = "", cursor = 0, litIndex = 0, delta = 0, changed = false
        var cursorIdx = utf16.startIndex
        for match in matches {
            let range = match.range
            while litIndex < litRanges.count && NSMaxRange(litRanges[litIndex]) <= range.location {
                litRanges[litIndex].location += delta
                litIndex += 1
            }
            if litIndex < litRanges.count && litRanges[litIndex].location < NSMaxRange(range) { continue }
            guard match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound else { continue }
            let cap = match.range(at: 1)
            if !changed {
                output.reserveCapacity(text.utf8.count)
                changed = true
            }
            let startIdx = utf16.index(cursorIdx, offsetBy: range.location - cursor)
            let capStart = utf16.index(startIdx, offsetBy: cap.location - range.location)
            let capEnd = utf16.index(capStart, offsetBy: cap.length)
            output.append(contentsOf: text[cursorIdx..<startIdx])
            let rawCapture = String(text[capStart..<capEnd])
            let replacement = transform(trim.map { rawCapture.trimmingCharacters(in: $0) } ?? rawCapture)
            output.append(replacement)
            delta += replacement.utf16.count - range.length
            cursor = NSMaxRange(range)
            cursorIdx = utf16.index(capEnd, offsetBy: cursor - NSMaxRange(cap))
        }
        guard changed else { return text }
        while litIndex < litRanges.count {
            litRanges[litIndex].location += delta
            litIndex += 1
        }
        literals = litRanges
        output.append(contentsOf: text[cursorIdx...])
        return output
    }
}
