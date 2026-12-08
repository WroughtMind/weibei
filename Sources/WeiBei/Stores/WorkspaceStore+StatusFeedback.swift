import Foundation
import WeiBeiCore

enum PendingDeletionUndo {
    case selectionAsk(thread: SelectionAskThread, session: StudySession?)
    case excerpt(record: SelectionRemarkRecord, index: Int)
}

private let inspirationAsWatermarkDefaultsKey = "weibei.dailyInspiration.watermark"

@MainActor
extension WorkspaceStore {
    func setMotionPreference(_ preference: WeiBeiMotionPreference) {
        guard motionPreference != preference else { return }
        motionPreference = preference
        selectionAskThreadDefaults.set(preference.rawValue, forKey: WeiBeiMotionPreference.persistedDefaultsKey)
    }

    func setDailyInspirationEnabled(_ enabled: Bool) {
        guard showDailyInspiration != enabled else { return }
        showDailyInspiration = enabled
        save()
    }

    var inspirationAsWatermark: Bool {
        get { selectionAskThreadDefaults.bool(forKey: inspirationAsWatermarkDefaultsKey) }
        set {
            selectionAskThreadDefaults.set(newValue, forKey: inspirationAsWatermarkDefaultsKey)
            objectWillChange.send()
        }
    }

    func setInspirationAsWatermark(_ enabled: Bool) { if inspirationAsWatermark != enabled { inspirationAsWatermark = enabled } }

    func undoPendingDeletion() {
        guard let pending = pendingDeletionUndo else { return }
        transientNoteStatusTask?.cancel()
        (pendingDeletionUndo, transientNoteStatus, transientNoteStatusRevealURL) = (nil, nil, nil)
        switch pending {
        case let .selectionAsk(thread, session):
            if !selectionAskThreads.contains(where: { $0.id == thread.id }) { selectionAskThreads.insert(thread, at: 0) }
            if let session, !studySessions.contains(where: { $0.id == session.id }) {
                studySessions.append(session)
                sessionMessagePersistence.markLoaded(session.id)
            }
        case let .excerpt(record, index):
            guard !selectionRemarkRecords.contains(where: { $0.id == record.id }) else { break }
            selectionRemarkRecords.insert(record, at: min(index, selectionRemarkRecords.count))
        }
        save()
    }

    func armDeletionUndo(_ undo: PendingDeletionUndo) {
        pendingDeletionUndo = undo
        presentTransientStatus(ui("已删除", "Deleted"), revealURL: nil, timeoutNanoseconds: 4_000_000_000, clearsUndo: true)
    }

    func showTransientNoteStatus(_ message: String, revealURL: URL? = nil) {
        presentTransientStatus(message, revealURL: revealURL, timeoutNanoseconds: revealURL == nil ? 2_400_000_000 : nil, clearsUndo: false)
    }

    private func presentTransientStatus(_ message: String, revealURL: URL?, timeoutNanoseconds: UInt64?, clearsUndo: Bool) {
        transientNoteStatusGeneration += 1
        let generation = transientNoteStatusGeneration
        transientNoteStatusTask?.cancel()
        (transientNoteStatus, transientNoteStatusRevealURL) = (message, revealURL)
        guard let timeoutNanoseconds else { return }
        transientNoteStatusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            guard let self, !Task.isCancelled, self.transientNoteStatusGeneration == generation else { return }
            (self.transientNoteStatus, self.transientNoteStatusRevealURL) = (nil, nil)
            if clearsUndo { self.pendingDeletionUndo = nil }
        }
    }

    func dismissTransientNoteStatus() {
        transientNoteStatusGeneration += 1
        transientNoteStatusTask?.cancel()
        (transientNoteStatus, transientNoteStatusRevealURL) = (nil, nil)
    }

    func showImportantOperationError(_ message: String) { (importantOperationNotice, importantOperationError) = (nil, message) }
    func showImportantOperationError(_ notice: ImportantOperationNotice, message: String) { (importantOperationNotice, importantOperationError) = (notice, message) }
    func dismissImportantOperationError() { (importantOperationNotice, importantOperationError) = (nil, nil) }
    var lastPersistState: WorkspacePersistState { workspaceSaveFailure != nil ? .failed : (pendingNotePersistenceByItemID.isEmpty ? .saved : .pending) }
}
