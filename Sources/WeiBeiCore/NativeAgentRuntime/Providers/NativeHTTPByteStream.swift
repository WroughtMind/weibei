import Foundation

enum NativeHTTPByteStream {
    static let connectionTimeout: TimeInterval = 30, idleTimeout: TimeInterval = 90
    private static let quotaTokens: Set<String> = ["insufficient_quota", "insufficient_balance", "billing_error", "payment_required", "credit_balance_too_low", "out_of_credits", "quota_exceeded", "insufficient_credits"]
    private static let quotaPhrases = ["insufficient_quota", "insufficient quota", "insufficient balance", "credit balance", "out of credits", "payment required", "quota exceeded", "exceeded your current quota", "billing_error", "余额不足", "额度不足", "额度用尽"]
    private static let rateLimitTokens: Set<String> = ["rate_limit_exceeded", "rate_limit_error", "too_many_requests", "rate_limited"], modelNotFoundTokens: Set<String> = ["model_not_found", "model_not_available", "not_found_error"]
    private static let quoteStripRegex = try! NSRegularExpression(pattern: #"[`'"]"#), webSearchRejectRegex = try! NSRegularExpression(pattern: #"(?:^(?:(?:hosted )?tool(?: type)? )?\b(?:web[_ ]search(?:_preview|_\d{8})?|google_search|enable_search)\b is not supported\b|^unsupported tool(?: type)?:? \b(?:web[_ ]search(?:_preview|_\d{8})?|google_search|enable_search)\b(?:$|[ .]))"#)

    static func start(session: URLSession, request: URLRequest, translate: @escaping (String) throws -> [NativeStreamChunk]) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = request
                    req.timeoutInterval = idleTimeout
                    let (bytes, response) = try await bytesForRequest(session: session, request: req)
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            body += line
                            if body.count > 800 { break }
                        }
                        throw httpFailure(http.statusCode, body: body)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if line.utf8.count > NativeSSEFramer.defaultMaxLineBytes { throw NativeLLMFailure(code: "sse_line_too_large", message: "SSE line exceeded the size limit") }
                        if let payload = NativeSSEFramer.extractPayload(fromLine: line) {
                            for chunk in try translate(payload) { continuation.yield(chunk) }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError { continuation.finish(throwing: NativeLLMFailure(code: "cancelled", message: "cancelled")) }
                catch let error as URLError where error.code == .timedOut { continuation.finish(throwing: NativeLLMFailure(code: "timeout", message: "stream idle timeout")) }
                catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func postJSON(url: URL, headers: [String: String], payload: [String: Any]) throws -> URLRequest { postRequest(url, headers, try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) }
    static func makePostJSON(url: URL, headers: [String: String], payload: [String: Any]) -> URLRequest { postRequest(url, headers, try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) }

    private static func postRequest(_ url: URL, _ headers: [String: String], _ body: Data?) -> URLRequest {
        var req = URLRequest(url: url)
        (req.httpMethod, req.httpBody) = ("POST", body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    static func parseSSEJSON(_ payload: String, label: String) throws -> [String: Any] {
        guard let data = payload.data(using: .utf8), let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NativeLLMFailure(code: "invalid_sse", message: label) }
        return obj
    }

    static func throwIfError(_ error: [String: Any]?, fallback: String, usage: NativeTokenUsage? = nil) throws {
        guard let error else { return }
        let body = ProviderErrorBody(dict: error, fallback: fallback)
        throw providerFailure(code: body.code, type: body.type, statusName: body.statusName, message: body.message, usage: usage)
    }

    static func parseJSONArgs(_ raw: String) -> Any { (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) ?? [:] }
    static func contentParts(text: String, textPart: (String) -> [String: Any], images: [NativeImagePart], imagePart: (NativeImagePart) -> [String: Any]) -> [[String: Any]] { (text.isEmpty ? [] : [textPart(text)]) + images.map(imagePart) }
    static func cachedTokenUsage(prompt: Int?, output: Int?, cacheRead: Int?, total: Int?) -> NativeTokenUsage { .init(inputTokens: max(0, (prompt ?? 0) - (cacheRead ?? 0)), outputTokens: output ?? 0, cacheReadTokens: cacheRead, totalTokens: total) }

    private static func bytesForRequest(session: URLSession, request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        let gate = NativeLockedFlag(), fetch = Task { try await session.bytes(for: request) }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: UInt64(connectionTimeout * 1_000_000_000))
            _ = gate.mark()
            fetch.cancel()
        }
        defer { watchdog.cancel() }
        do {
            let value = try await withTaskCancellationHandler { try await fetch.value } onCancel: { fetch.cancel() }
            try Task.checkCancellation()
            return value
        } catch {
            try Task.checkCancellation()
            throw gate.isSet ? NativeLLMFailure(code: "timeout", message: "connection timeout") : error
        }
    }

    static func httpFailure(_ status: Int, body: String) -> NativeLLMFailure { .init(code: failureCode(status: status, body: body, parsed: .parse(body)), status: status, message: "HTTP \(status) \(body)") }
    static func providerFailure(status: Int? = nil, code: String? = nil, type: String? = nil, statusName: String? = nil, message: String, usage: NativeTokenUsage? = nil) -> NativeLLMFailure {
        .init(code: failureCode(status: status, body: message, parsed: .init(code: code, type: type, statusName: statusName, message: message)), status: status, usage: usage, message: message)
    }

    static func failureCode(status: Int?, body: String, parsed: ProviderErrorBody) -> String {
        if status == 400, rejectsWebSearch(body) { return "web_search_unsupported" }
        if isInsufficientQuota(status: status, parsed: parsed) { return "insufficient_quota" }
        if status == 404 || parsed.tokens.contains(where: modelNotFoundTokens.contains) { return "model_not_found" }
        if status == 429 || parsed.tokens.contains(where: rateLimitTokens.contains) { return "rate_limited" }
        return status.map { [400: "invalid_request", 401: "unauthorized", 403: "unauthorized", 408: "timeout", 504: "timeout"][$0] ?? "server_error" } ?? parsed.code ?? parsed.type ?? "provider_error"
    }

    static func isInsufficientQuota(status: Int?, parsed: ProviderErrorBody) -> Bool {
        status == 402 || parsed.tokens.contains(where: quotaTokens.contains) || quotaPhrases.contains(where: parsed.message.lowercased().contains)
    }

    private static func rejectsWebSearch(_ body: String) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any], let msg = (obj["error"] as? [String: Any])?["message"] as? String else { return false }
        let lower = msg.lowercased(), norm = quoteStripRegex.stringByReplacingMatches(in: lower, range: NSRange(lower.startIndex..., in: lower), withTemplate: "")
        return webSearchRejectRegex.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)) != nil
    }
}

struct ProviderErrorBody: Equatable {
    var code, type, statusName: String?
    var message: String
    var tokens: [String] { [code, type, statusName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty } }

    init(code: String?, type: String?, statusName: String?, message: String) { (self.code, self.type, self.statusName, self.message) = (code, type, statusName, message) }
    init(dict err: [String: Any], fallback: String) {
        func text(_ v: Any?) -> String? { v as? String ?? (v is Bool ? nil : (v as? NSNumber)?.stringValue) }
        (code, type, statusName, message) = (text(err["code"]), text(err["type"]), text(err["status"]), text(err["message"]) ?? fallback)
    }
    static func parse(_ body: String) -> ProviderErrorBody {
        ((try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]).map { .init(dict: $0["error"] as? [String: Any] ?? $0, fallback: body) }) ?? .init(code: nil, type: nil, statusName: nil, message: body)
    }
}
