import Foundation

/// Stream vocabulary translated from DSH `StreamChunk`.
/// Tool-call arguments stay a raw JSON string until a complete object exists.
public enum NativeStreamChunk: Codable, Equatable, Sendable {
    case blockStart(index: Int, blockType: NativeContentBlockType)
    case textDelta(index: Int, text: String)
    case reasoningDelta(index: Int, text: String)
    case serverToolActivity(AgentToolActivity)
    case webSearchSource(url: String)
    case toolCallDelta(index: Int, id: String, name: String?, argumentsDelta: String)
    case blockEnd(index: Int, block: NativeContentBlock)
    case usage(NativeTokenUsage)
    case finish(reason: NativeFinishReason, replayState: Data?)

    public enum NativeContentBlockType: String, Codable, Sendable {
        case text, reasoning, toolCall = "tool_call", serverTool = "server_tool"
    }
}

public enum NativeContentBlock: Codable, Equatable, Sendable {
    case text(String), reasoning(String), toolCall(id: String, name: String, arguments: String)
}

public struct NativeTokenUsage: Codable, Equatable, Sendable {
    public var inputTokens, outputTokens: Int
    public var cacheReadTokens, cacheWriteTokens, totalTokens: Int?

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int? = nil, cacheWriteTokens: Int? = nil, totalTokens: Int? = nil) {
        (self.inputTokens, self.outputTokens, self.cacheReadTokens, self.cacheWriteTokens, self.totalTokens) = (inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, totalTokens)
    }
    public var contextTokens: Int { totalTokens.flatMap { $0 > 0 ? $0 : nil } ?? (inputTokens + outputTokens + (cacheReadTokens ?? 0) + (cacheWriteTokens ?? 0)) }
    public func merging(_ newer: NativeTokenUsage) -> NativeTokenUsage {
        func hi(_ a: Int?, _ b: Int?) -> Int? { a.flatMap { x in b.map { max(x, $0) } } ?? a ?? b }
        return .init(inputTokens: max(inputTokens, newer.inputTokens), outputTokens: max(outputTokens, newer.outputTokens), cacheReadTokens: hi(cacheReadTokens, newer.cacheReadTokens), cacheWriteTokens: hi(cacheWriteTokens, newer.cacheWriteTokens), totalTokens: hi(totalTokens, newer.totalTokens))
    }
}

public enum NativeFinishReason: String, Codable, Sendable { case stop, length, paused, refused, error, aborted, toolCalls = "tool_calls" }

public struct NativeLLMFailure: Error, LocalizedError, Codable, Equatable, Sendable {
    public var code, message: String
    public var status, retryAfterMs: Int?
    public var requestID: String?
    public var usage: NativeTokenUsage?
    public var errorDescription: String? { message }

    private static let overflowCodes: Set<String> = ["context_length_exceeded", "context_window_exceeded", "input_too_long", "prompt_too_long"]
    private static let overflowPhrases = ["context_length_exceeded", "context window exceeded", "maximum context length", "prompt is too long", "request exceeds the model's context"]
    private static let statusKinds: [Int: AgentFailureKind] = [400: .requestRejected, 401: .unauthorized, 403: .unauthorized, 408: .timedOut, 429: .rateLimited, 500: .serverError, 502: .serverError, 503: .serverError, 504: .timedOut]
    private static let codeKinds: [String: AgentFailureKind] = [
        "invalid_request": .requestRejected, "unauthorized": .unauthorized, "rate_limited": .rateLimited, "timeout": .timedOut,
        "offline": .offline, "cancelled": .cancelled, "aborted": .cancelled, "server_error": .serverError, "length": .truncated, "paused": .paused, "refused": .refused,
    ]

    public var isContextOverflow: Bool {
        if Self.overflowCodes.contains(code.lowercased()) { return true }
        let msg = message.lowercased()
        return Self.overflowPhrases.contains(where: { msg.contains($0) }) || (msg.contains("exceed") && (msg.contains("context length") || msg.contains("input token count")))
    }
    public init(code: String, status: Int? = nil, retryAfterMs: Int? = nil, requestID: String? = nil, usage: NativeTokenUsage? = nil, message: String) {
        (self.code, self.status, self.retryAfterMs, self.requestID, self.usage, self.message) = (code, status, retryAfterMs, requestID, usage, message)
    }
    public var asAgentFailureKind: AgentFailureKind {
        let lower = code.lowercased()
        if lower == "insufficient_quota" || status == 402 { return .insufficientQuota }
        if lower == "model_not_found" || status == 404 { return .modelUnavailable }
        return status.flatMap { Self.statusKinds[$0] } ?? Self.codeKinds[code]
            ?? AgentFailureKind.classify(NSError(domain: "WeiBei.NativeAgent", code: status ?? 0, userInfo: [NSLocalizedDescriptionKey: message]))
    }
}

