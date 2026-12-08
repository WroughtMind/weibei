import Foundation

public struct CourseKnowledgeSource: Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var kind: String
    public var role: String
    public var text: String
    public var isTruncated: Bool
    public var indexedPageCount: Int?
    public var totalPageCount: Int?
    public var uncoveredPageNumbers: [Int]?
    public var failedPageNumbers: [Int]?
    public var failedPageReasons: [Int: String]?

    public init(
        id: String, title: String, subtitle: String, kind: String, role: String, text: String,
        isTruncated: Bool = false, indexedPageCount: Int? = nil, totalPageCount: Int? = nil,
        uncoveredPageNumbers: [Int]? = nil, failedPageNumbers: [Int]? = nil, failedPageReasons: [Int: String]? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.role = role
        self.text = text
        self.isTruncated = isTruncated
        self.indexedPageCount = indexedPageCount
        self.totalPageCount = totalPageCount
        self.uncoveredPageNumbers = uncoveredPageNumbers
        self.failedPageNumbers = failedPageNumbers
        self.failedPageReasons = failedPageReasons
    }
}

public enum CourseKnowledgeIndex {
    private static let hashTrimSet = CharacterSet(charactersIn: "# ")
    private static let pageHeadingRegex = try! NSRegularExpression(pattern: #"^第\s*\d+\s*页(?:（OCR）)?$"#)
    private static let chapterHeadingRegex = try! NSRegularExpression(pattern: #"^(?:第.+[章节讲部分]|Chapter\s+\d+|Section\s+\d+)"#, options: .caseInsensitive)

    private struct PreparedTerm {
        let string: String
        let asciiBytes: [UInt8]?
    }

    public static func build(title: String, sources: [CourseKnowledgeSource], links: [NoteSourceLink], query: String, currentMaterialID: String?, currentNoteID: String?) -> StudyAgentCourseContext {
        let included = Array(sources.prefix(500))
        let includedIDs = Set(included.map(\.id))
        let validLinks = links.filter { includedIDs.contains($0.noteItemID) && includedIDs.contains($0.sourceItemID) }
        let linkedMap = validLinks.reduce(into: [String: Set<String>]()) { map, link in
            map[link.noteItemID, default: []].insert(link.sourceItemID)
            map[link.sourceItemID, default: []].insert(link.noteItemID)
        }
        let sortedLinks = linkedMap.mapValues { $0.sorted() }
        let terms = Array(CourseDocumentSearchIndex.searchTerms(in: query).prefix(32))
        let preparedTerms: [PreparedTerm] = terms.map { t in
            let ascii = t.utf8.allSatisfy { $0 < 0x80 } ? t.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? ($0 &+ 0x20) : $0 } : nil
            return PreparedTerm(string: t, asciiBytes: ascii)
        }
        let asciiTerms = preparedTerms.compactMap(\.asciiBytes)
        let nonASCIITerms = Set(preparedTerms.compactMap { $0.asciiBytes == nil ? $0.string : nil })
        let currentIDs = Set([currentMaterialID, currentNoteID].compactMap { $0 })
        let directLinks = currentIDs.reduce(into: Set<String>()) { $0.formUnion(linkedMap[$1] ?? []) }

        var ranked: [(Int, CourseKnowledgeSource, Int)] = included.enumerated().map { idx, src in
            var score = (currentIDs.contains(src.id) ? 100_000 : 0) + (directLinks.contains(src.id) ? 50_000 : 0)
            if !preparedTerms.isEmpty {
                score += matchedTermCount(in: "\(src.title) \(src.subtitle)", asciiTerms: asciiTerms, nonASCIITerms: nonASCIITerms) * 40
                score += matchedTermCount(in: src.text, asciiTerms: asciiTerms, nonASCIITerms: nonASCIITerms) * 2
            }
            return (idx, src, score)
        }
        ranked.sort { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2 }

        var tagsByID: [String: [String]] = [:]
        tagsByID.reserveCapacity(included.count)
        let catalog = included.map { src -> StudyAgentCourseCatalogItem in
            let tags = src.role == "note" ? MarkdownTagSearch.tags(in: src.text) : []
            if src.role == "note" { tagsByID[src.id] = tags }
            return StudyAgentCourseCatalogItem(
                id: src.id, title: src.title, subtitle: src.subtitle, kind: src.kind, role: src.role,
                isCurrentMaterial: src.id == currentMaterialID, isCurrentNote: src.id == currentNoteID,
                linkedItemIDs: sortedLinks[src.id] ?? [], tags: tags
            )
        }
        let items = ranked.prefix(80).map { _, src, _ -> StudyAgentCourseItem in
            let excerpt = relevantExcerpt(in: src.text, preparedTerms: preparedTerms)
            return StudyAgentCourseItem(
                id: src.id, title: src.title, subtitle: src.subtitle, kind: src.kind, role: src.role,
                isCurrentMaterial: src.id == currentMaterialID, isCurrentNote: src.id == currentNoteID,
                linkedItemIDs: sortedLinks[src.id] ?? [], headings: headings(in: src.text),
                tags: tagsByID[src.id] ?? [], searchText: excerpt.text,
                isTruncated: src.isTruncated || excerpt.isTruncated,
                indexedPageCount: src.indexedPageCount, totalPageCount: src.totalPageCount,
                uncoveredPageNumbers: src.uncoveredPageNumbers, failedPageNumbers: src.failedPageNumbers,
                failedPageReasons: src.failedPageReasons?.mapValues(userFacingPDFReason)
            )
        }
        let relations = validLinks.prefix(500).map { StudyAgentCourseRelation(noteItemID: $0.noteItemID, sourceItemID: $0.sourceItemID) }
        return StudyAgentCourseContext(
            title: title, catalog: catalog, items: items, relations: relations,
            isTruncated: sources.count > included.count || validLinks.count > relations.count || included.contains { $0.isTruncated }
        )
    }

    private static func userFacingPDFReason(_ reason: String) -> String {
        switch PDFOCRFailureReason(rawValue: reason) {
        case .invalidPage: return "页面无效，可重试"
        case .rendering: return "页面无法显示，可重试"
        case .recognition: return "文字识别失败，可重试"
        case nil: return "页面处理失败，可重试"
        }
    }

    @inline(__always)
    private static func lowerASCII(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? (b &+ 0x20) : b }

    @inline(__always)
    private static func isASCIIAlnum(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    /// Zero-allocation term matcher for ASCII word tokens; delegates non-ASCII (CJK) terms to scanSearchTerms only when needed.
    private static func matchedTermCount(in text: String, asciiTerms: [[UInt8]], nonASCIITerms: Set<String>) -> Int {
        var count = 0
        if !asciiTerms.isEmpty {
            count += text.utf8.withContiguousStorageIfAvailable { buf -> Int in
                var found = 0
                let n = buf.count
                for term in asciiTerms {
                    let m = term.count
                    guard m > 0, m <= n else { continue }
                    let first = term[0]
                    var i = 0
                    while i <= n - m {
                        if lowerASCII(buf[i]) == first {
                            let leftOK = i == 0 || !isASCIIAlnum(buf[i - 1])
                            let rightOK = i + m == n || !isASCIIAlnum(buf[i + m])
                            if leftOK && rightOK {
                                var k = 1
                                while k < m && lowerASCII(buf[i + k]) == term[k] { k += 1 }
                                if k == m {
                                    found += 1
                                    break
                                }
                            }
                        }
                        i += 1
                    }
                }
                return found
            } ?? matchedTermCountFallback(in: text, targets: Set(asciiTerms.compactMap { String(bytes: $0, encoding: .utf8) }))
        }
        if !nonASCIITerms.isEmpty {
            count += matchedTermCountFallback(in: text, targets: nonASCIITerms)
        }
        return count
    }

    private static func matchedTermCountFallback(in text: String, targets: Set<String>) -> Int {
        var matched = Set<String>()
        CourseDocumentSearchIndex.scanSearchTerms(in: text) { term, _ in
            if targets.contains(term) {
                matched.insert(term)
                if matched.count == targets.count { return false }
            }
            return true
        }
        return matched.count
    }

    private static func countASCIIOccurrences(_ needle: [UInt8], in slice: Substring) -> Int {
        let m = needle.count
        guard m > 0 else { return 0 }
        let first = needle[0]
        return slice.utf8.withContiguousStorageIfAvailable { buf -> Int in
            let n = buf.count
            guard m <= n else { return 0 }
            var hits = 0, i = 0
            while i <= n - m {
                if lowerASCII(buf[i]) == first {
                    var k = 1
                    while k < m && lowerASCII(buf[i + k]) == needle[k] { k += 1 }
                    if k == m {
                        hits += 1
                        i += m
                        continue
                    }
                }
                i += 1
            }
            return hits
        } ?? 0
    }

    private static func relevantExcerpt(in text: String, preparedTerms: [PreparedTerm]) -> (text: String, isTruncated: Bool) {
        let utf8 = text.utf8
        let end = utf8.endIndex
        let limit = preparedTerms.isEmpty ? 3 : Int.max
        var sectionRanges: [Range<String.UTF8View.Index>] = []
        var cursor = utf8.startIndex
        var paraStart: String.UTF8View.Index?
        var paraEnd = cursor

        func flushPara() -> Bool {
            guard var s = paraStart else { return true }
            var e = paraEnd
            while s < e, utf8[s] == 0x20 || utf8[s] == 0x09 || utf8[s] == 0x0A || utf8[s] == 0x0D { s = utf8.index(after: s) }
            while e > s {
                let p = utf8.index(before: e)
                let b = utf8[p]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { e = p } else { break }
            }
            paraStart = nil
            if s < e {
                sectionRanges.append(s..<e)
                if sectionRanges.count >= limit { return false }
            }
            return true
        }

        while cursor < end {
            let lineStart = cursor
            var blank = true
            while cursor < end {
                let b = utf8[cursor]
                if b == 0x0A { break }
                if b != 0x20 && b != 0x09 && b != 0x0D { blank = false }
                cursor = utf8.index(after: cursor)
            }
            let lineEnd = cursor
            if cursor < end { cursor = utf8.index(after: cursor) }
            if blank {
                if !flushPara() { break }
            } else {
                if paraStart == nil { paraStart = lineStart }
                paraEnd = lineEnd
            }
        }
        if sectionRanges.count < limit { _ = flushPara() }
        guard !sectionRanges.isEmpty else { return ("", false) }

        let selected: [Substring]
        if preparedTerms.isEmpty {
            selected = sectionRanges.map { text[$0] }
        } else {
            let hasNonASCII = preparedTerms.contains { $0.asciiBytes == nil }
            var positive: [(Int, Substring, Int)] = []
            for (index, range) in sectionRanges.enumerated() {
                let slice = text[range]
                var score = 0
                var lowered: String?
                for term in preparedTerms {
                    if let bytes = term.asciiBytes {
                        score += countASCIIOccurrences(bytes, in: slice)
                    } else if hasNonASCII {
                        let lower = lowered ?? slice.lowercased()
                        lowered = lower
                        var pos = lower.startIndex
                        while let found = lower.range(of: term.string, range: pos..<lower.endIndex) {
                            score += 1
                            pos = found.upperBound
                        }
                    }
                }
                if score > 0 { positive.append((index, slice, score)) }
            }
            if positive.isEmpty {
                selected = sectionRanges.prefix(3).map { text[$0] }
            } else {
                selected = positive.sorted { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2 }.prefix(4).sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
        let joined = selected.joined(separator: "\n\n")
        let excerpt = String(joined.prefix(2_400))
        return (excerpt, text.count > excerpt.count || joined.count > excerpt.count)
    }

    private static func headings(in text: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let utf8 = text.utf8
        let end = utf8.endIndex
        var cursor = utf8.startIndex
        while cursor < end, result.count < 12 {
            let lineStart = cursor
            while cursor < end, utf8[cursor] != 0x0A, utf8[cursor] != 0x0D { cursor = utf8.index(after: cursor) }
            let lineEnd = cursor
            if cursor < end {
                let b = utf8[cursor]
                cursor = utf8.index(after: cursor)
                if b == 0x0D, cursor < end, utf8[cursor] == 0x0A { cursor = utf8.index(after: cursor) }
            }
            var a = lineStart
            while a < lineEnd, utf8[a] == 0x20 || utf8[a] == 0x09 { a = utf8.index(after: a) }
            guard a < lineEnd else { continue }
            let first = utf8[a]
            // Fast prefilter: only markdown '#' (0x23), 'C'/'c' (Chapter), 'S'/'s' (Section), or UTF-8 '第' (0xE7) can match.
            guard first == 0x23 || first == 0x43 || first == 0x63 || first == 0x53 || first == 0x73 || first == 0xE7 else { continue }
            var b = lineEnd
            while b > a {
                let prev = utf8.index(before: b)
                if utf8[prev] == 0x20 || utf8[prev] == 0x09 { b = prev } else { break }
            }
            let line = String(text[a..<b])
            let candidate: String?
            if first == 0x23 {
                candidate = line.trimmingCharacters(in: hashTrimSet)
            } else {
                let range = NSRange(location: 0, length: line.utf16.count)
                let matched = pageHeadingRegex.firstMatch(in: line, range: range) != nil
                    || (line.count <= 80 && chapterHeadingRegex.firstMatch(in: line, range: range) != nil)
                candidate = matched ? line : nil
            }
            if let candidate, !candidate.isEmpty, seen.insert(candidate).inserted { result.append(String(candidate.prefix(200))) }
        }
        return result
    }
}
