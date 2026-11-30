import Foundation

enum NativeComposerPrediction {
    private static let instructions = """
    为魏碑的对话输入框拟一条用户接下来最可能发的消息。对话记录只供判断用户的意图。
    结合最新一轮和此前的对话，用用户自己的语言和口气写。延续用户正在做的事，保留具体的对象和必要要求。只有找不到有依据的后续时才返回 null。
    只返回一个 JSON 对象，suggestion 是一条不换行的完整消息或 null。
    """

    private struct TranscriptEntry: Encodable {
        let role: AgentRole
        let text: String
    }

    private struct Result: Decodable {
        let suggestion: String?
    }

    static func generate(
        from messages: [AgentMessage],
        model: String,
        adapter: NativeLLMAdapter,
        contextWindow: Int?,
        reasoningEffort: String?
    ) async -> String? {
        guard !Task.isCancelled,
              let transcript = transcript(from: messages, contextWindow: contextWindow) else { return nil }
        var request = NativeLLMRequest(
            model: model,
            messages: [
                NativeModelMessage(role: .system, content: instructions),
                NativeModelMessage(role: .user, content: transcript),
            ],
            reasoningEffort: reasoningEffort
        )
        request.purpose = .composerPrediction
        do {
            var response = ""
            for try await chunk in adapter.stream(request) {
                try Task.checkCancellation()
                switch chunk {
                case let .textDelta(_, delta): response += delta
                case let .finish(reason, _) where reason != .stop: return nil
                case .toolCallDelta: return nil
                default: break
                }
            }
            try Task.checkCancellation()
            let result = try JSONDecoder().decode(Result.self, from: Data(response.utf8))
            guard let suggestion = result.suggestion?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !suggestion.isEmpty, !suggestion.contains(where: \.isNewline) else { return nil }
            return suggestion
        } catch {
            return nil
        }
    }

    private static func transcript(from messages: [AgentMessage], contextWindow: Int?) -> String? {
        let recentBudget = NativeContextCompaction.maximumRecentTokens
        // Keep text well below the model window, with room for both sides of the latest exchange.
        let characterBudget = min(recentBudget, contextWindow.map { $0 / 2 } ?? recentBudget)
        var remaining = characterBudget
        var entries: [TranscriptEntry] = []
        for message in messages.reversed() where message.completionState == .completed && message.failureKind == nil {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let excerpt = NativeSessionTitle.excerpt(text, limit: min(remaining, characterBudget / 2))
            guard excerpt.count <= remaining else { break }
            entries.append(TranscriptEntry(role: message.role, text: excerpt))
            remaining -= excerpt.count
            if remaining == 0 { break }
        }
        guard entries.first?.role == .assistant, entries.contains(where: { $0.role == .user }),
              let data = try? JSONEncoder().encode(Array(entries.reversed())) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
