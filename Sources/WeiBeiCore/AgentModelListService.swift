import Foundation

public enum ModelListStrategy: Equatable, Sendable {
    case openAICompatible(base: String), anthropic, gemini, openRouterPublic, githubCopilot
    case azureOpenAI(base: String), googlePublisherModels(base: String)
    case codexSubscription(token: String, accountID: String)
}

public enum ModelListError: Error, Equatable, Sendable {
    case missingCredential, missingBaseURL
    case http(status: Int, message: String)
    case transport(String), decoding(String)
    public var localizedDescription: String {
        switch self {
        case .missingCredential: "Missing API key for model listing."
        case .missingBaseURL: "Missing base URL for model listing."
        case let .http(status, message): "HTTP \(status): \(message)"
        case let .transport(message): "Network error: \(message)"
        case let .decoding(message): "Decoding error: \(message)"
        }
    }
}

public actor AgentModelListService {
    public static let shared = AgentModelListService()
    struct CodexModel: Sendable {
        var id: String
        var contextWindow: Int?
        var reasoningLevels: [String]
    }

    private var codexCatalogs: [String: (Date, [CodexModel])] = [:]
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func fetchModels(strategy: ModelListStrategy, apiKey: String) async throws -> [String] {
        func requireKey() throws -> String {
            guard !apiKey.isEmpty else { throw ModelListError.missingCredential }
            return apiKey
        }
        let request: URLRequest
        var (dataKey, stripPrefix, isPublisher): (String, String?, Bool) = ("data", nil, false)
        switch strategy {
        case let .codexSubscription(token, accountID): return try await fetchCodexCatalog(token: token, accountID: accountID).map(\.id)
        case .openRouterPublic: request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/models")!)
        case let .googlePublisherModels(base):
            let root = Self.stripSlash(try Self.trimmedBase(base)), key = try requireKey()
            guard let url = URL(string: root + "/models?pageSize=200") else { throw ModelListError.missingBaseURL }
            (request, isPublisher) = (Self.makeRequest(url: url, headers: ["x-goog-api-key": key]), true)
        case let .openAICompatible(base):
            let key = try requireKey()
            request = Self.makeRequest(url: try Self.resolvedModelsURL(base: try Self.trimmedBase(base)), bearer: key)
        case .anthropic: request = Self.makeRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=100")!, headers: ["x-api-key": try requireKey(), "anthropic-version": "2023-06-01"])
        case .gemini:
            let escaped = try requireKey().addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey
            (request, dataKey, stripPrefix) = (URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200&key=\(escaped)")!), "models", "models/")
        case let .azureOpenAI(base):
            let key = try requireKey(), trimmed = try Self.trimmedBase(base)
            var c = URLComponents(string: trimmed.hasSuffix("/") ? trimmed : trimmed + "/")
            c?.path += "openai/models"
            let existing = c?.queryItems ?? []
            c?.queryItems = existing + [.init(name: "api-version", value: "2024-10-21")]
            guard let url = c?.url else { throw ModelListError.missingBaseURL }
            request = Self.makeRequest(url: url, headers: ["api-key": key])
        case .githubCopilot:
            let copilot = await NativeCopilotSession.resolve(githubToken: try requireKey())
            var req = Self.makeRequest(url: copilot.baseURL.appendingPathComponent("models"), bearer: copilot.token)
            NativeCopilotSession.applyRequestHeaders(to: &req)
            request = req
        }
        let data = try await perform(request: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (isPublisher ? (object["publisherModels"] ?? object["models"]) : object[dataKey]) as? [Any] else {
            throw ModelListError.decoding(isPublisher ? "missing models array" : "missing data array")
        }
        return isPublisher ? Self.publisherModelIDs(raw) : Self.coerceModelIDs(raw, stripPrefix: stripPrefix)
    }

    public func probe(strategy: ModelListStrategy, apiKey: String) async throws -> [String] {
        if case .openRouterPublic = strategy {
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelListError.missingCredential }
            _ = try await perform(request: Self.makeRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!, bearer: apiKey))
        }
        if case let .codexSubscription(token, accountID) = strategy { return try await fetchCodexCatalog(token: token, accountID: accountID, forceRefresh: true).map(\.id) }
        return try await fetchModels(strategy: strategy, apiKey: apiKey)
    }
    public func codexReasoningLevels(token: String, accountID: String) async throws -> [String: [String]] { try await fetchCodexCatalog(token: token, accountID: accountID).reduce(into: [:]) { $0[$1.id] = $1.reasoningLevels } }
    public func codexContextWindow(model: String, token: String, accountID: String) async throws -> Int? { try await fetchCodexCatalog(token: token, accountID: accountID).first { $0.id == model }?.contextWindow }

    private func fetchCodexCatalog(token: String, accountID: String, forceRefresh: Bool = false) async throws -> [CodexModel] {
        let (t, a) = (token.trimmingCharacters(in: .whitespacesAndNewlines), accountID.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !t.isEmpty else { throw ModelListError.missingCredential }
        let cacheKey = a.isEmpty ? t : a
        if !forceRefresh, let cached = codexCatalogs[cacheKey], Date().timeIntervalSince(cached.0) < 300 { return cached.1 }
        let headers = a.isEmpty ? ["originator": "weibei"] : ["originator": "weibei", "ChatGPT-Account-ID": a]
        let data = try await perform(request: Self.makeRequest(url: URL(string: "https://chatgpt.com/backend-api/codex/models?client_version=1.0.0")!, timeout: 10, bearer: t, headers: headers))
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let raw = obj["models"] as? [Any] else { throw ModelListError.decoding("missing models array") }
        let (catalog, now) = (Self.codexModels(raw), Date())
        codexCatalogs = codexCatalogs.filter { now.timeIntervalSince($0.value.0) < 300 }
        codexCatalogs[cacheKey] = (now, catalog)
        return catalog
    }

    static func codexModels(_ models: [Any]) -> [CodexModel] {
        models.compactMap { entry in
            guard let d = entry as? [String: Any], let slug = d["slug"] as? String,
                  let sup = d["supported_in_api"] as? NSNumber, CFGetTypeID(sup) == CFBooleanGetTypeID(), sup.boolValue,
                  (d["visibility"] as? String) == "list" else { return nil }
            let rawPct = d["effective_context_window_percent"], win = effectiveContextWindow(window: strictInt(d["context_window"]), hasPercent: rawPct != nil && !(rawPct is NSNull), percent: strictInt(rawPct))
            var seen = Set<String>()
            let levels = (d["supported_reasoning_levels"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["effort"] as? String }.filter { !$0.isEmpty && seen.insert($0).inserted }
            return CodexModel(id: slug, contextWindow: win, reasoningLevels: levels)
        }
    }
    private static func strictInt(_ raw: Any?) -> Int? {
        guard let raw, !(raw is Bool) else { return nil }
        guard let n = raw as? NSNumber else { return raw as? Int }
        let c = n.objCType.pointee
        return CFGetTypeID(n) != CFBooleanGetTypeID() && c != CChar(UnicodeScalar("f").value) && c != CChar(UnicodeScalar("d").value) ? n.intValue : nil
    }
    private static func effectiveContextWindow(window: Int?, hasPercent: Bool, percent: Int?) -> Int? {
        guard let window, window > 0, let pct = hasPercent ? percent : 100, (1...100).contains(pct) else { return nil }
        let value = window / 100 * pct + window % 100 * pct / 100
        return value > 0 ? value : nil
    }
    private func perform(request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw ModelListError.http(status: http.statusCode, message: String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)") }
            return data
        } catch let error as ModelListError { throw error }
        catch is CancellationError { throw ModelListError.transport("cancelled") }
        catch let error as URLError where error.code == .cancelled { throw ModelListError.transport("cancelled") }
        catch let error as URLError { throw error }
        catch { throw ModelListError.transport(error.localizedDescription) }
    }
    private static func stripSlash(_ s: String) -> String { s.hasSuffix("/") ? String(s.dropLast()) : s }
    private static func trimmedBase(_ base: String) throws -> String {
        let t = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw ModelListError.missingBaseURL }
        return t
    }
    private static func makeRequest(url: URL, timeout: TimeInterval = 8, bearer: String? = nil, headers: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: url)
        (r.httpMethod, r.timeoutInterval) = ("GET", timeout)
        if let bearer {
            r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }
    static func coerceModelIDs(_ raw: Any?, stripPrefix: String?) -> [String] {
        let ids = (raw as? [String]) ?? (raw as? [Any])?.compactMap { ($0 as? [String: Any])?["id"] as? String } ?? []
        return stripPrefix.map { p in ids.map { $0.hasPrefix(p) ? String($0.dropFirst(p.count)) : $0 } } ?? ids
    }
    static func publisherModelIDs(_ raw: Any?) -> [String] {
        ((raw as? [String]) ?? (raw as? [Any])?.compactMap { ($0 as? [String: Any]).flatMap { ($0["id"] as? String) ?? ($0["name"] as? String) } } ?? []).compactMap { id in
            let t = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : (t.lastIndex(of: "/").map { String(t[t.index(after: $0)...]) } ?? t)
        }
    }
    public static func resolvedModelsURL(base: String) throws -> URL {
        let trimmed = stripSlash(base.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = URL(string: trimmed + ((trimmed.hasSuffix("/v1") || trimmed.hasSuffix("/v4")) ? "/models" : "/v1/models")) else { throw ModelListError.missingBaseURL }
        return url
    }
}
