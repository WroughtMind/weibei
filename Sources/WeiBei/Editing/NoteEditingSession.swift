import Combine
import Foundation

enum NoteSaveStatus: Equatable {
    case idle, saving, writtenToFile, savedInWeiBei, failed, externallyModified
    var showsStatusLabel: Bool { self == .failed || self == .externallyModified }
}

enum NoteEditingSessionError: Error, Equatable { case bridgeUnavailable, documentChanged, snapshotTimedOut }

@MainActor
final class NoteEditingSession: ObservableObject {
    typealias SnapshotCompletion = (Result<NoteEditorSnapshotReadyEvent, NoteEditingSessionError>) -> Void
    private struct PendingSnapshot {
        let requestID: String
        var minimumRevision: UInt64, persists: Bool, completions: [SnapshotCompletion]
    }

    private var onSnapshotRequest: ((NoteEditorSnapshotRequest) -> Void)?, readCompactTypography: (() async -> Bool?)?, snapshotRequestHandlerToken: UUID?
    private let onSnapshotAccepted: (NoteEditorSnapshotReadyEvent) -> Void
    private var pendingSnapshot: PendingSnapshot?, idleSnapshotTask, maximumAgeSnapshotTask, snapshotTimeoutTask: Task<Void, Never>?
    private let idleSnapshotDelay, maximumSnapshotAge, snapshotTimeout: Duration
    private(set) var documentID: String, currentRevision, savedRevision: UInt64
    private(set) var documentGeneration: UInt64 = 1, dirty = false
    @Published private(set) var saveStatus: NoteSaveStatus = .idle

    init(
        documentID: String, initialRevision: UInt64 = 0, idleSnapshotDelay: Duration = .milliseconds(850),
        maximumSnapshotAge: Duration = .seconds(5), snapshotTimeout: Duration = .seconds(5),
        onSnapshotRequest: ((NoteEditorSnapshotRequest) -> Void)? = nil, onSnapshotAccepted: @escaping (NoteEditorSnapshotReadyEvent) -> Void = { _ in }
    ) {
        (self.documentID, self.currentRevision, self.savedRevision) = (documentID, initialRevision, initialRevision)
        (self.idleSnapshotDelay, self.maximumSnapshotAge, self.snapshotTimeout) = (idleSnapshotDelay, maximumSnapshotAge, snapshotTimeout)
        (self.onSnapshotRequest, self.snapshotRequestHandlerToken, self.onSnapshotAccepted) = (onSnapshotRequest, onSnapshotRequest == nil ? nil : UUID(), onSnapshotAccepted)
    }

    @discardableResult
    func bindSnapshotRequestHandler(compactTypography: (() async -> Bool?)? = nil, _ handler: @escaping (NoteEditorSnapshotRequest) -> Void) -> UUID {
        failPendingSnapshot(with: .bridgeUnavailable)
        let token = UUID()
        (snapshotRequestHandlerToken, onSnapshotRequest, readCompactTypography) = (token, handler, compactTypography)
        return token
    }

    func unbindSnapshotRequestHandler(_ token: UUID) {
        guard snapshotRequestHandlerToken == token else { return }
        (snapshotRequestHandlerToken, onSnapshotRequest, readCompactTypography) = (nil, nil, nil)
        failPendingSnapshot(with: .bridgeUnavailable)
        cancelScheduledSnapshots()
    }

    func compactTypographyForExport(documentID: String) async -> Bool? {
        guard self.documentID == documentID else { return nil }
        let (generation, binding) = (documentGeneration, snapshotRequestHandlerToken), compact = await readCompactTypography?()
        return generation == documentGeneration && binding == snapshotRequestHandlerToken ? compact : nil
    }

    @discardableResult
    func replaceDocument(with documentID: String, initialRevision: UInt64 = 0) -> UInt64 {
        let generation = advanceGeneration(failingWith: .documentChanged)
        (self.documentID, currentRevision, savedRevision, dirty) = (documentID, initialRevision, initialRevision, false)
        adoptSaveStatus(.idle)
        return generation
    }

    @discardableResult
    func invalidateBridgeGeneration() -> UInt64 { advanceGeneration(failingWith: .bridgeUnavailable) }

    @discardableResult
    func receive(_ event: NoteEditorDirtyChangedEvent) -> Bool {
        guard matchesCurrentDocument(event.protocolVersion, event.documentID, event.documentGeneration), event.revision >= currentRevision else { return false }
        (currentRevision, dirty) = (event.revision, event.dirty || event.revision != savedRevision)
        if dirty {
            if saveStatus != .externallyModified { adoptSaveStatus(.saving) }
            scheduleSnapshot()
        }
        return true
    }

