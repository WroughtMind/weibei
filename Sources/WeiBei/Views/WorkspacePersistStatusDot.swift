import SwiftUI

struct WorkspacePersistStatusDot: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var showingDetail = false
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        if store.lastPersistState == .failed {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            Button(action: retrySave) {
                Image(systemName: "exclamationmark.circle").weiBeiText(13, weight: .semibold).foregroundStyle(.red)
                    .frame(width: 19, height: 19).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(Text(store.ui("保存失败，点此重试", "Save failed, click to retry")))
            .onHover(perform: handleHover)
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
                }.padding(12).frame(maxWidth: 280, alignment: .leading).onHover(perform: handleHover)
            }
        }
    }

    private func retrySave() {
        showingDetail = false
        _ = store.retryWorkspaceSave()
    }

    private func handleHover(_ hovering: Bool) {
        dismissTask?.cancel()
        if hovering { return showingDetail = true }
        dismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            if !Task.isCancelled { showingDetail = false }
        }
    }
}
