#if targetEnvironment(macCatalyst)
import UIKit
#endif
import SwiftUI
import WeiBeiCore
import os

/// Agent 账号与模型目录服务（实时模型名单、NativeAgentCredentialStore 凭据与 OAuth 登录）。
@MainActor
final class AgentAccountService: ObservableObject {
    static let shared = AgentAccountService()
    private static let logger = Logger(subsystem: WeiBeiLog.subsystem, category: "agentAccount")

    struct LocalizedMessage: Equatable, Sendable { var chinese, english: String }
    struct CredentialInfo: Equatable, Sendable {
        var providerId: String
        var type: AgentCredentialType
        var boundEndpoint: String? = nil
    }
    struct CatalogInfo: Equatable, Sendable { var credentials: [CredentialInfo] = [] }
    struct SuccessfulModelListState: Equatable, Sendable {
        var message: LocalizedMessage?
        var canRetry: Bool
    }
    struct ModelCatalog {
        var ids: [String]
        var reasoningLevels: [String: [String]]
    }
    enum ModelListFailure: Error, Equatable {
        case missingCredential, missingBaseURL, rejected, signInExpired, http(Int), offline, unreadable, superseded
        case secureConnection(AgentFailureKind), timedOut

        var serviceFailure: AgentFailureKind? {
            switch self {
            case .secureConnection(let kind): kind
            case .timedOut: .timedOut
            case .offline: .offline
            case .http(402): .insufficientQuota
            case .http(429): .rateLimited
            case .http(408), .http(504): .timedOut
            case .http(500...599): .serverError
            default: nil
            }
        }
    }

    @Published private(set) var catalog: CatalogInfo?
    @Published private(set) var isLoggingIn = false
    @Published private(set) var statusMessage: LocalizedMessage?
    @Published private(set) var lastError: LocalizedMessage?
    @Published private(set) var liveModelIDs: [String] = []
    @Published private(set) var liveReasoningLevels: [String: [String]] = [:]
    @Published private(set) var modelListFailure: ModelListFailure?
    @Published private(set) var isRefreshingModels = false
    @Published private(set) var modelListMessage: LocalizedMessage?
    @Published private(set) var modelListCanRetry = false
    @Published private(set) var loginTargetProfileID: UUID?
    @Published private(set) var authorizationCode: String?
    @Published private(set) var authorizationURL: URL?

    private var liveModelsProvider: AgentProviderID?
    private var loginTask, modelListTask: Task<Void, Never>?
    private var loginID: UUID?
    private var modelRequestGeneration = 0
    private let modelCatalogLoader: ((AgentProviderID, String) async throws -> ModelCatalog)?
    private let credentialStoreOverride: NativeAgentCredentialStore?
    private let removesCredentialStoreOnDeinit: Bool

