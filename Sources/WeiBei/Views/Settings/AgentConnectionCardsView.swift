import SwiftUI
import WeiBeiCore

struct AgentConnectionCardsView: View {
    @Binding var showsModelChoices: Bool
    @Binding var addingConnection: Bool
    @FocusState private var addButtonFocused: Bool
    @AccessibilityFocusState private var addButtonAccessible: Bool
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject private var oauthService = AgentAccountService.shared

    private struct UIState {
        var webSearchHover = false
        var keyEditProfileID: UUID? = nil, subscriptionDetailProfileID: UUID? = nil
        var keyDraft = "", sheetDraft = "", sheetError: String? = nil
        var editingEndpoint = false
        var probeState = AgentConnectionProbeState()
    }

    @State private var ui = UIState()

    private var trimmedModelName: String { store.modelName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var probingProfileID: UUID? { ui.probeState.probingProfileID }
    private var activeModelRequestID: String {
        store.activeAgentProfileID.uuidString + store.agentProviderID.rawValue + store.agentBaseURL + store.agentAuthMethod.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(store.ui("连接", "Connections")).font(.system(size: 12, weight: .semibold)).foregroundStyle(WeiBeiTheme.tertiaryInk).padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(store.agentCredentialProfiles) { connectionCard($0) }
                Button { addingConnection = true } label: {
                    Label(store.ui("添加连接", "Add Connection"), systemImage: "plus")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(WeiBeiTheme.secondaryInk)
                        .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focused($addButtonFocused).accessibilityIdentifier("connection-add")
                .accessibilityFocused($addButtonAccessible)
                .onChange(of: addingConnection) { _, isAdding in
                    if !isAdding { addButtonFocused = true; addButtonAccessible = true }
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .weiBeiMotionScoped(preference: store.motionPreference)
        .task(id: activeModelRequestID) { refreshActiveModels() }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentOAuthDidSucceed)) { _ in resetProbeAndModels() }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentCredentialsDidChange)) { _ in resetProbeAndModels() }
        .sheet(isPresented: $ui.editingEndpoint) { endpointEditor }
        .onChange(of: store.activeAgentProfileID) { previous, _ in ui.probeState.invalidate(previous) }
    }

    private func ensureSelected(_ profile: AgentCredentialProfile) {
        if store.activeAgentProfileID != profile.id { store.selectAgentCredentialProfile(profile.id) }
    }

    private func resetProbeAndModels() {
        ui.probeState.invalidateAll()
        refreshActiveModels()
    }

    private func refreshActiveModels() {
        guard AgentProviderReadiness.isConfigured(for: store) else { return }
        oauthService.refreshModels(provider: store.agentProviderID, baseURL: store.agentBaseURL, authMethod: store.agentAuthMethod)
    }

    private func actionButton(_ title: String, active: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(WeiBeiTextActionButtonStyle(active: active)).disabled(disabled)
    }

    private var endpointEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.ui("服务地址", "Service URL")).font(.headline)
            TextField("https://…", text: $ui.sheetDraft).textFieldStyle(.roundedBorder)
            if let error = ui.sheetError { Text(error).foregroundStyle(WeiBeiTheme.failure) }
            HStack {
                Button(store.ui("取消", "Cancel")) { ui.editingEndpoint = false }
                Spacer()
                Button(store.ui("保存", "Save")) {
                    if let endpoint = try? AgentProviderEndpoint(provider: store.agentProviderID, baseURL: ui.sheetDraft) {
                        store.updateAgentBaseURL(endpoint.baseURL ?? "")
                        ui.probeState.invalidate(store.activeAgentProfileID)
                        (ui.sheetError, ui.editingEndpoint) = (nil, false)
                        refreshActiveModels()
                    } else {
                        ui.sheetError = store.ui("请输入有效的服务地址", "Enter a valid service URL")
                    }
                }
            }
        }
        .padding(24).frame(minWidth: 360)
    }

    private func connectionCard(_ profile: AgentCredentialProfile) -> some View {
        let selected = profile.id == store.activeAgentProfileID
        let ring: ConnectionProbeGlow.Phase? = !selected ? nil
            : probingProfileID == profile.id ? .running
            : ui.probeState.marks[profile.id].map { $0.ok ? .success : .failure }
        return ConnCardShell(selected: selected, ring: ring) {
            store.selectAgentCredentialProfile(profile.id)
            (ui.keyEditProfileID, ui.subscriptionDetailProfileID) = (nil, nil)
        } content: {
            if selected { selectedBody(profile, ring: ring) } else { briefBody(profile) }
        }
        .contextMenu {
            if selected, profile.provider.showsBaseURLField || !profile.baseURL.isEmpty {
                Button(store.ui("编辑服务地址…", "Edit service URL…")) { (ui.sheetDraft, ui.sheetError, ui.editingEndpoint) = (profile.baseURL, nil, true) }
            }
            if !selected { Button(store.ui("设为使用中", "Set as Active")) { store.selectAgentCredentialProfile(profile.id) } }
            Button(store.ui("删除连接", "Delete Connection"), role: .destructive) {
                ui.probeState.invalidate(profile.id)
                ensureSelected(profile)
                store.deleteActiveAgentCredentialProfile()
            }
        }
    }

    private func selectedBody(_ profile: AgentCredentialProfile, ring: ConnectionProbeGlow.Phase?) -> some View {
        let showSub = (oauthService.isLoggingIn && oauthService.loginTargetProfileID == profile.id)
            || (method(for: profile) == .subscription && (ui.subscriptionDetailProfileID == profile.id || (oauthService.isLoggingIn && profile.id == store.activeAgentProfileID)))
        let configured = AgentProviderReadiness.isConfigured(for: store)
        let needsLogin = method(for: profile) == .subscription && store.agentAuthenticationStatus.requiresLogin(for: profile.provider)
        let needsCredential = !configured || needsLogin
        let note: String? = if needsCredential { nil }
            else if let mark = ui.probeState.marks[profile.id], !mark.ok { mark.text }
            else if profile.id != store.activeAgentProfileID || probingProfileID != nil { nil }
            else if let failure = oauthService.modelListFailure, failure != .superseded { modelListFailureText(failure) }
            else { oauthService.modelListMessage.map { store.ui($0.chinese, $0.english) } }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                ProviderLogo(provider: profile.provider)
                VStack(alignment: .leading, spacing: 9) {
                    if needsCredential {
                        Text(profile.name.isEmpty ? profile.provider.rawValue : profile.name)
                            .weiBeiText(14, weight: .semibold).foregroundStyle(WeiBeiTheme.ink)
                        if ui.keyEditProfileID != profile.id { credentialStatusControl(profile) }
                    } else {
                        ConnectionModelPicker(isPresented: $showsModelChoices, refresh: {
                            ui.probeState.invalidate(profile.id)
                            refreshActiveModels()
                        })
                        .id(profile.id)
                        HStack(spacing: 8) {
                            credentialStatusControl(profile)
                            if !trimmedModelName.isEmpty {
                                webSearchBadge(profile)
                                probeButton(profile, ring: ring)
                            }
                        }
                    }
                }
            }
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(WeiBeiTheme.accent)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if ui.keyEditProfileID == profile.id { keyEditor(profile) }
            if showSub { subscriptionDetail(profile) }
            if let error = oauthService.lastError, profile.id == store.activeAgentProfileID {
                Text(store.ui(error.chinese, error.english)).font(.system(size: 12)).foregroundStyle(WeiBeiTheme.failure)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
    }

    private func briefBody(_ profile: AgentCredentialProfile) -> some View {
        let status = method(for: profile) != .subscription ? (keyTail(profile) ?? store.ui("待填密钥", "API key needed"))
            : store.agentAuthenticationStatus.requiresLogin(for: profile.provider) ? store.ui("需要重新登录", "Sign in again")
            : (oauthService.isLinked(profile.provider) ? store.ui("已连接", "Linked") : store.ui("待登录", "Sign-in needed"))
        return HStack(spacing: 14) {
            ProviderLogo(provider: profile.provider, dimmed: true)
            Text(profile.provider.label(language: store.interfaceLanguage)).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1)
            Spacer(minLength: 12)
            Text(status).font(.system(size: 12)).foregroundStyle(WeiBeiTheme.tertiaryInk).lineLimit(1)
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
    }

    private func credentialStatusControl(_ profile: AgentCredentialProfile) -> some View {
        let cfg: (title: String, quiet: Bool, chevron: Bool?, help: String, action: () -> Void)
        if method(for: profile) == .subscription {
            let linked = oauthService.isLinked(profile.provider), needsLogin = store.agentAuthenticationStatus.requiresLogin(for: profile.provider)
            let loggingIn = oauthService.isLoggingIn && profile.id == store.activeAgentProfileID
            let quiet = linked && !needsLogin && !oauthService.isLoggingIn
            let title = loggingIn ? store.ui("登录中…", "Signing in…")
                : needsLogin ? store.ui("需要重新登录", "Sign in again")
                : linked ? store.ui("已连接", "Linked") : store.ui("浏览器登录", "Sign in with browser")
            cfg = (title, quiet, quiet ? (ui.subscriptionDetailProfileID == profile.id) : nil,
                   store.ui("用浏览器授权这个服务的账号", "Authorize this service's account in the browser"), {
                if quiet { ui.subscriptionDetailProfileID = ui.subscriptionDetailProfileID == profile.id ? nil : profile.id } else { beginSubscriptionLogin(profile) }
            })
        } else if oauthService.connectionAPIKey(provider: profile.provider, baseURL: profile.baseURL)?.isEmpty == false {
            cfg = (keyTail(profile) ?? "sk-••••", true, ui.keyEditProfileID == profile.id, store.ui("更换密钥", "Replace the API key"), {
                (ui.keyDraft, ui.keyEditProfileID) = ("", ui.keyEditProfileID == profile.id ? nil : profile.id)
            })
        } else {
            cfg = (store.ui("填写 API 密钥", "Enter API key"), false, nil, store.ui("点击粘贴密钥", "Click to paste the API key"), {
                (ui.keyDraft, ui.keyEditProfileID, ui.subscriptionDetailProfileID) = ("", profile.id, nil)
            })
        }
        return Button(action: cfg.action) {
            HStack(spacing: 5) {
                Text(cfg.title).font(.system(size: cfg.quiet ? 12 : 13, weight: cfg.quiet ? .regular : .semibold))
                    .foregroundStyle(cfg.quiet ? WeiBeiTheme.secondaryInk : WeiBeiTheme.accent)
                if let chevron = cfg.chevron {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WeiBeiTheme.tertiaryInk).rotationEffect(.degrees(chevron ? 90 : 0))
                }
            }
            .padding(.horizontal, cfg.quiet ? 0 : 12).padding(.vertical, cfg.quiet ? 0 : 7)
            .background(cfg.quiet ? Color.clear : WeiBeiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(cfg.help)
        .accessibilityIdentifier("connection-credential")
    }

    private func keyEditor(_ profile: AgentCredentialProfile) -> some View {
        let busy = oauthService.isLoggingIn
        return HStack(spacing: 12) {
            SecureField("", text: $ui.keyDraft, prompt: Text(store.ui("粘贴新密钥", "Paste a new API key")).foregroundStyle(WeiBeiTheme.placeholderInk))
                .textFieldStyle(.plain).weiBeiText(13).foregroundColor(WeiBeiTheme.ink).weibeiInputSurface(active: true, height: 36).frame(maxWidth: 320)
            actionButton(store.ui("保存", "Save"), active: !busy, disabled: busy || ui.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                guard store.agentCredentialProfiles.contains(where: { $0.id == profile.id }),
                      oauthService.startAPIKeyLogin(ui.keyDraft, provider: profile.provider, baseURL: profile.baseURL) else { return }
                ensureSelected(profile)
                ui.probeState.invalidate(profile.id)
                store.setAgentAuthMethod(.apiKey)
                (ui.keyEditProfileID, ui.keyDraft) = (nil, "")
            }
            actionButton(store.ui("取消", "Cancel")) { (ui.keyEditProfileID, ui.keyDraft) = (nil, "") }
            if busy { ProgressView().controlSize(.small) }
            if oauthService.authTypes(for: profile.provider).contains(.oauth) {
                actionButton(store.ui("改用账号登录", "Use account sign-in"), active: !busy) {
                    (ui.keyEditProfileID, ui.keyDraft) = (nil, "")
                    beginSubscriptionLogin(profile)
                }
            }
        }
        .padding(.top, 2)
    }

    private func subscriptionDetail(_ profile: AgentCredentialProfile) -> some View {
        let linked = oauthService.isLinked(profile.provider), busy = oauthService.isLoggingIn
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                actionButton(store.ui(linked ? "重新登录" : "浏览器登录", linked ? "Sign in again" : "Sign in with browser"), active: !busy, disabled: busy) {
                    beginSubscriptionLogin(profile)
                }
                if linked {
                    actionButton(store.ui("断开", "Disconnect")) {
                        ensureSelected(profile)
                        oauthService.logout(profile.provider)
                        ui.subscriptionDetailProfileID = nil
                    }
                }
                if busy { actionButton(store.ui("取消", "Cancel")) { oauthService.cancelLogin() } }
                if oauthService.authTypes(for: profile.provider).contains(.apiKey) {
                    actionButton(store.ui("改用 API 密钥", "Use an API key"), disabled: busy) {
                        ensureSelected(profile)
                        (ui.subscriptionDetailProfileID, ui.keyDraft, ui.keyEditProfileID) = (nil, "", profile.id)
                    }
                }
            }
            if busy, let code = oauthService.authorizationCode {
                HStack(spacing: 12) {
                    Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                    if let url = oauthService.authorizationURL { Link(store.ui("打开授权页", "Open authorization page"), destination: url) }
                }
            }
            if busy, let progress = oauthService.statusMessage {
                Text(store.ui(progress.chinese, progress.english)).font(.system(size: 12)).foregroundStyle(WeiBeiTheme.secondaryInk)
            }
        }
        .padding(.top, 2)
    }

    private func probeButton(_ profile: AgentCredentialProfile, ring: ConnectionProbeGlow.Phase?) -> some View {
        let status = probingProfileID == profile.id
            ? store.ui("正在确认这组凭据", "Checking this credential")
            : ui.probeState.marks[profile.id]?.text
        return Button {
            guard probingProfileID == nil else { return }
            let requestID = ui.probeState.begin(profile.id), authMethod = method(for: profile)
            Task {
                let started = Date()
                let result = await oauthService.probeConnection(provider: profile.provider, baseURL: profile.baseURL, authMethod: authMethod)
                let elapsed = Date().timeIntervalSince(started)
                if elapsed < 1.2, profile.id == store.activeAgentProfileID { try? await Task.sleep(nanoseconds: UInt64((1.2 - elapsed) * 1_000_000_000)) }
                guard ui.probeState.isCurrent(profile.id, requestID: requestID) else { return }
                guard profile.id == store.activeAgentProfileID else { return ui.probeState.invalidate(profile.id) }
                switch result {
                case .success(let count):
                    ui.probeState.complete(profile.id, requestID: requestID, mark: .init(text: store.ui("凭据可用，\(count) 个模型", "Credential works, \(count) models"), ok: true))
                case .failure(.superseded): ui.probeState.invalidate(profile.id)
                case .failure(let failure):
                    ui.probeState.complete(profile.id, requestID: requestID, mark: .init(text: modelListFailureText(failure), ok: false))
                }
            }
        } label: {
            Image(systemName: ring?.symbol ?? "waveform.path.ecg").font(.system(size: 12)).symbolRenderingMode(.monochrome)
                .foregroundStyle(ring?.symbolColor ?? WeiBeiTheme.secondaryInk)
                .contentTransition(.opacity).animation(WeiBeiMotion.appearance, value: ring)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(status ?? store.ui("确认这组凭据是否还能连通", "Check whether this credential still connects"))
        .accessibilityLabel(store.ui("测试连接", "Test connection"))
        .accessibilityValue(status ?? "")
        .accessibilityIdentifier("connection-probe")
    }

    private func modelListFailureText(_ failure: AgentAccountService.ModelListFailure) -> String {
        if let kind = failure.serviceFailure {
            return kind.title(language: store.interfaceLanguage) + store.ui("。", ". ") + kind.guidance(language: store.interfaceLanguage)
        }
        return switch failure {
        case .missingCredential: store.ui("没有密钥或登录", "No key or sign-in")
        case .missingBaseURL: store.ui("缺少服务地址", "Missing service address")
        case .rejected: store.ui("服务商拒绝了这组凭据", "The provider rejected this credential")
        case .signInExpired: store.ui("登录已失效", "Sign-in expired")
        case .superseded: ""
        case .http(let status): store.ui("服务商返回 \(status)", "The provider returned \(status)")
        case .offline, .secureConnection, .timedOut: store.ui("连接失败", "Connection failed")
        case .unreadable: store.ui("连上了，但没有读到模型名单", "Connected, but the model list was unreadable")
        }
    }

    private func webSearchBadge(_ profile: AgentCredentialProfile) -> some View {
        let supported = NativeProviderRouting.offersWebSearch(provider: profile.provider, model: store.modelName)
        let color = supported ? WeiBeiTheme.link : WeiBeiTheme.secondaryInk
        let tip = trimmedModelName.isEmpty ? store.ui("联网搜索：先选定模型", "Web search: choose a model first")
            : supported ? store.ui("联网搜索：这个模型支持，需要时由服务商联网", "Web search: this model can search when it needs to")
            : NativeProviderRouting.route(profile.provider).webSearch == .none
                ? store.ui("联网搜索：该服务不提供", "Web search: this service does not offer it")
                : store.ui("联网搜索：这个模型不提供", "Web search: this model does not offer it")
        return ZStack {
            Image(systemName: "globe").font(.system(size: 12)).symbolRenderingMode(.monochrome).foregroundStyle(color)
            if !supported { Capsule().fill(color).frame(width: 1.4, height: 15).rotationEffect(.degrees(-48)) }
        }
        .frame(width: 22, height: 22).contentShape(Rectangle()).onHover { ui.webSearchHover = $0 }
        .overlay(alignment: .top) {
            if ui.webSearchHover {
                Text(tip).font(.system(size: 11)).foregroundStyle(Color(red: 0.976, green: 0.945, blue: 0.871))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WeiBeiTheme.chrome))
                    .fixedSize().offset(y: -36).allowsHitTesting(false)
            }
        }
        .zIndex(ui.webSearchHover ? 2 : 0)
    }

    private func keyTail(_ profile: AgentCredentialProfile) -> String? {
        guard let key = oauthService.connectionAPIKey(provider: profile.provider, baseURL: profile.baseURL), key.count > 4 else { return nil }
        return String(key.prefix(7)) + "••••••••"
    }

    private func beginSubscriptionLogin(_ profile: AgentCredentialProfile) {
        guard !oauthService.isLoggingIn else { return }
        ensureSelected(profile)
        ui.probeState.invalidate(profile.id)
        (ui.keyEditProfileID, ui.subscriptionDetailProfileID) = (nil, profile.id)
        oauthService.startLogin(profile.provider, language: store.interfaceLanguage, targetProfileID: profile.id) { [store] p, id in
            store.completeAgentSubscriptionLogin(provider: p, profileID: id)
        }
    }

    private func method(for profile: AgentCredentialProfile) -> AgentAuthMethod {
        let types = oauthService.authTypes(for: profile.provider)
        return types.contains(.oauth) && types.contains(.apiKey) ? profile.authMethod : (types.contains(.oauth) ? .subscription : .apiKey)
    }

    private static let warnColor = Color(red: 0.788, green: 0.561, blue: 0.176)
    private struct ConnCardShell<Content: View>: View {
        @Environment(\.weibeiReduceMotion) private var reduceMotion
        var selected: Bool, ring: ConnectionProbeGlow.Phase?
        var onSelect: () -> Void
        @ViewBuilder var content: () -> Content
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: ConnectionProbeGlow.cornerRadius, style: .continuous)
            let borderOpacity: Double = ring == .success || ring == .failure ? 0 : (selected ? 0.42 : (hovered ? 0.62 : 0.28))
            let face = content().frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(selected ? WeiBeiTheme.paperRaised : Color.clear))
                .overlay(shape.strokeBorder(WeiBeiTheme.hairline.opacity(borderOpacity), lineWidth: 1)
                    .animation(borderOpacity == 0 ? WeiBeiMotion.visibility(false) : (selected ? WeiBeiMotion.feedback : WeiBeiMotion.hover), value: borderOpacity))
                .clipShape(shape)
                .overlay {
                    if let ring {
                        ConnectionProbeGlow(phase: ring, reduceMotion: reduceMotion)
                            .padding(-ConnectionProbeGlow.haloInset)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .animation(WeiBeiMotion.feedback, value: selected)
                .shadow(color: Color.black.opacity(hovered && !selected ? 0.28 : 0), radius: 22, y: 10)
                .onHover { hovered = $0 }.animation(WeiBeiMotion.hover, value: hovered)
            if selected { face } else { face.contentShape(shape).onTapGesture(perform: onSelect) }
        }
    }
}

