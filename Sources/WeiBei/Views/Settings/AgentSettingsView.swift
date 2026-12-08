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
        }
    }
}
