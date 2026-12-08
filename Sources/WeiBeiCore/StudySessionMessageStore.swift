import Foundation

public struct PersistedStudySessionMessages: Codable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int
    public var sessionID: UUID
    public var messages: [AgentMessage]
    public init(schemaVersion: Int = currentSchemaVersion, sessionID: UUID, messages: [AgentMessage]) {
        (self.schemaVersion, self.sessionID, self.messages) = (schemaVersion, sessionID, messages)
    }
}

public enum StudySessionMessageFile {
    public static let directoryName = "Sessions", backupFileName = "workspace.json.pre-externalization"
    public static func directory(in workspaceDirectory: URL) -> URL { workspaceDirectory.appendingPathComponent(directoryName, isDirectory: true) }
    public static func fileURL(sessionID: UUID, in workspaceDirectory: URL) -> URL { directory(in: workspaceDirectory).appendingPathComponent("\(sessionID.uuidString.lowercased()).json", isDirectory: false) }
    public static func backupURL(in workspaceDirectory: URL) -> URL { workspaceDirectory.appendingPathComponent(backupFileName, isDirectory: false) }
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }
    public static func decoder() -> JSONDecoder { JSONDecoder() }
}

public struct StudySessionMessageFingerprint: Equatable, Sendable {
    public var sessionID: UUID
    public var messageCount: Int
    public var lastMessageRole: AgentRole?
    public var lastMessageText: String?
    public init(sessionID: UUID, messages: [AgentMessage]) {
        (self.sessionID, self.messageCount, self.lastMessageRole, self.lastMessageText) = (sessionID, messages.count, messages.last?.role, messages.last?.text)
    }
    public init(payload: PersistedStudySessionMessages) { self.init(sessionID: payload.sessionID, messages: payload.messages) }
}

public enum StudySessionMessageMigration {
    public static func validate(expectedSessions: [StudySession], written: [UUID: PersistedStudySessionMessages]) -> Bool {
        written.count == expectedSessions.count && expectedSessions.allSatisfy { s in
            guard let payload = written[s.id], payload.sessionID == s.id else { return false }
            return StudySessionMessageFingerprint(sessionID: s.id, messages: s.messages) == StudySessionMessageFingerprint(payload: payload)
        }
    }
}

extension PersistedWorkspace {
    public func strippingEmbeddedStudySessionMessages() -> PersistedWorkspace {
        var next = self
        next.studySessions = (studySessions ?? []).map { s in
            var stripped = s
            (stripped.messageCount, stripped.messages) = (s.messages.isEmpty ? s.messageCount : s.messages.count, [])
            return stripped
        }
        return next
    }
    public var hasEmbeddedStudySessionMessages: Bool { (studySessions ?? []).contains { !$0.messages.isEmpty } }
}