private struct ConnectionModelPicker: View {
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessible: Bool
    @EnvironmentObject private var store: WorkspaceStore
    @Binding var isPresented: Bool
    let refresh: () -> Void

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 6) {
                Text(store.modelName.isEmpty ? store.ui("选择模型…", "Select model…") : store.modelName)
                    .font(.system(size: 16.5, weight: .semibold)).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(WeiBeiTheme.tertiaryInk)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(store.agentReasoningEffort == nil ? store.ui("更换模型", "Change model") : store.ui("更换模型或调整推理强度", "Change model or reasoning effort"))
        .accessibilityIdentifier("connection-model-menu")
        .focused($focused).accessibilityFocused($accessible)
        .onChange(of: isPresented) { _, visible in
            if !visible { focused = true; accessible = true }
        }
        .anchorPreference(key: ModelChoiceAnchor.self, value: .bounds) { bounds in
            isPresented ? ModelChoiceAnchor.Source(bounds: bounds, refresh: refresh) : nil
        }
        .onDisappear { isPresented = false }
    }
}

struct ModelChoiceAnchor: PreferenceKey {
    struct Source {
        let bounds: Anchor<CGRect>
        let refresh: () -> Void
    }
    static let defaultValue: Source? = nil
    static func reduce(value: inout Source?, nextValue: () -> Source?) {
        if let source = nextValue() { value = source }
    }
}

