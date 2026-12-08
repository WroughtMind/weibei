import CryptoKit
import Darwin
import Foundation

public enum AgentAuthMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case apiKey, subscription
    public var id: String { rawValue }
    public func label(language: WeiBeiInterfaceLanguage) -> String {
        self == .apiKey ? language.text("API 密钥", "API Key") : language.text("账号登录", "Account sign-in")
    }
    public func detail(language: WeiBeiInterfaceLanguage) -> String {
        self == .apiKey
            ? language.text("选择模型服务，由魏碑保存 API 密钥。", "Choose a model service. WeiBei saves its API key.")
            : language.text("通过浏览器授权模型服务账号；登录信息由魏碑保存。", "Authorize your model provider account in the browser. WeiBei saves the sign-in information.")
    }
}

public struct AgentAuthenticationStatus: Equatable, Sendable {
    private var providerIDsRequiringLogin: Set<String> = []
    public init() {}
    public func requiresLogin(for provider: AgentProviderID) -> Bool { providerIDsRequiringLogin.contains(provider.rawValue) }
    public mutating func recordFailure(_ failure: AgentFailureKind, provider: AgentProviderID, authMethod: AgentAuthMethod) {
        if failure == .unauthorized, authMethod == .subscription { providerIDsRequiringLogin.insert(provider.rawValue) }
    }
    public mutating func recordSuccess(provider: AgentProviderID, authMethod: AgentAuthMethod) {
        if authMethod == .subscription { providerIDsRequiringLogin.remove(provider.rawValue) }
    }
}

public struct AgentCredentialProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name, modelName, baseURL: String
    public var provider: AgentProviderID
    public var authMethod: AgentAuthMethod
    public var updatedAt: Date
    public init(
        id: UUID = UUID(), name: String, provider: AgentProviderID = .openai,
        authMethod: AgentAuthMethod = .apiKey, modelName: String = "",
        baseURL: String = "", updatedAt: Date = Date()
    ) {
        (self.id, self.name, self.provider, self.authMethod) = (id, name, provider, authMethod)
        (self.modelName, self.baseURL, self.updatedAt) = (modelName, baseURL, updatedAt)
    }
}

public enum AgentProviderEndpointError: LocalizedError, Equatable, Sendable {
    case missing, invalid, insecurePublicHTTP, azureCredentialRequiresReentry
    public var errorDescription: String? {
        switch self {
        case .missing: "请先填写模型服务地址。"
        case .invalid: "模型服务地址必须是有效的 HTTP 或 HTTPS 地址，且不能包含账号、查询参数或片段。"
        case .insecurePublicHTTP: "公网模型服务必须使用 HTTPS；HTTP 只允许本机或用户明确填写的局域网服务。"
        case .azureCredentialRequiresReentry: "Azure 服务地址与已保存密钥不一致。为避免把旧密钥发给新地址，请重新输入一次密钥。"
        }
    }
}

public struct AgentProviderEndpoint: Equatable, Sendable {
    public var credentialProviderID: String
    public var baseURL: String?

    public init(provider: AgentProviderID, baseURL rawBaseURL: String) throws {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider.showsBaseURLField, !trimmed.isEmpty else {
            if provider.showsBaseURLField && provider.requiresUserBaseURL { throw AgentProviderEndpointError.missing }
            (credentialProviderID, baseURL) = (provider.credentialProviderID, nil)
            return
        }
        guard trimmed.utf8.count <= 2_048, var components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(), rawScheme == "https" || rawScheme == "http",
              let rawHost = components.host?.lowercased(), !rawHost.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil else {
            throw AgentProviderEndpointError.invalid
        }
        if rawScheme == "http", !Self.isTrustedLocalHost(rawHost) { throw AgentProviderEndpointError.insecurePublicHTTP }
        (components.scheme, components.host) = (rawScheme, rawHost)
        if (rawScheme == "https" && components.port == 443) || (rawScheme == "http" && components.port == 80) { components.port = nil }
        while components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath.removeLast() }
        guard let normalized = components.string, URL(string: normalized)?.host != nil else { throw AgentProviderEndpointError.invalid }
        baseURL = normalized
        if provider == .custom || provider == .llamaCpp {
            let digest = SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
            credentialProviderID = "\(provider == .custom ? "weibei-custom" : "weibei-llama")-\(digest)"
        } else {
            credentialProviderID = provider.credentialProviderID
        }
    }

    public func matchesCredentialBinding(for provider: AgentProviderID, boundEndpoint: String?) -> Bool {
        provider != .azureOpenAI || boundEndpoint == baseURL
    }

    private static func isTrustedLocalHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || (!host.contains(".") && !host.contains(":")) { return true }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            let v = UInt32(bigEndian: ipv4.s_addr)
            return v >> 24 == 127 || v >> 24 == 10 || (v >= 0x6440_0000 && v <= 0x647F_FFFF)
                || v >> 16 == 0xA9FE || v >> 20 == 0xAC1 || v >> 16 == 0xC0A8
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            let b = withUnsafeBytes(of: &ipv6) { Array($0) }
            return (b.dropLast().allSatisfy { $0 == 0 } && b.last == 1)
                || (b[0] & 0xFE) == 0xFC || (b[0] == 0xFE && (b[1] & 0xC0) == 0x80)
        }
        return false
    }
}

