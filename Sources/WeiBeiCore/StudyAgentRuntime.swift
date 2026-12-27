import Foundation

public enum StudyAgentCurrentTurnEvidence {
    private static let prefixes = ["[用户：本轮]", "[会话：当前]"]
    private static let quotes = CharacterSet(charactersIn: "\"'“”‘’")
    public static func matches(_ evidence: String, question: String) -> Bool {
        guard let prefix = prefixes.first(where: evidence.hasPrefix) else { return false }
        let statement = String(evidence.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
        guard statement.count >= 2 else { return false }
        func isSep(_ c: Character) -> Bool { c.isWhitespace || c.isPunctuation }
        var start = question.startIndex
        while start < question.endIndex, let r = question.range(of: statement, range: start..<question.endIndex) {
            let left = r.lowerBound == question.startIndex || isSep(question[question.index(before: r.lowerBound)])
            let right = r.upperBound == question.endIndex || isSep(question[r.upperBound])
            if left && right { return true }
            start = r.upperBound
        }
        return false
    }
}

public struct StudyAgentCourseCatalogItem: Codable, Equatable, Sendable {
    public var id, title, subtitle, kind, role: String
    public var isCurrentMaterial = false, isCurrentNote = false
    public var linkedItemIDs: [String] = [], tags: [String] = []
}

public extension StudyAgentCourseCatalogItem {
    init(item: StudyAgentCourseItem) {
        self.init(id: item.id, title: item.title, subtitle: item.subtitle, kind: item.kind, role: item.role,
                  isCurrentMaterial: item.isCurrentMaterial, isCurrentNote: item.isCurrentNote,
                  linkedItemIDs: item.linkedItemIDs, tags: item.tags)
    }
}

public struct StudyAgentCourseItem: Codable, Equatable, Sendable {
    public var id, title, subtitle, kind, role, searchText: String
    public var isCurrentMaterial, isCurrentNote, isTruncated: Bool
    public var linkedItemIDs, headings, tags: [String]
    public var indexedPageCount, totalPageCount: Int?
    public var uncoveredPageNumbers, failedPageNumbers: [Int]?
    public var failedPageReasons: [Int: String]?
    public init(
        id: String, title: String, subtitle: String, kind: String, role: String,
        isCurrentMaterial: Bool = false, isCurrentNote: Bool = false,
        linkedItemIDs: [String] = [], headings: [String] = [], tags: [String] = [],
        searchText: String = "", isTruncated: Bool = false,
        indexedPageCount: Int? = nil, totalPageCount: Int? = nil,
        uncoveredPageNumbers: [Int]? = nil, failedPageNumbers: [Int]? = nil, failedPageReasons: [Int: String]? = nil
    ) {
        (self.id, self.title, self.subtitle, self.kind, self.role) = (id, title, subtitle, kind, role)
        (self.isCurrentMaterial, self.isCurrentNote, self.isTruncated, self.searchText) = (isCurrentMaterial, isCurrentNote, isTruncated, searchText)
        (self.linkedItemIDs, self.headings, self.tags) = (linkedItemIDs, headings, tags)
        (self.indexedPageCount, self.totalPageCount, self.uncoveredPageNumbers, self.failedPageNumbers, self.failedPageReasons) = (indexedPageCount, totalPageCount, uncoveredPageNumbers, failedPageNumbers, failedPageReasons)
    }
}

public struct StudyAgentCourseRelation: Codable, Equatable, Hashable, Sendable {
    public var noteItemID, sourceItemID: String
}

public struct StudyAgentCourseContext: Codable, Equatable, Sendable {
    public var title: String
    public var catalog: [StudyAgentCourseCatalogItem]
    public var items: [StudyAgentCourseItem]
    public var relations: [StudyAgentCourseRelation]
    public var isTruncated: Bool
    public static let empty = StudyAgentCourseContext(title: "Course")
    public init(
        title: String, catalog: [StudyAgentCourseCatalogItem] = [], items: [StudyAgentCourseItem] = [],
        relations: [StudyAgentCourseRelation] = [], isTruncated: Bool = false
    ) {
        (self.title, self.items, self.relations, self.isTruncated) = (title, items, relations, isTruncated)
        self.catalog = catalog.isEmpty ? items.map(StudyAgentCourseCatalogItem.init(item:)) : catalog
    }
}

public enum StudyAgentScopeKind: String, Codable, Equatable, Sendable { case course, global }

public struct StudyAgentFileIdentity: Codable, Equatable, Sendable {
    public var volumeID, fileID, birthTimeSeconds, birthTimeNanoseconds: String
    public init(_ identity: ImportedFileIdentity) {
        (volumeID, fileID, birthTimeSeconds, birthTimeNanoseconds) = (String(identity.volumeID), String(identity.fileID), String(identity.birthTimeSeconds), String(identity.birthTimeNanoseconds))
    }
}

public struct StudyAgentProjectItem: Codable, Equatable, Sendable {
    public var itemID, title, kind, role, relativePath, resolvedPath: String
    public var entryIdentity, targetIdentity: StudyAgentFileIdentity?
    public var isShared: Bool
    public var courseIDs, courseTitles: [String]
    public var sourceRevision: String?
    public init(
        itemID: String, title: String, kind: String, role: String, relativePath: String, resolvedPath: String,
        entryIdentity: StudyAgentFileIdentity?, targetIdentity: StudyAgentFileIdentity?, isShared: Bool,
        courseIDs: [String] = [], courseTitles: [String] = [], sourceRevision: String? = nil
    ) {
        (self.itemID, self.title, self.kind, self.role, self.relativePath, self.resolvedPath) = (itemID, title, kind, role, relativePath, resolvedPath)
        (self.entryIdentity, self.targetIdentity, self.isShared, self.courseIDs, self.courseTitles, self.sourceRevision) = (entryIdentity, targetIdentity, isShared, courseIDs, courseTitles, sourceRevision)
    }
}

public struct StudyAgentProjectScope: Codable, Equatable, Sendable {
    public var kind: StudyAgentScopeKind
    public var chatID: String
    public var courseID, courseTitle, rootPath: String?
    public var rootIdentity: StudyAgentFileIdentity?
    public var items: [StudyAgentProjectItem]
    public var isTruncated: Bool
    public static let empty = StudyAgentProjectScope(kind: .global, chatID: "")
    public init(
        kind: StudyAgentScopeKind, chatID: String, courseID: String? = nil, courseTitle: String? = nil,
        rootPath: String? = nil, rootIdentity: StudyAgentFileIdentity? = nil,
        items: [StudyAgentProjectItem] = [], isTruncated: Bool = false
    ) {
        (self.kind, self.chatID, self.courseID, self.courseTitle) = (kind, chatID, courseID, courseTitle)
        (self.rootPath, self.rootIdentity, self.items, self.isTruncated) = (rootPath, rootIdentity, items, isTruncated)
    }
}

public struct StudyAgentFocus: Codable, Hashable, Sendable {
    public var chatID, actionSource: String
    public var courseID, materialItemID, materialTitle, sectionTitle, sectionLocationID, selectionText: String?
    public var pageIndex, sectionOrdinal: Int?
    public init(
        chatID: String, courseID: String?, materialItemID: String?, materialTitle: String?,
        pageIndex: Int?, sectionTitle: String?, sectionLocationID: String?,
        sectionOrdinal: Int?, selectionText: String?, actionSource: String
    ) {
        (self.chatID, self.courseID, self.materialItemID, self.materialTitle, self.pageIndex) = (chatID, courseID, materialItemID, materialTitle, pageIndex)
        (self.sectionTitle, self.sectionLocationID, self.sectionOrdinal, self.selectionText, self.actionSource) = (sectionTitle, sectionLocationID, sectionOrdinal, selectionText, actionSource)
    }
}

public enum StudyAgentHostToolRequest: Equatable, Sendable {
    case discussionSearch(query: String?, itemID: String?, allChats: Bool)
    case discussionRead(chatID: UUID)
    case courseMap(scope: StudyAgentSourceScope, scopeID: String?, name: String?, cursor: String?, limit: Int)
    case workspaceSearch(query: String, scope: StudyAgentSourceScope, scopeID: String?, cursor: String?, limit: Int)
    case courseRead(itemID: String, page: Int?, location: String?, cursor: String?, maximumCharacters: Int)
    case retryFailedPDFPages(itemID: String)
    case webOpen(url: String, cursor: String?, maximumCharacters: Int)
}

public struct StudyAgentWebPage: Codable, Equatable, Sendable {
    public var url, title, text: String
    public var isTruncated: Bool
    public var links: [String]
    public init(url: String, title: String, text: String, isTruncated: Bool, links: [String] = []) { (self.url, self.title, self.text, self.isTruncated, self.links) = (url, title, text, isTruncated, links) }
}

public struct StudyAgentHostToolItem: Codable, Equatable, Sendable {
    public var item: StudyAgentCourseItem
    public var relativePath, sourceRevision, availability: String?
    public var courseIDs, courseTitles: [String]
    public var page: Int?
    public var source: AgentReplySource?
    public init(item: StudyAgentCourseItem, relativePath: String? = nil, courseIDs: [String] = [], courseTitles: [String] = [], sourceRevision: String? = nil, source: AgentReplySource? = nil, availability: String? = nil) {
        (self.item, self.relativePath, self.courseIDs, self.courseTitles) = (item, relativePath, courseIDs, courseTitles)
        (self.sourceRevision, self.source, self.availability, self.page) = (sourceRevision, source, availability, source?.pageIndex.map { $0 + 1 })
    }
}

public struct StudyAgentDiscussionMessage: Codable, Equatable, Sendable {
    public var role: AgentRole
    public var completionState: AgentReplyCompletionState
    public var source: AgentReplySource
    public init(role: AgentRole, completionState: AgentReplyCompletionState, source: AgentReplySource) { (self.role, self.completionState, self.source) = (role, completionState, source) }
}

public struct StudyAgentDiscussion: Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var sourceTitle, selection: String?
    public var lastQuestionAt: Date?
    public var messages: [StudyAgentDiscussionMessage]?
    public init(id: UUID, title: String, sourceTitle: String? = nil, selection: String? = nil, lastQuestionAt: Date? = nil, messages: [StudyAgentDiscussionMessage]? = nil) {
        (self.id, self.title, self.sourceTitle, self.selection, self.lastQuestionAt, self.messages) = (id, title, sourceTitle, selection, lastQuestionAt, messages)
    }
}

