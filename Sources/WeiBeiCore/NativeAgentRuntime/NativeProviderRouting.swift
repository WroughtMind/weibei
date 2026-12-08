import Foundation

/// Native protocol families plus explicit unsupported providers.
public enum NativeProtocolFamily: String, Sendable {
    case openaiChatCompletions, openaiResponses, openaiCodexResponses, anthropicMessages, googleGenerativeAI, unsupported
}

public enum NativeProviderAuth: String, Sendable { case apiKey, oauth, userBaseURL, unsupported }

/// 各供应商服务端联网搜索的接入形态,决定请求注入与来源解析方式。
public enum NativeWebSearchSupport: String, Sendable {
    case none, responsesTool, anthropicTool, googleGrounding, zaiChatTool, xiaomiChatTool, qwenEnableSearch, openrouterPlugin, kimiBuiltin
}

public struct NativeProviderRoute: Equatable, Sendable {
    public var family: NativeProtocolFamily
    public var auth: NativeProviderAuth
    public var baseURL: URL?
    public var defaultModel, note: String
    public var webSearch: NativeWebSearchSupport

    public init(family: NativeProtocolFamily, auth: NativeProviderAuth, baseURL: URL? = nil, defaultModel: String = "", note: String = "", webSearch: NativeWebSearchSupport = .none) {
        (self.family, self.auth, self.baseURL, self.defaultModel, self.note, self.webSearch) = (family, auth, baseURL, defaultModel, note, webSearch)
    }

    public var messagesURL: URL? {
        guard family == .anthropicMessages, let baseURL else { return nil }
        return baseURL.lastPathComponent == "messages" ? baseURL : baseURL.appendingPathComponent("v1/messages")
    }
}

public enum NativeProviderRouting {
    public static func contextWindow(provider: AgentProviderID, model: String) -> Int? {
        switch (provider, model.lowercased()) {
        case (.openai, "gpt-4.1"): 1_047_576
        case (.google, "gemini-2.5-flash"), (.googleVertex, "gemini-2.5-flash"): 1_048_576
        case (.minimax, "minimax-m2.5"), (.minimaxCN, "minimax-m2.5"): 204_800
        case (.amazonBedrock, "amazon.nova-lite-v1:0"): 300_000
        default: nil
        }
    }

    public static func route(_ provider: AgentProviderID) -> NativeProviderRoute {
        switch provider {
        case .openaiCodex: return spec(.openaiCodexResponses, "https://chatgpt.com/backend-api/codex", auth: .oauth, model: "gpt-5.6-luna", search: .responsesTool, note: "ChatGPT 订阅 OAuth + Responses")
        case .anthropic: return spec(.anthropicMessages, "https://api.anthropic.com", model: "claude-sonnet-4-5", search: .anthropicTool, note: "原生 Messages 协议 + API Key")
        case .githubCopilot: return .init(family: .openaiChatCompletions, auth: .apiKey, baseURL: NativeCopilotSession.individualBaseURL, defaultModel: "gpt-4.1", note: "GitHub token 或 Copilot token，走 Chat Completions")
        case .radius: return chat("https://radius.pi.dev", note: "Radius 网关，API Key")
        case .openai: return spec(.openaiResponses, "https://api.openai.com/v1", model: "gpt-4.1", search: .responsesTool)
        case .xai: return spec(.openaiResponses, "https://api.x.ai/v1", model: "grok-4", search: .responsesTool)
        case .google: return spec(.googleGenerativeAI, "https://generativelanguage.googleapis.com/v1beta", model: "gemini-2.5-flash", search: .googleGrounding)
        case .minimax: return spec(.anthropicMessages, "https://api.minimax.io/anthropic", model: "MiniMax-M2.5", search: .anthropicTool)
        case .minimaxCN: return spec(.anthropicMessages, "https://api.minimaxi.com/anthropic", model: "MiniMax-M2.5", search: .anthropicTool)
        case .vercelAIGateway: return spec(.anthropicMessages, "https://ai-gateway.vercel.sh", model: "anthropic/claude-sonnet-4", search: .anthropicTool)
        case .deepseek: return spec(.openaiResponses, "https://api.deepseek.com", model: "deepseek-flash", note: "官方 Responses API；服务端不执行 web_search（2026-09-18 实测）")
        case .antLing: return chat("https://api.ant-ling.com/v1")
        case .nvidia: return chat("https://integrate.api.nvidia.com/v1")
        case .mistral: return chat("https://api.mistral.ai/v1", model: "mistral-large-latest", note: "原生走官方 OpenAI 兼容 /v1")
        case .groq: return chat("https://api.groq.com/openai/v1")
        case .cerebras: return chat("https://api.cerebras.ai/v1")
        case .openrouter: return chat("https://openrouter.ai/api/v1", search: .openrouterPlugin)
        case .qwenTokenPlan: return chat("https://token-plan.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1", search: .qwenEnableSearch)
        case .qwenTokenPlanCN: return chat("https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1", search: .qwenEnableSearch)
        case .zai: return chat("https://api.z.ai/api/coding/paas/v4", search: .zaiChatTool)
        case .zaiCodingCN: return chat("https://open.bigmodel.cn/api/coding/paas/v4", search: .zaiChatTool)
        case .opencode: return chat("https://opencode.ai/zen/v1")
        case .opencodeGo: return chat("https://opencode.ai/zen/go/v1")
        case .huggingface: return chat("https://router.huggingface.co/v1")
        case .fireworks: return chat("https://api.fireworks.ai/inference/v1")
        case .together: return chat("https://api.together.ai/v1")
        case .kimiCoding: return chat("https://api.kimi.com/coding/v1", search: .kimiBuiltin)
        case .moonshotai: return chat("https://api.moonshot.ai/v1", search: .kimiBuiltin)
        case .moonshotaiCN: return chat("https://api.moonshot.cn/v1", search: .kimiBuiltin)
        case .xiaomi: return chat("https://api.xiaomimimo.com/v1", search: .xiaomiChatTool)
        case .xiaomiTokenPlanCN: return chat("https://token-plan-cn.xiaomimimo.com/v1", search: .xiaomiChatTool)
        case .xiaomiTokenPlanAMS: return chat("https://token-plan-ams.xiaomimimo.com/v1", search: .xiaomiChatTool)
        case .xiaomiTokenPlanSGP: return chat("https://token-plan-sgp.xiaomimimo.com/v1", search: .xiaomiChatTool)
        case .llamaCpp, .custom: return spec(.openaiChatCompletions, nil, auth: .userBaseURL, note: "需要用户填写 Base URL")
        case .azureOpenAI: return spec(.openaiResponses, nil, auth: .userBaseURL, note: "Azure OpenAI Responses，需资源地址和 API Key")
        case .googleVertex: return spec(.googleGenerativeAI, nil, auth: .userBaseURL, model: "gemini-2.5-flash", search: .googleGrounding, note: "需填写含项目和区域的 Vertex 发布者地址")
        case .amazonBedrock: return chat("https://bedrock-runtime.us-east-1.amazonaws.com/openai/v1", model: "amazon.nova-lite-v1:0", note: "Bedrock API Key，默认 us-east-1 OpenAI 兼容端点")
        case .cloudflareAIGateway: return spec(.openaiChatCompletions, nil, auth: .userBaseURL, note: "需填写含账号和网关 ID 的地址")
        case .cloudflareWorkersAI: return spec(.openaiChatCompletions, nil, auth: .userBaseURL, note: "需填写含账号 ID 的 Workers AI 地址")
        }
    }

