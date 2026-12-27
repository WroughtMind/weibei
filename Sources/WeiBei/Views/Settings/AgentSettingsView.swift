import SwiftUI
import WeiBeiCore

extension SettingsView {
    @ViewBuilder
    func agentSettingsContent() -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let step = store.settingsConnectionSetup, step != .translation {
                AgentConnectionSetupView(
                    existingProfileID: step == .model ? store.activeAgentProfileID : nil,
                    replacementProfileID: store.activeAgentProfileID,
                    provider: store.agentProviderID, authMethod: store.agentAuthMethod, baseURL: store.agentBaseURL,
                    onConnected: { store.settingsPresented = false }, onCancel: { store.settingsPresented = false }
                )
                .frame(maxWidth: 460, alignment: .leading)
            } else {
                AgentConnectionCardsView(showsModelChoices: $showsModelChoices, addingConnection: $addingConnection)
            }
            settingsRow(
                title: store.ui("预测下一条消息", "Predict next message"),
                detail: store.ui("回答后会用当前模型和近期对话额外生成建议，可能产生用量。按 Tab 填入，由你发送。", "After a reply, the current model uses recent messages to suggest a follow-up. This may incur extra usage. Tab inserts it. You decide when to send.")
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
                    let current = store.ui("当前模型连接", "Current model connection")
                    let saved = translationPreferences.connection.wrappedValue
                    let profiles = store.agentCredentialProfiles
                    let currentOption = WeiBeiChoice(id: "", title: current, detail: store.modelName, icon: "arrow.triangle.2.circlepath")
                    let choices = [currentOption] + profiles.map {
                        WeiBeiChoice(id: $0.id.uuidString, title: $0.name, detail: $0.modelName, provider: $0.provider)
                    }
                    let unavailable = store.ui("连接不可用", "Connection unavailable")
                    let selectedTitle = choices.first(where: { $0.id == saved })?.title ?? unavailable
                    Button { showsTranslationConnections.toggle() } label: {
                        HStack { Text(selectedTitle).lineLimit(1); Image(systemName: "chevron.down").imageScale(.small) }
                    }.buttonStyle(WeiBeiTextActionButtonStyle()).accessibilityIdentifier("translation-connection")
                        .accessibilityLabel(connectionTitle).accessibilityValue(selectedTitle)
                        .weiBeiChoicePanel(isPresented: $showsTranslationConnections, width: 304) {
                            let options = choices.contains { $0.id == saved } ? choices : choices + [WeiBeiChoice(id: saved, title: unavailable, detail: saved, icon: "exclamationmark.circle")]
                            WeiBeiChoiceList(choices: options, selected: saved, search: store.ui("搜索模型连接", "Search connections")) {
                                translationPreferences.connection.wrappedValue = $0
                                showsTranslationConnections = false
                            }
                        }
                }
            }
            .id(WorkspaceStore.ConnectionSetupStep.translation)
        }
    }
}
