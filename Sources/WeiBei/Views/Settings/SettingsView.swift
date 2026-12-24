#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import SwiftUI
import WeiBeiCore

enum WeiBeiSettingsLayout {
    static let initialSize = CGSize(width: 900, height: 720)
}

/// Restore the invoking control only when it opened this settings session.
struct SettingsTrigger<Control: View>: View {
    @EnvironmentObject private var store: WorkspaceStore
    var step: WorkspaceStore.ConnectionSetupStep? = nil
    @ViewBuilder var control: (@escaping () -> Void) -> Control
    @State private var openedHere = false
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessible: Bool

    var body: some View {
        control {
            openedHere = true
            if let step { store.openConnectionSettings(at: step) } else { store.settingsPresented = true }
        }
        .focused($focused).accessibilityFocused($accessible)
        .onChange(of: store.settingsPresented) { _, presented in
            if openedHere && !presented {
                openedHere = false
                focused = true
                accessible = true
            }
        }
    }
}

/// A fixed settings surface inside the workspace; it never creates a window or a Space.
struct SettingsPanel: View {
    @EnvironmentObject private var store: WorkspaceStore
    let availableSize: CGSize
    @State private var showsModelChoices = false
    @State private var addingConnection = false
    @State private var feedbackPresented = false
    @AccessibilityFocusState private var settingsTitleFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 0) {
            HStack {
                Text(store.ui("设置", "Settings")).font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($settingsTitleFocused)
                Spacer()
                Button { store.settingsPresented = false } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(showsModelChoices || addingConnection || feedbackPresented ? nil : .cancelAction)
                .accessibilityLabel(store.ui("关闭设置", "Close Settings")).accessibilityIdentifier("settings-panel-close")
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .disabled(feedbackPresented).accessibilityHidden(feedbackPresented)
            Divider().overlay(WeiBeiTheme.hairline.opacity(0.55))
            SettingsView(showsModelChoices: $showsModelChoices, addingConnection: $addingConnection, feedbackPresented: $feedbackPresented)
        }
        .frame(width: min(WeiBeiSettingsLayout.initialSize.width, availableSize.width - 32),
               height: min(WeiBeiSettingsLayout.initialSize.height, availableSize.height - 32))
        .foregroundStyle(WeiBeiTheme.ink)
        .background {
            if store.appearanceMode.isGlass {
                Color(weiBeiNativeColor: WeiBeiNativePalette.glassBaseTint(for: store.appearanceMode)).background(.regularMaterial)
            } else { WeiBeiTheme.paper }
        }
        .clipShape(shape)
        .overlay { shape.stroke(WeiBeiTheme.hairline.opacity(0.65), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.2), radius: 24, y: 8)
#if targetEnvironment(macCatalyst) && WEIBEI_ACCEPTANCE_CHECKS
        .background(SettingsPanelViewportProbe())
#endif
        .disabled(addingConnection || showsModelChoices)
        .accessibilityHidden(showsModelChoices || addingConnection)
        .frame(width: availableSize.width, height: availableSize.height)
        .overlay {
            if addingConnection {
                ZStack {
                    Color.black.opacity(0.16).ignoresSafeArea().onTapGesture { addingConnection = false }.accessibilityHidden(true)
                    AgentConnectionSetupView(isAdding: true, onConnected: { addingConnection = false }, onCancel: { addingConnection = false })
                        .accessibilityAddTraits(.isModal)
                        .frame(maxWidth: 400)
                        .frame(height: min(360, max(1, availableSize.height - 32)), alignment: .top)
                        .padding(16)
                }
                .transition(.opacity)
            }
        }
        .animation(WeiBeiMotion.visibility(addingConnection, size: .small), value: addingConnection)
        .overlayPreferenceValue(ModelChoiceAnchor.self) { source in
            if showsModelChoices, let source {
                GeometryReader { geometry in
                    Button { showsModelChoices = false } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(store.ui("关闭模型选择", "Close model choices"))
                    .accessibilitySortPriority(-1)
                    ConnectionModelPanel(anchor: geometry[source.bounds], viewport: geometry.size, refresh: source.refresh)
                        .accessibilityAddTraits(.isModal)
                }
            }
        }
        // The workspace is hidden while settings is open. A window-level choice
        // panel is a sibling of this view and must remain reachable above it.
        .weiBeiChoicePanelHost()
        .onAppear { if store.settingsConnectionSetup == nil { settingsTitleFocused = true } }
        .preferredColorScheme(store.appearanceMode.colorScheme)
        .weiBeiOnExitCommand {
            if feedbackPresented { feedbackPresented = false }
            else if addingConnection { addingConnection = false }
            else if showsModelChoices { showsModelChoices = false } else { store.settingsPresented = false }
        }
    }
}

#if targetEnvironment(macCatalyst) && WEIBEI_ACCEPTANCE_CHECKS
private struct SettingsPanelViewportProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.accessibilityIdentifier = "settings-panel-viewport"
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}
#endif

