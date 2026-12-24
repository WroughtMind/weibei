import Foundation
import Markdown

/// Display-only tail repair, adapted from Zeron (MIT, Copyright 2026 Wing).
public enum MarkdownStreamingDisplay {
    public static let pendingLink = "weibei-pending-link:"

    public static func source(_ source: String) -> String {
        guard let last = Document(parsing: source).children.reduce(nil as (any Markup)?, { _, next in next }),
              !(last is CodeBlock), !(last is HTMLBlock), let start = last.range?.lowerBound else { return source }
        let bytes = Array(source.utf8)
        var line = 1
        var offset = 0
        while line < start.line, offset < bytes.count {
            if bytes[offset] == 0x0A { line += 1 }
            offset += 1
        }
        offset += max(0, start.column - 1)
        guard offset <= bytes.count else { return source }
        let prefix = String(decoding: bytes.prefix(offset), as: UTF8.self)
        let tail = String(decoding: bytes.dropFirst(offset), as: UTF8.self)
        if last is Paragraph {
            // Keep TeX out of the emphasis/link repair below. Only defer the
            // current paragraph, never a later paragraph or a literal code block.
            if tail.hasPrefix("$$") || tail.hasPrefix("\\[") {
                let closing = tail.hasPrefix("$$") ? "$$" : "\\]"
                let formula = tail.dropFirst(2)
                if formula.contains(closing) { return source }
                // A new line after an unterminated one-line equation can be prose.
                if let newline = formula.firstIndex(where: \.isNewline),
                   !formula[..<newline].allSatisfy(\.isWhitespace),
                   !formula[newline...].allSatisfy(\.isWhitespace) { return source }
                return prefix
            }
            if isPendingTableHeader(tail) { return prefix }
        }
        return prefix + mend(tail)
    }

    /// Preserve all received content on interruption. Only keep a display repair
    /// that closes inline formatting, never a hidden fragment or a placeholder link.
    public static func interruptedSource(_ text: String) -> String {
        let repaired = source(text)
        guard repaired != text, repaired.hasPrefix(text),
              repaired.dropFirst(text.count).allSatisfy({ "*_`~".contains($0) }) else { return text }
        return repaired
    }

    private static func isPendingTableHeader(_ tail: String) -> Bool {
        guard tail.first == "|" else { return false }
        // Once the separator is valid, Markdown returns a Table instead of
        // a Paragraph and subsequent rows can stream normally.
        let lines = tail.split(maxSplits: 2, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let header = lines[0].dropFirst()
        guard header.isEmpty || header.first?.isWhitespace == true || header.lazy.filter({ $0 == "|" }).prefix(2).count == 2 else { return false }
        return lines.count == 1 || (lines.count == 2 && lines[1].allSatisfy {
            $0 == "|" || $0 == "-" || $0 == ":" || $0.isWhitespace
        })
    }

    private static func mend(_ text: String) -> String {
        let chars = Array(text)
        var delimiters: [(char: Character, count: Int, end: Int)] = []
        var brackets: [Int] = []
        var code: (count: Int, end: Int)?
        var lastContent = -1
        var i = 0
        func at(_ idx: Int) -> Character? { chars.indices.contains(idx) ? chars[idx] : nil }
        func run(_ idx: Int) -> Int { chars[idx...].prefix { $0 == chars[idx] }.count }
        func word(_ c: Character?) -> Bool { c?.isLetter == true || c?.isNumber == true }

        while i < chars.count {
            let char = chars[i]
            if code == nil && char == "\\" {
                lastContent = min(i + 1, chars.count - 1)
                i += 2
            } else if char == "`" {
                let count = run(i)
                if let open = code {
                    if open.count == count { code = nil } else { lastContent = i + count - 1 }
                } else { code = (count, i + count) }
                i += count
            } else if code != nil {
                lastContent = i
                i += 1
            } else if char == "*" || char == "_" || char == "~" {
                let count = run(i)
                let end = i + count
                let previous = at(i - 1)
                let next = at(end)
                if (char == "~" && count > 2) || (word(previous) && word(next) && (char == "_" || (count == 1 && char == "*"))) {
                    lastContent = end - 1
                } else {
                    var remaining = count
                    if let previous, !previous.isWhitespace, let index = delimiters.lastIndex(where: { $0.char == char }) {
                        let consumed = min(remaining, delimiters[index].count)
                        delimiters[index].count -= consumed
                        remaining -= consumed
                        delimiters.removeSubrange((delimiters[index].count == 0 ? index : index + 1)..<delimiters.count)
                    }
                    if remaining > 0 {
                        if end == chars.count { return mend(String(chars[..<(end - remaining)])) }
                        if let next, !next.isWhitespace, char != "~" || remaining == 2 { delimiters.append((char, remaining, end)) }
                        else { lastContent = end - 1 }
                    }
                }
                i = end
            } else if char == "[" {
                brackets.append(i)
                i += 1
            } else if char == "]", let open = brackets.popLast() {
                delimiters.removeAll { $0.end > open }
                if at(i + 1) == "(" {
                    var j = i + 2
                    var depth = 0
                    while j < chars.count {
                        if chars[j] == "\\" { j += 2 }
                        else if chars[j] == "(" {
                            depth += 1
                            j += 1
                        } else if chars[j] == ")" {
                            if depth == 0 { break }
                            depth -= 1
                            j += 1
                        } else { j += 1 }
                    }
                    if j >= chars.count { return String(chars[..<i]) + "](\(pendingLink))" }
                    lastContent = j
                    i = j + 1
                } else {
                    lastContent = i
                    i += 1
                }
            } else {
                if !char.isWhitespace { lastContent = i }
                i += 1
            }
        }
        var pending = delimiters.filter { lastContent >= $0.end }.map { ($0.end, String(repeating: String($0.char), count: $0.count)) }
        if let code, lastContent >= code.end { pending.append((code.end, String(repeating: "`", count: code.count))) }
        if let open = brackets.last, lastContent > open { pending.append((open, "](\(pendingLink))")) }
        let closers = pending.sorted { $0.0 > $1.0 }.map(\.1).joined()
        if let newline = chars.lastIndex(of: "\n") {
            let tail = String(chars[(newline + 1)...].drop { $0 == " " || $0 == "\t" })
            if ["-", "--", "=", "=="].contains(tail), newline > 0, !chars[newline - 1].isWhitespace {
                return String(chars[..<newline]) + closers + String(chars[newline...]) + "\u{200B}"
            }
        }
        guard !closers.isEmpty else { return text }
        let end = chars.count - chars.reversed().prefix { $0.isWhitespace }.count
        return String(chars[..<end]) + closers + String(chars[end...])
    }
}
