import SwiftUI
import WeiBeiCore

extension SettingsView {
    @ViewBuilder
    func agentSettingsContent() -> some View {
        VStack(alignment: .leading, spacing: 16) {
            AgentConnectionCardsView()
            if !store.agentReasoningLevels.isEmpty {
                ForEach(AgentReasoningMode.allCases, id: \.self) { mode in
                    settingsRow(title: mode.label, detail: store.ui("当前模型的推理强度", "Reasoning effort for this model")) {
                        compactMenu(AgentReasoningEffort.label(store.agentReasoningEffort(for: mode) ?? mode.defaultEffort, language: store.interfaceLanguage)) {
                            ForEach(store.agentReasoningLevels, id: \.self) { effort in
                                Button(AgentReasoningEffort.label(effort, language: store.interfaceLanguage)) {
                                    store.agentReasoningMappings[store.agentReasoningMappingKey(mode)] = effort
                                }
                            }
                        }
                    }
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