/// Only the user-entered text and the optional, visible version line leave the client.
struct FeedbackDraft: Equatable {
    var title = "", body = "", includeVersion = true
    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedBody: String { body.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSubmit: Bool { !trimmedTitle.isEmpty && !trimmedBody.isEmpty }
    var isEmpty: Bool { trimmedTitle.isEmpty && trimmedBody.isEmpty }

    func report(version: String) -> String {
        let parts = [trimmedBody, includeVersion ? version : ""]
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func clipboardText(version: String) -> String {
        [trimmedTitle, report(version: version)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct SettingsView: View {
    @Binding var showsModelChoices: Bool
    @Binding var addingConnection: Bool
    @Binding var feedbackPresented: Bool
    @FocusState private var feedbackFocus: FeedbackFocus?
    @AccessibilityFocusState private var feedbackAccessibilityFocus: FeedbackFocus?
    private enum FeedbackFocus { case button, title, body }
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject private var updateService: WeiBeiUpdateService
    var translationPreferences = ReaderTranslationPreferences()
    @State var showsTranslationConnections = false
    @StateObject var oauthService = AgentAccountService.shared
    private struct FeedbackState {
        var draft = FeedbackDraft()
        var openingID: UUID? = nil, status: String? = nil
        var busy: Bool { openingID != nil }
        var confirmDiscard = false
    }
    private struct MigrationState {
        var pendingDestination: URL? = nil, error: String? = nil, success: String? = nil, isMigrating = false
    }
    private struct ShortcutState {
        var recordingID: AppShortcutID? = nil, monitor: Any? = nil, status: (text: String, isWarning: Bool)? = nil
    }

    @AppStorage(CourseCardPalette.preferenceKey) private var courseCardSaturation = CourseCardPalette.defaultSaturation
    @AppStorage("lastSettingsSection") private var lastSection = SettingsSection.agent
    @State private var selectedSection: SettingsSection = .agent
    @State private var showsAccentPalette = false
    @State private var shortcut = ShortcutState()
    @State private var feedback = FeedbackState()
    @State private var migration = MigrationState()

    private var buildInfo: WeiBeiAppBuildInfo { .current() }
    var activeCredentialProviderID: String { AgentProviderReadiness.activeCredentialProviderID(for: store) }
    private var catalogRefreshKey: String {
        "\(store.activeAgentProfileID.uuidString)|\(store.agentProviderID.rawValue)|\(store.agentAuthMethod.rawValue)|\(store.agentBaseURL)"
    }

    var body: some View {
        HStack(spacing: 0) {
            settingsSidebar
            Divider().overlay(WeiBeiTheme.hairline.opacity(0.55))
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedSection {
                        case .agent: agentSettingsContent()
                        case .interface: interfaceSettings
                        case .shortcuts: shortcutSettings
                        case .about: aboutSettings
                        }
                    }.padding(.horizontal, 28).padding(.top, 28).padding(.bottom, 32)
                }.id(selectedSection).frame(maxWidth: .infinity, maxHeight: .infinity).background(WeiBeiTheme.paper)
                .task(id: selectedSection) {
                    if selectedSection == .agent && store.settingsConnectionSetup == .translation {
                        proxy.scrollTo(WorkspaceStore.ConnectionSetupStep.translation, anchor: .center)
                    }
                }
            }
        }
        .disabled(feedbackPresented).accessibilityHidden(feedbackPresented)
        .overlay {
            if feedbackPresented {
                ZStack {
                    Rectangle().fill(.thinMaterial).opacity(0.08).background(WeiBeiTheme.chrome.opacity(0.18))
                        .onTapGesture(perform: dismissFeedback).accessibilityHidden(true)
                    feedbackSheet.transition(WeiBeiTransition.floating)
                        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                        .onAppear {
                            let first: FeedbackFocus = feedback.draft.trimmedTitle.isEmpty ? .title : .body
                            feedbackFocus = first
                            feedbackAccessibilityFocus = first
                        }
                }.transition(.opacity)
            }
        }
        .animation(WeiBeiMotion.visibility(feedbackPresented, size: .medium), value: feedbackPresented)
        .weiBeiFadeWhenReducingMotion(feedbackPresented)
#if targetEnvironment(macCatalyst)
        .background {
            if let id = shortcut.recordingID { CatalystShortcutRecorder(onChord: { applyRecordedShortcut(id, chord: $0) }, onCancel: stopShortcutRecording) }
        }
#endif
        .foregroundStyle(WeiBeiTheme.ink).modifier(WeiBeiAppearanceTransition(mode: store.appearanceMode))
        .onAppear {
            selectedSection = store.settingsConnectionSetup == nil ? lastSection : .agent
            feedback.draft = store.feedbackDraft
            reloadOAuthAndModels()
        }
        .onDisappear { store.feedbackDraft = feedback.draft }
        .onChange(of: feedbackPresented) { _, presented in
            guard !presented else { return }
            feedback.openingID = nil
            feedbackFocus = .button
            feedbackAccessibilityFocus = .button
        }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentOAuthDidSucceed)) { _ in reloadOAuthAndModels() }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentCredentialsDidChange)) { note in
            if note.userInfo?["provider"] as? String == activeCredentialProviderID { reloadOAuthAndModels() }
        }
        .onChange(of: catalogRefreshKey) { _, _ in refreshActiveModelCatalog() }
    }

    private func dismissFeedback() { withAnimation(WeiBeiMotion.visibility(false, size: .medium)) { feedbackPresented = false } }
    private func reloadOAuthAndModels() {
        oauthService.refreshCatalog()
        refreshActiveModelCatalog()
    }
    private func refreshActiveModelCatalog() {
        oauthService.refreshModels(provider: store.agentProviderID, baseURL: store.agentBaseURL, authMethod: store.agentAuthMethod)
    }

    private enum SettingsSection: String, CaseIterable, Identifiable {
        case interface, agent, shortcuts, about
        var id: String { rawValue }
        @MainActor func meta(_ store: WorkspaceStore) -> (icon: String, title: String) {
            switch self {
            case .interface: ("slider.horizontal.3", store.ui("界面", "Interface"))
            case .agent: ("text.bubble", store.ui("对话", "Chat"))
            case .shortcuts: ("command", store.ui("快捷键", "Shortcuts"))
            case .about: ("info.circle", store.ui("关于", "About"))
            }
        }
    }

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    let active = selectedSection == section, meta = section.meta(store)
                    Button { withAnimation(WeiBeiMotion.feedback) { lastSection = section; selectedSection = section } } label: {
                        HStack(spacing: 10) {
                            Image(systemName: meta.icon).weiBeiText(13, weight: .semibold).frame(width: 18)
                            Text(meta.title).font(.system(size: 13, weight: active ? .semibold : .medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(active ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk)
                        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).contentShape(Rectangle())
                        .overlay(alignment: .leading) {
                            Rectangle().fill(active ? WeiBeiTheme.accent.opacity(0.82) : .clear).frame(width: 2, height: 16).padding(.leading, 1)
                        }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : []).accessibilityLabel(Text(meta.title)).accessibilityIdentifier("settings-section-\(section.rawValue)")
                }
            }
            .padding(.horizontal, 12).padding(.top, 10)
            Spacer()
        }
        .frame(width: 200).background(WeiBeiTheme.paper)
    }

    // MARK: - Interface

    private func menuRow<Option: CaseIterable & Identifiable>(
        _ title: String, detail: String = "", divider: Bool = true, selected: String,
        options: Option.Type = Option.self, label: @escaping (Option) -> String, select: @escaping (Option) -> Void
    ) -> some View {
        settingsRow(title: title, detail: detail, showsBottomDivider: divider) {
            compactMenu(selected) { ForEach(Array(Option.allCases)) { opt in Button(label(opt)) { select(opt) } } }
        }
    }

    private func switchRow(_ title: String, detail: String = "", divider: Bool = true, get: @escaping () -> Bool, set: @escaping (Bool) -> Void, a11y: String) -> some View {
        settingsRow(title: title, detail: detail, showsBottomDivider: divider) {
            settingsSwitch(isOn: Binding(get: get, set: set), accessibilityLabel: a11y)
        }
    }

    private var interfaceSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsGroup("") {
                menuRow(store.ui("语言", "Language"), divider: false, selected: store.interfaceLanguage.nativeName,
                        options: WeiBeiInterfaceLanguage.self, label: \.nativeName) { lang in
                    withAnimation(WeiBeiMotion.appearance) { store.setInterfaceLanguage(lang) }
                }
            }
            settingsGroup(store.ui("主题", "Theme")) {
                menuRow(store.ui("外观", "Appearance"), selected: store.appearancePreference.label(ui: store.ui),
                        options: WeiBeiAppearancePreference.self, label: { $0.label(ui: store.ui) }) { store.appearancePreference = $0 }
                VStack(spacing: 0) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], alignment: .leading, spacing: 12) {
                        ForEach(WeiBeiAppearanceStyle.allCases) { stylePreviewCard($0) }
                    }
                    .drawingGroup().padding(.vertical, 12)
                    if store.appearanceMode.isGlass {
                        settingsRow(title: store.ui("玻璃浓度", "Glass intensity")) {
                            Slider(value: Binding(get: { store.glassIntensity }, set: { store.glassIntensity = $0 }),
                                   in: 0...1, onEditingChanged: { if !$0 { store.persistGlassIntensity() } })
                                .tint(WeiBeiTheme.accent).frame(width: 170)
                        }
                    }
                    accentSettings
                    courseCardAppearance
                }
                .frame(maxWidth: 428)
            }
            settingsGroup(store.ui("动态效果", "Motion")) {
                menuRow(store.ui("模式", "Mode"), detail: store.ui("完整动态效果会覆盖系统的减少动态设置", "Full motion overrides the system reduce-motion switch"),
                        divider: false, selected: store.motionPreference.label(language: store.interfaceLanguage),
                        options: WeiBeiMotionPreference.self, label: { $0.label(language: store.interfaceLanguage) }) { store.setMotionPreference($0) }
            }
            settingsGroup(store.ui("偏好", "Preferences")) {
                settingsRow(title: store.ui("界面文字大小", "Interface Text Size"), detail: store.ui("笔记正文同步缩放", "Note content follows"), showsBottomDivider: false) {
                    let scale = store.interfaceTextScale
                    HStack(spacing: 4) {
                        Button { if let smaller = scale.nextSmaller { store.setInterfaceTextScale(smaller) } } label: { Image(systemName: "minus") }
                            .buttonStyle(WeiBeiIconButtonStyle(size: 28)).disabled(scale.nextSmaller == nil).accessibilityLabel(store.ui("缩小字号", "Decrease text size"))
                        Button { store.setInterfaceTextScale(.standard) } label: {
                            Text("\(Int((scale.multiplier * 100).rounded()))%").monospacedDigit().frame(minWidth: 44)
                        }.buttonStyle(.plain).help(store.ui("恢复标准字号", "Reset to standard size"))
                            .accessibilityLabel(store.ui("恢复标准字号", "Reset to standard size")).accessibilityValue(scale.label(language: store.interfaceLanguage))
                        Button { if let larger = scale.nextLarger { store.setInterfaceTextScale(larger) } } label: { Image(systemName: "plus") }
                            .buttonStyle(WeiBeiIconButtonStyle(size: 28)).disabled(scale.nextLarger == nil).accessibilityLabel(store.ui("放大字号", "Increase text size")).accessibilityIdentifier("settings-text-larger")
                    }.weiBeiText(13, weight: .medium)
                }
                switchRow(store.ui("今日一句", "Today's line"), divider: store.showDailyInspiration,
                          get: { store.showDailyInspiration }, set: { store.setDailyInspirationEnabled($0) },
                          a11y: store.ui("显示今日一句", "Show today's line"))
                if store.showDailyInspiration {
                    switchRow(store.ui("以底纹呈现", "As paper watermark"),
                              detail: store.ui("开：句子化作纸面淡墨，点击换句；关：句子成块展示，悬停看出处。",
                                               "On: the line becomes faint ink in the paper. Off: shown as a block with credit on hover."),
                              divider: false, get: { store.inspirationAsWatermark }, set: { store.setInspirationAsWatermark($0) },
                              a11y: store.ui("今日一句以底纹呈现", "Show today's line as paper watermark"))
                }
            }
            libraryLocationSettings
        }
    }

    private var courseCardAppearance: some View {
        let label = store.ui("课程卡片饱和度", "Course Card Saturation")
        return VStack(spacing: 8) {
            settingsRow(title: label, showsBottomDivider: false) {
                HStack {
                    Button(store.ui("恢复默认", "Restore Default")) { courseCardSaturation = CourseCardPalette.defaultSaturation }
                        .buttonStyle(WeiBeiTextActionButtonStyle(neutralHoverWhenInactive: true))
                        .disabled(courseCardSaturation == CourseCardPalette.defaultSaturation)
                    Slider(value: $courseCardSaturation, in: 0...1)
                        .tint(WeiBeiTheme.accent).frame(width: 120)
                        .accessibilityLabel(label).accessibilityIdentifier("settings-course-card-saturation")
                }
            }
            HStack(spacing: 5) {
                ForEach(CourseCardPalette.colors.indices, id: \.self) { index in
                    CourseCardSurface(color: index, mode: store.appearanceMode, saturation: courseCardSaturation, cornerRadius: 4)
                        .frame(height: 17)
                }
            }.accessibilityHidden(true)
        }.padding(.bottom, 10)
    }

    private var accentSettings: some View {
        let hex = WeiBeiAccentColor(platformColor: WeiBeiNativePalette.accent())?.hex ?? ""
        return VStack(spacing: 0) {
            settingsRow(title: store.ui("强调色", "Accent Color"), showsBottomDivider: false) {
                HStack(spacing: 10) {
                    Button(store.ui("恢复默认", "Restore Default")) { store.accentPreference = .themeDefault }
                        .buttonStyle(WeiBeiTextActionButtonStyle(neutralHoverWhenInactive: true, idleOpacity: 0))
                        .disabled(store.accentPreference == .themeDefault)
                    Button { withAnimation(WeiBeiMotion.visibility(!showsAccentPalette)) { showsAccentPalette.toggle() } } label: {
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 3).fill(WeiBeiTheme.accent).frame(width: 20, height: 13)
                            Text(store.accentPreference.direction.label(ui: store.ui)).font(.system(size: 13, weight: .semibold))
                            Image(systemName: showsAccentPalette ? "chevron.up" : "chevron.down").weiBeiText(9.5, weight: .semibold)
                        }
                        .settingsControlPill()
                    }
                    .buttonStyle(.plain).accessibilityLabel(store.ui("选择强调色", "Choose Accent Color"))
                    .accessibilityValue("\(store.accentPreference.direction.label(ui: store.ui)) · \(hex)").accessibilityIdentifier("settings-accent-color")
                }
            }
            if showsAccentPalette {
                VStack(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { accentSwatches }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 4) { accentSwatches }
                    }
                    HStack(spacing: 10) {
                        Text(store.ui("更深", "Deeper")).fixedSize()
                        AccentBrightnessControl(
                            baseColor: store.accentPreference.direction.color(for: store.appearanceMode),
                            appearanceMode: store.appearanceMode, label: store.ui("微调强调色明暗", "Fine-tune Accent Brightness"),
                            brightness: Binding(get: { store.accentPreference.brightness }, set: { store.accentPreference.brightness = $0 })
                        )
                        Text(store.ui("更浅", "Lighter")).fixedSize()
                    }
                    .font(.system(size: 12)).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
                .padding(.top, 2).padding(.bottom, 12).transition(.opacity)
            }
        }
    }

    private var accentSwatches: some View {
        ForEach(WeiBeiAccentDirection.allCases, id: \.self) { direction in
            let selected = store.accentPreference.direction == direction, label = direction.label(ui: store.ui)
            let color = direction.color(for: store.appearanceMode).adjustedBrightness(selected ? store.accentPreference.brightness : 0, for: store.appearanceMode)
            Button { if !selected { store.accentPreference = WeiBeiAccentPreference(direction: direction) } } label: {
                Circle().fill(Color(weiBeiNativeColor: color.platformColor)).frame(width: 24, height: 24)
                    .overlay { if selected { Image(systemName: "checkmark").weiBeiText(11, weight: .semibold).foregroundStyle(Color(weiBeiNativeColor: color.contrastingForeground)) } }
                    .padding(2)
                    .overlay { Circle().strokeBorder(selected ? WeiBeiTheme.ink : WeiBeiTheme.hairline, lineWidth: 1) }
                    .animation(WeiBeiMotion.feedback, value: selected)
                    .frame(maxWidth: .infinity, minHeight: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityValue(color.hex)
            .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("settings-accent-swatch-\(direction.rawValue)")
        }
    }

    private var libraryLocationSettings: some View {
        settingsGroup(store.ui("资料库", "Library")) {
            settingsRow(title: store.ui("位置", "Location"), detail: store.courseLibraryRootPath ?? store.ui("尚未建立", "Not created yet"), showsBottomDivider: false) {
                Button(store.needsInitialLibrarySetup ? store.ui("建立…", "Create…") : store.ui("更改…", "Change…")) {
                    Task {
                        (migration.error, migration.success) = (nil, nil)
                        if let url = await LibraryPlacementPicker.selectLocation(for: store) { migration.pendingDestination = url.standardizedFileURL }
                    }
                }
                .disabled(migration.isMigrating)
            }
            if migration.pendingDestination != nil || migration.isMigrating || store.libraryMigrationProgress != nil || migration.error != nil || migration.success != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let destination = migration.pendingDestination {
                        Text(store.needsInitialLibrarySetup
                            ? store.ui("在 \(destination.path) 建立资料库", "Create a library at \(destination.path)")
                            : store.ui("从 \(store.courseLibraryRootPath ?? "—") 迁移到 \(destination.path)", "Move from \(store.courseLibraryRootPath ?? "—") to \(destination.path)"))
                            .foregroundStyle(WeiBeiTheme.ink).fixedSize(horizontal: false, vertical: true)
                        if Self.isCloudSyncPath(destination) {
                            Text(store.ui("目标位于 iCloud 或网盘同步目录，可能出现文件未下载或同步冲突。", "The destination is inside an iCloud or cloud-sync folder; files may be evicted or conflict."))
                                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 10) {
                            Button(store.needsInitialLibrarySetup ? store.ui("建立资料库", "Create Library") : store.ui("开始迁移", "Start Migration")) { confirmMigration(to: destination) }
                                .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary))
                            Button(store.ui("取消", "Cancel")) { migration.pendingDestination = nil }.buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary))
                        }
                    }
                    if let progress = store.libraryMigrationProgress {
                        LibraryMigrationStatus(phase: progress)
                    } else if migration.isMigrating {
                        ProgressView().progressViewStyle(.linear)
                        Text(store.ui("正在设置资料库位置…", "Setting up the library location…")).foregroundStyle(WeiBeiTheme.secondaryInk)
                    }
                    if let text = migration.error ?? migration.success {
                        Text(text).foregroundStyle(migration.error != nil ? Color.red : WeiBeiTheme.accent).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.system(size: 12)).padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
        .disabled(migration.isMigrating || store.libraryLocationBusy)
    }

    private func confirmMigration(to destination: URL) {
        guard !store.libraryLocationBusy else { return }
        let isInitial = store.needsInitialLibrarySetup
        migration = MigrationState(isMigrating: true)
        Task { @MainActor in
            do {
                let root = try await store.placeLibrary(at: destination)
                migration.success = isInitial ? store.ui("资料库已建立在 \(root.path)", "Library created at \(root.path)") : store.ui("已迁移到 \(root.path)", "Moved to \(root.path)")
            } catch CourseProjectRootError.destinationIsLibrary {
                migration.error = store.ui("所选位置已经是一个魏碑资料库，请选择其他位置。", "That location is already a WeiBei library. Choose a different location.")
            } catch {
                store.recordCourseLibraryUIFailure(error, operation: "settings_library_migration", path: destination)
                migration.error = isInitial ? store.librarySetupFailureMessage(error) : Self.libraryMigrationFailureText(store: store, error: error)
            }
            migration.isMigrating = false
        }
    }

    static func libraryMigrationFailureText(store: WorkspaceStore, error: Error) -> String {
        let reason = (error as? CourseProjectRootError)?.userFacingDescription(language: store.interfaceLanguage) ?? error.localizedDescription
        if case CourseProjectRootError.migrationRecoveryRequired = error { return reason }
        return store.ui("迁移未完成，当前资料库为 \(store.courseLibraryRootPath ?? "—")。\n\(reason)",
                        "Migration incomplete. Current library: \(store.courseLibraryRootPath ?? "—").\n\(reason)")
    }

    static func isCloudSyncPath(_ url: URL) -> Bool {
        ["Library/Mobile Documents", "com~apple~CloudDocs", "Dropbox", "Google Drive", "OneDrive", "坚果云", "iCloud"].contains { url.path.contains($0) }
    }

    private func stylePreviewCard(_ style: WeiBeiAppearanceStyle) -> some View {
        let selected = style == store.appearanceStyle, shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { store.appearanceStyle = style } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        WeiBeiThemeLayoutPreview(mode: style.lightMode).mask(alignment: .leading) { Rectangle().scaleEffect(x: 0.5, anchor: .leading) }
                        WeiBeiThemeLayoutPreview(mode: style.darkMode).mask(alignment: .trailing) { Rectangle().scaleEffect(x: 0.5, anchor: .trailing) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 130).clipShape(shape)
                    .overlay { shape.stroke(selected ? WeiBeiTheme.accent.opacity(0.90) : WeiBeiTheme.hairline.opacity(0.42), lineWidth: selected ? 1.5 : 1) }
                    if selected { Image(systemName: "checkmark.circle.fill").weiBeiText(11, weight: .semibold).foregroundStyle(WeiBeiTheme.accent).padding(4) }
                }
                Text(style.label(ui: store.ui)).weiBeiText(11.5, weight: selected ? .semibold : .medium)
                    .foregroundStyle(selected ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk).lineLimit(1)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(style.label(ui: store.ui))).accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Shortcuts

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.ui("点按按键后输入新组合。Esc 取消，右键恢复默认。", "Click a key, then press a new chord. Esc cancels; right-click resets."))
                .font(.system(size: 12)).foregroundStyle(WeiBeiTheme.tertiaryInk).padding(.horizontal, 2)
            if let message = shortcut.status?.text ?? storedShortcutWarning, !message.isEmpty {
                Text(message).font(.system(size: 12))
                    .foregroundStyle((shortcut.status?.isWarning == false ? WeiBeiTheme.accent : WeiBeiTheme.failure).opacity(0.90)).padding(.horizontal, 2)
            }
            ForEach(AppShortcutGroup.allCases) { group in
                let items = group.shortcuts
                settingsGroup(group.title(language: store.interfaceLanguage)) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, id in
                        settingsRow(title: id.title(language: store.interfaceLanguage), showsBottomDivider: index < items.count - 1) { shortcutKeyChip(id) }
                    }
                }
            }
            Button(store.ui("全部恢复默认", "Reset All to Defaults")) {
                stopShortcutRecording()
                store.resetAllShortcuts()
                shortcut.status = (store.ui("已恢复全部默认快捷键。", "All shortcuts restored to defaults."), false)
            }.buttonStyle(WeiBeiTextActionButtonStyle()).padding(.top, 2)
        }.onDisappear { stopShortcutRecording() }
    }

    private var storedShortcutWarning: String? {
        for id in AppShortcutID.allCases {
            guard let chord = store.customShortcutOverrides[id] else { continue }
            let name = id.title(language: store.interfaceLanguage)
            if AppShortcutCatalog.isReservedTextEditingChord(chord) {
                return store.ui("已保留「\(name)」的旧设置，但 \(chord.display) 由系统或固定功能使用，原组合不执行。",
                                "The saved setting for “\(name)” is preserved, but \(chord.display) is reserved by a built-in command and will not run.")
            }
            if let conflict = AppShortcutCatalog.conflict(for: chord, excluding: id, overrides: store.customShortcutOverrides) {
                let other = conflict.title(language: store.interfaceLanguage)
                return store.ui("已保留原设置；「\(name)」与「\(other)」冲突，请改其中一项。",
                                "Saved settings are preserved; “\(name)” conflicts with “\(other)”. Rebind one of them.")
            }
        }
        return nil
    }

    private func shortcutKeyChip(_ id: AppShortcutID) -> some View {
        let recording = shortcut.recordingID == id, shape = RoundedRectangle(cornerRadius: 4)
        return Button { beginShortcutRecording(id) } label: {
            Text(recording ? store.ui("按下…", "Press…") : store.chord(for: id).display)
                .weiBeiText(12, weight: .semibold, design: .monospaced)
                .foregroundStyle(recording ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
                .padding(.horizontal, 7).frame(height: 22)
                .background(recording ? WeiBeiTheme.accent.opacity(0.10) : WeiBeiTheme.paperInset.opacity(0.45), in: shape)
                .overlay { shape.stroke(recording ? WeiBeiTheme.accent.opacity(0.55) : WeiBeiTheme.hairline.opacity(0.36), lineWidth: 1) }
        }
        .buttonStyle(.plain).help(store.ui("点按后按下新组合；右键恢复默认", "Click then press a new chord; right-click to reset"))
        .contextMenu {
            Button(store.ui("恢复默认", "Reset to Default")) {
                stopShortcutRecording()
                shortcut.status = store.resetShortcut(id) ? nil : (store.ui("默认组合正被其他动作使用，请先改掉冲突项。", "The default chord is used by another action. Rebind that action first."), true)
            }
        }
    }

    private func beginShortcutRecording(_ id: AppShortcutID) {
        if shortcut.recordingID == id { return stopShortcutRecording() }
        stopShortcutRecording()
        (shortcut.recordingID, shortcut.status) = (id, nil)
#if !targetEnvironment(macCatalyst)
        shortcut.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                DispatchQueue.main.async { stopShortcutRecording() }
                return nil
            }
            guard let chord = AppShortcutChord.from(event: event) else { return event }
            DispatchQueue.main.async { applyRecordedShortcut(id, chord: chord) }
            return nil
        }
