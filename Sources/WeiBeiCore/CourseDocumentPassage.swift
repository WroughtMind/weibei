import Foundation
import Markdown

/// 同一页或章节的原文；技术分块不改变它的位置或正文。
public struct CourseDocumentPassage: Sendable, Equatable {
    public var location: String, title: String?, pageIndex: Int?, sectionOrdinal: Int?, text: String

    init(storedLocation: String, text: String) {
        self.text = text
        if storedLocation.hasPrefix("第 "), let number = Int(storedLocation.split(separator: " ").dropFirst().first ?? "") {
            (location, title, pageIndex, sectionOrdinal) = ("page-\(number)", nil, number - 1, nil)
        } else {
            let parts = storedLocation.split(separator: " ", maxSplits: 1), rawTitle = parts.dropFirst().first.map(String.init)
            location = parts.first.map(String.init) ?? ""
            title = rawTitle?.hasPrefix("html-heading-") == true ? rawTitle?.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) : rawTitle
            pageIndex = nil
            sectionOrdinal = location.hasPrefix("markdown-heading-") ? Int(location.dropFirst("markdown-heading-".count)).map { $0 + 1 } : nil
        }
    }

    func matches(page: Int?, location requested: String?) -> Bool {
        if let page { return pageIndex == page - 1 }
        guard let requested, !requested.isEmpty else { return true }
        return location == requested || (!requested.contains("#") && location.hasPrefix("\(requested)#p"))
    }

    public func excerpt(matching query: String, maximumCharacters: Int = 2_000) -> CourseDocumentPassage? {
        guard !query.isEmpty, let match = text.range(of: query, options: .caseInsensitive) else { return nil }
        var result = self
        let start = text.index(match.lowerBound, offsetBy: -maximumCharacters / 4, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: max(maximumCharacters, text.distance(from: start, to: match.upperBound)), limitedBy: text.endIndex) ?? text.endIndex
        result.text = String(text[start..<end])
        return result
    }
}

enum CourseMarkdownSections {
    struct Section { var location: String, title: String?, text: String }

    static func parse(_ source: String) -> [Section] {
        let lines = source.components(separatedBy: "\n")
        var masked = lines, contentStart = 0
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            masked.replaceSubrange(0...end, with: repeatElement("", count: end + 1))
            contentStart = end + 1
        }
        var mathStart: Int?, mathRanges: [Range<Int>] = [], codeFence: (Character, Int)?
        for index in masked.indices {
            let line = masked[index].trimmingCharacters(in: .whitespaces), marker = line.prefix(while: { $0 == "`" || $0 == "~" })
            if let first = marker.first, marker.count >= 3, marker.allSatisfy({ $0 == first }) {
                if let fence = codeFence {
                    if first == fence.0, marker.count >= fence.1 { codeFence = nil }
                } else if mathStart == nil { codeFence = (first, marker.count) }
            }
            guard codeFence == nil else { continue }
            if line.hasPrefix("$$") {
                masked[index] = ""
                if let start = mathStart {
                    mathRanges.append(start..<(index + 1))
                    mathStart = nil
                } else if line.dropFirst(2).contains("$$") { mathRanges.append(index..<(index + 1)) }
                else { mathStart = index }
            } else if mathStart != nil { masked[index] = "" }
        }
        if let mathStart { mathRanges.append(mathStart..<lines.count) }
        let document = Document(parsing: masked.joined(separator: "\n"))
        var headings: [(start: Int, title: String)] = []
        func visit(_ node: Markup) {
            if let h = node as? Heading, let range = h.range { headings.append((range.lowerBound.line - 1, h.plainText)) }
            node.children.forEach(visit)
        }
        visit(document)
        func makeSections(_ items: [(start: Int, title: String)], prefix: String) -> [Section] {
            items.enumerated().map { idx, item in
                let end = idx + 1 < items.count ? items[idx + 1].start : lines.count
                return Section(location: "\(prefix)-\(idx)", title: item.title, text: lines[item.start..<end].joined(separator: "\n") + (end < lines.count ? "\n" : ""))
            }
        }
        if headings.isEmpty {
            func collapsedTitle(_ range: Range<Int>) -> String {
                String(lines[range].joined(separator: "\n").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))
            }
            let blocks: [(start: Int, title: String)] = (document.children.compactMap { node -> (Int, String)? in
                guard let r = node.range else { return nil }
                let start = max(r.lowerBound.line - 1, 0), end = min(max(r.upperBound.line, start + 1), lines.count)
                guard start < end else { return nil }
                let title = collapsedTitle(start..<end)
                return title.isEmpty ? nil : (start, title)
            } + mathRanges.compactMap { r in
                !r.isEmpty && r.lowerBound < lines.count ? (r.lowerBound, collapsedTitle(r.lowerBound..<min(r.upperBound, lines.count))) : nil
            }).sorted { $0.0 < $1.0 }
            return makeSections(blocks, prefix: "markdown-block")
        }
        let preamble: [Section] = headings.first.flatMap { first in
            guard first.start > contentStart else { return nil }
            let text = lines[contentStart..<first.start].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : [Section(location: "markdown-preamble", title: String(text.prefix(80)), text: text)]
        } ?? []
        return preamble + makeSections(headings, prefix: "markdown-heading")
    }
}
