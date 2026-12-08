import SwiftUI
import WeiBeiCore

/// Provider 配置就绪度单一事实源（设置页与聊天区共用）。
@MainActor
enum AgentProviderReadiness {
    private static var oauth: AgentAccountService { .shared }

    static func activeCredentialProviderID(for store: WorkspaceStore) -> String { credentialProviderID(for: store.agentProviderID, store: store) }
    static func credentialProviderID(for provider: AgentProviderID, store: WorkspaceStore) -> String {
        guard provider == .custom || provider == .llamaCpp else { return provider.credentialProviderID }
        return (try? AgentProviderEndpoint(provider: provider, baseURL: store.agentBaseURL).credentialProviderID) ?? "weibei-invalid-endpoint"
    }
    static func authTypes(for provider: AgentProviderID) -> [AgentCredentialType] { oauth.authTypes(for: provider) }

    static func effectiveAuthMethod(for store: WorkspaceStore) -> AgentAuthMethod {
        let types = authTypes(for: store.agentProviderID)
        if types.contains(.oauth), types.contains(.apiKey) { return store.agentAuthMethod }
        return types.contains(.oauth) ? .subscription : .apiKey
    }

    static func hasActiveAPICredential(for store: WorkspaceStore) -> Bool {
        let isStored = oauth.isConfigured(providerID: activeCredentialProviderID(for: store), type: .apiKey)
        guard store.agentProviderID == .azureOpenAI else { return isStored }
        guard isStored, let endpoint = try? AgentProviderEndpoint(provider: .azureOpenAI, baseURL: store.agentBaseURL) else { return false }
        return oauth.catalog?.credentials.contains {
            $0.providerId == AgentProviderID.azureOpenAI.credentialProviderID && $0.type == .apiKey
                && endpoint.matchesCredentialBinding(for: .azureOpenAI, boundEndpoint: $0.boundEndpoint)
        } == true
    }

    static func isSubscriptionLinked(for store: WorkspaceStore) -> Bool {
        authTypes(for: store.agentProviderID).contains(.oauth) && effectiveAuthMethod(for: store) == .subscription && oauth.isLinked(store.agentProviderID)
    }

    static func isReadyToChat(for store: WorkspaceStore) -> Bool {
        isConfigured(for: store) && !store.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isConfigured(for store: WorkspaceStore) -> Bool {
        !store.agentCredentialProfiles.isEmpty && (effectiveAuthMethod(for: store) == .subscription ? isSubscriptionLinked(for: store) : hasActiveAPICredential(for: store))
    }

    @ViewBuilder
    fileprivate static func inlineSetup(store: WorkspaceStore, useExistingProfile: Bool, close: @escaping () -> Void) -> some View {
        AgentConnectionSetupView(
            existingProfileID: useExistingProfile ? store.activeAgentProfileID : nil, replacementProfileID: store.activeAgentProfileID,
            provider: store.agentProviderID, authMethod: store.agentAuthMethod, baseURL: store.agentBaseURL, onConnected: close, onCancel: close
        )
        .frame(maxWidth: 460, alignment: .leading)
    }
}

/// 普通聊天和浮动聊天共用的失败恢复入口。
struct AgentConnectionRecoveryView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let failureKind: AgentFailureKind?
    @State private var showsSetup = false

    static func isRelevant(_ failure: AgentFailureKind?) -> Bool { [.unauthorized, .insufficientQuota, .modelUnavailable].contains(failure) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(failureKind == .modelUnavailable ? store.ui("更换模型", "Change Model") : store.ui("重新连接", "Reconnect")) { showsSetup = true }
                .buttonStyle(WeiBeiTextActionButtonStyle())
            if showsSetup {
                AgentProviderReadiness.inlineSetup(
                    store: store,
                    useExistingProfile: failureKind == .modelUnavailable && AgentProviderReadiness.isConfigured(for: store),
                    close: { showsSetup = false }
                )
            }
        }
    }
}

/// 模型服务未配置时，在输入框旁说明原因并由用户主动进入配置。
struct AgentUnconfiguredHint: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject private var oauth = AgentAccountService.shared
    @State private var showsConnectionSetup = false

    var body: some View {
        let configured = AgentProviderReadiness.isConfigured(for: store)
        if showsConnectionSetup {
            AgentProviderReadiness.inlineSetup(store: store, useExistingProfile: configured) { showsConnectionSetup = false }
        } else if !AgentProviderReadiness.isReadyToChat(for: store) {
            let card = RoundedRectangle(cornerRadius: 8, style: .continuous)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "key.horizontal").weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                    Text(configured ? store.ui("选择模型后即可提问", "Choose a model to start chatting") : store.ui("还没有连接模型服务", "No model service connected yet"))
                        .weiBeiText(12.5, weight: .medium).foregroundStyle(WeiBeiTheme.ink)
                }
                Text(configured
                     ? store.ui("在这里选择要用的模型，写好的问题会保留。", "Choose your model here. Your question stays in place.")
                     : store.ui("在这里完成账号登录或填写 API Key，写好的问题会保留。", "Sign in or enter an API key here. Your question stays in place."))
                    .weiBeiText(11.5).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                Button(configured ? store.ui("选择模型", "Choose Model") : store.ui("连接模型服务", "Connect Model Service")) { showsConnectionSetup = true }
                    .accessibilityIdentifier("agent-connect-inline").buttonStyle(WeiBeiTextActionButtonStyle(active: true))
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(WeiBeiEtchedBackdrop(shape: card, fill: WeiBeiTheme.paperRaised.opacity(0.45), stroke: WeiBeiTheme.hairline.opacity(0.5)))
            .clipShape(card)
            .accessibilityElement(children: .contain).accessibilityIdentifier("agent-unconfigured-hint")
            .frame(maxWidth: 460, alignment: .leading).transition(.opacity)
        }
    }
}