    @discardableResult
    func requestSnapshot(minimumRevision: UInt64? = nil, persists: Bool = true, completion: SnapshotCompletion? = nil) -> Bool {
        guard onSnapshotRequest != nil else {
            completion?(.failure(.bridgeUnavailable))
            return false
        }
        let requiredRevision = max(minimumRevision ?? currentRevision, currentRevision)
        var pending = pendingSnapshot ?? PendingSnapshot(requestID: UUID().uuidString, minimumRevision: requiredRevision, persists: persists, completions: [])
        (pending.minimumRevision, pending.persists) = (max(pending.minimumRevision, requiredRevision), pending.persists || persists)
        if let completion { pending.completions.append(completion) }
        pendingSnapshot = pending
        if snapshotTimeoutTask == nil { sendSnapshotRequest(pending) }
        return true
    }

    func snapshot(minimumRevision: UInt64? = nil, persists: Bool = true) async throws -> NoteEditorSnapshotReadyEvent {
        try await withCheckedThrowingContinuation { c in requestSnapshot(minimumRevision: minimumRevision, persists: persists) { c.resume(with: $0) } }
    }

    @discardableResult
    func receive(_ event: NoteEditorSnapshotReadyEvent) -> Bool {
        guard matchesCurrentDocument(event.protocolVersion, event.documentID, event.documentGeneration),
              var pending = pendingSnapshot, pending.requestID == event.requestID else { return false }
        let requiredRevision = max(pending.minimumRevision, currentRevision)
        guard event.revision >= requiredRevision else {
            pending.minimumRevision = requiredRevision
            pendingSnapshot = pending
            sendSnapshotRequest(pending)
            return false
        }
        snapshotTimeoutTask?.cancel()
        (pendingSnapshot, snapshotTimeoutTask) = (nil, nil)
        if pending.persists {
            cancelScheduledSnapshots()
            (currentRevision, dirty) = (event.revision, dirty || event.revision != savedRevision)
            onSnapshotAccepted(event)
        }
        pending.completions.forEach { $0(.success(event)) }
        return true
    }

    @discardableResult
    func markSaved(revision: UInt64, as status: NoteSaveStatus) -> Bool {
        guard revision <= currentRevision else { return false }
        savedRevision = max(savedRevision, revision)
        dirty = currentRevision != savedRevision
        adoptSaveStatus(dirty ? .saving : status)
        return true
    }

    func markSaveFailed(documentID: String) { if self.documentID == documentID { adoptSaveStatus(.failed) } }
    func markExternallyModified(documentID: String) { if self.documentID == documentID { adoptSaveStatus(.externallyModified) } }
    private func adoptSaveStatus(_ status: NoteSaveStatus) { if saveStatus != status { saveStatus = status } }

    private func advanceGeneration(failingWith error: NoteEditingSessionError) -> UInt64 {
        failPendingSnapshot(with: error)
        cancelScheduledSnapshots()
        documentGeneration &+= 1
        return documentGeneration
    }

    private func sendSnapshotRequest(_ pending: PendingSnapshot) {
        let requestID = pending.requestID, timeout = snapshotTimeout
        if snapshotTimeoutTask == nil {
            snapshotTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, !Task.isCancelled, var pending = pendingSnapshot, pending.requestID == requestID else { return }
                let completions = pending.completions
                pending.completions.removeAll()
                (snapshotTimeoutTask, pendingSnapshot) = (nil, pending.persists ? pending : nil)
                completions.forEach { $0(.failure(.snapshotTimedOut)) }
            }
        }
        onSnapshotRequest?(NoteEditorSnapshotRequest(requestID: requestID, documentID: documentID, documentGeneration: documentGeneration, minimumRevision: pending.minimumRevision, type: .requestSnapshot, payload: NoteEditorEmptyPayload()))
    }

    private func failPendingSnapshot(with error: NoteEditingSessionError) {
        let completions = pendingSnapshot?.completions ?? []
        snapshotTimeoutTask?.cancel()
        (pendingSnapshot, snapshotTimeoutTask) = (nil, nil)
        completions.forEach { $0(.failure(error)) }
    }

    private func scheduleSnapshot() {
        idleSnapshotTask?.cancel()
        idleSnapshotTask = makeDelayedSnapshotTask(delay: idleSnapshotDelay) { $0.idleSnapshotTask = nil }
        if maximumAgeSnapshotTask == nil { maximumAgeSnapshotTask = makeDelayedSnapshotTask(delay: maximumSnapshotAge) { $0.maximumAgeSnapshotTask = nil } }
    }

    private func makeDelayedSnapshotTask(delay: Duration, clear: @escaping @MainActor (NoteEditingSession) -> Void) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            clear(self)
            _ = requestSnapshot()
        }
    }

    private func cancelScheduledSnapshots() {
        [idleSnapshotTask, maximumAgeSnapshotTask].forEach { $0?.cancel() }
        (idleSnapshotTask, maximumAgeSnapshotTask) = (nil, nil)
    }

    private func matchesCurrentDocument(_ protocolVersion: Int, _ documentID: String, _ documentGeneration: UInt64) -> Bool { protocolVersion == NoteEditorBridgeProtocol.version && documentID == self.documentID && documentGeneration == self.documentGeneration }
}
