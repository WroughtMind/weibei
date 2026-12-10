import SwiftUI
import WeiBeiCore

@MainActor
struct AgentConnectionSetupView: View {
#if WEIBEI_ACCEPTANCE_CHECKS
    private(set) static var checkLastFinishState: [String: String]?
#endif
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject private var accounts = AgentAccountService.shared
    @StateObject private var modelCatalog = AgentAccountService.connectionDraft()
    @State private var selectedProvider: AgentProviderID?
    @State private var usesAccount = true
    @State private var keyDraft = ""
    @State private var endpointDraft = ""
    @State private var errorText: String?
    @State private var loginAttemptID: UUID?
    @State private var profileID: UUID?
    @State private var pendingProfile: AgentCredentialProfile?
    @State private var isFinishing = false
    @State private var originatingConnectionKey: String?
    @State private var manualModel = ""
    @State private var showsManualModel = false
    @State private var showsProviders = false
    @State private var showsModels = false
    private enum Input { case back, endpoint, key, model }
    @FocusState private var input: Input?
    let isAdding: Bool
    let replacementProfileID: UUID?
    let onConnected: () -> Void
    let onCancel: () -> Void

    init(
        isAdding: Bool = false, existingProfileID: UUID? = nil, replacementProfileID: UUID? = nil,
        provider: AgentProviderID? = nil, authMethod: AgentAuthMethod = .subscription, baseURL: String = "",
        onConnected: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        self.isAdding = isAdding
        (_profileID, _selectedProvider, _usesAccount, _endpointDraft) =
            (State(initialValue: existingProfileID), State(initialValue: provider), State(initialValue: authMethod == .subscription), State(initialValue: baseURL))
        (self.replacementProfileID, self.onConnected, self.onCancel) = (replacementProfileID ?? existingProfileID, onConnected, onCancel)
    }

    private var providers: [AgentProviderID] {
        let available = AgentProviderID.allCases.filter(accounts.isAvailable)
        return available.filter { accounts.authTypes(for: $0).contains(.oauth) } + available.filter { !accounts.authTypes(for: $0).contains(.oauth) }
    }
    private var provider: AgentProviderID? { selectedProvider ?? providers.first }
    private var authTypes: [AgentCredentialType] { provider.map(accounts.authTypes) ?? [] }
    private var subscription: Bool { authTypes.contains(.oauth) && (!authTypes.contains(.apiKey) || usesAccount) }
    private var ownsLogin: Bool { loginAttemptID != nil && accounts.loginTargetProfileID == loginAttemptID }
    private var profile: AgentCredentialProfile? { pendingProfile ?? store.agentCredentialProfiles.first { $0.id == profileID } }
    private var activeConnectionKey: String {
        store.activeAgentProfileID.uuidString + store.agentProviderID.rawValue + store.agentAuthMethod.rawValue + store.agentBaseURL
    }

    private var choosingProvider: Bool { isAdding && (selectedProvider == nil || showsProviders) }

    var body: some View {
        let card = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Group {
            if isAdding {
                VStack(alignment: .leading, spacing: 8) {
                    header
                    if choosingProvider || (profile != nil && !showsManualModel) {
                        fields
                    } else {
                        ViewThatFits(in: .vertical) {
                            fields.fixedSize(horizontal: false, vertical: true)
                            ScrollView { fields }
                        }
                    }
                }
                .padding(16).weibeiFloatingPanel(cornerRadius: 16, shadowOpacity: 0.22)
                .accessibilityAddTraits(.isModal)
            } else {
                VStack(alignment: .leading, spacing: 12) { header; fields }
                    .padding(16).background(WeiBeiTheme.paperRaised, in: card)
                    .overlay(card.strokeBorder(WeiBeiTheme.hairline.opacity(0.42)))
            }
        }
        .textFieldStyle(.roundedBorder).autocorrectionDisabled(true)
#if os(iOS)
        .textInputAutocapitalization(.never)
#endif
        .foregroundStyle(WeiBeiTheme.ink).frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if originatingConnectionKey == nil { originatingConnectionKey = activeConnectionKey }
            if let profile { refreshModels(profile) }
        }
        .onDisappear { if ownsLogin { accounts.cancelLogin() } }
        .onChange(of: activeConnectionKey) { _, _ in if !isFinishing { cancel() } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("agent-connection-setup")
    }

