import Foundation

enum NativeAgentSources {
    private static let labeledTools: Set<String> = ["weibei_course_read", "weibei_search_workspace", "weibei_read_discussion"]

    static func label(_ source: AgentReplySource, turn: Int, index: Int) -> AgentReplySource {
        var s = source
        s.label = "[\(s.kind == .discussion ? "问答" : s.kind == .selection ? "选区" : s.kind == .note ? "笔记" : "材料")：r\(turn).\(index)]"
        return s
    }

    static func attach(to result: inout NativeToolExecutionResult, name: String, turn: Int, index: inout Int) {
        guard !result.isError, labeledTools.contains(name), var payload = result.decodedHostResult else { return }
        for i in payload.items.indices where payload.items[i].source.map({ !$0.excerpt.isEmpty }) == true {
            index += 1
            payload.items[i].source = label(payload.items[i].source!, turn: turn, index: index)
        }
        if var discussions = payload.discussions {
            for d in discussions.indices where discussions[d].messages != nil {
                for m in discussions[d].messages!.indices {
                    index += 1
                    discussions[d].messages![m].source = label(discussions[d].messages![m].source, turn: turn, index: index)
                }
            }
            payload.discussions = discussions
        }
        result.hostResult = payload
        if let data = try? JSONEncoder().encode(payload) { result.text = String(decoding: data, as: UTF8.self) }
    }

    static func used(in text: String, available: [AgentReplySource]) -> [AgentReplySource] {
        var labels = Set<String>()
        return available.filter { !$0.label.isEmpty && text.contains($0.label) && labels.insert($0.label).inserted }
    }

    static func fromPayload(_ payload: StudyAgentHostToolResult, aliases: NativeStateAliases? = nil) -> [AgentReplySource] {
        (payload.items.compactMap(\.source) + (payload.discussions ?? []).flatMap { ($0.messages ?? []).map(\.source) })
            .map { aliases?.resolving($0) ?? $0 }.filter { !$0.label.isEmpty && !$0.excerpt.isEmpty }
    }

    static func fromToolText(_ text: String, aliases: NativeStateAliases? = nil) -> [AgentReplySource] {
        (try? JSONDecoder().decode(StudyAgentHostToolResult.self, from: Data(text.utf8))).map { fromPayload($0, aliases: aliases) } ?? []
    }
}
