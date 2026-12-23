import SwiftUI
import WeiBeiCore

struct CourseLibraryVolatilityBanner: View {
    @EnvironmentObject private var store: WorkspaceStore

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .weiBeiText(13, weight: .semibold)
                .foregroundStyle(WeiBeiTheme.failure)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.ui("当前资料库位于临时位置，系统可能清理", "The current library is in a temporary location and the system may delete it"))
                    .weiBeiText(12, weight: .semibold)
                    .foregroundStyle(WeiBeiTheme.ink)
                if let path = store.courseLibraryRootPath {
                    Text(path).weiBeiText(11).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1).truncationMode(.middle).help(path)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(store.ui("更换资料库…", "Change Library…"), action: store.presentCourseLibraryMigrationPicker)
                .buttonStyle(WeiBeiTextActionButtonStyle(active: true)).disabled(store.libraryLocationBusy)
                .accessibilityHint(Text(store.ui("换用别的文件夹；课程文件不会被移动", "Switch to another folder; course files are not moved")))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WeiBeiTheme.failureSoft.opacity(0.72))
        .overlay(alignment: .bottom) { Rectangle().fill(WeiBeiTheme.failure.opacity(0.28)).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(store.ui("资料库位于临时位置", "Library is in a temporary location")))
    }
}

struct LibraryMigrationStatus: View {
    @EnvironmentObject private var store: WorkspaceStore
    let phase: LibraryMigrationProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if let counts, counts.total > 0 {
                    ProgressView(value: Double(counts.completed), total: Double(counts.total)).frame(maxWidth: 104)
                    Text("\(counts.completed)/\(counts.total)").monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(label).weiBeiText(12, weight: .medium)
            }
            Text(store.ui("当前资料库记录为 \(store.courseLibraryRootPath ?? "—")。请等迁移完成再退出或断开磁盘。",
                          "Current library record: \(store.courseLibraryRootPath ?? "—"). Wait for the move to finish before quitting or disconnecting a drive."))
                .weiBeiText(11).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var counts: (completed: Int, total: Int)? {
        switch phase {
        case let .copying(done, total), let .checking(done, total): (done, total)
        default: nil
        }
    }

    private var label: String {
        switch phase {
        case .preparing: store.ui("正在保存笔记和工作区", "Saving notes and workspace")
        case .copying: store.ui("正在复制资料库顶层项目", "Copying top-level library items")
        case .checking: store.ui("正在核对已复制的项目", "Verifying copied items")
        case .moving: store.ui("正在移动资料库", "Moving the library")
        case .confirming: store.ui("正在核对课程并保存新位置", "Verifying courses and saving the location")
        case .restoring: store.ui("正在恢复原位置", "Restoring the original location")
        case .cleaning: store.ui("正在核对旧库并移入废纸篓", "Checking the original before moving it to Trash")
        }
    }
}