struct ConnectionModelPanel: View {
    let anchor: CGRect
    let viewport: CGSize
    let refresh: () -> Void
    @State private var size = CGSize.zero

    var body: some View {
        let gap: CGFloat = 6
        let below = anchor.maxY + gap
        let above = anchor.minY - gap - size.height
        let y = below + size.height <= viewport.height - gap ? below : max(gap, min(above, viewport.height - size.height - gap))
        ConnectionModelChoices(refresh: refresh)
            .fixedSize()
            .weibeiFloatingPanel(cornerRadius: 16, shadowOpacity: 0.16)
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            .offset(x: max(gap, min(anchor.midX - size.width / 2, viewport.width - size.width - gap)), y: y)
            .opacity(size == .zero ? 0 : 1)
    }
}

private struct ConnectionModelChoices: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject private var account = AgentAccountService.shared
    let refresh: () -> Void
    @State private var editingID = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let current = store.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let listed = account.models(provider: store.agentProviderID)
        let models = current.isEmpty ? listed : [current] + listed.filter { $0 != current }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                heading(store.ui("模型", "Model"))
                Spacer()
                Button {
                    draft = current
                    editingID.toggle()
                } label: { Image(systemName: "pencil") }
                .buttonStyle(WeiBeiIconButtonStyle(active: editingID, size: 26))
                .help(store.ui("手动输入模型 ID", "Enter model ID"))
                .accessibilityLabel(store.ui("手动输入模型 ID", "Enter model ID"))
                .accessibilityIdentifier("connection-manual-model-menu")
                Button(action: refresh) {
                    if account.isRefreshingModels { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(WeiBeiIconButtonStyle(size: 26))
                .disabled(account.isRefreshingModels)
                .help(store.ui("刷新模型名单", "Refresh model list"))
                .accessibilityLabel(store.ui("刷新模型名单", "Refresh model list"))
            }
            if editingID {
                HStack(spacing: 6) {
                    TextField(store.ui("模型 ID", "Model ID"), text: $draft)
                        .textFieldStyle(.plain).weiBeiText(13).weibeiInputSurface(active: true, height: 32)
                        .focused($fieldFocused).onAppear { fieldFocused = true }.onSubmit(saveModel)
                        .accessibilityIdentifier("connection-manual-model-input")
                    Button(store.ui("保存", "Save"), action: saveModel)
                        .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("connection-manual-model-save")
                }
            }
            if !models.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(models, id: \.self) { model in
                            Button {
                                store.updateModelName(model)
                                editingID = false
                            } label: {
                                HStack {
                                    Text(model).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    if model == current { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(WeiBeiTextActionButtonStyle(active: model == current, fontSize: 13, height: 32, neutralHoverWhenInactive: true, idleOpacity: 0))
                            .help(model).accessibilityAddTraits(model == current ? .isSelected : [])
                        }
                    }
                }
                .frame(height: min(CGFloat(models.count) * 32, 224))
                .scrollBounceBehavior(.basedOnSize)
            }
            if let message = account.modelListMessage {
                Text(store.ui(message.chinese, message.english)).weiBeiText(11.5)
                    .foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            if let selected = store.agentReasoningEffort {
                Divider().padding(.vertical, 3)
                heading(store.ui("推理强度", "Reasoning effort"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) { strengthButtons(selected) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 3)], spacing: 3) { strengthButtons(selected) }
                }
                .padding(3).background(WeiBeiTheme.paperInset.opacity(0.60), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16).frame(width: 300, alignment: .leading)
        .foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paperRaised)
    }

    private func heading(_ label: String) -> some View {
        Text(label).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.secondaryInk)
            .accessibilityAddTraits(.isHeader)
    }

    private func strengthButtons(_ selected: String) -> some View {
        ForEach(store.agentReasoningLevels, id: \.self) { level in
            Button { store.agentReasoningEffort = level } label: {
                Text(AgentReasoningEffort.label(level, language: store.interfaceLanguage))
                    .fixedSize().frame(maxWidth: .infinity)
            }
                .buttonStyle(WeiBeiTextActionButtonStyle(active: level == selected, fontSize: 12, height: 28, horizontalPadding: 5, neutralHoverWhenInactive: true, idleOpacity: 0))
                .accessibilityAddTraits(level == selected ? .isSelected : [])
                .accessibilityIdentifier("connection-effort-" + level)
        }
    }

    private func saveModel() {
        if store.saveManualAgentModel(draft) { editingID = false }
    }
}
