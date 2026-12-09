import CoreFoundation
import Foundation

/// Account authorization for providers already supported by the native model adapters.
public enum NativeProviderOAuth {
    struct DeviceConfiguration {
        let clientID, authorizationURL, tokenURL: String
        let fields: [String: String], domains: [String]
    }
    private static let deviceConfigs: [AgentProviderID: DeviceConfiguration] = [
        .xai: .init(clientID: "b1a00492-073a-47ea-816f-4c329264a828", authorizationURL: "https://auth.x.ai/oauth2/device/code", tokenURL: "https://auth.x.ai/oauth2/token", fields: ["scope": "openid profile email offline_access grok-cli:access api:access", "referrer": "weibei"], domains: ["x.ai", "grok.com"]),
        .kimiCoding: .init(clientID: "17e5f671-d194-4dfb-9706-5516cb48c098", authorizationURL: "https://auth.kimi.com/api/oauth/device_authorization", tokenURL: "https://auth.kimi.com/api/oauth/token", fields: [:], domains: ["kimi.com"]),
    ]
    public static func supports(_ provider: AgentProviderID) -> Bool { [.openaiCodex, .xai, .kimiCoding, .openrouter].contains(provider) }
    static func deviceConfiguration(_ provider: AgentProviderID) throws -> DeviceConfiguration {
        guard let config = deviceConfigs[provider] else { throw failure("unsupported_provider") }
        return config
    }

