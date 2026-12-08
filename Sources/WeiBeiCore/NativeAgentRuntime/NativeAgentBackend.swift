import Foundation

public struct NativeStorePersistReceipt: Codable, Sendable {
    public enum Status: String, Codable, Sendable { case saved, unchanged, pending, rejected, failed }
    public var status: Status
    public var accepted: Bool { status == .saved || status == .unchanged || status == .pending }
    public var message: String
    public var memoryUpdate: AgentReplyMemoryUpdate?
    public var profileUpdate: AgentReplyProfileUpdate?
    public var action: AgentReplyAction?

    public init(status: Status, message: String, memoryUpdate: AgentReplyMemoryUpdate? = nil, profileUpdate: AgentReplyProfileUpdate? = nil, action: AgentReplyAction? = nil) {
        (self.status, self.message, self.memoryUpdate, self.profileUpdate, self.action) = (status, message, memoryUpdate, profileUpdate, action)
    }

    public static func rejected(_ message: String) -> NativeStorePersistReceipt { .init(status: .rejected, message: message) }
}

public struct NativeLiveStores: Sendable {
    public var learning: (@Sendable () async -> StudyAgentLearningContext)?
    public var profile: (@Sendable () async -> StudyAgentCourseProfileContext)?
    public var persistLearningUpdate: (@Sendable (StudyAgentLearningUpdate) async -> NativeStorePersistReceipt)?
    public var persistCourseProfileUpdate: (@Sendable (StudyAgentCourseProfileUpdate) async -> NativeStorePersistReceipt)?
    public var performNoteProposal: (@Sendable (StudyAgentNoteProposal) async -> NativeStorePersistReceipt)?
    public var performRelationProposal: (@Sendable (StudyAgentRelationProposal) async -> NativeStorePersistReceipt)?
    public var displayVisualization: (@Sendable (AgentVisualization, [AgentMessageContentBlock]) async -> NativeToolExecutionResult)?
    public var documentsRoot: URL?
    public var skillRegistry: NativeSkillRegistry
    public var startSubagent: (@Sendable (NativeSubagentRequest) async -> NativeSubagentResult)?
    public static let empty = NativeLiveStores()

    public init(
        learning: (@Sendable () async -> StudyAgentLearningContext)? = nil, profile: (@Sendable () async -> StudyAgentCourseProfileContext)? = nil,
        persistLearningUpdate: (@Sendable (StudyAgentLearningUpdate) async -> NativeStorePersistReceipt)? = nil,
        persistCourseProfileUpdate: (@Sendable (StudyAgentCourseProfileUpdate) async -> NativeStorePersistReceipt)? = nil,
        performNoteProposal: (@Sendable (StudyAgentNoteProposal) async -> NativeStorePersistReceipt)? = nil,
        performRelationProposal: (@Sendable (StudyAgentRelationProposal) async -> NativeStorePersistReceipt)? = nil,
        displayVisualization: (@Sendable (AgentVisualization, [AgentMessageContentBlock]) async -> NativeToolExecutionResult)? = nil,
        documentsRoot: URL? = nil, skillRegistry: NativeSkillRegistry = NativeSkillRegistry(), startSubagent: (@Sendable (NativeSubagentRequest) async -> NativeSubagentResult)? = nil
    ) {
        (self.learning, self.profile, self.persistLearningUpdate, self.persistCourseProfileUpdate, self.performNoteProposal) = (learning, profile, persistLearningUpdate, persistCourseProfileUpdate, performNoteProposal)
        (self.performRelationProposal, self.displayVisualization, self.documentsRoot, self.skillRegistry, self.startSubagent) = (performRelationProposal, displayVisualization, documentsRoot, skillRegistry, startSubagent)
    }
}