public struct StudyAgentHostToolResult: Codable, Equatable, Sendable {
    public var discussions: [StudyAgentDiscussion]?
    public var scope: StudyAgentSourceScope?
    public var scopeID, nextCursor, sourceRevision: String?
    public var coverage: [StudyAgentHostToolItem]?
    public var query: String
    public var items: [StudyAgentHostToolItem]
    public var webPages: [StudyAgentWebPage]
    public var total: Int?
    public init(
        query: String, items: [StudyAgentHostToolItem], webPages: [StudyAgentWebPage] = [],
        total: Int? = nil, nextCursor: String? = nil, sourceRevision: String? = nil,
        scope: StudyAgentSourceScope? = nil, scopeID: String? = nil,
        coverage: [StudyAgentHostToolItem]? = nil, discussions: [StudyAgentDiscussion]? = nil
    ) {
        (self.scope, self.scopeID, self.coverage, self.discussions, self.query) = (scope, scopeID, coverage, discussions, query)
        (self.items, self.webPages, self.total, self.nextCursor, self.sourceRevision) = (items, webPages, total, nextCursor, sourceRevision)
    }
}

public typealias StudyAgentHostToolHandler = @Sendable (StudyAgentHostToolRequest) async throws -> StudyAgentHostToolResult

public struct StudyAgentVisualAsset: Codable, Equatable, Sendable {
    public var id, filePath, mediaType: String
    public init(id: String, filePath: String, mediaType: String) { (self.id, self.filePath, self.mediaType) = (id, filePath, mediaType) }
}

