import SwiftUI
import WeiBeiCore

extension SettingsView {
    @ViewBuilder
    func agentSettingsContent() -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let step = store.settingsConnectionSetup {
                AgentConnectionSetupView(
                    existingProfileID: step == .model ? store.activeAgentProfileID : nil,
                    replacementProfileID: store.activeAgentProfileID,
                    provider: store.agentProviderID, authMethod: store.agentAuthMethod, baseURL: store.agentBaseURL,
                    onConnected: { store.settingsPresented = false }, onCancel: { store.settingsPresented = false }
                )
                .frame(maxWidth: 460, alignment: .leading)
            } else {
                AgentConnectionCardsView()
            }
            let levels = store.agentReasoningLevels
            if !levels.isEmpty {
                let modeTitle = store.ui("推理模式", "Reasoning mode")
                settingsRow(title: modeTitle) {
                    Picker(modeTitle, selection: $store.agentReasoningMode) {
                        ForEach(AgentReasoningMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }.labelsHidden().pickerStyle(.menu)
                    .accessibilityIdentifier("agent-settings-reasoning-mode")
                }
                let mode = store.agentReasoningMode
                let effortTitle = store.ui("推理强度", "Reasoning effort")
                settingsRow(title: effortTitle) {
                    Picker(effortTitle, selection: Binding(
                        get: { store.agentReasoningEffort(for: mode) ?? mode.defaultEffort },
                        set: { store.agentReasoningMappings[store.agentReasoningMappingKey(mode)] = $0 }
                    )) {
                        ForEach(levels, id: \.self) { effort in
                            Text(AgentReasoningEffort.label(effort, language: store.interfaceLanguage)).tag(effort)
                        }
                    }.labelsHidden().pickerStyle(.menu)
                    .accessibilityIdentifier("agent-settings-reasoning-effort")
                }
            }
            settingsRow(
                title: store.ui("预测下一条消息", "Predict next message"),
                detail: store.ui("回复后在空输入框显示建议，按 Tab 填入草稿。", "Show a suggestion after a reply. Press Tab to add it to the draft.")
            ) {
                settingsSwitch(
                    isOn: $store.composerPredictionsEnabled,
                    accessibilityLabel: store.ui("预测下一条消息", "Predict next message")
                )
                .accessibilityIdentifier("agent-composer-predictions")
            }
            settingsGroup(store.ui("划词翻译", "Selection Translation")) {
                let languageTitle = store.ui("目标语言", "Target language")
                settingsRow(title: languageTitle) {
                    Picker(languageTitle, selection: translationPreferences.language) {
                        Text(store.ui("跟随界面语言", "Interface language")).tag("")
                        let saved = translationPreferences.language.wrappedValue
                        let choices = translationPreferences.choices
                        ForEach(choices + (!saved.isEmpty && !choices.contains(saved) ? [saved] : []), id: \.self) { id in
                            Text(Locale(identifier: id).localizedString(forIdentifier: id) ?? id).tag(id)
                        }
                    }.labelsHidden().pickerStyle(.menu)
                }
                let connectionTitle = store.ui("模型连接", "Model connection")
                settingsRow(title: connectionTitle, showsBottomDivider: false) {
                    Picker(connectionTitle, selection: translationPreferences.connection) {
                        Text(store.ui("当前模型连接", "Current model connection")).tag("")
                        ForEach(store.agentCredentialProfiles) { Text($0.name).tag($0.id.uuidString) }
                        let saved = translationPreferences.connection.wrappedValue
                        if !saved.isEmpty, !store.agentCredentialProfiles.contains(where: { $0.id.uuidString == saved }) {
                            Text(store.ui("连接不可用", "Connection unavailable")).tag(saved)
                        }
                    }.labelsHidden().pickerStyle(.menu)
                }
            }
        }
    }
}
