import Foundation

public struct WorkspaceResumePoint: Codable, Sendable {
    public var materialID, noteID: String?
    public var chatID: UUID?
    public var draft: String
    public var order: [WorkspacePaneRole]
    public var reader, notes, chat: Bool

    public init(
        materialID: String?, noteID: String?, chatID: UUID?, draft: String,
        order: [WorkspacePaneRole], reader: Bool, notes: Bool, chat: Bool
    ) {
        (self.materialID, self.noteID, self.chatID, self.draft) = (materialID, noteID, chatID, draft)
        (self.order, self.reader, self.notes, self.chat) = (order, reader, notes, chat)
    }
}