public struct StudyAgentSessionSnapshot: Codable, Equatable, Sendable {
    public var id, title, summary, phase: String
    public var focusItemIDs: [String]
    public var turnCount: Int
    public init(id: String, title: String, summary: String, phase: String, focusItemIDs: [String], turnCount: Int) {
        (self.id, self.title, self.summary, self.phase, self.focusItemIDs, self.turnCount) = (id, title, summary, phase, focusItemIDs, turnCount)
    }
}

public struct StudyAgentLearningContext: Codable, Equatable, Sendable {
    public var memoryRevision: UInt64
    public var lastLocation: StudyLocation?
    public var memories: [LearningMemoryEntry]
    public var session: StudyAgentSessionSnapshot?
    public static let empty = StudyAgentLearningContext()
    public init(memoryRevision: UInt64 = 0, lastLocation: StudyLocation? = nil, memories: [LearningMemoryEntry] = [], session: StudyAgentSessionSnapshot? = nil) {
        (self.memoryRevision, self.lastLocation, self.memories, self.session) = (memoryRevision, lastLocation, memories, session)
    }
}

public struct StudyAgentCourseProfileEntry: Codable, Equatable, Sendable {
    public var id, kind, text: String
    public init(id: String, kind: String, text: String) { (self.id, self.kind, self.text) = (id, kind, text) }
}

