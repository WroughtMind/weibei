import Foundation

/// GitHub Copilot speaks OpenAI Chat Completions. Individual accounts hit
/// `api.individual.githubcopilot.com`; enterprise tokens may name a proxy host.
public enum NativeCopilotSession {
    public static let individualBaseURL = URL(string: "https://api.individual.githubcopilot.com")!
    public static let requestHeaders: [String: String] = [
        "User-Agent": "GitHubCopilotChat/0.35.0", "Editor-Version": "vscode/1.107.0",
        "Editor-Plugin-Version": "copilot-chat/0.35.0", "Copilot-Integration-Id": "vscode-chat", "Openai-Intent": "conversation-agent",
    ]

    public struct Resolved: Equatable, Sendable {
        public var token: String
        public var baseURL: URL
    }

    public static func resolved(githubToken: String, exchangeJSON: [String: Any]?) -> Resolved {
        let trimmed = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = exchangeJSON else { return .init(token: trimmed, baseURL: individualBaseURL) }
        let exchanged = (json["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let url = ((json["endpoints"] as? [String: Any])?["api"] as? String).flatMap(urlFromHostOrURL) ?? (json["proxy-ep"] as? String).flatMap(urlFromHostOrURL) ?? individualBaseURL
        return .init(token: exchanged.isEmpty ? trimmed : exchanged, baseURL: url)
    }

    public static func resolve(githubToken: String, session: URLSession = .shared) async -> Resolved {
        let trimmed = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return resolved(githubToken: trimmed, exchangeJSON: try? await exchange(trimmed, session: session))
    }

    public static func applyRequestHeaders(to request: inout URLRequest) { for (k, v) in requestHeaders { request.setValue(v, forHTTPHeaderField: k) } }

    private static func exchange(_ githubToken: String, session: URLSession) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://api.github.com/copilot_internal/v2/token")!)
        (req.httpMethod, req.timeoutInterval) = ("GET", 8)
        req.setValue("token \(githubToken)", forHTTPHeaderField: "Authorization")
        applyRequestHeaders(to: &req)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NativeLLMFailure(code: "unauthorized", status: (response as? HTTPURLResponse)?.statusCode, message: "copilot token exchange failed")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NativeLLMFailure(code: "invalid_response", message: "copilot token exchange was not an object") }
        return json
    }

    private static func urlFromHostOrURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (URL(string: trimmed).flatMap { $0.scheme != nil && $0.host != nil ? $0 : nil }) ?? URL(string: "https://\(trimmed)")
    }
}
