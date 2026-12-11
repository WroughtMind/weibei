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
                AgentConnectionCardsView(showsModelChoices: $showsModelChoices)
            }
            settingsRow(
                title: store.ui("预测下一条消息", "Predict next message"),
                detail: store.ui("输入框内显示建议，按 Tab 填入", "Show suggestions in the input box. Press Tab to insert.")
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
