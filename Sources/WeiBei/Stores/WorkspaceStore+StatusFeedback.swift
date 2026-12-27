import Foundation
import WeiBeiCore

enum PendingDeletionUndo {
    case selectionAsk(thread: SelectionAskThread, session: StudySession?)
    case excerpt(record: SelectionRemarkRecord, index: Int)

    var subject: String {
        switch self {
        case let .selectionAsk(thread, session): session?.title ?? thread.ownerTitle
        case let .excerpt(record, _): record.ownerTitle
        }
    }
}

enum TransientNoteFeedback {
    case message(String, revealURL: URL?)
    case deletions([PendingDeletionUndo])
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

    var transientNoteStatus: String? {
        switch transientNoteFeedback {
        case let .message(text, _): return text
        case let .deletions(items):
            guard let latest = items.last else { return nil }
            let subject = switch latest {
            case .selectionAsk: ui("对话“\(latest.subject)”", "discussion “\(latest.subject)”")
            case .excerpt: ui("“\(latest.subject)”中的摘录", "excerpt from “\(latest.subject)”")
            }
            return items.count == 1 ? ui("已删除\(subject)", "Deleted \(subject)")
                : ui("已删除 \(items.count) 项，最近一项为\(subject)", "\(items.count) deleted. Latest item — \(subject)")
        case nil: return nil
        }
    }

    var transientNoteStatusRevealURL: URL? {
        guard case let .message(_, url) = transientNoteFeedback else { return nil }
        return url
    }

    var pendingDeletions: [PendingDeletionUndo] {
        guard case let .deletions(items) = transientNoteFeedback else { return [] }
        return items
    }

    func undoPendingDeletion() {
        var remaining = pendingDeletions
        guard let pending = remaining.popLast() else { return }
        if remaining.isEmpty { dismissTransientNoteStatus() }
        else { presentTransientStatus(.deletions(remaining)) }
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
        presentTransientStatus(.deletions(pendingDeletions + [undo]))
    }

    func showTransientNoteStatus(_ message: String, revealURL: URL? = nil) {
        presentTransientStatus(.message(message, revealURL: revealURL))
    }

    private func presentTransientStatus(_ feedback: TransientNoteFeedback) {
        transientNoteStatusGeneration += 1
        let generation = transientNoteStatusGeneration
        transientNoteStatusTask?.cancel()
        transientNoteFeedback = feedback
        let lifetime: Duration
        switch feedback {
        case .deletions: lifetime = .seconds(4)
        case .message(_, nil): lifetime = .milliseconds(2400)
        case .message: return
        }
        transientNoteStatusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: lifetime)
            guard let self, !Task.isCancelled, self.transientNoteStatusGeneration == generation else { return }
            self.transientNoteFeedback = nil
        }
    }

    func dismissTransientNoteStatus() {
        transientNoteStatusGeneration += 1
        transientNoteStatusTask?.cancel()
        transientNoteFeedback = nil
    }

    func showImportantOperationError(_ message: String) { (importantOperationNotice, importantOperationError) = (nil, message) }
    func showImportantOperationError(_ notice: ImportantOperationNotice, message: String) { (importantOperationNotice, importantOperationError) = (notice, message) }
    func dismissImportantOperationError() { (importantOperationNotice, importantOperationError) = (nil, nil) }
    var lastPersistState: WorkspacePersistState { workspaceSaveFailure != nil ? .failed : (pendingNotePersistenceByItemID.isEmpty ? .saved : .pending) }
}