public struct StudyAgentCourseProfileContext: Codable, Equatable, Sendable {
    public var revision: UInt64
    public var entries: [StudyAgentCourseProfileEntry]
    public static let empty = StudyAgentCourseProfileContext()
    public init(revision: UInt64 = 0, entries: [StudyAgentCourseProfileEntry] = []) { (self.revision, self.entries) = (revision, entries) }
}

public struct AgentRequestContext: Codable, Hashable, Sendable {
    public var question, materialTitle, noteTitle: String
    public var noteItemID, selectionTitle, selectionText: String?
    public var selectionSources: [AgentReplySource]
    public var focus: StudyAgentFocus?
    public init(_ r: StudyAgentRequest) {
        (question, materialTitle, noteTitle, noteItemID) = (r.question, r.materialTitle, r.noteTitle, r.noteItemID)
        (selectionTitle, selectionText, selectionSources, focus) = (r.selectionTitle, r.selectionText, r.selectionSources, r.focus)
    }
}

public struct StudyAgentRequest: Sendable {
    public var reasoningEffort: String?
    public var id: UUID
    public var reusingLastUserMessage, materialIsTruncated: Bool
    public var question, materialTitle, materialText, noteTitle, noteText, contextRevision: String
    public var noteItemID, noteBaselineContentDigest, selectionTitle, selectionText: String?
    public var selectionSources, knownSources: [AgentReplySource]
    public var userEvidence: [String: String]
    public var courseContext: StudyAgentCourseContext
    public var projectScope: StudyAgentProjectScope
    public var focus: StudyAgentFocus?
    public var visualAssets: [StudyAgentVisualAsset]
    public var learningContext: StudyAgentLearningContext
    public var courseProfile: StudyAgentCourseProfileContext
    public var language: WeiBeiInterfaceLanguage
    public var confirmedNotes: [StudyAgentPersistedNoteRef]
    public init(
        id: UUID = UUID(), reusingLastUserMessage: Bool = false, question: String,
        materialTitle: String, materialText: String, materialIsTruncated: Bool = false,
        noteTitle: String, noteText: String, noteItemID: String? = nil,
        noteBaselineContentDigest: String? = nil, selectionTitle: String? = nil,
        selectionText: String? = nil, selectionSources: [AgentReplySource] = [],
        knownSources: [AgentReplySource] = [], userEvidence: [String: String] = [:],
        courseContext: StudyAgentCourseContext = .empty, projectScope: StudyAgentProjectScope = .empty,
        focus: StudyAgentFocus? = nil, visualAssets: [StudyAgentVisualAsset] = [],
        learningContext: StudyAgentLearningContext = .empty, courseProfile: StudyAgentCourseProfileContext = .empty,
        language: WeiBeiInterfaceLanguage = .chinese, contextRevision: String,
        confirmedNotes: [StudyAgentPersistedNoteRef] = [], reasoningEffort: String? = nil
    ) {
        (self.reasoningEffort, self.id, self.reusingLastUserMessage) = (reasoningEffort, id, reusingLastUserMessage)
        (self.question, self.materialTitle, self.materialText, self.materialIsTruncated) = (question, materialTitle, materialText, materialIsTruncated)
        (self.noteTitle, self.noteText, self.noteItemID, self.noteBaselineContentDigest) = (noteTitle, noteText, noteItemID, noteBaselineContentDigest)
        (self.selectionTitle, self.selectionText, self.selectionSources, self.knownSources) = (selectionTitle, selectionText, selectionSources, knownSources)
        (self.userEvidence, self.courseContext, self.projectScope, self.focus, self.visualAssets) = (userEvidence, courseContext, projectScope, focus, visualAssets)
        (self.learningContext, self.courseProfile, self.language, self.contextRevision, self.confirmedNotes) = (learningContext, courseProfile, language, contextRevision, confirmedNotes)
    }
}