public enum AgentProviderConsoleLinks {
    public struct Metadata: Sendable, Equatable {
        public var loginURLString: String?
        public var accountURLString: String? = nil
    }

    private static let loginTable: [AgentProviderID: String] = [
        .openai: "https://platform.openai.com/api-keys", .openaiCodex: "https://platform.openai.com/api-keys",
        .anthropic: "https://console.anthropic.com/settings/keys", .githubCopilot: "https://github.com/settings/copilot",
        .xai: "https://console.x.ai/", .azureOpenAI: "https://portal.azure.com/",
        .deepseek: "https://platform.deepseek.com/api_keys", .nvidia: "https://build.nvidia.com/",
        .google: "https://aistudio.google.com/apikey", .googleVertex: "https://console.cloud.google.com/vertex-ai",
        .amazonBedrock: "https://console.aws.amazon.com/bedrock", .mistral: "https://console.mistral.ai/",
        .groq: "https://console.groq.com/keys", .cerebras: "https://cloud.cerebras.ai/",
        .cloudflareAIGateway: "https://dash.cloudflare.com/", .cloudflareWorkersAI: "https://dash.cloudflare.com/",
        .openrouter: "https://openrouter.ai/keys", .vercelAIGateway: "https://vercel.com/docs/ai-gateway",
        .zai: "https://z.ai/", .zaiCodingCN: "https://z.ai/", .opencode: "https://opencode.ai/", .opencodeGo: "https://opencode.ai/",
        .huggingface: "https://huggingface.co/settings/tokens", .fireworks: "https://fireworks.ai/account/api-keys",
        .together: "https://api.together.xyz/settings/api-keys", .kimiCoding: "https://platform.moonshot.cn/",
        .moonshotai: "https://platform.moonshot.cn/", .moonshotaiCN: "https://platform.moonshot.cn/",
        .minimax: "https://www.minimaxi.com/", .minimaxCN: "https://www.minimaxi.com/",
    ]
    private static let accountTable: [AgentProviderID: String] = [
        .openai: "https://platform.openai.com/", .openaiCodex: "https://chatgpt.com/",
        .anthropic: "https://claude.ai/", .githubCopilot: "https://github.com/login", .xai: "https://x.ai/",
    ]
    public static func loginURL(for provider: AgentProviderID) -> URL? { loginTable[provider].flatMap(URL.init(string:)) }
    public static func accountURL(for provider: AgentProviderID) -> URL? { (accountTable[provider] ?? loginTable[provider]).flatMap(URL.init(string:)) }
    public static func metadata(for provider: AgentProviderID) -> Metadata { Metadata(loginURLString: loginTable[provider], accountURLString: accountTable[provider]) }
}

public enum AgentCredentialProfileStore {
    private static let profilesKey = "weibei.agentCredentialProfiles.v1", activeProfileKey = "weibei.agentCredentialActiveProfileID.v1"
    public static func loadProfiles() -> [AgentCredentialProfile] {
        UserDefaults.standard.data(forKey: profilesKey).flatMap { try? JSONDecoder().decode([AgentCredentialProfile].self, from: $0) } ?? [defaultProfile()]
    }
    public static func saveProfiles(_ profiles: [AgentCredentialProfile]) {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: profilesKey) }
    }
    public static func activeProfileID() -> UUID? {
        UserDefaults.standard.string(forKey: activeProfileKey).flatMap(UUID.init(uuidString:))
    }
    public static func setActiveProfileID(_ id: UUID?) {
        if let id { UserDefaults.standard.set(id.uuidString, forKey: activeProfileKey) }
        else { UserDefaults.standard.removeObject(forKey: activeProfileKey) }
    }
    public static func defaultProfile() -> AgentCredentialProfile {
        AgentCredentialProfile(name: "Default", provider: .openai, authMethod: .apiKey)
    }
}
