import SwiftUI

struct WorkspacePersistStatusDot: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var showingDetail = false

    var body: some View {
        if store.lastPersistState == .failed {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            Button { showingDetail = true } label: {
                Image(systemName: "exclamationmark.circle").weiBeiText(13, weight: .semibold).foregroundStyle(WeiBeiTheme.failure)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(Text(store.ui("查看保存失败原因和重试选项", "View save failure and retry options")))
            .help(store.workspaceSaveError ?? store.ui("查看保存详情", "View save details"))
            .popover(isPresented: $showingDetail, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.ui("上次保存失败", "Last save failed")).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.ink)
                    if let detail = store.workspaceSaveError {
                        Text(detail).weiBeiText(11.5, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    }
                    Button(action: retrySave) {
                        Text(store.ui("重试", "Retry")).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.failure)
                            .padding(.horizontal, 10).padding(.vertical, 5).background(WeiBeiTheme.paperRaised, in: shape)
                            .overlay { shape.strokeBorder(WeiBeiTheme.failure.opacity(0.35), lineWidth: 1) }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(Text(store.ui("重试保存", "Retry save")))
                }.padding(12).frame(maxWidth: 280, alignment: .leading)
            }
        }
    }

    private func retrySave() {
        showingDetail = false
        Task { await store.retryWorkspaceSave() }
    }
}
