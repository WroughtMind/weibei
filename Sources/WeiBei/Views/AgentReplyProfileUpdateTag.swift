import SwiftUI
import WeiBeiCore

struct AgentReplyProfileUpdateTag: View {
    @EnvironmentObject private var store: WorkspaceStore
    let courseID: UUID
    let update: AgentReplyProfileUpdate
    @State private var expanded = false

    private var summaryText: String {
        let text = update.summary.isEmpty ? update.texts.first ?? "" : update.summary
        return text.isEmpty ? store.ui("已记录掌握状态", "Mastery noted") : text
    }

    var body: some View {
        AgentReplyCollapsibleTag(
            icon: "person.text.rectangle", summary: summaryText,
            accessibilityIdentifier: "agent-profile-update-tag",
            accessibilityValue: store.ui(expanded ? "已展开" : "已收起", expanded ? "Expanded" : "Collapsed"),
            expanded: $expanded
        ) {
            ForEach(Array(update.texts.enumerated()), id: \.offset) { _, text in
                Text(text).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if store.course(withID: courseID) != nil {
                Button(store.ui("查看知识点与目标", "View concepts and goals")) {
                    store.showCourseMemory(.init(courseID: courseID, entryID: update.entryIDs.first, showsProfile: true))
                }
                .buttonStyle(WeiBeiTextActionButtonStyle()).accessibilityIdentifier("agent-profile-update-view-all")
            }
        }
    }
}