public enum NativeTurnEndReason: String, Codable, Sendable { case completed, cancelled, error, rejected }

public enum NativeSessionEventType: String, Codable, Sendable {
    case environmentContext = "environment/context", turnStart = "turn/start", turnEnd = "turn/end", stepStart = "step/start", stepEnd = "step/end"
    case userMessage = "user/message", turnContext = "turn/context", turnReplacement = "turn/replacement"
    case assistantChunk = "assistant/chunk", assistantMessage = "assistant/message", toolCall = "tool/call", toolResult = "tool/result"
    case contextCompaction = "context/compaction", closer = "session/closer"
}

/// Opaque provider output for one completed model step, separate from visible text.
public struct NativeReplayRecord: Codable, Equatable, Sendable {
    public var provider, family, model: String
    public var items: Data
    public init(provider: String, family: String, model: String, items: Data) { (self.provider, self.family, self.model, self.items) = (provider, family, model, items) }
}

public struct NativeSessionEvent: Codable, Equatable, Sendable {
    public var type: NativeSessionEventType
    public var seq: Int
    public var timeMS: Int64
    public var turn, step, firstKeptSeq: Int?
    public var text, toolCallID, toolName, argumentsJSON, summary, imageMediaType, imageBase64, stateAliasScope: String?
    public var isError: Bool
    public var finishReason: NativeTurnEndReason?
    public var chunk: NativeStreamChunk?
    public var usage: NativeTokenUsage?
    public var replay: NativeReplayRecord?
    public var stateAliases: [String: String]?

    public init(
        type: NativeSessionEventType, seq: Int, timeMS: Int64, turn: Int? = nil, step: Int? = nil, text: String? = nil,
        toolCallID: String? = nil, toolName: String? = nil, argumentsJSON: String? = nil, isError: Bool = false,
        finishReason: NativeTurnEndReason? = nil, chunk: NativeStreamChunk? = nil, usage: NativeTokenUsage? = nil,
        replay: NativeReplayRecord? = nil, summary: String? = nil, firstKeptSeq: Int? = nil,
        imageMediaType: String? = nil, imageBase64: String? = nil, stateAliasScope: String? = nil, stateAliases: [String: String]? = nil
    ) {
        (self.type, self.seq, self.timeMS, self.turn, self.step, self.text) = (type, seq, timeMS, turn, step, text)
        (self.toolCallID, self.toolName, self.argumentsJSON, self.isError, self.finishReason) = (toolCallID, toolName, argumentsJSON, isError, finishReason)
        (self.chunk, self.usage, self.replay, self.summary, self.firstKeptSeq) = (chunk, usage, replay, summary, firstKeptSeq)
        (self.imageMediaType, self.imageBase64, self.stateAliasScope, self.stateAliases) = (imageMediaType, imageBase64, stateAliasScope, stateAliases)
    }

    public var imagePart: NativeImagePart? {
        guard let imageMediaType, let imageBase64, let data = Data(base64Encoded: imageBase64), !data.isEmpty else { return nil }
        return .init(mediaType: imageMediaType, data: data)
    }
}

public struct NativeImagePart: Equatable, Sendable {
    public var mediaType: String
    public var data: Data
    public init(mediaType: String, data: Data) { (self.mediaType, self.data) = (mediaType, data) }
    public var base64: String { data.base64EncodedString() }
    public var dataURL: String { "data:\(mediaType);base64,\(base64)" }
}

public struct NativeModelMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public var role: Role
    public var content: String
    public var toolCallID: String?
    public var toolCalls: [NativeToolCall]?
    public var images: [NativeImagePart]
    public var replay: NativeReplayRecord?
    public init(role: Role, content: String, toolCallID: String? = nil, toolCalls: [NativeToolCall]? = nil, images: [NativeImagePart] = [], replay: NativeReplayRecord? = nil) {
        (self.role, self.content, self.toolCallID, self.toolCalls, self.images, self.replay) = (role, content, toolCallID, toolCalls, images, replay)
    }
}

public struct NativeToolCall: Equatable, Sendable {
    public var id, name, arguments: String
    public init(id: String, name: String, arguments: String) { (self.id, self.name, self.arguments) = (id, name, arguments) }
}