public struct StudyAgentPersistedNoteRef: Sendable, Equatable {
    public var itemID, title: String
    public init(itemID: String, title: String) { (self.itemID, self.title) = (itemID, title) }
}

public struct StudyAgentNoteProposal: Codable, Equatable, Sendable {
    public var markdown: String
    public var evidence: [String]
    public var contextRevision: String
    public var userRequested: Bool = false
}

public struct StudyAgentRelationProposal: Codable, Equatable, Sendable {
    public var noteItemID, sourceItemID, contextRevision: String
    public var userRequested: Bool = false
}

public struct StudyAgentMemoryUpdateEntry: Codable, Equatable, Sendable {
    public var memoryID: String?
    public var kind: LearningMemoryKind
    public var text, evidence: String
    public var origin: LearningMemoryOrigin
    public init(memoryID: String? = nil, kind: LearningMemoryKind, text: String, evidence: String, origin: LearningMemoryOrigin) {
        (self.memoryID, self.kind, self.text, self.evidence, self.origin) = (memoryID, kind, text, evidence, origin)
    }
}

public struct StudyAgentMemoryResolution: Codable, Equatable, Sendable {
    public var memoryID, text, evidence: String
    public init(memoryID: String, text: String, evidence: String) { (self.memoryID, self.text, self.evidence) = (memoryID, text, evidence) }
}

public struct StudyAgentLearningUpdate: Codable, Equatable, Sendable {
    public var contextRevision: String
    public var memoryRevision: UInt64
    public var sessionSummary: String?
    public var suggestedPhase: StudyPhase?
    public var suggestedNext: [String]
    public var entries: [StudyAgentMemoryUpdateEntry]
    public var resolutions: [StudyAgentMemoryResolution]
    public init(
        contextRevision: String, memoryRevision: UInt64, sessionSummary: String? = nil,
        suggestedPhase: StudyPhase? = nil, suggestedNext: [String] = [],
        entries: [StudyAgentMemoryUpdateEntry] = [], resolutions: [StudyAgentMemoryResolution] = []
    ) {
        (self.contextRevision, self.memoryRevision, self.sessionSummary, self.suggestedPhase) = (contextRevision, memoryRevision, sessionSummary, suggestedPhase)
        (self.suggestedNext, self.entries, self.resolutions) = (suggestedNext, entries, resolutions)
    }
}

public struct StudyAgentCourseProfileUpdateEntry: Codable, Equatable, Sendable {
    public var entryID: String?
    public var kind: CourseKnowledgeProfileEntryKind
    public var text: String
    public init(entryID: String? = nil, kind: CourseKnowledgeProfileEntryKind, text: String) { (self.entryID, self.kind, self.text) = (entryID, kind, text) }
}

public struct StudyAgentCourseProfileUpdate: Codable, Equatable, Sendable {
    public var contextRevision, checkpoint: String
    public var profileRevision: UInt64
    public var entries: [StudyAgentCourseProfileUpdateEntry]
    public var removedEntryIDs: [String]
    public init(
        contextRevision: String, profileRevision: UInt64, checkpoint: String,
        entries: [StudyAgentCourseProfileUpdateEntry], removedEntryIDs: [String] = []
    ) {
        (self.contextRevision, self.profileRevision, self.checkpoint, self.entries, self.removedEntryIDs) = (contextRevision, profileRevision, checkpoint, entries, removedEntryIDs)
    }
}

public struct StudyAgentLoadedSkill: Codable, Equatable, Sendable {
    public var id, name, version, sha256: String
    public var byteCount: Int
    public var relativePath, loadedAtContextRevision: String
}

