import Foundation

public enum CoursePortableItemStorage: Codable, Equatable, Sendable {
    case courseOwned
    case sharedReference(sharedRelativePath: String, expectedContentDigest: String?)
    private enum Kind: String, Codable { case courseOwned, sharedReference }
    private enum CodingKeys: String, CodingKey { case kind, sharedRelativePath, expectedContentDigest }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .courseOwned: self = .courseOwned
        case .sharedReference:
            self = .sharedReference(sharedRelativePath: try c.decode(String.self, forKey: .sharedRelativePath),
                                    expectedContentDigest: try c.decodeIfPresent(String.self, forKey: .expectedContentDigest))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .courseOwned: try c.encode(Kind.courseOwned, forKey: .kind)
        case let .sharedReference(path, digest):
            try c.encode(Kind.sharedReference, forKey: .kind)
            try c.encode(path, forKey: .sharedRelativePath)
            try c.encodeIfPresent(digest, forKey: .expectedContentDigest)
        }
    }
}

public struct CoursePortableMetadata: Codable, Equatable, Sendable {
    public var title: String
    public var colorIndex: Int
    public var createdAt, updatedAt: Date
    public init(title: String, colorIndex: Int, createdAt: Date, updatedAt: Date) {
        (self.title, self.colorIndex, self.createdAt, self.updatedAt) = (title, colorIndex, createdAt, updatedAt)
    }
}

public struct CoursePortableItem: Codable, Equatable, Sendable {
    public var itemID, title, courseRelativePath: String
    public var kind: StudyItemKind
    public var isNotebookNote: Bool
    public var appearsInMaterials: Bool?
    public var storage: CoursePortableItemStorage
    public var contentRevision: UInt64
    public var contentDigest: String?
    public var fileByteCount: UInt64?
    public var fileModificationTimeNanoseconds: Int64?
    public var membershipCreatedAt: Date
    public init(
        itemID: String, title: String, kind: StudyItemKind, isNotebookNote: Bool,
        appearsInMaterials: Bool? = nil, courseRelativePath: String, storage: CoursePortableItemStorage,
        contentRevision: UInt64, contentDigest: String?, fileByteCount: UInt64? = nil,
        fileModificationTimeNanoseconds: Int64? = nil, membershipCreatedAt: Date
    ) {
        (self.itemID, self.title, self.kind, self.isNotebookNote, self.appearsInMaterials) = (itemID, title, kind, isNotebookNote, appearsInMaterials)
        (self.courseRelativePath, self.storage, self.contentRevision, self.contentDigest) = (courseRelativePath, storage, contentRevision, contentDigest)
        (self.fileByteCount, self.fileModificationTimeNanoseconds, self.membershipCreatedAt) = (fileByteCount, fileModificationTimeNanoseconds, membershipCreatedAt)
    }
    public var isCourseMaterial: Bool { appearsInMaterials ?? !isNotebookNote }
}

public struct CoursePortableNoteDraft: Codable, Equatable, Sendable {
    public var itemID, markdown: String
    public var baselineContentDigest: String?
    public init(itemID: String, markdown: String, baselineContentDigest: String?) {
        (self.itemID, self.markdown, self.baselineContentDigest) = (itemID, markdown, baselineContentDigest)
    }
}

public enum CourseKnowledgeProfileEntryKind: String, Codable, Equatable, Sendable { case concept }

public struct CourseKnowledgeProfileEntry: Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: CourseKnowledgeProfileEntryKind
    public var text: String
    public var createdAt, updatedAt: Date
    public init(id: UUID = UUID(), kind: CourseKnowledgeProfileEntryKind, text: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        (self.id, self.kind, self.text, self.createdAt, self.updatedAt) = (id, kind, text, createdAt, updatedAt)
    }
}

