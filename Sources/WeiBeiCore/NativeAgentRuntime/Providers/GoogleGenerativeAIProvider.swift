import Foundation

public struct GoogleGenerativeAIProvider: NativeLLMAdapter {
    public var family: String { "google-generative-ai" }
    public var apiKey: String
    public var session: URLSession
    public var rootURL: URL
    public var groundingSearch: Bool

    private static let refusedReasons: Set<String> = ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY", "IMAGE_PROHIBITED_CONTENT", "IMAGE_RECITATION"]

    public init(apiKey: String, rootURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!, groundingSearch: Bool = false, session: URLSession = .shared) {
        (self.apiKey, self.rootURL, self.groundingSearch, self.session) = (apiKey, rootURL, groundingSearch, session)
    }

    public func stream(_ request: NativeLLMRequest) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        NativeHTTPByteStream.start(session: session, request: makeURLRequest(request), translate: Self.translate)
    }

    func makeURLRequest(_ request: NativeLLMRequest) -> URLRequest {
        let encoded = request.model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? request.model
        let root = rootURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return NativeHTTPByteStream.makePostJSON(url: URL(string: "\(root)/models/\(encoded):streamGenerateContent?alt=sse")!, headers: ["x-goog-api-key": apiKey], payload: Self.payload(for: request, groundingSearch: groundingSearch))
    }

    public static func payload(for request: NativeLLMRequest, groundingSearch: Bool = false) -> [String: Any] {
        var contents: [[String: Any]] = [], system: String?, callNames: [String: String] = [:]
        for msg in request.messages {
            switch msg.role {
            case .system: system = msg.content
            case .user: contents.append(["role": "user", "parts": userParts(msg)])
            case .assistant:
                var parts: [[String: Any]] = msg.content.isEmpty ? [] : [["text": msg.content]]
                for call in msg.toolCalls ?? [] {
                    if !call.id.isEmpty { callNames[call.id] = call.name }
                    var fn: [String: Any] = ["name": call.name, "args": NativeHTTPByteStream.parseJSONArgs(call.arguments)]
                    if !call.id.isEmpty { fn["id"] = call.id }
                    parts.append(["functionCall": fn])
                }
                contents.append(["role": "model", "parts": parts])
            case .tool:
                let id = msg.toolCallID ?? ""
                var fnResp: [String: Any] = ["name": callNames[id] ?? (id.isEmpty ? "tool" : id), "response": ["output": msg.content]]
                if !id.isEmpty { fnResp["id"] = id }
                let parts: [[String: Any]] = [["functionResponse": fnResp]] + inlineImageParts(msg.images)
                if var last = contents.last, last["role"] as? String == "user", var prev = last["parts"] as? [[String: Any]], prev.contains(where: { $0["functionResponse"] != nil }) {
                    prev.append(contentsOf: parts)
                    last["parts"] = prev
                    contents[contents.count - 1] = last
                } else { contents.append(["role": "user", "parts": parts]) }
            }
        }
        var payload: [String: Any] = ["contents": contents], gen: [String: Any] = [:]
        if let system { payload["systemInstruction"] = ["parts": [["text": system]]] }
        var tools: [[String: Any]] = request.tools.isEmpty ? [] : [["functionDeclarations": request.tools.map { ["name": $0.name, "description": $0.description, "parameters": $0.schema.object] }]]
        if groundingSearch, request.enableNativeWebSearch { tools.append(["google_search": [:] as [String: Any]]) }
        if !tools.isEmpty { payload["tools"] = tools }
        if let max = request.maxTokens { gen["maxOutputTokens"] = max }
        if let effort = request.reasoningEffort { gen["thinkingConfig"] = ["thinkingLevel": effort] }
        if !gen.isEmpty { payload["generationConfig"] = gen }
        return payload
    }

    static func userParts(_ message: NativeModelMessage) -> [[String: Any]] {
        let parts = NativeHTTPByteStream.contentParts(text: message.content, textPart: { ["text": $0] }, images: message.images, imagePart: inlineImagePart)
        return parts.isEmpty ? [["text": ""]] : parts
    }

    static func inlineImageParts(_ images: [NativeImagePart]) -> [[String: Any]] { images.map(inlineImagePart) }
    private static func inlineImagePart(_ image: NativeImagePart) -> [String: Any] { ["inline_data": ["mime_type": image.mediaType, "data": image.base64]] }

    public static func translate(_ payload: String) throws -> [NativeStreamChunk] {
        let obj = try NativeHTTPByteStream.parseSSEJSON(payload, label: "Gemini SSE was not JSON")
        try NativeHTTPByteStream.throwIfError(obj["error"] as? [String: Any], fallback: "Gemini error")
        var chunks: [NativeStreamChunk] = []
        if let u = obj["usageMetadata"] as? [String: Any] {
            chunks.append(.usage(NativeHTTPByteStream.cachedTokenUsage(prompt: u["promptTokenCount"] as? Int, output: u["candidatesTokenCount"] as? Int, cacheRead: u["cachedContentTokenCount"] as? Int, total: u["totalTokenCount"] as? Int)))
        }
        guard let candidate = (obj["candidates"] as? [[String: Any]])?.first else {
            if let reason = (obj["promptFeedback"] as? [String: Any])?["blockReason"] as? String, reason != "BLOCK_REASON_UNSPECIFIED" { chunks.append(.finish(reason: .refused, replayState: nil)) }
            return chunks
        }
        for g in (candidate["groundingMetadata"] as? [String: Any])?["groundingChunks"] as? [[String: Any]] ?? [] {
            if let uri = (g["web"] as? [String: Any])?["uri"] as? String, !uri.isEmpty { chunks.append(.webSearchSource(url: uri)) }
        }
        let responseID = (obj["responseId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for (i, part) in ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []).enumerated() {
            if let text = part["text"] as? String, !text.isEmpty {
                chunks.append(part["thought"] as? Bool == true ? .reasoningDelta(index: i, text: text) : .textDelta(index: i, text: text))
                if part["thought"] as? Bool == true { continue }
            }
            if let call = part["functionCall"] as? [String: Any] {
                let name = call["name"] as? String ?? "", provided = (call["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let json = (try? JSONSerialization.data(withJSONObject: call["args"] ?? [:])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                let id = !provided.isEmpty ? provided : (!responseID.isEmpty ? "\(responseID)#\(i)" : "\(name)#\(i)#\(UUID().uuidString)")
                chunks.append(.toolCallDelta(index: i, id: id, name: name, argumentsDelta: json))
            }
        }
        if let finish = candidate["finishReason"] as? String, finish != "FINISH_REASON_UNSPECIFIED" {
            let hasTool = chunks.contains { if case .toolCallDelta = $0 { return true } else { return false } }
            let reason: NativeFinishReason = finish == "STOP" ? (hasTool ? .toolCalls : .stop) : finish == "MAX_TOKENS" ? .length : refusedReasons.contains(finish) ? .refused : .error
            chunks.append(.finish(reason: reason, replayState: nil))
        }
        return chunks
    }
}
