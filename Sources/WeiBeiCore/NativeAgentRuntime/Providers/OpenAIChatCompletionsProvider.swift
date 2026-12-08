import Foundation

public enum ChatWebSearchStyle: String, Sendable {
    case none, zai, xiaomi, qwen, openrouter, kimi
    init(from support: NativeWebSearchSupport) { self = [.zaiChatTool: .zai, .xiaomiChatTool: .xiaomi, .qwenEnableSearch: .qwen, .openrouterPlugin: .openrouter, .kimiBuiltin: .kimi][support] ?? .none }
}

public struct OpenAIChatCompletionsProvider: NativeLLMAdapter {
    public var family: String { "openai-chat-completions" }
    public var baseURL: URL
    public var apiKey: String
    public var session: URLSession
    public var extraHeaders: [String: String]
    public var webSearchStyle: ChatWebSearchStyle
    public var includesStreamUsage: Bool
    private static let finishReasons: [String: NativeFinishReason] = ["stop": .stop, "tool_calls": .toolCalls, "length": .length, "content_filter": .refused]

    public init(baseURL: URL = URL(string: "https://api.deepseek.com/v1")!, apiKey: String, extraHeaders: [String: String] = [:], webSearchStyle: ChatWebSearchStyle = .none, includesStreamUsage: Bool = false, session: URLSession = .shared) {
        (self.baseURL, self.apiKey, self.extraHeaders, self.webSearchStyle, self.includesStreamUsage, self.session) = (baseURL, apiKey, extraHeaders, webSearchStyle, includesStreamUsage, session)
    }

    public func stream(_ request: NativeLLMRequest) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        do {
            var textIndex = 0
            return NativeHTTPByteStream.start(session: session, request: try makeURLRequest(request)) { try Self.translate(payload: $0, textIndex: &textIndex) }
        } catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
    }

    func makeURLRequest(_ request: NativeLLMRequest) throws -> URLRequest {
        var headers = ["Authorization": "Bearer \(apiKey)", "Accept": "text/event-stream"], messages: [[String: Any]] = []
        for (k, v) in extraHeaders where k.caseInsensitiveCompare("Authorization") != .orderedSame { headers[k] = v }
        for msg in request.messages {
            var body: [String: Any] = ["role": msg.role.rawValue, "content": (msg.role == .tool || msg.images.isEmpty) ? msg.content : Self.imageParts(msg.images, caption: msg.content)]
            if let id = msg.toolCallID { body["tool_call_id"] = id }
            if let calls = msg.toolCalls { body["tool_calls"] = calls.map { ["id": $0.id.isEmpty ? "call_\($0.name)" : $0.id, "type": $0.name.hasPrefix("$") ? "builtin_function" : "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any] } }
            messages.append(body)
            if msg.role == .tool, !msg.images.isEmpty { messages.append(["role": "user", "content": Self.imageParts(msg.images, caption: "")]) }
        }
        var tools: [[String: Any]] = request.tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.schema.object]] }
        var payload: [String: Any] = ["model": request.model, "stream": true, "messages": messages]
        if includesStreamUsage { payload["stream_options"] = ["include_usage": true] }
        if request.enableNativeWebSearch {
            switch webSearchStyle {
            case .zai where !tools.contains(where: { $0["type"] as? String == "web_search" }): tools.append(["type": "web_search", "web_search": ["enable": true]])
            case .xiaomi where !tools.contains(where: { $0["type"] as? String == "web_search" }): tools.append(["type": "web_search"])
            case .qwen: payload["enable_search"] = true
            case .openrouter: payload["plugins"] = [["id": "web"]]
            case .kimi where !tools.contains(where: { $0["type"] as? String == "builtin_function" }): tools.append(["type": "builtin_function", "function": ["name": "$web_search"]])
            default: break
            }
        }
        if !tools.isEmpty { payload["tools"] = tools }
        if let t = request.temperature { payload["temperature"] = t }
        if let max = request.maxTokens { payload["max_tokens"] = max }
        return try NativeHTTPByteStream.postJSON(url: baseURL.appendingPathComponent("chat/completions"), headers: headers, payload: payload)
    }

    static func imageParts(_ images: [NativeImagePart], caption: String) -> [[String: Any]] {
        NativeHTTPByteStream.contentParts(text: caption, textPart: { ["type": "text", "text": $0] }, images: images, imagePart: { ["type": "image_url", "image_url": ["url": $0.dataURL]] })
    }

    public static func translate(payload: String, textIndex: inout Int) throws -> [NativeStreamChunk] {
        let obj = try NativeHTTPByteStream.parseSSEJSON(payload, label: "provider returned non-JSON SSE data")
        try NativeHTTPByteStream.throwIfError(obj["error"] as? [String: Any], fallback: "provider error")
        var chunks: [NativeStreamChunk] = []
        if let u = obj["usage"] as? [String: Any] {
            chunks.append(.usage(NativeHTTPByteStream.cachedTokenUsage(prompt: u["prompt_tokens"] as? Int, output: u["completion_tokens"] as? Int, cacheRead: (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int, total: u["total_tokens"] as? Int)))
        }
        guard let choice = (obj["choices"] as? [[String: Any]])?.first else { return chunks }
        let urls = (obj["web_search"] as? [[String: Any]] ?? []).compactMap { $0["link"] as? String }
            + ((obj["search_info"] as? [String: Any])?["search_results"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String }
            + [choice["delta"], choice["message"]].compactMap { $0 as? [String: Any] }.flatMap { $0["annotations"] as? [[String: Any]] ?? [] }
                .compactMap { ($0["url"] as? String) ?? ($0["url_citation"] as? [String: Any])?["url"] as? String }
        chunks.append(contentsOf: urls.filter { !$0.isEmpty }.map(NativeStreamChunk.webSearchSource(url:)))
        let delta = choice["delta"] as? [String: Any] ?? [:]
        if let text = delta["content"] as? String, !text.isEmpty { chunks.append(.textDelta(index: textIndex, text: text)) }
        for call in delta["tool_calls"] as? [[String: Any]] ?? [] {
            let fn = call["function"] as? [String: Any] ?? [:]
            chunks.append(.toolCallDelta(index: call["index"] as? Int ?? 0, id: call["id"] as? String ?? "", name: fn["name"] as? String, argumentsDelta: fn["arguments"] as? String ?? ""))
        }
        if let finish = choice["finish_reason"] as? String, finish != "null" { chunks.append(.finish(reason: finishReasons[finish] ?? .error, replayState: nil)) }
        return chunks
    }
}
