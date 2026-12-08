import Foundation

public struct NoteSourceLink: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var noteItemID, sourceItemID: String
    public var createdAt: Date
    public init(id: UUID = UUID(), noteItemID: String, sourceItemID: String, createdAt: Date = Date()) {
        (self.id, self.noteItemID, self.sourceItemID, self.createdAt) = (id, noteItemID, sourceItemID, createdAt)
    }
}

public struct StudyLocation: Codable, Hashable, Sendable {
    public var itemID, itemTitle: String
    public var locationID, locationTitle: String?
    public var pageIndex: Int?
    public var lastStudiedAt: Date
    public var visitCount: Int
    public init(
        itemID: String, itemTitle: String, locationID: String? = nil, locationTitle: String? = nil,
        pageIndex: Int? = nil, lastStudiedAt: Date = Date(), visitCount: Int = 1
    ) {
        (self.itemID, self.itemTitle, self.locationID, self.locationTitle) = (itemID, itemTitle, locationID, locationTitle)
        (self.pageIndex, self.lastStudiedAt, self.visitCount) = (pageIndex, lastStudiedAt, visitCount)
    }
}

public struct CourseResumePoint: Identifiable, Codable, Hashable, Sendable {
    public var courseID: UUID
    public var materialLocation: StudyLocation?
    public var chatID: UUID?
    public var noteItemID: String?
    public var savedAt: Date
    public var id: UUID { courseID }
    public init(
        courseID: UUID, materialLocation: StudyLocation? = nil, chatID: UUID? = nil,
        noteItemID: String? = nil, savedAt: Date = Date()
    ) {
        (self.courseID, self.materialLocation, self.chatID, self.noteItemID, self.savedAt) = (courseID, materialLocation, chatID, noteItemID, savedAt)
    }
}

public enum LearningMemoryKind: String, Codable, CaseIterable, Hashable, Sendable {
    case goal, progress, understood, confusion, nextStep, summary, preference
}
public enum LearningMemoryOrigin: String, Codable, Hashable, Sendable { case userStatement, agentInference, observed }
public enum LearningMemoryStatus: String, Codable, Hashable, Sendable { case active, resolved }
public enum LearningMemoryRevisionActor: String, Codable, Hashable, Sendable { case user, agent, migration }

public enum LearningMemoryScope: Codable, Hashable, Sendable {
    case global, course(UUID)
    public var courseID: UUID? {
        if case let .course(id) = self { return id }
        return nil
    }
}

public struct LearningMemoryRevisionRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var revision: UInt64
    public var kind: LearningMemoryKind
    public var text, evidence: String
    public var origin: LearningMemoryOrigin
    public var status: LearningMemoryStatus
    public var sessionID, messageID: UUID?
    public var resolutionEvidence: String?
    public var actor: LearningMemoryRevisionActor
    public var recordedAt: Date
    public init(
        id: UUID = UUID(), revision: UInt64, kind: LearningMemoryKind, text: String, evidence: String,
        origin: LearningMemoryOrigin, status: LearningMemoryStatus, sessionID: UUID? = nil,
        messageID: UUID? = nil, resolutionEvidence: String? = nil,
        actor: LearningMemoryRevisionActor, recordedAt: Date = Date()
    ) {
        (self.id, self.revision, self.kind, self.text, self.evidence) = (id, revision, kind, text, evidence)
        (self.origin, self.status, self.sessionID, self.messageID) = (origin, status, sessionID, messageID)
        (self.resolutionEvidence, self.actor, self.recordedAt) = (resolutionEvidence, actor, recordedAt)
    }
}

public struct LearningMemoryEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: LearningMemoryKind
    public var text, evidence: String
    public var origin: LearningMemoryOrigin
    public var status: LearningMemoryStatus
    public var sessionID, messageID: UUID?
    public var resolvedAt: Date?
    public var resolutionEvidence: String?
    public var createdAt, updatedAt: Date
    public var revisions: [LearningMemoryRevisionRecord]?
    public init(
        id: UUID = UUID(), kind: LearningMemoryKind, text: String, evidence: String,
        origin: LearningMemoryOrigin, status: LearningMemoryStatus = .active,
        sessionID: UUID? = nil, messageID: UUID? = nil, resolvedAt: Date? = nil,
        resolutionEvidence: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date(),
        revisions: [LearningMemoryRevisionRecord]? = nil
    ) {
        (self.id, self.kind, self.text, self.evidence, self.origin, self.status) = (id, kind, text, evidence, origin, status)
        (self.sessionID, self.messageID, self.resolvedAt, self.resolutionEvidence) = (sessionID, messageID, resolvedAt, resolutionEvidence)
        (self.createdAt, self.updatedAt, self.revisions) = (createdAt, updatedAt, revisions)
    }
}

public struct ScopedLearningMemoryState: Codable, Hashable, Sendable {
    public var scope: LearningMemoryScope
    public var revision: UInt64
    public var entries: [LearningMemoryEntry]
    public init(scope: LearningMemoryScope, revision: UInt64 = 0, entries: [LearningMemoryEntry] = []) {
        (self.scope, self.revision, self.entries) = (scope, revision, entries)
    }
}