    private var header: some View {
        HStack(spacing: 8) {
            if isAdding, !choosingProvider, let selectedProvider {
                Button {
                    if showsManualModel { showsManualModel = false }
                    else if let profile { changeConnection(profile) }
                    else { showsProviders = true }
                } label: { Image(systemName: "chevron.left") }
                .buttonStyle(WeiBeiIconButtonStyle(size: 28)).focused($input, equals: .back).disabled(ownsLogin)
                .accessibilityLabel(store.ui("返回", "Back")).accessibilityIdentifier("connection-setup-back")
                ProviderLogo(provider: selectedProvider, dimmed: true).scaleEffect(0.64).frame(width: 23, height: 23)
                Text(selectedProvider.label(language: store.interfaceLanguage)).weiBeiText(15, weight: .semibold)
            } else {
                Text(isAdding ? store.ui("添加连接", "Add Connection") : store.ui("连接模型服务", "Connect a Model Service"))
                    .weiBeiText(15, weight: .semibold)
            }
            Spacer()
            Button(action: cancel) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(WeiBeiIconButtonStyle(size: 26)).keyboardShortcut(isAdding ? .cancelAction : nil)
                .accessibilityLabel(store.ui("关闭连接设置", "Close connection setup")).accessibilityIdentifier("connection-setup-close")
        }
    }

    @ViewBuilder private var fields: some View {
        if choosingProvider { providerList }
        else if let profile { modelChoice(profile) }
        else { credentials }
    }