public struct CourseKnowledgeProfile: Codable, Equatable, Sendable {
    public var courseID: UUID
    public var revision: UInt64
    public var entries: [CourseKnowledgeProfileEntry]
    public var updatedAt: Date?
    public init(courseID: UUID, revision: UInt64 = 0, entries: [CourseKnowledgeProfileEntry] = [], updatedAt: Date? = nil) {
        (self.courseID, self.revision, self.entries, self.updatedAt) = (courseID, revision, entries, updatedAt)
    }
    private enum CodingKeys: String, CodingKey { case courseID, revision, entries, updatedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (courseID, revision, updatedAt) = (try c.decode(UUID.self, forKey: .courseID), try c.decode(UInt64.self, forKey: .revision), try c.decodeIfPresent(Date.self, forKey: .updatedAt))
        entries = (try? c.decodeIfPresent([CourseKnowledgeProfileEntry].self, forKey: .entries)) ?? []
    }
}

public enum CoursePortableStateError: LocalizedError, Equatable {
    case unsupportedSchema, courseIdentityMismatch, invalidMetadata, missingCourseItem
    case invalidItemStorage, duplicateItemID, duplicateItemPath, unsafeRelativePath
    case invalidChatScope, duplicateChatID, crossCourseReference, invalidLearningMemoryScope
    case invalidCourseKnowledgeProfile, invalidRelation, invalidStudyLocation
    case invalidResumePoint, invalidNoteDraft, writeVerificationFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema: "课程状态版本不受支持。"
        case .courseIdentityMismatch: "课程状态与课程身份不一致。"
        case .invalidMetadata: "课程状态中的课程信息无效。"
        case .missingCourseItem: "课程成员缺少可携带的资料记录。"
        case .invalidItemStorage: "课程资料的存储归属与课程不一致。"
        case .duplicateItemID: "课程状态包含重复的资料 ID。"
        case .duplicateItemPath: "课程状态包含重复的资料路径。"
        case .unsafeRelativePath: "课程状态包含不安全的相对路径。"
        case .invalidChatScope: "课程状态包含不属于本课程的对话。"
        case .duplicateChatID: "课程状态包含重复的对话 ID。"
        case .crossCourseReference: "课程状态包含跨课程引用。"
        case .invalidLearningMemoryScope: "课程学习记忆的作用域不正确。"
        case .invalidCourseKnowledgeProfile: "课程档案包含无效或越界的内容。"
        case .invalidRelation: "课程状态包含无效的文稿与笔记关系。"
        case .invalidStudyLocation: "课程状态包含无效的阅读位置。"
        case .invalidResumePoint: "课程状态包含无效的继续学习位置。"
        case .invalidNoteDraft: "课程状态包含无效的笔记草稿。"
        case .writeVerificationFailed: "课程状态写入后无法通过完整性校验，已停止提交。"
        }
    }
}