    init(
        credentialStore: NativeAgentCredentialStore? = nil, removesCredentialStoreOnDeinit: Bool = false,
        modelCatalogLoader: ((AgentProviderID, String) async throws -> ModelCatalog)? = nil
    ) {
        (credentialStoreOverride, self.removesCredentialStoreOnDeinit, self.modelCatalogLoader) =
            (credentialStore, removesCredentialStoreOnDeinit, modelCatalogLoader)
        refreshCatalog()
    }
    deinit {
        if removesCredentialStoreOnDeinit, let store = credentialStoreOverride {
            try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent())
        }
    }

    static func connectionDraft() -> AgentAccountService {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WeiBeiConnection-\(UUID().uuidString)", isDirectory: true)
        return AgentAccountService(credentialStore: NativeAgentCredentialStore(fileURL: dir.appendingPathComponent("credentials.json")), removesCredentialStoreOnDeinit: true)
    }

    func connectionCredentialStore() throws -> NativeAgentCredentialStore {
        guard let store = credentialStoreOverride else { return try NativeAgentCredentialStore.defaultStore() }
        if removesCredentialStoreOnDeinit {
            try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return store
    }

    @discardableResult
    func commitCredential(for profile: AgentCredentialProfile, to destination: NativeAgentCredentialStore? = nil) throws -> String {
        let endpoint = try AgentProviderEndpoint(provider: profile.provider, baseURL: profile.baseURL)
        guard let record = try connectionCredentialStore().load()[endpoint.credentialProviderID] else { throw ModelListFailure.missingCredential }
        try (destination ?? NativeAgentCredentialStore.defaultStore()).upsert(record)
        if destination == nil { Self.shared.refreshCatalog() }
        return endpoint.credentialProviderID
    }

    static func connectionAPIKey(provider: AgentProviderID, baseURL: String, credentialStore: NativeAgentCredentialStore) -> String? {
        guard let endpoint = try? AgentProviderEndpoint(provider: provider, baseURL: baseURL),
              let record = (try? credentialStore.load())?[endpoint.credentialProviderID] else { return nil }
        return try? record.apiKey(for: provider, endpoint: endpoint)
    }
    func connectionAPIKey(provider: AgentProviderID, baseURL: String) -> String? {
        (try? connectionCredentialStore()).flatMap { Self.connectionAPIKey(provider: provider, baseURL: baseURL, credentialStore: $0) }
    }
    func refreshCatalog(from suppliedStore: NativeAgentCredentialStore? = nil) {
        guard let store = try? suppliedStore ?? connectionCredentialStore(), let records = try? store.load() else { return }
        catalog = CatalogInfo(credentials: records.values.map {
            CredentialInfo(providerId: $0.provider, type: $0.apiKey?.isEmpty == false ? .apiKey : .oauth, boundEndpoint: $0.boundEndpoint)
        }.sorted { $0.providerId < $1.providerId })
    }
    func models(provider: AgentProviderID) -> [String] { Self.catalogEntries(liveModelIDs, loadedFor: liveModelsProvider, provider: provider) }
    func hasLoadedModels(provider: AgentProviderID) -> Bool { liveModelsProvider == provider && !isRefreshingModels && modelListMessage == nil }
    func isConfigured(providerID: String, type: AgentCredentialType? = nil) -> Bool { credentialAvailability(providerID: providerID, type: type) == true }
    func isLinked(_ provider: AgentProviderID) -> Bool { isConfigured(providerID: provider.credentialProviderID, type: .oauth) }
    func logout(_ provider: AgentProviderID) { logoutCredential(providerID: provider.credentialProviderID) }
    func cancelLogin() {
        loginTask?.cancel()
        resetLoginState()
    }
    func refreshModels(provider: AgentProviderID, baseURL: String, authMethod: AgentAuthMethod, credentialStore: NativeAgentCredentialStore? = nil) {
        let generation = beginModelRequest(for: provider)
        liveReasoningLevels = [:]
        modelListTask = Task { [weak self] in
            _ = await self?.runModelRequest(provider: provider, baseURL: baseURL, authMethod: authMethod, generation: generation, credentialStore: credentialStore)
        }
    }
    func probeConnection(provider: AgentProviderID, baseURL: String, authMethod: AgentAuthMethod) async -> Result<Int, ModelListFailure> {
        let generation = beginModelRequest(for: provider)
        return await runModelRequest(provider: provider, baseURL: baseURL, authMethod: authMethod, generation: generation)
    }
    static func catalogEntries(_ ids: [String], loadedFor: AgentProviderID?, provider: AgentProviderID) -> [String] {
        loadedFor == provider ? ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } : []
    }
    static func successfulModelListState(_ modelIDs: [String]) -> SuccessfulModelListState {
        modelIDs.isEmpty
            ? SuccessfulModelListState(message: msg("服务返回的模型名单为空，当前选择没有改变。请刷新重试，或手动输入模型 ID。", "The service returned an empty model list. Your selection is unchanged. Refresh to try again, or enter a model ID manually."), canRetry: true)
            : SuccessfulModelListState(message: nil, canRetry: false)
    }
    func reasoningLevels(provider: AgentProviderID, model: String) -> [String] {
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return provider == .openaiCodex ? (liveModelsProvider == provider ? liveReasoningLevels[id] ?? [] : []) : AgentReasoningEffort.levels(provider: provider, model: id)
    }
    func reasoningLevelsForRequest(provider: AgentProviderID, model: String) async throws -> [String] {
        guard provider == .openaiCodex else { return AgentReasoningEffort.levels(provider: provider, model: model) }
        let record = try await NativeOpenAIOAuth.ensureFreshAccessToken()
        return try await AgentModelListService.shared.codexReasoningLevels(token: record.accessToken ?? "", accountID: record.accountID ?? "")[model] ?? []
    }
    func isAvailable(_ provider: AgentProviderID) -> Bool {
        let route = NativeProviderRouting.route(provider)
        return route.family != .unsupported && (route.auth != .oauth || provider == .openaiCodex)
    }
    func authTypes(for provider: AgentProviderID) -> [AgentCredentialType] {
        guard isAvailable(provider) else { return [] }
        return provider == .openaiCodex ? [.oauth] : (NativeProviderOAuth.supports(provider) ? [.oauth, .apiKey] : [.apiKey])
    }

    func startLogin(
        _ provider: AgentProviderID, language: WeiBeiInterfaceLanguage, targetProfileID: UUID,
        credentialStore: NativeAgentCredentialStore? = nil, onSuccess: @escaping @MainActor (AgentProviderID, UUID) -> Void
    ) {
        guard NativeProviderOAuth.supports(provider) else {
            lastError = Self.msg("该服务暂不支持订阅登录。当前连接未更改；请改用 API Key。", "Subscription sign-in is not supported for this service. The current connection is unchanged; use an API key instead.")
            return
        }
        guard !isLoggingIn else { return }
        let attempt = UUID()
        resetLoginState()
        (loginID, loginTargetProfileID, isLoggingIn, lastError) = (attempt, targetProfileID, true, nil)
        statusMessage = Self.msg("正在打开浏览器完成登录…", "Opening your browser to finish signing in…")
        loginTask = Task { [weak self] in
            guard let self else { return }
            do {
                let store = try credentialStore ?? connectionCredentialStore()
                let record = try await NativeProviderOAuth.login(
                    provider: provider, store: store, language: language, openURL: Self.openBrowserURL,
                    deviceCode: { code, url in
                        guard self.loginID == attempt else { return }
                        (self.authorizationCode, self.authorizationURL) = (code, url)
                        self.statusMessage = Self.msg("请在服务商页面确认设备码，完成授权。", "Confirm the device code on the provider page to authorize WeiBei.")
                    }
                )
                guard loginID == attempt else { return }
                resetLoginState()
                if credentialStore == nil { refreshCatalog() }
                onSuccess(provider, targetProfileID)
                if credentialStore == nil { post(.weiBeiAgentOAuthDidSucceed, userInfo: ["provider": record.provider, "profileID": targetProfileID]) }
            } catch {
                guard loginID == attempt else { return }
                resetLoginState()
                guard !(error is CancellationError) else { return }
                logFailure("agent_login_failed", providerID: provider.credentialProviderID, error: error)
                lastError = authorizationFailureMessage(error, providerID: provider.credentialProviderID)
            }
        }
    }

    @discardableResult
    func startAPIKeyLogin(_ key: String, provider: AgentProviderID, baseURL: String = "", credentialStore: NativeAgentCredentialStore? = nil) -> Bool {
        let cleaned = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLoggingIn else { return false }
        func fail(_ zh: String, _ en: String) -> Bool {
            lastError = Self.msg(zh, en)
            return false
        }
        guard let endpoint = try? AgentProviderEndpoint(provider: provider, baseURL: baseURL) else {
            return fail("密钥未保存：服务地址无效。现有凭据未更改；请检查地址后重试。", "The key was not saved because the service address is invalid. Existing credentials are unchanged; check the address and try again.")
        }
        guard !cleaned.isEmpty else {
            return fail("密钥未保存：API Key 不能为空。现有凭据未更改；请输入后重试。", "The key was not saved because the API key is empty. Existing credentials are unchanged; enter a key and try again.")
        }
        do {
            let store = try credentialStore ?? connectionCredentialStore()
            try store.upsert(NativeAgentCredentialRecord(
                provider: endpoint.credentialProviderID, apiKey: cleaned,
                accessToken: nil, refreshToken: nil, expiresAt: nil, accountID: nil, boundEndpoint: endpoint.baseURL
            ))
            lastError = nil
            refreshCatalog(from: store)
            if credentialStoreOverride == nil { post(.weiBeiAgentCredentialsDidChange, userInfo: ["provider": endpoint.credentialProviderID, "type": AgentCredentialType.apiKey.rawValue]) }
            return true
        } catch {
            logFailure("agent_api_key_save_failed", providerID: endpoint.credentialProviderID, error: error)
            lastError = availabilityMessage(
                providerID: endpoint.credentialProviderID, type: .apiKey,
                available: ("密钥保存未完成。现有凭据仍保留；请重试。", "The key was not fully saved. Existing credentials are still available; try again."),
                unavailable: ("密钥保存未完成，当前没有可用凭据。请重试。", "The key was not fully saved, and no usable credentials are available. Try again."),
                unknown: ("密钥保存未完成，当前凭据状态无法确认。请重新打开设置后重试。", "The key was not fully saved, and the current credential status could not be confirmed. Reopen Settings and try again.")
            )
            return false
        }
    }

    func logoutCredential(providerID: String) {
        do {
            try connectionCredentialStore().remove(provider: providerID)
            lastError = nil
            refreshCatalog()
            post(.weiBeiAgentCredentialsDidChange, userInfo: ["provider": providerID])
        } catch {
            refreshCatalog()
            logFailure("agent_disconnect_failed", providerID: providerID, error: error)
            lastError = availabilityMessage(
                providerID: providerID, type: nil,
                available: ("未能断开连接。当前凭据仍保留；请重试。", "Could not disconnect. The current credentials are still available; try again."),
                unavailable: ("当前连接已断开，但凭据清理未全部完成。请重试。", "The current connection is disconnected, but credential cleanup did not fully finish. Try again."),
                unknown: ("断开连接未完成，当前凭据状态无法确认。请重新打开设置后重试。", "Disconnect did not finish, and the current credential status could not be confirmed. Reopen Settings and try again.")
            )
        }
    }

    private static func msg(_ chinese: String, _ english: String) -> LocalizedMessage { LocalizedMessage(chinese: chinese, english: english) }
    private func post(_ name: Notification.Name, userInfo: [AnyHashable: Any]) { NotificationCenter.default.post(name: name, object: nil, userInfo: userInfo) }
    private static func openBrowserURL(_ url: URL) {
#if targetEnvironment(macCatalyst)
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
#else
        NSWorkspace.shared.open(url)
#endif
    }

    private func beginModelRequest(for provider: AgentProviderID) -> Int {
        modelListTask?.cancel()
        modelRequestGeneration += 1
        (isRefreshingModels, modelListFailure, modelListMessage, modelListCanRetry, liveModelIDs) = (true, nil, nil, false, [])
        if liveModelsProvider != provider { (liveModelsProvider, liveReasoningLevels) = (nil, [:]) }
        return modelRequestGeneration
    }

    private func resetLoginState() {
        (loginTask, loginID, loginTargetProfileID, authorizationCode, authorizationURL, isLoggingIn, statusMessage) = (nil, nil, nil, nil, nil, false, nil)
    }

    private func runModelRequest(
        provider: AgentProviderID, baseURL: String, authMethod: AgentAuthMethod,
        generation: Int, credentialStore suppliedStore: NativeAgentCredentialStore? = nil
    ) async -> Result<Int, ModelListFailure> {
        do {
            let loaded: ModelCatalog
            if let modelCatalogLoader {
                let raw = try await modelCatalogLoader(provider, baseURL)
                loaded = ModelCatalog(ids: Self.catalogEntries(raw.ids, loadedFor: provider, provider: provider), reasoningLevels: raw.reasoningLevels)
            } else {
                let endpoint = try? AgentProviderEndpoint(provider: provider, baseURL: baseURL)
                let resolved = endpoint.flatMap { NativeProviderRouting.resolvedBaseURL(provider: provider, endpoint: $0) } ?? NativeProviderRouting.route(provider).baseURL
                guard let store = try? suppliedStore ?? connectionCredentialStore() else { throw ModelListError.missingCredential }
                let record = (try? store.load())?[endpoint?.credentialProviderID ?? provider.credentialProviderID]
                let hasCredential = record?.apiKey?.isEmpty == false || record?.accessToken?.isEmpty == false
                guard let strategy = NativeProviderRouting.modelListStrategy(
                    provider: provider, baseURL: resolved, accessToken: record?.accessToken, accountID: record?.accountID
                ) else { throw hasCredential ? ModelListError.missingBaseURL : ModelListError.missingCredential }
                if provider == .openaiCodex {
                    let fresh = try await NativeOpenAIOAuth.ensureFreshAccessToken(in: store)
                    let token = fresh.accessToken ?? "", accountID = fresh.accountID ?? ""
                    loaded = ModelCatalog(
                        ids: try await AgentModelListService.shared.probe(strategy: .codexSubscription(token: token, accountID: accountID), apiKey: ""),
                        reasoningLevels: try await AgentModelListService.shared.codexReasoningLevels(token: token, accountID: accountID)
                    )
                } else {
                    guard let endpoint else { throw ModelListError.missingBaseURL }
                    let key = try await NativeLLMAdapterFactory.resolveCredential(provider: provider, endpoint: endpoint, authMethod: authMethod, store: store) ?? ""
                    let service = NativeProviderOAuth.supports(provider) ? AgentModelListService(session: NativeProviderOAuth.networkSession) : .shared
                    loaded = ModelCatalog(ids: try await service.probe(strategy: strategy, apiKey: key), reasoningLevels: [:])
                }
            }
            guard generation == modelRequestGeneration, !Task.isCancelled else { return .failure(.superseded) }
            let state = Self.successfulModelListState(loaded.ids)
            (isRefreshingModels, modelListFailure, liveReasoningLevels, liveModelIDs, liveModelsProvider, modelListMessage, modelListCanRetry) =
                (false, nil, loaded.reasoningLevels, loaded.ids, provider, state.message, state.canRetry)
            return .success(loaded.ids.count)
        } catch {
            guard generation == modelRequestGeneration, !Task.isCancelled else { return .failure(.superseded) }
            if modelCatalogLoader == nil {
                if liveModelsProvider != provider { liveModelIDs = [] }
                liveModelsProvider = provider
            }
            let failure = Self.modelListFailure(from: error)
            isRefreshingModels = false
            if failure != .superseded {
                (modelListFailure, modelListCanRetry) = (failure, true)
                if let kind = failure.serviceFailure {
                    modelListMessage = Self.msg(kind.title(language: .chinese) + "。" + kind.guidance(language: .chinese), kind.title(language: .english) + ". " + kind.guidance(language: .english))
                } else {
                    modelListMessage = Self.msg("模型名单获取失败，当前选择没有改变。请重试，或手动输入模型 ID。", "Could not load the model list. Your selection is unchanged. Try again, or enter a model ID manually.")
                }
            }
            return .failure(failure)
        }
    }

    private static func modelListFailure(from error: Error) -> ModelListFailure {
        switch error {
        case is CancellationError: .superseded
        case let f as NativeLLMFailure where f.code == "oauth_timeout": .signInExpired
        case let f as NativeLLMFailure where f.code == "unauthorized" || f.status == 401 || f.status == 403: .rejected
        case let f as NativeLLMFailure:
            switch f.asAgentFailureKind {
            case .certificateRejected, .secureConnectionFailed: .secureConnection(f.asAgentFailureKind)
            case .timedOut: .timedOut
            case .offline: .offline
            case .cancelled: .superseded
            case .insufficientQuota: .http(402)
            case .rateLimited: .http(429)
            default: f.status.map(ModelListFailure.http) ?? .unreadable
            }
        case let error as URLError:
            switch AgentFailureKind.classify(error) {
            case .certificateRejected: .secureConnection(.certificateRejected)
            case .secureConnectionFailed: .secureConnection(.secureConnectionFailed)
            case .timedOut: .timedOut
            case .cancelled: .superseded
            default: .offline
            }
        case ModelListError.missingCredential: .missingCredential
        case ModelListError.missingBaseURL: .missingBaseURL
        case ModelListError.http(let s, _) where s == 401 || s == 403: .rejected
        case ModelListError.http(let s, _): .http(s)
        case ModelListError.transport("cancelled"): .superseded
        case ModelListError.transport: .offline
        default: .unreadable
        }
    }

    private func credentialAvailability(providerID: String, type: AgentCredentialType? = nil) -> Bool? {
        guard let records = try? connectionCredentialStore().load() else { return nil }
        guard let record = records[providerID] else { return false }
        return switch type {
        case .apiKey: record.apiKey?.isEmpty == false
        case .oauth: record.accessToken?.isEmpty == false
        case nil: record.apiKey?.isEmpty == false || record.accessToken?.isEmpty == false
        }
    }

    private func availabilityMessage(
        providerID: String, type: AgentCredentialType?,
        available: (String, String), unavailable: (String, String), unknown: (String, String)
    ) -> LocalizedMessage {
        let pair = switch credentialAvailability(providerID: providerID, type: type) {
        case true: available
        case false: unavailable
        case nil: unknown
        }
        return Self.msg(pair.0, pair.1)
    }

    private func authorizationFailureMessage(_ error: Error, providerID: String) -> LocalizedMessage {
        let failure = error as? NativeLLMFailure
        return switch (failure?.code, failure?.status) {
        case ("oauth_timeout", _): Self.msg("授权已过期，请重新登录。原有连接未更改。", "Authorization expired. Sign in again. Your previous connection is unchanged.")
        case (_, 402), (_, 403): Self.msg("服务商未允许此账号访问模型。请检查订阅、余额或账号权限后重试；新凭据未保存。", "The provider did not permit model access. Check your plan, balance, or permissions, then retry. New credentials were not saved.")
        case (_, 429): Self.msg("服务商请求过于频繁，请稍后重试；新凭据未保存。", "The provider rate limit was reached. Try again later. New credentials were not saved.")
        default:
            availabilityMessage(
                providerID: providerID, type: .oauth,
                available: ("登录未完成。当前连接仍保留；请重试。", "Sign-in did not finish. The current connection is still available; try again."),
                unavailable: ("登录未完成，尚未建立连接。请重试。", "Sign-in did not finish and no connection was established. Try again."),
                unknown: ("登录未完成，当前连接状态无法确认。请重新打开设置后重试。", "Sign-in did not finish, and the current connection could not be confirmed. Reopen Settings and try again.")
            )
        }
    }

    private func logFailure(_ code: String, providerID: String, error: Error) {
        Self.logger.error("code=\(code, privacy: .public) provider=\(providerID, privacy: .private) underlying=\(WeiBeiLog.code(error), privacy: .public) detail=\(WeiBeiLog.truncated(error.localizedDescription), privacy: .private)")
    }
}

enum AgentCredentialType: String, Codable, Sendable { case apiKey = "api_key", oauth }

extension Notification.Name {
    static let weiBeiAgentOAuthDidSucceed = Notification.Name("weiBeiAgentOAuthDidSucceed")
    static let weiBeiAgentCredentialsDidChange = Notification.Name("weiBeiAgentCredentialsDidChange")
}