    private var providerList: some View {
        WeiBeiChoiceList(choices: providers.map { item in
            let types = accounts.authTypes(for: item)
            let methods = [types.contains(.oauth) ? store.ui("账号登录", "Account sign-in") : nil,
                           types.contains(.apiKey) ? store.ui("API 密钥", "API key") : nil]
            return WeiBeiChoice(id: item.rawValue, title: item.label(language: store.interfaceLanguage),
                                detail: methods.compactMap { $0 }.joined(separator: " · "), provider: item)
        }, selected: isAdding ? selectedProvider?.rawValue : provider?.rawValue, search: store.ui("搜索服务商", "Search providers"), fitsAvailableHeight: isAdding) { id in
            showsProviders = false
            guard let item = AgentProviderID(rawValue: id), item != selectedProvider else { return }
            (selectedProvider, keyDraft, endpointDraft, errorText, loginAttemptID, usesAccount) = (item, "", "", nil, nil, true)
        }
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !isAdding {
                choiceTrigger(provider?.label(language: store.interfaceLanguage) ?? "—") { showsProviders = true }
                    .disabled(accounts.isLoggingIn).accessibilityIdentifier("connection-setup-provider")
                    .weiBeiChoicePanel(isPresented: $showsProviders, width: 312) { providerList }
            }
            if authTypes.contains(.oauth), authTypes.contains(.apiKey) {
                HStack(spacing: 2) {
                    ForEach([true, false], id: \.self) { account in
                        Button { usesAccount = account } label: {
                            Label(account ? store.ui("账号登录", "Account sign-in") : store.ui("API 密钥", "API key"), systemImage: account ? "person" : "key")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(WeiBeiTextActionButtonStyle(active: subscription == account, fontSize: 12, height: 30))
                        .accessibilityAddTraits(subscription == account ? .isSelected : [])
                    }
                }.accessibilityElement(children: .contain).accessibilityIdentifier("connection-auth-method").padding(3).background { WeiBeiToolbarGroupBackground() }.disabled(accounts.isLoggingIn)
            }
            if isAdding, provider?.showsBaseURLField == true { endpointField }
            if !subscription {
                credentialInput(store.ui("API 密钥", "API key"), focus: .key) {
                    SecureField(store.ui("粘贴密钥", "Paste API key"), text: $keyDraft)
                        .focused($input, equals: .key)
                        .accessibilityIdentifier("connection-setup-key").onSubmit(connect)
                }
            }
            if !isAdding, provider?.showsBaseURLField == true { endpointField }
            if let text = errorText ?? (loginAttemptID != nil && !accounts.isLoggingIn ? accounts.lastError.map { store.ui($0.chinese, $0.english) } : nil) {
                failureText(text)
            }
            if ownsLogin {
                if let p = accounts.statusMessage { Text(store.ui(p.chinese, p.english)).weiBeiText(11.5).foregroundStyle(WeiBeiTheme.secondaryInk) }
                if let code = accounts.authorizationCode { Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled) }
                if let url = accounts.authorizationURL { Link(store.ui("打开授权页", "Open authorization page"), destination: url) }
            }
            HStack {
                Spacer()
                if ownsLogin {
                    Button(store.ui("取消登录", "Cancel sign-in")) { accounts.cancelLogin() }.buttonStyle(WeiBeiTextActionButtonStyle())
                    ProgressView().controlSize(.small)
                } else {
                    Button(subscription ? store.ui("浏览器登录", "Sign in with browser") : store.ui("连接", "Connect"), action: connect)
                        .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary))
                        .disabled(accounts.isLoggingIn || (!subscription && keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        .accessibilityIdentifier("connection-setup-connect")
                }
            }
        }
        .onAppear { if isAdding { input = provider?.showsBaseURLField == true ? .endpoint : .back } }
    }

    private var endpointField: some View {
        let title = store.ui("服务地址", "Service URL")
        return credentialInput(title, focus: .endpoint) {
            TextField(isAdding ? "https://…" : title, text: $endpointDraft).focused($input, equals: .endpoint)
                .disabled(accounts.isLoggingIn).accessibilityLabel(title).accessibilityIdentifier("connection-setup-endpoint")
                .onSubmit { if isAdding && !subscription { input = .key } }
        }
    }

    @ViewBuilder private func credentialInput<Content: View>(_ label: String, focus: Input, @ViewBuilder field: () -> Content) -> some View {
        if isAdding {
            VStack(alignment: .leading, spacing: 5) {
                Text(label).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                field().textFieldStyle(.plain).weibeiInputSurface(active: input == focus, height: 34)
            }
        } else { field() }
    }

    private func modelChoice(_ profile: AgentCredentialProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if isAdding {
                if !showsManualModel { modelOptions(profile) }
            } else {
                Text(store.ui("选择模型后继续当前对话。", "Choose a model to continue your conversation.")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                if modelCatalog.isRefreshingModels { ProgressView(store.ui("正在获取模型…", "Loading models…")).controlSize(.small) }
                choiceTrigger(store.ui("选择模型…", "Choose a model…")) { showsModels = true }
                    .accessibilityIdentifier("connection-setup-model")
                    .weiBeiChoicePanel(isPresented: $showsModels, width: 320) { modelOptions(profile) }
                if let message = modelListMessage {
                    Text(message).weiBeiText(11.5).foregroundStyle(WeiBeiTheme.secondaryInk).accessibilityIdentifier("connection-setup-model-message")
                }
            }
            if let errorText { failureText(errorText) }
            if showsManualModel {
                HStack {
                    TextField(store.ui("模型 ID", "Model ID"), text: $manualModel)
                        .focused($input, equals: .model).onAppear { if isAdding { input = .model } }
                        .accessibilityIdentifier("connection-setup-manual-model").onSubmit { finish(profile, model: manualModel) }
                    Button(store.ui("使用", "Use")) { finish(profile, model: manualModel) }
                        .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary))
                        .disabled(manualModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("connection-setup-use-model")
                }
            }
            if !isAdding {
                HStack {
                    Spacer()
                    Button(store.ui("更改连接", "Change connection")) { changeConnection(profile) }
                        .accessibilityIdentifier("connection-setup-change")
                }
                .buttonStyle(WeiBeiTextActionButtonStyle()).weiBeiText(11.5)
            }
        }
    }

    private func modelOptions(_ profile: AgentCredentialProfile) -> some View {
        let models = modelCatalog.models(provider: profile.provider)
        return VStack(alignment: .leading, spacing: 0) {
            if models.isEmpty {
                if modelCatalog.isRefreshingModels {
                    ProgressView(store.ui("正在获取模型…", "Loading models…")).controlSize(.small).padding(12)
                } else {
                    Text(modelListMessage ?? store.ui("暂无可选模型，可手动输入模型 ID。", "No models listed. Enter a model ID to continue."))
                        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).padding(12)
                        .accessibilityIdentifier("connection-setup-model-message")
                }
            } else {
                WeiBeiChoiceList(choices: models.map { WeiBeiChoice(id: $0, title: $0) },
                                 selected: profile.modelName, search: store.ui("搜索模型", "Search models"), fitsAvailableHeight: isAdding) { model in
                    showsModels = false
                    finish(profile, model: model)
                }
            }
            Divider()
            HStack {
                Button(store.ui("手动输入模型 ID", "Enter model ID")) { showsModels = false; showsManualModel = true }
                    .accessibilityIdentifier("connection-setup-enter-model")
                Spacer()
                Button { refreshModels(profile) } label: {
                    if modelCatalog.isRefreshingModels { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }.disabled(modelCatalog.isRefreshingModels).accessibilityLabel(store.ui("刷新名单", "Refresh models"))
            }.buttonStyle(WeiBeiTextActionButtonStyle()).padding(8)
        }
    }

    private func changeConnection(_ profile: AgentCredentialProfile) {
        (selectedProvider, usesAccount, endpointDraft, profileID, pendingProfile, loginAttemptID, manualModel, showsManualModel, errorText) =
            (profile.provider, profile.authMethod == .subscription, profile.baseURL, nil, nil, nil, "", false, nil)
    }

    private var modelListMessage: String? {
        switch modelCatalog.modelListFailure {
        case .rejected, .missingCredential: store.ui("服务商未接受这组凭据，请更改连接后重试。", "The provider did not accept these credentials. Change the connection and retry.")
        case .signInExpired: store.ui("登录已失效，请更改连接并重新登录。", "Your sign-in has expired. Change the connection and sign in again.")
        case .missingBaseURL: store.ui("服务地址不完整，请更改连接后重试。", "The service URL is incomplete. Change the connection and retry.")
        default: modelCatalog.modelListMessage.map { store.ui($0.chinese, $0.english) }
        }
    }
    private func failureText(_ text: String) -> some View {
        Text(text).weiBeiText(11.5).foregroundStyle(WeiBeiTheme.failure).accessibilityIdentifier("connection-setup-error")
    }
    private func choiceTrigger(_ title: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background(WeiBeiTheme.paper, in: shape).overlay(shape.strokeBorder(WeiBeiTheme.hairline.opacity(0.85)))
        }
        .buttonStyle(.plain)
    }

    private func connect() {
        guard let provider, !accounts.isLoggingIn else { return }
        guard let endpoint = try? AgentProviderEndpoint(provider: provider, baseURL: endpointDraft) else {
            errorText = store.ui("请填写有效的服务地址。连接尚未保存。", "Enter a valid service URL. The connection has not been saved.")
            return
        }
        errorText = nil
        let id = UUID()
        if subscription {
            guard let credentialStore = try? modelCatalog.connectionCredentialStore() else {
                errorText = store.ui("无法暂存登录信息，请重试。", "Could not prepare sign-in storage. Please retry.")
                return
            }
            let loginConnectionKey = activeConnectionKey
            loginAttemptID = id
            accounts.startLogin(provider, language: store.interfaceLanguage, targetProfileID: id, credentialStore: credentialStore) { completedProvider, completedID in
                if activeConnectionKey == loginConnectionKey, loginAttemptID == completedID {
                    prepareModelChoice(id: completedID, provider: completedProvider, authMethod: .subscription, endpoint: endpoint)
                }
            }
        } else if modelCatalog.startAPIKeyLogin(keyDraft, provider: provider, baseURL: endpoint.baseURL ?? "") {
            prepareModelChoice(id: id, provider: provider, authMethod: .apiKey, endpoint: endpoint)
        } else if let error = modelCatalog.lastError {
            errorText = store.ui(error.chinese, error.english)
        }
    }

    private func prepareModelChoice(id: UUID, provider: AgentProviderID, authMethod: AgentAuthMethod, endpoint: AgentProviderEndpoint) {
        let existing = store.agentCredentialProfiles.first {
            $0.id == replacementProfileID && $0.provider == provider && (try? AgentProviderEndpoint(provider: $0.provider, baseURL: $0.baseURL)) == endpoint
        }
        let next = AgentCredentialProfile(id: existing?.id ?? id, name: existing?.name ?? "", provider: provider, authMethod: authMethod, baseURL: endpoint.baseURL ?? "")
        pendingProfile = next
        refreshModels(next)
    }

    private func refreshModels(_ profile: AgentCredentialProfile) {
        do {
            let saved = try pendingProfile == nil ? NativeAgentCredentialStore.defaultStore() : nil
            modelCatalog.refreshModels(provider: profile.provider, baseURL: profile.baseURL, authMethod: profile.authMethod, credentialStore: saved)
        } catch {
            errorText = store.ui("无法读取这组凭据，请更改连接后重试。", "Could not read these credentials. Change the connection and retry.")
        }
    }

    private func recordFinishPhase(_ phase: String) {
#if WEIBEI_ACCEPTANCE_CHECKS
        Self.checkLastFinishState?["phase"] = phase
#endif
    }

    private func finish(_ profile: AgentCredentialProfile, model: String) {
        let cleaned = model.trimmingCharacters(in: .whitespacesAndNewlines), registered = store.agentCredentialProfiles.contains { $0.id == profile.id }
#if WEIBEI_ACCEPTANCE_CHECKS
        Self.checkLastFinishState = [
            "phase": "action_received", "has_model": String(!cleaned.isEmpty), "already_finishing": String(isFinishing),
            "connection_unchanged": String(originatingConnectionKey == activeConnectionKey),
            "pending_profile": String(pendingProfile != nil), "profile_registered": String(registered),
        ]
#endif
        guard !cleaned.isEmpty, !isFinishing else { return }
        guard originatingConnectionKey == activeConnectionKey else {
            cancel()
            return
        }
        isFinishing = true
        var credentialProviderID: String?
        if pendingProfile == nil {
            guard registered else {
                isFinishing = false
                return
            }
        } else {
            do {
                credentialProviderID = try modelCatalog.commitCredential(for: profile)
                recordFinishPhase("credential_committed")
                if !registered { try store.createAgentConnection(id: profile.id, provider: profile.provider, authMethod: profile.authMethod, baseURL: profile.baseURL) }
            } catch {
                recordFinishPhase("save_failed")
                (isFinishing, errorText) = (false, store.ui("连接未保存，请重试。输入的内容仍保留。", "The connection was not saved. Please retry; your input is still here."))
                return
            }
        }
        store.selectAgentCredentialProfile(profile.id)
        if pendingProfile != nil { store.setAgentAuthMethod(profile.authMethod) }
        store.updateModelName(cleaned)
        if let credentialProviderID {
            recordFinishPhase("model_saved")
            if profile.authMethod == .subscription {
                store.completeAgentSubscriptionLogin(provider: profile.provider, profileID: profile.id)
            } else {
                NotificationCenter.default.post(name: .weiBeiAgentCredentialsDidChange, object: nil,
                                                userInfo: ["provider": credentialProviderID, "type": AgentCredentialType.apiKey.rawValue])
            }
        }
        onConnected()
        recordFinishPhase("on_connected_called")
    }

    private func cancel() {
        if ownsLogin { accounts.cancelLogin() }
        onCancel()
    }
}
