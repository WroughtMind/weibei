import Foundation

struct NativeContextCompactionCandidate: Sendable {
    var summary: String
    var firstKeptSeq: Int
    var request: NativeLLMRequest
}

enum NativeContextCompaction {
    static let maximumSummaryTokens = 8_192, maximumRecentTokens = 20_000
    static let summarySystemPrompt = "把更早的对话压缩成一份用于继续当前会话的滚动摘要。只保留真实存在且后续仍有用的内容：正在讨论的问题、用户表现出的理解与困惑、用户给出的纠正（最新纠正优先）、已经解释或尝试过的内容及效果、尚未结束的问题，以及资料位置、名称、数字和来源。没有的内容不要写，不要虚构目标、进度、结论或下一步。输出普通文本或 Markdown，不输出 JSON。"

    static func summaryMessage(_ summary: String) -> NativeModelMessage {
        .init(role: .user, content: "此前对话的滚动摘要如下；后续原始消息和用户最新纠正优先：\n\n\(summary)")
    }

    static func prepareCandidate(request: NativeLLMRequest, projection: NativeLedgerProjection, adapter: NativeLLMAdapter, contextWindow: Int, turnContext: (userMessageSeq: Int, text: String)) async throws -> NativeContextCompactionCandidate? {
        let warningLine = contextWindow - min(16_384, contextWindow / 4)
        guard let usage = projection.latestUsage, usage.contextTokens + roughTokens(projection.recordsAfterLatestUsage) > warningLine else { return nil }
        return try await makeCandidate(request: request, projection: projection, adapter: adapter, recentBudget: recentBudget(for: contextWindow), turnContext: turnContext)
    }

    static func prepareOverflowCandidate(request: NativeLLMRequest, projection: NativeLedgerProjection, adapter: NativeLLMAdapter, contextWindow: Int?, turnContext: (userMessageSeq: Int, text: String)) async throws -> NativeContextCompactionCandidate? {
        try await makeCandidate(request: request, projection: projection, adapter: adapter, recentBudget: contextWindow.map(recentBudget(for:)) ?? maximumRecentTokens, turnContext: turnContext)
    }

    private static func recentBudget(for contextWindow: Int) -> Int { max(0, min(maximumRecentTokens, contextWindow - min(16_384, contextWindow / 4) - maximumSummaryTokens)) }

    private static func makeCandidate(request: NativeLLMRequest, projection: NativeLedgerProjection, adapter: NativeLLMAdapter, recentBudget: Int, turnContext: (userMessageSeq: Int, text: String)) async throws -> NativeContextCompactionCandidate? {
        func firstSafeCut(in cuts: [Int]) -> Int? { cuts.first { c in projection.hasNewHistory(before: c) && roughTokens(projection.records.filter { $0.firstSeq >= c }) <= recentBudget } }
        guard let firstKeptSeq = firstSafeCut(in: projection.turnCutSeqs) ?? firstSafeCut(in: projection.stepCutSeqs) else { return nil }
        let history = projection.exitingMessages(before: firstKeptSeq)
        guard !history.isEmpty else { return nil }
        var req = NativeLLMRequest(model: request.model, messages: [.init(role: .system, content: summarySystemPrompt)] + history + [.init(role: .user, content: "请依据上面的真实对话生成新的延续摘要。")], tools: [], reasoningEffort: "low", enableNativeWebSearch: false, maxTokens: maximumSummaryTokens)
        req.purpose = .compaction
        var text = "", finish: NativeFinishReason?
        for try await chunk in adapter.stream(req) {
            if case let .textDelta(_, delta) = chunk { text += delta }
            else if case let .finish(reason, _) = chunk { finish = reason }
        }
        var summary = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard finish == .stop, !summary.isEmpty else { throw NativeLLMFailure(code: "context_compaction_failed", message: "上下文摘要未正常完成") }
        if firstKeptSeq > turnContext.userMessageSeq, !turnContext.text.isEmpty { summary += "\n\n" + turnContext.text }
        var candidate = request
        candidate.messages = request.messages.filter { $0.role == .system } + (projection.environmentMessage.map { [$0] } ?? []) + [summaryMessage(summary)] + projection.keptMessages(from: firstKeptSeq)
        return .init(summary: summary, firstKeptSeq: firstKeptSeq, request: candidate)
    }

    private static func roughTokens<S: Sequence>(_ records: S) -> Int where S.Element == NativeProjectedMessage {
        let chars = records.reduce(into: 0) { total, r in
            total += r.message.content.count + (r.message.toolCallID?.count ?? 0)
            for call in r.message.toolCalls ?? [] { total += call.id.count + call.name.count + call.arguments.count }
        }
        return (chars + 3) / 4
    }
}