    public static func resolvedBaseURL(provider: AgentProviderID, endpoint: AgentProviderEndpoint) -> URL? { endpoint.baseURL.flatMap(URL.init(string:)) ?? route(provider).baseURL }

    public static func offersWebSearch(provider: AgentProviderID, model: String) -> Bool {
        let leaf = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "/").last.map(String.init) ?? ""
        guard !leaf.isEmpty else { return false }
        func has(_ terms: [String]) -> Bool { terms.contains(where: { leaf.contains($0) }) }
        switch route(provider).webSearch {
        case .none: return false
        case .responsesTool:
            if provider == .xai { return leaf.range(of: "grok-").flatMap { leaf[$0.upperBound...].first }.flatMap { Int(String($0)) }.map { $0 >= 4 } ?? false }
            guard provider == .openai || provider == .openaiCodex else { return false }
            return !has(["gpt-3", "whisper", "tts", "embedding", "dall-e", "gpt-image", "sora", "moderation", "realtime"])
                && (has(["gpt-4", "gpt-5", "gpt-6", "chatgpt"]) || ["o1", "o3", "o4"].contains(where: { leaf.hasPrefix($0) }))
        case .anthropicTool:
            if provider == .minimax || provider == .minimaxCN || has(["claude-3-5", "claude-3-7", "mythos"]) { return true }
            return ["claude-sonnet-", "claude-opus-", "claude-haiku-"].contains { p in leaf.range(of: p).flatMap { leaf[$0.upperBound...].first }.map { $0 >= "4" && $0 <= "9" } ?? false }
        case .googleGrounding: return leaf.contains("gemini") && !has(["embedding", "imagen"])
        case .openrouterPlugin: return true
        case .qwenEnableSearch: return !has(["embedding", "rerank", "tts"]) && has(["qwen3", "qwen-max", "qwen-plus", "qwen-flash", "qwq", "deepseek-v4", "glm-5"])
        case .zaiChatTool: return leaf.contains("glm")
        case .kimiBuiltin: return has(["kimi-k3", "kimi-k2.6", "kimi-k2-6"])
        case .xiaomiChatTool: return leaf.contains("mimo-v2.5")
        }
    }

    public static func azureResponsesRoot(_ resourceURL: URL) -> URL { resourceURL.path.contains("/openai") ? resourceURL : resourceURL.appendingPathComponent("openai/v1") }

    public static func modelListStrategy(provider: AgentProviderID, baseURL: URL?, accessToken: String? = nil, accountID: String? = nil) -> ModelListStrategy? {
        let base = baseURL?.absoluteString.isEmpty == false ? baseURL?.absoluteString : nil
        return switch provider {
        case .openaiCodex: accessToken.flatMap { $0.isEmpty ? nil : .codexSubscription(token: $0, accountID: accountID ?? "") }
        case .anthropic: .anthropic
        case .google: .gemini
        case .openrouter: .openRouterPublic
        case .githubCopilot: .githubCopilot
        case .azureOpenAI: base.map(ModelListStrategy.azureOpenAI(base:))
        case .googleVertex: base.map(ModelListStrategy.googlePublisherModels(base:))
        default: base.map(ModelListStrategy.openAICompatible(base:))
        }
    }
    public static var uncoveredProviders: [AgentProviderID] { AgentProviderID.allCases.filter { route($0).family == .unsupported } }
    private static func spec(_ f: NativeProtocolFamily, _ url: String?, auth: NativeProviderAuth = .apiKey, model: String = "", search: NativeWebSearchSupport = .none, note: String = "") -> NativeProviderRoute { .init(family: f, auth: auth, baseURL: url.flatMap(URL.init(string:)), defaultModel: model, note: note, webSearch: search) }
    private static func chat(_ url: String, model: String = "", search: NativeWebSearchSupport = .none, note: String = "") -> NativeProviderRoute { spec(.openaiChatCompletions, url, model: model, search: search, note: note) }
}