public struct StudyAgentReply: Equatable, Sendable {
    public var text: String
    public var contentBlocks: [AgentMessageContentBlock]
    public var sources: [AgentReplySource]
    public var appliedMemoryUpdate: AgentReplyMemoryUpdate?
    public var appliedProfileUpdate: AgentReplyProfileUpdate?
    public var loadedSkills: [StudyAgentLoadedSkill]
    public var readItemIDs, toolTrace: [String]
    public init(
        text: String, contentBlocks: [AgentMessageContentBlock] = [], sources: [AgentReplySource] = [],
        appliedMemoryUpdate: AgentReplyMemoryUpdate? = nil, appliedProfileUpdate: AgentReplyProfileUpdate? = nil,
        loadedSkills: [StudyAgentLoadedSkill] = [], readItemIDs: [String] = [], toolTrace: [String] = []
    ) {
        (self.text, self.contentBlocks, self.sources, self.appliedMemoryUpdate) = (text, contentBlocks, sources, appliedMemoryUpdate)
        (self.appliedProfileUpdate, self.loadedSkills, self.readItemIDs, self.toolTrace) = (appliedProfileUpdate, loadedSkills, readItemIDs, toolTrace)
    }
}

public enum StudyAgentProgress: Equatable, Sendable {
    case preparing
    case usingTool(String, String?)
    case toolActivity(AgentToolActivity)
    case text(String, [AgentMessageContentBlock], [AgentReplySource])
    case visualization(AgentVisualization, [AgentMessageContentBlock])
}

public typealias StudyAgentProgressHandler = @Sendable (StudyAgentProgress) async -> Void
public typealias StudyAgentSessionTitleHandler = @Sendable (String) async -> Void

public enum AgentFailureKind: String, Codable, Equatable, Sendable {
    case offline, certificateRejected, secureConnectionFailed, requestRejected, unauthorized, rateLimited, insufficientQuota
    case modelUnavailable, serverError, timedOut, cancelled, generic, truncated, paused, refused, emptyReply

    private var copy: (title: (String, String), guidance: (String, String)) {
        switch self {
        case .offline: (("网络不可用", "Network unavailable"), ("请检查本机网络后重试。", "Check your network connection, then retry."))
        case .certificateRejected: (("服务器证书验证失败", "Server certificate verification failed"), ("请检查系统日期、服务地址和代理设置，或换个网络重试。", "Check the system date, service URL and proxy settings, or try another network."))
        case .secureConnectionFailed: (("无法建立安全连接", "Secure connection failed"), ("请检查服务地址、服务器证书和代理设置，或换个网络重试。", "Check the service URL, server certificate and proxy settings, or try another network."))
        case .requestRejected: (("模型服务未接受请求", "Model service rejected the request"), ("请检查所选模型、服务地址或请求内容后重试。", "Check the selected model, service URL, or request content, then retry."))
        case .unauthorized: (("认证已失效", "Authentication expired"), ("请在当前对话中点「重新连接」，重新登录或填写 API Key。", "Choose Reconnect in this conversation to sign in again or enter an API key."))
        case .rateLimited: (("请求过于频繁", "Rate limited"), ("请稍后再试，或更换模型或服务商。", "Wait a moment, or switch model or service."))
        case .insufficientQuota: (("额度不足", "Quota exhausted"), ("请到服务商账户查看额度，或在当前对话中点「重新连接」更换服务商。", "Check your quota with the provider, or choose Reconnect in this conversation to switch providers."))
        case .modelUnavailable: (("请求被拒 · 检查所选模型", "Request rejected · check the selected model"), ("请在当前对话中点「更换模型」，选择可用模型后重试。", "Choose Change Model in this conversation, select an available model, then retry."))
        case .serverError: (("模型服务暂时不可用", "Model service temporarily unavailable"), ("服务端异常，请稍后重试。", "The server had an error. Try again shortly."))
        case .timedOut: (("请求超时", "Request timed out"), ("可以缩短问题或稍后重试。", "Try a shorter question, or retry later."))
        case .cancelled: (("已取消", "Cancelled"), ("本次请求已取消。", "This request was cancelled."))
        case .truncated: (("回答未完成：达到长度限制", "Incomplete: output limit reached"), ("已收到的内容已保留，可以继续提问。", "The received content is preserved. You can continue the conversation."))
        case .paused: (("回答已暂停，尚未完成", "Response paused and incomplete"), ("已收到的内容已保留，可以继续提问。", "The received content is preserved. You can continue the conversation."))
        case .refused: (("模型拒绝了这次请求", "The model declined this request"), ("可以调整问题后再发送。", "You can revise the question and send it again."))
        case .emptyReply: (("模型没有返回内容", "The model returned no content"), ("可以重试这次回答。", "You can retry this response."))
        case .generic: (("请求失败", "Request failed"), ("可直接重试。", "You can retry."))
        }
    }

