import Foundation

public enum NativeLLMAdapterFactory {
    public static func make(provider: AgentProviderID, model: String, endpoint: AgentProviderEndpoint, authMethod: AgentAuthMethod? = nil, credentialStore: NativeAgentCredentialStore? = nil) async throws -> NativeLLMAdapter {
        let route = NativeProviderRouting.route(provider), baseURL = NativeProviderRouting.resolvedBaseURL(provider: provider, endpoint: endpoint)
        func key() async throws -> String {
            guard let v = try await resolveCredential(provider: provider, endpoint: endpoint, authMethod: authMethod, store: credentialStore) else {
                throw NativeLLMFailure(code: "unauthorized", status: 401, message: route.auth == .oauth ? "\(provider.rawValue) subscription is not signed in" : "missing API key")
            }
            return v
        }
        func requireBase(_ fallback: String) throws -> URL {
            guard let baseURL else { throw NativeLLMFailure(code: "unsupported_provider", message: route.auth == .userBaseURL ? "provider \(provider.rawValue) needs a Base URL" : fallback) }
            return baseURL
        }
        switch route.family {
        case .openaiCodexResponses:
            let record = try await NativeOpenAIOAuth.ensureFreshAccessToken()
            guard let token = record.accessToken, !token.isEmpty else { throw NativeLLMFailure(code: "unauthorized", status: 401, message: "ChatGPT subscription is not signed in") }
            let codexRoot = URL(string: "https://chatgpt.com/backend-api/codex")!
            var contextWindow: Int?
            if baseURL == codexRoot {
                do { contextWindow = try await AgentModelListService.shared.codexContextWindow(model: model, token: token, accountID: record.accountID ?? "") }
                catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    WeiBeiLog.workspace.error("code=agent_model_context_unknown")
                }
            }
            return OpenAIResponsesProvider(baseURL: baseURL ?? codexRoot, accessToken: token, accountID: record.accountID, chatgptBackend: true, webSearchSupported: route.webSearch == .responsesTool, contextWindow: contextWindow)
        case .openaiResponses:
            let apiKey = try await key(), root = try requireBase("missing Responses base URL for \(provider.rawValue)")
            return OpenAIResponsesProvider(baseURL: provider == .azureOpenAI ? NativeProviderRouting.azureResponsesRoot(root) : root, accessToken: apiKey, usesAzureAPIKey: provider == .azureOpenAI, webSearchSupported: provider != .azureOpenAI && route.webSearch == .responsesTool, session: provider == .xai ? NativeProviderOAuth.networkSession : .shared)
        case .anthropicMessages:
            let url = route.messagesURL ?? baseURL?.appendingPathComponent("v1/messages") ?? URL(string: "https://api.anthropic.com/v1/messages")!
            return AnthropicMessagesProvider(apiKey: try await key(), apiURL: url, webSearchTool: route.webSearch == .anthropicTool)
        case .googleGenerativeAI:
            return GoogleGenerativeAIProvider(apiKey: try await key(), rootURL: try requireBase("missing Gemini base URL for \(provider.rawValue)"), groundingSearch: route.webSearch == .googleGrounding)
        case .openaiChatCompletions:
            var chatBase = try requireBase("provider \(provider.rawValue) is missing a chat-completions base URL"), chatKey = try await key(), extraHeaders: [String: String] = [:]
            if provider == .githubCopilot {
                let s = await NativeCopilotSession.resolve(githubToken: chatKey)
                (chatBase, chatKey, extraHeaders) = (s.baseURL, s.token, NativeCopilotSession.requestHeaders)
            }
            return OpenAIChatCompletionsProvider(
                baseURL: chatBase, apiKey: chatKey, extraHeaders: extraHeaders, webSearchStyle: ChatWebSearchStyle(from: route.webSearch),
                includesStreamUsage: provider == .amazonBedrock && model.caseInsensitiveCompare("amazon.nova-lite-v1:0") == .orderedSame && NativeProviderRouting.contextWindow(provider: provider, model: model) != nil,
                session: provider == .kimiCoding || provider == .openrouter ? NativeProviderOAuth.networkSession : .shared
            )
        case .unsupported: throw NativeLLMFailure(code: "unsupported_provider", message: route.note.isEmpty ? "provider \(provider.rawValue) is not on a native protocol family yet" : route.note)
        }
    }

    public static func resolveCredential(provider: AgentProviderID, endpoint: AgentProviderEndpoint, authMethod: AgentAuthMethod?, store: NativeAgentCredentialStore? = nil) async throws -> String? {
        let store = try store ?? NativeAgentCredentialStore.defaultStore()
        if NativeProviderOAuth.supports(provider), provider != .openaiCodex {
            if authMethod == .apiKey { return try store.load()[provider.credentialProviderID]?.apiKey }
            let record = try await NativeProviderOAuth.credential(provider: provider, store: store)
            if authMethod != .subscription, let key = record?.apiKey { return key }
            guard endpoint.baseURL == nil else { throw NativeLLMFailure(code: "unauthorized", status: 401, message: "Account sign-in requires the provider endpoint") }
            return record?.accessToken
        }
        return try store.load()[endpoint.credentialProviderID]?.apiKey(for: provider, endpoint: endpoint)
    }
}