    public static func login(provider: AgentProviderID, store: NativeAgentCredentialStore, language: WeiBeiInterfaceLanguage, openURL: @MainActor (URL) -> Void, deviceCode: @MainActor (String, URL) -> Void, session: URLSession = networkSession) async throws -> NativeAgentCredentialRecord {
        if provider == .openaiCodex { return try await NativeOpenAIOAuth.loginWithBrowser(store: store, language: language, openURL: openURL, session: session) }
        guard supports(provider) else { throw failure("unsupported_provider") }
        CallbackWaiter.releasePreviousResultPage()
        let state = NativeOpenAIOAuth.makePKCE().verifier, waiter = CallbackWaiter(expectedState: state, page: try OAuthResultPage(language: language, provider: provider), resultOnly: provider != .openrouter)
        try waiter.listen(port: 0)
        let root = "http://127.0.0.1:\(waiter.boundPort)", resultURL = URL(string: "\(root)/auth/result?state=\(state)")!
        var resultOpened = false
        do {
            return try await waiter.runLogin(store: store) {
                let record: NativeAgentCredentialRecord
                if provider == .openrouter {
                    let pkce = NativeOpenAIOAuth.makePKCE()
                    await openURL(NativeOpenAIOAuth.queryURL("https://openrouter.ai/auth", [("callback_url", "\(root)/auth/callback?state=\(state)"), ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"), ("key_label", "WeiBei")]))
                    record = try await exchangeOpenRouter(code: try await waiter.waitForCode(), verifier: pkce.verifier, session: session)
                } else {
                    record = try await authorizeDevice(provider: provider, session: session) {
                        deviceCode($0, $1)
                        openURL($1)
                    }
                    await openURL(resultURL)
                    resultOpened = true
                }
                try Task.checkCancellation()
                try await validate(record, provider: provider, session: session)
                return record
            }
        } catch {
            if provider != .openrouter && !Task.isCancelled && !resultOpened { await openURL(resultURL) }
            throw error
        }
    }

    static func authorizeDevice(provider: AgentProviderID, session: URLSession, sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }, show: @MainActor (String, URL) -> Void) async throws -> NativeAgentCredentialRecord {
        let config = try deviceConfiguration(provider)
        let device = try await request(config.authorizationURL, fields: config.fields.merging(["client_id": config.clientID]) { _, new in new }, session: session)
        let privateCode = try string(device, "device_code"), userCode = try string(device, "user_code")
        guard userCode.count <= 64 else { throw failure("invalid_response") }
        let verification = try verificationURL(try string(device, "verification_uri_complete", alternative: device["verification_uri"] as? String), domains: config.domains)
        let lifetime = try positiveNumber(device, "expires_in"), deadline = Date().addingTimeInterval(lifetime)
        var interval = device["interval"] == nil ? 5 : try positiveNumber(device, "interval")
        guard interval <= lifetime else { throw failure("invalid_response") }
        await show(userCode, verification)
        while Date() < deadline {
            try await sleep(min(interval, max(0, deadline.timeIntervalSinceNow)))
            try Task.checkCancellation()
            guard Date() < deadline else { break }
            let token = try await request(config.tokenURL, fields: ["client_id": config.clientID, "device_code": privateCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"], session: session, allowsPending: true)
            switch token["error"] as? String {
            case "authorization_pending": continue
            case "slow_down":
                interval += 5
                if token["interval"] != nil { interval = max(interval, try positiveNumber(token, "interval")) }
            case "access_denied", "authorization_denied": throw CancellationError()
            case "expired_token": throw failure("oauth_timeout")
            case nil: return try tokenRecord(token, provider: provider)
            default: throw failure("unauthorized", status: 401)
            }
        }
        throw failure("oauth_timeout")
    }

    static func exchangeOpenRouter(code: String, verifier: String, session: URLSession) async throws -> NativeAgentCredentialRecord {
        let json = try await request("https://openrouter.ai/api/v1/auth/keys", fields: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"], json: true, session: session)
        return .init(provider: AgentProviderID.openrouter.credentialProviderID, accessToken: try string(json, "key"))
    }
    static func validate(_ record: NativeAgentCredentialRecord, provider: AgentProviderID, session: URLSession) async throws {
        var req = URLRequest(url: NativeProviderRouting.route(provider).baseURL!.appendingPathComponent(provider == .openrouter ? "key" : "models"), timeoutInterval: 30)
        req.setValue("Bearer \(record.accessToken ?? "")", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req), json = try responseJSON(data, response: response)
        if provider == .openrouter { guard json["data"] is [String: Any] else { throw failure("invalid_response") } }
        else if !((json["data"] as? [[String: Any]])?.contains { ($0["id"] as? String)?.isEmpty == false } == true) { throw failure("oauth_http", status: 403) }
    }
    static func tokenRecord(_ json: [String: Any], provider: AgentProviderID, previousRefresh: String? = nil) throws -> NativeAgentCredentialRecord {
        .init(provider: provider.credentialProviderID, accessToken: try string(json, "access_token"), refreshToken: try string(json, "refresh_token", alternative: previousRefresh), expiresAt: Date().addingTimeInterval(try positiveNumber(json, "expires_in")))
    }
    public static func credential(provider: AgentProviderID, store: NativeAgentCredentialStore, session: URLSession = networkSession) async throws -> NativeAgentCredentialRecord? {
        try await refreshCoordinator.credential(provider: provider, store: store, session: session)
    }

    private static let refreshCoordinator = RefreshCoordinator()
    private actor RefreshCoordinator {
        private var pending: [String: Task<NativeAgentCredentialRecord, Error>] = [:]
        func credential(provider: AgentProviderID, store: NativeAgentCredentialStore, session: URLSession) async throws -> NativeAgentCredentialRecord? {
            guard let record = try store.load()[provider.credentialProviderID] else { return nil }
            guard record.apiKey == nil, record.accessToken != nil, provider == .xai || provider == .kimiCoding,
                  (record.expiresAt?.timeIntervalSinceNow ?? 0) <= 120 else { return record }
            let key = "\(store.fileURL.path):\(provider.rawValue)"
            if let task = pending[key] { return try await task.value }
            let task = Task {
                let config = try deviceConfiguration(provider)
                guard let token = record.refreshToken, !token.isEmpty else { throw failure("unauthorized", status: 401) }
                let json = try await request(config.tokenURL, fields: ["client_id": config.clientID, "grant_type": "refresh_token", "refresh_token": token], session: session)
                let next = try tokenRecord(json, provider: provider, previousRefresh: token)
                guard try store.load()[provider.credentialProviderID] == record else { throw CancellationError() }
                try store.upsert(next)
                return next
            }
            pending[key] = task
            defer { pending[key] = nil }
            return try await task.value
        }
    }

    static func verificationURL(_ value: String, domains: [String]) throws -> URL {
        guard let url = URL(string: value), url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil, url.port == nil || url.port == 443, domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { throw failure("invalid_response") }
        return url
    }
    static func string(_ json: [String: Any], _ key: String, alternative: String? = nil) throws -> String {
        guard let value = (json[key] as? String) ?? alternative, !value.isEmpty, value.utf8.count <= 16_384, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw failure("invalid_response") }
        return value
    }
    static func positiveNumber(_ json: [String: Any], _ key: String) throws -> Double {
        guard let value = json[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite, value.doubleValue > 0, value.doubleValue <= 31_536_000 else { throw failure("invalid_response") }
        return value.doubleValue
    }
    static func failure(_ code: String, status: Int? = nil) -> NativeLLMFailure { .init(code: code, status: status, message: "Account authorization did not complete (\(code)).") }
    static func request(_ url: String, fields: [String: String], json: Bool = false, session: URLSession, allowsPending: Bool = false) async throws -> [String: Any] {
        let body = json ? try JSONSerialization.data(withJSONObject: fields) : NativeOpenAIOAuth.formEncoded(fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        let (data, response) = try await NativeOpenAIOAuth.postData(url, contentType: json ? "application/json" : "application/x-www-form-urlencoded", timeout: 30, headers: ["Accept": "application/json", "User-Agent": "WeiBei"], body: body, session: session)
        return try responseJSON(data, response: response, allowsPending: allowsPending)
    }
    static func responseJSON(_ data: Data, response: URLResponse, allowsPending: Bool = false) throws -> [String: Any] {
        guard let http = response as? HTTPURLResponse, data.count <= 1_048_576 else { throw failure("invalid_response") }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], error = json?["error"] as? String
        if allowsPending, [200, 400].contains(http.statusCode), let error, ["authorization_pending", "slow_down", "access_denied", "authorization_denied", "expired_token"].contains(error) { return json! }
        if error == "invalid_grant" || error == "invalid_token" { throw failure("unauthorized", status: 401) }
        guard (200..<300).contains(http.statusCode), json?["error"] == nil else { throw failure(http.statusCode == 401 ? "unauthorized" : "oauth_http", status: http.statusCode) }
        guard let json else { throw failure("invalid_response") }
        return json
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    public static let networkSession = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
}
