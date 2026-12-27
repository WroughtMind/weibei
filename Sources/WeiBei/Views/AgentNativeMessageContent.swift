import AppKit
import SwiftUI
import WeiBeiCore

/// Only document content belongs in Markdown. Tool events may arrive mid-equation.
enum AgentNativeMessageContent {
    static func markdown(text: String, blocks: [AgentMessageContentBlock]) -> String {
        func isText(_ block: AgentMessageContentBlock) -> Bool { if case .text = block { true } else { false } }
        guard blocks.contains(where: { !isText($0) }) else { return text }
        let hasText = blocks.contains(where: isText)
        var remaining = text.count, result = hasText ? "" : text
        for (index, block) in blocks.enumerated() {
            switch block {
            case let .text(value):
                let count = min(remaining, value.count)
                result += value.prefix(count)
                remaining -= count
                if count < value.count { return result }
            case let .visualization(value): result += marker(value.id)
            case .unavailable: result += marker("unavailable-\(index)")
            }
        }
        if hasText, remaining > 0 { result += text.suffix(remaining) }
        return result
    }

    private static func marker(_ id: String) -> String {
        "\n\n![图示](weibei-visualization:\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id))\n\n"
    }
}

enum AgentAnswerMarkdownSegments {
    enum Part: Equatable { case text(String), attachment(String) }
    private static let marker = try? NSRegularExpression(pattern: #"!\[[^\]\n]*\]\(weibei-visualization:([^\)\s]+)\)"#)

    static func split(_ markdown: String) -> [Part] {
        guard let marker else { return [.text(markdown)] }
        let ns = markdown as NSString, raw = marker.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        guard !raw.isEmpty else { return [.text(markdown)] }
        let literals = MarkdownLiteralRanges.ranges(in: markdown)
        let matches = raw.filter { m in !literals.contains { NSIntersectionRange($0, m.range).length > 0 && !NSEqualRanges($0, m.range) } }
        guard !matches.isEmpty else { return [.text(markdown)] }
        var parts: [Part] = [], cursor = 0
        func appendText(_ chunk: String) { if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.text(chunk)) } }
        for match in matches {
            appendText(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let encoded = ns.substring(with: match.range(at: 1))
            parts.append(.attachment(encoded.removingPercentEncoding ?? encoded))
            cursor = NSMaxRange(match.range)
        }
        appendText(ns.substring(from: cursor))
        return parts
    }
}

struct AgentNativeContentAttachment: View {
    @EnvironmentObject private var store: WorkspaceStore
    let messageID: UUID
    let identifier: String
    let initialBlocks: [AgentMessageContentBlock]
    let onHeight: (CGFloat) -> Void

    var body: some View {
        let blocks = store.studySessions.lazy.flatMap(\.messages).first { $0.id == messageID }?.contentBlocks ?? initialBlocks
        Group {
            if let vis = blocks.compactMap({ if case let .visualization(v) = $0, v.id == identifier { v } else { nil } }).first {
                AgentVisualizationView(messageID: messageID, visualization: vis)
            } else if identifier.hasPrefix("unavailable-"), let index = Int(identifier.dropFirst(12)),
                      blocks.indices.contains(index), case let .unavailable(type, rawJSON) = blocks[index] {
                UnavailableAgentContentBlockView(type: type, rawJSON: rawJSON)
            }
        }
        .environment(\.weiBeiTextScale, store.interfaceTextScale.multiplier)
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { onHeight($0) }
    }
}