#endif
    }

    private func applyRecordedShortcut(_ id: AppShortcutID, chord: AppShortcutChord) {
        defer { stopShortcutRecording() }
        guard AppShortcutCatalog.acceptsRecording(chord) else {
            return shortcut.status = (store.ui("系统和内置功能的快捷键不能占用，并且组合里要有 ⌘、⌃ 或 ⌥。", "System and built-in shortcuts stay reserved, and the shortcut needs ⌘, ⌃, or ⌥."), true)
        }
        if let conflict = AppShortcutCatalog.conflict(for: chord, excluding: id, overrides: store.customShortcutOverrides) {
            let name = conflict.title(language: store.interfaceLanguage)
            return shortcut.status = (store.ui("未改绑；与「\(name)」冲突。", "Not saved; conflicts with “\(name)”."), true)
        }
        store.setShortcut(id, chord: chord)
        shortcut.status = nil
    }

    private func stopShortcutRecording() {
#if !targetEnvironment(macCatalyst)
        if let monitor = shortcut.monitor { NSEvent.removeMonitor(monitor) }
#endif
        (shortcut.monitor, shortcut.recordingID) = (nil, nil)
    }

    // MARK: - About & Feedback

    private var aboutSettings: some View {
        let updateLabel: String = if updateService.availableUpdate != nil {
            updateService.actionLabel(english: store.interfaceLanguage == .english)
        } else {
            switch updateService.status {
            case .upToDate: store.ui("已是最新", "Up to Date")
            case .failed: store.ui("重新检查", "Try Again")
            default: store.ui("检查更新", "Check for Updates")
            }
        }
        return VStack(alignment: .leading, spacing: 20) {
            settingsGroup(store.ui("版本", "Version")) {
                settingsRow(title: buildInfo.displayLine, showsBottomDivider: updateService.availableUpdate != nil) {
                    Button {
                        if updateService.availableUpdate == nil { updateService.checkForUpdates() } else { updateService.installAvailableUpdate() }
                    } label: {
                        if updateService.isBusy { ProgressView().controlSize(.mini) } else { Text(updateLabel) }
                    }.buttonStyle(WeiBeiTextActionButtonStyle(active: updateService.status != .upToDate)).disabled(updateService.isBusy)
                }
                if let update = updateService.availableUpdate {
                    let lines = update.releaseNotesLines.map(WeiBeiAvailableUpdate.displayText)
                    settingsRow(title: store.ui("新版本 \(update.version)", "New Version \(update.version)"),
                                detail: lines.isEmpty ? store.ui("暂无更新说明。", "Release notes are unavailable.") : lines.joined(separator: "\n"),
                                showsBottomDivider: false) {}
                }
            }
            settingsGroup(store.ui("反馈", "Feedback")) {
                settingsRow(title: store.ui("提交反馈", "Send Feedback"), showsBottomDivider: false) {
                    Button(feedback.draft.isEmpty ? store.ui("写反馈…", "Write…") : store.ui("继续写反馈…", "Resume Draft…")) {
                        feedback.status = nil
                        feedbackPresented = true
                    }
                    .buttonStyle(WeiBeiTextActionButtonStyle(active: true)).accessibilityIdentifier("settings-feedback")
                    .focused($feedbackFocus, equals: .button).accessibilityFocused($feedbackAccessibilityFocus, equals: .button)
                }
            }
            if case .failed = updateService.status {
                Text(updateService.errorDescription ?? store.ui("更新失败，请重试。", "Update failed. Please try again."))
                    .font(.system(size: 12)).foregroundStyle(WeiBeiTheme.tertiaryInk).padding(.horizontal, 4)
            }
        }
    }

    private var reportVersion: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "魏碑 \(buildInfo.diagnosticLine) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private var feedbackSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(store.ui("反馈草稿", "Feedback Draft")).weiBeiText(16, weight: .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: dismissFeedback) {
                    Image(systemName: "xmark").frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityIdentifier("feedback-close")
                .accessibilityLabel(store.ui("关闭并保留草稿", "Close and keep draft"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("", text: $feedback.draft.title, prompt: Text(store.ui("标题", "Title")).foregroundStyle(WeiBeiTheme.placeholderInk))
                        .textFieldStyle(.plain).weiBeiText(13).foregroundColor(WeiBeiTheme.ink).weibeiInputSurface(active: true, height: 34)
                        .accessibilityLabel(store.ui("标题", "Title")).accessibilityIdentifier("feedback-title")
                        .focused($feedbackFocus, equals: .title).accessibilityFocused($feedbackAccessibilityFocus, equals: .title)
                        .onSubmit { feedbackFocus = .body }
                    ZStack(alignment: .topLeading) {
                        if feedback.draft.trimmedBody.isEmpty {
                            Text(store.ui("发生了什么？如何复现？", "What happened? How can we reproduce it?"))
                                .weiBeiText(13).foregroundStyle(WeiBeiTheme.placeholderInk).padding(10).allowsHitTesting(false).accessibilityHidden(true)
                        }
                        TextEditor(text: $feedback.draft.body).weiBeiText(13).foregroundColor(WeiBeiTheme.ink).scrollContentBackground(.hidden)
                            .frame(height: 156).padding(6).accessibilityLabel(store.ui("反馈内容", "Report")).accessibilityIdentifier("feedback-body")
                            .focused($feedbackFocus, equals: .body).accessibilityFocused($feedbackAccessibilityFocus, equals: .body)
                    }
                    .background(WeiBeiTheme.paper.opacity(0.6)).clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(WeiBeiTheme.hairline.opacity(0.48), lineWidth: 1) }
                    Toggle(isOn: $feedback.draft.includeVersion) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.ui("附上版本信息", "Include version information")).weiBeiText(12, weight: .medium)
                            Text(reportVersion).weiBeiText(11).textSelection(.enabled).foregroundStyle(WeiBeiTheme.secondaryInk)
                        }
                    }.toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("feedback-version")
                    Text(store.ui("关闭后草稿保留到退出魏碑。打开 GitHub 会把上述内容传给 GitHub，请先删去隐私信息，再在浏览器里确认提交。",
                                  "Your draft stays here until you quit. Opening GitHub shares this content with GitHub. Remove private details first, then confirm submission in the browser."))
                        .weiBeiText(11.5).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    if let status = feedback.status {
                        Text(status).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(2)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 366)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { discardFeedbackButton; Spacer(minLength: 4); feedbackActions }
                VStack(alignment: .leading, spacing: 10) { feedbackActions; discardFeedbackButton }
            }
        }
        .onChange(of: feedback.draft) { _, _ in feedback.status = nil }
        .confirmationDialog(store.ui("放弃这份反馈草稿？", "Discard this draft?"), isPresented: $feedback.confirmDiscard, titleVisibility: .visible) {
            Button(store.ui("放弃草稿", "Discard Draft"), role: .destructive) {
                feedback = FeedbackState()
                store.feedbackDraft = FeedbackDraft()
                dismissFeedback()
            }
            Button(store.ui("保留", "Keep"), role: .cancel) {}
        }
        .padding(20).frame(maxWidth: 500).contentShape(Rectangle())
        .weibeiFloatingPanel(cornerRadius: 12, shadowOpacity: 0.16).preferredColorScheme(store.appearanceMode.colorScheme)
        .padding(16)
    }

    private var discardFeedbackButton: some View {
        Button(store.ui("放弃草稿", "Discard Draft")) { feedback.confirmDiscard = true }
            .buttonStyle(WeiBeiTextActionButtonStyle()).disabled(feedback.busy || feedback.draft.isEmpty)
    }

    private var feedbackActions: some View {
        HStack(spacing: 14) {
            Button(store.ui("复制报告", "Copy Report"), action: copyFeedback)
                .buttonStyle(WeiBeiTextActionButtonStyle()).disabled(feedback.draft.isEmpty).accessibilityIdentifier("feedback-copy")
            Button { Task { await submitFeedback() } } label: {
                if feedback.busy { ProgressView().controlSize(.small) } else { Text(store.ui("在 GitHub 打开草稿", "Open Draft on GitHub")) }
            }
            .buttonStyle(WeiBeiTextActionButtonStyle(active: true)).disabled(feedback.busy || !feedback.draft.canSubmit)
        }
    }

    private func copyFeedback() {
        let report = feedback.draft.clipboardText(version: reportVersion)
#if targetEnvironment(macCatalyst)
        UIPasteboard.general.string = report
#else
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(report, forType: .string) else {
            feedback.status = store.ui("复制失败，草稿已保留。", "Copy failed. Your draft is still here.")
            return
        }
#endif
        feedback.status = store.ui("报告已复制", "Report copied")
    }

    @MainActor
    private func submitFeedback() async {
        guard !feedback.busy, feedback.draft.canSubmit else { return }
        let title = feedback.draft.trimmedTitle, fullBody = feedback.draft.report(version: reportVersion)
        let requestID = UUID()
        (feedback.openingID, feedback.status) = (requestID, store.ui("正在打开反馈页…", "Opening the feedback page…"))
        var opened = false
        if let url = WeiBeiFeedbackLink.prefilled(title: title, body: fullBody) {
#if targetEnvironment(macCatalyst)
            opened = await UIApplication.shared.open(url, options: [:])
#else
            opened = NSWorkspace.shared.open(url)
#endif
        }
        guard feedback.openingID == requestID else { return }
        feedback.openingID = nil
        feedback.status = opened
            ? store.ui("已打开 GitHub 草稿。请在浏览器里确认并发送。", "Your GitHub draft is open. Review and submit it in your browser.")
            : store.ui("未能打开反馈页。标题和说明已保留，可以重试。", "Couldn’t open the feedback page. Your title and report are still here. Try again.")
    }

    // MARK: - Shared builders

    func settingsSwitch(isOn: Binding<Bool>, accessibilityLabel: String) -> some View {
        Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).tint(WeiBeiTheme.accent).accessibilityLabel(Text(accessibilityLabel))
    }

    func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty { sectionTitle(title).padding(.bottom, 6) }
            VStack(spacing: 0, content: content)
        }
    }

    func settingsRow<Control: View>(
        title: String, detail: String = "", showsBottomDivider: Bool = true, @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(WeiBeiTheme.ink)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 12)).lineSpacing(2).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, detail.isEmpty ? 11 : 12)
        .overlay(alignment: .bottom) { if showsBottomDivider { Rectangle().fill(WeiBeiTheme.hairline.opacity(0.28)).frame(height: 1) } }
    }

    func compactMenu<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View { WeiBeiCompactMenu(title: title, content: content) }
    func sectionTitle(_ title: String) -> some View {
        Text(title).weiBeiBrandFont(language: store.interfaceLanguage, size: 12, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk)
    }
}