public enum StudyPhase: String, Codable, CaseIterable, Hashable, Sendable {
    case orient, explore, closeRead, note, recall, consolidate, plan
}

public struct StudyFlowState: Codable, Hashable, Sendable {
    public var phase: StudyPhase
    public var pinnedByUser: Bool
    public init(phase: StudyPhase = .orient, pinnedByUser: Bool = false) { (self.phase, self.pinnedByUser) = (phase, pinnedByUser) }
}

public struct ConversationQuoteAttachment: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let text: String
    public let messageID: UUID?
    public init(id: UUID = UUID(), text: String, messageID: UUID?) { (self.id, self.text, self.messageID) = (id, text, messageID) }
}

public struct StudySession: Identifiable, Codable, Hashable, Sendable {
    public var draft = ""
    public var composerQuotes: [ConversationQuoteAttachment] = []
    public var id: UUID
    public var title, summary: String
    public var titleSetByUser: Bool
    public var messages: [AgentMessage]
    public var relatedCourseIDs: [UUID]
    public var focusItemIDs: [String]
    public var materialItemID: String?
    public var flow: StudyFlowState
    public var createdAt, updatedAt: Date
    public var messageCount: Int
    public init(
        id: UUID = UUID(), title: String, titleSetByUser: Bool = false, messages: [AgentMessage] = [],
        summary: String = "", courseID: UUID? = nil, scopeNeedsReview: Bool = false,
        relatedCourseIDs: [UUID]? = nil, focusItemIDs: [String] = [], materialItemID: String? = nil,
        flow: StudyFlowState = StudyFlowState(), createdAt: Date = Date(), updatedAt: Date = Date(), messageCount: Int? = nil
    ) {
        (self.id, self.title, self.titleSetByUser, self.messages, self.summary) = (id, title, titleSetByUser, messages, summary)
        (self.focusItemIDs, self.materialItemID, self.flow, self.createdAt, self.updatedAt) = (focusItemIDs, materialItemID, flow, createdAt, updatedAt)
        self.relatedCourseIDs = Self.normalizedCourseIDs(relatedCourseIDs ?? [courseID].compactMap { $0 })
        self.messageCount = messageCount ?? messages.count
    }
    public var hasChatHistory: Bool { !messages.isEmpty || messageCount > 0 }
    public var displayedMessageCount: Int { messages.isEmpty ? messageCount : messages.count }
    public var groupingMaterialItemID: String? { materialItemID ?? focusItemIDs.first }
    public var courseID: UUID? {
        get { relatedCourseIDs.count == 1 ? relatedCourseIDs.first : nil }
        set { relatedCourseIDs = [newValue].compactMap { $0 } }
    }
    public var scopeNeedsReview: Bool? { get { false } set {} }
    private enum CodingKeys: String, CodingKey {
        case id, title, titleSetByUser, messages, summary, relatedCourseIDs, courseID, scopeNeedsReview
        case focusItemIDs, materialItemID, flow, createdAt, updatedAt, messageCount, draft, composerQuotes
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (id, title) = (try c.decode(UUID.self, forKey: .id), try c.decode(String.self, forKey: .title))
        titleSetByUser = try c.decodeIfPresent(Bool.self, forKey: .titleSetByUser) ?? false
        messages = try c.decodeIfPresent([AgentMessage].self, forKey: .messages) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        let legacy = try c.decodeIfPresent(UUID.self, forKey: .courseID)
        relatedCourseIDs = Self.normalizedCourseIDs((try c.decodeIfPresent([UUID].self, forKey: .relatedCourseIDs)) ?? [legacy].compactMap { $0 })
        focusItemIDs = try c.decodeIfPresent([String].self, forKey: .focusItemIDs) ?? []
        materialItemID = try c.decodeIfPresent(String.self, forKey: .materialItemID)
        flow = try c.decodeIfPresent(StudyFlowState.self, forKey: .flow) ?? StudyFlowState()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        draft = try c.decodeIfPresent(String.self, forKey: .draft) ?? ""
        composerQuotes = try c.decodeIfPresent([ConversationQuoteAttachment].self, forKey: .composerQuotes) ?? []
        messageCount = try c.decodeIfPresent(Int.self, forKey: .messageCount) ?? messages.count
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(titleSetByUser, forKey: .titleSetByUser)
        try c.encode(draft, forKey: .draft)
        if !composerQuotes.isEmpty { try c.encode(composerQuotes, forKey: .composerQuotes) }
        try c.encode(messages, forKey: .messages)
        try c.encode(summary, forKey: .summary)
        try c.encode(relatedCourseIDs, forKey: .relatedCourseIDs)
        try c.encode(focusItemIDs, forKey: .focusItemIDs)
        try c.encodeIfPresent(materialItemID, forKey: .materialItemID)
        try c.encode(flow, forKey: .flow)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(displayedMessageCount, forKey: .messageCount)
    }
    private static func normalizedCourseIDs(_ courseIDs: [UUID]) -> [UUID] { Array(Set(courseIDs)).sorted { $0.uuidString < $1.uuidString } }
}
