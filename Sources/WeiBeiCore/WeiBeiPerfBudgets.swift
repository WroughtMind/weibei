import Foundation

/// Shared performance budgets used by DEBUG probes and self-checks.
public enum WeiBeiPerfBudgets {
    public static let workspaceSaveEncodeMS: Double = 200, notePersistMS: Double = 50
    public static let documentSwitchMS: Double = 32, indexQueryMS: Double = 16

    public static func syntheticWorkspace(noteCount: Int) -> PersistedWorkspace {
        let bodyRepeat = String(repeating: "魏碑性能自检段落。", count: 8)
        let notes = (0..<noteCount).map { i in
            StudyItem(id: "perf-note-\(i)", title: "性能护栏笔记 \(i)", subtitle: "note-\(i).md",
                      kind: .markdown, urlPath: "/tmp/weibei-perf/note-\(i).md", isSample: false, isNotebookNote: true)
        }
        let notesByItemID = Dictionary(uniqueKeysWithValues: notes.enumerated().map { i, item in
            (item.id, "# 笔记 \(i)\n\n这是用于 workspace.save 编码护栏的合成正文。重复段落 \(i)：\n\(bodyRepeat)")
        })
        return PersistedWorkspace(importedItems: notes, notesByItemID: notesByItemID, selectedItemID: notes.first?.id, activeNotebookItemID: notes.first?.id)
    }

    public static func measureWorkspaceEncodeMilliseconds(_ workspace: PersistedWorkspace) throws -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        _ = try JSONEncoder().encode(workspace)
        return Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
    }
}
