import CoreFoundation
import Foundation

public struct OpenAIResponsesProvider: NativeLLMAdapter {
    public var family: String { chatgptBackend ? "openai-codex-responses" : "openai-responses" }
    public var baseURL: URL
    public var contextWindow: Int?
    public var accessToken: String
    public var accountID: String?
    public var chatgptBackend, webSearchSupported, usesAzureAPIKey: Bool
    public var session: URLSession

    public init(baseURL: URL, accessToken: String, accountID: String? = nil, chatgptBackend: Bool = false, usesAzureAPIKey: Bool = false, webSearchSupported: Bool = true, session: URLSession = .shared, contextWindow: Int? = nil) {
        (self.baseURL, self.accessToken, self.accountID, self.chatgptBackend) = (baseURL, accessToken, accountID, chatgptBackend)
        (self.usesAzureAPIKey, self.webSearchSupported, self.session, self.contextWindow) = (usesAzureAPIKey, webSearchSupported, session, contextWindow)
    }

    public func stream(_ request: NativeLLMRequest) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        var completedItems: [Int: [String: Any]] = [:]
        return NativeHTTPByteStream.start(session: session, request: makeURLRequest(request)) { try Self.translate($0, completedItems: &completedItems) }
    }

    func makeURLRequest(_ request: NativeLLMRequest) -> URLRequest {
        var headers = usesAzureAPIKey ? ["Accept": "text/event-stream", "api-key": accessToken]
            : ["Accept": "text/event-stream", "Authorization": "Bearer \(accessToken)", "originator": NativeOpenAIOAuth.originator]
        if let accountID, !accountID.isEmpty { headers["ChatGPT-Account-ID"] = accountID }
        if chatgptBackend, let key = request.promptCacheKey { headers["session-id"] = key }
        return NativeHTTPByteStream.makePostJSON(url: baseURL.appendingPathComponent("responses"), headers: headers, payload: Self.payload(for: request, webSearchSupported: webSearchSupported))
    }

    public static func payload(for request: NativeLLMRequest, webSearchSupported: Bool = true) -> [String: Any] {
        var tools: [[String: Any]] = request.tools.map { ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.schema.object, "strict": false] }, include = ["reasoning.encrypted_content"]
        if request.enableNativeWebSearch, webSearchSupported {
            if !tools.contains(where: { $0["type"] as? String == "web_search" }) { tools.append(["type": "web_search"]) }
            include.append("web_search_call.action.sources")
        }
        let assembled = assembleInput(request.messages, purpose: request.purpose)
        var payload: [String: Any] = ["model": request.model, "stream": true, "input": assembled.input, "store": false, "include": include]
        if let instructions = assembled.instructions { payload["instructions"] = instructions }
        if !tools.isEmpty { payload["tools"] = tools }
        if let key = request.promptCacheKey { payload["prompt_cache_key"] = key }
        if let effort = request.reasoningEffort, !effort.isEmpty { payload["reasoning"] = ["effort": effort] }
        if let maxTokens = request.maxTokens { payload["max_output_tokens"] = maxTokens }
        return payload
    }

    static func assembleInput(_ messages: [NativeModelMessage], purpose: NativeModelCallPurpose = .answer) -> (instructions: String?, input: [[String: Any]]) {
        var instructions: String?, input: [[String: Any]] = []
        for msg in messages {
            switch msg.role {
            case .system: instructions = msg.content
            case .user: input.append(["role": "user", "content": userContent(msg)])
            case .assistant:
                if purpose == .answer, let r = msg.replay, ["openai-responses", "openai-codex-responses"].contains(r.family), let items = try? JSONSerialization.jsonObject(with: r.items) as? [[String: Any]], !items.isEmpty {
                    input.append(contentsOf: items)
                } else if let calls = msg.toolCalls, !calls.isEmpty {
                    if !msg.content.isEmpty { input.append(["role": "assistant", "content": msg.content]) }
                    input.append(contentsOf: calls.map { ["type": "function_call", "call_id": $0.id, "name": $0.name, "arguments": $0.arguments] })
                } else { input.append(["role": "assistant", "content": msg.content]) }
            case .tool: input.append(["type": "function_call_output", "call_id": msg.toolCallID ?? "", "output": toolOutput(msg)])
            }
        }
        return (instructions, input)
    }

    static func userContent(_ message: NativeModelMessage) -> Any {
        message.images.isEmpty ? message.content : NativeHTTPByteStream.contentParts(text: message.content, textPart: { ["type": "input_text", "text": $0] }, images: message.images, imagePart: { ["type": "input_image", "image_url": $0.dataURL] })
    }

    static func toolOutput(_ message: NativeModelMessage) -> Any { userContent(message) }

    public static func translate(_ payload: String) throws -> [NativeStreamChunk] {
        var completed: [Int: [String: Any]] = [:]
        return try translate(payload, completedItems: &completed)
    }

    static func translate(_ payload: String, completedItems: inout [Int: [String: Any]]) throws -> [NativeStreamChunk] {
        let obj = try NativeHTTPByteStream.parseSSEJSON(payload, label: "Responses SSE was not JSON")
        try NativeHTTPByteStream.throwIfError(obj["error"] as? [String: Any], fallback: "Responses error")
        let type = obj["type"] as? String ?? "", index = obj["output_index"] as? Int ?? 0
        switch type {
        case "response.output_text.delta": return (obj["delta"] as? String).flatMap { $0.isEmpty ? nil : [.textDelta(index: index, text: $0)] } ?? []
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta": return (obj["delta"] as? String).flatMap { $0.isEmpty ? nil : [.reasoningDelta(index: index, text: $0)] } ?? []
        case "response.web_search_call.in_progress", "response.web_search_call.searching", "response.web_search_call.completed":
            return (obj["item_id"] as? String).flatMap { $0.isEmpty ? nil : [.serverToolActivity(.init(id: $0, name: "$web_activity", state: type == "response.web_search_call.completed" ? .completed : .running))] } ?? []
        case "response.output_item.added":
            guard let item = obj["item"] as? [String: Any] else { return [] }
            if item["type"] as? String == "web_search_call", let id = item["id"] as? String { return [.serverToolActivity(webActivity(item, id: id))] }
            guard item["type"] as? String == "function_call" else { return [] }
            return [.toolCallDelta(index: index, id: (item["call_id"] as? String) ?? (item["id"] as? String) ?? "", name: item["name"] as? String, argumentsDelta: "")]
        case "response.output_item.done":
            guard let item = obj["item"] as? [String: Any] else { return [] }
            if let idx = obj["output_index"] as? Int, idx >= 0 { completedItems[idx] = item }
            guard item["type"] as? String == "web_search_call" else { return [] }
            let sources = (item["action"] as? [String: Any])?["sources"] as? [[String: Any]] ?? []
            return ((item["id"] as? String).map { [.serverToolActivity(webActivity(item, id: $0))] } ?? []) + sources.compactMap { ($0["url"] as? String).map(NativeStreamChunk.webSearchSource(url:)) }
        case "response.function_call_arguments.delta": return [.toolCallDelta(index: index, id: obj["call_id"] as? String ?? "", name: nil, argumentsDelta: obj["delta"] as? String ?? "")]
        case "response.completed", "response.incomplete":
            defer { completedItems.removeAll() }
            let resp = obj["response"] as? [String: Any], status = resp?["status"] as? String, finalOut = resp?["output"] as? [[String: Any]] ?? []
            let output = finalOut.isEmpty ? completedItems.keys.sorted().compactMap { completedItems[$0] } : finalOut
            let incompleteReason = (resp?["incomplete_details"] as? [String: Any])?["reason"] as? String
            let refused = output.contains { ($0["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "refusal" } }
            let reason: NativeFinishReason = (status == "incomplete" || type == "response.incomplete") ? (incompleteReason == "content_filter" ? .refused : .length)
                : refused ? .refused : output.contains { $0["type"] as? String == "function_call" } ? .toolCalls : .stop
            let replayState = (type == "response.completed" && status != "incomplete" && !output.isEmpty) ? try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]) : nil
            return (tokenUsage(resp?["usage"]).map { [.usage($0)] } ?? []) + [.finish(reason: reason, replayState: replayState)]
        case "response.failed", "error":
            let resp = obj["response"] as? [String: Any], err = (resp?["error"] as? [String: Any]) ?? (obj["error"] as? [String: Any])
            try NativeHTTPByteStream.throwIfError(err ?? ["message": obj["message"] as? String ?? type], fallback: obj["message"] as? String ?? type, usage: tokenUsage(resp?["usage"]))
            return []
        default: return []
        }
    }

    private static let webActivityNames = ["search": "$web_search", "open_page": "$web_open", "find_in_page": "$web_find"]

    private static func webActivity(_ item: [String: Any], id: String) -> AgentToolActivity {
        let action = item["action"] as? [String: Any], status = item["status"] as? String
        let page = [action?["pattern"] as? String, action?["url"] as? String].compactMap { $0 }.joined(separator: " · ")
        let detail = (action?["queries"] as? [String])?.joined(separator: " · ") ?? (action?["query"] as? String) ?? (page.isEmpty ? nil : page)
        return .init(id: id, name: (action?["type"] as? String).flatMap { webActivityNames[$0] } ?? "$web_activity", state: status == "failed" ? .failed : status == "completed" ? .completed : .running, detail: detail, sourceURLs: (action?["sources"] as? [[String: Any]])?.compactMap { $0["url"] as? String })
    }

    private static func tokenUsage(_ value: Any?) -> NativeTokenUsage? {
        func nonNeg(_ raw: Any?) -> Int? {
            guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            if CFNumberIsFloatType(n as CFNumber) { return (n.doubleValue.isFinite && n.doubleValue >= 0 && n.doubleValue.rounded() == n.doubleValue) ? Int(exactly: n.doubleValue) : nil }
            return (n.int64Value >= 0 && n.int64Value <= Int64(Int.max)) ? Int(n.int64Value) : nil
        }
        func opt(_ d: [String: Any], _ k: String) -> Int?? {
            guard let raw = d[k], !(raw is NSNull) else { return .some(nil) }
            guard let v = nonNeg(raw) else { return .none }
            return .some(.some(v))
        }
        guard let d = value as? [String: Any], let input = nonNeg(d["input_tokens"]), let output = nonNeg(d["output_tokens"]), input <= Int.max - output, let total = opt(d, "total_tokens") else { return nil }
        var cached: Int?
        if let rawDetails = d["input_tokens_details"], !(rawDetails is NSNull) {
            guard let details = rawDetails as? [String: Any], let c = opt(details, "cached_tokens") else { return nil }
            cached = c
        }
        guard (cached ?? 0) <= input else { return nil }
        return NativeTokenUsage(inputTokens: input - (cached ?? 0), outputTokens: output, cacheReadTokens: cached, totalTokens: total)
    }
}
