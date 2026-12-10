import SwiftUI
import WeiBeiCore

struct AgentConnectionCardsView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject private var oauthService = AgentAccountService.shared

    private enum SheetEditor: String, Identifiable {
        case manualModel, endpoint
        var id: String { rawValue }
    }

    private struct UIState {
        var addingCard = false, webSearchHover = false
        var keyEditProfileID: UUID? = nil, subscriptionDetailProfileID: UUID? = nil
        var keyDraft = "", sheetDraft = "", sheetError: String? = nil
        var activeSheet: SheetEditor? = nil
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
                Group {
                    if ui.addingCard {
                        AgentConnectionSetupView(onConnected: { ui.addingCard = false }, onCancel: { ui.addingCard = false })
                    } else {
                        Button { ui.addingCard = true } label: {
                            Label(store.ui("添加连接", "Add Connection"), systemImage: "plus")
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(WeiBeiTheme.tertiaryInk)
                                .frame(maxWidth: .infinity).frame(height: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(WeiBeiTheme.hairline.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 460, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task(id: activeModelRequestID) { refreshActiveModels() }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentOAuthDidSucceed)) { _ in resetProbeAndModels() }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentCredentialsDidChange)) { _ in resetProbeAndModels() }
        .sheet(item: $ui.activeSheet) { sheetEditorView($0) }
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
        guard !store.agentCredentialProfiles.isEmpty else { return }
        oauthService.refreshModels(provider: store.agentProviderID, baseURL: store.agentBaseURL, authMethod: store.agentAuthMethod)
    }

    private func actionButton(_ title: String, active: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(WeiBeiTextActionButtonStyle(active: active)).disabled(disabled)
    }

    private func sheetEditorView(_ kind: SheetEditor) -> some View {
        let isManual = kind == .manualModel
        return VStack(alignment: .leading, spacing: 16) {
            Text(isManual ? store.ui("手动输入模型 ID", "Enter model ID") : store.ui("服务地址", "Service URL")).font(.headline)
            TextField(isManual ? store.ui("模型 ID", "Model ID") : "https://…", text: $ui.sheetDraft)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier(isManual ? "connection-manual-model-input" : "")
            if let error = ui.sheetError { Text(error).foregroundStyle(WeiBeiTheme.failure) }
            HStack {
                Button(store.ui("取消", "Cancel")) { ui.activeSheet = nil }
                Spacer()
                Button(store.ui("保存", "Save")) {
                    if isManual {
                        if store.saveManualAgentModel(ui.sheetDraft) { ui.activeSheet = nil }
                    } else if let endpoint = try? AgentProviderEndpoint(provider: store.agentProviderID, baseURL: ui.sheetDraft) {
                        store.updateAgentBaseURL(endpoint.baseURL ?? "")
                        ui.probeState.invalidate(store.activeAgentProfileID)
                        (ui.sheetError, ui.activeSheet) = (nil, nil)
                        refreshActiveModels()
                    } else {
                        ui.sheetError = store.ui("请输入有效的服务地址", "Enter a valid service URL")
                    }
                }
                .disabled(isManual && ui.sheetDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier(isManual ? "connection-manual-model-save" : "")
            }
        }
        .padding(24).frame(minWidth: isManual ? 320 : 360)
    }

    private func connectionCard(_ profile: AgentCredentialProfile) -> some View {
        let selected = profile.id == store.activeAgentProfileID
        let ring: ConnProbeRing = !selected ? .none
            : probingProfileID == profile.id ? .running
            : (ui.probeState.marks[profile.id].map { $0.ok ? .alive : .dead } ?? .none)
        return ConnCardShell(selected: selected, ring: ring) {
            store.selectAgentCredentialProfile(profile.id)
            (ui.keyEditProfileID, ui.subscriptionDetailProfileID) = (nil, nil)
        } content: {
            if selected { selectedBody(profile) } else { briefBody(profile) }
        }
        .contextMenu {
            if selected, profile.provider.showsBaseURLField || !profile.baseURL.isEmpty {
                Button(store.ui("编辑服务地址…", "Edit service URL…")) { (ui.sheetDraft, ui.sheetError, ui.activeSheet) = (profile.baseURL, nil, .endpoint) }
            }
            if !selected { Button(store.ui("设为使用中", "Set as Active")) { store.selectAgentCredentialProfile(profile.id) } }
            Button(store.ui("删除连接", "Delete Connection"), role: .destructive) {
                ui.probeState.invalidate(profile.id)
                ensureSelected(profile)
                store.deleteActiveAgentCredentialProfile()
            }
        }
    }

    private func selectedBody(_ profile: AgentCredentialProfile) -> some View {
        let showSub = (oauthService.isLoggingIn && oauthService.loginTargetProfileID == profile.id)
            || (method(for: profile) == .subscription && (ui.subscriptionDetailProfileID == profile.id || (oauthService.isLoggingIn && profile.id == store.activeAgentProfileID)))
        let note: String? = if let mark = ui.probeState.marks[profile.id], !mark.ok { mark.text }
            else if profile.id != store.activeAgentProfileID || probingProfileID != nil { nil }
            else if let failure = oauthService.modelListFailure, failure != .superseded { modelListFailureText(failure) }
            else { oauthService.modelListMessage.map { store.ui($0.chinese, $0.english) } }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                ProviderLogo(provider: profile.provider)
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        modelMenuButton(profile)
                        if let effort = store.agentReasoningEffort {
                            effortMenu(effort)
                        }
                    }
                    HStack(spacing: 8) {
                        credentialStatusControl(profile)
                        HStack(spacing: 0) {
                            webSearchBadge(profile)
                            probeButton(profile)
                        }
                    }
                }
            }
            if let note { Text(note).font(.system(size: 12)).foregroundStyle(WeiBeiTheme.accent) }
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
            cfg = (store.ui("待填密钥", "API key needed"), false, nil, store.ui("点击粘贴密钥", "Click to paste the API key"), {
                (ui.keyDraft, ui.keyEditProfileID, ui.subscriptionDetailProfileID) = ("", profile.id, nil)
            })
        }
        return Button(action: cfg.action) {
            HStack(spacing: 5) {
                Text(cfg.title).font(.system(size: 12, weight: cfg.quiet ? .regular : .semibold)).foregroundStyle(cfg.quiet ? WeiBeiTheme.secondaryInk : Self.warnColor)
                if let chevron = cfg.chevron {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WeiBeiTheme.tertiaryInk).rotationEffect(.degrees(chevron ? 90 : 0))
                }
            }
        }
        .buttonStyle(.plain).help(cfg.help)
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

    private func probeButton(_ profile: AgentCredentialProfile) -> some View {
        let help = probingProfileID == profile.id
            ? store.ui("正在确认这组凭据", "Checking this credential")
            : (ui.probeState.marks[profile.id]?.text ?? store.ui("确认这组凭据是否还能连通", "Check whether this credential still connects"))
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
            Image(systemName: "waveform.path.ecg").font(.system(size: 12)).symbolRenderingMode(.monochrome)
                .foregroundStyle(WeiBeiTheme.secondaryInk).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func modelListFailureText(_ failure: AgentAccountService.ModelListFailure) -> String {
        switch failure {
        case .missingCredential: store.ui("没有密钥或登录", "No key or sign-in")
        case .missingBaseURL: store.ui("缺少服务地址", "Missing service address")
        case .rejected: store.ui("服务商拒绝了这组凭据", "The provider rejected this credential")
        case .signInExpired: store.ui("登录已失效", "Sign-in expired")
        case .superseded: ""
        case .http(let status): store.ui("服务商返回 \(status)", "The provider returned \(status)")
        case .offline: store.ui("网络没有连上", "The network did not connect")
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

    private func effortMenu(_ effort: String) -> some View {
        let title = store.ui("推理强度", "Reasoning effort")
        let value = AgentReasoningEffort.label(effort, language: store.interfaceLanguage)
        return Menu {
            Picker(title, selection: Binding(get: { store.agentReasoningEffort ?? effort }, set: { store.agentReasoningEffort = $0 })) {
                ForEach(store.agentReasoningLevels, id: \.self) { level in
                    Text(AgentReasoningEffort.label(level, language: store.interfaceLanguage)).tag(level)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(store.ui("强度 \(value)", "\(value) effort"))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }
            .font(.system(size: 12)).foregroundStyle(WeiBeiTheme.secondaryInk)
            .fixedSize().contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title)
        .accessibilityLabel(title).accessibilityValue(value)
        .accessibilityIdentifier("agent-settings-reasoning-effort")
    }

    private func modelMenuButton(_ profile: AgentCredentialProfile) -> some View {
        Menu {
            let listed = oauthService.models(provider: profile.provider), current = trimmedModelName
            Section(store.ui("可用模型", "Available models")) {
                ForEach(listed, id: \.self) { m in Button(m == current ? "✓ " + m : "   " + m) { store.updateModelName(m) } }
            }
            if !current.isEmpty, !listed.contains(current) {
                Section(store.ui("当前选择", "Current choice")) { Button("✓ " + current) {}.disabled(true) }
            }
            Section {
                Button(store.ui("手动输入模型 ID…", "Enter model ID…")) { (ui.sheetDraft, ui.sheetError, ui.activeSheet) = (store.modelName, nil, .manualModel) }
                    .accessibilityIdentifier("connection-manual-model-menu")
                Button {
                    oauthService.refreshModels(provider: profile.provider, baseURL: profile.baseURL, authMethod: method(for: profile))
                    ui.probeState.invalidate(profile.id)
                } label: { Label(store.ui("刷新模型名单", "Refresh model list"), systemImage: "arrow.clockwise") }
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.modelName.isEmpty ? store.ui("选择模型…", "Select model…") : store.modelName)
                    .font(.system(size: 16.5, weight: .semibold)).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(WeiBeiTheme.tertiaryInk)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(store.ui("更换模型;菜单内可刷新名单", "Change model; refresh the list from the menu"))
    }

    private static let warnColor = Color(red: 0.788, green: 0.561, blue: 0.176)
    private enum ConnProbeRing {
        case none, running, alive, dead
        var isSettled: Bool { self == .alive || self == .dead }
    }

    private struct ConnCardShell<Content: View>: View {
        @Environment(\.weibeiReduceMotion) private var reduceMotion
        var selected: Bool, ring: ConnProbeRing
        var onSelect: () -> Void
        @ViewBuilder var content: () -> Content
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            let borderOpacity: Double = ring.isSettled ? 0 : (selected ? 0.42 : (hovered ? 0.62 : 0.28))
            let face = content().frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(selected ? WeiBeiTheme.paperRaised : Color.clear))
                .overlay(shape.strokeBorder(WeiBeiTheme.hairline.opacity(borderOpacity), lineWidth: 1)
                    .animation(borderOpacity == 0 ? WeiBeiMotion.visibility(false) : (selected ? WeiBeiMotion.feedback : WeiBeiMotion.hover), value: borderOpacity))
                .clipShape(shape)
                .overlay { probeRingOverlay(shape: shape) }
                .animation(WeiBeiMotion.feedback, value: selected)
                .shadow(color: Color.black.opacity(hovered && !selected ? 0.28 : 0), radius: 22, y: 10)
                .onHover { hovered = $0 }.animation(WeiBeiMotion.hover, value: hovered)
            if selected { face } else { face.contentShape(shape).onTapGesture(perform: onSelect) }
        }

        private func probeRingOverlay(shape: RoundedRectangle) -> some View {
            ZStack {
                if ring == .running {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { t in
                        let c = reduceMotion ? 0 : t.date.timeIntervalSinceReferenceDate / 3.4
                        ZStack {
                            shape.strokeBorder(Color(red: 0.48, green: 0.58, blue: 0.96).opacity(0.24), lineWidth: 1.4)
                            PerimeterComet(progress: c - floor(c), tail: 0.26, corner: 14)
                                .stroke(Color(red: 0.62, green: 0.78, blue: 1).opacity(0.92), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                                .shadow(color: Color(red: 0.42, green: 0.64, blue: 1).opacity(0.75), radius: 5)
                        }
                    }
                    .transaction { $0.animation = nil }
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(reduceMotion ? WeiBeiMotion.fade : WeiBeiMotion.visibility(false))))
                }
                if ring.isSettled {
                    let color = ring == .alive ? Color(red: 0.20, green: 0.64, blue: 0.42) : WeiBeiTheme.accent
                    shape.strokeBorder(color.opacity(0.92), lineWidth: 1.6).shadow(color: color.opacity(0.55), radius: 5).transition(.opacity)
                }
            }
            .allowsHitTesting(false).animation(WeiBeiMotion.visibility(true), value: ring).weiBeiFadeWhenReducingMotion(ring)
        }
    }

    private struct PerimeterComet: Shape {
        var progress, tail: Double
        var corner: CGFloat

        func path(in rect: CGRect) -> Path {
            let base = RoundedRectangle(cornerRadius: max(0, corner - 0.6), style: .continuous).path(in: rect.insetBy(dx: 0.6, dy: 0.6))
            let start = progress - floor(progress), end = start + tail
            guard end > 1 else { return base.trimmedPath(from: start, to: end) }
            var wrapped = base.trimmedPath(from: start, to: 1)
            wrapped.addPath(base.trimmedPath(from: 0, to: end - 1))
            return wrapped
        }
    }
}