public struct CoursePortableState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "tif", "tiff", "bmp"]

    public var courseID: UUID
    public var schemaVersion: Int
    public var revision: UInt64
    public var savedAt: Date
    public var metadata: CoursePortableMetadata
    public var items: [CoursePortableItem]
    public var studySessions: [StudySession]
    public var learningMemoryState: ScopedLearningMemoryState?
    public var courseKnowledgeProfile: CourseKnowledgeProfile?
    public var noteSourceLinks: [NoteSourceLink]
    public var studyLocationsByItemID: [String: StudyLocation]
    public var resumePoint: CourseResumePoint?
    public var pendingNoteDrafts: [CoursePortableNoteDraft]

    public init(
        courseID: UUID, schemaVersion: Int = currentSchemaVersion, revision: UInt64, savedAt: Date,
        metadata: CoursePortableMetadata, items: [CoursePortableItem], studySessions: [StudySession],
        learningMemoryState: ScopedLearningMemoryState?, courseKnowledgeProfile: CourseKnowledgeProfile? = nil,
        noteSourceLinks: [NoteSourceLink], studyLocationsByItemID: [String: StudyLocation],
        resumePoint: CourseResumePoint?, pendingNoteDrafts: [CoursePortableNoteDraft]
    ) {
        (self.courseID, self.schemaVersion, self.revision, self.savedAt, self.metadata) = (courseID, schemaVersion, revision, savedAt, metadata)
        (self.items, self.studySessions, self.learningMemoryState, self.courseKnowledgeProfile) = (items, studySessions, learningMemoryState, courseKnowledgeProfile)
        (self.noteSourceLinks, self.studyLocationsByItemID, self.resumePoint, self.pendingNoteDrafts) = (noteSourceLinks, studyLocationsByItemID, resumePoint, pendingNoteDrafts)
    }

    public func validated(expectedCourseID: UUID) throws -> CoursePortableState {
        guard (1...Self.currentSchemaVersion).contains(schemaVersion) else { throw CoursePortableStateError.unsupportedSchema }
        guard courseID == expectedCourseID else { throw CoursePortableStateError.courseIdentityMismatch }
        guard !metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CoursePortableStateError.invalidMetadata }

        var (itemIDs, itemPaths, noteItemIDs, materialItemIDs) = (Set<String>(), Set<String>(), Set<String>(), Set<String>())
        var keptItems: [CoursePortableItem] = []
        for item in items {
            guard Self.isSafeRelativePath(item.courseRelativePath) else { throw CoursePortableStateError.unsafeRelativePath }
            if itemPaths.contains(item.courseRelativePath) { continue }
            guard !item.itemID.isEmpty, itemIDs.insert(item.itemID).inserted else { throw CoursePortableStateError.duplicateItemID }
            itemPaths.insert(item.courseRelativePath)
            guard Self.hasValidRoleAndKind(item) else { throw CoursePortableStateError.invalidItemStorage }
            if case let .sharedReference(path, digest) = item.storage {
                guard Self.isStrictCommonPath(path, isNotebookNote: item.isNotebookNote),
                      let digest, Self.isSHA256(digest), item.contentDigest == digest else { throw CoursePortableStateError.invalidItemStorage }
            }
            keptItems.append(item)
            if item.isNotebookNote { noteItemIDs.insert(item.itemID) }
            if item.isCourseMaterial { materialItemIDs.insert(item.itemID) }
        }

        var state = self
        state.items = keptItems
        state.noteSourceLinks = noteSourceLinks.filter { noteItemIDs.contains($0.noteItemID) && materialItemIDs.contains($0.sourceItemID) && $0.noteItemID != $0.sourceItemID }
        state.studyLocationsByItemID = studyLocationsByItemID.filter { materialItemIDs.contains($0.key) && $0.value.itemID == $0.key }
        if var point = resumePoint, point.courseID == courseID {
            if let itemID = point.materialLocation?.itemID, !materialItemIDs.contains(itemID) { point.materialLocation = nil }
            if let noteID = point.noteItemID, !noteItemIDs.contains(noteID) { point.noteItemID = nil }
            state.resumePoint = (point.materialLocation == nil && point.chatID == nil && point.noteItemID == nil) ? nil : point
        } else { state.resumePoint = nil }
        var seenDraftIDs = Set<String>()
        state.pendingNoteDrafts = pendingNoteDrafts.filter { noteItemIDs.contains($0.itemID) && seenDraftIDs.insert($0.itemID).inserted }

        let relationsByID = Dictionary(state.noteSourceLinks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard relationsByID.count == state.noteSourceLinks.count else { throw CoursePortableStateError.invalidRelation }
        if let profile = courseKnowledgeProfile {
            guard profile.courseID == courseID, Set(profile.entries.map(\.id)).count == profile.entries.count,
                  profile.entries.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw CoursePortableStateError.invalidCourseKnowledgeProfile
            }
        }

        var (chatIDs, messageIDsByChatID) = (Set<UUID>(), [UUID: Set<UUID>]())
        let memoryIDs = Set(learningMemoryState?.entries.map(\.id) ?? [])
        for session in schemaVersion == 1 ? studySessions : [] {
            guard session.courseID == courseID, session.scopeNeedsReview == false,
                  session.focusItemIDs.allSatisfy(itemIDs.contains),
                  session.materialItemID.map(materialItemIDs.contains) ?? true else { throw CoursePortableStateError.invalidChatScope }
            guard chatIDs.insert(session.id).inserted else { throw CoursePortableStateError.duplicateChatID }
            let msgIDs = Set(session.messages.map(\.id))
            guard msgIDs.count == session.messages.count else { throw CoursePortableStateError.invalidChatScope }
            messageIDsByChatID[session.id] = msgIDs
            try validateV1Messages(session.messages, chatID: session.id, itemIDs: itemIDs, noteItemIDs: noteItemIDs,
                                   materialItemIDs: materialItemIDs, relationsByID: relationsByID, memoryIDs: memoryIDs)
        }

        if let mem = learningMemoryState {
            guard mem.scope == .course(courseID), Set(mem.entries.map(\.id)).count == mem.entries.count else {
                throw CoursePortableStateError.invalidLearningMemoryScope
            }
            func validRef(_ sid: UUID?, _ mid: UUID?) -> Bool {
                if schemaVersion == 2 { return sid != nil || mid == nil }
                guard let sid else { return mid == nil }
                return messageIDsByChatID[sid].map { ids in mid.map(ids.contains) ?? true } ?? false
            }
            for e in mem.entries where !validRef(e.sessionID, e.messageID) || !(e.revisions ?? []).allSatisfy({ validRef($0.sessionID, $0.messageID) }) {
                throw CoursePortableStateError.invalidLearningMemoryScope
            }
        }
        if schemaVersion != 2, let chatID = state.resumePoint?.chatID, !chatIDs.contains(chatID) { state.resumePoint = nil }
        return state
    }

    private func validateV1Messages(
        _ messages: [AgentMessage], chatID: UUID, itemIDs: Set<String>, noteItemIDs: Set<String>,
        materialItemIDs: Set<String>, relationsByID: [UUID: NoteSourceLink], memoryIDs: Set<UUID>
    ) throws {
        for message in messages {
            guard message.toolTrace.isEmpty else { throw CoursePortableStateError.crossCourseReference }
            for s in message.sources {
                guard s.kind != .discussion, s.courseID.map({ $0 == courseID }) ?? true, s.itemID.map(itemIDs.contains) ?? true,
                      s.kind != .material || (s.itemID.map(materialItemIDs.contains) ?? true),
                      s.kind != .note || (s.itemID.map(noteItemIDs.contains) ?? true) else { throw CoursePortableStateError.crossCourseReference }
            }
            for a in message.actions {
                guard a.targetItemID.map(itemIDs.contains) ?? true, a.sourceItemID.map(itemIDs.contains) ?? true,
                      a.targetItemID.map(noteItemIDs.contains) ?? true,
                      a.kind != .createRelation || (a.sourceItemID.map(materialItemIDs.contains) ?? true) else { throw CoursePortableStateError.crossCourseReference }
                if let relID = a.createdRelationID {
                    guard a.kind == .createRelation, let rel = relationsByID[relID],
                          rel.noteItemID == a.targetItemID, rel.sourceItemID == a.sourceItemID else { throw CoursePortableStateError.invalidRelation }
                }
            }
            if let update = message.memoryUpdate, !update.memoryIDs.allSatisfy(memoryIDs.contains) { throw CoursePortableStateError.crossCourseReference }
            if let origin = message.origin, origin.courseID != courseID || origin.chatID != chatID { throw CoursePortableStateError.crossCourseReference }
        }
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !String($0).precomposedStringWithCanonicalMapping.lowercased().hasPrefix(".") }
    }
    private static func hasValidRoleAndKind(_ item: CoursePortableItem) -> Bool {
        let parts = item.courseRelativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, let first = parts.first, let file = parts.last,
              !file.isEmpty, !file.hasPrefix("."), kind(forFileName: file) == item.kind else { return false }
        let isNotePath = first == "笔记" && item.kind == .markdown
        return item.isNotebookNote ? (isNotePath || (first == "文稿" && item.kind == .markdown)) : !isNotePath
    }
    private static func isStrictCommonPath(_ path: String, isNotebookNote: Bool) -> Bool {
        guard isSafeRelativePath(path) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].hasPrefix(".") else { return false }
        let detected = kind(forFileName: parts[1])
        return isNotebookNote
            ? (parts[0] == "通用笔记" || parts[0] == "通用资料") && detected == .markdown
            : (parts[0] == "通用资料" || parts[0] == "共享文稿") && detected != nil
    }
    private static func kind(forFileName fileName: Substring) -> StudyItemKind? {
        let ext = (String(fileName) as NSString).pathExtension.lowercased()
        if StudyItemKind.materialExtensions.contains(ext) { return StudyItemKind.detect(from: URL(fileURLWithPath: String(fileName))) }
        return imageExtensions.contains(ext) ? .text : nil
    }
    private static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }
}
