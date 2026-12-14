import Foundation

public enum MarkdownTagSearch {
    private static let hashSet = CharacterSet(charactersIn: "#")
    private static let bracketSet = CharacterSet(charactersIn: "[]")
    private static let quoteSet = CharacterSet(charactersIn: "\"'")
    private static let tagCategories: Set<Unicode.GeneralCategory> = [
        .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
        .decimalNumber, .letterNumber, .otherNumber,
    ]

    public static func matches(query: String, in markdown: String) -> Bool {
        matches(query: query, tags: tags(in: markdown))
    }

    public static func matches(query rawQuery: String, tags: [String]) -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: hashSet)
        guard !query.isEmpty else { return false }
        let lowerQuery = query.lowercased()
        return tags.contains { $0.dropFirst().lowercased().contains(lowerQuery) }
    }

    public static func tags(in markdown: String) -> [String] { tags(in: markdown, cancellationCheck: {}) }
    public static func cancellableTags(in markdown: String) throws -> [String] { try tags(in: markdown) { try Task.checkCancellation() } }

    private static func tags(in markdown: String, cancellationCheck: () throws -> Void) rethrows -> [String] {
        try cancellationCheck()
        var found = Set<String>()
        let utf8 = markdown.utf8
        let end = utf8.endIndex
        var cursor = utf8.startIndex

        func nextLineRange() -> Range<String.UTF8View.Index> {
            let start = cursor
            while cursor < end {
                let b = utf8[cursor]
                if b == 0x0A || b == 0x0D {
                    let lineEnd = cursor
                    cursor = utf8.index(after: cursor)
                    if b == 0x0D, cursor < end, utf8[cursor] == 0x0A { cursor = utf8.index(after: cursor) }
                    return start..<lineEnd
                }
                cursor = utf8.index(after: cursor)
            }
            return start..<end
        }

        func trimmedRange(_ range: Range<String.UTF8View.Index>) -> Range<String.UTF8View.Index> {
            var a = range.lowerBound, b = range.upperBound
            while a < b, utf8[a] == 0x20 || utf8[a] == 0x09 { a = utf8.index(after: a) }
            while b > a {
                let prev = utf8.index(before: b)
                if utf8[prev] == 0x20 || utf8[prev] == 0x09 { b = prev } else { break }
            }
            return a..<b
        }

        func isThreeDashes(_ range: Range<String.UTF8View.Index>) -> Bool {
            var i = range.lowerBound
            for _ in 0..<3 {
                guard i < range.upperBound, utf8[i] == 0x2D else { return false }
                i = utf8.index(after: i)
            }
            return i == range.upperBound
        }

        if cursor < end {
            let saved = cursor
            if isThreeDashes(trimmedRange(nextLineRange())) {
                var fmRanges: [Range<String.UTF8View.Index>] = []
                var closed = false
                while cursor < end {
                    let lineRange = nextLineRange()
                    if isThreeDashes(trimmedRange(lineRange)) {
                        closed = true
                        break
                    }
                    fmRanges.append(lineRange)
                }
                if closed {
                    var readingList = false
                    for lineRange in fmRanges {
                        let tr = trimmedRange(lineRange)
                        guard tr.lowerBound < tr.upperBound else { continue }
                        let trimmed = markdown[tr]
                        if readingList, trimmed.hasPrefix("- ") {
                            addValueTags(trimmed.dropFirst(2), into: &found)
                            continue
                        }
                        if readingList, utf8[lineRange.lowerBound] != 0x20, utf8[lineRange.lowerBound] != 0x09 { readingList = false }
                        guard trimmed.count >= 5, trimmed.prefix(5).lowercased() == "tags:" else { continue }
                        let value = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if value.isEmpty { readingList = true } else { addValueTags(Substring(value), into: &found) }
                    }
                } else { cursor = saved }
            } else { cursor = saved }
        }

        var inFence = false
        while cursor < end {
            try cancellationCheck()
            let lineRange = nextLineRange()
            var a = lineRange.lowerBound
            let lineEnd = lineRange.upperBound
            while a < lineEnd, utf8[a] == 0x20 || utf8[a] == 0x09 { a = utf8.index(after: a) }
            if a < lineEnd {
                let first = utf8[a]
                if first == 0x60 || first == 0x7E {
                    let i1 = utf8.index(after: a)
                    if i1 < lineEnd, utf8[i1] == first {
                        let i2 = utf8.index(after: i1)
                        if i2 < lineEnd, utf8[i2] == first {
                            inFence.toggle()
                            continue
                        }
                    }
                }
            }
            guard !inFence else { continue }
            // Fast UTF-8 byte check: skip lines with no '#' byte (0x23) completely.
            var hasHash = false
            var scan = a
            while scan < lineEnd {
                if utf8[scan] == 0x23 {
                    hasHash = true
                    break
                }
                scan = utf8.index(after: scan)
            }
            if hasHash { extractBodyTags(in: markdown, range: a..<lineEnd, into: &found) }
        }
        try cancellationCheck()
        return found.sorted()
    }

    private static func addValueTags(_ rawValue: Substring, into found: inout Set<String>) {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: bracketSet)
        for piece in (value.contains(",") ? value.split(separator: ",") : [Substring(value)]) {
            let tag = piece.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: quoteSet).trimmingCharacters(in: hashSet)
            if !tag.isEmpty, tag.unicodeScalars.allSatisfy(isTagScalar) { found.insert("#\(tag)") }
        }
    }

    private static func extractBodyTags(in markdown: String, range: Range<String.UTF8View.Index>, into found: inout Set<String>) {
        let utf8 = markdown.utf8
        let lineEnd = range.upperBound
        var i = range.lowerBound
        var afterSpace = true
        while i < lineEnd {
            let b = utf8[i]
            if b == 0x60 { // '`'
                var j = utf8.index(after: i)
                var closed = false
                while j < lineEnd {
                    if utf8[j] == 0x60 {
                        i = utf8.index(after: j)
                        afterSpace = true
                        closed = true
                        break
                    }
                    j = utf8.index(after: j)
                }
                if !closed {
                    i = utf8.index(after: i)
                    afterSpace = false
                }
            } else if b == 0x23, afterSpace { // '#'
                let bodyStart = utf8.index(after: i)
                var tagEnd = bodyStart
                while tagEnd < lineEnd {
                    let tb = utf8[tagEnd]
                    if tb < 0x80 {
                        if isASCIITagByte(tb) { tagEnd = utf8.index(after: tagEnd) } else { break }
                    } else {
                        let scalar = markdown.unicodeScalars[tagEnd]
                        if isTagScalar(scalar) { tagEnd = markdown.unicodeScalars.index(after: tagEnd) } else { break }
                    }
                }
                while tagEnd > bodyStart {
                    let prev = utf8.index(before: tagEnd)
                    if utf8[prev] == 0x2D || utf8[prev] == 0x2F { tagEnd = prev } else { break }
                }
                if tagEnd > bodyStart {
                    found.insert(String(markdown[i..<tagEnd]))
                    i = tagEnd
                } else {
                    i = bodyStart
                }
                afterSpace = false
            } else if b < 0x80 {
                afterSpace = (b == 0x20 || b == 0x09 || b == 0x0B || b == 0x0C)
                i = utf8.index(after: i)
            } else {
                let scalar = markdown.unicodeScalars[i]
                afterSpace = scalar.properties.isWhitespace
                i = markdown.unicodeScalars.index(after: i)
            }
        }
    }

    @inline(__always)
    private static func isASCIITagByte(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
            || b == 0x5F || b == 0x2F || b == 0x2D
    }

    private static func isTagScalar(_ s: Unicode.Scalar) -> Bool {
        if s.value < 0x80 { return isASCIITagByte(UInt8(s.value)) }
        return tagCategories.contains(s.properties.generalCategory)
    }
}
