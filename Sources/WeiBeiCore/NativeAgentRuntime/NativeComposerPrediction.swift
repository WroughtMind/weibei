import Foundation

enum NativeComposerPrediction {
    private static let instructions = """
    This is an app-generated request for a suggested next user message. The user did not write this message.

    Your suggestion will appear in the user's empty message composer. They can accept it, edit it, or ignore it; it will not be sent automatically.

    Predict the single message this user is most likely to type next from the visible conversation. Use the whole conversation to understand their current intent and the latest exchange. Choose the action and specific object that best continue that intent, rather than a generally useful follow-up. Express its core naturally in the user's voice, keeping the requirements needed to retain its meaning. Choose the strongest grounded move even if several continuations are possible; uncertainty about exact wording or incidental details is not a reason to return null. Use null only when the conversation offers no grounded next move at all.

    Set suggestion to exactly one natural user message, one line, at most 240 characters, or null. No alternatives or explanation.
    """ + #"  Return only JSON matching this schema: {"type":"object","properties":{"suggestion":{"anyOf":[{"type":"string"},{"type":"null"}]}},"required":["suggestion"],"additionalProperties":false}."#

    private struct TranscriptEntry: Encodable {
        let role: AgentRole
        let text: String
    }
    private struct Result: Decodable { let suggestion: String? }

    static func generate(from messages: [AgentMessage], model: String, adapter: NativeLLMAdapter, contextWindow: Int?, reasoningEffort: String?) async -> String? {
        guard !Task.isCancelled, let transcript = transcript(from: messages, contextWindow: contextWindow) else { return nil }
        var req = NativeLLMRequest(model: model, messages: [.init(role: .system, content: instructions), .init(role: .user, content: transcript)], reasoningEffort: reasoningEffort)
        req.purpose = .composerPrediction
        do {
            var response = ""
            for try await chunk in adapter.stream(req) {
                try Task.checkCancellation()
                switch chunk {
                case let .textDelta(_, delta): response += delta
                case let .finish(reason, _) where reason != .stop: return nil
                case .toolCallDelta: return nil
                default: break
                }
            }
            try Task.checkCancellation()
            guard let suggestion = try JSONDecoder().decode(Result.self, from: Data(response.utf8)).suggestion?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !suggestion.isEmpty, !suggestion.contains(where: \.isNewline) else { return nil }
            return suggestion
        } catch { return nil }
    }

    private static func transcript(from messages: [AgentMessage], contextWindow: Int?) -> String? {
        let budget = min(NativeContextCompaction.maximumRecentTokens, contextWindow.map { $0 / 2 } ?? NativeContextCompaction.maximumRecentTokens)
        var remaining = budget, entries: [TranscriptEntry] = []
        for msg in messages.reversed() where msg.completionState == .completed && msg.failureKind == nil {
            let text = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let excerpt = NativeSessionTitle.excerpt(text, limit: min(remaining, budget / 2))
            guard excerpt.count <= remaining else { break }
            entries.append(.init(role: msg.role, text: excerpt))
            remaining -= excerpt.count
            if remaining == 0 { break }
        }
        guard entries.first?.role == .assistant, entries.contains(where: { $0.role == .user }), let data = try? JSONEncoder().encode(Array(entries.reversed())) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