    public func title(language: WeiBeiInterfaceLanguage) -> String { language.text(copy.title.0, copy.title.1) }
    public func guidance(language: WeiBeiInterfaceLanguage) -> String { language.text(copy.guidance.0, copy.guidance.1) }
    public var isRetryable: Bool { self != .refused && self != .insufficientQuota }
    public func partialFailureNotice(language: WeiBeiInterfaceLanguage, receivedText: Bool) -> String {
        if self == .cancelled { return language.text("已停止", "Stopped") }
        let reason = (self == .offline || self == .timedOut) ? language.text("网络中断", "Connection interrupted") : title(language: language)
        return receivedText ? language.text("\(reason) · 已保留收到的内容", "\(reason) · Received content was kept") : reason
    }
    private static let messageRules: [(kind: AgentFailureKind, tokens: [String])] = [
        (.cancelled, ["cancel", "取消"]), (.timedOut, ["timeout", "timed out", "超时"]),
        (.insufficientQuota, ["insufficient_quota", "insufficient quota", "credit balance", "billing_error", "额度不足", "额度用尽", "余额不足", "http 402", "status 402"]),
        (.modelUnavailable, ["http 404", "status 404", "model_not_found", "检查所选模型"]),
        (.unauthorized, ["401", "403", "unauthorized", "invalid api key", "未授权", "密钥", "认证已失效", "重新登录"]),
        (.rateLimited, ["429", "rate limit", "过于频繁"]), (.offline, ["network", "offline", "internet", "网络"]),
        (.serverError, ["500", "502", "503", "server"]),
    ]
    public static func classify(_ error: Error) -> AgentFailureKind {
        if let failure = error as? NativeLLMFailure { return failure.asAgentFailureKind }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        let domain = (ns.domain == "WeiBei.OpenAI" || ns.domain == "WeiBei.NativeAgent") ? "agent" : ns.domain
        switch (domain, ns.code) {
        case (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
             (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
             (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid): return .certificateRejected
        case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed):
            let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            let hasPeerTrust = ns.userInfo[NSURLErrorFailingURLPeerTrustErrorKey] != nil || underlying?.userInfo[NSURLErrorFailingURLPeerTrustErrorKey] != nil
            return hasPeerTrust ? .certificateRejected : .secureConnectionFailed
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
             (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorCannotConnectToHost),
             (NSURLErrorDomain, NSURLErrorDNSLookupFailed): return .offline
        case (NSURLErrorDomain, NSURLErrorTimedOut), ("agent", 408), ("agent", 504): return .timedOut
        case (NSURLErrorDomain, NSURLErrorUserCancelledAuthentication), (NSURLErrorDomain, NSURLErrorCancelled): return .cancelled
        case ("agent", 400): return .requestRejected
        case ("agent", 401), ("agent", 403): return .unauthorized
        case ("agent", 402): return .insufficientQuota
        case ("agent", 429): return .rateLimited
        case ("agent", 500...599): return .serverError
        default:
            let lower = error.localizedDescription.lowercased()
            return messageRules.first { $0.tokens.contains(where: lower.contains) }?.kind ?? .generic
        }
    }
    public func userMessage(language: WeiBeiInterfaceLanguage, userFacingDetail: String?, draftPreserved: Bool = false) -> String {
        let t = title(language: language)
        var lines = [self == .generic ? t : language.text("请求失败：\(t)", "Request failed: \(t)"), guidance(language: language)]
        if let detail = userFacingDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            let clipped = detail.count > 280 ? String(detail.prefix(280)) + "…" : detail
            lines.append(language.text("详情：\(clipped)", "Detail: \(clipped)"))
        }
        if draftPreserved { lines.append(language.text("问题已保留在输入框。", "The question remains in the composer.")) }
        return lines.joined(separator: "\n")
    }
}

public protocol StudyAgentRuntime: Sendable {
    func respond(to request: StudyAgentRequest, progress: StudyAgentProgressHandler?) async throws -> StudyAgentReply
    func cancel() async
    func reset() async
}

public extension StudyAgentRuntime {
    func respond(to request: StudyAgentRequest) async throws -> StudyAgentReply { try await respond(to: request, progress: nil) }
}
