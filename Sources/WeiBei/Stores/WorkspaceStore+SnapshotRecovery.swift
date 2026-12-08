import Darwin
import Foundation
import WeiBeiCore

/// workspace.json 快照的滚动备份、坏档隔离与最佳快照恢复；坏档永远留证，恢复优先最近好备份。
enum WorkspaceSnapshotRecovery {
    static let backupGenerations = 3, quarantinedKeepCount = 3
    enum Notice { case restoredFromBackup, unrecoverable }
    struct RecoveryResult {
        var data: Data?
        var workspace: PersistedWorkspace? = nil
        var notice: Notice?
    }

    static func backupURL(generation: Int, primary: URL) -> URL {
        primary.deletingLastPathComponent().appendingPathComponent("workspace.backup-\(generation).json")
    }
    static func rotateBackups(primary: URL) {
        let chain = [primary] + (1...backupGenerations).map { backupURL(generation: $0, primary: primary) }
        for (src, dst) in zip(chain, chain.dropFirst()).reversed() {
            src.withUnsafeFileSystemRepresentation { s in
                dst.withUnsafeFileSystemRepresentation { d in if let s, let d { _ = Darwin.rename(s, d) } }
            }
        }
    }
    @discardableResult
    static func quarantineCorruptSnapshot(at url: URL) -> URL? {
        let fm = FileManager.default, dir = url.deletingLastPathComponent()
        let quarantined = dir.appendingPathComponent("workspace.corrupt-\(corruptTimestamp()).json")
        guard fm.fileExists(atPath: url.path), (try? fm.moveItem(at: url, to: quarantined)) != nil else { return nil }
        let corrupt = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("workspace.corrupt-") && $0.hasSuffix(".json") }.sorted()
        for name in corrupt.dropLast(min(corrupt.count, quarantinedKeepCount)) { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
        return quarantined
    }
    static func isValidSnapshot(_ data: Data) -> Bool { (try? JSONDecoder().decode(PersistedWorkspace.self, from: data)) != nil }

    static func bestAvailable(primary: URL) -> RecoveryResult {
        if let (data, workspace) = loadSnapshot(at: primary) { return RecoveryResult(data: data, workspace: workspace, notice: nil) }
        let fm = FileManager.default, backups = (1...backupGenerations).map { backupURL(generation: $0, primary: primary) }
        guard fm.fileExists(atPath: primary.path) || backups.contains(where: { fm.fileExists(atPath: $0.path) }) else {
            return RecoveryResult(data: nil, workspace: nil, notice: nil)
        }
        quarantineCorruptSnapshot(at: primary)
        if let (data, workspace) = backups.lazy.compactMap(loadSnapshot(at:)).first {
            return RecoveryResult(data: data, workspace: workspace, notice: .restoredFromBackup)
        }
        return RecoveryResult(data: nil, workspace: nil, notice: .unrecoverable)
    }

    private static func loadSnapshot(at url: URL) -> (Data, PersistedWorkspace)? {
        guard let data = try? Data(contentsOf: url), let workspace = try? JSONDecoder().decode(PersistedWorkspace.self, from: data) else { return nil }
        return (data, workspace)
    }
    private static func corruptTimestamp() -> String {
        var now = time_t(Date().timeIntervalSince1970), tmValue = tm(), buffer = [CChar](repeating: 0, count: 32)
        localtime_r(&now, &tmValue)
        strftime(&buffer, buffer.count, "%Y%m%d-%H%M%S", &tmValue)
        return String(cString: buffer)
    }
}

extension WorkspaceStore {
    func restoredSnapshotDataOrNotice(storageURL: URL) -> Data? { recoverSnapshotAndNotify(storageURL: storageURL).data }
    func restoredSnapshotOrNotice(storageURL: URL) -> PersistedWorkspace? { recoverSnapshotAndNotify(storageURL: storageURL).workspace }

    private func recoverSnapshotAndNotify(storageURL: URL) -> WorkspaceSnapshotRecovery.RecoveryResult {
        let recovery = WorkspaceSnapshotRecovery.bestAvailable(primary: storageURL)
        switch recovery.notice {
        case .restoredFromBackup:
            showImportantOperationError(.snapshotRecovered, message: ui("工作台记录曾损坏，已自动恢复到最近的备份；原文件已留存备查。", "The workspace ledger was damaged; it has been restored from the latest good backup, and the damaged copy was kept."))
            Task { @MainActor [weak self] in self?.save() }
        case .unrecoverable:
            showImportantOperationError(.snapshotDamagedNoBackup, message: ui("工作台记录损坏，而且没有可用备份；原文件已留存。课程文件夹未受影响，请重新打开课程。", "The workspace ledger is damaged with no usable backup; course folders are untouched — please re-create or re-link the course space."))
        case nil: break
        }
        return recovery
    }
}
