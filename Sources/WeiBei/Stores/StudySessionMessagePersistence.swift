import Foundation
import WeiBeiCore

#if DEBUG
enum StudySessionMessageExternalizationTesting {
    static var corruptSessionIDAfterMigrationWrite: UUID?
    static func reset() { corruptSessionIDAfterMigrationWrite = nil }
}
#endif

struct StudySessionMessageWrite: Sendable { var sessionID: UUID, data: Data, url: URL }

@MainActor
final class StudySessionMessagePersistence {
    private let storageURL, workspaceDirectory, backupURL: URL
    private let fm = FileManager.default, encoder = StudySessionMessageFile.encoder(), decoder = StudySessionMessageFile.decoder()
    private var loadedIDs = Set<UUID>(), lastWrittenData: [UUID: Data] = [:]
    private(set) var needsWorkspacePersist = false

    init(storageURL: URL) {
        self.storageURL = storageURL
        workspaceDirectory = storageURL.deletingLastPathComponent().standardizedFileURL
        backupURL = StudySessionMessageFile.backupURL(in: workspaceDirectory)
    }

    private func fileURL(_ id: UUID) -> URL { StudySessionMessageFile.fileURL(sessionID: id, in: workspaceDirectory) }
    private func encode(sessionID: UUID, messages: [AgentMessage]) throws -> Data { try encoder.encode(PersistedStudySessionMessages(sessionID: sessionID, messages: messages)) }
    private func decode<T: Decodable>(_ type: T.Type, at url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? decoder.decode(type, from: $0) } }
    func markLoaded(_ id: UUID) { loadedIDs.insert(id) }
    func resetLoadedSessions() {
        loadedIDs.removeAll()
        lastWrittenData.removeAll()
    }
    func forget(_ id: UUID) {
        loadedIDs.remove(id)
        lastWrittenData.removeValue(forKey: id)
    }
    func messagesIfNeeded(for sessionID: UUID) -> [AgentMessage]? {
        guard !loadedIDs.contains(sessionID) else { return nil }
        if let payload = decode(PersistedStudySessionMessages.self, at: fileURL(sessionID)), payload.sessionID == sessionID { return payload.messages }
        return decode(PersistedWorkspace.self, at: backupURL)?.studySessions?.first { $0.id == sessionID }?.messages ?? []
    }
    func didLoad(_ session: StudySession) {
        loadedIDs.insert(session.id)
        if let data = try? encode(sessionID: session.id, messages: session.messages) { lastWrittenData[session.id] = data }
    }
    func annotatingMessageCount(_ session: StudySession) -> StudySession {
        guard loadedIDs.contains(session.id) else { return session }
        var next = session
        next.messageCount = session.messages.count
        return next
    }
    func noteSuccessfulPersist(writes: [StudySessionMessageWrite], deletions: [URL]) {
        for write in writes {
            lastWrittenData[write.sessionID] = write.data
            loadedIDs.insert(write.sessionID)
        }
        deletions.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }.forEach(forget)
        needsWorkspacePersist = false
    }
    func writes(for sessions: [StudySession]) throws -> (writes: [StudySessionMessageWrite], deletions: [URL]) {
        let persistedIDs = Set(sessions.map(\.id))
        let writes: [StudySessionMessageWrite] = try sessions.compactMap { session in
            guard loadedIDs.contains(session.id) || !session.messages.isEmpty else { return nil }
            let data = try encode(sessionID: session.id, messages: session.messages)
            return lastWrittenData[session.id] == data ? nil : StudySessionMessageWrite(sessionID: session.id, data: data, url: fileURL(session.id))
        }
        let files = (try? fm.contentsOfDirectory(at: StudySessionMessageFile.directory(in: workspaceDirectory), includingPropertiesForKeys: nil)) ?? []
        let deletions = files.filter { $0.pathExtension.lowercased() == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent).map { !persistedIDs.contains($0) } == true }
        return (writes, deletions)
    }
    func migrateEmbeddedMessages(_ sessions: [StudySession]) throws -> Bool {
        loadedIDs.formUnion(sessions.map(\.id))
        needsWorkspacePersist = false
        if !fm.fileExists(atPath: backupURL.path), fm.fileExists(atPath: storageURL.path) { try fm.copyItem(at: storageURL, to: backupURL) }
        try fm.createDirectory(at: StudySessionMessageFile.directory(in: workspaceDirectory), withIntermediateDirectories: true)
        var written: [UUID: PersistedStudySessionMessages] = [:]
        do {
            for session in sessions {
                let data = try encode(sessionID: session.id, messages: session.messages), url = fileURL(session.id)
                try data.write(to: url, options: [.atomic])
#if DEBUG
                if StudySessionMessageExternalizationTesting.corruptSessionIDAfterMigrationWrite == session.id { try Data("not-a-session".utf8).write(to: url, options: [.atomic]) }
#endif
                written[session.id] = try decoder.decode(PersistedStudySessionMessages.self, from: try Data(contentsOf: url))
                lastWrittenData[session.id] = data
            }
        } catch {
            restorePreExternalizationBackup()
            throw error
        }
        guard StudySessionMessageMigration.validate(expectedSessions: sessions, written: written) else {
            restorePreExternalizationBackup()
            return false
        }
        needsWorkspacePersist = true
        return true
    }
    private func restorePreExternalizationBackup() {
        guard fm.fileExists(atPath: backupURL.path) else { return }
        do {
            if fm.fileExists(atPath: storageURL.path) { try fm.removeItem(at: storageURL) }
            try fm.copyItem(at: backupURL, to: storageURL)
        } catch {
            WeiBeiLog.workspace.error("code=session_message_externalization_rollback_failed reason=\(error.localizedDescription, privacy: .private)")
        }
    }
}
