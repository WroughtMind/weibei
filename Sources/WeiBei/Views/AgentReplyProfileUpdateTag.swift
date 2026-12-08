import SwiftUI
import WeiBeiCore

struct AgentReplyProfileUpdateTag: View {
    @EnvironmentObject private var store: WorkspaceStore
    let update: AgentReplyProfileUpdate
    @State private var expanded = false

    private var summaryText: String {
        let text = update.texts.prefix(3).joined(separator: "；")
        return text.isEmpty ? store.ui("已记录掌握状态", "Mastery noted") : text
    }

    var body: some View {
        AgentReplyCollapsibleTag(
            icon: "person.text.rectangle", summary: summaryText,
            accessibilityIdentifier: "agent-profile-update-tag",
            expanded: $expanded
        ) {
            ForEach(Array(update.texts.enumerated()), id: \.offset) { _, text in
                Text(text).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(2)
            }
        }
    }
}
