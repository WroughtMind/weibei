import Foundation

public struct AnthropicMessagesProvider: NativeLLMAdapter {
    public var family: String { "anthropic-messages" }
    public var apiKey: String
    public var session: URLSession
    public var apiURL: URL
    public var webSearchTool: Bool

    private static let stopReasons: [String: NativeFinishReason] = [
        "end_turn": .stop, "stop_sequence": .stop, "tool_use": .toolCalls,
        "max_tokens": .length, "model_context_window_exceeded": .length, "pause_turn": .paused, "refusal": .refused,
    ]

    public init(apiKey: String, apiURL: URL = URL(string: "https://api.anthropic.com/v1/messages")!, webSearchTool: Bool = false, session: URLSession = .shared) {
        (self.apiKey, self.apiURL, self.webSearchTool, self.session) = (apiKey, apiURL, webSearchTool, session)
    }

    public func stream(_ request: NativeLLMRequest) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        NativeHTTPByteStream.start(session: session, request: makeURLRequest(request), translate: Self.translate)
    }

    func makeURLRequest(_ request: NativeLLMRequest) -> URLRequest {
        NativeHTTPByteStream.makePostJSON(url: apiURL, headers: ["x-api-key": apiKey, "anthropic-version": "2023-06-01"], payload: Self.payload(for: request, webSearchTool: webSearchTool))
    }

    public static func payload(for request: NativeLLMRequest, webSearchTool: Bool = false) -> [String: Any] {
        var system: String?, messages: [[String: Any]] = []
        for msg in request.messages {
            switch msg.role {
            case .system: system = msg.content
            case .user: messages.append(["role": "user", "content": userContent(msg)])
            case .assistant:
                var content: [Any] = msg.content.isEmpty ? [] : [["type": "text", "text": msg.content]]
                content.append(contentsOf: (msg.toolCalls ?? []).map { ["type": "tool_use", "id": $0.id, "name": $0.name, "input": NativeHTTPByteStream.parseJSONArgs($0.arguments)] as [String: Any] })
                messages.append(["role": "assistant", "content": content])
            case .tool: messages.append(["role": "user", "content": [["type": "tool_result", "tool_use_id": msg.toolCallID ?? "", "content": toolResultContent(msg)]]])
            }
        }
        let cache = ["type": "ephemeral"]
        if let last = messages.indices.last {
            var content = messages[last]["content"] as? [[String: Any]] ?? ((messages[last]["content"] as? String).flatMap { $0.isEmpty ? nil : [["type": "text", "text": $0]] } ?? [])
            if let idx = content.lastIndex(where: { !["thinking", "redacted_thinking"].contains($0["type"] as? String ?? "") }) {
                content[idx]["cache_control"] = cache
                messages[last]["content"] = content
            }
        }
        var payload: [String: Any] = ["model": request.model, "max_tokens": request.maxTokens ?? 16_384, "stream": true, "messages": messages]
        if let system, !system.isEmpty { payload["system"] = [["type": "text", "text": system, "cache_control": cache]] }
        var tools: [[String: Any]] = request.tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema.object] }
        if webSearchTool, request.enableNativeWebSearch, !tools.contains(where: { $0["type"] as? String == "web_search_20250305" }) { tools.append(["type": "web_search_20250305", "name": "web_search"]) }
        if !tools.isEmpty { payload["tools"] = tools }
        if let effort = request.reasoningEffort { payload["output_config"] = ["effort": effort] }
        return payload
    }

    static func userContent(_ message: NativeModelMessage) -> Any {
        message.images.isEmpty ? message.content : NativeHTTPByteStream.contentParts(
            text: message.content, textPart: { ["type": "text", "text": $0] },
            images: message.images, imagePart: { ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.base64]] }
        )
    }

    static func toolResultContent(_ message: NativeModelMessage) -> Any { userContent(message) }

    public static func translate(_ payload: String) throws -> [NativeStreamChunk] {
        let obj = try NativeHTTPByteStream.parseSSEJSON(payload, label: "Anthropic SSE was not JSON"), index = obj["index"] as? Int ?? 0
        func parseUsage(_ u: [String: Any]) -> NativeTokenUsage {
            .init(inputTokens: u["input_tokens"] as? Int ?? 0, outputTokens: u["output_tokens"] as? Int ?? 0, cacheReadTokens: u["cache_read_input_tokens"] as? Int, cacheWriteTokens: u["cache_creation_input_tokens"] as? Int)
        }
        switch obj["type"] as? String ?? "" {
        case "message_start": return ((obj["message"] as? [String: Any])?["usage"] as? [String: Any]).map { [.usage(parseUsage($0))] } ?? []
        case "content_block_delta":
            let d = obj["delta"] as? [String: Any] ?? [:]
            switch d["type"] as? String {
            case "text_delta": return (d["text"] as? String).flatMap { $0.isEmpty ? nil : [.textDelta(index: index, text: $0)] } ?? []
            case "thinking_delta": return (d["thinking"] as? String).flatMap { $0.isEmpty ? nil : [.reasoningDelta(index: index, text: $0)] } ?? []
            case "input_json_delta": return (d["partial_json"] as? String).map { [.toolCallDelta(index: index, id: "", name: nil, argumentsDelta: $0)] } ?? []
            default: return []
            }
        case "content_block_start":
            let b = obj["content_block"] as? [String: Any] ?? [:]
            switch b["type"] as? String {
            case "tool_use": return [.toolCallDelta(index: index, id: b["id"] as? String ?? "", name: b["name"] as? String, argumentsDelta: "")]
            case "server_tool_use" where b["name"] as? String == "web_search":
                return (b["id"] as? String).map { [.blockStart(index: index, blockType: .serverTool), .serverToolActivity(.init(id: $0, name: "$web_search", state: .running, detail: (b["input"] as? [String: Any])?["query"] as? String))] } ?? []
            case "web_search_tool_result":
                let results = b["content"] as? [[String: Any]], failed = (b["content"] as? [String: Any])?["type"] as? String == "web_search_tool_result_error"
                let act = (b["tool_use_id"] as? String).map { [NativeStreamChunk.serverToolActivity(.init(id: $0, name: "$web_search", state: failed ? .failed : .completed, sourceURLs: results?.compactMap { $0["url"] as? String }))] } ?? []
                return act + (results ?? []).compactMap { ($0["url"] as? String).map(NativeStreamChunk.webSearchSource(url:)) }
            default: return []
            }
        case "message_delta":
            var chunks = (obj["usage"] as? [String: Any]).map { [NativeStreamChunk.usage(parseUsage($0))] } ?? []
            if let stop = (obj["delta"] as? [String: Any])?["stop_reason"] as? String { chunks.append(.finish(reason: stopReasons[stop] ?? .error, replayState: replayState(from: obj))) }
            return chunks
        case "error":
            try NativeHTTPByteStream.throwIfError(obj["error"] as? [String: Any] ?? [:], fallback: "Anthropic error")
            return []
        default: return []
        }
    }

    static func replayState(from object: [String: Any]) -> Data? {
        let sig = (object["delta"] as? [String: Any])?["signature"] as? String ?? (object["content_block"] as? [String: Any])?["signature"] as? String
        return sig.flatMap { try? JSONSerialization.data(withJSONObject: [["type": "thinking", "signature": $0]]) }
    }
}
