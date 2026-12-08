import AppKit
import SwiftUI
import WeiBeiCore

/// Ordered content uses native attachments in the same document while text is paced.
enum AgentNativeMessageContent {
    static func markdown(text: String, blocks: [AgentMessageContentBlock], activities: [AgentToolActivity] = []) -> String {
        let offsets = Set(activities.map { max(0, $0.textOffset ?? text.count) }).sorted()
        var inserted = Set<Int>()
        func decorate(_ value: String, start: Int) -> String {
            var output = "", cursor = value.startIndex, position = start
            for offset in offsets where offset >= start && offset <= start + value.count && inserted.insert(offset).inserted {
                let end = value.index(cursor, offsetBy: offset - position)
                output += value[cursor..<end] + marker("activity/\(offset)")
                (cursor, position) = (end, offset)
            }
            return output + value[cursor...]
        }
        func isText(_ block: AgentMessageContentBlock) -> Bool { if case .text = block { true } else { false } }
        guard blocks.contains(where: { !isText($0) }) else { return decorate(text, start: 0) }
        let hasText = blocks.contains(where: isText)
        var remaining = text.count, result = decorate(hasText ? "" : text, start: 0)
        for (index, block) in blocks.enumerated() {
            switch block {
            case let .text(value):
                let count = min(remaining, value.count)
                result += decorate(String(value.prefix(count)), start: text.count - remaining)
                remaining -= count
                if count < value.count { return result }
            case let .visualization(value): result += marker(value.id)
            case .unavailable: result += marker("unavailable-\(index)")
            }
        }
        if hasText, remaining > 0 { result += decorate(String(text.suffix(remaining)), start: text.count - remaining) }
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

struct AgentInlineToolActivity: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var streaming: AgentStreamingState
    let messageID: UUID
    let offset: Int

    private var activityMessage: AgentMessage? {
        guard var message = store.studySessions.lazy.flatMap(\.messages).first(where: { $0.id == messageID }) else { return nil }
        let count = message.text.count
        message.toolActivities = message.toolActivities.filter { ($0.textOffset ?? count) == offset }
        return message
    }

    var body: some View {
        if let message = activityMessage {
            let visibleCount = (streaming.isDisplaying(message.id) ? streaming.text : message.text).count
            let active = (streaming.isDisplaying(message.id) || message.completionState == .generating) && visibleCount <= offset
            AgentToolActivityGroup(
                message: message, autoOpen: active,
                arrivals: streaming.activityArrivalTimes(for: message.toolActivities.map(\.id), messageID: messageID)
            )
        }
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
            if identifier.hasPrefix("activity/"), let offset = Int(identifier.dropFirst(9)) {
                let sessionID = store.studySessions.first { $0.messages.contains { $0.id == messageID } }?.id
                AgentInlineToolActivity(streaming: store.streaming(in: sessionID), messageID: messageID, offset: offset)
            } else if let vis = blocks.compactMap({ if case let .visualization(v) = $0, v.id == identifier { v } else { nil } }).first {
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