private struct AccentBrightnessControl: View {
    let baseColor: WeiBeiAccentColor, appearanceMode: WeiBeiAppearanceMode, label: String
    @Binding var brightness: Double
    private let thumbSize: CGFloat = 18
    private func color(_ value: Double) -> Color { Color(weiBeiNativeColor: baseColor.adjustedBrightness(value, for: appearanceMode).platformColor) }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - thumbSize), inset = (thumbSize / 2) / (travel + thumbSize)
            ZStack(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: [color(-1), color(0), color(1)], startPoint: UnitPoint(x: inset, y: 0.5), endPoint: UnitPoint(x: 1 - inset, y: 0.5))).frame(height: 12)
                Circle().fill(color(brightness)).overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                    .shadow(color: .black.opacity(0.22), radius: 2, y: 1).frame(width: thumbSize, height: thumbSize)
                    .offset(x: travel * CGFloat((brightness + 1) / 2))
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { brightness = min(1, max(-1, -1 + Double(($0.location.x - thumbSize / 2) / travel) * 2)) })
        }
        .frame(height: 28).focusable()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            brightness = min(1, max(-1, brightness + (press.key == .rightArrow ? 0.1 : -0.1)))
            return .handled
        }
        .accessibilityRepresentation { Slider(value: $brightness, in: -1...1, step: 0.1) { Text(label) }.accessibilityIdentifier("settings-accent-brightness") }
    }
}

private extension View {
    func settingsControlPill() -> some View {
        foregroundStyle(WeiBeiTheme.ink).padding(.horizontal, 9).frame(height: 26)
            .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.52), stroke: WeiBeiTheme.hairline.opacity(0.48), cornerRadius: 8)
    }
}

struct WeiBeiCompactMenu<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        Menu(content: content) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").weiBeiText(9.5, weight: .bold)
            }.settingsControlPill()
        }.buttonStyle(.plain).fixedSize(horizontal: true, vertical: true)
    }
}
