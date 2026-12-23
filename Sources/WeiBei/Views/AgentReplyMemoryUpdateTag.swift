import SwiftUI
import WeiBeiCore

/// Shared collapsible pill tag used by reply memory and mastery-profile update receipts.
struct AgentReplyCollapsibleTag<Details: View>: View {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let icon: String, summary: String, accessibilityIdentifier: String
    var accessibilityValue: String? = nil
    @Binding var expanded: Bool
    @ViewBuilder var details: () -> Details

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(WeiBeiMotion.visibility(!expanded)) { expanded.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon).accessibilityHidden(true)
                    Text(summary).lineLimit(1)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").weiBeiText(9.5, weight: .bold).accessibilityHidden(true)
                }
                .weiBeiText(10.5, weight: .semibold).foregroundStyle(WeiBeiTheme.accent).padding(.horizontal, 9).frame(height: 25)
                .background { Capsule().fill(WeiBeiTheme.accentSoft.opacity(0.34)) }
                .overlay { Capsule().strokeBorder(WeiBeiTheme.accent.opacity(0.22), lineWidth: 1) }
            }
            .buttonStyle(.plain).accessibilityValue(Text(accessibilityValue ?? "")).accessibilityIdentifier(accessibilityIdentifier)

            if expanded {
                VStack(alignment: .leading, spacing: 7) { details() }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) { Rectangle().fill(WeiBeiTheme.accent.opacity(0.28)).frame(width: 1) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }.weiBeiFadeWhenReducingMotion(expanded)
    }
}

/// 回答末尾的学习记忆更新提示：药丸展示概括，展开后逐条列出回执记忆。
struct AgentReplyMemoryUpdateTag: View {
    @EnvironmentObject private var store: WorkspaceStore
    let message: AgentMessage, update: AgentReplyMemoryUpdate
    @State private var expanded = false

    private var scope: LearningMemoryScope? { message.origin?.courseID.map(LearningMemoryScope.course) }
    private var courseID: UUID? { message.origin?.courseID.flatMap { store.course(withID: $0) != nil ? $0 : nil } }
    private var items: [(kind: LearningMemoryKind?, text: String)] {
        let entries = scope.map(store.learningMemoryEntries(in:)) ?? []
        if update.texts.count == update.memoryIDs.count {
            return zip(update.memoryIDs, update.texts).map { id, text in (entries.first { $0.id == id }?.kind, text) }
        }
        return scope == nil ? [] : (update.revisions(for: message.id, in: entries) ?? []).map { ($0.kind, $0.text) }
    }
    private var summaryText: String {
        let text = update.summary.isEmpty ? update.texts.prefix(3).joined(separator: "；") : update.summary
        return text.isEmpty ? store.ui("已更新学习记忆", "Learning memory updated") : text
    }

    var body: some View {
        AgentReplyCollapsibleTag(
            icon: "brain.head.profile", summary: summaryText, accessibilityIdentifier: "agent-memory-update-tag",
            accessibilityValue: store.ui(expanded ? "已展开" : "已收起", expanded ? "Expanded" : "Collapsed"), expanded: $expanded
        ) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let kind = item.kind {
                        Text(store.learningMemoryKindLabel(kind)).weiBeiText(10.5, weight: .semibold).foregroundStyle(WeiBeiTheme.accent).fixedSize()
                    }
                    Text(item.text).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if let courseID {
                Button(store.ui("查看学习记忆", "View study memory")) {
                    store.showCourseMemory(.init(courseID: courseID, entryID: update.memoryIDs.first))
                }
                    .buttonStyle(WeiBeiTextActionButtonStyle()).accessibilityIdentifier("agent-memory-update-view-all")
            }
        }
    }
}
