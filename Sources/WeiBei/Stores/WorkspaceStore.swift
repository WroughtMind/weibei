#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Combine
import CryptoKit
import Darwin
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WeiBeiCore

enum WeiBeiSafetyTestMode {
#if DEBUG
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["WEIBEI_SAFETY_TEST_MODE"] == "1"
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
#else
    static let isEnabled = false
#endif
}

enum NotebookCreationKind: String { case blank, currentMaterial }
struct NotebookCreationDraft: Identifiable, Equatable {
    let id = UUID()
    var kind: NotebookCreationKind, sourceItemID: String?, title: String
}
struct ThreePaneReorderDrag: Equatable { var role: WorkspacePaneRole, translation: CGFloat, targetIndex: Int? }

/// Isolated from `WorkspaceStore` so drag-translation updates do not rebuild reader/agent/notes.
@MainActor final class ThreePaneReorderState: ObservableObject {
    @Published var drag: ThreePaneReorderDrag?
    var releaseVelocity: CGFloat?
}

enum CourseHomeSearchResultKind: String, Sendable { case material, note, chat }
struct CourseHomeSearchResult: Identifiable, Sendable {
    let id: String, kind: CourseHomeSearchResultKind, itemID: String?, sessionID: UUID?, title: String, detail: String, matchedText: String?
    var matchedMessageIDs: [UUID] = []
}
struct CourseMemoryLocation: Equatable {
    let courseID: UUID
    let entryID: UUID?
    var showsProfile = false
    var search = ""
}

enum CourseWorkspaceDestination: String, CaseIterable, Sendable { case hub, relations, materials, notes, sessions, memory }
enum CourseOwnedFileRole: String, Codable, Sendable {
    case material, note
    var directoryName: String { self == .material ? "文稿" : "笔记" }
    var commonDirectoryName: String { self == .material ? "通用资料" : "通用笔记" }
}
enum ContextualContentKind: Equatable, Sendable { case material, note }
enum CourseFileConflictResolution: Equatable, Sendable {
    case cancel, replace
    case keepBoth(preferredFileName: String?)
}

enum CourseKeepBothNaming {
    static func suggestedFileName(originalName: String, conflictingTargets: [URL]) -> String {
        let originalURL = URL(fileURLWithPath: originalName)
        let (stem, ext) = (originalURL.deletingPathExtension().lastPathComponent, originalURL.pathExtension)
        let directories = conflictingTargets.map { $0.deletingLastPathComponent().standardizedFileURL }
        func candidateName(_ tag: String) -> String { ext.isEmpty ? "\(stem) \(tag)" : "\(stem) \(tag).\(ext)" }
        for suffix in 2...9_999 {
            let candidate = candidateName("\(suffix)")
            if directories.allSatisfy({ !FileManager.default.fileExists(atPath: $0.appendingPathComponent(candidate).path) }) { return candidate }
        }
        return candidateName(UUID().uuidString.lowercased())
    }
}

struct CourseOwnedFileImportResult { var item: StudyItem, sourceCleanupPending: Bool }
struct CourseFileOperationProgress: Equatable, Sendable { var completed: Int, total: Int, currentFileName: String }
enum CourseFileRemovalOutcome: Sendable { case removed, restored, quarantined(URL) }

enum CourseOwnedFileError: LocalizedError {
    case courseNotFound, courseRootUnavailable, sourceMustBeRegularFile, unsupportedFile
    case sourceAlreadyInsideCourse, sourceIdentityChanged, unsafeCoursePath
    case targetConflict(URL), replacementTargetIsShared, itemBusy, verificationFailed, workspaceSaveFailed
    var errorDescription: String? {
        switch self {
        case .courseNotFound: "找不到要接收文件的课程。"
        case .courseRootUnavailable: "课程文件夹当前不可访问。"
        case .sourceMustBeRegularFile: "首个版本只接收普通本地文件；符号链接和别名不会被移动。"
        case .unsupportedFile: "这个文件类型当前不能加入课程。"
        case .sourceAlreadyInsideCourse: "这个文件已经位于当前课程文件夹中。"
        case .sourceIdentityChanged: "复制期间来源文件发生了变化，魏碑没有删除或登记它。"
        case .unsafeCoursePath: "课程目标路径越出了当前课程文件夹，魏碑已停止操作。"
        case .targetConflict(let url): "课程中已经存在“\(url.lastPathComponent)”。魏碑没有覆盖它。"
        case .replacementTargetIsShared: "这份共享原件正被其他课程使用，不能替换；可以取消或改名保留两份。"
        case .itemBusy: "这份文件正在进行另一项操作，请稍后重试。"
        case .verificationFailed: "复制后的文件校验失败，原文件保持不变。"
        case .workspaceSaveFailed: "课程文件已经复制，但课程状态没有成功保存；魏碑已安全撤销本次登记。"
        }
    }
}

enum CourseRemovalError: LocalizedError {
    case courseNotFound, courseBusy, courseRootUnavailable, courseRootChanged, workspaceSaveFailed
    var errorDescription: String? {
        switch self {
        case .courseNotFound: "找不到这门课程。"
        case .courseBusy: "课程仍有正在进行的写入或操作，魏碑没有移除这门课。请稍后重试。"
        case .courseRootUnavailable: "课程文件夹当前不可访问，不能移到废纸篓。"
        case .courseRootChanged: "课程文件夹已发生变化，魏碑已停止操作。"
        case .workspaceSaveFailed: "魏碑没有保存移除结果，课程仍保持登记。"
        }
    }
}

enum ContentSourceRemovalError: LocalizedError {
    case itemUnavailable, sourceChanged, trashMoveFailed
    var errorDescription: String? {
        switch self {
        case .itemUnavailable: "找不到这份资料或笔记的真实原文件。"
        case .sourceChanged: "原文件已经发生变化，魏碑没有删除它。"
        case .trashMoveFailed: "原文件没有成功移到 macOS 废纸篓，课程关系保持不变。"
        }
    }
}

/// Isolated chrome state for the course drawer so open/close does not invalidate workspace bodies.
@MainActor final class LibraryDrawerState: ObservableObject {
    @Published var isOpen = false
    var expandedCourseIDs: Set<UUID>?
    var displaysAlongsideWorkspace = false
}

@MainActor @Observable final class AgentSessionDrafts { var textBySession: [UUID: String] = [:] }

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published var importedItems: [StudyItem] = [] { didSet { (itemIndexByIDCache, courseMaterialsCache, courseNotebookItemsCache, courseItemsByCourseIDCache) = (nil, nil, nil, nil) } }
    @Published var readerTabIDs: [String] = []
    @Published var selectedItemID: String? {
        willSet { if selectedItemID != newValue { commitCurrentReaderLocation() } }
        didSet {
            if materialPickerPresented { materialPickerPresented = false }
            if oldValue != selectedItemID { clearAutomaticSelectionAttachment() }
            if let id = selectedItemID, !readerTabIDs.contains(id), selectedItem?.isCourseMaterial != false { readerTabIDs.append(id) }
        }
    }
    @Published var activeNotebookItemID: String? { didSet { if oldValue != activeNotebookItemID, automaticSelection?.source == .note { clearAutomaticSelectionAttachment() } } }
    @Published var courses: [Course] = [] { didSet { courseIndexByIDCache = nil } }
    var courseLibraryRootPath: String?, courseLibraryRootIdentity: ImportedFileIdentity?, courseLibraryRootBookmarkData: Data?, courseLibraryRootURL: URL?, courseLibraryUnavailableReason: String?, fileMissingSinceByItemID: [String: Date] = [:]
    @Published var libraryMigrationInFlight = false
    @Published var libraryMigrationProgress: LibraryMigrationProgress?
    @Published var libraryLocationPickerPresented = false
    @Published var libraryPlacementInFlight = false
    @Published var courseItemMemberships: [CourseItemMembership] = [] { didSet { (courseMembershipIndex, membershipIndicesByCourseItemCache) = (CourseItemMemberships(values: courseItemMemberships), nil) } }
    @Published var activeCourseID: UUID? { willSet { if activeCourseID != newValue { commitCurrentReaderLocation() } } }
    @Published var noteText = "" { didSet { noteTextToken = UUID() } }
    private var noteTextToken = UUID()
    @Published var noteEditorRecoveryConflictsByItemID: [String: NoteEditorRecoveryConflict] = [:]
    var noteEditorConflictProbeDocumentID: String?, latestNoteEditorSnapshot: (documentID: String, digest: String, baseDigest: String, revision: UInt64)?, noteEditorRecoveryRequestIDs: [String: UUID] = [:], noteEditorSnapshotPersistenceTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    let noteRecoveryStore = NoteRecoveryStore()
    lazy var noteEditingSession = NoteEditingSession(documentID: "", onSnapshotAccepted: { [weak self] in self?.acceptNoteEditorSnapshot($0) })
    @Published private var reasoningEfforts = loadReasoningEfforts() {
        didSet { UserDefaults.standard.set(reasoningEfforts, forKey: "agentReasoningEfforts") }
    }

    private static func loadReasoningEfforts() -> [String: String] {
        let defaults = UserDefaults.standard
        if let saved = defaults.dictionary(forKey: "agentReasoningEfforts") as? [String: String] { return saved }
        let modes = defaults.dictionary(forKey: "agentReasoningModes") as? [String: String] ?? [:]
        let mappings = defaults.dictionary(forKey: "agentReasoningMappings") as? [String: String] ?? [:]
        var efforts: [String: String] = [:]
        for (key, effort) in mappings where key.hasSuffix(":flash") {
            efforts[String(key.dropLast(":flash".count))] = effort
        }
        for (key, mode) in modes where mode == "think" {
            efforts[key] = mappings[key + ":think"] ?? "high"
        }
        defaults.set(efforts, forKey: "agentReasoningEfforts")
        defaults.removeObject(forKey: "agentReasoningModes")
        defaults.removeObject(forKey: "agentReasoningMappings")
        return efforts
    }
    @Published var composerPredictionsEnabled = UserDefaults.standard.object(forKey: "agentComposerPredictionsEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(composerPredictionsEnabled, forKey: "agentComposerPredictionsEnabled")
            if !composerPredictionsEnabled { for id in agentRuns.keys { discardComposerPrediction(in: id) } }
        }
    }
    private var agentReasoningModelName: String { modelName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var agentReasoningModelKey: String { activeAgentProfileID.uuidString + ":" + agentReasoningModelName }
    var agentReasoningLevels: [String] { AgentAccountService.shared.reasoningLevels(provider: agentProviderID, model: agentReasoningModelName) }
    var agentReasoningEffort: String? {
        get { AgentReasoningEffort.selected(reasoningEfforts[agentReasoningModelKey], levels: agentReasoningLevels) }
        set { reasoningEfforts[agentReasoningModelKey] = newValue }
    }
    @Published var agentDraft = ""
    @Published var messages: [AgentMessage] = []
    var agentNoteActionWaiters: [String: [CheckedContinuation<Void, Never>]] = [:], agentRuns: [UUID: AgentConversationRun] = [:], agentStreamingUsesReducedMotion = false
    var nativeVisualizationWaiters: [UUID: (token: UUID, requestID: UUID, replyMessageID: UUID, visualization: AgentVisualization, continuation: CheckedContinuation<NativeToolExecutionResult, Never>)] = [:]
    let idleAgentRun = AgentConversationRun(chatID: nil)
    /// Last failed user question for precise one-tap retry.
    @Published private(set) var lastFailedAgentQuestion: String?
    @Published private(set) var lastAgentFailureKind: AgentFailureKind?
    @Published private(set) var agentAuthenticationStatus = AgentAuthenticationStatus()
    @Published var noteSourceLinks: [NoteSourceLink] = [] { didSet { noteSourceRelationIndex = NoteSourceRelationIndex(links: noteSourceLinks) } }
    @Published var materialNotePairings: [String: String] = [:]
    @Published var noteMaterialPairings: [String: String] = [:]
    @Published private(set) var blankNoteDraftMaterialID: String?
    @Published var notePickerPresented = false
    @Published var materialPickerPresented = false
    var studyLocationsByItemID: [String: StudyLocation] = [:], studyLocationsByCourseID: [String: [String: StudyLocation]] = [:], courseResumePoints: [CourseResumePoint] = [], courseKnowledgeProfiles: [CourseKnowledgeProfile] = []
    @Published var learningMemoryStates: [ScopedLearningMemoryState] = []
    @Published var studySessions: [StudySession] = [] { didSet { (studySessionIndexByIDCache, orderedStudySessionsCache) = (nil, nil) } }
    let sessionMessagePersistence: StudySessionMessagePersistence
    @Published var chatSearch: ChatSearch?
    @Published var conversationRevealMessageID: UUID?
    @Published var memoryReturnLocation: CourseMemoryLocation?
    @Published var courseMemoryLocation: CourseMemoryLocation?
    @Published var activeStudySessionID: UUID? {
        didSet {
            if oldValue != activeStudySessionID {
                (chatSearch, conversationRevealMessageID) = (nil, nil)
                memoryReturnLocation = nil
                discardComposerPrediction(in: oldValue)
                clearAutomaticSelectionAttachment()
            }
            if let chatID = agentStreaming.displayingChatID, activeStudySessionID != chatID { landAgentStreamingDisplayImmediately() }
        }
    }
    let libraryDrawer = LibraryDrawerState(), paneState = WorkspacePaneState(), threePaneReorder = ThreePaneReorderState(), interaction = WorkspaceInteractionState()
    var showLibrary: Bool { get { libraryDrawer.isOpen } set { if libraryDrawer.isOpen != newValue { libraryDrawer.isOpen = newValue } } }
    var showReader: Bool { get { paneState.showReader } set { if paneState.showReader != newValue { paneState.showReader = newValue } } }
    var showAgent: Bool {
        get { paneState.showAgent }
        set {
            guard paneState.showAgent != newValue else { return }
            paneState.showAgent = newValue
            if !newValue { discardComposerPrediction(in: activeStudySessionID) }
            landAgentStreamingDisplayIfHidden()
        }
    }
    var showNotes: Bool { get { paneState.showNotes } set { if paneState.showNotes != newValue { paneState.showNotes = newValue } } }
    var showDocumentSearch: Bool { get { paneState.showDocumentSearch } set { if paneState.showDocumentSearch != newValue { paneState.showDocumentSearch = newValue } } }
    var focusedPane: PaneFocus { get { paneState.focusedPane } set { if paneState.focusedPane != newValue { paneState.focusedPane = newValue } } }
    var focusRequest: Int { get { paneState.focusRequest } set { if paneState.focusRequest != newValue { paneState.focusRequest = newValue } } }
    @Published var showDailyInspiration = true
    var focusedComposerID: UUID?
    private(set) var paletteComposerID: UUID?
    @Published var commandPalettePresented = false {
        willSet { if newValue && !commandPalettePresented { paletteComposerID = focusedComposerID ?? activeStudySessionID } }
        didSet {
            if !commandPalettePresented {
                (commandPaletteChatsOnly, commandPaletteQuery, paletteComposerID) = (false, "", nil)
                sourceChoices = nil
            }
        }
    }
    @Published var commandPaletteChatsOnly = false
    @Published var commandPaletteQuery = ""
    var sourceChoices: (reference: String, ids: [String])?
    var librarySearch = ""
    @Published private(set) var readerSourceHighlight = ""
    @Published private(set) var readerSourceHighlightPageIndex: Int?
    @Published var readerSearch = "" { didSet { if readerSearch != oldValue { (readerSourceHighlight, readerSourceHighlightPageIndex) = ("", nil) } } }
    func clearReaderSourceHighlight() { if !readerSourceHighlight.isEmpty || readerSourceHighlightPageIndex != nil { (readerSourceHighlight, readerSourceHighlightPageIndex) = ("", nil) } }
    @Published var noteSearch = "" { didSet { if noteSearch != oldValue { noteSearchFound = nil } } }
    @Published var noteSearchRequest = 0
    @Published var noteSearchFound: Bool?
    var searchesNotes: Bool { focusedPane == .notes }
    var canSearchCurrentDocument: Bool { searchesNotes ? (isPaneVisible(.notes) && !activeNoteEditorDocumentID.isEmpty && !notePickerPresented) : (hasSelectedMaterial && isPaneVisible(.reader) && !materialPickerPresented) }
    private var suppressReaderViewportPublish = false, readerLocationIDValue: String?, readerLocationTitleValue: String?, readerPageIndexValue = 0, readerPageIndexNeedsCommit = false
    private func setReaderViewport<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<WorkspaceStore, Value>, to value: Value) {
        guard self[keyPath: keyPath] != value else { return }
        if !suppressReaderViewportPublish { objectWillChange.send() }
        self[keyPath: keyPath] = value
    }
    var readerLocationID: String? { get { readerLocationIDValue } set { setReaderViewport(\.readerLocationIDValue, to: newValue) } }
    var readerLocationTitle: String? { get { readerLocationTitleValue } set { setReaderViewport(\.readerLocationTitleValue, to: newValue) } }
    var readerPageIndex: Int { get { readerPageIndexValue } set { setReaderViewport(\.readerPageIndexValue, to: max(newValue, 0)) } }
    @Published var readerTargetPageIndex: Int?
    @Published private(set) var readerTargetPageRequestID = UUID()
    @Published private(set) var readerTargetPageMaterialID: String?
    @Published private(set) var readerTargetPageDocumentURL: URL?
    @Published var readerTargetLocationID: String?
    @Published var readerTargetLocationTitle: String?
    @Published private(set) var readerTargetLocationRequestID = UUID()
    @Published var threePaneOrder: [WorkspacePaneRole] = WorkspacePaneRole.defaultThreePaneOrder
    var threePaneReorderDrag: ThreePaneReorderDrag? { get { threePaneReorder.drag } set { if threePaneReorder.drag != newValue { threePaneReorder.drag = newValue } } }
    @Published private(set) var paneExpansionRequest: PaneExpansionRequest?
    var agentSurface: AgentSurface {
        get { interaction.agentSurface }
        set {
            guard interaction.agentSurface != newValue else { return }
            if interaction.agentSurface == .selectionFloat { discardComposerPrediction(in: activeSelectionAskThreadID) }
            interaction.agentSurface = newValue
            landAgentStreamingDisplayIfHidden()
        }
    }
    var floatingSelectionPrompt: String { get { interaction.floatingSelectionPrompt } set { if interaction.floatingSelectionPrompt != newValue { interaction.floatingSelectionPrompt = newValue } } }
    var pinnedFloatingAgent: Bool { get { interaction.pinnedFloatingAgent } set { if interaction.pinnedFloatingAgent != newValue { interaction.pinnedFloatingAgent = newValue } } }
    var selectionContext: SelectionContext? { get { interaction.selectionContext } set { if interaction.selectionContext != newValue { interaction.selectionContext = newValue } } }
    var selectionAttachments: [SelectionContext] { get { interaction.selectionAttachments } set { if interaction.selectionAttachments != newValue { interaction.selectionAttachments = newValue } } }
    var selectionAnchor: SelectionPopoverAnchor? { get { interaction.selectionAnchor } set { interaction.selectionAnchor = newValue } }
    @Published var selectionAskThreads: [SelectionAskThread] = [] { didSet { (selectionAskThreadIndexByIDCache, selectionAskThreadIDsCache, orderedStudySessionsCache) = (nil, nil, nil) } }
    @Published var selectionChatError: String?
    @Published var selectionChatRevealMessageID: UUID?
    var automaticSelection: SelectionContext?
    @Published var excerptBookPresented = false
    @Published var notePDFExportRequest: NotePDFExportRequest?
    @Published var excerptBookCourseID: UUID?
    @Published var excerptBookTargetRecordID: UUID?
    @Published var excerptRevealRequest: ExcerptRevealRequest?
    @Published var selectionRemarkRecords: [SelectionRemarkRecord] = []
    var activeSelectionAskThreadID: UUID? {
        get { interaction.activeSelectionAskThreadID }
        set {
            guard interaction.activeSelectionAskThreadID != newValue else { return }
            discardComposerPrediction(in: interaction.activeSelectionAskThreadID)
            interaction.activeSelectionAskThreadID = newValue
        }
    }
    var keepFloatingSelectionForAnswer: Bool { get { interaction.keepFloatingSelectionForAnswer } set { if interaction.keepFloatingSelectionForAnswer != newValue { interaction.keepFloatingSelectionForAnswer = newValue } } }
    @Published var noteEditorCommand: NoteEditorCommand? {
        willSet {
            if let current = noteEditorCommand, current.id != newValue?.id, current.kind.isContentCommand,
               let tracked = trackedContentCommand(id: current.id), !tracked.isCoordinatorOwned {
                noteEditorCommandRejected(current, documentID: noteEditingSession.documentID)
            }
            guard let command = newValue, command.kind.isContentCommand, trackedContentCommand(id: command.id) == nil else { return }
            unresolvedContentCommands.append(TrackedNoteEditorCommand(documentID: noteEditingSession.documentID, command: command))
        }
    }
    @Published private var unresolvedContentCommands: [TrackedNoteEditorCommand] = []
    @Published var transientNoteFeedback: TransientNoteFeedback?
    @Published private var noteSelectionTransitionState = NoteSelectionTransitionState.idle
    private var noteSelectionWatchdogTask: Task<Void, Never>?, rejectedCommandSelfHealTask: Task<Void, Never>?, pendingSelectionSelfHealTask: Task<Void, Never>?, pendingNoteSelection: PendingNoteSelection?, pendingNoteSelectionRiskTask: Task<Void, Never>?
    private var rejectedCommandSelfHealAttempts = 0, pendingSelectionSelfHealAttempts = 0
    private static let selfHealAttemptLimit = 3
    var noteSelectionWatchdogSeconds: TimeInterval = 8, noteSelectionSelfHealDelaySeconds: TimeInterval = 0.8, allowsUnsavedRelaunch = false, transientNoteStatusGeneration = 0, transientNoteStatusTask: Task<Void, Never>?
    let userOperationRisks = UserOperationRiskCenter(), courseSidebarTags = CourseSidebarTagState(), sessionDrafts = AgentSessionDrafts(), courseProjectFileWorker = CourseProjectFileWorker()
    @Published var importantOperationError: String?
    @Published var importantOperationNotice: ImportantOperationNotice?
    @Published private(set) var workspaceSaveFailure: WorkspaceSaveFailure?
    var workspaceSaveError: String? { workspaceSaveFailure?.message }
    @Published private(set) var courseFileOperationProgress: CourseFileOperationProgress?
    @Published var confirmedFileImport: ConfirmedFileImportBatch?
    @Published var recentlyImportedItemIDs: Set<String> = []
    var confirmedFileImportTask: Task<Void, Never>?, confirmedFileImportStopRequested = false, confirmedFileImportSecurityScopes: [URL] = [], confirmedFileImportTemporaryDirectories: [URL] = [], pendingConfirmedFileImports: [PendingConfirmedFileImport] = [], recentlyImportedClearTask: Task<Void, Never>?, notebookRenameInFlight = false
    @Published var notebookCreationDraft: NotebookCreationDraft?
    @Published var modelName: String = ""
    @Published var agentProviderID: AgentProviderID = .openai
    @Published var agentBaseURL: String = ""
    @Published var agentAuthMethod: AgentAuthMethod = .apiKey
    @Published var agentCredentialProfiles: [AgentCredentialProfile]
    @Published var activeAgentProfileID: UUID
    @Published var appearanceMode: WeiBeiAppearanceMode = .paper
    @Published var motionPreference: WeiBeiMotionPreference = .system
    @Published var adaptImportedDocumentColors = true
    @Published var interfaceLanguage: WeiBeiInterfaceLanguage = .preferred
    @Published var interfaceTextScale: WeiBeiTypography.TextScale = .standard
    enum ConnectionSetupStep { case credentials, model, translation }
    var feedbackDraft = FeedbackDraft()
    private(set) var settingsConnectionSetup: ConnectionSetupStep?
    @Published var settingsPresented = false {
        didSet { if !settingsPresented { settingsConnectionSetup = nil } }
    }
    func openConnectionSettings(at step: ConnectionSetupStep) {
        settingsConnectionSetup = step
        settingsPresented = true
    }
    @Published var courseWorkspacePresented = false
    @Published var courseWorkspaceCourseID: UUID?
    @Published var courseWorkspaceDestination: CourseWorkspaceDestination = .hub
    @Published var courseWorkspaceTargetItemID: String?
    @Published var backNavigationStack: [NavigationSnapshot] = []
    @Published var forwardNavigationStack: [NavigationSnapshot] = []
    var notesByItemID: [String: String] = [:], pendingNoteWritesByItemID: [String: PendingNoteWriteState] = [:], noteOperationErrorsByItemID: [String: String] = [:], noteBackingContentDigestsByItemID: [String: String] = [:], lastSelfWrittenNoteDigestsByItemID: [String: String] = [:], headingSyncedNoteStemByItemID: [String: String] = [:], loadedCourseNoteTextByItemID: [String: String] = [:]
    @Published var courseNoteLoadTasksByItemID: [String: Task<Void, Never>] = [:]
    var courseNoteLoadGenerationByItemID: [String: UInt64] = [:], courseNoteWritesInFlight = Set<String>(), courseNoteWriteTasksByItemID: [String: Task<Void, Never>] = [:]
    private var blankNoteMaterializationTask: Task<Void, Never>?, pendingBlankNoteText = ""
    var lastCourseNoteReadRanOnMainThread: Bool?, lastCourseNoteWriteRanOnMainThread: Bool?, lastCourseHomeSearchRanOnMainThread: Bool?, lastPortableAdoptionReadRanOnMainThread: Bool?
    let workspaceDirectory: URL, storageURL: URL, noteBackupRootURL: URL, selectionAskThreadDefaults: UserDefaults, courseDocumentSearchIndex: CourseDocumentSearchIndex
    let importedFileIdentityResolver: (URL) -> ImportedFileIdentity?, courseRootBookmarkMaker: (URL) -> Data?, courseRootBookmarkResolver: (Data) -> CourseProjectResolvedBookmark?
    let courseSecurityScopeStarter: (URL) -> Bool, courseSecurityScopeStopper: (URL) -> Void, courseProjectMutationHook: (CourseProjectMutationStage) throws -> Void
    let notebookMarkdownReader: (URL) throws -> String, notebookMarkdownWriter: (String, URL) throws -> Void, notebookFileMover: (URL, URL) throws -> Void
    let courseFileSourceRemover: @Sendable (URL) throws -> Void, contentSourceTrashMover: @Sendable (URL) throws -> URL
    private let workspaceSnapshotWriter: @Sendable (Data, URL) throws -> Void
    let coursePortableStateWriter: (Data, URL, ImportedFileIdentity, Data?, () throws -> Void) throws -> Void
#if DEBUG
    var selfCheckAgentResponder: ((StudyAgentRequest) async throws -> StudyAgentReply)?, usesBackgroundWorkspacePersistenceForSelfCheck = false
    private var capturesAgentRequestForSelfCheck = false, selfCheckCapturedAgentRequest: StudyAgentRequest?
#endif
    var lastWork: WorkspaceResumePoint?, recoveredInterruptedAgentReply = false
    /// Session-local identity of the one reusable, newly created empty Chat.
    private var freshlyCreatedEmptyStudySessionID: UUID?, agentContextRevision: UInt64 = 0, lastAgentReplyContextRevision: UInt64?
    var coursePortableStateRevisions: [UUID: UInt64] = [:], coursePortableStateDigests: [UUID: String] = [:], dirtyPortableCourseIDs = Set<UUID>(), blockedPortableCourseIDs = Set<UUID>(), oversizedPortableCourseIDs = Set<UUID>(), persistedWorkspaceCourseIDs = Set<UUID>(), needsPortableCourseStateBootstrap = false
    @Published var unreadableCourseHistoryIDs = Set<UUID>()
    private var isRestoringNavigation = false, needsSelectionAskThreadsWorkspaceMigration = false, shouldRemoveLegacySelectionAskThreadsAfterSave = false, loadedSelectionAskThreadsFromWorkspaceSnapshot = false
    private var lastSelectionAttachmentDate: Date?, lastSelectionUpdateDate: Date?, threePaneReorderFrames: [WorkspacePaneRole: CGRect] = [:]
    private let selectionAttachmentMergeWindow: TimeInterval = 1.8, studyProgressSaveDelay: UInt64 = 900_000_000, workspaceSaveDebounceNanoseconds: UInt64 = 280_000_000
    var pendingNotePersistenceByItemID: [String: PendingNotePersistence] = [:], pendingNotePersistenceTasks: [String: Task<Void, Never>] = [:], studyProgressSaveTask: Task<Void, Never>?, workspaceSaveGeneration: UInt64 = 0
    let notePersistenceDebounceDelay: UInt64 = 420_000_000
    /// Coalesce main-thread full-workspace JSON saves and serialize capture → file-worker → apply.
    private var pendingWorkspaceSaveTask: Task<Void, Never>?, workspacePersistenceTask: Task<Bool, Never>?, workspacePersistenceSkippingCourseIDs = Set<UUID>(), lastWorkspacePersistenceRanOnMainThread: Bool?, courseHomePerformanceNavigationSpan: WeiBeiPerf.Span?
    private var studySessionScopeMigrationVersion = 0, learningMemoryScopeMigrationVersion = 0, isRestoringCourseResumePoint = true, legacyLearningMemoryEntries: [LearningMemoryEntry] = [], legacyLearningMemoryRevision: UInt64 = 0
    private var noteSourceRelationIndex = NoteSourceRelationIndex(links: []), courseWorkspaceReturnFocus: PaneFocus?, workspacePersistenceRemovingCourseID: UUID?, workspaceRemovalCommitObserved = false
    var courseMembershipIndex = CourseItemMemberships(), activeCourseSecurityScopes: [String: URL] = [:], activeCourseRemovalTokens: [UUID: UUID] = [:], activeCourseRemovalTransactionID: UUID?, pendingCourseTrashReceiptCleanups: [CourseTrashReceiptCleanup] = [], activeCourseFileMutationCounts: [UUID: Int] = [:], activeItemFileMutationIDs = Set<String>()
    var courseReconciliationWaiters: [CheckedContinuation<Void, Never>] = []
    var pendingCourseRecovery: Task<Void, Never>?
    var resolvedCourseRootURLs: [UUID: URL] = [:], courseRootUnavailableReasons: [UUID: String] = [:], courseReconciliationTask: Task<Void, Never>?, courseReconciliationInFlight = false, lastCourseReconciliationLookupCount = 0

    // Lazy O(1) lookup caches — invalidated on array writes; never @Published.
    private struct CourseItemKey: Hashable { let courseID: UUID, itemID: String }
    private var itemIndexByIDCache: [String: Int]?, courseMaterialsCache: [StudyItem]?, courseNotebookItemsCache: [StudyItem]?, courseItemsByCourseIDCache: [UUID: [StudyItem]]?
    private var courseIndexByIDCache: [UUID: Int]?, studySessionIndexByIDCache: [UUID: Int]?, orderedStudySessionsCache: [StudySession]?
    private var selectionAskThreadIndexByIDCache: [UUID: Int]?, selectionAskThreadIDsCache: Set<UUID>?, membershipIndicesByCourseItemCache: [CourseItemKey: [Int]]?

    struct NavigationSnapshot: Equatable {
        var selectedItemID: String?, activeNotebookItemID: String?, showLibrary: Bool, showReader: Bool, showAgent: Bool, showNotes: Bool, showDocumentSearch: Bool
        var readerSearch: String, readerLocationID: String?, readerLocationTitle: String?, readerPageIndex: Int, focusedPane: PaneFocus, threePaneOrder: [WorkspacePaneRole]
    }
    private enum NoteSelectionTransitionState: Equatable { case idle, saving, persistenceFailed, failed(NoteEditingSessionError) }
    private struct PendingNoteSelection { let id = UUID(), apply: () -> Void }
    private struct TrackedNoteEditorCommand {
        let documentID: String, command: NoteEditorCommand
        var isCoordinatorOwned = false
    }
    struct PendingNotePersistence { var item: StudyItem, markdown: String }
    struct AgentHostToolSource: Sendable {
        var item: StudyItem, projectItem: StudyAgentProjectItem, title: String, subtitle: String, kind: String, role: String
        var memoryText: String?, relativePath: String?, courseIDs: [String], courseTitles: [String], grants: [AgentFileGrant]
    }
    struct AgentFileGrant: Sendable {
        var courseID: UUID, courseTitle: String, rootURL: URL, rootIdentity: ImportedFileIdentity, entryURL: URL
        var entryIdentity: ImportedFileIdentity, targetURL: URL, targetIdentity: ImportedFileIdentity, relativePath: String, isShared: Bool
    }
    private struct AgentProjectAccessSnapshot: Sendable { var scope: StudyAgentProjectScope, sources: [AgentHostToolSource] }
    struct AgentConversationTarget: Sendable { var sessionID: UUID, workingDirectory: URL, courseID: UUID?, courseRootURL: URL? = nil, courseRootIdentity: ImportedFileIdentity? = nil }
    struct AgentConversationTargetError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }
    static func userFacingAgentFailureDetail(for error: Error) -> String? {
        guard let trimmed = (error as? AgentConversationTargetError)?.message.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
    struct TransactionDirectoryFingerprint: Equatable {
        struct Entry: Equatable {
            enum Kind: Equatable { case directory, regularFile }
            var kind: Kind, identity: ImportedFileIdentity, data: Data?
        }
        var rootIdentity: ImportedFileIdentity, entriesByRelativePath: [String: Entry]
    }
    struct CreatedManagedCourseRoot { var root: URL, relativePath: String, identity: ImportedFileIdentity, fingerprint: TransactionDirectoryFingerprint }

    var lastUsableAgentAnswer: AgentMessage? { messages.last { $0.isUsableAgentAnswer } }
    private static let legacySelectionAskThreadsDefaultsKey = "weibei.selectionAskThreads.v1"
    private var credentialChangeObservation: AnyCancellable?

    convenience init() {
        let env = (ProcessInfo.processInfo.environment["WEIBEI_WORKSPACE_DIR"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = !env.isEmpty ? URL(fileURLWithPath: env, isDirectory: true)
            : (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory).appendingPathComponent("WeiBei", isDirectory: true)
        self.init(workspaceDirectory: folder, noteBackupRootURL: folder.appendingPathComponent(NoteBackupRing.subdirectoryName, isDirectory: true))
    }

    init(
        workspaceDirectory folder: URL,
        importedFileIdentityResolver: @escaping (URL) -> ImportedFileIdentity? = WorkspaceStore.resolveImportedFileIdentity,
        courseRootBookmarkMaker: @escaping (URL) -> Data? = WorkspaceStore.makeImportedFileBookmark,
        courseRootBookmarkResolver: @escaping (Data) -> CourseProjectResolvedBookmark? = WorkspaceStore.resolveCourseProjectBookmark,
        courseSecurityScopeStarter: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        courseSecurityScopeStopper: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() },
        courseProjectMutationHook: @escaping (CourseProjectMutationStage) throws -> Void = { _ in },
        notebookMarkdownReader: @escaping (URL) throws -> String = WorkspaceStore.readNotebookMarkdown,
        notebookMarkdownWriter: @escaping (String, URL) throws -> Void = WorkspaceStore.writeNotebookMarkdown,
        noteBackupRootURL: URL? = nil, notebookFileMover: @escaping (URL, URL) throws -> Void = WorkspaceStore.moveNotebookFile,
        courseFileSourceRemover: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        contentSourceTrashMover: @escaping @Sendable (URL) throws -> URL = { try WorkspaceStore.defaultTrashMover($0) },
        workspaceSnapshotWriter: @escaping @Sendable (Data, URL) throws -> Void = { try WorkspaceStore.writeWorkspaceSnapshot($0, to: $1) },
        coursePortableStateWriter: @escaping (Data, URL, ImportedFileIdentity, Data?, () throws -> Void) throws -> Void = CourseProjectFileWorker.writePortableState,
        selectionAskThreadDefaults: UserDefaults = .standard, startsAtBlankEntries: Bool = false, startsCourseFileMaintenance: Bool = true
    ) {
        let profiles = AgentCredentialProfileStore.loadProfiles()
        (agentCredentialProfiles, activeAgentProfileID, workspaceDirectory, storageURL) =
            (profiles, AgentCredentialProfileStore.activeProfileID() ?? profiles.first?.id ?? UUID(), folder.standardizedFileURL, folder.appendingPathComponent("workspace.json"))
        (sessionMessagePersistence, self.importedFileIdentityResolver, self.courseProjectMutationHook, self.selectionAskThreadDefaults) =
            (StudySessionMessagePersistence(storageURL: storageURL), importedFileIdentityResolver, courseProjectMutationHook, selectionAskThreadDefaults)
        (self.courseRootBookmarkMaker, self.courseRootBookmarkResolver, self.courseSecurityScopeStarter, self.courseSecurityScopeStopper) =
            (courseRootBookmarkMaker, courseRootBookmarkResolver, courseSecurityScopeStarter, courseSecurityScopeStopper)
        (self.notebookMarkdownReader, self.notebookMarkdownWriter, self.noteBackupRootURL, self.notebookFileMover) =
            (notebookMarkdownReader, notebookMarkdownWriter, noteBackupRootURL ?? NoteBackupRing.defaultRootURL(), notebookFileMover)
        (self.courseFileSourceRemover, self.contentSourceTrashMover, self.workspaceSnapshotWriter, self.coursePortableStateWriter) =
            (courseFileSourceRemover, contentSourceTrashMover, workspaceSnapshotWriter, coursePortableStateWriter)
        if let persisted = selectionAskThreadDefaults.string(forKey: WeiBeiMotionPreference.persistedDefaultsKey).flatMap(WeiBeiMotionPreference.init(rawValue:)) { motionPreference = persisted }
        courseDocumentSearchIndex = CourseDocumentSearchIndex(databaseURL: folder.appendingPathComponent("CourseIndex/course-search-v3.sqlite3"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
        rebuildCourseMembershipsFromStorage()
        if !loadedSelectionAskThreadsFromWorkspaceSnapshot {
            needsSelectionAskThreadsWorkspaceMigration = true
            selectionAskThreads = selectionAskThreadDefaults.data(forKey: Self.legacySelectionAskThreadsDefaultsKey).flatMap { try? JSONDecoder().decode([SelectionAskThread].self, from: $0) } ?? []
            shouldRemoveLegacySelectionAskThreadsAfterSave = selectionAskThreadDefaults.object(forKey: Self.legacySelectionAskThreadsDefaultsKey) != nil
        }
        let (restoredRoots, restoredPortable) = (restoreCourseProjectRoots(), restorePortableCourseStates())
        rebuildCourseMembershipsFromStorage()
        refreshRuntimeItemURLs()
        WeiBeiThemeRuntime.mode = appearanceMode
        let (resolvedBookmarks, migratedIdentities) = (resolvePersistedImportedFileBookmarks(), migrateLegacyImportedItemIdentities())
        if !startsAtBlankEntries { noteText = noteText(for: activeNoteItem) } else {
            // The saved point also knows which pane had focus and which unsent draft belonged to it.
            if lastWork == nil {
                if let activeStudySessionID { restoreAgentDraft(for: activeStudySessionID) }
                captureLastWork()
            }
            readerTabIDs.removeAll()
            (selectedItemID, activeNotebookItemID, activeStudySessionID, activeCourseID, noteText, messages, agentDraft) = (nil, nil, nil, nil, "", [], "")
            (blankNoteDraftMaterialID, pendingBlankNoteText, readerSearch, showLibrary, showReader, showAgent, showNotes, showDocumentSearch) = (nil, "", "", false, false, false, false, false)
            (threePaneOrder, agentSurface, selectionContext, selectionAttachments) = (WorkspacePaneRole.defaultThreePaneOrder, .hidden, nil, [])
        }
        ensureActiveStudySession(preferFresh: startsAtBlankEntries)
        floatingSelectionPrompt = ui("当前选区", "Current selection")
        if selectedItemID != nil {
            restoreCurrentStudyLocation()
            recordCurrentStudyLocation(incrementVisit: false)
        }
        isRestoringCourseResumePoint = false
        let (portableBootstrap, interruptedReply, selectionAskMigration) = (needsPortableCourseStateBootstrap, recoveredInterruptedAgentReply, needsSelectionAskThreadsWorkspaceMigration)
        let runDeferredHousekeeping: @MainActor () -> Void = { [weak self] in
            self?.completeDeferredLaunchHousekeeping(
                restoredCourseProjectRoots: restoredRoots, restoredPortableCourseStates: restoredPortable, resolvedImportedFileBookmarks: resolvedBookmarks,
                migratedImportedItemIdentities: migratedIdentities, needsPortableCourseStateBootstrap: portableBootstrap,
                recoveredInterruptedAgentReply: interruptedReply, needsSelectionAskThreadsWorkspaceMigration: selectionAskMigration
            )
        }
        func deferOnMainActor(_ work: @escaping @MainActor () -> Void) {
            Task { @MainActor in
                await Task.yield()
                work()
            }
        }
        if WeiBeiSafetyTestMode.isEnabled { runDeferredHousekeeping() } else {
            deferOnMainActor(runDeferredHousekeeping)
            bootstrapDefaultLibraryIfNeeded()
        }
        if startsCourseFileMaintenance { deferOnMainActor { [weak self] in self?.startCourseFileMaintenance() } }
        credentialChangeObservation = NotificationCenter.default.publisher(for: .weiBeiAgentCredentialsDidChange)
            .sink { [weak self] in self?.handleAgentCredentialChange(providerID: $0.userInfo?["provider"] as? String) }
    }

    nonisolated private static func defaultTrashMover(_ url: URL) throws -> URL {
        var trashedURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)
        guard let trashedURL else { throw ContentSourceRemovalError.trashMoveFailed }
        return trashedURL as URL
    }

    isolated deinit {
        pendingNoteSelectionRiskTask?.cancel()
        courseReconciliationTask?.cancel()
        courseNoteLoadTasksByItemID.values.forEach { $0.cancel() }
        courseNoteWriteTasksByItemID.values.forEach { $0.cancel() }
        activeCourseSecurityScopes.values.forEach(courseSecurityScopeStopper)
    }

    // MARK: - O(1) Cached Lookup Helpers

    private static func cachedIndex<Element, Key: Hashable>(for key: Key, in items: [Element], cache: inout [Key: Int]?, keyPath: KeyPath<Element, Key>) -> Int? {
        if let map = cache { return map[key] }
        var map = Dictionary<Key, Int>(minimumCapacity: items.count)
        for (index, element) in items.enumerated() where map[element[keyPath: keyPath]] == nil { map[element[keyPath: keyPath]] = index }
        cache = map
        return map[key]
    }
    private static func cachedFilter<T>(_ items: [T], cache: inout [T]?, where predicate: (T) -> Bool) -> [T] {
        if let cached = cache { return cached }
        let filtered = items.filter(predicate)
        cache = filtered
        return filtered
    }
    private func itemIndex(withID itemID: String) -> Int? { Self.cachedIndex(for: itemID, in: importedItems, cache: &itemIndexByIDCache, keyPath: \.id) }
    private func courseIndex(withID courseID: UUID) -> Int? { Self.cachedIndex(for: courseID, in: courses, cache: &courseIndexByIDCache, keyPath: \.id) }
    private func studySessionIndex(withID sessionID: UUID) -> Int? { Self.cachedIndex(for: sessionID, in: studySessions, cache: &studySessionIndexByIDCache, keyPath: \.id) }
    func studySession(withID sessionID: UUID) -> StudySession? { studySessionIndex(withID: sessionID).map { studySessions[$0] } }
    private var selectionAskThreadIDs: Set<UUID> {
        if let cache = selectionAskThreadIDsCache { return cache }
        let ids = Set(selectionAskThreads.map(\.id))
        selectionAskThreadIDsCache = ids
        return ids
    }
    private func selectionAskThreadIndex(withID threadID: UUID) -> Int? { Self.cachedIndex(for: threadID, in: selectionAskThreads, cache: &selectionAskThreadIndexByIDCache, keyPath: \.id) }
    private func selectionAskThread(withID threadID: UUID) -> SelectionAskThread? { selectionAskThreadIndex(withID: threadID).map { selectionAskThreads[$0] } }
    private func membershipIndices(courseID: UUID, itemID: String) -> [Int] {
        let key = CourseItemKey(courseID: courseID, itemID: itemID)
        if let cache = membershipIndicesByCourseItemCache { return cache[key] ?? [] }
        var map = Dictionary<CourseItemKey, [Int]>(minimumCapacity: courseItemMemberships.count)
        for (index, m) in courseItemMemberships.enumerated() { map[CourseItemKey(courseID: m.courseID, itemID: m.itemID), default: []].append(index) }
        membershipIndicesByCourseItemCache = map
        return map[key] ?? []
    }
    private func isCommonItem(_ item: StudyItem?) -> Bool { if case .common? = item?.storage { true } else { false } }
    private static func textDigest(_ text: String) -> String { noteContentDigest(Data(text.utf8)) }
    private static func sortedUUIDs(_ ids: some Sequence<UUID>) -> [UUID] { ids.sorted { $0.uuidString < $1.uuidString } }
    private static func supportsReaderSection(_ kind: StudyItemKind) -> Bool { kind.isWebDocument || kind == .markdown }
    private func isCourseNotRemoving(_ courseID: UUID?) -> Bool { courseID.map { activeCourseRemovalTokens[$0] == nil } ?? true }
    private func isCourseAccessible(_ courseID: UUID) -> Bool { activeCourseRemovalTokens[courseID] == nil && course(withID: courseID) != nil }
    private func sessionMessage(id: UUID, in chatID: UUID) -> AgentMessage? { studySession(withID: chatID)?.messages.first { $0.id == id } }
    private func syncActiveMessages(sessionIndex: Int) { if activeStudySessionID == studySessions[sessionIndex].id { messages = studySessions[sessionIndex].messages } }

    var allItems: [StudyItem] { importedItems }
    var courseMaterials: [StudyItem] { Self.cachedFilter(importedItems, cache: &courseMaterialsCache, where: \.isCourseMaterial) }
    var courseNotebookItems: [StudyItem] { Self.cachedFilter(importedItems, cache: &courseNotebookItemsCache, where: \.isNotebookNote) }
    var activeCourse: Course? { activeCourseID.flatMap(course(withID:)) }
    var courseWorkspaceHistoryIsUnreadable: Bool { courseWorkspaceCourseID.map(unreadableCourseHistoryIDs.contains) ?? false }
    var courseWorkspaceCourse: Course? { courseWorkspaceCourseID.flatMap(course(withID:)) }
    func course(withID courseID: UUID) -> Course? { courseIndex(withID: courseID).map { courses[$0] } }
    func courseItems(in courseID: UUID) -> [StudyItem] {
        if let cache = courseItemsByCourseIDCache { return cache[courseID] ?? [] }
        var grouped: [UUID: [StudyItem]] = [:]
        for item in importedItems { if case .courseOwned(let ownerCourseID, _) = item.storage { grouped[ownerCourseID, default: []].append(item) } }
        courseItemsByCourseIDCache = grouped
        return grouped[courseID] ?? []
    }
    func courseMaterials(in courseID: UUID) -> [StudyItem] { courseItems(in: courseID).filter(\.isCourseMaterial) }
    func courseNotes(in courseID: UUID) -> [StudyItem] { courseItems(in: courseID).filter(\.isNotebookNote) }
    func courseIDs(for itemID: String) -> [UUID] { item(withID: itemID)?.storage.ownerCourseID.map { [$0] } ?? courseMembershipIndex.courseIDs(for: itemID) }
    func courseResumePoint(for courseID: UUID) -> CourseResumePoint? { courseResumePoints.filter { $0.courseID == courseID }.sorted { $0.savedAt > $1.savedAt }.compactMap(validatedCourseResumePoint).first }
    private func validatedCourseResumePoint(_ point: CourseResumePoint) -> CourseResumePoint? {
        guard course(withID: point.courseID) != nil else { return nil }
        var result = point
        if let itemID = result.materialLocation?.itemID, item(withID: itemID) == nil { result.materialLocation = nil }
        if let chatID = result.chatID, studySession(withID: chatID) == nil { result.chatID = nil }
        if let noteItemID = result.noteItemID, item(withID: noteItemID) == nil { result.noteItemID = nil }
        return (result.materialLocation == nil && result.chatID == nil && result.noteItemID == nil) ? nil : result
    }
    @discardableResult func sanitizeCourseResumePoints() -> Bool {
        let sanitized = sanitizedCourseResumePoints()
        guard sanitized != courseResumePoints else { return false }
        courseResumePoints = sanitized
        return true
    }
    private func sanitizedCourseResumePoints() -> [CourseResumePoint] { Set(courseResumePoints.map(\.courseID)).compactMap(courseResumePoint(for:)).sorted { $0.courseID.uuidString < $1.courseID.uuidString } }
    func studyLocation(for itemID: String, in courseID: UUID?) -> StudyLocation? {
        guard let courseID, courseIDs(for: itemID).contains(courseID) || isCommonItem(item(withID: itemID)) else { return studyLocationsByItemID[itemID] }
        if let location = studyLocationsByCourseID[courseID.uuidString]?[itemID] { return location }
        if let location = courseResumePoint(for: courseID)?.materialLocation, location.itemID == itemID { return location }
        return courseMembershipIndex.courseIDs(for: itemID).count > 1 ? nil : studyLocationsByItemID[itemID]
    }

    @discardableResult private func captureCourseResumePoint(courseID: UUID, materialLocation forcedMaterialLocation: StudyLocation? = nil, chatID forcedChatID: UUID? = nil, noteItemID forcedNoteItemID: String? = nil) -> Bool {
        guard !isRestoringCourseResumePoint, isCourseAccessible(courseID) else { return false }
        let existing = courseResumePoint(for: courseID)
        let activeMaterial = selectedMaterialItem.flatMap { (courseMembershipIndex.courseIDs(for: $0.id).contains(courseID) || studyLocationsByCourseID[courseID.uuidString]?[$0.id] != nil) ? studyLocation(for: $0.id, in: courseID) : nil }
        let activeChat = activeStudySession.flatMap { $0.relatedCourseIDs.contains(courseID) && $0.hasChatHistory ? $0.id : nil }
        let activeNote = activeNoteItem.flatMap { $0.isNotebookNote && courseMembershipIndex.courseIDs(for: $0.id).contains(courseID) ? $0.id : nil }
        guard let point = validatedCourseResumePoint(CourseResumePoint(courseID: courseID, materialLocation: forcedMaterialLocation ?? activeMaterial ?? existing?.materialLocation, chatID: forcedChatID ?? activeChat ?? existing?.chatID, noteItemID: forcedNoteItemID ?? activeNote ?? existing?.noteItemID)) else { return false }
        courseResumePoints.removeAll { $0.courseID == courseID }
        courseResumePoints.append(point)
        courseResumePoints.sort { $0.courseID.uuidString < $1.courseID.uuidString }
        return true
    }

    var unassignedCourseMaterials: [StudyItem] { courseMaterials.filter { courseMembershipIndex.courseIDs(for: $0.id).isEmpty } }
    var unassignedCourseNotes: [StudyItem] { courseNotebookItems.filter { courseMembershipIndex.courseIDs(for: $0.id).isEmpty } }
    private func setAndSave<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<WorkspaceStore, Value>, to value: Value) {
        guard self[keyPath: keyPath] != value else { return }
        self[keyPath: keyPath] = value
        save()
    }
    func activateCourse(_ id: UUID?) { setAndSave(\.activeCourseID, to: id.flatMap { course(withID: $0) != nil ? $0 : nil }) }
    func selectCourseWorkspaceCourse(_ id: UUID?) { courseWorkspaceCourseID = id.flatMap { course(withID: $0) != nil ? $0 : nil } }
    func courseRootURL(for courseID: UUID) -> URL? { resolvedCourseRootURLs[courseID] }
    func courseRootUnavailableReason(for courseID: UUID) -> String? { courseRootUnavailableReasons[courseID] }

    func removeItemRegistration(_ itemID: String) {
        if let tabIndex = readerTabIDs.firstIndex(of: itemID) { readerTabIDs.remove(at: tabIndex) }
        pendingNotePersistenceTasks.removeValue(forKey: itemID)?.cancel()
        courseNoteLoadTasksByItemID.removeValue(forKey: itemID)?.cancel()
        courseNoteWriteTasksByItemID.removeValue(forKey: itemID)?.cancel()
        (fileMissingSinceByItemID[itemID], pendingNotePersistenceByItemID[itemID], courseNoteLoadGenerationByItemID[itemID]) = (nil, nil, nil)
        (pendingNoteWritesByItemID[itemID], noteOperationErrorsByItemID[itemID], noteBackingContentDigestsByItemID[itemID]) = (nil, nil, nil)
        (lastSelfWrittenNoteDigestsByItemID[itemID], loadedCourseNoteTextByItemID[itemID], studyLocationsByItemID[itemID]) = (nil, nil, nil)
        courseNoteWritesInFlight.remove(itemID)
        setNoteDraft(nil, for: itemID)
        for courseKey in Array(studyLocationsByCourseID.keys) { studyLocationsByCourseID[courseKey]?.removeValue(forKey: itemID) }
        importedItems.removeAll { $0.id == itemID }
        courseItemMemberships.removeAll { $0.itemID == itemID }
        noteSourceLinks.removeAll { $0.noteItemID == itemID || $0.sourceItemID == itemID }
        (materialNotePairings, noteMaterialPairings) = (materialNotePairings.filter { $0.key != itemID && $0.value != itemID }, noteMaterialPairings.filter { $0.key != itemID && $0.value != itemID })
        for index in studySessions.indices {
            studySessions[index].focusItemIDs.removeAll { $0 == itemID }
            if studySessions[index].materialItemID == itemID { studySessions[index].materialItemID = nil }
        }
        for index in courseResumePoints.indices {
            if courseResumePoints[index].materialLocation?.itemID == itemID { courseResumePoints[index].materialLocation = nil }
            if courseResumePoints[index].noteItemID == itemID { courseResumePoints[index].noteItemID = nil }
        }
        selectionRemarkRecords.removeAll { $0.itemID == itemID }
        if let activeThreadID = activeSelectionAskThreadID, !selectionAskThreadIDs.contains(activeThreadID) { activeSelectionAskThreadID = nil }
        if selectionContext?.itemID == itemID { selectionContext = nil }
        selectionAttachments.removeAll { $0.itemID == itemID }
        let dropsNav: (NavigationSnapshot) -> Bool = { $0.selectedItemID == itemID || $0.activeNotebookItemID == itemID }
        backNavigationStack.removeAll(where: dropsNav)
        forwardNavigationStack.removeAll(where: dropsNav)
        if selectedItemID == itemID { selectedItemID = nil }
        if activeNotebookItemID == itemID { (activeNotebookItemID, noteText) = (nil, noteText(for: nil)) }
        if courseWorkspaceTargetItemID == itemID { courseWorkspaceTargetItemID = nil }
        if blankNoteDraftMaterialID == itemID { (blankNoteDraftMaterialID, pendingBlankNoteText) = (nil, "") }
    }

    func relationCount(in courseID: UUID) -> Int {
        let (materialIDs, noteIDs) = (Set(courseMaterials(in: courseID).map(\.id)), Set(courseNotes(in: courseID).map(\.id)))
        return noteSourceLinks.lazy.filter { materialIDs.contains($0.sourceItemID) && noteIDs.contains($0.noteItemID) }.count
    }
    func sessionsTouchingCourse(_ courseID: UUID) -> [StudySession] { orderedStudySessions.filter { $0.hasChatHistory && $0.relatedCourseIDs.contains(courseID) } }
    func studyLocation(for itemID: String) -> StudyLocation? { studyLocation(for: itemID, in: activeCourseID) }
    func linkedNotes(for sourceItemID: String) -> [StudyItem] {
        let noteIDs = Set(linkedNoteIDs(for: sourceItemID))
        return courseNotebookItems.filter { noteIDs.contains($0.id) }
    }
    func linkedNoteIDs(for sourceItemID: String) -> [String] { noteSourceRelationIndex.noteIDs(for: sourceItemID) }
    func item(withID itemID: String) -> StudyItem? { itemIndex(withID: itemID).map { importedItems[$0] } }
    func linkedSourceIDs(for noteItemID: String) -> [String] { noteSourceRelationIndex.sourceIDs(for: noteItemID) }
    func linkedCourseSourceIDs(for noteItemID: String) -> [String] { noteSourceRelationIndex.sourceIDs(for: noteItemID).filter { item(withID: $0)?.isCourseMaterial == true } }

    func openContextualItem(_ itemID: String, kind: ContextualContentKind) {
        guard let item = item(withID: itemID), courseContextItemMatches(item, kind: kind) else { return }
        let pairedID = kind == .material ? activeNoteItem?.id : selectedMaterialItem?.id
        if kind == .material { selectMeasured(itemID: itemID, opensNotebook: false) } else {
            notePickerPresented = false
            select(itemID: itemID)
        }
        if let pairedID { rememberMaterialNotePair(materialID: kind == .material ? itemID : pairedID, noteID: kind == .material ? pairedID : itemID) }
        revealDocumentPane(kind == .material ? .reader : .notes, clearSelection: false)
    }
    private func rememberMaterialNotePair(materialID: String, noteID: String) {
        guard materialID != noteID, item(withID: materialID)?.isCourseMaterial == true, item(withID: noteID)?.isNotebookNote == true,
              materialNotePairings[materialID] != noteID || noteMaterialPairings[noteID] != materialID else { return }
        (materialNotePairings[materialID], noteMaterialPairings[noteID]) = (noteID, materialID)
        save()
    }
    private func librarySearchFiltered(_ items: [StudyItem]) -> [StudyItem] {
        let query = librarySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? items : items.filter { itemMatchesLibrarySearch($0, query: query) }
    }
    var filteredItems: [StudyItem] { librarySearchFiltered(allItems) }
    var activeStudySession: StudySession? { activeStudySessionID.flatMap(studySession(withID:)) }
    var orderedStudySessions: [StudySession] {
        if let cached = orderedStudySessionsCache { return cached }
        let selectionIDs = selectionAskThreadIDs
        let ordered = studySessions.filter { !selectionIDs.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
        orderedStudySessionsCache = ordered
        return ordered
    }
    var historicalStudySessions: [StudySession] { orderedStudySessions.filter(\.hasChatHistory) }
    // Unsent work is available in the chat switcher, but is not conversation history.
    var switchableStudySessions: [StudySession] { orderedStudySessions.filter(hasConversationContent) }
    func hasConversationContent(_ session: StudySession) -> Bool {
        session.hasChatHistory || !session.composerQuotes.isEmpty || !composerDraft(for: session.id).isEmpty
    }
    private var reusableBlankSession: StudySession? {
        guard let id = freshlyCreatedEmptyStudySessionID, id == activeStudySessionID,
              let session = studySession(withID: id), !hasConversationContent(session) else { return nil }
        return session
    }
    func studySessions(in courseID: UUID) -> [StudySession] { historicalStudySessions.filter { $0.relatedCourseIDs.contains(courseID) } }
    func learningMemoryKindLabel(_ kind: LearningMemoryKind) -> String {
        switch kind {
        case .goal: ui("目标", "Goal")
        case .progress: ui("学习进度", "Progress")
        case .understood: ui("已理解", "Understood")
        case .confusion: ui("困惑", "Confusion")
        case .nextStep: ui("下一步", "Next Step")
        case .summary: ui("学习小结", "Summary")
        case .preference: ui("偏好", "Preference")
        }
    }
    var activeStudySessionTitle: String { activeStudySession?.title ?? ui("新对话", "New chat") }
    var lastStudyLocation: StudyLocation? { studyLocationsByItemID.values.max { $0.lastStudiedAt < $1.lastStudiedAt } }
    var canResumePreviousStudy: Bool { lastStudyLocation != nil }

    @discardableResult func renameStudySession(_ id: UUID, title rawTitle: String) -> Bool {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = studySessionIndex(withID: id),
              studySessions[index].title != title || !studySessions[index].titleSetByUser else { return false }
        (studySessions[index].title, studySessions[index].titleSetByUser, studySessions[index].updatedAt) = (title, true, Date())
        save()
        return true
    }
    private func createBlankStudySession(title: String) -> StudySession {
        let session = StudySession(title: title)
        studySessions.append(session)
        sessionMessagePersistence.markLoaded(session.id)
        freshlyCreatedEmptyStudySessionID = session.id
        switchActiveStudySession(to: session)
        return session
    }
    @discardableResult func createStudySession(courseID: UUID?) -> StudySession? {
        if let session = reusableBlankSession { return session }
        saveActiveAgentDraft()
        syncActiveStudySession()
        let session = createBlankStudySession(title: ui("新对话", "New Chat"))
        invalidateAgentContext()
        save()
        return session
    }
    private func switchActiveStudySession(to session: StudySession) {
        (activeStudySessionID, messages) = (session.id, session.messages)
        restoreAgentDraft(for: session.id)
        restoreAgentReplyState(from: session)
    }
    @discardableResult func activateStudySession(_ id: UUID, expectedCourseID: UUID?, expectedScopeNeedsReview: Bool) -> Bool {
        guard let session = loadStudySessionForActivation(id) else { return false }
        if id == activeStudySessionID {
            messages = session.messages
            return true
        }
        saveActiveAgentDraft()
        syncActiveStudySession()
        if let blankID = reusableBlankSession?.id {
            studySessions.removeAll { $0.id == blankID }
            sessionDrafts.textBySession.removeValue(forKey: blankID)
        }
        freshlyCreatedEmptyStudySessionID = nil
        switchActiveStudySession(to: session)
        invalidateAgentContext()
        for courseID in session.relatedCourseIDs where session.hasChatHistory { _ = captureCourseResumePoint(courseID: courseID, chatID: id) }
        save()
        return true
    }
    func associateStudySession(_ id: UUID, with courseIDs: some Sequence<UUID>) {
        guard let index = studySessionIndex(withID: id) else { return }
        let next = Set(studySessions[index].relatedCourseIDs).union(Set(courseIDs).intersection(Set(courses.map(\.id))))
        guard next.count != studySessions[index].relatedCourseIDs.count else { return }
        studySessions[index].relatedCourseIDs = Self.sortedUUIDs(next)
        save()
    }
    func associateStudySession(_ id: UUID, withItemIDs itemIDs: some Sequence<String>) { associateStudySession(id, with: itemIDs.flatMap { courseMembershipIndex.courseIDs(for: $0) }) }
    private func agentContextCourseIDs(for itemIDs: some Sequence<String>, targetCourseID: UUID?) -> [UUID] {
        var result = Set<UUID>()
        for itemID in itemIDs {
            let memberships = courseMembershipIndex.courseIDs(for: itemID)
            if let targetCourseID, memberships.contains(targetCourseID) { result.insert(targetCourseID) } else { result.formUnion(memberships) }
        }
        return Self.sortedUUIDs(result)
    }

    func deleteStudySession(_ id: UUID) {
        if let run = agentRuns[id], run.agentRequestTask != nil {
            AgentConversationExecution.$run.withValue(run) { cancelAgentRequest(restoreDraft: false) }
            Task { @MainActor in
                await run.agentStopTask?.value
                deleteStudySession(id)
            }
            return
        }
        guard let index = studySessionIndex(withID: id) else { return }
        discardComposerPrediction(in: id)
        agentRuns.removeValue(forKey: id)
        let deletingActiveSession = activeStudySessionID == id
        if freshlyCreatedEmptyStudySessionID == id { freshlyCreatedEmptyStudySessionID = nil }
        sessionDrafts.textBySession.removeValue(forKey: id)
        sessionMessagePersistence.forget(id)
        studySessions.remove(at: index)
        selectionAskThreads.removeAll { $0.id == id }
        if activeSelectionAskThreadID == id { dismissFloatingSelectionAgent() }
        if deletingActiveSession {
            (activeStudySessionID, messages) = (nil, [])
            if let replacement = loadStudySessionForActivation(orderedStudySessions.first?.id) { switchActiveStudySession(to: replacement) }
            else { ensureActiveStudySession() }
            invalidateAgentContext(restoreAgentDraft: false)
        }
        save()
    }

    func resumePreviousStudy() {
        guard let location = lastStudyLocation, let item = item(withID: location.itemID) else { return }
        select(itemID: location.itemID)
        if item.isNotebookNote { return revealDocumentPane(.notes, clearSelection: false) }
        requestReaderPDFPage(location.pageIndex)
        requestReaderHTMLLocation(id: location.locationID, title: location.locationTitle)
        revealDocumentPane(.reader, clearSelection: false)
    }
    func ensureActiveStudySession(preferFresh: Bool = false) {
        if !preferFresh, let session = loadStudySessionForActivation(activeStudySessionID) ?? loadStudySessionForActivation(orderedStudySessions.first?.id) {
            return switchActiveStudySession(to: session)
        }
        _ = createBlankStudySession(title: ui("新对话", "New chat"))
    }
    private func applyFirstUserTitleIfNeeded(at index: Int, seed: String?) {
        if let seed, !studySessions[index].titleSetByUser, studySessions[index].messages.filter({ $0.role == .user }).count == 1 { studySessions[index].title = Self.sessionTitle(from: seed) }
    }
    func appendAgentMessage(_ message: AgentMessage) {
        if freshlyCreatedEmptyStudySessionID == (AgentConversationExecution.run?.chatID ?? activeStudySessionID) { freshlyCreatedEmptyStudySessionID = nil }
        let seed = message.role == .user ? message.text : nil
        if let chatID = AgentConversationExecution.run?.chatID, chatID != activeStudySessionID {
            guard let index = studySessionIndex(withID: chatID) else { return }
            studySessions[index].messages.append(message)
            studySessions[index].updatedAt = Date()
            applyFirstUserTitleIfNeeded(at: index, seed: seed)
        } else {
            messages.append(message)
            syncActiveStudySession(titleSeed: seed)
        }
        if let threadID = AgentConversationExecution.run?.selectionThreadID, let index = selectionAskThreadIndex(withID: threadID), !selectionAskThreads[index].messageIDs.contains(message.id) {
            selectionAskThreads[index].messageIDs.append(message.id)
            selectionAskThreads[index].updatedAt = Date()
        }
        save()
    }
    @discardableResult func updateAgentMessage(_ messageID: UUID, in chatID: UUID, _ update: (inout AgentMessage) -> Void) -> AgentMessage? {
        guard let sIdx = studySessionIndex(withID: chatID),
              let mIdx = studySessions[sIdx].messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }) else { return nil }
        update(&studySessions[sIdx].messages[mIdx])
        studySessions[sIdx].updatedAt = Date()
        let updated = studySessions[sIdx].messages[mIdx]
        if activeStudySessionID == chatID { messages = studySessions[sIdx].messages }
        save()
        return updated
    }
    func saveAgentVisualizationState(messageID: UUID, visualizationID: String, stateJSON: String) {
        guard (try? JSONSerialization.jsonObject(with: Data(stateJSON.utf8), options: .fragmentsAllowed)) != nil,
              let chatID = studySessions.first(where: { $0.messages.contains { $0.id == messageID } })?.id else { return }
        _ = updateAgentMessage(messageID, in: chatID) { message in
            message.contentBlocks = message.contentBlocks.map { block in
                guard case var .visualization(fragment) = block, fragment.id == visualizationID else { return block }
                fragment.stateJSON = stateJSON
                return .visualization(fragment)
            }
        }
    }
    func restoreAgentReplyState(from session: StudySession) {
        let reply = session.messages.last { $0.role == .assistant }
        (lastFailedAgentQuestion, lastAgentFailureKind) = (reply?.retryQuestion, reply?.failureKind)
    }
    private func saveActiveAgentDraft() { if let activeStudySessionID { sessionDrafts.textBySession[activeStudySessionID] = agentDraft } }
    func restoreAgentDraft(for sessionID: UUID) {
        agentDraft = sessionDrafts.textBySession[sessionID] ?? studySession(withID: sessionID)?.draft ?? ""
    }

    var agentReplyActionIDsInFlight = Set<UUID>()
    private typealias AgentReplyActionSnapshot = (messageID: UUID, chatID: UUID, courseID: UUID?, action: AgentReplyAction)
    private func agentReplyAction(messageID: UUID, actionID: UUID) -> AgentReplyActionSnapshot? {
        for session in studySessions {
            guard let message = session.messages.first(where: { $0.id == messageID && $0.role == .assistant }),
                  let action = message.actions.first(where: { $0.id == actionID }) else { continue }
            guard message.origin?.chatID == nil || message.origin?.chatID == session.id,
                  message.origin?.courseID.map(session.relatedCourseIDs.contains) != false else { return nil }
            return (messageID, session.id, message.origin?.courseID, action)
        }
        return nil
    }
    private func updateAgentReplyAction(_ snapshot: AgentReplyActionSnapshot, _ update: (inout AgentReplyAction) -> Void) {
        _ = updateAgentMessage(snapshot.messageID, in: snapshot.chatID) {
            guard let index = $0.actions.firstIndex(where: { $0.id == snapshot.action.id }) else { return }
            update(&$0.actions[index])
            $0.actions[index].updatedAt = Date()
        }
    }
    @discardableResult private func commitAgentReplyAction(
        _ snapshot: AgentReplyActionSnapshot, failureMessage: String, rollback: (() -> Void)? = nil, mutate: (inout AgentReplyAction) -> Void
    ) async -> Bool {
        updateAgentReplyAction(snapshot, mutate)
        guard await flushPendingWorkspaceSaveAsync() else {
            rollback?()
            await failAgentReplyAction(snapshot, message: workspaceSaveError ?? failureMessage)
            return false
        }
        return true
    }
    private func failAgentReplyAction(_ snapshot: AgentReplyActionSnapshot, message: String) async {
        updateAgentReplyAction(snapshot) { ($0.state, $0.failureMessage) = (.failed, message) }
        _ = await flushPendingWorkspaceSaveAsync()
    }
    private func failNoteActionRead(_ snapshot: AgentReplyActionSnapshot, action: String, itemID: String, error: Error, message: String) async {
        WeiBeiLog.workspace.error("code=agent_note_action_read_failed action=\(action, privacy: .public) item=\(itemID, privacy: .private) underlying=\(WeiBeiLog.code(error), privacy: .public) detail=\(WeiBeiLog.truncated(error.localizedDescription), privacy: .private)")
        await failAgentReplyAction(snapshot, message: message)
    }
    func agentReplyActionTargetTitle(_ action: AgentReplyAction) -> String? { action.targetItemID.flatMap(item(withID:)).map(displayTitle) ?? ((action.kind == .writeNote && action.targetItemID == nil) ? ui("新建笔记", "New note") : nil) }
    func agentReplyActionSourceTitle(_ action: AgentReplyAction) -> String? { action.sourceItemID.flatMap(item(withID:)).map(displayTitle) }
    func cancelAgentReplyAction(messageID: UUID, actionID: UUID) async {
        guard let snapshot = agentReplyAction(messageID: messageID, actionID: actionID),
              snapshot.action.state == .pending || (snapshot.action.state == .failed && snapshot.action.resultContentDigest == nil) else { return }
        _ = await commitAgentReplyAction(snapshot, failureMessage: ui("取消状态没有成功保存，可以重试。", "The cancellation was not saved. You can retry.")) { ($0.state, $0.failureMessage) = (.cancelled, nil) }
    }

#if targetEnvironment(macCatalyst)
    private func beginAgentActionSave() -> (() -> Void)? {
        var token: UIBackgroundTaskIdentifier = .invalid
        @MainActor func finish() {
            guard token != .invalid else { return }
            let active = token
            token = .invalid
            UIApplication.shared.endBackgroundTask(active)
        }
        token = UIApplication.shared.beginBackgroundTask(withName: "保存笔记动作") { MainActor.assumeIsolated { finish() } }
        return token == .invalid ? nil : { finish() }
    }
#if WEIBEI_ACCEPTANCE_CHECKS
    var agentActionSaveCheck: (() async -> Void)?
#endif
#endif

    private func runSerializedAgentReplyAction(messageID: UUID, actionID: UUID, isEligible: (AgentReplyAction) -> Bool, runsAcceptanceCheck: Bool = false, body: (AgentReplyActionSnapshot) async -> Void) async {
        guard agentReplyActionIDsInFlight.insert(actionID).inserted else { return }
        defer { agentReplyActionIDsInFlight.remove(actionID) }
        guard let snapshot = agentReplyAction(messageID: messageID, actionID: actionID), isCourseNotRemoving(snapshot.courseID), isEligible(snapshot.action) else { return }
        if let itemID = snapshot.action.targetItemID {
            if agentNoteActionWaiters[itemID] == nil { agentNoteActionWaiters[itemID] = [] }
            else { await withCheckedContinuation { agentNoteActionWaiters[itemID, default: []].append($0) } }
        }
        defer {
            if let itemID = snapshot.action.targetItemID {
                if agentNoteActionWaiters[itemID]?.isEmpty == false { agentNoteActionWaiters[itemID]?.removeFirst().resume() }
                else { agentNoteActionWaiters.removeValue(forKey: itemID) }
            }
        }
        guard !Task.isCancelled else { return }
#if targetEnvironment(macCatalyst)
        let finishSave = beginAgentActionSave()
        if finishSave == nil { WeiBeiLog.workspace.info("code=agent_action_background_assertion_unavailable operation_continued") }
        defer { finishSave?() }
#if WEIBEI_ACCEPTANCE_CHECKS
        if runsAcceptanceCheck { await agentActionSaveCheck?() }
#endif
#endif
        await body(snapshot)
    }

    func performNativeAgentAction(_ proposed: AgentReplyAction, userRequested: Bool, request: StudyAgentRequest, target: AgentConversationTarget, messageID: UUID) async -> NativeStorePersistReceipt {
        guard let message = sessionMessage(id: messageID, in: target.sessionID), message.origin?.requestID == request.id, proposed.contextRevision == request.contextRevision else {
            return .rejected("本次写入请求已失效，内容未写入。")
        }
        do { try validateAgentConversationTarget(target, mustBeActive: false) } catch { return .rejected(error.localizedDescription) }
        var action = message.actions.last(where: { $0.kind == proposed.kind && $0.proposedMarkdown == proposed.proposedMarkdown && $0.targetItemID == proposed.targetItemID && $0.sourceItemID == proposed.sourceItemID }) ?? proposed
        if action.state == .executed { return NativeStorePersistReceipt(status: .unchanged, message: "该操作已经完成，无需重复执行。", action: action) }
        if action.state == .failed { return NativeStorePersistReceipt(status: .failed, message: action.failureMessage ?? "上次写入未完成，内容已保留，请核对后重试。", action: action) }
        if action.kind == .writeNote, let noteID = action.targetItemID, let priorWrite = message.actions.last(where: { $0.kind == .writeNote && $0.targetItemID == noteID && $0.state == .executed }) {
            action.baselineContentDigest = priorWrite.resultContentDigest
        }
        let missingCourse = target.courseID == nil && action.kind == .createRelation
        if missingCourse { action.failureMessage = "内容已保留为待处理建议，请先选择目标课程。" }
        guard updateAgentMessage(messageID, in: target.sessionID, { msg in
            if let index = msg.actions.firstIndex(where: { $0.id == action.id }) { msg.actions[index] = action } else { msg.actions.append(action) }
        }) != nil else { return .rejected("会话已不存在，内容未写入。") }
        if !(await flushPendingWorkspaceSaveAsync()) {
            guard userRequested else { return NativeStorePersistReceipt(status: .failed, message: "这条建议尚未保存，内容仍保留在魏碑里，请重试。", action: action) }
            WeiBeiLog.workspace.error("code=agent_action_metadata_unwritten primary_write_continued")
        }
        if !userRequested || missingCourse { return NativeStorePersistReceipt(status: .pending, message: action.failureMessage ?? "建议已保留，等待用户采用；尚未执行写入。", action: action) }
        await confirmAgentReplyAction(messageID: messageID, actionID: action.id)
        guard let saved = agentReplyAction(messageID: messageID, actionID: action.id)?.action else { return .rejected("无法读取本次写入结果。") }
        if saved.state == .executed {
            let title = saved.targetItemID.flatMap(item(withID:)).map(displayTitle) ?? "笔记"
            return NativeStorePersistReceipt(status: .saved, message: saved.kind == .writeNote ? "已写入「\(title)」。" : "已建立笔记与材料的关联。", action: saved)
        }
        return NativeStorePersistReceipt(status: .failed, message: saved.failureMessage ?? "本次操作没有完成，建议内容已保留。", action: saved)
    }

    func confirmAgentReplyAction(messageID: UUID, actionID: UUID, proposedMarkdown: String? = nil) async {
        await runSerializedAgentReplyAction(messageID: messageID, actionID: actionID, isEligible: { $0.state == .pending || $0.state == .failed }, runsAcceptanceCheck: true) {
            switch $0.action.kind {
            case .writeNote: await confirmAgentNoteAction(snapshot: $0, proposedMarkdown: proposedMarkdown)
            case .createRelation: await confirmAgentRelationAction(snapshot: $0)
            }
        }
    }
    func undoAgentReplyAction(messageID: UUID, actionID: UUID) async {
        await runSerializedAgentReplyAction(messageID: messageID, actionID: actionID, isEligible: { $0.state == .executed || ($0.state == .failed && ($0.resultContentDigest != nil || $0.createdRelationID != nil)) }) {
            switch $0.action.kind {
            case .writeNote: await undoAgentNoteAction(snapshot: $0)
            case .createRelation: await undoAgentRelationAction(snapshot: $0)
            }
        }
    }

    private var noteWriteFailureMessage: String { workspaceSaveError ?? ui("笔记没有成功写入，建议内容已保留，可以重试。", "The note was not written. The proposal was kept for retry.") }
    private var noteActionStatusUnsavedMessage: String { ui("笔记已写入，但动作状态没有成功保存；可以安全重试。", "The note was written, but the action status was not saved.") }

    private func confirmAgentNoteAction(snapshot: AgentReplyActionSnapshot, proposedMarkdown: String?) async {
        var action = snapshot.action
        let proposal = (proposedMarkdown ?? action.proposedMarkdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !proposal.isEmpty else { return await failAgentReplyAction(snapshot, message: ui("笔记建议是空的。", "The note proposal is empty.")) }
        guard let targetItemID = action.targetItemID else { return await confirmAgentNewCourseNoteAction(snapshot: snapshot, proposal: proposal) }
        guard let target = item(withID: targetItemID), target.isNotebookNote, item(targetItemID, belongsTo: snapshot.courseID) else {
            return await failAgentReplyAction(snapshot, message: ui("目标笔记已不存在或不属于这条 Chat 的课程。", "The target note is missing or outside this Chat's course."))
        }
        do {
            var current = try await agentActionNoteMarkdown(target), currentDigest = Self.textDigest(current)
            let result: String
            if action.resultContentDigest == currentDigest { result = current } else {
                if action.resultContentDigest != nil, action.baselineContentDigest != currentDigest {
                    guard await userOperationRisks.confirm(
                        title: ui("仍然添加这条建议？", "Add this proposal again?"), actionLabel: ui("追加建议", "Append Suggestion"),
                        message: ui("笔记在上次写入后又发生了变化。继续会把这条建议添加到当前正文末尾，可能产生重复内容；现有正文会保留。", "The note changed after the previous write. Continuing appends this proposal to the current text and may create duplicate content. Existing text is kept.")
                    ) else { return }
                    current = try await agentActionNoteMarkdown(target)
                    currentDigest = Self.textDigest(current)
                }
                if let baseline = action.baselineContentDigest, baseline != currentDigest { WeiBeiLog.workspace.info("code=note_proposal_baseline_changed appending_to_current_text") }
                let block = noteBlockForAgentAnswer(proposal)
                result = current.isEmpty ? block : current + (current.hasSuffix("\n") ? "\n" : "\n\n") + block
                (action.baselineContentDigest, action.resultContentDigest) = (currentDigest, Self.textDigest(result))
            }
            if target.editsBackingMarkdownFile { noteBackingContentDigestsByItemID[target.id] = currentDigest }
            updateAgentReplyAction(snapshot) { ($0.proposedMarkdown, $0.baselineContentDigest, $0.resultContentDigest, $0.failureMessage) = (proposal, action.baselineContentDigest, action.resultContentDigest, nil) }
            guard await persistAgentActionNote(result, target: target, resultDigest: action.resultContentDigest) else { return await failAgentReplyAction(snapshot, message: noteWriteFailureMessage) }
            _ = await commitAgentReplyAction(snapshot, failureMessage: noteActionStatusUnsavedMessage) { ($0.state, $0.failureMessage) = (.executed, nil) }
        } catch {
            await failNoteActionRead(snapshot, action: "write", itemID: target.id, error: error, message: ui("没有读取到目标笔记，因此没有写入；原笔记和这条建议都已保留。请确认笔记文件可访问后重试。", "The target note could not be read, so nothing was written. The original note and this proposal are both preserved. Make sure the note file is accessible, then try again."))
        }
    }

    private func confirmAgentNewCourseNoteAction(snapshot: AgentReplyActionSnapshot, proposal: String) async {
        let courseID = snapshot.courseID, lines = proposal.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let heading = lines.lazy.filter { $0.hasPrefix("#") }.map { $0.drop(while: { $0 == "#" || $0.isWhitespace }).trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let title = String((heading ?? lines.first ?? ui("整理建议", "Organization suggestion")).prefix(36))
        let (fileStem, proposalDigest) = (safeFileStem(title), Self.textDigest(proposal))
        let (fileName, opts): (String, String.CompareOptions) = ("\(fileStem).md", [.caseInsensitive, .diacriticInsensitive])
        let candidateNotes = courseID.map(courseNotes(in:)) ?? courseNotebookItems.filter { isCommonItem($0) }
        let matchedNote = candidateNotes.first(where: {
            $0.subtitle.compare(fileName, options: opts) == .orderedSame || $0.urlPath.map { URL(fileURLWithPath: $0).lastPathComponent.compare(fileName, options: opts) } == .orderedSame
        }) ?? candidateNotes.first(where: { $0.title.compare(fileStem, options: opts) == .orderedSame })
        let itemID: String?
        if let existing = matchedNote, let current = try? await agentActionNoteMarkdown(existing), Self.textDigest(current) == proposalDigest { itemID = existing.id }
        else if let courseID { itemID = await createCourseNotebookNote(courseID: courseID, title: title, markdown: proposal, revealInWorkspace: false, conflictResolution: .keepBoth(preferredFileName: nil), presentsError: false) }
        else { itemID = libraryMigrationInFlight ? nil : createNotebookNote(sourceItem: nil, title: title, initialMarkdown: proposal, revealInWorkspace: false)?.id }
        guard let itemID else { return await failAgentReplyAction(snapshot, message: noteWriteFailureMessage) }
        _ = await commitAgentReplyAction(snapshot, failureMessage: noteActionStatusUnsavedMessage) {
            ($0.proposedMarkdown, $0.targetItemID, $0.baselineContentDigest, $0.resultContentDigest, $0.state, $0.failureMessage) = (proposal, itemID, Self.noteContentDigest(Data()), proposalDigest, .executed, nil)
        }
    }

    private func undoAgentNoteAction(snapshot: AgentReplyActionSnapshot) async {
        let action = snapshot.action
        guard let targetItemID = action.targetItemID, let target = item(withID: targetItemID), target.isNotebookNote,
              item(targetItemID, belongsTo: snapshot.courseID), let resultDigest = action.resultContentDigest, let proposal = action.proposedMarkdown else { return }
        do {
            let current = try await agentActionNoteMarkdown(target), currentDigest = Self.textDigest(current)
            if currentDigest != action.baselineContentDigest {
                let block = noteBlockForAgentAnswer(proposal)
                let candidates = ["\n\n\(block)", "\n\(block)", block].compactMap { current.hasSuffix($0) ? String(current.dropLast($0.count)) : nil }
                let restored = action.baselineContentDigest.flatMap { digest in candidates.first { Self.textDigest($0) == digest } } ?? candidates.first
                guard currentDigest == resultDigest, let restored, await persistAgentActionNote(restored, target: target, resultDigest: Self.textDigest(restored)) else {
                    return await failAgentReplyAction(snapshot, message: ui("笔记在写入后又发生了变化，魏碑没有自动撤销。", "The note changed after the write, so WeiBei did not undo it automatically."))
                }
            }
            _ = await commitAgentReplyAction(snapshot, failureMessage: ui("笔记已恢复，但撤销状态没有成功保存；可以安全重试。", "The note was restored, but the undo status was not saved.")) { ($0.state, $0.failureMessage) = (.cancelled, nil) }
        } catch {
            await failNoteActionRead(snapshot, action: "undo", itemID: target.id, error: error, message: ui("没有读取到目标笔记，因此没有执行撤销；当前笔记内容保持不变。请确认笔记文件可访问后重试。", "The target note could not be read, so the undo was not performed. The current note content is unchanged. Make sure the note file is accessible, then try again."))
        }
    }

    private func confirmAgentRelationAction(snapshot: AgentReplyActionSnapshot) async {
        let action = snapshot.action
        let (noteCourses, sourceCourses) = (action.targetItemID.map { Set(courseMembershipIndex.courseIDs(for: $0)) } ?? [], action.sourceItemID.map { Set(courseMembershipIndex.courseIDs(for: $0)) } ?? [])
        let scopeMatches = snapshot.courseID.map { noteCourses.contains($0) && sourceCourses.contains($0) } ?? !noteCourses.intersection(sourceCourses).isEmpty
        guard let noteItemID = action.targetItemID, let sourceItemID = action.sourceItemID, let note = item(withID: noteItemID), note.isNotebookNote,
              let source = item(withID: sourceItemID), source.isCourseMaterial, source.id != note.id, scopeMatches else {
            return await failAgentReplyAction(snapshot, message: ui("要关联的笔记或文稿已不存在，或不属于同一课程。", "The note or material is missing or no longer belongs to the same course."))
        }
        if let existing = noteSourceLinks.first(where: { $0.noteItemID == note.id && $0.sourceItemID == source.id }) {
            guard existing.id == action.createdRelationID else { return await failAgentReplyAction(snapshot, message: ui("这份笔记和文稿已经有关联，魏碑没有重复建立。", "This note and material are already related.")) }
            _ = await commitAgentReplyAction(snapshot, failureMessage: ui("关系状态没有成功保存，可以重试。", "The relation status was not saved. You can retry.")) { ($0.state, $0.createdRelationID, $0.failureMessage) = (.executed, existing.id, nil) }
            return
        }
        let relation = NoteSourceLink(id: action.id, noteItemID: note.id, sourceItemID: source.id)
        noteSourceLinks.append(relation)
        let saved = await commitAgentReplyAction(snapshot, failureMessage: ui("关系没有成功保存，可以重试。", "The relation was not saved. You can retry."), rollback: {
            self.noteSourceLinks.removeAll { $0.id == relation.id }
            self.updateAgentReplyAction(snapshot) { $0.createdRelationID = nil }
        }) { ($0.state, $0.createdRelationID, $0.failureMessage) = (.executed, relation.id, nil) }
        if saved { invalidateAgentContext() }
    }
    private func undoAgentRelationAction(snapshot: AgentReplyActionSnapshot) async {
        guard let relationID = snapshot.action.createdRelationID, let relation = noteSourceLinks.first(where: { $0.id == relationID }) else { return }
        noteSourceLinks.removeAll { $0.id == relationID }
        let saved = await commitAgentReplyAction(snapshot, failureMessage: ui("关系没有成功撤销，可以重试。", "The relation was not undone. You can retry."), rollback: { self.noteSourceLinks.append(relation) }) { ($0.state, $0.failureMessage) = (.cancelled, nil) }
        if saved { invalidateAgentContext() }
    }
    private func item(_ itemID: String, belongsTo courseID: UUID?) -> Bool { item(withID: itemID) != nil && (courseID.map { courseMembershipIndex.courseIDs(for: itemID).contains($0) } ?? true) }
    private func agentEditorDraft(for id: String) async throws -> NoteEditorSnapshotReadyEvent? {
        guard activeNoteItemID == id, noteEditingSession.documentID == id, noteEditingSession.dirty else { return nil }
        let snapshot = try await noteEditingSession.snapshot(persists: false)
        guard snapshot.documentID == id else { throw CancellationError() }
        return snapshot
    }

    private func agentActionNoteMarkdown(_ item: StudyItem) async throws -> String {
        if activeNoteItemID == item.id, noteEditingSession.documentID == item.id {
            guard await freshActiveNoteEditorSnapshot(), !noteEditingSession.dirty,
                  activeNoteItemID == item.id, noteEditorRecoveryConflictsByItemID[item.id] == nil else {
                throw AgentConversationTargetError(message: ui("笔记仍在编辑或有未解决的冲突，已保留建议。请保存后重试。", "The note has pending edits or a conflict. Save it, then retry the saved proposal."))
            }
        }
        if !item.editsBackingMarkdownFile, let pending = notesByItemID[item.id] { return pending }
        if let cached = activeNoteItemID == item.id ? noteText : (notesByItemID[item.id] ?? loadedCourseNoteTextByItemID[item.id]) { return cached }
        return item.editsBackingMarkdownFile ? try await readNoteBackingMarkdown(item) : defaultNote(for: item)
    }

    func notePDFSource(itemID: String) async throws -> NotePDFSource {
        guard let item = item(withID: itemID), item.isNotebookNote else { throw CocoaError(.fileReadNoSuchFile) }
        let markdown: String
        if activeNoteItemID == itemID, noteEditingSession.documentID == itemID, noteEditingSession.dirty {
            let snapshot = try await noteEditingSession.snapshot(persists: false)
            guard snapshot.documentID == itemID else { throw CocoaError(.fileReadNoSuchFile) }
            markdown = snapshot.markdown
        } else if let draft = notesByItemID[itemID] { markdown = draft }
        else if item.editsBackingMarkdownFile { markdown = try await readNoteBackingMarkdown(item, refreshTracking: false) }
        else { markdown = activeNoteItemID == itemID ? noteText : defaultNote(for: item) }
        let compactTypography = activeNoteItemID == itemID ? await noteEditingSession.compactTypographyForExport(documentID: itemID) : nil
        guard let current = self.item(withID: itemID) else { throw CocoaError(.fileReadNoSuchFile) }
        let title = NoteTabDisplayTitle.resolve(customTitle: current.customDisplayTitle, noteTitle: current.title, body: markdown)
        let directory = (resolvedLibraryURL(for: current) ?? current.url)?.deletingLastPathComponent(), appFiles = workspaceDirectory.appendingPathComponent("Files", isDirectory: true)
        return NotePDFSource(title: title.isEmpty ? current.title : title, markdown: markdown, baseURL: directory ?? appFiles, attachments: directory?.appendingPathComponent(".weibei-assets", isDirectory: true) ?? appFiles.appendingPathComponent("Attachments", isDirectory: true), compactTypography: compactTypography)
    }

    private func readNoteBackingMarkdown(_ item: StudyItem, refreshTracking: Bool = true) async throws -> String {
        let url: URL, identity: ImportedFileIdentity, courseAccess: VerifiedCourseOwnedNoteAccess?
        if case .courseOwned = item.storage {
            guard let access = verifiedCourseOwnedNoteAccess(item, refreshTracking: refreshTracking) else { throw CourseOwnedFileError.verificationFailed }
            (url, identity, courseAccess) = (access.url, access.fileIdentity, access)
        } else {
            let registeredURL = refreshTracking ? item.url : resolvedLibraryURL(for: item) ?? item.url
            guard let itemURL = registeredURL, let itemIdentity = refreshTracking ? item.importedFileIdentity : registeredURL.flatMap(importedFileIdentityResolver) else {
                if refreshTracking { return notesByItemID[item.id] ?? defaultNote(for: item) }
                throw CocoaError(.fileReadNoSuchFile)
            }
            (url, identity, courseAccess) = (itemURL, itemIdentity, nil)
        }
        let result = try await courseProjectFileWorker.readMarkdown(at: url, expectedIdentity: identity)
        if let courseAccess {
            guard let current = self.item(withID: item.id), let currentAccess = verifiedCourseOwnedNoteAccess(current, refreshTracking: refreshTracking), currentAccess.matches(courseAccess) else { throw CourseOwnedFileError.verificationFailed }
        }
        return result.markdown
    }

    private func persistAgentActionNote(_ markdown: String, target: StudyItem, resultDigest: String?) async -> Bool {
        updateNote(markdown, for: target.id)
        await flushPendingNotePersistenceAsync(flushWorkspace: false)
        if case .courseOwned = target.storage { while let task = courseNoteWriteTasksByItemID[target.id] { await task.value } }
        let persisted = target.editsBackingMarkdownFile ? notesByItemID[target.id] == nil && resultDigest != nil && noteBackingContentDigestsByItemID[target.id] == resultDigest : notesByItemID[target.id] == markdown
        if !persisted {
            guard target.editsBackingMarkdownFile, await retryNoteSaveFromUser(itemID: target.id) else { return false }
        }
        return await flushPendingWorkspaceSaveAsync()
    }
    func syncActiveStudySession(titleSeed: String? = nil) {
        guard let activeStudySessionID, let index = studySessionIndex(withID: activeStudySessionID) else { return }
        (studySessions[index].messages, studySessions[index].updatedAt) = (messages, Date())
        applyFirstUserTitleIfNeeded(at: index, seed: titleSeed)
    }
    static func sessionTitle(from text: String) -> String {
        let title = text.replacingOccurrences(of: #"[`*_>#\[\]()]"#, with: "", options: .regularExpression).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? "Study Session" : String(title.prefix(36))
    }

    var navigableItems: [StudyItem] { librarySearchFiltered(courseMaterials) }
    var selectedItem: StudyItem? { selectedItemID.flatMap(item(withID:)) }
    var selectedMaterialItem: StudyItem? { selectedItem.flatMap { $0.isCourseMaterial ? $0 : nil } }

    var readerTabMaterials: [StudyItem] {
        readerTabIDs.compactMap { id in
            guard let item = item(withID: id), item.isCourseMaterial else { return nil }
            if let courseID = activeCourseID {
                let ids = courseIDs(for: item.id)
                guard ids.isEmpty || ids.contains(courseID) else { return nil }
            }
            return item
        }
    }

    func readerTabProgressSummary(for item: StudyItem) -> String? {
        let location = studyLocation(for: item.id)
        if item.kind == .pdf { return location?.pageIndex.map { ui("第 \($0 + 1) 页", "Page \($0 + 1)") } }
        guard let raw = location?.locationTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let cleaned = Self.userFacingReferenceTitle(raw)
        return (!cleaned.isEmpty && cleaned != displayTitle(for: item)) ? cleaned : nil
    }
    func selectReaderTab(_ itemID: String?) {
        if let itemID { guard readerTabMaterials.contains(where: { $0.id == itemID }) else { return } }
        if selectedItemID != itemID { selectMeasured(itemID: itemID, opensNotebook: false) }
        if materialPickerPresented { materialPickerPresented = false }
        focus(.reader)
    }
    func closeReaderTab(_ itemID: String) {
        let tabs = readerTabMaterials
        guard let index = tabs.firstIndex(where: { $0.id == itemID }) else { return }
        readerTabIDs.removeAll { $0 == itemID }
        guard selectedItemID == itemID else { return save() }
        selectReaderTab(tabs.dropFirst(index + 1).first?.id ?? tabs.prefix(index).last?.id)
    }

    var activeNoteItem: StudyItem? { activeNotebookItemID.flatMap(item(withID:)).flatMap { $0.isNotebookNote ? $0 : nil } }
    var activeNoteItemID: String? { activeNoteItem?.id }
    var hasSelectedMaterial: Bool { selectedMaterialItem != nil }
    var canNavigateBack: Bool { !backNavigationStack.isEmpty }
    var canNavigateForward: Bool { !forwardNavigationStack.isEmpty }
    var visibleDocumentPaneOrder: [WorkspacePaneRole] { normalizedThreePaneOrder.filter(isPaneVisible) }
    func isPaneVisible(_ role: WorkspacePaneRole) -> Bool {
        switch role {
        case .reader: showReader
        case .agent: showAgent
        case .notes: showNotes
        }
    }
    private func navigateWorkspaceHistory(backward: Bool) {
        guard let target = (backward ? backNavigationStack : forwardNavigationStack).last else { return }
        requestNoteSelectionTransition(to: target.activeNotebookItemID) { [weak self] in
            guard let self, let destination = backward ? backNavigationStack.popLast() : forwardNavigationStack.popLast() else { return }
            if backward { forwardNavigationStack.append(navigationSnapshot()) } else { backNavigationStack.append(navigationSnapshot()) }
            applyNavigationSnapshot(destination)
        }
    }
    func navigateBackInWorkspace() { navigateWorkspaceHistory(backward: true) }
    func navigateForwardInWorkspace() { navigateWorkspaceHistory(backward: false) }
    var canUseSelectedMarkdownAsNotebookNote: Bool { selectedItem?.canBecomeNotebookNote == true }
    var currentMarkdownBaseURL: URL? { activeNoteItem?.url?.deletingLastPathComponent() ?? appOwnedFilesDirectory() }
    var currentAttachmentDirectory: URL? { activeNoteItem?.url?.deletingLastPathComponent().appendingPathComponent(".weibei-assets", isDirectory: true) ?? appOwnedFilesDirectory().appendingPathComponent("Attachments", isDirectory: true) }
    var selectedMaterialTitle: String { selectedMaterialItem.map(displayTitle) ?? ui("未选择文稿", "No document selected") }
    var agentMessageSourceTitle: String? { hasSelectedMaterial ? currentSourceReferenceTitle : activeNoteItem.map(displayTitle) }
    var currentReferenceTitle: String { readerLocationTitle ?? selectedMaterialItem.map(displayTitle) ?? activeNoteItem.map(displayTitle) ?? ui("当前笔记", "Current note") }
    var effectiveReaderSearch: String { readerSourceHighlight.isEmpty ? readerSearch : readerSourceHighlight }

    var currentSourceReferenceTitle: String {
        guard let item = selectedMaterialItem else { return activeNoteItem.map(displayTitle) ?? ui("当前笔记", "Current note") }
        let itemTitle = sourceReferenceBaseTitle(for: item)
        func sectionIDTitle(_ id: String, _ section: String) -> String { ui("\(itemTitle)，章节标识：\(id)，章节：\(section)", "\(itemTitle), section id: \(id), section: \(section)") }
        switch item.kind {
        case .pdf: return ui("\(itemTitle)，第 \(readerPageIndex + 1) 页", "\(itemTitle), page \(readerPageIndex + 1)")
        case .docx, .pptx, .markdown: return readerLocationID.map { sectionIDTitle($0, readerLocationTitle ?? itemTitle) } ?? itemTitle
        case .html:
            guard let locationTitle = readerLocationTitle, locationTitle != itemTitle else { return itemTitle }
            if let id = readerLocationID, id.hasPrefix("html-section-") || id.hasPrefix("html-block-") { return sectionIDTitle(id, locationTitle) }
            if let id = readerLocationID, id.hasPrefix("html-heading-"), let ordinal = Int(id.dropFirst("html-heading-".count)).map({ $0 + 1 }) {
                return ui("\(itemTitle)，章节序号：\(ordinal)，章节：\(locationTitle)", "\(itemTitle), section number: \(ordinal), section: \(locationTitle)")
            }
            return ui("\(itemTitle)，章节：\(locationTitle)", "\(itemTitle), section: \(locationTitle)")
        case .text: return itemTitle
        }
    }
    private func sourceReferenceBaseTitle(for item: StudyItem) -> String {
        let title = displayTitle(for: item)
        guard importedItems.lazy.filter({ self.displayTitle(for: $0) == title }).count > 1, let index = itemIndex(withID: item.id) else { return title }
        return ui("\(title)，条目：\(index + 1)", "\(title), item: \(index + 1)")
    }

    var hasSelectionAttachments: Bool { !selectionAttachments.isEmpty }
    var agentSelectionTitle: String? { agentSelectionTitle(from: currentAgentSelections()) }
    var agentSelectionText: String? { agentSelectionText(from: currentAgentSelections()) }
    private func currentAgentSelections(allowedItemIDs: Set<String>? = nil) -> [SelectionContext] { selectionAttachments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (allowedItemIDs == nil || $0.itemID.map(allowedItemIDs!.contains) == true) } }
    private func agentSelectionTitle(from selections: [SelectionContext]) -> String? { selections.isEmpty ? nil : (selections.count == 1 ? selections[0].ownerTitle : ui("\(selections.count) 个已选文本片段", "\(selections.count) selected text fragments")) }
    private func agentSelectionText(from selections: [SelectionContext]) -> String? {
        selections.isEmpty ? nil : selections.enumerated().map { ui("片段 \($0 + 1)（来源：\($1.ownerTitle)）：\n\($1.text)", "Fragment \($0 + 1) (source: \($1.ownerTitle)):\n\($1.text)") }.joined(separator: "\n\n")
    }
    private func agentSelectionSources(from selections: [SelectionContext]) -> [AgentReplySource] {
        selections.compactMap { selection in
            let excerpt = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !excerpt.isEmpty else { return nil }
            let ref = SourceReferenceTitle.parse(selection.ownerTitle)
            return AgentReplySource(itemID: selection.itemID, kind: .selection, title: ref.title, label: "[选区：\(selection.ownerTitle)]", excerpt: String(excerpt.prefix(400)), pageIndex: ref.pageIndex, sectionTitle: ref.sectionTitle, sectionLocationID: ref.sectionLocationID, sectionOrdinal: ref.sectionOrdinal, courseItemOrdinal: ref.courseItemOrdinal)
        }
    }
    private func checkpointActiveAgentStreamingText() {
        for run in agentRuns.values {
            guard let messageID = run.activeAgentReplyMessageID, let chatID = run.chatID, !run.latestAgentStreamingText.isEmpty,
                  let message = sessionMessage(id: messageID, in: chatID), message.completionState == .generating, message.text != run.latestAgentStreamingText else { continue }
            _ = updateAgentMessage(messageID, in: chatID) { $0.text = run.latestAgentStreamingText }
        }
    }

    var agentNoteTitle: String {
        if let note = activeNoteItem {
            let title = noteListDisplayTitle(for: note)
            return title.isEmpty ? ui("未命名笔记", "Untitled note") : title
        }
        return selectedMaterialItem.map { ui("\(displayTitle(for: $0)) 的笔记", "Notes for \(displayTitle(for: $0))") } ?? ui("当前笔记", "Current note")
    }
    var agentConversationSubtitle: String { activeStudySessionTitle }
    var agentPromptScope: String { hasSelectedMaterial ? ui("当前文稿和当前笔记", "the current document and current note") : ui("当前笔记", "the current note") }
    var agentInputPrompt: String { ui("问点什么…", "Ask anything") }
    var canApplyAgentAnswer: Bool { lastUsableAgentAnswer != nil }
    var lastUsableAgentAnswerID: UUID? { lastUsableAgentAnswer?.id }
    var lastRegeneratableAgentReplyID: UUID? {
        guard !isAskingAgent, !isStoppingAgent, let reply = messages.last, reply.completionState == .completed, reply.isUsableAgentAnswer, messages.dropLast().last?.role == .user else { return nil }
        return reply.id
    }
    var canReplaceNoteSelection: Bool { canApplyAgentAnswer && selectionContext?.isReplaceableNoteSelection == true }
    var appDisplayName: String { ui("魏碑", "WeiBei") }
    var brandLatinName: String { "WeiBei" }
    func ui(_ chinese: String, _ english: String) -> String { interfaceLanguage.text(chinese, english) }
    func displayTitle(for item: StudyItem) -> String { item.title }
    func noteListRequest(for item: StudyItem) -> CourseSidebarTagRequest? {
        guard item.isNotebookNote else { return nil }
        return sidebarTagRequest(for: item, draftToken: item.id == activeNoteItemID ? noteTextToken : nil)
    }
    private func noteMetadata(for item: StudyItem, in list: NoteListMetadata?) -> CourseSidebarNoteMeta? {
        guard let request = noteListRequest(for: item) else { return nil }
        return list?.loaded[request] ?? cachedSidebarNoteMeta(for: request)
    }
    func noteListDisplayTitle(for item: StudyItem, in list: NoteListMetadata? = nil) -> String {
        guard item.isNotebookNote else { return item.title }
        if let custom = NoteTabDisplayTitle.normalizedCustomTitle(item.customDisplayTitle) { return custom }
        if list == nil, item.id == activeNoteItemID {
            return NoteTabDisplayTitle.resolve(customTitle: nil, noteTitle: item.title, body: noteText)
        }
        return noteMetadata(for: item, in: list)?.resolvedTitle ?? item.title
    }
    func displaySubtitle(for item: StudyItem) -> String { fileMissingSinceByItemID[item.id] != nil ? ui("文件不存在", "File missing") : item.subtitle }
    func sidebarTagMarkdown(itemID: String) async -> String? {
        guard let item = item(withID: itemID), item.isNotebookNote else { return nil }
        if activeNoteItemID == itemID { return noteText }
        if let draft = notesByItemID[itemID] { return draft }
        guard item.editsBackingMarkdownFile else { return defaultNote(for: item) }
        // A preview must not change the editor's file identity, baseline or error state.
        return try? await readNoteBackingMarkdown(item, refreshTracking: false)
    }
    func itemMatchesLibrarySearch(_ item: StudyItem, query: String, in list: NoteListMetadata? = nil) -> Bool {
        if noteListDisplayTitle(for: item, in: list).localizedCaseInsensitiveContains(query) || item.title.localizedCaseInsensitiveContains(query)
            || displaySubtitle(for: item).localizedCaseInsensitiveContains(query) || item.kind.label(language: interfaceLanguage).localizedCaseInsensitiveContains(query) { return true }
        guard item.isNotebookNote else { return false }
        if list == nil, item.id == activeNoteItemID { return MarkdownTagSearch.matches(query: query, in: noteText) }
        return MarkdownTagSearch.matches(query: query, tags: noteMetadata(for: item, in: list)?.tags ?? [])
    }
    private func loadedAgentNoteText(for item: StudyItem) -> String? { item.isNotebookNote ? (item.id == activeNoteItemID ? noteText : (notesByItemID[item.id] ?? loadedCourseNoteTextByItemID[item.id])) : nil }
    private func agentToolNoteText(for item: StudyItem, editorText: String? = nil) -> String? {
        guard let text = pendingNotePersistenceByItemID[item.id]?.markdown ?? editorText ?? loadedAgentNoteText(for: item) else { return nil }
        guard item.editsBackingMarkdownFile, pendingNotePersistenceByItemID[item.id] == nil, let baseline = noteBackingContentDigestsByItemID[item.id] ?? item.contentDigest else { return text }
        return Self.textDigest(text) == baseline ? nil : text
    }
    func select(itemID: String?) {
        WeiBeiPerf.measure("workspace.select") {
            guard let itemID, item(withID: itemID)?.isNotebookNote == true else { return selectMeasured(itemID: itemID, opensNotebook: nil) }
            requestNoteSelectionTransition(to: itemID) { [weak self] in self?.selectMeasured(itemID: itemID, opensNotebook: nil) }
        }
    }

    var noteSelectionStatusMessage: String? {
        if pendingNoteSelection != nil, pendingSelectionSelfHealAttempts < Self.selfHealAttemptLimit, noteSelectionTransitionState != .idle { return ui("正在保存当前笔记…", "Saving the current note…") }
        return switch noteSelectionTransitionState {
        case .idle: nil
        case .saving: ui("正在保存当前笔记…", "Saving the current note…")
        case .failed(.snapshotTimedOut): ui("当前正文仍在当前页面，尚未确认保存。请重试后再切换。", "The current text remains on this page, but its save is not confirmed. Retry before switching.")
        case .failed(.bridgeUnavailable): ui("最近的持久恢复点仍在，但最后一段编辑无法确认。请重试编辑器连接后再切换。", "The latest durable recovery point remains, but the final edits could not be confirmed. Retry the editor connection before switching.")
        case .failed(.documentChanged): ui("保存过程中当前笔记发生了变化，魏碑没有切换。请重试。", "The current note changed while saving, so WeiBei did not switch. Please retry.")
        case .persistenceFailed: ui("魏碑没有切换笔记。内容仍保留在魏碑里，但还没写入磁盘；请先不要退出，然后重试。", "The current note was not safely saved, so WeiBei did not switch. Please retry.")
        }
    }
    var noteEditorCommandFailureMessage: String? {
        guard let rejected = firstRetryableContentCommand, rejectedCommandSelfHealAttempts >= Self.selfHealAttemptLimit else { return nil }
        return rejected.documentID != activeNoteEditorDocumentID
            ? ui("未应用的内容已保留。返回原笔记后可重试。", "The unapplied content is preserved. Return to its original note to retry.")
            : ui("编辑器未完成这次操作；涉及的内容已保留。请重试。", "The editor did not complete this operation. Its content is preserved; please retry.")
    }
    var canRetryRejectedNoteEditorCommand: Bool { firstRetryableContentCommand?.documentID == activeNoteEditorDocumentID && noteEditorCommand == nil }
    func noteEditorContentCommandPending(_ command: NoteEditorCommand, documentID: String) {
        guard var tracked = trackedContentCommand(id: command.id), tracked.documentID == documentID else { return }
        tracked.isCoordinatorOwned = true
        upsertTrackedContentCommand(tracked)
        if pendingNoteSelection != nil, noteEditingSession.documentID == documentID { markNoteSelectionSaving() }
    }
    func noteEditorContentCommandApplied(_ command: NoteEditorCommand, documentID: String) {
        guard trackedContentCommand(id: command.id)?.documentID == documentID else { return }
        unresolvedContentCommands.removeAll { $0.command.id == command.id }
        if unresolvedContentCommands.isEmpty {
            rejectedCommandSelfHealAttempts = 0
            rejectedCommandSelfHealTask?.cancel()
        }
        guard pendingNoteSelection != nil, noteEditingSession.documentID == documentID else { return }
        if hasUnresolvedContentCommand(for: documentID) { noteSelectionTransitionState = .saving } else { requestPendingNoteSelectionSnapshot() }
    }
    func noteEditorCommandRejected(_ command: NoteEditorCommand, documentID: String) {
        guard command.kind.isContentCommand else { return }
        var tracked = trackedContentCommand(id: command.id) ?? TrackedNoteEditorCommand(documentID: documentID, command: command)
        tracked.isCoordinatorOwned = false
        upsertTrackedContentCommand(tracked)
        scheduleRejectedCommandSelfHeal()
    }
    func retryRejectedNoteEditorCommand() {
        guard noteEditorCommand == nil, let index = unresolvedContentCommands.firstIndex(where: { !$0.isCoordinatorOwned && $0.documentID == activeNoteEditorDocumentID }) else { return }
        noteEditorCommand = unresolvedContentCommands.remove(at: index).command
        if pendingNoteSelection != nil { markNoteSelectionSaving() }
    }
    var canRetryPendingNoteSelection: Bool { pendingNoteSelection != nil && noteSelectionTransitionState != .idle && noteSelectionTransitionState != .saving }
    func retryPendingNoteSelection() { if pendingNoteSelection != nil { requestPendingNoteSelectionSnapshot() } }
    func requestNoteSelectionTransition(to documentID: String?, apply: @escaping () -> Void) {
        let sourceDocumentID = noteEditingSession.documentID
        guard sourceDocumentID != documentID, noteEditingSession.dirty || hasUnresolvedContentCommand(for: sourceDocumentID) else {
            clearPendingNoteSelection(resetSelfHeal: false)
            return apply()
        }
        pendingNoteSelectionRiskTask?.cancel()
        (pendingNoteSelectionRiskTask, pendingNoteSelection) = (nil, PendingNoteSelection(apply: apply))
        if hasUnresolvedContentCommand(for: sourceDocumentID) { return markNoteSelectionSaving() }
        if noteSelectionTransitionState != .saving { requestPendingNoteSelectionSnapshot() }
    }
    private func trackedContentCommand(id: UUID) -> TrackedNoteEditorCommand? { unresolvedContentCommands.first { $0.command.id == id } }
    private var firstRetryableContentCommand: TrackedNoteEditorCommand? { unresolvedContentCommands.first { !$0.isCoordinatorOwned } }
    private func hasUnresolvedContentCommand(for documentID: String) -> Bool { unresolvedContentCommands.contains { $0.documentID == documentID } }
    private func upsertTrackedContentCommand(_ tracked: TrackedNoteEditorCommand) {
        if let index = unresolvedContentCommands.firstIndex(where: { $0.command.id == tracked.command.id }) { unresolvedContentCommands[index] = tracked }
        else { unresolvedContentCommands.append(tracked) }
    }
    private func markNoteSelectionSaving() {
        noteSelectionTransitionState = .saving
        noteSelectionWatchdogTask?.cancel()
        let delay = UInt64(max(noteSelectionWatchdogSeconds, 0.05) * 1_000_000_000)
        noteSelectionWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, pendingNoteSelection != nil, noteSelectionTransitionState == .saving else { return }
            failPendingNoteSelection(state: .failed(.snapshotTimedOut), log: "note selection snapshot failed: snapshotTimedOut")
        }
    }
    private func clearPendingNoteSelection(resetSelfHeal: Bool, cancelSelfHealTask: Bool = false) {
        pendingNoteSelectionRiskTask?.cancel()
        (pendingNoteSelection, pendingNoteSelectionRiskTask, noteSelectionTransitionState) = (nil, nil, .idle)
        if resetSelfHeal || cancelSelfHealTask {
            if resetSelfHeal { pendingSelectionSelfHealAttempts = 0 }
            pendingSelectionSelfHealTask?.cancel()
            disarmNoteSelectionWatchdog()
        }
    }
    private func requestPendingNoteSelectionSnapshot() {
        guard pendingNoteSelection != nil else { return }
        markNoteSelectionSaving()
        let sourceDocumentID = noteEditingSession.documentID
        _ = noteEditingSession.requestSnapshot { [weak self] result in
            guard let self else { return }
            guard case .success(let snapshot) = result else { return self.finishPendingNoteSelectionSnapshot(result, sourceDocumentID: sourceDocumentID) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.waitForNoteEditorSnapshotPersistence(documentID: snapshot.documentID)
                guard self.noteEditingSession.documentID == snapshot.documentID, self.noteEditingSession.documentGeneration == snapshot.documentGeneration else { return }
                self.finishPendingNoteSelectionSnapshot(result, sourceDocumentID: sourceDocumentID)
            }
        }
    }
    private func disarmNoteSelectionWatchdog() {
        noteSelectionWatchdogTask?.cancel()
        noteSelectionWatchdogTask = nil
    }
    private func scheduleSelfHeal(task: inout Task<Void, Never>?, attempts: inout Int, when active: Bool, action: @escaping @MainActor (WorkspaceStore) -> Void) {
        task?.cancel()
        guard attempts < Self.selfHealAttemptLimit, active else { return }
        attempts += 1
        let delay = UInt64(max(noteSelectionSelfHealDelaySeconds, 0.02) * 1_000_000_000)
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }
    private func scheduleRejectedCommandSelfHeal() {
        scheduleSelfHeal(task: &rejectedCommandSelfHealTask, attempts: &rejectedCommandSelfHealAttempts, when: firstRetryableContentCommand != nil) {
            $0.retryRejectedNoteEditorCommand()
            if $0.firstRetryableContentCommand != nil { $0.scheduleRejectedCommandSelfHeal() }
        }
    }
    private func snapshotMatchesAccepted(_ snapshot: NoteEditorSnapshotReadyEvent, digest: String) -> Bool { latestNoteEditorSnapshot.map { $0.documentID == snapshot.documentID && $0.revision == snapshot.revision && $0.digest == digest } ?? false }
    private func hasActivePendingNoteSelection() -> Bool {
        if pendingNoteSelection != nil { return true }
        noteSelectionTransitionState = .idle
        disarmNoteSelectionWatchdog()
        return false
    }
    private func finishPendingNoteSelectionSnapshot(_ result: Result<NoteEditorSnapshotReadyEvent, NoteEditingSessionError>, sourceDocumentID: String) {
        guard hasActivePendingNoteSelection() else { return }
        switch result {
        case .failure(let error): failPendingNoteSelection(state: .failed(error), log: "note selection snapshot failed: \(String(describing: error))")
        case .success(let snapshot):
            guard snapshot.documentID == sourceDocumentID, noteEditingSession.documentID == sourceDocumentID else { return failPendingNoteSelection(state: .failed(.documentChanged), log: "note selection snapshot failed: documentChanged") }
            if hasUnresolvedContentCommand(for: sourceDocumentID) { return markNoteSelectionSaving() }
            if snapshot.revision < noteEditingSession.currentRevision { return requestPendingNoteSelectionSnapshot() }
            let digest = Self.textDigest(snapshot.markdown)
            guard snapshotMatchesAccepted(snapshot, digest: digest) else { return failPendingNoteSelection(state: .failed(.documentChanged), log: "note selection snapshot failed: documentChanged") }
            if noteEditorSnapshotIsDurable(snapshot, digest: digest) { return applyPendingNoteSelection() }
            guard item(withID: snapshot.documentID)?.editsBackingMarkdownFile == false else { return failPendingNoteSelection(state: .persistenceFailed, log: "note selection stopped because the accepted snapshot was not durably persisted") }
            Task { @MainActor [weak self] in await self?.persistPendingNoteSelectionSnapshot(snapshot, digest: digest) }
        }
    }
    private func persistPendingNoteSelectionSnapshot(_ snapshot: NoteEditorSnapshotReadyEvent, digest: String) async {
        let persisted = await persistWorkspaceNow()
        guard hasActivePendingNoteSelection() else { return }
        guard noteEditingSession.documentID == snapshot.documentID else { return failPendingNoteSelection(state: .failed(.documentChanged), log: "note selection snapshot failed: documentChanged") }
        if hasUnresolvedContentCommand(for: snapshot.documentID) { return markNoteSelectionSaving() }
        guard noteEditingSession.currentRevision == snapshot.revision, snapshotMatchesAccepted(snapshot, digest: digest) else { return requestPendingNoteSelectionSnapshot() }
        guard persisted, noteEditorSnapshotIsDurable(snapshot, digest: digest) else { return failPendingNoteSelection(state: .persistenceFailed, log: "note selection stopped because the accepted snapshot was not durably persisted") }
        applyPendingNoteSelection()
    }
    private func noteEditorSnapshotIsDurable(_ snapshot: NoteEditorSnapshotReadyEvent, digest: String) -> Bool {
        guard noteEditingSession.documentID == snapshot.documentID, noteEditingSession.currentRevision == snapshot.revision,
              !noteEditingSession.dirty, let accepted = latestNoteEditorSnapshot else { return false }
        return accepted.documentID == snapshot.documentID && accepted.revision == snapshot.revision && accepted.digest == digest && accepted.baseDigest == digest
    }
    private func applyPendingNoteSelection() {
        let apply = pendingNoteSelection?.apply
        clearPendingNoteSelection(resetSelfHeal: true)
        apply?()
    }

    private func failPendingNoteSelection(state: NoteSelectionTransitionState, log: String) {
        WeiBeiLog.noteRepair.error("\(log, privacy: .private)")
        disarmNoteSelectionWatchdog()
        noteSelectionTransitionState = state
        if let selection = pendingNoteSelection, pendingNoteSelectionRiskTask == nil {
            let (documentID, generation, choices) = (noteEditingSession.documentID, noteEditingSession.documentGeneration, userOperationRisks)
            let (title, actionLabel) = (ui("仍然切换笔记？", "Switch notes anyway?"), ui("切换笔记", "Switch Notes"))
            let message = ui("最新编辑尚未确认保存。仍然切换会保留魏碑已收到的草稿，但编辑器中尚未收到的最后一段修改可能丢失。也可以先留在这里重试保存。", "The latest edits are not confirmed saved. Switching keeps drafts WeiBei has received, but the final edits still in the editor may be lost. You can also stay here and retry saving.")
            pendingNoteSelectionRiskTask = Task { @MainActor [weak self] in
                let proceed = await choices.confirm(title: title, actionLabel: actionLabel, message: message)
                guard let self, pendingNoteSelection?.id == selection.id,
                      noteEditingSession.documentID == documentID, noteEditingSession.documentGeneration == generation else { return }
                if proceed {
                    if !documentID.isEmpty, !documentID.hasPrefix("draft:") { setNoteDraft(noteText, for: documentID) }
                    WeiBeiLog.noteRepair.info("code=note_switch_risk_accepted document=\(documentID, privacy: .private)")
                    applyPendingNoteSelection()
                } else if !Task.isCancelled { clearPendingNoteSelection(resetSelfHeal: false, cancelSelfHealTask: true) }
            }
        }
        scheduleSelfHeal(task: &pendingSelectionSelfHealTask, attempts: &pendingSelectionSelfHealAttempts, when: pendingNoteSelection != nil) { $0.retryPendingNoteSelection() }
    }

    private func cancelBlankNoteDraft() {
        blankNoteMaterializationTask?.cancel()
        (blankNoteMaterializationTask, blankNoteDraftMaterialID) = (nil, nil)
    }

    func selectMeasured(itemID: String?, opensNotebook: Bool?) {
        invalidateAgentContext()
        persistCurrentNote()
        notebookCreationDraft = nil
        if let itemID {
            let containing = courseMembershipIndex.courseIDs(for: itemID)
            if !containing.isEmpty, activeCourseID.map(containing.contains) != true { activeCourseID = containing.first }
        }
        if opensNotebook != false, let itemID, let item = item(withID: itemID), item.isNotebookNote {
            cancelBlankNoteDraft()
            (activeNotebookItemID, noteText) = (item.id, noteText(for: item))
            refreshActiveNoteFromBackingFile()
            if !isRestoringCourseResumePoint { syncActiveStudySession() }
            focus(.notes)
            if let activeCourseID, courseMembershipIndex.courseIDs(for: item.id).contains(activeCourseID) { _ = captureCourseResumePoint(courseID: activeCourseID, noteItemID: item.id) }
            return save()
        }
        let itemChanged = selectedItemID != itemID
        if itemChanged && selectedItemID != nil { recordNavigationPoint() }
        selectedItemID = itemID
        if let blankMaterialID = blankNoteDraftMaterialID, blankMaterialID != itemID { cancelBlankNoteDraft() }
        if itemChanged {
            clearUnpinnedFloatingSelection(keepContext: false)
            (selectionAttachments, lastSelectionAttachmentDate, readerSourceHighlight, readerSourceHighlightPageIndex, readerPageIndex, readerLocationID) = ([], nil, "", nil, 0, nil)
            requestReaderPDFPage(nil)
            (readerTargetLocationID, readerTargetLocationTitle, readerLocationTitle) = (nil, nil, selectedMaterialItem.map(displayTitle))
            restoreCurrentStudyLocation()
        } else if let item = selectedMaterialItem, courseMembershipIndex.courseIDs(for: item.id).count > 1 {
            commitCurrentReaderLocation()
            restoreCurrentStudyLocation()
        } else if readerLocationTitle == nil { readerLocationTitle = selectedMaterialItem.map(displayTitle) }
        clearReaderSearchIfNeeded()
        noteText = noteText(for: activeNoteItem)
        if !isRestoringCourseResumePoint { syncActiveStudySession() }
        recordCurrentStudyLocation(incrementVisit: itemChanged)
        save()
    }

    private func applyNoteSourceRelationUpdate(touching itemIDs: Set<String>, _ mutate: (inout NoteSourceRelations) -> Void) {
        var relations = NoteSourceRelations(links: noteSourceLinks)
        mutate(&relations)
        guard relations.links != noteSourceLinks else { return }
        invalidateAgentContext()
        noteSourceLinks = relations.links
        for itemID in itemIDs {
            dirtyPortableCourseIDs.formUnion(courseMembershipIndex.courseIDs(for: itemID))
            if let owner = item(withID: itemID)?.storage.ownerCourseID { dirtyPortableCourseIDs.insert(owner) }
        }
        save()
    }
    func setLinkedSourceIDs(_ sourceItemIDs: Set<String>, for noteItemID: String) {
        guard item(withID: noteItemID)?.isNotebookNote == true else { return }
        let validSourceIDs = Set(courseMaterials.map(\.id))
        applyNoteSourceRelationUpdate(touching: sourceItemIDs.union([noteItemID])) { $0.replaceSources(for: noteItemID, sourceItemIDs: sourceItemIDs.intersection(validSourceIDs).subtracting([noteItemID])) }
    }
    func setLinkedCourseSourceIDs(_ sourceItemIDs: Set<String>, for noteItemID: String) {
        let courseSourceIDs = Set(courseMaterials.map(\.id))
        setLinkedSourceIDs(Set(linkedSourceIDs(for: noteItemID)).subtracting(courseSourceIDs).union(sourceItemIDs.intersection(courseSourceIDs)), for: noteItemID)
    }
    func setLinkedNoteIDs(_ noteItemIDs: Set<String>, for sourceItemID: String) {
        guard item(withID: sourceItemID)?.isCourseMaterial == true else { return }
        let validNoteIDs = Set(courseNotebookItems.map(\.id))
        applyNoteSourceRelationUpdate(touching: noteItemIDs.union([sourceItemID])) { $0.replaceNotes(for: sourceItemID, noteItemIDs: noteItemIDs.intersection(validNoteIDs).subtracting([sourceItemID])) }
    }

    func showCourseMemory(_ location: CourseMemoryLocation) {
        guard course(withID: location.courseID) != nil else {
            showTransientNoteStatus(ui("原来的课程已不可用。", "The original course is unavailable."))
            return
        }
        memoryReturnLocation = nil
        presentCourseWorkspace(.memory, courseID: location.courseID)
        courseMemoryLocation = location
    }

    func presentCourseWorkspace(_ destination: CourseWorkspaceDestination = .hub, selecting itemID: String? = nil, courseID: UUID? = nil) {
        courseMemoryLocation = nil
        if destination == .hub {
            if let span = courseHomePerformanceNavigationSpan { WeiBeiPerf.end(span, extra: "outcome=superseded") }
            courseHomePerformanceNavigationSpan = WeiBeiPerf.begin("navigation.course_home_to_next_main_queue_proxy")
        }
        persistCurrentNote()
        selectCourseWorkspaceCourse(courseID ?? courseWorkspaceCourseID ?? activeCourseID ?? courses.first?.id)
        (courseWorkspaceReturnFocus, courseWorkspaceDestination, courseWorkspaceTargetItemID, courseWorkspacePresented) = (focusedPane, destination, itemID, true)
    }
    func finishCourseHomePerformanceNavigation() {
        guard let span = courseHomePerformanceNavigationSpan else { return }
        courseHomePerformanceNavigationSpan = nil
        WeiBeiPerf.end(span, extra: "outcome=completed endpoint=next_main_queue_proxy")
    }
    func openCourseSpace(_ courseID: UUID) {
        guard course(withID: courseID) != nil else { return }
        showLibrary = false
        presentCourseWorkspace(.hub, courseID: courseID)
    }

    func importCourseFilesFromURLs(_ urls: [URL], asNotes: Bool = false, courseID requestedCourseID: UUID? = nil, completion: @escaping ([StudyItem]) -> Void = { _ in }) {
        guard let courseID = requestedCourseID ?? courseWorkspaceCourseID ?? activeCourseID, course(withID: courseID) != nil else { return completion([]) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let expanded = CourseProjectFileWorker.expandedSupportedFiles(from: urls, markdownOnly: asNotes)
            let role: CourseOwnedFileRole = asNotes ? .note : .material, confirmed: Bool
            if expanded.isEmpty { confirmed = false }
            else if !asNotes, expanded.allSatisfy({ StudyItemKind.detect(from: $0) == .html }) { confirmed = true }
            else if let root = courseRootURL(for: courseID) {
                let mappings = expanded.prefix(12).map { "\($0.path)\n→ \(root.appendingPathComponent(role.directoryName).appendingPathComponent($0.lastPathComponent).path)" }
                let remaining = max(0, expanded.count - mappings.count)
                let extra = remaining > 0 ? ui("\n\n另有 \(remaining) 个文件。", "\n\nPlus \(remaining) more file(s).") : ""
                confirmed = await WorkspaceFileDialog.choose(title: ui("确认移入课程", "Confirm moving into course"), message: mappings.joined(separator: "\n\n") + extra, buttons: [ui("取消", "Cancel"), ui("移入课程", "Move into Course")]).index == 1
            } else { confirmed = false }
            guard confirmed else { return completion([]) }
            var imported: [StudyItem] = []
            for (offset, sourceURL) in expanded.enumerated() {
                guard let resolution = await courseImportConflictResolution(sourceURL: sourceURL, courseID: courseID, role: role) else { continue }
                courseFileOperationProgress = CourseFileOperationProgress(completed: offset, total: expanded.count, currentFileName: sourceURL.lastPathComponent)
                do { imported.append(try await importFileIntoCourse(sourceURL, courseID: courseID, role: role, conflictResolution: resolution).item) } catch {
                    recordCourseLibraryUIFailure(error, operation: "import_file_into_course", path: sourceURL)
                    showImportantOperationError(ui("“\(sourceURL.lastPathComponent)”还没记到这门课里；原文件没有被移动或覆盖，但课程文件夹里可能已有写入的副本。请检查课程文件夹后再试。", "“\(sourceURL.lastPathComponent)” was not fully registered in the course. The original file was not moved or overwritten, but a written copy may remain in the course folder. Check the course folder before trying again."))
                }
            }
            courseFileOperationProgress = nil
            completion(imported)
        }
    }

    func courseImportConflictResolution(sourceURL: URL, courseID: UUID, role: CourseOwnedFileRole, allowsReplace: Bool = true, additionalProtectedTarget: URL? = nil) async -> CourseFileConflictResolution? {
        guard let root = courseRootURL(for: courseID) else { return nil }
        let target = root.appendingPathComponent(role.directoryName, isDirectory: true).appendingPathComponent(sourceURL.lastPathComponent)
        let (targetExists, protectedExists) = (FileManager.default.fileExists(atPath: target.path), additionalProtectedTarget.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        guard targetExists || protectedExists else { return .cancel }
        let targets = [targetExists ? target : nil, protectedExists ? additionalProtectedTarget : nil].compactMap { $0 }
        let suggestedName = CourseKeepBothNaming.suggestedFileName(originalName: sourceURL.lastPathComponent, conflictingTargets: targets)
        let targetItem = courseItemMemberships.first { $0.courseID == courseID && $0.courseRelativePath == "\(role.directoryName)/\(sourceURL.lastPathComponent)" }.flatMap { item(withID: $0.itemID) }
        var buttons = [ui("取消", "Cancel"), ui("保留两份", "Keep Both")]
        if allowsReplace, !protectedExists, !isCommonItem(targetItem) { buttons.append(ui("替换", "Replace")) }
        let choice = await WorkspaceFileDialog.choose(title: ui("课程中已有同名文件", "A file with this name already exists"), message: "\(ui("来源", "Source"))：\(sourceURL.path)\n\(ui("冲突目标", "Conflicting target"))：\(targets.map(\.path).joined(separator: "\n"))", buttons: buttons, proposedName: suggestedName)
        switch choice.index {
        case 1:
            let preferred = choice.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .keepBoth(preferredFileName: preferred.isEmpty ? suggestedName : preferred)
        case 2: return .replace
        default: return nil
        }
    }

    func dismissCourseWorkspace() { dismissCourseWorkspace(restoringFocus: true) }
    func courseMaterialIsAvailable(_ itemID: String) -> Bool { item(withID: itemID).map { $0.isCourseMaterial && $0.urlPath != nil } ?? false }
    func itemIsAvailableInCourseContext(itemID: String, courseID: UUID) -> Bool { courseMembershipIndex.courseIDs(for: itemID).contains(courseID) || isCommonItem(item(withID: itemID)) }

    @discardableResult func openCourseMaterial(_ itemID: String, in requestedCourseID: UUID? = nil, keepLibraryOpen: Bool = false) -> Bool {
        if let requestedCourseID, !itemIsAvailableInCourseContext(itemID: itemID, courseID: requestedCourseID) { return false }
        guard let itemIndex = itemIndex(withID: itemID), importedItems[itemIndex].isCourseMaterial else { return false }
        let resolution = resolveTrackedImportedFile(at: itemIndex)
        let current = item(withID: itemID)
        if resolution.changed {
            save()
            if let current {
                courseDocumentSearchIndex.schedule([current])
                invalidateAgentContext()
            }
        }
        guard current != nil, let resolvedURL = resolution.url, FileManager.default.isReadableFile(atPath: resolvedURL.path) else { return false }
        if let requestedCourseID { activeCourseID = requestedCourseID }
        dismissCourseWorkspace(restoringFocus: false)
        if !keepLibraryOpen { showLibrary = false }
        selectMeasured(itemID: itemID, opensNotebook: false)
        revealDocumentPane(.reader, clearSelection: false)
        if let activeCourseID, let location = studyLocation(for: itemID, in: activeCourseID) { _ = captureCourseResumePoint(courseID: activeCourseID, materialLocation: location) }
        save()
        return true
    }

    func revealMaterialFileInFinder(_ url: URL) {
#if targetEnvironment(macCatalyst)
        CatalystDesktopWindow.shared.reveal(url)
#else
        NSWorkspace.shared.activateFileViewerSelecting([url])
#endif
    }

    func revealCourseFolder(containing itemID: String, in requestedCourseID: UUID? = nil) {
        guard let membership = courseItemMemberships.first(where: {
            $0.itemID == itemID && ($0.courseID == requestedCourseID || (requestedCourseID == nil && ($0.courseID == activeCourseID || activeCourseID == nil)))
        }), let root = courseRootURL(for: membership.courseID) else { return }
        let folder: URL
        if let relativePath = membership.courseRelativePath {
            guard let entryURL = Self.backgroundRawRelativeURL(relativePath, inside: root) else { return }
            folder = entryURL.deletingLastPathComponent()
        } else { folder = root }
        guard CourseProjectPathPolicy.contains(root, folder, includingRoot: true), FileManager.default.fileExists(atPath: folder.path) else { return }
        revealMaterialFileInFinder(folder)
    }

    func continueCourseSession(_ sessionID: UUID, expectedCourseID: UUID?, expectedScopeNeedsReview: Bool) {
        guard studySession(withID: sessionID)?.hasChatHistory == true,
              activateStudySession(sessionID, expectedCourseID: expectedCourseID, expectedScopeNeedsReview: expectedScopeNeedsReview) else { return }
        if let expectedCourseID { activeCourseID = expectedCourseID }
        setDocumentPaneSet([.reader, .agent, .notes])
        focus(.agent)
        dismissCourseWorkspace(restoringFocus: false)
        showLibrary = false
        if let expectedCourseID { _ = captureCourseResumePoint(courseID: expectedCourseID, chatID: sessionID) }
        save()
    }

    @discardableResult func resumeCourseConversation(_ courseID: UUID) -> Bool {
        guard let chatID = courseResumePoint(for: courseID)?.chatID, let session = studySession(withID: chatID),
              session.hasChatHistory, session.relatedCourseIDs.contains(courseID) else { return false }
        continueCourseSession(session.id, expectedCourseID: courseID, expectedScopeNeedsReview: false)
        return activeStudySessionID == session.id && !courseWorkspacePresented
    }

    @discardableResult func resumeCourseReading(_ courseID: UUID) -> Bool {
        guard let point = courseResumePoint(for: courseID), let location = point.materialLocation else { return false }
        isRestoringCourseResumePoint = true
        defer { isRestoringCourseResumePoint = false }
        guard openCourseMaterial(location.itemID, in: courseID) else { return false }
        (readerPageIndex, readerLocationID, readerLocationTitle) = (max(location.pageIndex ?? 0, 0), location.locationID, location.locationTitle ?? location.itemTitle)
        if let material = selectedMaterialItem {
            requestReaderLocation(for: material, pageIndex: location.pageIndex, sectionLocationID: location.locationID, sectionOrdinal: nil, sectionTitle: location.locationTitle)
        }
        var panes = Set(visibleDocumentPaneOrder).union([.reader])
        if let noteItemID = point.noteItemID, item(withID: noteItemID)?.isNotebookNote == true {
            select(itemID: noteItemID)
            if activeNoteItemID == noteItemID { panes.insert(.notes) }
        }
        setDocumentPaneSet(panes)
        focus(.reader)
        dismissCourseWorkspace(restoringFocus: false)
        showLibrary = false
        save()
        return true
    }

    func dismissCourseWorkspace(restoringFocus: Bool) {
        guard courseWorkspacePresented else { return }
        let returnFocus = courseWorkspaceReturnFocus
        (courseWorkspacePresented, courseWorkspaceTargetItemID, courseWorkspaceCourseID, courseWorkspaceReturnFocus) = (false, nil, nil, nil)
        guard restoringFocus, let returnFocus else { return }
        focusedPane = returnFocus
        focusRequest += 1
    }

    func selectAdjacentItem(step: Int) {
        guard let nextID = LibraryNavigator.adjacentID(in: navigableItems.map(\.id), selectedID: selectedItemID, step: step) else { return }
        select(itemID: nextID)
        focus(.reader)
    }

    func updateNote(_ value: String) {
        guard noteText != value else { return }
        if activeNoteItem == nil, let materialID = blankNoteDraftMaterialID {
            invalidateAgentContext()
            (noteText, pendingBlankNoteText) = (value, value)
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, blankNoteMaterializationTask == nil else { return }
            blankNoteMaterializationTask = Task { @MainActor [weak self] in await self?.materializeBlankNoteDraft(materialID: materialID) }
            return
        }
        if let itemID = activeNoteItem?.id, itemIsInRemovingCourse(itemID) { return }
        invalidateAgentContext()
        noteText = value
        guard let item = activeNoteItem else { return }
        if let materialID = selectedMaterialItem?.id, materialNotePairings[materialID] == item.id, noteMaterialPairings[item.id] == materialID,
           !noteSourceLinks.contains(where: { $0.noteItemID == item.id && $0.sourceItemID == materialID }) {
            addNoteSourceLink(noteItemID: item.id, sourceItemID: materialID)
        }
        if !item.editsBackingMarkdownFile { setNoteDraft(value, for: item.id) }
        scheduleNotePersistence(value, for: item)
    }

    private func materializeBlankNoteDraft(materialID: String) async {
        defer { blankNoteMaterializationTask = nil }
        let markdown = noteText
        guard blankNoteDraftMaterialID == materialID, let material = item(withID: materialID), !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let (title, courseIDs) = (suggestedNotebookTitle(for: material), courseMembershipIndex.courseIDs(for: materialID))
        let courseID = courseIDs.count == 1 ? courseIDs.first : nil
        let root = courseID.flatMap { courseRootURL(for: $0) }
        let noteID: String?
        var saved = markdown
        if let courseID, let root {
            do {
                let folder = try await courseProjectFileWorker.ensureRealDirectory(root.appendingPathComponent(CourseOwnedFileRole.note.directoryName), inside: root)
                saved = try await courseProjectFileWorker.relocatingImages(in: markdown, from: nil, to: folder, workspace: workspaceDirectory)
            } catch {
                showImportantOperationError(ui("附图无法安全复制，已保留当前草稿。请检查图片后再保存。", "Could not copy the images safely. Your draft was kept. Check the images and save again."))
                return
            }
            noteID = await createCourseNotebookNote(courseID: courseID, title: title, markdown: saved)
        } else {
            noteID = createNotebookNote(sourceItem: material, title: title, initialMarkdown: markdown)?.id
        }
        guard let noteID else { return }
        var latest = pendingBlankNoteText
        (blankNoteDraftMaterialID, pendingBlankNoteText) = (nil, "")
        rememberMaterialNotePair(materialID: materialID, noteID: noteID)
        addNoteSourceLink(noteItemID: noteID, sourceItemID: materialID)
        guard latest != markdown else { return }
        if let root {
            do {
                let directory = root.appendingPathComponent(CourseOwnedFileRole.note.directoryName)
                latest = try await courseProjectFileWorker.relocatingImages(in: latest, from: nil, to: directory, workspace: workspaceDirectory)
            } catch {
                showImportantOperationError(ui("最新输入的附图未能复制，已保留正文和原始图片引用。", "Could not copy a newly added image. Your text and original references were kept."))
            }
        }
        if activeNoteItemID != noteID || noteText == saved { updateNote(latest, for: noteID) }
    }

    func waitForBlankNoteMaterialization() async -> Bool {
        await blankNoteMaterializationTask?.value
        return blankNoteDraftMaterialID == nil || noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func updateNote(_ value: String, for itemID: String?) {
        guard let itemID, itemID != activeNoteItemID else { return updateNote(value) }
        guard !itemIsInRemovingCourse(itemID), let item = item(withID: itemID) else { return }
        if !item.editsBackingMarkdownFile { setNoteDraft(value, for: item.id) }
        scheduleNotePersistence(value, for: item)
    }
    func createBlankNotebookNote() { createBlankNotebookNote(in: courseWorkspaceCourseID) }
    func promptCreateBlankNotebookNote() { createBlankNotebookNote() }
    func cancelNotebookNoteCreation() { notebookCreationDraft = nil }

    func waitForCourseFileOperation<T>(_ operation: @escaping @MainActor () async throws -> T) throws -> T {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await operation()) }
            catch is CancellationError { result = .failure(NSError(domain: "WeiBei.WorkspaceStore", code: NSUserCancelledError, userInfo: [NSLocalizedDescriptionKey: "course file operation cancelled"])) }
            catch { result = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(WeiBeiSafetyTestMode.isEnabled ? 45 : 60)
        while result == nil {
            if Date() > deadline {
                showImportantOperationError(ui("文件操作超过 60 秒未完成，已停止等待；请重试该操作。", "A file operation did not finish within 60 seconds; please retry."))
                throw NSError(domain: "WeiBei.WorkspaceStore", code: NSUserCancelledError, userInfo: [NSLocalizedDescriptionKey: "course file operation timed out"])
            }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        return try result!.get()
    }
    func createBlankNotebookNote(in courseID: UUID?) {
        if let courseID { Task { @MainActor in _ = await createCourseNotebookNote(courseID: courseID, title: suggestedNotebookTitle(), markdown: defaultNotebookNote(), conflictResolution: .keepBoth(preferredFileName: nil)) } }
        else { createNotebookNote() }
    }
    func promptCreateNotebookNoteFromCurrentMaterial() {
        guard let selectedMaterialItem else { return promptCreateBlankNotebookNote() }
        notebookCreationDraft = NotebookCreationDraft(kind: .currentMaterial, sourceItemID: selectedMaterialItem.id, title: suggestedNotebookTitle(for: selectedMaterialItem))
        focus(.notes)
    }
    func confirmNotebookNoteCreation() {
        guard let draft = notebookCreationDraft else { return }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return showTransientNoteStatus(ui("笔记名不能为空。", "Note name cannot be empty.")) }
        notebookCreationDraft = nil
        let source = draft.kind == .currentMaterial ? draft.sourceItemID.flatMap(item(withID:)).flatMap { $0.isCourseMaterial ? $0 : nil } : nil
        createNotebookNote(sourceItem: source, title: title, courseID: source == nil ? courseWorkspaceCourseID : nil, keepsUserChosenFileName: true)
    }

    func focus(_ pane: PaneFocus) {
        if pane == .library {
            if !showLibrary {
                recordNavigationPoint()
                clearUnpinnedFloatingSelection()
            }
            showLibrary = true
        } else {
            let role: WorkspacePaneRole = pane == .reader ? .reader : (pane == .notes ? .notes : .agent)
            if !isPaneVisible(role) { return revealDocumentPane(role) }
        }
        if !(keepFloatingSelectionForAnswer && isFloatingChatRunning), showAgent, agentSurface == .selectionFloat { (agentSurface, selectionAnchor, keepFloatingSelectionForAnswer) = (.hidden, nil, false) }
        focusedPane = pane
        focusRequest += 1
    }
    func toggleLibrary() {
        let willShow = !showLibrary
        showLibrary = willShow
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                if willShow {
                    self.clearUnpinnedFloatingSelection()
                    self.focusedPane = .library
                } else if self.focusedPane == .library { self.focusedPane = self.paneState.lastContentPane }
                self.focusRequest += 1
            }
        }
    }
    func revealLibrary() {
        if !showLibrary { clearUnpinnedFloatingSelection() }
        showLibrary = true
        focus(.library)
    }
    func toggleReader() { toggleDocumentPane(.reader) }
    func toggleNotes() { toggleDocumentPane(.notes) }
    func toggleAgent() {
        if !isPaneVisible(.agent), selectionContext != nil {
            recordNavigationPoint()
            revealDocumentPane(.agent, clearSelection: false)
            routeSelectionToConversation()
            return save()
        }
        toggleDocumentPane(.agent)
    }
    func showContextualBrowser(_ kind: ContextualContentKind) {
        if kind == .material {
            materialPickerPresented = selectedMaterialItem != nil
            openDocumentPane(.reader)
        } else {
            notePickerPresented = activeNoteItem != nil || blankNoteDraftMaterialID != nil
            openDocumentPane(.notes)
        }
    }
    func closeContextualBrowser(_ kind: ContextualContentKind) {
        if kind == .material {
            guard materialPickerPresented else { return }
            materialPickerPresented = false
            focus(.reader)
        } else {
            guard notePickerPresented else { return }
            notePickerPresented = false
            focus(.notes)
        }
    }
    private func toggleDocumentPane(_ role: WorkspacePaneRole) {
        recordNavigationPoint()
        clearUnpinnedFloatingSelection()
        setDocumentPane(!isPaneVisible(role), role)
        if isPaneVisible(role) { focus(role.focus) } else if let nextFocus = visibleDocumentPaneOrder.first?.focus { focus(nextFocus) }
        save()
    }
    private func openDocumentPane(_ role: WorkspacePaneRole) {
        if isPaneVisible(role) {
            if focusedPane != role.focus { focus(role.focus) }
            return
        }
        recordNavigationPoint()
        revealDocumentPane(role)
        save()
    }
    private func revealDocumentPane(_ role: WorkspacePaneRole, clearSelection: Bool = true) {
        if clearSelection { clearUnpinnedFloatingSelection() }
        setDocumentPane(true, role)
        focus(role.focus)
    }
    private func resetReaderSearch() {
        if !searchesNotes { showDocumentSearch = false }
        readerSearch = ""
    }
    private func setDocumentPaneSet(_ roles: Set<WorkspacePaneRole>) {
        paneState.setDocumentPanes(reader: roles.contains(.reader), agent: roles.contains(.agent), notes: roles.contains(.notes))
        if !showReader { resetReaderSearch() }
    }
    private func setDocumentPane(_ visible: Bool, _ role: WorkspacePaneRole) {
        switch role {
        case .reader:
            showReader = visible
            if !visible { resetReaderSearch() }
        case .agent: showAgent = visible
        case .notes:
            showNotes = visible
            if !visible && searchesNotes { (showDocumentSearch, noteSearch) = (false, "") }
        }
    }

    func revealDocumentSearch() {
        if searchesNotes { guard canSearchCurrentDocument else { return } } else {
            (readerSourceHighlight, readerSourceHighlightPageIndex) = ("", nil)
            guard hasSelectedMaterial else { return clearReaderSearchIfNeeded() }
            if !showDocumentSearch {
                recordNavigationPoint()
                paneState.resetReaderSearchSession()
            }
        }
        showDocumentSearch = true
        if !searchesNotes { focus(.reader) }
        paneState.searchFocusRequest &+= 1
    }
    func hideDocumentSearch() {
        if showDocumentSearch || !readerSearch.isEmpty { recordNavigationPoint() }
        if !searchesNotes { paneState.endReaderSearchSession() }
        showDocumentSearch = false
        if searchesNotes { noteSearch = "" } else { readerSearch = "" }
        clearUnpinnedFloatingSelection(keepContext: false)
        focus(searchesNotes ? .notes : .reader)
    }
    func updateReaderLocationTitle(_ title: String?) {
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nextTitle = cleaned.isEmpty ? selectedMaterialItem.map(displayTitle) : cleaned
        if readerLocationTitle != nextTitle { readerLocationTitle = nextTitle }
    }
    func updateReaderHTMLLocation(id: String?, title: String?, reason: String) {
        guard let kind = selectedMaterialItem?.kind, Self.supportsReaderSection(kind) else { return }
        let (cleanedID, cleanedTitle) = (id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        let (nextID, nextTitle) = (cleanedID.isEmpty ? nil : String(cleanedID.prefix(500)), cleanedTitle.isEmpty ? selectedMaterialItem.map(displayTitle) : String(cleanedTitle.prefix(300)))
        if reason == "jump" { clearReaderHTMLLocationTarget() }
        guard readerLocationID != nextID || readerLocationTitle != nextTitle else { return }
        let publish = reason != "scroll"
        if !publish { suppressReaderViewportPublish = true }
        (readerLocationID, readerLocationTitle) = (nextID, nextTitle)
        if !publish { suppressReaderViewportPublish = false }
        recordCurrentStudyLocation(incrementVisit: false, schedulesSave: publish)
    }
    private func requestReaderHTMLLocation(id: String?, title: String?) { (readerTargetLocationID, readerTargetLocationTitle, readerTargetLocationRequestID) = (id, title, UUID()) }
    private func clearReaderHTMLLocationTarget() { if readerTargetLocationID != nil || readerTargetLocationTitle != nil { (readerTargetLocationID, readerTargetLocationTitle) = (nil, nil) } }
    func consumeReaderHTMLLocationRequest(_ requestID: UUID) { if readerTargetLocationRequestID == requestID, readerTargetLocationID != nil || readerTargetLocationTitle != nil { clearReaderHTMLLocationTarget() } }
    func failReaderHTMLLocationRequest(_ requestID: UUID, visibleID: String?, visibleTitle: String?) {
        guard readerTargetLocationRequestID == requestID, readerTargetLocationID != nil || readerTargetLocationTitle != nil else { return }
        clearReaderHTMLLocationTarget()
        updateReaderHTMLLocation(id: visibleID, title: visibleTitle, reason: "restore-fallback")
    }
    func cancelReaderHTMLLocationTarget() { clearReaderHTMLLocationTarget() }
    private func requestReaderPDFPage(_ pageIndex: Int?) {
        let targetPageIndex = pageIndex.map { max($0, 0) }
        if targetPageIndex != nil, let item = selectedMaterialItem, item.kind == .pdf, let url = item.url { (readerTargetPageMaterialID, readerTargetPageDocumentURL) = (item.id, url.standardizedFileURL) }
        else { (readerTargetPageMaterialID, readerTargetPageDocumentURL) = (nil, nil) }
        (readerTargetPageRequestID, readerTargetPageIndex) = (UUID(), targetPageIndex)
    }
    private func requestReaderLocation(for item: StudyItem, pageIndex: Int?, sectionLocationID: String?, sectionOrdinal: Int?, sectionTitle: String?) {
        requestReaderPDFPage(item.kind == .pdf ? pageIndex : nil)
        let supportsSection = Self.supportsReaderSection(item.kind)
        let targetID = supportsSection ? (sectionLocationID ?? (item.kind == .html ? sectionOrdinal.map { "html-heading-\(max($0 - 1, 0))" } : nil)) : nil
        requestReaderHTMLLocation(id: targetID, title: supportsSection ? sectionTitle : nil)
    }
    func consumeReaderPDFPageRequest(_ requestID: UUID) { if readerTargetPageRequestID == requestID { (readerTargetPageMaterialID, readerTargetPageDocumentURL, readerTargetPageIndex) = (nil, nil, nil) } }
    func updateReaderPageIndex(_ index: Int) {
        let nextIndex = max(index, 0)
        guard readerPageIndex != nextIndex else { return }
        suppressReaderViewportPublish = true
        readerPageIndex = nextIndex
        (suppressReaderViewportPublish, readerPageIndexNeedsCommit) = (false, true)
    }
    func commitCurrentReaderLocation() {
        guard readerPageIndexNeedsCommit else { return }
        recordCurrentStudyLocation(incrementVisit: false, schedulesSave: false)
        readerPageIndexNeedsCommit = false
    }

    private func recordCurrentStudyLocation(incrementVisit: Bool, schedulesSave: Bool = true) {
        guard isCourseNotRemoving(activeCourseID), let item = selectedMaterialItem else { return }
        let (previous, itemTitle) = (studyLocation(for: item.id, in: activeCourseID), sourceReferenceBaseTitle(for: item))
        let (locationID, pageIndex) = (Self.supportsReaderSection(item.kind) ? readerLocationID : nil, item.kind == .pdf ? readerPageIndex : nil)
        let locationChanged = incrementVisit || previous?.itemTitle != itemTitle || previous?.locationID != locationID || previous?.locationTitle != readerLocationTitle || previous?.pageIndex != pageIndex
        let location = locationChanged
            ? StudyLocation(itemID: item.id, itemTitle: itemTitle, locationID: locationID, locationTitle: readerLocationTitle, pageIndex: pageIndex, lastStudiedAt: Date(), visitCount: max((previous?.visitCount ?? 0) + (incrementVisit ? 1 : 0), 1))
            : previous
        let resumePointChanged = locationChanged && (activeCourseID.flatMap { courseID in
            guard itemIsAvailableInCourseContext(itemID: item.id, courseID: courseID), let location else { return nil }
            return captureCourseResumePoint(courseID: courseID, materialLocation: location)
        } ?? false)
        guard locationChanged || resumePointChanged else { return }
        if let location, locationChanged {
            studyLocationsByItemID[item.id] = location
            if let activeCourseID, itemIsAvailableInCourseContext(itemID: item.id, courseID: activeCourseID) { studyLocationsByCourseID[activeCourseID.uuidString, default: [:]][item.id] = location }
        }
        guard schedulesSave else { return }
        studyProgressSaveTask?.cancel()
        let delay = studyProgressSaveDelay
        studyProgressSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.studyProgressSaveTask = nil
            self?.save()
        }
    }

    func restoreCurrentStudyLocation() {
        guard let item = selectedMaterialItem else { return }
        guard let location = studyLocation(for: item.id, in: activeCourseID) else {
            (readerLocationID, readerLocationTitle, readerPageIndex) = (nil, displayTitle(for: item), 0)
            requestReaderPDFPage(nil)
            return clearReaderHTMLLocationTarget()
        }
        let hasSection = Self.supportsReaderSection(item.kind)
        (readerLocationID, readerLocationTitle) = (hasSection ? location.locationID : nil, location.locationTitle ?? displayTitle(for: item))
        if item.kind == .pdf {
            readerPageIndex = max(location.pageIndex ?? 0, 0)
            requestReaderPDFPage(location.pageIndex)
        } else if hasSection { requestReaderHTMLLocation(id: location.locationID, title: location.locationTitle) }
    }

    func recordReaderPageNavigationPoint() { if selectedMaterialItem?.kind == .pdf { recordNavigationPoint() } }
    var canOpenSelectedSourceReference: Bool { selectionContext?.isNoteSelection == true && !sourceReferenceMatches(selectionContext?.text).isEmpty }
    @discardableResult func openExcerptSource(_ record: SelectionRemarkRecord) -> Bool {
        guard let id = record.itemID, let item = item(withID: id), fileMissingSinceByItemID[id] == nil else {
            return reportMissingCourseDocument(.selection)
        }
        excerptBookPresented = false
        openContextualItem(id, kind: item.isNotebookNote ? .note : .material)
        excerptRevealRequest = ExcerptRevealRequest(recordID: record.id)
        return true
    }
    func openSelectedSourceReference() { if let text = selectionContext?.text { openSourceReference(text) } }

    // Message-local citations have already been resolved by the renderer.
    // An unresolved ID must never participate in fuzzy document-title matching.
    @discardableResult func openSourceReference(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "weibei-source", url.host?.lowercased() == "excerpt" else {
            return reportMissingCourseDocument()
        }
        guard url.pathComponents.count == 2, let id = UUID(uuidString: url.lastPathComponent),
              let record = selectionRemarkRecords.first(where: { $0.id == id }) else {
            return reportMissingCourseDocument(.selection)
        }
        return openExcerptSource(record)
    }

    @discardableResult func openSourceReference(_ rawReference: String, itemID: String? = nil) -> Bool {
        if itemID == nil, let url = URL(string: rawReference), let scheme = url.scheme?.lowercased(),
           scheme == "weibei-source" || scheme == "weibei-source-group" {
            return openSourceReference(url)
        }
        let ref = SourceReferenceTitle.parse(rawReference)
        let matches = itemID.map { id in [item(withID: id)].compactMap { $0 } } ?? sourceReferenceMatches(rawReference)
        guard let item = matches.first, fileMissingSinceByItemID[item.id] == nil || matches.count > 1 else {
            return reportMissingCourseDocument()
        }
        if matches.count > 1 {
            sourceChoices = (rawReference, matches.map(\.id))
            (commandPaletteChatsOnly, commandPaletteQuery, commandPalettePresented) = (false, ref.title, true)
            return false
        }
        select(itemID: item.id)
        if item.isNotebookNote {
            revealDocumentPane(.notes, clearSelection: false)
            return true
        }
        showReader = true
        requestReaderLocation(for: item, pageIndex: ref.pageIndex, sectionLocationID: ref.sectionLocationID, sectionOrdinal: ref.sectionOrdinal, sectionTitle: ref.sectionTitle)
        focus(.reader)
        return true
    }

    func presentAllConversationsSearch() { (commandPaletteChatsOnly, commandPaletteQuery, commandPalettePresented) = (true, "", true) }

    @discardableResult func openDiscussionSource(_ discussionID: UUID, messageID: UUID?) -> Bool {
        if selectionAskThreadIDs.contains(discussionID) {
            openSelectionAskThread(discussionID, revealMessageID: messageID)
            guard selectionChatError == nil else { return reportMissingCourseDocument(.discussion) }
            if let messageID, !conversationMessages(in: discussionID).contains(where: { $0.id == messageID }) {
                selectionChatRevealMessageID = nil
                return reportMissingCourseDocument(.discussion)
            }
            return true
        }
        guard activateStudySession(discussionID, expectedCourseID: nil, expectedScopeNeedsReview: false) else { return reportMissingCourseDocument(.discussion) }
        if let messageID {
            guard messages.contains(where: { $0.id == messageID }) else { return reportMissingCourseDocument(.discussion) }
            chatSearch = nil
            conversationRevealMessageID = messageID
        }
        revealDocumentPane(.agent, clearSelection: false)
        return true
    }

    @discardableResult func openAgentReplySource(_ source: AgentReplySource) -> Bool {
        if let discussionID = source.discussionID {
            return openDiscussionSource(discussionID, messageID: source.messageID)
        }
        guard let itemID = source.itemID, let item = item(withID: itemID),
              fileMissingSinceByItemID[itemID] == nil,
              source.courseID.map({ course(withID: $0) != nil && courseIDs(for: itemID).contains($0) }) ?? true,
              item.isSample || item.isNotebookNote || item.urlPath != nil else { return reportMissingCourseDocument(source.kind) }
        let chatID = activeStudySessionID
        if let courseID = source.courseID { activateCourse(courseID) }
        if item.isNotebookNote {
            dismissCourseWorkspace(restoringFocus: false)
            select(itemID: item.id)
            revealDocumentPane(.agent, clearSelection: false)
            revealDocumentPane(.notes, clearSelection: false)
            let headingIndex = source.sectionLocationID.flatMap { $0.hasPrefix("markdown-heading-") ? Int($0.dropFirst("markdown-heading-".count)) : nil } ?? source.sectionOrdinal.map { $0 - 1 }
            if let headingIndex, headingIndex >= 0 { noteEditorCommand = NoteEditorCommand(kind: .scrollToHeading, markdown: String(headingIndex), value: item.id) }
            return activeStudySessionID == chatID
        }
        if item.isSample {
            dismissCourseWorkspace(restoringFocus: false)
            select(itemID: item.id)
        } else { guard openCourseMaterial(item.id) else { return reportMissingCourseDocument() } }
        requestReaderLocation(for: item, pageIndex: source.pageIndex, sectionLocationID: source.sectionLocationID, sectionOrdinal: source.sectionOrdinal, sectionTitle: source.sectionTitle)
        (readerSourceHighlight, readerSourceHighlightPageIndex) = (source.highlightQuery, item.kind == .pdf ? source.pageIndex : nil)
        revealDocumentPane(.agent, clearSelection: false)
        revealDocumentPane(.reader, clearSelection: false)
        return activeStudySessionID == chatID
    }

    @discardableResult private func reportMissingCourseDocument(_ kind: AgentReplySourceKind = .material) -> Bool {
        let message = switch kind {
        case .discussion: ui("找不到原讨论或这条消息，可能已经删除。", "The discussion or message could not be found. It may have been deleted.")
        case .note: ui("找不到原笔记，请检查它是否移出了课程。", "The note could not be found. Check whether it was moved out of this course.")
        case .selection: ui("这段选区的来源已不可用。", "The source of this selection is unavailable.")
        case .material: ui("找不到原文稿，请检查课程和文件位置。", "The document could not be found. Check the course and file location.")
        }
        showTransientNoteStatus(message)
        return false
    }
    var normalizedThreePaneOrder: [WorkspacePaneRole] { WorkspacePaneRole.normalized(threePaneOrder) }
    func moveThreePaneRole(_ role: WorkspacePaneRole, horizontalDelta: CGFloat, velocity: CGFloat? = nil) {
        var order = normalizedThreePaneOrder
        guard let targetIndex = threePaneReorderTargetIndex(for: role, horizontalDelta: horizontalDelta),
              let currentIndex = order.firstIndex(of: role), currentIndex != targetIndex else { return }
        if let velocity, order.indices.contains(targetIndex), let source = threePaneReorderFrames[role],
           let destination = threePaneReorderFrames[order[targetIndex]], destination.midX != source.midX {
            threePaneReorder.releaseVelocity = velocity / (destination.midX - source.midX)
        }
        order.remove(at: currentIndex)
        order.insert(role, at: min(targetIndex, order.count))
        recordNavigationPoint()
        clearUnpinnedFloatingSelection()
        (threePaneReorderDrag, threePaneOrder) = (nil, order)
        focus(role.focus)
        save()
    }
    func beginThreePaneReorder(_ role: WorkspacePaneRole) { (threePaneReorder.releaseVelocity, threePaneReorderDrag) = (nil, ThreePaneReorderDrag(role: role, translation: 0, targetIndex: nil)) }
    func updateThreePaneReorderFrames(order: [WorkspacePaneRole], frames: [CGRect]) {
        guard order.count == frames.count else { return }
        let nextFrames = Dictionary(uniqueKeysWithValues: zip(order, frames))
        let unchanged = Set(nextFrames.keys) == Set(threePaneReorderFrames.keys) && nextFrames.allSatisfy { role, f in
            threePaneReorderFrames[role].map { abs(f.minX - $0.minX) < 0.5 && abs(f.minY - $0.minY) < 0.5 && abs(f.width - $0.width) < 0.5 && abs(f.height - $0.height) < 0.5 } ?? false
        }
        if !unchanged { threePaneReorderFrames = nextFrames }
    }
    func requestPaneExpansion(_ role: WorkspacePaneRole, onCompleted: (() -> Void)? = nil) { paneExpansionRequest = PaneExpansionRequest(role: role, onCompleted: onCompleted) }
    func completePaneExpansionRequest(_ id: UUID) {
        guard let request = paneExpansionRequest, request.id == id else { return }
        paneExpansionRequest = nil
        request.onCompleted?()
    }
    func threePaneReorderFrameList(order: [WorkspacePaneRole], fallback: [CGRect]) -> [CGRect] {
        let frames = order.compactMap { threePaneReorderFrames[$0] }
        return frames.count == order.count ? frames : fallback
    }
    func updateThreePaneReorder(_ role: WorkspacePaneRole, horizontalDelta: CGFloat) { threePaneReorderDrag = ThreePaneReorderDrag(role: role, translation: horizontalDelta, targetIndex: threePaneReorderTargetIndex(for: role, horizontalDelta: horizontalDelta)) }
    func finishThreePaneReorder(_ role: WorkspacePaneRole, horizontalDelta: CGFloat, velocity: CGFloat) {
        defer { threePaneReorderDrag = nil }
        moveThreePaneRole(role, horizontalDelta: horizontalDelta, velocity: velocity)
    }
    func cancelThreePaneReorder() { threePaneReorderDrag = nil }
    private func threePaneReorderTargetIndex(for role: WorkspacePaneRole, horizontalDelta: CGFloat) -> Int? { ThreePaneReorderTargeting.targetIndex(order: normalizedThreePaneOrder, frames: threePaneReorderFrames, role: role, horizontalDelta: horizontalDelta) }

    var canUseSelectionAgentSurface: Bool { SelectionFloatingAgentPlacement.isVisible(surface: .selectionFloat, hasSelection: selectionContext != nil || keepFloatingSelectionForAnswer, hasAnchor: selectionAnchor != nil, pinned: false, keepOpen: keepFloatingSelectionForAnswer) }
    func setAgentSurface(_ surface: AgentSurface) { if (surface != .selectionFloat || canUseSelectionAgentSurface), agentSurface != surface { agentSurface = surface } }
    func dismissFloatingSelectionAgent() {
        guard agentSurface == .selectionFloat || selectionContext != nil || pinnedFloatingAgent else { return }
        (agentSurface, selectionContext, selectionAnchor, pinnedFloatingAgent, keepFloatingSelectionForAnswer) = (.hidden, nil, nil, false, false)
        save()
    }
    func revealRichWritingSurface() {
        guard !showNotes else { return }
        clearUnpinnedFloatingSelection()
        showNotes = true
    }
    private func recordNavigationPoint() {
        guard !isRestoringNavigation else { return }
        let snapshot = navigationSnapshot()
        guard backNavigationStack.last != snapshot else { return }
        backNavigationStack.append(snapshot)
        if backNavigationStack.count > 80 { backNavigationStack.removeFirst(backNavigationStack.count - 80) }
        forwardNavigationStack.removeAll()
    }
    private func navigationSnapshot() -> NavigationSnapshot {
        NavigationSnapshot(selectedItemID: selectedItemID, activeNotebookItemID: activeNotebookItemID, showLibrary: showLibrary, showReader: showReader, showAgent: showAgent, showNotes: showNotes, showDocumentSearch: showDocumentSearch, readerSearch: readerSearch, readerLocationID: readerLocationID, readerLocationTitle: readerLocationTitle, readerPageIndex: readerPageIndex, focusedPane: focusedPane, threePaneOrder: normalizedThreePaneOrder)
    }
    private func applyNavigationSnapshot(_ snapshot: NavigationSnapshot) {
        invalidateAgentContext()
        isRestoringNavigation = true
        defer { isRestoringNavigation = false }
        (selectedItemID, activeNotebookItemID, showLibrary, showReader, showAgent, showNotes, agentSurface, showDocumentSearch) = (snapshot.selectedItemID, snapshot.activeNotebookItemID, snapshot.showLibrary, snapshot.showReader, snapshot.showAgent, snapshot.showNotes, .hidden, snapshot.showDocumentSearch)
        (readerSearch, readerLocationID, readerLocationTitle, readerPageIndex, focusedPane, threePaneOrder) = (snapshot.readerSearch, snapshot.readerLocationID, snapshot.readerLocationTitle, snapshot.readerPageIndex, snapshot.focusedPane, WorkspacePaneRole.normalized(snapshot.threePaneOrder))
        noteText = noteText(for: activeNoteItem)
        if let material = selectedMaterialItem { requestReaderLocation(for: material, pageIndex: snapshot.readerPageIndex, sectionLocationID: snapshot.readerLocationID, sectionOrdinal: nil, sectionTitle: snapshot.readerLocationTitle) }
        else {
            requestReaderPDFPage(nil)
            requestReaderHTMLLocation(id: nil, title: nil)
        }
        syncActiveStudySession()
        recordCurrentStudyLocation(incrementVisit: false)
        clearUnpinnedFloatingSelection(keepContext: false)
        clearReaderSearchIfNeeded()
        save()
    }
    func insertMarkdownSnippet(_ markdown: String) {
        revealRichWritingSurface()
        noteEditorCommand = NoteEditorCommand(kind: .insertMarkdown, markdown: markdown)
        focus(.notes)
        save()
    }

    @Published private(set) var customShortcutOverrides: [AppShortcutID: AppShortcutChord] = AppShortcutCatalog.loadOverrides()
    func chord(for shortcut: AppShortcutID) -> AppShortcutChord { AppShortcutCatalog.chord(for: shortcut, overrides: customShortcutOverrides) }
    func executableChord(for shortcut: AppShortcutID) -> AppShortcutChord? { AppShortcutCatalog.executableChord(for: shortcut, overrides: customShortcutOverrides) }
    @discardableResult func setShortcut(_ id: AppShortcutID, chord: AppShortcutChord) -> Bool {
        guard !AppShortcutCatalog.isReservedTextEditingChord(chord), AppShortcutCatalog.conflict(for: chord, excluding: id, overrides: customShortcutOverrides) == nil else { return false }
        customShortcutOverrides[id] = chord == id.defaultChord ? nil : chord
        AppShortcutCatalog.saveOverrides(customShortcutOverrides)
        objectWillChange.send()
        return true
    }
    @discardableResult func resetShortcut(_ id: AppShortcutID) -> Bool { setShortcut(id, chord: id.defaultChord) }
    func resetAllShortcuts() {
        customShortcutOverrides = [:]
        AppShortcutCatalog.saveOverrides([:])
        objectWillChange.send()
    }
    private func clearReaderSearchIfNeeded() { if !hasSelectedMaterial { resetReaderSearch() } }

    func setAgentProviderID(_ provider: AgentProviderID) {
        guard agentProviderID != provider else { return }
        (agentProviderID, modelName) = (provider, "")
        touchActiveAgentProfileMetadata()
    }
    func updateAgentBaseURL(_ value: String) {
        agentBaseURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
        touchActiveAgentProfileMetadata()
    }
    @discardableResult func saveManualAgentModel(_ value: String) -> Bool {
        let model = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return false }
        updateModelName(model)
        return true
    }
    func updateModelName(_ value: String) {
        modelName = value
        touchActiveAgentProfileMetadata()
    }
    func setAppearanceMode(_ mode: WeiBeiAppearanceMode) {
        WeiBeiThemeRuntime.mode = mode
        guard appearanceMode != mode else { return }
        withTransaction(Transaction(animation: WeiBeiMotion.appearance)) { appearanceMode = mode }
        NotificationCenter.default.post(name: WeiBeiThemeRuntime.didChangeNotification, object: mode)
        save()
    }
    func toggleImportedDocumentColorAdaptation() { setImportedDocumentColorAdaptation(!adaptImportedDocumentColors) }
    func setImportedDocumentColorAdaptation(_ enabled: Bool) { setAndSave(\.adaptImportedDocumentColors, to: enabled) }
    func setInterfaceLanguage(_ language: WeiBeiInterfaceLanguage) {
        guard interfaceLanguage != language else { return }
        (interfaceLanguage, floatingSelectionPrompt) = (language, language.text("当前选区", "Current selection"))
        _ = refreshStudyLocationReferenceTitles()
        save()
    }
    func setInterfaceTextScale(_ scale: WeiBeiTypography.TextScale) { setAndSave(\.interfaceTextScale, to: scale) }
    func setAgentAuthMethod(_ method: AgentAuthMethod) {
        guard agentAuthMethod != method else { return }
        agentAuthMethod = method
        touchActiveAgentProfileMetadata(saves: false)
    }
    @discardableResult func setAgentAuthMethod(_ method: AgentAuthMethod, for profileID: UUID) -> Bool {
        guard let index = agentCredentialProfiles.firstIndex(where: { $0.id == profileID }) else { return false }
        if agentCredentialProfiles[index].authMethod != method {
            (agentCredentialProfiles[index].authMethod, agentCredentialProfiles[index].updatedAt) = (method, Date())
            AgentCredentialProfileStore.saveProfiles(agentCredentialProfiles)
        }
        if activeAgentProfileID == profileID {
            agentAuthMethod = method
            save()
        }
        return true
    }
    @discardableResult func completeAgentSubscriptionLogin(provider: AgentProviderID, profileID: UUID) -> Bool {
        guard let profile = agentCredentialProfiles.first(where: { $0.id == profileID && $0.provider == provider }),
              let endpoint = try? AgentProviderEndpoint(provider: provider, baseURL: profile.baseURL),
              setAgentAuthMethod(.subscription, for: profileID) else { return false }
        recordAgentAuthenticationSuccess(provider: provider, authMethod: .subscription)
        NotificationCenter.default.post(name: .weiBeiAgentCredentialsDidChange, object: nil, userInfo: ["provider": endpoint.credentialProviderID, "type": AgentCredentialType.oauth.rawValue])
        return true
    }
    func recordAgentAuthenticationSuccess(provider: AgentProviderID, authMethod: AgentAuthMethod) { agentAuthenticationStatus.recordSuccess(provider: provider, authMethod: authMethod) }
    func selectAgentCredentialProfile(_ id: UUID) {
        guard let profile = agentCredentialProfiles.first(where: { $0.id == id }) else { return }
        activeAgentProfileID = id
        AgentCredentialProfileStore.setActiveProfileID(id)
        (agentProviderID, agentAuthMethod, modelName, agentBaseURL) = (profile.provider, profile.authMethod, profile.modelName, profile.baseURL)
        save()
    }
    @discardableResult func createAgentConnection(id: UUID = UUID(), provider: AgentProviderID, authMethod: AgentAuthMethod, baseURL: String) throws -> UUID {
        let endpoint = try AgentProviderEndpoint(provider: provider, baseURL: baseURL)
        let profile = AgentCredentialProfile(id: id, name: ui("配置 \(agentCredentialProfiles.count + 1)", "Profile \(agentCredentialProfiles.count + 1)"), provider: provider, authMethod: authMethod, modelName: provider == agentProviderID ? modelName : "", baseURL: endpoint.baseURL ?? "")
        agentCredentialProfiles.append(profile)
        AgentCredentialProfileStore.saveProfiles(agentCredentialProfiles)
        selectAgentCredentialProfile(profile.id)
        return profile.id
    }
    func deleteActiveAgentCredentialProfile() {
        guard let index = agentCredentialProfiles.firstIndex(where: { $0.id == activeAgentProfileID }) else { return }
        agentCredentialProfiles.remove(at: index)
        AgentCredentialProfileStore.saveProfiles(agentCredentialProfiles)
        if let next = agentCredentialProfiles.first { selectAgentCredentialProfile(next.id) } else {
            (activeAgentProfileID, modelName, agentBaseURL, agentProviderID, agentAuthMethod) = (UUID(), "", "", .openai, .apiKey)
            AgentCredentialProfileStore.setActiveProfileID(nil)
            save()
        }
    }
    private func touchActiveAgentProfileMetadata(saves: Bool = true) {
        if let index = agentCredentialProfiles.firstIndex(where: { $0.id == activeAgentProfileID }) {
            (agentCredentialProfiles[index].provider, agentCredentialProfiles[index].authMethod, agentCredentialProfiles[index].modelName, agentCredentialProfiles[index].baseURL, agentCredentialProfiles[index].updatedAt) = (agentProviderID, agentAuthMethod, modelName, agentBaseURL, Date())
        } else if agentCredentialProfiles.isEmpty {
            let seeded = AgentCredentialProfile(name: ui("默认", "Default"), provider: agentProviderID, authMethod: agentAuthMethod, modelName: modelName, baseURL: agentBaseURL)
            (agentCredentialProfiles, activeAgentProfileID) = ([seeded], seeded.id)
        } else {
            if saves { save() }
            return
        }
        AgentCredentialProfileStore.saveProfiles(agentCredentialProfiles)
        AgentCredentialProfileStore.setActiveProfileID(activeAgentProfileID)
        if saves { save() }
    }

    func importFilesFromPanel() { presentImportPanel() }
    @discardableResult func retryWorkspaceSave() async -> Bool {
        // Rereading a healthy course replaces edits that are still waiting to be saved.
        // Only a conflict or an unreadable file requires a fresh copy from the folder.
        let blocked = blockedPortableCourseIDs.subtracting(oversizedPortableCourseIDs)
        if !blocked.isEmpty {
            restorePortableCourseStates(only: blocked)
            guard blockedPortableCourseIDs.isDisjoint(with: blocked) else { return false }
        }
        guard await reconcileCourseFilesNow(persistsChanges: false) else { return false }
        return await flushPendingWorkspaceSaveAsync()
    }
    func importCourseMaterialsFromPanel() { importCourseMaterialsFromPanel(courseID: activeCourseID) }
    func importCourseMaterialsFromPanel(courseID: UUID?) { presentImportPanel(assigningToCourseID: courseID, panelTitle: ui("选择课程资料或文件夹", "Choose course materials or a folder")) }
    func importCourseNotesFromPanel() { importCourseNotesFromPanel(courseID: activeCourseID) }
    func importCourseNotesFromPanel(courseID: UUID?) { presentImportPanel(markdownAsNotes: true, assigningToCourseID: courseID, panelTitle: ui("选择 Markdown 笔记或文件夹", "Choose Markdown notes or a folder")) }

    private func presentImportPanel(markdownAsNotes: Bool = false, assigningToCourseID: UUID? = nil, panelTitle: String? = nil) {
        let title = panelTitle ?? ui("选择学习资料或课程文件夹", "Choose study materials or a course folder")
        let materialTypes: [UTType] = [UTType(importedAs: "org.openxmlformats.wordprocessingml.document"), UTType(importedAs: "org.openxmlformats.presentationml.presentation"), .pdf, .html, .plainText]
#if targetEnvironment(macCatalyst)
        Task { @MainActor in
            let urls = await WorkspaceFileDialog.pick(title: title, types: (markdownAsNotes ? [WorkspaceFileDialog.markdownType] : materialTypes) + [.folder], multiple: true)
            guard !urls.isEmpty else { return }
            prepareConfirmedFileImport(urls, courseID: assigningToCourseID, asNotes: markdownAsNotes, securityScopedURLs: urls.filter(courseSecurityScopeStarter))
        }
#else
        let panel = NSOpenPanel()
        (panel.title, panel.allowsMultipleSelection, panel.canChooseDirectories, panel.canChooseFiles) = (title, true, true, true)
        panel.allowedContentTypes = markdownAsNotes ? [WorkspaceFileDialog.markdownType] : materialTypes
        if panel.runModal() == .OK { prepareConfirmedFileImport(panel.urls, courseID: assigningToCourseID, asNotes: markdownAsNotes) }
#endif
    }

    func importFiles(_ urls: [URL], selectsFirstImportedItem: Bool = true, markdownAsNotes: Bool = false, markdownOnly: Bool = false, markdownNotePaths: Set<String>? = nil, reclassifiesExistingMarkdown: Bool = false, completion: @escaping ([StudyItem]) -> Void = { _ in }) {
        if courseLibraryRootURL == nil { bootstrapDefaultLibraryIfNeeded() }
        guard let libraryRoot = courseLibraryRootURL else {
            showImportantOperationError(ui("课程资料库不可用，未能导入。请重新打开魏碑，或到课程空间重新选择资料库文件夹。", "The course library is unavailable, so nothing was imported. Restart WeiBei or choose the library folder again in the course space."))
            return completion([])
        }
        if reclassifiesExistingMarkdown || markdownNotePaths != nil { persistCurrentNote() }
        Task.detached(priority: .userInitiated) { [weak self] in
            let expandedURLs = CourseProjectFileWorker.expandedSupportedFiles(from: urls, markdownOnly: markdownOnly)
            var copied: [(url: URL, isNote: Bool)] = [], failures: [String] = []
            for (offset, rawURL) in expandedURLs.enumerated() {
                let importsIntoNotes = Self.isMarkdownFile(rawURL) && (markdownNotePaths?.contains(rawURL.path) ?? markdownAsNotes)
                do {
                    guard let self else { throw CancellationError() }
                    copied.append((try await self.copyExternalFileIntoLibrary(root: libraryRoot, sourceURL: rawURL, isNote: importsIntoNotes), importsIntoNotes))
                } catch {
                    WeiBeiLog.workspace.error("code=common_import_failed underlying=\(WeiBeiLog.code(error), privacy: .public) path=\(rawURL.path, privacy: .private) detail=\(WeiBeiLog.truncated(error.localizedDescription), privacy: .private)")
                    failures.append("“\(rawURL.lastPathComponent)”")
                }
                let progress = CourseFileOperationProgress(completed: offset + 1, total: expandedURLs.count, currentFileName: rawURL.lastPathComponent)
                await MainActor.run { [weak self] in self?.courseFileOperationProgress = progress }
            }
            await MainActor.run { [weak self, copied, failures] in
                guard let self else { return completion([]) }
                self.courseFileOperationProgress = nil
                let selectedItems = self.applyImportedCommonFiles(copied, selectsFirstImportedItem: selectsFirstImportedItem, reclassifiesExistingMarkdown: reclassifiesExistingMarkdown)
                if !failures.isEmpty {
                    let listed = failures.prefix(3).joined(separator: "\n"), remaining = max(0, failures.count - 3)
                    let (suffixZH, suffixEN) = (remaining > 0 ? "\n\n另有 \(remaining) 个失败未列出。" : "", remaining > 0 ? "\n\nPlus \(remaining) more failure(s)." : "")
                    self.showImportantOperationError(ui("导入完成：成功 \(copied.count) 个，失败 \(failures.count) 个。原文件均未移动；请确认这些文件可访问后重试：\n\(listed)\(suffixZH)", "Import finished: \(copied.count) succeeded and \(failures.count) failed. Original files were not moved. Make sure these files are accessible, then try again:\n\(listed)\(suffixEN)"))
                }
                completion(selectedItems)
            }
        }
    }
    nonisolated private static func resolveImportedFileIdentity(at url: URL) -> ImportedFileIdentity? {
        var fileStat = Darwin.stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { Darwin.lstat($0, &fileStat) == 0 } ?? false }) else { return nil }
        return ImportedFileIdentity(volumeID: UInt64(fileStat.st_dev), fileID: UInt64(fileStat.st_ino), birthTimeSeconds: Int64(fileStat.st_birthtimespec.tv_sec), birthTimeNanoseconds: Int64(fileStat.st_birthtimespec.tv_nsec))
    }
    nonisolated static func makeImportedFileBookmark(for url: URL) -> Data? {
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .volumeIdentifierKey, .creationDateKey]
        return (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: keys, relativeTo: nil)) ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: keys, relativeTo: nil))
    }
    nonisolated private static func resolveCourseProjectBookmark(_ data: Data) -> CourseProjectResolvedBookmark? {
        for options: URL.BookmarkResolutionOptions in [[.withSecurityScope, .withoutUI], [.withoutUI]] {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale) { return CourseProjectResolvedBookmark(url: url.standardizedFileURL, isStale: isStale) }
        }
        return nil
    }
    nonisolated static func makeImportedItemID() -> String { "imported:\(UUID().uuidString.lowercased())" }
    nonisolated static func isMarkdownFile(_ url: URL) -> Bool { ["md", "markdown"].contains(url.pathExtension.lowercased()) }
    static func isSupportedCourseFile(_ url: URL) -> Bool { StudyItemKind.materialExtensions.contains(url.pathExtension.lowercased()) }

    func openOrCreateWikiNote(title rawTitle: String) {
        let title = WikiLink.targetTitle(from: rawTitle)
        guard !title.isEmpty else { return }
        guard let notesDirectory = courseLibraryRootURL?.appendingPathComponent(CourseOwnedFileRole.note.commonDirectoryName, isDirectory: true) else { return showTransientNoteStatus(ui("请先选择魏碑资料库。", "Choose a WeiBei library first.")) }
        let fileName = "\(safeFileStem(title)).md"
        let (url, relativePath) = (notesDirectory.appendingPathComponent(fileName), "\(CourseLibraryLayout.commonNotesDirectoryName)/\(fileName)")
        if let index = importedItems.firstIndex(where: { $0.storage == .common(relativePath: relativePath) || $0.urlPath == url.path }) {
            importedItems[index].isNotebookNote = true
            removeLinksWhereSourceItemID(importedItems[index].id)
            select(itemID: importedItems[index].id)
            return save()
        }
        do {
            try FileManager.default.createDirectory(at: notesDirectory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) { try "# \(title)\n\n".write(to: url, atomically: true, encoding: .utf8) }
            let identity = importedFileIdentityResolver(url)
            if let identity {
                for index in importedItems.indices where importedItems[index].urlPath == url.path && importedItems[index].importedFileIdentity != nil && importedItems[index].importedFileIdentity != identity && importedItems[index].importedFileIdentity?.matchesAcrossVolumeDrift(identity) != true { importedItems[index].urlPath = nil }
            }
            let item = StudyItem(id: Self.makeImportedItemID(), title: title, subtitle: url.lastPathComponent, kind: .markdown, urlPath: url.path, importedFileIdentity: identity, isSample: false, isNotebookNote: true, storage: .common(relativePath: relativePath))
            if !importedItems.contains(where: { $0.urlPath == url.path }) { importedItems.append(item) }
            courseDocumentSearchIndex.synchronize(allItems)
            select(itemID: item.id)
        } catch {
            recordCourseLibraryUIFailure(error, operation: "create_wiki_note", path: url)
            showImportantOperationError(ui("双链笔记没有创建或登记，现有文件未被覆盖。请确认资料库可写，或换一个标题后重试。", "The wiki note was not created or registered, and existing files were not overwritten. Make sure the library is writable, or choose another title and try again."))
        }
    }

    @discardableResult private func createNotebookNote(sourceItem: StudyItem? = nil, title rawTitle: String? = nil, initialMarkdown: String? = nil, courseID: UUID? = nil, keepsUserChosenFileName: Bool = false, revealInWorkspace: Bool = true) -> StudyItem? {
        func fail(_ zh: String, _ en: String) -> StudyItem? {
            showTransientNoteStatus(ui(zh, en))
            return nil
        }
        let targetCourseID = sourceItem.map { $0.storage.ownerCourseID ?? courseWorkspaceCourseID } ?? courseID
        let title = (rawTitle ?? suggestedNotebookTitle(for: sourceItem)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return fail("笔记名不能为空。", "Note name cannot be empty.") }
        guard let libraryRoot = courseLibraryRootURL else { return fail("请先选择魏碑资料库。", "Choose a WeiBei library first.") }
        let notesDirectory = targetCourseID.flatMap(courseRootURL(for:))?.appendingPathComponent(CourseLibraryLayout.courseNotesDirectoryName, isDirectory: true) ?? libraryRoot.appendingPathComponent(CourseLibraryLayout.commonNotesDirectoryName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: notesDirectory, withIntermediateDirectories: true)
            let url = nextNotebookNoteURL(in: notesDirectory, title: title), markdown = initialMarkdown ?? defaultNotebookNote()
            let storage: StudyItemStorage = targetCourseID.map { .courseOwned(ownerCourseID: $0, relativePath: "\(CourseLibraryLayout.courseNotesDirectoryName)/\(url.lastPathComponent)") } ?? .common(relativePath: "\(CourseLibraryLayout.commonNotesDirectoryName)/\(url.lastPathComponent)")
            var item = StudyItem(id: Self.makeImportedItemID(), title: url.deletingPathExtension().lastPathComponent, subtitle: url.lastPathComponent, kind: .markdown, urlPath: url.path, isSample: false, isNotebookNote: true, storage: storage)
            if keepsUserChosenFileName { item.customDisplayTitle = title }
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            noteBackingContentDigestsByItemID[item.id] = Self.textDigest(markdown)
            if !keepsUserChosenFileName { headingSyncedNoteStemByItemID[item.id] = item.title }
            importedItems.append(item)
            courseDocumentSearchIndex.synchronize(allItems)
            if let sourceItem { addNoteSourceLink(noteItemID: item.id, sourceItemID: sourceItem.id) }
            invalidateAgentContext()
            save()
            if revealInWorkspace {
                requestNoteSelectionTransition(to: item.id) { [weak self] in
                    guard let self else { return }
                    (activeNotebookItemID, noteText) = (item.id, markdown)
                    focus(.notes)
                }
            }
            return item
        } catch {
            recordCourseLibraryUIFailure(error, operation: "create_notebook_note", path: notesDirectory)
            showImportantOperationError(ui("笔记没有创建或加入列表，现有笔记未被覆盖。请确认笔记目录可写后重试。", "The note was not created or added to the list, and existing notes were not overwritten. Make sure the Notes folder is writable, then try again."))
            return nil
        }
    }
    private func suggestedNotebookTitle(for sourceItem: StudyItem? = nil) -> String { sourceItem.map { ui("\(displayTitle(for: $0)) 笔记", "\(displayTitle(for: $0)) Notes") } ?? ui("新笔记", "New Note") }
    func useSelectedMarkdownAsNotebookNote() {
        guard let itemID = selectedItemID, item(withID: itemID)?.canBecomeNotebookNote == true else { return }
        requestNoteSelectionTransition(to: itemID) { [weak self] in
            guard let self, let index = itemIndex(withID: itemID) else { return }
            invalidateAgentContext()
            importedItems[index].isNotebookNote = true
            removeLinksWhereSourceItemID(itemID)
            activeNotebookItemID = itemID
            if selectedItemID == itemID { (self.selectedItemID, readerLocationTitle) = (nil, selectedMaterialItem.map(displayTitle)) }
            noteText = noteText(for: importedItems[index])
            focus(.notes)
            save()
        }
    }
    func copyCurrentReference() {
        let selection = selectionContext?.text.trimmingCharacters(in: .whitespacesAndNewlines), reference: String
        if !selectionAttachments.isEmpty { reference = selectionAttachments.map { quotedReferenceBlock(text: $0.text, sourceTitle: Self.userFacingReferenceTitle($0.ownerTitle)) }.joined(separator: "\n\n") }
        else if let selectionContext, let selection, !selection.isEmpty { reference = quotedReferenceBlock(text: selection, sourceTitle: Self.userFacingReferenceTitle(selectionContext.ownerTitle)) }
        else {
            guard selectedMaterialItem != nil || activeNoteItem?.isNotebookNote == true else { return }
            let title = Self.userFacingReferenceTitle(currentSourceReferenceTitle)
            reference = ui("来源：\(title)", "Source: \(title)")
        }
#if targetEnvironment(macCatalyst)
        UIPasteboard.general.string = reference
#else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reference, forType: .string)
#endif
    }
    nonisolated static func userFacingReferenceTitle(_ title: String) -> String {
        guard let range = title.range(of: #"(?:，章节标识：\s*[A-Za-z0-9._/#%+-]+|,\s*section\s*(?:id|identifier):?\s*[A-Za-z0-9._/#%+-]+)"#, options: [.regularExpression, .caseInsensitive]) else { return title }
        return title.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func setSelectionFloatVisible(_ visible: Bool) {
        if visible, agentSurface != .selectionFloat { withAnimation(WeiBeiMotion.visibility(true)) { agentSurface = .selectionFloat } }
        else if !visible, agentSurface == .selectionFloat { withAnimation(WeiBeiMotion.visibility(false)) { agentSurface = .hidden } }
    }
    func updateSelection(_ text: String, source: SelectionSource, anchor: SelectionPopoverAnchor? = nil, ownerTitle: String? = nil, isEditable: Bool = true, documentAnchor: SelectionDocumentAnchor? = nil) {
        guard !courseWorkspacePresented else { return }
        let documentAnchor = documentAnchor ?? anchor?.textAnchor.map { SelectionDocumentAnchor(text: $0) }, cleaned = MarkdownSelectionSanitizer.clean(text)
        if source == .document, let request = interaction.readerSelectionTranslation, !cleaned.isEmpty {
            if request.selection.itemID == selectedItemID, request.selection.text == cleaned, request.selection.documentAnchor == documentAnchor { return }
            interaction.readerSelectionTranslation = nil
        }
        guard Self.hasMeaningfulSelectionCharacter(cleaned) else {
            if automaticSelection?.source == source {
                clearAutomaticSelectionAttachment()
                invalidateAgentContext()
            }
            guard selectionContext?.source == source else { return }
            if lastSelectionUpdateDate.map({ Date().timeIntervalSince($0) > selectionAttachmentMergeWindow }) ?? true { lastSelectionUpdateDate = nil }
            return clearUnpinnedFloatingSelection(keepContext: false)
        }
        (excerptRevealRequest, lastSelectionUpdateDate) = (nil, Date())
        let cleanedOwnerTitle = ownerTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultOwner = (source == .note || activeNoteItem?.isNotebookNote == true) ? (activeNoteItem.map(displayTitle) ?? ui("当前笔记", "Current note")) : currentSourceReferenceTitle
        let (resolvedOwnerTitle, selectionItemID) = ((cleanedOwnerTitle?.isEmpty == false ? cleanedOwnerTitle : nil) ?? defaultOwner, source == .note ? activeNotebookItemID : selectedItemID)
        let composerSelection = SelectionContext(text: cleaned, source: source, ownerTitle: resolvedOwnerTitle, itemID: selectionItemID, isEditable: isEditable, documentAnchor: documentAnchor)
        updateAutomaticSelection(composerSelection)
        let shouldReveal = anchor != nil, locationMatches = selectionContext?.documentAnchor == documentAnchor
        let contentMatches = selectionContext.map { $0.text == cleaned && $0.source == source && $0.ownerTitle == resolvedOwnerTitle && $0.itemID == selectionItemID && $0.isEditable == isEditable } ?? false
        if keepFloatingSelectionForAnswer, contentMatches, documentAnchor == nil || locationMatches { return }
        if contentMatches && locationMatches {
            let anchorUnchanged = WorkspaceInteractionState.anchorsApproximatelyEqual(selectionAnchor, anchor, epsilon: 8)
            if anchorUnchanged, shouldReveal ? agentSurface == .selectionFloat : agentSurface != .selectionFloat { return }
            if !anchorUnchanged {
                interaction.setSelectionAnchorSilently(anchor)
                if agentSurface == .selectionFloat { interaction.publishSelectionAnchorIfDue(minInterval: 0.05) }
            }
            return setSelectionFloatVisible(shouldReveal)
        }
        invalidateAgentContext()
        interaction.rebaseSelectionNoteDraft(from: selectionContext, to: composerSelection)
        (selectionContext, selectionAnchor, floatingSelectionPrompt, keepFloatingSelectionForAnswer, activeSelectionAskThreadID) = (composerSelection, anchor, composerSelection.label(language: interfaceLanguage), false, nil)
        setSelectionFloatVisible(shouldReveal)
    }
    func removeSelectionAttachment(id: UUID) {
        selectionAttachments.removeAll { $0.id == id }
        invalidateAgentContext()
    }
    func clearSelectionAttachments() {
        selectionAttachments = []
        invalidateAgentContext()
    }
    func addSelectionAttachment(_ selection: SelectionContext, withinSelectionGesture: Bool = false) {
        let cleanedText = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.hasMeaningfulSelectionCharacter(cleanedText) else { return }
        var next = SelectionContext(id: selection.id, text: cleanedText, source: selection.source, ownerTitle: selection.ownerTitle, itemID: selection.itemID, isEditable: selection.isEditable, documentAnchor: selection.documentAnchor)
        let now = Date()
        defer { lastSelectionAttachmentDate = now }
        let sameSource: (SelectionContext) -> Bool = { $0.ownerTitle == next.ownerTitle && $0.source == next.source && ($0.itemID == nil || next.itemID == nil || $0.itemID == next.itemID) }
        if selectionAttachments.contains(where: { sameSource($0) && SelectionAttachmentMerge.containsSelection($0.text, fragment: cleanedText) }) { return }
        invalidateAgentContext()
        selectionAttachments.removeAll { sameSource($0) && SelectionAttachmentMerge.containsSelection(cleanedText, fragment: $0.text) }
        let withinGesture = (lastSelectionAttachmentDate.map { now.timeIntervalSince($0) <= selectionAttachmentMergeWindow } ?? false) || withinSelectionGesture
        while let idx = selectionAttachments.indices.reversed().first(where: { sameSource(selectionAttachments[$0]) && SelectionAttachmentMerge.mergedText(existing: selectionAttachments[$0].text, incoming: next.text, withinSelectionGesture: withinGesture) != nil }) {
            let existing = selectionAttachments.remove(at: idx)
            let merged = SelectionAttachmentMerge.mergedText(existing: existing.text, incoming: next.text, withinSelectionGesture: true) ?? next.text
            next = SelectionContext(id: existing.id, text: merged, source: existing.source, ownerTitle: existing.ownerTitle, itemID: existing.itemID ?? next.itemID, isEditable: next.isEditable)
        }
        selectionAttachments.append(next)
    }
    private static func hasMeaningfulSelectionCharacter(_ text: String) -> Bool { text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.controlCharacters.contains($0) } }

    private func sourceReferenceMatches(_ raw: String?) -> [StudyItem] {
        let ref = SourceReferenceTitle.parse(raw ?? "")
        let needle = normalizeCitationTitle(ref.title)
        guard !needle.isEmpty else { return [] }
        func matches(_ item: StudyItem, test: (String) -> Bool) -> Bool {
            test(displayTitle(for: item)) || test(displaySubtitle(for: item))
        }
        if let ordinal = ref.courseItemOrdinal {
            guard importedItems.indices.contains(ordinal - 1) else { return [] }
            let item = importedItems[ordinal - 1]
            return matches(item) { titlesLooselyMatch($0, ref.title) } ? [item] : []
        }
        let exact = importedItems.filter { matches($0) { $0 == ref.title } }
        if !exact.isEmpty { return exact }
        let normalized = importedItems.filter { matches($0) { normalizeCitationTitle($0) == needle } }
        if !normalized.isEmpty { return normalized }
        let loose = importedItems.filter { matches($0) { titlesLooselyMatch($0, ref.title) } }
        if !loose.isEmpty { return loose }
        return importedItems.filter { item in
            matches(item) {
                let title = normalizeCitationTitle($0)
                return !title.isEmpty && (title.contains(needle) || needle.contains(title))
            }
        }
    }
    private func titlesLooselyMatch(_ lhs: String, _ rhs: String) -> Bool {
        let (a, b) = (normalizeCitationTitle(lhs), normalizeCitationTitle(rhs))
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let pattern = #"\s+(html|pdf|md|markdown|text)$"#
        let (sA, sB) = (a.replacingOccurrences(of: pattern, with: "", options: .regularExpression), b.replacingOccurrences(of: pattern, with: "", options: .regularExpression))
        return sA == sB || sA == b || a == sB
    }
    private func normalizeCitationTitle(_ raw: String) -> String { raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).lowercased() }
    private func addNoteSourceLink(noteItemID: String, sourceItemID: String) {
        if noteItemID != sourceItemID, !noteSourceLinks.contains(where: { $0.noteItemID == noteItemID && $0.sourceItemID == sourceItemID }) { noteSourceLinks.append(NoteSourceLink(noteItemID: noteItemID, sourceItemID: sourceItemID)) }
    }
    private func removeLinksWhereSourceItemID(_ sourceItemID: String) {
        let previousCount = noteSourceLinks.count
        noteSourceLinks.removeAll { $0.sourceItemID == sourceItemID }
        if noteSourceLinks.count != previousCount { invalidateAgentContext() }
    }
    @discardableResult func sanitizeNoteSourceLinks() -> Bool {
        let previous = noteSourceLinks
        var relations = NoteSourceRelations(links: noteSourceLinks)
        relations.sanitize(validNoteItemIDs: Set(courseNotebookItems.map(\.id)), validSourceItemIDs: Set(courseMaterials.map(\.id)))
        noteSourceLinks = relations.links
        return noteSourceLinks != previous
    }
    @discardableResult func sanitizeCourseLibrary() -> Bool {
        let prev = (courses, courseItemMemberships, activeCourseID, courseWorkspaceCourseID)
        var seenCourseIDs = Set<UUID>()
        courses = courses.filter { seenCourseIDs.insert($0.id).inserted && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var memberships = CourseItemMemberships(values: courseItemMemberships)
        _ = memberships.sanitize(validCourseIDs: Set(courses.map(\.id)), validItemIDs: Set(importedItems.map(\.id)))
        courseItemMemberships = memberships.values
        if let activeCourseID, course(withID: activeCourseID) == nil { self.activeCourseID = courses.first?.id }
        if let courseWorkspaceCourseID, course(withID: courseWorkspaceCourseID) == nil { self.courseWorkspaceCourseID = courses.first?.id }
        return sanitizeCourseStudyLocations() || courses != prev.0 || courseItemMemberships != prev.1 || activeCourseID != prev.2 || courseWorkspaceCourseID != prev.3
    }
    @discardableResult private func sanitizeCourseStudyLocations() -> Bool {
        let (previous, validCourseIDs) = (studyLocationsByCourseID, Set(courses.map { $0.id.uuidString }))
        studyLocationsByCourseID = studyLocationsByCourseID.reduce(into: [:]) { result, entry in
            guard validCourseIDs.contains(entry.key), let courseID = UUID(uuidString: entry.key) else { return }
            let validItemIDs = Set(courseMembershipIndex.itemIDs(in: courseID))
            let locations = entry.value.reduce(into: [String: StudyLocation]()) { locations, itemEntry in
                guard let studyItem = item(withID: itemEntry.key), studyItem.isCourseMaterial, validItemIDs.contains(itemEntry.key) || isCommonItem(studyItem) else { return }
                var location = itemEntry.value
                location.itemID = itemEntry.key
                locations[itemEntry.key] = location
            }
            if !locations.isEmpty { result[entry.key] = locations }
        }
        return studyLocationsByCourseID != previous
    }
    @discardableResult func migrateLegacyStudySessionScopes() -> Bool {
        let validCourseIDs = Set(courses.map(\.id))
        var changed = false
        for index in studySessions.indices {
            let sanitized = Self.sortedUUIDs(Set(studySessions[index].relatedCourseIDs).intersection(validCourseIDs))
            if sanitized != studySessions[index].relatedCourseIDs { (studySessions[index].relatedCourseIDs, changed) = (sanitized, true) }
        }
        guard studySessionScopeMigrationVersion < 2 else { return changed }
        ensureAllStudySessionMessagesLoaded()
        for index in studySessions.indices where !studySessions[index].messages.isEmpty {
            let session = studySessions[index]
            let itemIDs = Set(session.focusItemIDs + [session.materialItemID].compactMap { $0 } + session.messages.flatMap { $0.sources.compactMap(\.itemID) })
            let related = Set(session.relatedCourseIDs).union(itemIDs.flatMap { courseMembershipIndex.courseIDs(for: $0) }).union(session.messages.flatMap { $0.sources.compactMap(\.courseID) + [$0.origin?.courseID].compactMap { $0 } })
            let migrated = Self.sortedUUIDs(related.intersection(validCourseIDs))
            if migrated != session.relatedCourseIDs { studySessions[index].relatedCourseIDs = migrated }
        }
        studySessionScopeMigrationVersion = 2
        return true
    }

    private func normalizedLearningMemoryStates(includeLegacy: Bool) -> [ScopedLearningMemoryState] {
        var nextStates: [ScopedLearningMemoryState] = [], indexByScope: [LearningMemoryScope: Int] = [:], seenMemoryIDs = Set<UUID>()
        func stateIndex(for scope: LearningMemoryScope, revision: UInt64 = 0) -> Int {
            if let existing = indexByScope[scope] {
                nextStates[existing].revision = max(nextStates[existing].revision, revision)
                return existing
            }
            indexByScope[scope] = nextStates.count
            nextStates.append(ScopedLearningMemoryState(scope: scope, revision: revision))
            return nextStates.count - 1
        }
        func append(_ rawEntry: LearningMemoryEntry, to scope: LearningMemoryScope, bumpRevision: Bool) {
            guard seenMemoryIDs.insert(rawEntry.id).inserted else { return }
            let idx = stateIndex(for: scope), revision = max(nextStates[idx].revision, 1)
            var entry = rawEntry
            if entry.revisions?.isEmpty != false { Self.appendLearningMemoryRevision(to: &entry, revision: revision, actor: .migration, recordedAt: entry.updatedAt) }
            nextStates[idx].entries.append(entry)
            if bumpRevision { nextStates[idx].revision = revision }
        }
        for state in learningMemoryStates {
            _ = stateIndex(for: state.scope, revision: state.revision)
            state.entries.forEach { append($0, to: state.scope, bumpRevision: includeLegacy) }
        }
        if includeLegacy {
            for entry in legacyLearningMemoryEntries {
                let scope = entry.sessionID.flatMap(studySession(withID:)).flatMap { $0.scopeNeedsReview == false ? $0.courseID : nil }.map(LearningMemoryScope.course) ?? .global
                append(entry, to: scope, bumpRevision: true)
            }
            if let globalIndex = indexByScope[.global] { nextStates[globalIndex].revision = max(nextStates[globalIndex].revision, legacyLearningMemoryRevision) }
        }
        return nextStates
    }

    @discardableResult func migrateLegacyLearningMemoryScopes() -> Bool {
        let includeLegacy = learningMemoryScopeMigrationVersion < 1
        if !includeLegacy { (legacyLearningMemoryEntries, legacyLearningMemoryRevision) = ([], 0) }
        let previous = learningMemoryStates
        learningMemoryStates = normalizedLearningMemoryStates(includeLegacy: includeLegacy)
        if includeLegacy { learningMemoryScopeMigrationVersion = 1 }
        return includeLegacy || learningMemoryStates != previous
    }

    func learningMemoryScope(courseID: UUID?) -> LearningMemoryScope { courseID.map(LearningMemoryScope.course) ?? .global }
    func learningMemoryEntries(in scope: LearningMemoryScope) -> [LearningMemoryEntry] { learningMemoryStates.first { $0.scope == scope }?.entries ?? [] }
    func orderedLearningMemoryEntries(in scope: LearningMemoryScope) -> [LearningMemoryEntry] { learningMemoryEntries(in: scope).sorted { $0.updatedAt > $1.updatedAt } }
    func learningMemoryRevision(in scope: LearningMemoryScope) -> UInt64 { learningMemoryStates.first { $0.scope == scope }?.revision ?? 0 }
    private func learningMemoryContextScopes(courseID: UUID?) -> [LearningMemoryScope] { courseID.map { [.course($0), .global] } ?? [.global] }
    private func learningMemoryContextRevision(courseID: UUID?) -> UInt64 { learningMemoryContextScopes(courseID: courseID).reduce(0) { ($0 &* 1_000_003) &+ learningMemoryRevision(in: $1) &+ 1 } }
    private func learningMemoryStateIndex(for scope: LearningMemoryScope, createIfMissing: Bool) -> Int? {
        if let index = learningMemoryStates.firstIndex(where: { $0.scope == scope }) { return index }
        guard createIfMissing else { return nil }
        learningMemoryStates.append(ScopedLearningMemoryState(scope: scope))
        return learningMemoryStates.indices.last
    }
    private func sanitizedCourseKnowledgeProfiles() -> [CourseKnowledgeProfile] {
        let courseIDs = Set(courses.map(\.id))
        return courseKnowledgeProfiles.filter { courseIDs.contains($0.courseID) }
    }
    func ensureCourseKnowledgeProfiles() -> Bool {
        var seen = Set<UUID>()
        var next = sanitizedCourseKnowledgeProfiles().filter { seen.insert($0.courseID).inserted }
        next.append(contentsOf: Set(courses.map(\.id)).subtracting(seen).map { CourseKnowledgeProfile(courseID: $0) })
        next.sort { $0.courseID.uuidString < $1.courseID.uuidString }
        guard next != courseKnowledgeProfiles else { return false }
        courseKnowledgeProfiles = next
        return true
    }
    func nextCourseColorIndex() -> Int {
        let used = Set(courses.map(\.colorIndex))
        return (0..<8).first(where: { !used.contains($0) }) ?? (courses.count % 8)
    }

    @discardableResult func refreshStudyLocationReferenceTitles() -> Bool {
        var changed = false
        for itemID in Array(studyLocationsByItemID.keys) {
            guard let item = item(withID: itemID), var location = studyLocationsByItemID[itemID] else { continue }
            let title = sourceReferenceBaseTitle(for: item)
            guard location.itemTitle != title else { continue }
            location.itemTitle = title
            (studyLocationsByItemID[itemID], changed) = (location, true)
        }
        return changed
    }

    private func confirmedAgentNotes(in target: AgentConversationTarget) -> [StudyAgentPersistedNoteRef] {
        let sessionMessages = activeStudySessionID == target.sessionID ? messages : (studySession(withID: target.sessionID)?.messages ?? [])
        var seen = Set<String>(), refs: [StudyAgentPersistedNoteRef] = []
        for message in sessionMessages {
            for action in message.actions where action.kind == .writeNote && action.state == .executed {
                guard let itemID = action.targetItemID, seen.insert(itemID).inserted, let noteItem = item(withID: itemID), noteItem.isNotebookNote else { continue }
                if let courseID = target.courseID, !item(itemID, belongsTo: courseID) { continue }
                refs.append(StudyAgentPersistedNoteRef(itemID: itemID, title: displayTitle(for: noteItem)))
            }
        }
        return refs
    }

    private func makeCourseContext(query: String, courseID: UUID?, access: AgentProjectAccessSnapshot, focusMaterialItem: StudyItem? = nil, focusNoteItem: StudyItem? = nil) -> StudyAgentCourseContext {
        let focusItemIDs = Set([focusMaterialItem?.id, focusNoteItem?.id].compactMap { $0 })
        var sources = access.sources.compactMap { s -> CourseKnowledgeSource? in
            focusItemIDs.contains(s.item.id) && Self.agentHostToolSourceIsValid(s) ? CourseKnowledgeSource(id: s.item.id, title: s.title, subtitle: s.subtitle, kind: s.item.kind.rawValue, role: s.role, text: "", isTruncated: false) : nil
        }
        var includedIDs = Set(sources.map(\.id))
        let links = noteSourceLinks.filter { includedIDs.contains($0.noteItemID) && includedIDs.contains($0.sourceItemID) }
        for (item, role) in [(focusMaterialItem, "material"), (focusNoteItem, "note")] {
            guard let item, includedIDs.insert(item.id).inserted else { continue }
            sources.append(CourseKnowledgeSource(id: item.id, title: displayTitle(for: item), subtitle: displaySubtitle(for: item), kind: item.kind.rawValue, role: role, text: "", isTruncated: false))
        }
        return CourseKnowledgeIndex.build(title: courseID.flatMap { course(withID: $0)?.title } ?? ui("全部课程", "All Courses"), sources: sources, links: links, query: query, currentMaterialID: focusMaterialItem?.id, currentNoteID: focusNoteItem?.id)
    }

    private func makeAgentProjectAccessSnapshot(target: AgentConversationTarget, onlyItemIDs: Set<String>? = nil, onlyCourseID: UUID? = nil) -> AgentProjectAccessSnapshot {
        let scopedItems: [StudyItem]
        if let onlyCourseID {
            let courseScoped = courseItems(in: onlyCourseID) + (target.courseID == onlyCourseID ? importedItems.filter { isCommonItem($0) } : [])
            scopedItems = onlyItemIDs.map { allowed in courseScoped.filter { allowed.contains($0.id) } } ?? courseScoped
        } else { scopedItems = onlyItemIDs.map { allowed in allowed.isEmpty ? [] : importedItems.filter { allowed.contains($0.id) } } ?? importedItems }
        let coursesByID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0.title) })
        var resolvedRoots: [UUID: (url: URL, identity: ImportedFileIdentity)?] = [:]
        func resolvedRoot(for courseID: UUID) -> (url: URL, identity: ImportedFileIdentity)? {
            if let cached = resolvedRoots[courseID] { return cached }
            let resolved: (url: URL, identity: ImportedFileIdentity)?
            if target.courseID == courseID, let scopedRoot = target.courseRootURL, let expectedID = target.courseRootIdentity, let liveID = CourseProjectFileWorker.identity(at: scopedRoot) {
                if liveID != expectedID { WeiBeiLog.workspace.notice("agent_grant_root_identity_drifted") }
                resolved = (scopedRoot, liveID)
            } else if let course = course(withID: courseID), let rawRoot = courseRootURL(for: courseID),
                      let existingRoot = try? CourseProjectPathPolicy.existingDirectory(rawRoot), let liveID = CourseProjectFileWorker.identity(at: existingRoot) {
                if liveID != course.sourceRootIdentity { WeiBeiLog.workspace.notice("agent_grant_root_identity_refreshed") }
                resolved = (existingRoot, liveID)
            } else { resolved = nil }
            resolvedRoots[courseID] = resolved
            return resolved
        }
        let sources = scopedItems.compactMap { item -> AgentHostToolSource? in
            let itemCourseIDs: [UUID] = switch item.storage {
            case .courseOwned(let ownerCourseID, _): [ownerCourseID]
            case .common: target.courseID.map { [$0] } ?? []
            case .bundledSample: []
            }
            let grants = itemCourseIDs.compactMap { makeAgentFileGrant(item: item, courseID: $0, courseTitle: coursesByID[$0] ?? "", resolvedRoot: resolvedRoot(for: $0)) }
            guard !grants.isEmpty || Self.agentDirectSourceIsValid(item) else { return nil }
            let primary = grants.first, (courseIDs, courseTitles) = (itemCourseIDs.map { $0.uuidString.lowercased() }, itemCourseIDs.compactMap { coursesByID[$0] })
            let (baseSubtitle, memoryText, title, role) = (displaySubtitle(for: item), agentToolNoteText(for: item), displayTitle(for: item), item.isNotebookNote ? "note" : "material")
            let sourceRevision = memoryText.map(CourseDocumentSearchIndex.sourceRevision(forMarkdown:)) ?? CourseDocumentSearchIndex.sourceRevision(for: item)
            let subtitle = courseTitles.isEmpty ? baseSubtitle : ui("课程：\(courseTitles.joined(separator: "、")) · \(baseSubtitle)", "Courses: \(courseTitles.joined(separator: ", ")) · \(baseSubtitle)")
            let projectItem = StudyAgentProjectItem(itemID: item.id, title: title, kind: item.kind.rawValue, role: role, relativePath: primary?.relativePath ?? "", resolvedPath: primary?.targetURL.path ?? "", entryIdentity: primary.map { StudyAgentFileIdentity($0.entryIdentity) }, targetIdentity: primary.map { StudyAgentFileIdentity($0.targetIdentity) }, isShared: primary?.isShared == true, courseIDs: courseIDs, courseTitles: courseTitles, sourceRevision: sourceRevision)
            return AgentHostToolSource(item: item, projectItem: projectItem, title: title, subtitle: subtitle, kind: item.kind.rawValue, role: role, memoryText: memoryText, relativePath: primary?.relativePath, courseIDs: courseIDs, courseTitles: courseTitles, grants: grants)
        }
        let focusItemIDs = Set([selectedMaterialItem?.id, activeNoteItem?.id].compactMap { $0 })
        return AgentProjectAccessSnapshot(scope: StudyAgentProjectScope(kind: .global, chatID: target.sessionID.uuidString.lowercased(), courseID: target.courseID?.uuidString.lowercased(), courseTitle: target.courseID.flatMap { course(withID: $0)?.title }, rootPath: nil, rootIdentity: nil, items: sources.filter { focusItemIDs.contains($0.item.id) }.map(\.projectItem), isTruncated: false), sources: sources)
    }

    private func makeAgentFileGrant(item: StudyItem, courseID: UUID, courseTitle: String, resolvedRoot: (url: URL, identity: ImportedFileIdentity)?) -> AgentFileGrant? {
        guard let (rootURL, liveRootIdentity) = resolvedRoot, let membershipIndex = membershipIndices(courseID: courseID, itemID: item.id).first,
              let relativePath = courseItemMemberships[membershipIndex].courseRelativePath, !relativePath.hasPrefix("/"), !relativePath.contains("\0") else { return nil }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }),
              let targetURL = item.url?.standardizedFileURL, CourseProjectPathPolicy.isSame(targetURL, targetURL.resolvingSymlinksInPath().standardizedFileURL) else { return nil }
        let membership = courseItemMemberships[membershipIndex]
        let entryURL = relativePath.split(separator: "/", omittingEmptySubsequences: true).reduce(rootURL) { $0.appendingPathComponent(String($1)) }.standardizedFileURL
        let (isShared, liveEntryIdentity, liveTargetIdentity): (Bool, ImportedFileIdentity, ImportedFileIdentity)
        switch item.storage {
        case .courseOwned(let ownerCourseID, _):
            guard ownerCourseID == courseID, CourseProjectPathPolicy.isSame(entryURL, targetURL), CourseProjectPathPolicy.contains(rootURL, targetURL, includingRoot: false), let identity = CourseProjectFileWorker.identity(at: entryURL) else { return nil }
            (isShared, liveEntryIdentity, liveTargetIdentity) = (false, identity, identity)
        case .common:
            guard CourseProjectFileWorker.symbolicLink(at: entryURL, pointsTo: targetURL), let entryIdentity = CourseProjectFileWorker.identity(at: entryURL), let targetIdentity = CourseProjectFileWorker.identity(at: targetURL) else { return nil }
            (isShared, liveEntryIdentity, liveTargetIdentity) = (true, entryIdentity, targetIdentity)
        case .bundledSample: return nil
        }
        if let entryIdentity = membership.entryIdentity, entryIdentity != liveEntryIdentity { WeiBeiLog.workspace.notice("agent_grant_entry_identity_refreshed") }
        if let targetIdentity = item.importedFileIdentity, liveTargetIdentity != targetIdentity { WeiBeiLog.workspace.notice("agent_grant_target_identity_refreshed") }
        return AgentFileGrant(courseID: courseID, courseTitle: courseTitle, rootURL: rootURL, rootIdentity: liveRootIdentity, entryURL: entryURL, entryIdentity: liveEntryIdentity, targetURL: targetURL, targetIdentity: liveTargetIdentity, relativePath: relativePath, isShared: isShared)
    }

    // MARK: - SelfCheck Helpers

    private func setSelfCheckCourseResumePoint(courseID: UUID, location: StudyLocation, chatID: UUID, noteItemID: String, savedAt: Date) {
        studyLocationsByCourseID[courseID.uuidString, default: [:]][location.itemID] = location
        courseResumePoints.removeAll { $0.courseID == courseID }
        courseResumePoints.append(CourseResumePoint(courseID: courseID, materialLocation: location, chatID: chatID, noteItemID: noteItemID, savedAt: savedAt))
    }

    private func runAgentHostToolForSelfCheck(courseID: UUID?, before: (() throws -> Void)? = nil, _ request: StudyAgentHostToolRequest) throws -> StudyAgentHostToolResult {
        let handler = try agentHostToolHandlerForSelfCheck(courseID: courseID)
        try before?()
        return try waitForCourseFileOperation { try await handler(request) }
    }

    func injectLegacyCourseMembershipForAgentSelfCheck(itemID: String, courseID: UUID) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        courseItemMemberships.append(CourseItemMembership(courseID: courseID, itemID: itemID))
    }

    func installCourseVisualForAgentSelfCheck(courseID: UUID, data: Data) throws -> StudyItem {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let root = courseRootURL(for: courseID) else { throw AgentConversationTargetError(message: "课程根目录不可用") }
        let relativePath = "文稿/课程图像.png", target = root.appendingPathComponent(relativePath)
        try data.write(to: target, options: [.atomic])
        guard let identity = CourseProjectFileWorker.identity(at: target) else { throw AgentConversationTargetError(message: "无法核验课程图像") }
        let item = StudyItem(id: "agent-visual:\(UUID().uuidString.lowercased())", title: "课程图像", subtitle: target.lastPathComponent, kind: .text, urlPath: target.path, importedFileIdentity: identity, isSample: false, storage: .courseOwned(ownerCourseID: courseID, relativePath: relativePath))
        importedItems.append(item)
        courseItemMemberships.append(CourseItemMembership(courseID: courseID, itemID: item.id, courseRelativePath: relativePath, entryIdentity: identity))
        courseDocumentSearchIndex.synchronize(allItems)
        return item
    }

    func installLegacyVisualForAgentSelfCheck(at url: URL, courseID: UUID) throws -> StudyItem {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let identity = CourseProjectFileWorker.identity(at: url) else { throw AgentConversationTargetError(message: "无法核验旧外部图像") }
        let item = StudyItem(id: "agent-legacy-visual:\(UUID().uuidString.lowercased())", title: url.deletingPathExtension().lastPathComponent, subtitle: url.lastPathComponent, kind: .text, urlPath: url.path, importedFileIdentity: identity, isSample: false, storage: .common(relativePath: ""))
        importedItems.append(item)
        courseItemMemberships.append(CourseItemMembership(courseID: courseID, itemID: item.id))
        return item
    }

    func setAgentNoteFixtureForSelfCheck(itemID: String, memoryText: String, diskText: String? = nil) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let index = itemIndex(withID: itemID), importedItems[index].isNotebookNote, let url = importedItems[index].url else { throw AgentConversationTargetError(message: "课程笔记样本不存在") }
        cancelPendingNotePersistence(for: itemID)
        pendingNotePersistenceByItemID.removeValue(forKey: itemID)
        if let diskText {
            try Data(diskText.utf8).write(to: url, options: [.atomic])
            guard let identity = CourseProjectFileWorker.identity(at: url) else { throw AgentConversationTargetError(message: "无法核验课程笔记样本") }
            let digest = Self.textDigest(diskText)
            (importedItems[index].importedFileIdentity, importedItems[index].contentDigest, noteBackingContentDigestsByItemID[itemID]) = (identity, digest, digest)
            for idx in courseItemMemberships.indices where courseItemMemberships[idx].itemID == itemID { courseItemMemberships[idx].entryIdentity = identity }
        }
        courseNoteLoadTasksByItemID.removeValue(forKey: itemID)?.cancel()
        setNoteDraft(nil, for: itemID)
        (loadedCourseNoteTextByItemID[itemID], activeNotebookItemID, noteText) = (memoryText, itemID, memoryText)
        courseDocumentSearchIndex.synchronize(allItems)
    }

    func installPortableCourseStateFixtureForSelfCheck(courseID: UUID, materialItemID: String, noteItemID: String, foreignCourseID: UUID, foreignItemID: String) throws -> (sessionID: UUID, memoryID: UUID, draft: String, firstMessageID: UUID) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard item(materialItemID, belongsTo: courseID), item(noteItemID, belongsTo: courseID), item(foreignItemID, belongsTo: foreignCourseID) else { throw AgentConversationTargetError(message: "可携带状态测试资料不完整") }
        let (sessionID, memoryID, foreignMemoryID, firstMessageID, now, draft) = (UUID(), UUID(), UUID(), UUID(), Date(), "# 可携带笔记\n\n尚未写回的课程草稿。")
        let courseRev = LearningMemoryRevisionRecord(revision: 1, kind: .progress, text: "已完成课程可携带状态测试。", evidence: "课程 Chat", origin: .agentInference, status: .active, sessionID: sessionID, messageID: firstMessageID, actor: .agent, recordedAt: now)
        learningMemoryStates = [
            ScopedLearningMemoryState(scope: .course(courseID), revision: 1, entries: [LearningMemoryEntry(id: memoryID, kind: .progress, text: "已完成课程可携带状态测试。", evidence: "课程 Chat", origin: .agentInference, sessionID: sessionID, messageID: firstMessageID, createdAt: now, updatedAt: now, revisions: [courseRev])]),
            ScopedLearningMemoryState(scope: .course(foreignCourseID), revision: 1, entries: [LearningMemoryEntry(id: foreignMemoryID, kind: .confusion, text: "另一门课程的记忆。", evidence: "另一门课程", origin: .userStatement, createdAt: now, updatedAt: now)]),
            ScopedLearningMemoryState(scope: .global, revision: 1, entries: [LearningMemoryEntry(kind: .preference, text: "全局偏好。", evidence: "全局 Chat", origin: .userStatement, createdAt: now, updatedAt: now)]),
        ]
        let firstReply = AgentMessage(id: firstMessageID, role: .assistant, text: "最早一条课程回答。", source: "课程 Chat", actions: [AgentReplyAction(kind: .writeNote, targetItemID: noteItemID, proposedMarkdown: "最早一条动作附件")], origin: AgentReplyOrigin(requestID: UUID(), chatID: sessionID, courseID: courseID), createdAt: now)
        var reply = AgentMessage(role: .assistant, text: "课程回答正文必须保留。", source: "课程 Chat", sources: [AgentReplySource(itemID: materialItemID, courseID: courseID, kind: .material, title: "本课程资料", label: "本课程资料", excerpt: "课程内证据"), AgentReplySource(itemID: foreignItemID, kind: .material, title: "另一门课程资料", label: "另一门课程资料", excerpt: "不应进入可携带状态")], actions: [AgentReplyAction(kind: .createRelation, targetItemID: noteItemID, sourceItemID: materialItemID), AgentReplyAction(kind: .writeNote, targetItemID: foreignItemID, proposedMarkdown: "不应进入可携带状态")], memoryUpdate: AgentReplyMemoryUpdate(memoryIDs: [memoryID, foreignMemoryID], summary: "只允许本课程记忆"), origin: AgentReplyOrigin(requestID: UUID(), chatID: sessionID, courseID: courseID), toolTrace: ["内部工具日志不得携带"], createdAt: now)
        reply.toolActivities = [.init(id: "private-call", name: "private-tool", state: .completed)]
        let longHistory = [firstReply] + (1..<500).map { AgentMessage(role: .user, text: "课程历史消息 \($0)", source: "课程 Chat", createdAt: now.addingTimeInterval(Double($0))) } + [reply]
        let courseSession = StudySession(id: sessionID, title: "可携带课程 Chat", messages: longHistory, summary: "验证课程状态投影。", courseID: courseID, focusItemIDs: [materialItemID, foreignItemID], materialItemID: materialItemID, createdAt: now, updatedAt: now)
        studySessions = [courseSession, StudySession(title: "另一门课程 Chat", courseID: foreignCourseID, focusItemIDs: [foreignItemID], materialItemID: foreignItemID, createdAt: now, updatedAt: now), StudySession(title: "全局 Chat", courseID: nil, createdAt: now, updatedAt: now)]
        (activeStudySessionID, messages, noteSourceLinks, pendingNoteWritesByItemID[noteItemID]) = (sessionID, courseSession.messages, [NoteSourceLink(noteItemID: noteItemID, sourceItemID: materialItemID, createdAt: now), NoteSourceLink(noteItemID: noteItemID, sourceItemID: foreignItemID, createdAt: now)], PendingNoteWriteState())
        setSelfCheckCourseResumePoint(courseID: courseID, location: StudyLocation(itemID: materialItemID, itemTitle: "本课程资料", locationID: "portable-location", locationTitle: "可携带位置", lastStudiedAt: now, visitCount: 2), chatID: sessionID, noteItemID: noteItemID, savedAt: now)
        setNoteDraft(draft, for: noteItemID)
        return (sessionID, memoryID, draft, firstMessageID)
    }

    func pendingPortableNoteDraftForSelfCheck(itemID: String) -> String? {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return notesByItemID[itemID]
    }
    func appendPortableCourseMessageForSelfCheck(courseID: UUID, text: String) throws -> UUID {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let sessionID = studySessions.first(where: { $0.relatedCourseIDs.contains(courseID) })?.id ?? activeStudySessionID,
              let sessionIndex = studySessionIndex(withID: sessionID) else { throw AgentConversationTargetError(message: "可携带状态测试缺少统一 Chat") }
        if !studySessions[sessionIndex].relatedCourseIDs.contains(courseID) { studySessions[sessionIndex].relatedCourseIDs = Self.sortedUUIDs(studySessions[sessionIndex].relatedCourseIDs + [courseID]) }
        let message = AgentMessage(role: .user, text: text, source: nil)
        studySessions[sessionIndex].messages.append(message)
        syncActiveMessages(sessionIndex: sessionIndex)
        dirtyPortableCourseIDs.insert(courseID)
        return message.id
    }
    func updatePortableCourseLearningForSelfCheck(courseID: UUID, materialItemID: String, noteItemID: String, memoryText: String, noteText: String, pageIndex: Int) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let item = item(withID: materialItemID), let session = studySessions.first(where: { $0.relatedCourseIDs.contains(courseID) }),
              let memoryIndex = learningMemoryStates.firstIndex(where: { $0.scope == .course(courseID) }) else { throw AgentConversationTargetError(message: "接管后的课程学习状态不完整") }
        let now = Date()
        learningMemoryStates[memoryIndex].revision &+= 1
        learningMemoryStates[memoryIndex].entries.append(LearningMemoryEntry(kind: .progress, text: memoryText, evidence: "接管后继续学习", origin: .agentInference, sessionID: session.id, createdAt: now, updatedAt: now))
        setSelfCheckCourseResumePoint(courseID: courseID, location: StudyLocation(itemID: materialItemID, itemTitle: item.title, locationID: "post-adoption-location", locationTitle: "接管后阅读位置", pageIndex: pageIndex, lastStudiedAt: now, visitCount: 3), chatID: session.id, noteItemID: noteItemID, savedAt: now)
        setNoteDraft(noteText, for: noteItemID)
        (loadedCourseNoteTextByItemID[noteItemID], pendingNoteWritesByItemID[noteItemID]) = (noteText, PendingNoteWriteState())
        dirtyPortableCourseIDs.insert(courseID)
    }
    func portableCourseLearningMatchesForSelfCheck(courseID: UUID, materialItemID: String, noteItemID: String, messageText: String, memoryText: String, noteText: String, pageIndex: Int) -> Bool {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        let hasMessage = studySessions.contains { $0.relatedCourseIDs.contains(courseID) && $0.messages.contains { $0.text == messageText } }
        let hasMemory = learningMemoryStates.first { $0.scope == .course(courseID) }?.entries.contains { $0.text == memoryText } == true
        let (location, resume) = (studyLocationsByCourseID[courseID.uuidString]?[materialItemID], courseResumePoints.first { $0.courseID == courseID })
        return hasMessage && hasMemory && location?.pageIndex == pageIndex && resume?.materialLocation?.pageIndex == pageIndex && resume?.noteItemID == noteItemID && pendingPortableNoteDraftForSelfCheck(itemID: noteItemID) == noteText
    }
    func setCourseReplyGeneratingForSelfCheck(courseID: UUID, generating: Bool) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let sIdx = studySessions.firstIndex(where: { $0.relatedCourseIDs.contains(courseID) }),
              let mIdx = studySessions[sIdx].messages.lastIndex(where: { $0.role == .assistant }) else { throw CoursePortableStateError.invalidChatScope }
        studySessions[sIdx].messages[mIdx].completionState = generating ? .generating : .completed
        syncActiveMessages(sessionIndex: sIdx)
    }
    func portableStateFlagsForSelfCheck(courseID: UUID) -> (dirty: Bool, blocked: Bool, oversized: Bool) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return (dirtyPortableCourseIDs.contains(courseID), blockedPortableCourseIDs.contains(courseID), oversizedPortableCourseIDs.contains(courseID))
    }
    func removeCourseMembershipForAgentSelfCheck(itemID: String, courseID: UUID) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        courseItemMemberships.removeAll { $0.courseID == courseID && $0.itemID == itemID }
    }
    func agentProjectScopeForSelfCheck(courseID: UUID?) throws -> StudyAgentProjectScope {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return makeAgentProjectAccessSnapshot(target: try makeAgentConversationTarget(sessionID: UUID(), courseID: courseID), onlyItemIDs: Set([selectedMaterialItem?.id, activeNoteItem?.id].compactMap { $0 })).scope
    }
    func agentHostToolHandlerForSelfCheck(courseID: UUID?) throws -> StudyAgentHostToolHandler {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return makeAgentHostToolHandler(target: try makeAgentConversationTarget(sessionID: UUID(), courseID: courseID), focusItemIDs: [])
    }
    func agentHostSearchForSelfCheck(courseID: UUID?, query: String, beforeSearch: (() throws -> Void)? = nil) throws -> StudyAgentHostToolResult { try runAgentHostToolForSelfCheck(courseID: courseID, before: beforeSearch, .workspaceSearch(query: query, scope: .library, scopeID: nil, cursor: nil, limit: 8)) }
    func agentHostMapForSelfCheck(courseID: UUID?, itemID: String? = nil, offset: Int = 0) throws -> StudyAgentHostToolResult { try runAgentHostToolForSelfCheck(courseID: courseID, .courseMap(scope: itemID == nil ? .library : .material, scopeID: itemID, name: nil, cursor: String(offset), limit: 40)) }
    func agentHostReadForSelfCheck(courseID: UUID?, itemID: String, location: String? = nil) throws -> StudyAgentHostToolResult { try runAgentHostToolForSelfCheck(courseID: courseID, .courseRead(itemID: itemID, page: nil, location: location, cursor: nil, maximumCharacters: 6_000)) }
#if DEBUG
    func capturedAgentRequestForSelfCheck(courseID: UUID, materialItemID: String, noteItemID: String, selectionItemID: String) throws -> StudyAgentRequest {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let session = createStudySession(courseID: courseID) else { throw AgentConversationTargetError(message: "无法创建课程自检 Chat") }
        selectedItemID = materialItemID
        openCourseNote(noteItemID)
        noteText = "LEGACY_NOTE_REQUEST_SECRET"
        guard activeNoteItem?.id == noteItemID else { throw AgentConversationTargetError(message: "自检没有建立当前笔记焦点") }
        let selection = SelectionContext(text: "LEGACY_SELECTION_REQUEST_SECRET", source: .document, ownerTitle: "旧外部选区", itemID: selectionItemID)
        (selectionAttachments, selectionContext) = ([], selection)
        addSelectionAttachment(selection)
        (agentDraft, sessionDrafts.textBySession[session.id], selfCheckCapturedAgentRequest, capturesAgentRequestForSelfCheck) = ("检查课程授权后的最终请求", "检查课程授权后的最终请求", nil, true)
        defer { capturesAgentRequestForSelfCheck = false }
        _ = askAgent(targetCourseID: courseID)
        let requestTask = agentRequestTask
        try waitForCourseFileOperation { await requestTask?.value }
        guard let captured = selfCheckCapturedAgentRequest else { throw AgentConversationTargetError(message: "没有捕获最终课程 Agent 请求：" + (workspaceSaveError ?? messages.last?.text ?? "没有可见失败原因")) }
        return captured
    }
#endif

    private func makeAgentHostToolHandler(target: AgentConversationTarget, focusItemIDs: Set<String>) -> StudyAgentHostToolHandler {
        let (preferredCourseID, capturedItemIDs) = (target.courseID?.uuidString.lowercased(), Set(importedItems.map(\.id)))
        var capturedConflictMemory = [String: String]()
        for itemID in noteEditorRecoveryConflictsByItemID.keys {
            if let note = item(withID: itemID), let text = agentToolNoteText(for: note) { capturedConflictMemory[itemID] = text }
        }
        let links = noteSourceLinks.filter { capturedItemIDs.contains($0.noteItemID) && capturedItemIDs.contains($0.sourceItemID) }
        let (title, searchIndex) = (target.courseID.flatMap { course(withID: $0)?.title } ?? ui("全部课程", "All Courses"), courseDocumentSearchIndex)
        return { [weak self] request in
            switch request {
            case .discussionSearch, .discussionRead:
                guard let self else { throw CancellationError() }
                return try await self.executeDiscussionTool(request, target: target, focusItemIDs: focusItemIDs)
            default: break
            }
            // Read the live draft only when a tool actually targets it. Never serialize
            // an unrelated editor before a conversation or during a library search.
            let draft: NoteEditorSnapshotReadyEvent?
            switch request {
            case .courseRead(let id, _, _, _, _), .workspaceSearch(_, .material, .some(let id), _, _):
                draft = capturedItemIDs.contains(id) ? try await self?.agentEditorDraft(for: id) : nil
            default: draft = nil
            }
            try Task.checkCancellation()
            let currentSources: [AgentHostToolSource] = if case .webOpen = request { [] } else {
                await MainActor.run { [weak self] () -> [AgentHostToolSource] in
                    guard let self else { return [] }
                    let (filterItemIDs, filterCourseID): (Set<String>, UUID?) = switch request {
                    case .courseRead(let itemID, _, _, _, _), .retryFailedPDFPages(let itemID): (capturedItemIDs.contains(itemID) ? [itemID] : [], nil)
                    case .courseMap(let scope, let scopeID, _, _, _), .workspaceSearch(_, let scope, let scopeID, _, _):
                        switch scope {
                        case .material: (scopeID.flatMap { capturedItemIDs.contains($0) ? [$0] : nil } ?? [], nil)
                        case .course: scopeID.flatMap(UUID.init(uuidString:)).map { (capturedItemIDs, $0) } ?? ([], nil)
                        case .library: (capturedItemIDs, nil)
                        }
                    case .discussionSearch, .discussionRead, .webOpen: ([], nil)
                    }
                    return self.makeAgentProjectAccessSnapshot(target: target, onlyItemIDs: filterItemIDs, onlyCourseID: filterCourseID).sources.map { raw in
                        var source = raw
                        if let draft, draft.documentID == source.item.id {
                            source.memoryText = draft.markdown
                            source.projectItem.sourceRevision = CourseDocumentSearchIndex.sourceRevision(forMarkdown: draft.markdown)
                            source.subtitle += self.ui(" · 编辑中的草稿", " · Current editor draft")
                        } else if self.noteEditorRecoveryConflictsByItemID[source.item.id] != nil, let markdown = capturedConflictMemory[source.item.id] {
                            source.memoryText = markdown
                        }
                        return source
                    }.sorted { l, r in
                        let (lFocus, rFocus) = (focusItemIDs.contains(l.item.id), focusItemIDs.contains(r.item.id))
                        if lFocus != rFocus { return lFocus }
                        let (lPref, rPref) = (preferredCourseID.map(l.courseIDs.contains) ?? false, preferredCourseID.map(r.courseIDs.contains) ?? false)
                        return lPref != rPref ? lPref : (l.title.localizedStandardCompare(r.title) == .orderedAscending)
                    }
                }
            }
            let task = Task.detached(priority: .userInitiated) { try await Self.executeAgentHostTool(request, title: title, sources: currentSources, links: links, searchIndex: searchIndex) }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
    }

    func makeLearningContext(target: AgentConversationTarget) -> StudyAgentLearningContext {
        let session = studySession(withID: target.sessionID).map { s in
            StudyAgentSessionSnapshot(id: s.id.uuidString.lowercased(), title: s.title, summary: s.summary, phase: s.flow.phase.rawValue, focusItemIDs: s.focusItemIDs.filter { item(withID: $0) != nil }, turnCount: s.displayedMessageCount)
        }
        let memories = learningMemoryContextScopes(courseID: target.courseID).flatMap(orderedLearningMemoryEntries(in:)).sorted { $0.updatedAt > $1.updatedAt }
        return StudyAgentLearningContext(memoryRevision: learningMemoryContextRevision(courseID: target.courseID), lastLocation: target.courseID.flatMap(lastStudyLocation(in:)), memories: memories, session: session)
    }

    private func makeCourseProfileContext(courseID: UUID?) -> StudyAgentCourseProfileContext {
        guard let courseID, let profile = courseKnowledgeProfiles.first(where: { $0.courseID == courseID }) else { return .empty }
        return StudyAgentCourseProfileContext(revision: profile.revision, entries: profile.entries.map { StudyAgentCourseProfileEntry(id: $0.id.uuidString.lowercased(), kind: $0.kind.rawValue, text: $0.text) })
    }
    func refreshCourseProfileContext(target: AgentConversationTarget) -> StudyAgentCourseProfileContext { makeCourseProfileContext(courseID: target.courseID) }

    private func lastStudyLocation(in courseID: UUID?) -> StudyLocation? {
        guard let courseID else { return lastStudyLocation }
        let itemIDs = Set(courseItems(in: courseID).map(\.id))
        return studyLocationsByItemID.values.filter { itemIDs.contains($0.itemID) }.max { $0.lastStudiedAt < $1.lastStudiedAt }
    }

    private func applyLearningUpdate(_ update: StudyAgentLearningUpdate, expectedContextRevision: String, expectedMemoryRevision: UInt64, expectedUserQuestion: String, target: AgentConversationTarget, messageID: UUID) -> NativeStorePersistReceipt {
        if let courseID = target.courseID, !isCourseAccessible(courseID) { return .rejected("目标课程已不存在，学习记忆未写入。") }
        guard update.contextRevision == expectedContextRevision else { return .rejected("本次写入请求已失效，学习记忆未写入。") }
        guard update.memoryRevision == expectedMemoryRevision, learningMemoryContextRevision(courseID: target.courseID) == expectedMemoryRevision else { return .rejected("学习记忆已变化，请重新读取后再更新。") }
        guard !update.entries.isEmpty || !update.resolutions.isEmpty else { return .rejected("没有需要保存的记忆内容。") }
        let (scopes, writeScope) = (learningMemoryContextScopes(courseID: target.courseID), learningMemoryScope(courseID: target.courseID))
        var entriesByScope = Dictionary(uniqueKeysWithValues: scopes.map { ($0, learningMemoryEntries(in: $0)) })
        func locatedMemory(_ id: UUID) -> (LearningMemoryScope, LearningMemoryEntry)? {
            scopes.lazy.compactMap { s in entriesByScope[s]?.first(where: { $0.id == id }).map { (s, $0) } }.first
        }
        var validatedEntries: [(proposal: StudyAgentMemoryUpdateEntry, memoryID: UUID?, scope: LearningMemoryScope, text: String, evidence: String)] = [], entryTargetIDs: Set<UUID> = []
        for proposal in update.entries {
            let (text, evidence) = (proposal.text.trimmingCharacters(in: .whitespacesAndNewlines), proposal.evidence.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !text.isEmpty, !evidence.isEmpty else { return .rejected("记忆内容和真实证据不能为空。") }
            let memoryID: UUID?
            switch Self.parseOptionalRecordID(proposal.memoryID) {
            case .omitted: memoryID = nil
            case .invalid: return .rejected("记忆编号无效，请从读取结果获取已有 memoryID；新建请省略。")
            case .id(let parsed):
                guard entryTargetIDs.insert(parsed).inserted, let located = locatedMemory(parsed), located.1.status == .active, located.0 == writeScope else {
                    return .rejected("目标记忆不存在、已解决、重复指定或不属于当前写入范围，请重新读取。")
                }
                memoryID = parsed
            }
            validatedEntries.append((proposal, memoryID, writeScope, text, String(evidence.prefix(400))))
        }
        var validatedResolutions: [(memoryID: UUID, scope: LearningMemoryScope, evidence: String)] = [], resolutionTargetIDs: Set<UUID> = []
        for proposal in update.resolutions {
            let evidence = proposal.evidence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let memoryID = UUID(uuidString: proposal.memoryID), resolutionTargetIDs.insert(memoryID).inserted,
                  let located = locatedMemory(memoryID), located.1.status == .active, [.goal, .confusion, .nextStep].contains(located.1.kind) else {
                return .rejected("要解决的目标必须是当前范围内有效的目标、困惑或下一步记录。")
            }
            guard !evidence.isEmpty else { return .rejected("解决记忆需要真实证据。") }
            validatedResolutions.append((memoryID, located.0, String(evidence.prefix(400))))
        }
        var sessionChanged = false, changedMemoryIDs: [UUID] = [], unchangedMemoryIDs: [UUID] = [], changedByScope: [LearningMemoryScope: Set<UUID>] = [:]
        let now = Date()
        func recordChanged(_ id: UUID, in scope: LearningMemoryScope) {
            if !changedMemoryIDs.contains(id) { changedMemoryIDs.append(id) }
            changedByScope[scope, default: []].insert(id)
        }
        for item in validatedEntries {
            if let memoryID = item.memoryID, let index = entriesByScope[item.scope, default: []].firstIndex(where: { $0.id == memoryID }) {
                let current = entriesByScope[item.scope, default: []][index]
                guard current.kind != item.proposal.kind || current.text != item.text || current.evidence != item.evidence || current.origin != item.proposal.origin else {
                    unchangedMemoryIDs.append(memoryID)
                    continue
                }
                var entry = entriesByScope[item.scope, default: []][index]
                (entry.kind, entry.text, entry.evidence, entry.origin, entry.sessionID, entry.messageID, entry.updatedAt) = (item.proposal.kind, item.text, item.evidence, item.proposal.origin, target.sessionID, messageID, now)
                entriesByScope[item.scope, default: []][index] = entry
                recordChanged(memoryID, in: item.scope)
            } else {
                let normalized = Self.normalizedMemoryText(item.text)
                if let existing = entriesByScope[item.scope, default: []].first(where: { $0.kind == item.proposal.kind && $0.status == .active && Self.normalizedMemoryText($0.text) == normalized }) {
                    unchangedMemoryIDs.append(existing.id)
                    continue
                }
                let entry = LearningMemoryEntry(kind: item.proposal.kind, text: item.text, evidence: item.evidence, origin: item.proposal.origin, sessionID: target.sessionID, messageID: messageID, createdAt: now, updatedAt: now)
                entriesByScope[item.scope, default: []].append(entry)
                recordChanged(entry.id, in: item.scope)
            }
        }
        for res in validatedResolutions {
            guard let index = entriesByScope[res.scope, default: []].firstIndex(where: { $0.id == res.memoryID }) else { continue }
            var entry = entriesByScope[res.scope, default: []][index]
            (entry.status, entry.resolvedAt, entry.resolutionEvidence, entry.sessionID, entry.messageID, entry.updatedAt) = (.resolved, now, res.evidence, target.sessionID, messageID, now)
            entriesByScope[res.scope, default: []][index] = entry
            recordChanged(res.memoryID, in: res.scope)
        }
        for (scope, memoryIDs) in changedByScope {
            let nextRevision = learningMemoryRevision(in: scope) &+ 1
            for memoryID in memoryIDs {
                if let index = entriesByScope[scope, default: []].firstIndex(where: { $0.id == memoryID }) {
                    Self.appendLearningMemoryRevision(to: &entriesByScope[scope, default: []][index], revision: nextRevision, actor: .agent, recordedAt: now)
                }
            }
            if let stateIndex = learningMemoryStateIndex(for: scope, createIfMissing: true) {
                (learningMemoryStates[stateIndex].entries, learningMemoryStates[stateIndex].revision) = (entriesByScope[scope, default: []], nextRevision)
            }
        }
        if let index = studySessionIndex(withID: target.sessionID) {
            if let summary = update.sessionSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty, studySessions[index].summary != summary { (studySessions[index].summary, sessionChanged) = (summary, true) }
            if !studySessions[index].flow.pinnedByUser, let phase = update.suggestedPhase, studySessions[index].flow.phase != phase { (studySessions[index].flow.phase, sessionChanged) = (phase, true) }
            if sessionChanged { studySessions[index].updatedAt = now }
        }
        let resultIDs = changedMemoryIDs + unchangedMemoryIDs.filter { !changedMemoryIDs.contains($0) }
        let appliedTexts = resultIDs.compactMap { id in scopes.lazy.compactMap { entriesByScope[$0]?.first(where: { $0.id == id })?.text }.first }
        let summary = appliedTexts.prefix(3).joined(separator: "；")
        let applied = AgentReplyMemoryUpdate(memoryIDs: resultIDs, summary: summary.isEmpty ? ui("学习进度已更新", "Study progress updated") : String(summary.prefix(300)), texts: appliedTexts)
        let unchanged = changedMemoryIDs.isEmpty && !sessionChanged
        return NativeStorePersistReceipt(status: unchanged ? .unchanged : .saved, message: unchanged ? "记忆已经存在，无需重复保存" : "已写入学习记忆", memoryUpdate: applied)
    }

    private static func appendLearningMemoryRevision(to entry: inout LearningMemoryEntry, revision: UInt64, actor: LearningMemoryRevisionActor, recordedAt: Date) {
        entry.revisions = (entry.revisions ?? []) + [LearningMemoryRevisionRecord(revision: revision, kind: entry.kind, text: entry.text, evidence: entry.evidence, origin: entry.origin, status: entry.status, sessionID: entry.sessionID, messageID: entry.messageID, resolutionEvidence: entry.resolutionEvidence, actor: actor, recordedAt: recordedAt)]
    }

    private func applyCourseProfileUpdate(_ update: StudyAgentCourseProfileUpdate, expectedContextRevision: String, expectedProfileRevision: UInt64, target: AgentConversationTarget) -> NativeStorePersistReceipt {
        guard let courseID = target.courseID, activeCourseRemovalTokens[courseID] == nil,
              let profileIndex = courseKnowledgeProfiles.firstIndex(where: { $0.courseID == courseID }) else { return .rejected("没有可更新的目标课程档案，请先选择课程。") }
        guard update.contextRevision == expectedContextRevision else { return .rejected("本次档案写入请求已失效。") }
        guard update.profileRevision == expectedProfileRevision, courseKnowledgeProfiles[profileIndex].revision == expectedProfileRevision else {
            return .rejected("课程档案已变化，请调用 weibei_read_learning_memory 重新读取后更新。")
        }
        var profile = courseKnowledgeProfiles[profileIndex]
        let existingIDs = Set(profile.entries.map(\.id)), removedIDs = Set(update.removedEntryIDs.compactMap(UUID.init(uuidString:)))
        guard removedIDs.count == update.removedEntryIDs.count, removedIDs.isSubset(of: existingIDs) else { return .rejected("要删除的档案条目不在当前课程，请重新读取。") }
        var targetIDs = Set<UUID>(), replacements: [(UUID?, CourseKnowledgeProfileEntry)] = []
        let now = Date()
        for proposal in update.entries {
            let entryID: UUID?
            switch Self.parseOptionalRecordID(proposal.entryID) {
            case .omitted: entryID = nil
            case .invalid: return .rejected("档案条目编号无效，请从读取结果获取 entryID。")
            case .id(let parsed): entryID = parsed
            }
            guard entryID.map({ existingIDs.contains($0) && targetIDs.insert($0).inserted && !removedIDs.contains($0) }) ?? true else { return .rejected("档案条目不存在、重复指定或同时被删除，请重新读取后更新。") }
            guard !proposal.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .rejected("档案内容不能为空。") }
            let existing = entryID.flatMap { id in profile.entries.first { $0.id == id } }
            let unchanged = existing?.text == proposal.text && existing?.kind == proposal.kind
            replacements.append((entryID, CourseKnowledgeProfileEntry(id: entryID ?? UUID(), kind: proposal.kind, text: proposal.text, createdAt: existing?.createdAt ?? now, updatedAt: unchanged ? existing!.updatedAt : now)))
        }
        profile.entries.removeAll { removedIDs.contains($0.id) }
        for (entryID, replacement) in replacements {
            if let entryID, let index = profile.entries.firstIndex(where: { $0.id == entryID }) { profile.entries[index] = replacement } else { profile.entries.append(replacement) }
        }
        let texts = replacements.map(\.1.text)
        let applied = AgentReplyProfileUpdate(entryIDs: replacements.map(\.1.id), summary: texts.prefix(3).joined(separator: "；"), texts: texts)
        guard profile.entries != courseKnowledgeProfiles[profileIndex].entries else { return NativeStorePersistReceipt(status: .unchanged, message: "课程档案没有变化，无需重复保存。", profileUpdate: applied) }
        (profile.revision, profile.updatedAt, courseKnowledgeProfiles[profileIndex]) = (profile.revision &+ 1, now, profile)
        dirtyPortableCourseIDs.insert(courseID)
        return NativeStorePersistReceipt(status: .saved, message: "已写入课程档案", profileUpdate: applied)
    }

    private enum OptionalRecordID { case omitted, invalid, id(UUID) }
    private static func parseOptionalRecordID(_ raw: String?) -> OptionalRecordID {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? .omitted : (UUID(uuidString: trimmed).map(OptionalRecordID.id) ?? .invalid)
    }

    private func finishNativeScopedPersistence(courseID: UUID?, requiresCourse: Bool, logCode: String, entityLabel: String, successReceipt: NativeStorePersistReceipt, rollback: () -> Void) async -> NativeStorePersistReceipt {
        let persisted = await persistWorkspaceNow()
        let portableOK = courseID.map { persistedWorkspaceCourseIDs.contains($0) && !dirtyPortableCourseIDs.contains($0) && !blockedPortableCourseIDs.contains($0) && !oversizedPortableCourseIDs.contains($0) } ?? !requiresCourse
        if persisted && portableOK { return successReceipt }
        rollback()
        if let courseID { dirtyPortableCourseIDs.insert(courseID) }
        let rollbackPersisted = await persistWorkspaceNow()
        WeiBeiLog.workspace.error("code=\(logCode, privacy: .public) course=\(courseID?.uuidString ?? "none", privacy: .private) rollback_persisted=\(rollbackPersisted, privacy: .public)")
        return NativeStorePersistReceipt(status: .failed, message: rollbackPersisted ? "魏碑没有写入这次\(entityLabel)，已恢复更新前的内容，同时发生的修改不受影响。请重试。" : "魏碑无法确认这次\(entityLabel)是否已经写入磁盘。魏碑里仍是更新前的内容；请先不要退出，然后重试。")
    }

    func persistNativeLearningUpdate(_ update: StudyAgentLearningUpdate, expectedContextRevision: String, expectedUserQuestion: String, target: AgentConversationTarget, messageID: UUID) async -> NativeStorePersistReceipt {
        let (previousStates, previousSession) = (learningMemoryStates, studySession(withID: target.sessionID))
        let receipt = applyLearningUpdate(update, expectedContextRevision: expectedContextRevision, expectedMemoryRevision: update.memoryRevision, expectedUserQuestion: expectedUserQuestion, target: target, messageID: messageID)
        guard receipt.status == .saved, let applied = receipt.memoryUpdate else { return receipt }
        let (appliedStates, appliedSession) = (learningMemoryStates, studySession(withID: target.sessionID))
        if let courseID = target.courseID { dirtyPortableCourseIDs.insert(courseID) }
        return await finishNativeScopedPersistence(courseID: target.courseID, requiresCourse: false, logCode: "native_learning_persist_failed", entityLabel: "学习记忆", successReceipt: NativeStorePersistReceipt(status: .saved, message: "已写入学习记忆", memoryUpdate: applied)) {
            var touchedScopes = Set<LearningMemoryScope>()
            for memoryID in applied.memoryIDs {
                guard let appliedState = appliedStates.first(where: { $0.entries.contains { $0.id == memoryID } }),
                      let appliedEntry = appliedState.entries.first(where: { $0.id == memoryID }) else { continue }
                touchedScopes.insert(appliedState.scope)
                guard let stateIdx = learningMemoryStates.firstIndex(where: { $0.scope == appliedState.scope }),
                      let entryIdx = learningMemoryStates[stateIdx].entries.firstIndex(where: { $0.id == memoryID }),
                      learningMemoryStates[stateIdx].entries[entryIdx] == appliedEntry else { continue }
                if let prev = previousStates.first(where: { $0.scope == appliedState.scope })?.entries.first(where: { $0.id == memoryID }) { learningMemoryStates[stateIdx].entries[entryIdx] = prev }
                else { learningMemoryStates[stateIdx].entries.remove(at: entryIdx) }
            }
            for scope in touchedScopes {
                guard let currentIdx = learningMemoryStates.firstIndex(where: { $0.scope == scope }),
                      let appliedState = appliedStates.first(where: { $0.scope == scope }), learningMemoryStates[currentIdx].revision == appliedState.revision else { continue }
                if let prev = previousStates.first(where: { $0.scope == scope }) { learningMemoryStates[currentIdx].revision = prev.revision }
                else if learningMemoryStates[currentIdx].entries.isEmpty { learningMemoryStates.remove(at: currentIdx) }
            }
            if let appliedSession, let previous = previousSession, let idx = studySessionIndex(withID: target.sessionID) {
                if appliedSession.summary != previous.summary, studySessions[idx].summary == appliedSession.summary { studySessions[idx].summary = previous.summary }
                if appliedSession.flow.phase != previous.flow.phase, studySessions[idx].flow.phase == appliedSession.flow.phase { studySessions[idx].flow.phase = previous.flow.phase }
                if appliedSession.updatedAt != previous.updatedAt, studySessions[idx].updatedAt == appliedSession.updatedAt { studySessions[idx].updatedAt = previous.updatedAt }
            }
        }
    }

    func persistNativeCourseProfileUpdate(_ update: StudyAgentCourseProfileUpdate, expectedContextRevision: String, target: AgentConversationTarget) async -> NativeStorePersistReceipt {
        let previousProfiles = courseKnowledgeProfiles
        let receipt = applyCourseProfileUpdate(update, expectedContextRevision: expectedContextRevision, expectedProfileRevision: update.profileRevision, target: target)
        guard receipt.status == .saved, let applied = receipt.profileUpdate else { return receipt }
        let appliedProfiles = courseKnowledgeProfiles
        return await finishNativeScopedPersistence(courseID: target.courseID, requiresCourse: true, logCode: "native_course_profile_persist_failed", entityLabel: "课程档案", successReceipt: NativeStorePersistReceipt(status: .saved, message: "已写入课程档案", profileUpdate: applied)) {
            guard let courseID = target.courseID, let appliedProfile = appliedProfiles.first(where: { $0.courseID == courseID }),
                  let currentIndex = courseKnowledgeProfiles.firstIndex(where: { $0.courseID == courseID }),
                  let previousProfile = previousProfiles.first(where: { $0.courseID == courseID }) else { return }
            if courseKnowledgeProfiles[currentIndex] == appliedProfile { return courseKnowledgeProfiles[currentIndex] = previousProfile }
            for entryID in Set(applied.entryIDs).union(update.removedEntryIDs.compactMap(UUID.init(uuidString:))) {
                let (appliedEntry, currentEntryIdx) = (appliedProfile.entries.first { $0.id == entryID }, courseKnowledgeProfiles[currentIndex].entries.firstIndex { $0.id == entryID })
                if let currentEntryIdx { guard let appliedEntry, courseKnowledgeProfiles[currentIndex].entries[currentEntryIdx] == appliedEntry else { continue } }
                else { guard appliedEntry == nil else { continue } }
                if let previousEntry = previousProfile.entries.first(where: { $0.id == entryID }) {
                    if let currentEntryIdx { courseKnowledgeProfiles[currentIndex].entries[currentEntryIdx] = previousEntry }
                    else { courseKnowledgeProfiles[currentIndex].entries.append(previousEntry) }
                } else if let currentEntryIdx { courseKnowledgeProfiles[currentIndex].entries.remove(at: currentEntryIdx) }
            }
        }
    }

    private func learningMemoryLocation(_ memoryID: UUID, in scope: LearningMemoryScope) -> (stateIndex: Int, entryIndex: Int)? {
        guard scope.courseID.map({ activeCourseRemovalTokens[$0] == nil }) ?? true,
              let stateIndex = learningMemoryStateIndex(for: scope, createIfMissing: false),
              let entryIndex = learningMemoryStates[stateIndex].entries.firstIndex(where: { $0.id == memoryID }) else { return nil }
        return (stateIndex, entryIndex)
    }

    private func mutateLearningMemoryEntry(at loc: (stateIndex: Int, entryIndex: Int), _ mutate: (inout LearningMemoryEntry, Date) -> Void) {
        let (now, revision) = (Date(), learningMemoryStates[loc.stateIndex].revision &+ 1)
        var entry = learningMemoryStates[loc.stateIndex].entries[loc.entryIndex]
        mutate(&entry, now)
        entry.updatedAt = now
        Self.appendLearningMemoryRevision(to: &entry, revision: revision, actor: .user, recordedAt: now)
        (learningMemoryStates[loc.stateIndex].entries[loc.entryIndex], learningMemoryStates[loc.stateIndex].revision) = (entry, revision)
        invalidateAgentContext()
    }

    @discardableResult
    func saveCourseConcept(_ entry: CourseKnowledgeProfileEntry?, text: String?, in courseID: UUID) async -> Bool {
        guard course(withID: courseID) != nil, activeCourseRemovalTokens[courseID] == nil,
              let p = courseKnowledgeProfiles.firstIndex(where: { $0.courseID == courseID }) else { return false }
        let previous = courseKnowledgeProfiles[p]
        var profile = previous
        let value = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value?.isEmpty != true else { return false }
        if let entry {
            guard let i = profile.entries.firstIndex(of: entry) else {
                showImportantOperationError(ui("知识点已变化，请重新查看后再编辑。", "This concept changed. Review it and edit again."))
                return false
            }
            if let value {
                profile.entries[i].text = value
                profile.entries[i].updatedAt = Date()
            } else { profile.entries.remove(at: i) }
        } else if let value {
            if profile.entries.contains(where: { $0.text == value }) { return true }
            profile.entries.append(CourseKnowledgeProfileEntry(kind: .concept, text: value))
        } else { return false }
        profile.revision &+= 1
        profile.updatedAt = Date()
        objectWillChange.send()
        courseKnowledgeProfiles[p] = profile
        return await persistManualStudyChange(courseID) {
            guard let index = self.courseKnowledgeProfiles.firstIndex(of: profile) else { return }
            self.objectWillChange.send()
            self.courseKnowledgeProfiles[index] = previous
        }
    }

    func addLearningGoal(_ raw: String, in courseID: UUID) async -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = LearningMemoryScope.course(courseID)
        guard !text.isEmpty, course(withID: courseID) != nil, activeCourseRemovalTokens[courseID] == nil,
              let i = learningMemoryStateIndex(for: scope, createIfMissing: true) else { return false }
        let previous = learningMemoryStates[i]
        if previous.entries.contains(where: { $0.kind == .goal && $0.status == .active && $0.text == text }) { return true }
        var entry = LearningMemoryEntry(kind: .goal, text: text, evidence: ui("手动添加", "Added manually"), origin: .userStatement)
        var state = previous
        state.revision &+= 1
        Self.appendLearningMemoryRevision(to: &entry, revision: state.revision, actor: .user, recordedAt: Date())
        state.entries.append(entry)
        learningMemoryStates[i] = state
        return await persistManualStudyChange(courseID) {
            if let index = self.learningMemoryStates.firstIndex(of: state) { self.learningMemoryStates[index] = previous }
        }
    }

    private func persistManualStudyChange(_ courseID: UUID, rollback: () -> Void) async -> Bool {
        dirtyPortableCourseIDs.insert(courseID)
        invalidateAgentContext()
        let result = await finishNativeScopedPersistence(courseID: courseID, requiresCourse: true,
            logCode: "manual_study_change_failed", entityLabel: "学习记录",
            successReceipt: NativeStorePersistReceipt(status: .saved, message: ""), rollback: rollback)
        if result.status != .saved { showImportantOperationError(result.message) }
        return result.status == .saved
    }

    func updateLearningMemory(_ memoryID: UUID, in scope: LearningMemoryScope, kind: LearningMemoryKind, text rawText: String) async -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let loc = learningMemoryLocation(memoryID, in: scope) else { return false }
        let entry = learningMemoryStates[loc.stateIndex].entries[loc.entryIndex]
        guard entry.kind != kind || entry.text != text else { return workspaceSaveError == nil ? true : await retryWorkspaceSave() }
        mutateLearningMemoryEntry(at: loc) { e, _ in (e.kind, e.text, e.evidence, e.origin, e.sessionID, e.messageID) = (kind, text, "[用户：界面修改]", .userStatement, nil, nil) }
        return await flushPendingWorkspaceSaveAsync()
    }

    func resolveLearningMemory(_ memoryID: UUID, in scope: LearningMemoryScope) { setLearningMemoryStatus(memoryID, in: scope, status: .resolved, resolutionEvidence: "[用户：界面确认]") }
    func restoreLearningMemory(_ memoryID: UUID, in scope: LearningMemoryScope) { setLearningMemoryStatus(memoryID, in: scope, status: .active, resolutionEvidence: nil) }

    @discardableResult func deleteLearningMemory(_ memoryID: UUID, in scope: LearningMemoryScope) async -> Bool {
        guard let loc = learningMemoryLocation(memoryID, in: scope) else { return false }
        let (previousState, previousContextRevision) = (learningMemoryStates[loc.stateIndex], agentContextRevision)
        learningMemoryStates[loc.stateIndex].entries.remove(at: loc.entryIndex)
        learningMemoryStates[loc.stateIndex].revision &+= 1
        let deletedState = learningMemoryStates[loc.stateIndex]
        invalidateAgentContext()
        guard await flushPendingWorkspaceSaveAsync() else {
            // The course may have moved or been edited while waiting for disk.
            let rollbackIndex = learningMemoryStates.firstIndex(of: deletedState)
            if let rollbackIndex {
                learningMemoryStates[rollbackIndex] = previousState
                if agentContextRevision == previousContextRevision &+ 1 { agentContextRevision = previousContextRevision }
            }
            let rollbackApplied = rollbackIndex != nil
            let verified = rollbackApplied ? await flushPendingWorkspaceSaveAsync() : false
            if !verified {
                WeiBeiLog.workspace.error("code=learning_memory_delete_rollback_unverified scope=\(String(describing: scope), privacy: .private) memory=\(memoryID.uuidString, privacy: .private) rollback_applied=\(rollbackApplied, privacy: .public)")
            }
            return false
        }
        return true
    }

    private func setLearningMemoryStatus(_ memoryID: UUID, in scope: LearningMemoryScope, status: LearningMemoryStatus, resolutionEvidence: String?) {
        guard let loc = learningMemoryLocation(memoryID, in: scope), learningMemoryStates[loc.stateIndex].entries[loc.entryIndex].status != status else { return }
        mutateLearningMemoryEntry(at: loc) { e, now in (e.status, e.resolvedAt, e.resolutionEvidence) = (status, status == .resolved ? now : nil, resolutionEvidence) }
        save()
    }

    private static func normalizedMemoryText(_ text: String) -> String { text.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).joined() }

    func askSelection() {
        if let selectionContext {
            withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
                (floatingSelectionPrompt, selectionChatError) = (selectionContext.label(language: interfaceLanguage), nil)
                do { activeSelectionAskThreadID = try beginOrReuseSelectionAskThread(for: selectionContext).id }
                catch { (activeSelectionAskThreadID, selectionChatError) = (nil, error.localizedDescription) }
                (agentSurface, keepFloatingSelectionForAnswer, focusedPane) = (.selectionFloat, true, .agent)
                focusRequest += 1
            }
        } else {
            withAnimation(WeiBeiMotion.layout) {
                agentDraft = ui("请根据\(agentPromptScope)，帮我梳理重点和可追问的问题。", "Use \(agentPromptScope) to summarize key points and follow-up questions.")
                focus(.agent)
            }
        }
    }

    func routeSelectionToConversation(_ selection: SelectionContext? = nil) {
        let context = selection ?? selectionContext
        withAnimation(WeiBeiMotion.visibility(false)) {
            if let context {
                addSelectionAttachment(context)
                floatingSelectionPrompt = context.label(language: interfaceLanguage)
            }
            if !keepFloatingSelectionForAnswer {
                if agentSurface == .selectionFloat { agentSurface = .hidden }
                selectionAnchor = nil
            }
            focusedPane = .agent
            focusRequest += 1
        }
    }

    func openSelectionAskThread(_ threadID: UUID, anchor: SelectionPopoverAnchor? = nil, revealMessageID: UUID? = nil) {
        guard let thread = selectionAskThread(withID: threadID) else { return }
        (selectionChatError, selectionChatRevealMessageID) = (nil, revealMessageID)
        do { try ensureSelectionChat(thread) } catch { selectionChatError = error.localizedDescription }
        withTransaction(Transaction(animation: nil)) {
            (activeSelectionAskThreadID, floatingSelectionPrompt, keepFloatingSelectionForAnswer, agentSurface) = (thread.id, thread.ownerTitle, true, .selectionFloat)
            if let anchor { selectionAnchor = anchor }
            selectionContext = SelectionContext(id: thread.id, text: thread.selectionText, source: thread.source, ownerTitle: thread.ownerTitle, itemID: thread.itemID, isEditable: thread.source == .note, documentAnchor: thread.documentAnchor)
        }
    }

    @discardableResult func beginOrReuseSelectionAskThread(for selection: SelectionContext) throws -> SelectionAskThread {
        let (parentID, normalized) = (showAgent ? activeStudySessionID : nil, SelectionAttachmentMerge.normalized(selection.text))
        let itemID = selection.itemID ?? (selection.source == .note ? activeNotebookItemID : selectedItemID)
        if let index = selectionAskThreads.firstIndex(where: {
            $0.source == selection.source && $0.itemID == itemID && $0.parentSessionID == parentID && $0.normalizedText == normalized
                && (selection.documentAnchor != nil && $0.documentAnchor != nil ? selection.documentAnchor!.matches($0.documentAnchor) : !normalized.isEmpty)
        }) {
            try ensureSelectionChat(selectionAskThreads[index])
            (selectionAskThreads[index].updatedAt, selectionAskThreads[index].itemID, selectionAskThreads[index].documentAnchor) = (Date(), selectionAskThreads[index].itemID ?? itemID, selectionAskThreads[index].documentAnchor ?? selection.documentAnchor)
            save()
            return selectionAskThreads[index]
        }
        var thread = SelectionAskThread(selectionText: selection.text, source: selection.source, ownerTitle: selection.ownerTitle, itemID: itemID, documentAnchor: selection.documentAnchor)
        thread.parentSessionID = parentID
        try ensureSelectionChat(thread)
        selectionAskThreads.insert(thread, at: 0)
        save()
        return thread
    }
    func selectionAskThreads(forItemID itemID: String?) -> [SelectionAskThread] { itemID.map { id in selectionAskThreads.filter { $0.itemID == id } } ?? selectionAskThreads }
    func markedSelectionAskThreads(forItemID itemID: String?) -> [SelectionAskThread] { selectionAskThreads(forItemID: itemID).filter { !$0.messageIDs.isEmpty } }
    func deleteSelectionAskThread(_ id: UUID) {
        guard let thread = selectionAskThread(withID: id) else { return }
        let session = thread.parentSessionID != id ? studySession(withID: id) : nil
        if session != nil { deleteStudySession(id) } else {
            selectionAskThreads.removeAll { $0.id == id }
            if activeSelectionAskThreadID == id { dismissFloatingSelectionAgent() }
            save()
        }
        armDeletionUndo(.selectionAsk(thread: thread, session: session))
    }
    private func dispatchNoteCommand(_ kind: NoteEditorCommand.Kind, markdown: String) {
        noteEditorCommand = NoteEditorCommand(kind: kind, markdown: markdown)
        focus(.notes)
    }
    func appendSelectionToNote() { if let s = selectionContext { dispatchNoteCommand(.insertMarkdown, markdown: "\n\(quotedReferenceBlock(text: s.text, sourceTitle: s.ownerTitle))") } }
    func applyLastAgentAnswerToNote() { if let c = lastAgentAnswerContentForCurrentNote() { dispatchNoteCommand(.insertMarkdown, markdown: "\n\n\(noteBlockForAgentAnswer(c))") } }
    func replaceSelectionWithLastAgentAnswer() { if selectionContext?.isReplaceableNoteSelection == true, let c = lastAgentAnswerContentForCurrentNote() { dispatchNoteCommand(.replaceSelection, markdown: c) } }
    func applyAgentPatchToEditor() { if let c = lastAgentAnswerContentForCurrentNote() { dispatchNoteCommand(.applyAgentPatch, markdown: "\n\(noteBlockForAgentAnswer(c))") } }
    /// 发送和停止分开。回车换行，发送快捷键由当前编辑器处理，停止只走 `cancelAgentRequest(in:)`。
    func submitAgentDraft(targetCourseID: UUID? = nil, sessionID: UUID? = nil) {
        guard let id = sessionID ?? activeStudySessionID,
              id == activeStudySessionID || (id == activeSelectionAskThreadID && selectionAskThread(withID: id) != nil),
              !isAgentRunning(in: id), agentRuns[id]?.isStoppingAgent != true,
              !composerDraft(for: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        askAgent(replayingSelections: selectionAskThread(withID: id).map { [selectionChatContext($0)] }, targetCourseID: targetCourseID, targetSessionID: id)
    }
    @discardableResult func askAgent(reusingLastUserMessage: Bool = false, replayingSelections: [SelectionContext]? = nil, targetCourseID: UUID? = nil, visibleQuestionOverride: String? = nil, questionOverride: String? = nil, targetSessionID: UUID? = nil) -> String? {
        let id = targetSessionID ?? activeStudySessionID, existingRun = id.flatMap { agentRuns[$0] }
        let question = (questionOverride ?? composerDraft(for: id)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard existingRun?.agentRequestTask == nil, existingRun?.isStoppingAgent != true, existingRun?.isAskingAgent != true, !question.isEmpty else { return ui("当前无法提交这条回答。", "This response cannot be submitted right now.") }
        func reject(_ reason: String) -> String {
            showImportantOperationError(reason)
            return reason
        }
        let selectedModel: String
        do { selectedModel = try Self.explicitAgentModel(modelName, language: interfaceLanguage) } catch {
            return reject(Self.userFacingAgentFailureDetail(for: error) ?? ui("尚未选择模型。请到设置中选择，或手动输入模型 ID 后重试。", "No model is selected. Choose one in Settings, or enter a model ID manually, then try again."))
        }
        if agentProviderID == .azureOpenAI, !AgentProviderReadiness.hasActiveAPICredential(for: self) {
            return reject(ui("当前 Azure 服务地址没有与之绑定的密钥。请在设置中为这个地址重新输入 API Key。", "The current Azure service URL has no key bound to it. Re-enter the API key for this URL in Settings."))
        }
        let target: AgentConversationTarget
        do {
            if reusingLastUserMessage, let id { target = try makeAgentConversationTarget(sessionID: id, courseID: targetCourseID) }
            else if let id, id != activeStudySessionID {
                guard let thread = selectionAskThread(withID: id) else { throw AgentConversationTargetError(message: "提问会话已不存在") }
                try ensureSelectionChat(thread)
                target = try makeAgentConversationTarget(sessionID: id, courseID: thread.itemID.flatMap { courseMembershipIndex.courseIDs(for: $0).first })
            } else if targetCourseID != nil, let session = activeStudySession { target = try makeAgentConversationTarget(sessionID: session.id, courseID: targetCourseID) }
            else {
                guard let session = activeStudySession else { throw AgentConversationTargetError(message: ui("当前 Chat 尚未准备完成，请重新打开后再试。", "The current Chat is not ready. Reopen it and try again.")) }
                let focusedCourseIDs = Set((currentAgentSelections().compactMap(\.itemID) + [selectedMaterialItem?.id, activeNoteItem?.id].compactMap { $0 }).flatMap { courseMembershipIndex.courseIDs(for: $0) })
                let focusCourseID = activeCourseID.flatMap { focusedCourseIDs.contains($0) ? $0 : nil } ?? Self.sortedUUIDs(focusedCourseIDs).first ?? activeCourseID.flatMap { course(withID: $0) != nil ? $0 : nil }
                target = try makeAgentConversationTarget(sessionID: session.id, courseID: focusCourseID)
            }
        } catch {
            let reason = Self.userFacingAgentFailureDetail(for: error) ?? ui("魏碑无法准备这次回答。", "WeiBei could not prepare this response.")
            recordAgentTargetFailure(question: question, error: error, appendUserMessage: !reusingLastUserMessage, targetCourseID: targetCourseID, visibleQuestion: visibleQuestionOverride, preserveComposerDraft: questionOverride != nil, targetSessionID: id)
            return reason
        }
        let run = AgentConversationRun(chatID: target.sessionID)
        (run.sessionLedger, run.selectionThreadID, run.courseID, run.authMethod, run.credentialProviderID, run.baseURL, run.modelName) = (agentRuns[target.sessionID]?.sessionLedger, selectionAskThread(withID: target.sessionID)?.id, target.courseID, agentAuthMethod, (try? AgentProviderEndpoint(provider: agentProviderID, baseURL: agentBaseURL))?.credentialProviderID, agentBaseURL, selectedModel)
        discardComposerPrediction(in: target.sessionID)
        (agentRuns[target.sessionID], freshlyCreatedEmptyStudySessionID) = (run, nil)
        objectWillChange.send()
        run.agentRequestTask = AgentConversationExecution.$run.withValue(run) { prepareAgentRequest(target: target, reusingLastUserMessage: reusingLastUserMessage, replayingSelections: replayingSelections, visibleQuestionOverride: visibleQuestionOverride, questionOverride: questionOverride, submittedQuestion: question) }
        return nil
    }

    private func makeAgentConversationTarget(sessionID: UUID, courseID: UUID?) throws -> AgentConversationTarget {
        if let courseID, !isCourseAccessible(courseID) { throw AgentConversationTargetError(message: ui("这门课程已经不存在，魏碑没有把问题发到其他范围。", "This course no longer exists. WeiBei did not send the question to another scope.")) }
        let chatsRoot = workspaceDirectory.appendingPathComponent("AgentRuntime/Chats", isDirectory: true)
        let runtimeDirectory = chatsRoot.appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
        do {
            try WeiBeiAgentDataPaths.ensureOwnedDirectory(chatsRoot, inside: workspaceDirectory)
            try WeiBeiAgentDataPaths.ensureOwnedDirectory(runtimeDirectory, inside: workspaceDirectory)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtimeDirectory.path)
        } catch { WeiBeiLog.workspace.error("code=agent_chat_directory_unavailable underlying=\(WeiBeiLog.code(error), privacy: .public)") }
        var verifiedRoot: URL?, verifiedIdentity: ImportedFileIdentity?
        if let courseID, let expectedIdentity = course(withID: courseID)?.sourceRootIdentity, let root = courseRootURL(for: courseID),
           let resolvedRoot = try? CourseProjectPathPolicy.existingDirectory(root), importedFileIdentityResolver(resolvedRoot) == expectedIdentity { (verifiedRoot, verifiedIdentity) = (resolvedRoot, expectedIdentity) }
        return AgentConversationTarget(sessionID: sessionID, workingDirectory: runtimeDirectory, courseID: courseID, courseRootURL: verifiedRoot, courseRootIdentity: verifiedIdentity)
    }

    private func validateAgentConversationTarget(_ target: AgentConversationTarget, mustBeActive: Bool) throws {
        guard studySession(withID: target.sessionID) != nil, (!mustBeActive || activeStudySessionID == target.sessionID || (activeSelectionAskThreadID == target.sessionID && agentSurface == .selectionFloat)) else {
            throw AgentConversationTargetError(message: ui(mustBeActive ? "发送前 Chat 已经切换，这条问题没有发到其他 Chat。" : "原 Chat 已不存在，这条回答没有写到其他 Chat。", mustBeActive ? "The Chat changed before sending. This question was not sent to another Chat." : "The original Chat no longer exists. This reply was not written to another Chat."))
        }
        if let courseID = target.courseID, !isCourseAccessible(courseID) {
            throw AgentConversationTargetError(message: ui("原课程已不存在，这条回答没有写到其他课程。", "The original course no longer exists. This reply was not written to another course."))
        }
    }

    private func recordAgentTargetFailure(question: String, error: Error, appendUserMessage: Bool = true, targetCourseID: UUID? = nil, visibleQuestion: String? = nil, preserveComposerDraft: Bool = false, targetSessionID: UUID? = nil) {
        if targetSessionID == nil, activeStudySession == nil { ensureActiveStudySession() }
        guard let sessionID = targetSessionID ?? activeStudySessionID, let session = studySession(withID: sessionID) else { return }
        let thread = selectionAskThread(withID: session.id), run = AgentConversationRun(chatID: session.id)
        run.selectionThreadID = thread?.id
        AgentConversationExecution.$run.withValue(run) {
            let sourceTitle = thread?.ownerTitle ?? agentMessageSourceTitle
            if session.id == activeStudySessionID { (lastAgentFailureKind, lastFailedAgentQuestion) = (.generic, question) }
            if !preserveComposerDraft { restoreComposerDraftIfEmpty(question, for: session.id) }
            focusedPane = .agent
            if appendUserMessage { appendAgentMessage(AgentMessage(role: .user, text: visibleQuestion ?? question, source: sourceTitle)) }
            appendAgentMessage(AgentMessage(role: .assistant, text: AgentFailureKind.generic.userMessage(language: interfaceLanguage, userFacingDetail: Self.userFacingAgentFailureDetail(for: error), draftPreserved: true), source: sourceTitle, completionState: .interrupted, origin: AgentReplyOrigin(requestID: UUID(), chatID: session.id, courseID: targetCourseID ?? session.courseID), failureKind: .generic, retryQuestion: question))
        }
        // This also runs inside the async send path. Waiting on the main run
        // loop here prevents the save task itself and the error UI from running.
        _ = startImmediateWorkspaceSave()
    }

    private func currentVisualAssetsForAgent(access: AgentProjectAccessSnapshot, selectedItem: StudyItem?) async -> [StudyAgentVisualAsset] {
        let mediaTypes = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "webp": "image/webp"]
        guard let item = selectedItem, let source = access.sources.first(where: { $0.item.id == item.id }), Self.agentHostToolSourceIsValid(source),
              let sourceURL = source.grants.first(where: Self.agentFileGrantIsValid)?.targetURL ?? source.item.url,
              let mediaType = mediaTypes[sourceURL.pathExtension.lowercased()] else { return [] }
        let searchIndex = courseDocumentSearchIndex
        let snapshot = await Task.detached(priority: .userInitiated) { searchIndex.verifiedSnapshot(of: source.item, maximumBytes: 6_000_000) }.value
        guard let snapshot, Self.agentHostToolSourceIsValid(source) else {
            if let snapshot { try? FileManager.default.removeItem(at: snapshot) }
            return []
        }
        return [StudyAgentVisualAsset(id: item.id, filePath: snapshot.path, mediaType: mediaType)]
    }

    private func applyCompletedAgentReply(_ reply: StudyAgentReply, messageID: UUID?, previousReply: AgentMessage?, question: String, target: AgentConversationTarget, requestWorkspaceRevision: UInt64) {
        if activeStudySessionID == target.sessionID { lastAgentReplyContextRevision = requestWorkspaceRevision }
        let sources = reply.sources
        if let messageID {
            let visibleContentBlocks = currentAgentVisualizationBlocks(reply.contentBlocks)
            latestAgentStreamingText = reply.text
            _ = updateAgentMessage(messageID, in: target.sessionID) { ($0.text, $0.contentBlocks, $0.completionState, $0.sources, $0.failureKind, $0.retryQuestion, $0.toolTrace) = (reply.text, visibleContentBlocks, .completed, sources, nil, nil, reply.toolTrace) }
            if agentStreaming.isDisplaying(messageID) {
                agentStreamingDisplayPump.finish(cumulativeText: reply.text)
            }
            if reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, visibleContentBlocks.isEmpty, reply.toolTrace.isEmpty,
               let message = sessionMessage(id: messageID, in: target.sessionID), message.toolActivities.isEmpty, message.actions.isEmpty, message.memoryUpdate == nil, message.profileUpdate == nil {
                // A6: 模型返回空内容时保留一条可重试的中断消息；重新生成收到空回复则恢复原回答（与 A3 同一处）。
                _ = updateAgentMessage(messageID, in: target.sessionID) {
                    ($0.text, $0.completionState, $0.failureKind, $0.retryQuestion) = (previousReply?.text ?? ui("模型没有返回内容", "The model returned no content"), .interrupted, .emptyReply, question)
                    if let previousReply { $0.contentBlocks = previousReply.contentBlocks }
                }
            }
        }
        associateStudySession(target.sessionID, with: sources.compactMap(\.courseID))
        associateStudySession(target.sessionID, with: agentContextCourseIDs(for: sources.compactMap(\.itemID), targetCourseID: target.courseID))
        associateStudySession(target.sessionID, with: agentContextCourseIDs(for: reply.readItemIDs, targetCourseID: target.courseID))
    }

    private func handleAgentRequestFailure(_ error: Error, requestID: UUID, target: AgentConversationTarget, replyMessageID: UUID?, previousReply: AgentMessage?, didAppendUserMessage: Bool, didStartModelRequest: Bool, requestProvider: AgentProviderID, requestAuthMethod: AgentAuthMethod, question: String, visibleQuestionOverride: String?, questionOverride: String?, sourceTitle: String?, sentQuotes: [ConversationQuoteAttachment]) async {
        guard activeAgentRequestID == requestID else { return }
        if !didAppendUserMessage { appendAgentMessage(AgentMessage(role: .user, text: visibleQuestionOverride ?? question, source: sourceTitle)) }
        let kind = AgentFailureKind.classify(error), userStopped = agentRuns[target.sessionID]?.isStoppingAgent == true
        if didStartModelRequest { agentAuthenticationStatus.recordFailure(kind, provider: requestProvider, authMethod: requestAuthMethod) }
        if questionOverride == nil, !userStopped { restoreComposerDraftIfEmpty(question, for: target.sessionID, quotes: sentQuotes) }
        if activeStudySessionID == target.sessionID { (focusedPane, lastAgentFailureKind, lastFailedAgentQuestion) = (.agent, kind, question) }
        let failureText = Self.agentFailureMessage(for: error, kind: kind, language: interfaceLanguage)
        if let replyMessageID { interruptAgentReply(requestID: requestID, messageID: replyMessageID, chatID: target.sessionID, kind: kind, fallbackText: failureText, restoreDraft: questionOverride == nil && !userStopped) }
        else if let previousReply { _ = updateAgentMessage(previousReply.id, in: target.sessionID) { ($0.completionState, $0.failureKind, $0.retryQuestion) = (.interrupted, kind, question) } }
        else { appendAgentMessage(AgentMessage(role: .assistant, text: failureText, source: sourceTitle, completionState: .interrupted, origin: AgentReplyOrigin(requestID: requestID, chatID: target.sessionID, courseID: target.courseID), failureKind: kind, retryQuestion: question)) }
        _ = await flushPendingWorkspaceSaveAsync()
    }

    private func prepareAgentRequest(target: AgentConversationTarget, reusingLastUserMessage: Bool = false, replayingSelections: [SelectionContext]? = nil, visibleQuestionOverride: String? = nil, questionOverride: String? = nil, submittedQuestion: String) -> Task<Void, Never>? {
        let question = submittedQuestion
        guard !Task.isCancelled, !question.isEmpty, !isAskingAgent else { return nil }
        let isFloating = selectionAskThread(withID: target.sessionID) != nil
        let reasoningEffort = isFloating
            ? (agentProviderID == .openaiCodex ? "low" : AgentReasoningEffort.selected(nil, levels: agentReasoningLevels, floating: true))
            : (agentProviderID == .openaiCodex ? (agentReasoningEffort ?? reasoningEfforts[agentReasoningModelKey] ?? "low") : agentReasoningEffort)
        let (requestProvider, requestAuthMethod, sessionHistory) = (agentProviderID, agentAuthMethod, conversationMessages(in: target.sessionID))
        let previousReply = reusingLastUserMessage ? sessionHistory.last.flatMap { $0.role == .assistant ? $0 : nil } : nil, replayContext = previousReply?.requestContext
        if reusingLastUserMessage {
            guard let userMessage = (previousReply == nil ? sessionHistory.last : sessionHistory.dropLast().last), userMessage.role == .user,
                  (replayContext?.question ?? userMessage.text).trimmingCharacters(in: .whitespacesAndNewlines) == question else { return nil }
        }
        do { try validateAgentConversationTarget(target, mustBeActive: true) } catch {
            recordAgentTargetFailure(question: question, error: error, appendUserMessage: !reusingLastUserMessage, targetCourseID: target.courseID, visibleQuestion: visibleQuestionOverride, preserveComposerDraft: questionOverride != nil, targetSessionID: target.sessionID)
            return nil
        }
        // Focus materials/notes do not require project-file grants (legacyExternal etc.).
        let (replayMaterialItemID, replayNoteItemID, isSelectionChat) = (replayingSelections?.first(where: { $0.source == .document })?.itemID, replayingSelections?.first(where: { $0.source == .note })?.itemID, AgentConversationExecution.run?.selectionThreadID != nil)
        let sentMaterialItem: StudyItem? = reusingLastUserMessage
            ? (replayContext?.focus?.materialItemID ?? replayMaterialItemID ?? previousReply?.sources.first(where: { $0.kind == .material })?.itemID).flatMap(item(withID:))
            : replayMaterialItemID.flatMap(item(withID:)) ?? (isSelectionChat ? nil : selectedMaterialItem)
        let sentNoteItem: StudyItem? = reusingLastUserMessage
            ? (replayContext?.noteItemID ?? replayNoteItemID ?? previousReply?.sources.first(where: { $0.kind == .note })?.itemID).flatMap(item(withID:))
            : replayNoteItemID.flatMap(item(withID:)) ?? (isSelectionChat ? nil : activeNoteItem) ?? confirmedAgentNotes(in: target).last.flatMap { item(withID: $0.itemID) }.flatMap { $0.isNotebookNote ? $0 : nil }
        let initialAccessItemIDs = Set([selectedMaterialItem?.id, activeNoteItem?.id, sentMaterialItem?.id, sentNoteItem?.id].compactMap { $0 } + selectionAttachments.compactMap(\.itemID) + (replayingSelections ?? []).compactMap(\.itemID))
        let projectAccess = makeAgentProjectAccessSnapshot(target: target, onlyItemIDs: initialAccessItemIDs)
        let focusAllowedItemIDs = Set(projectAccess.sources.map(\.item.id)).union([sentMaterialItem?.id, sentNoteItem?.id].compactMap { $0 }).union((replayingSelections ?? []).compactMap(\.itemID))
        let sentSelections = replayingSelections.map { $0.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.itemID.map(focusAllowedItemIDs.contains) == true } } ?? currentAgentSelections(allowedItemIDs: focusAllowedItemIDs)
        let sentQuotes = reusingLastUserMessage ? [] : conversationQuotes(in: target.sessionID)
        let quotedText = sentQuotes.map { ui("对话引用", "Conversation quote") + ":\n" + $0.text }.joined(separator: "\n\n")
        let selectedText = [agentSelectionText(from: sentSelections), quotedText.isEmpty ? nil : quotedText].compactMap { $0 }.joined(separator: "\n\n")
        let (sentSelectionTitle, sentSelectionText) = (replayContext != nil ? replayContext?.selectionTitle : agentSelectionTitle(from: sentSelections) ?? (sentQuotes.isEmpty ? nil : ui("对话引用", "Conversation quotes")), replayContext != nil ? replayContext?.selectionText : (selectedText.isEmpty ? nil : selectedText))
        let (sentSelectionSources, sentSelectionIDs) = (replayContext?.selectionSources ?? agentSelectionSources(from: sentSelections), Set(sentSelections.map(\.id)))
        let shouldClearSentDocumentSelection = sentSelections.contains { $0.id == selectionContext?.id && $0.source == .document }
        let sourceTitle = sentSelections.first?.ownerTitle ?? sentMaterialItem.map(displayTitle) ?? sentNoteItem.map(displayTitle)
        let (requestID, requestWorkspaceRevision, sentMaterialItemID, sentNoteItemID) = (UUID(), agentContextRevision, sentMaterialItem?.id, sentNoteItem?.id)
        let sentMaterialTitle = replayContext?.materialTitle ?? sentSelections.first(where: { $0.source == .document })?.ownerTitle ?? (sentMaterialItemID == selectedMaterialItem?.id && sentMaterialItem != nil ? currentSourceReferenceTitle : sentMaterialItem.map(displayTitle)) ?? ui("未选择文稿", "No document selected")
        let sentNoteTitle = replayContext?.noteTitle ?? sentSelections.first(where: { $0.source == .note })?.ownerTitle ?? sentNoteItem.map(displayTitle) ?? ui("当前笔记", "Current Note")
        let capturedNoteText = sentNoteItem.flatMap { note in projectAccess.sources.first(where: { $0.item.id == note.id })?.memoryText ?? loadedAgentNoteText(for: note) } ?? ""
        associateStudySession(target.sessionID, with: agentContextCourseIDs(for: sentSelections.compactMap(\.itemID) + [sentMaterialItemID, sentNoteItemID].compactMap { $0 }, targetCourseID: target.courseID))
        let (sentLearningContext, sentCourseProfile, sentLanguage) = (makeLearningContext(target: target), makeCourseProfileContext(courseID: target.courseID), interfaceLanguage)

        return Task { @MainActor in
            var enteredRequest = false
            defer { if !enteredRequest { agentRequestTask = nil } }
            guard !Task.isCancelled else { return }
            let sentVisualAssets = await currentVisualAssetsForAgent(access: projectAccess, selectedItem: sentMaterialItem)
            defer { sentVisualAssets.forEach { try? FileManager.default.removeItem(atPath: $0.filePath) } }
            guard !Task.isCancelled else { return }
            enteredRequest = true
            settleAgentStreamingDisplayImmediately()
            agentStreamingDisplayPump.stopAndReset()
            agentStreaming.reset()
            (isAskingAgent, activeAgentRequestID, latestAgentStreamingText, lastAgentStreamingPublishNanoseconds, agentVisualizationIDsUpdatingHistory) = (true, requestID, "", 0, [])
            defer {
                agentRun.generateComposerPrediction = nil
                if activeAgentRequestID == requestID {
                    (activeAgentRequestID, activeAgentReplyMessageID, activeAgentReplyChatID, isAskingAgent, lastAgentStreamingPublishNanoseconds, agentVisualizationIDsUpdatingHistory, agentStreaming.activityText, agentRequestTask) = (nil, nil, nil, false, 0, [], nil, nil)
                    if agentStreaming.displayingMessageID == nil {
                        latestAgentStreamingText = ""
                        agentStreamingDisplayPump.stopAndReset()
                    }
                    if activeStudySessionID == target.sessionID, keepFloatingSelectionForAnswer { agentSurface = .selectionFloat }
                }
            }
            var (didAppendUserMessage, replyMessageID, didStartModelRequest) = (reusingLastUserMessage, UUID?.none, false)
            do {
                if !reusingLastUserMessage {
                    appendAgentMessage(AgentMessage(role: .user, text: visibleQuestionOverride ?? question, source: sourceTitle))
                    didAppendUserMessage = true
                }
                if let courseID = target.courseID {
                    associateStudySession(target.sessionID, with: [courseID])
                    _ = captureCourseResumePoint(courseID: courseID, chatID: target.sessionID)
                }
                try Task.checkCancellation()
                // A3: 重新生成在收到第一个字之前不清空原回答；流式首字落地时才替换。
                let assistantMessage = AgentMessage(id: previousReply?.id ?? UUID(), role: .assistant, text: previousReply?.text ?? "", contentBlocks: previousReply?.contentBlocks ?? [], source: sourceTitle, completionState: .generating, sources: previousReply?.sources ?? [], actions: previousReply?.actions ?? [], memoryUpdate: previousReply?.memoryUpdate, profileUpdate: previousReply?.profileUpdate, origin: AgentReplyOrigin(requestID: requestID, chatID: target.sessionID, courseID: target.courseID), retryQuestion: question, requestContext: previousReply?.requestContext)
                (replyMessageID, activeAgentReplyMessageID, activeAgentReplyChatID) = (assistantMessage.id, assistantMessage.id, target.sessionID)
                agentStreaming.begin(messageID: assistantMessage.id, chatID: target.sessionID)
                if previousReply != nil { _ = updateAgentMessage(assistantMessage.id, in: target.sessionID) { $0 = assistantMessage } } else { appendAgentMessage(assistantMessage) }
                // Never flushPendingWorkspaceSave() here: RunLoop-spin on MainActor = deadlock.
                if !(await flushPendingWorkspaceSaveAsync()) {
                    guard await userOperationRisks.confirm(title: ui("仍然发送这条问题？", "Send this question anyway?"), actionLabel: ui("发送问题", "Send Question"), message: ui("对话记录暂时无法保存到本机。继续仍可请求回答，但关闭魏碑后，这次问题和回答可能丢失。也可以先检查存储空间和文件权限，再重试保存。", "The conversation cannot be saved locally right now. You can still request an answer, but this question and answer may be lost after WeiBei closes. You can also check storage and file permissions, then retry saving.")) else {
                        if let previousReply { _ = updateAgentMessage(assistantMessage.id, in: target.sessionID) { $0 = previousReply } }
                        else if let sIdx = studySessionIndex(withID: target.sessionID) {
                            studySessions[sIdx].messages.removeAll { $0.id == assistantMessage.id }
                            for idx in selectionAskThreads.indices { selectionAskThreads[idx].messageIDs.removeAll { $0 == assistantMessage.id } }
                            syncActiveMessages(sessionIndex: sIdx)
                        }
                        agentStreaming.reset()
                        (replyMessageID, activeAgentReplyMessageID, activeAgentReplyChatID) = (nil, nil, nil)
                        throw CancellationError()
                    }
                    WeiBeiLog.workspace.info("code=unsaved_conversation_user_chose_continue")
                }
                if questionOverride == nil {
                    let current = composerDraft(for: target.sessionID).trimmingCharacters(in: .whitespacesAndNewlines)
                    if current.isEmpty || current == question { replaceComposerDraft("", for: target.sessionID) }
                }
                removeConversationQuotes(Set(sentQuotes.map(\.id)), in: target.sessionID)
                if activeStudySessionID == target.sessionID {
                    (lastFailedAgentQuestion, lastAgentFailureKind) = (nil, nil)
                    if !sentSelectionIDs.isEmpty {
                        selectionAttachments.removeAll { sentSelectionIDs.contains($0.id) }
                        if selectionAttachments.isEmpty { (lastSelectionAttachmentDate, lastSelectionUpdateDate) = (nil, nil) }
                    }
                    if keepFloatingSelectionForAnswer { agentSurface = .selectionFloat }
                    else if shouldClearSentDocumentSelection { clearUnpinnedFloatingSelection(keepContext: false, invalidatesAgentContext: false) }
                }
                let courseContext = makeCourseContext(query: [question, sentSelectionText ?? ""].joined(separator: "\n\n"), courseID: target.courseID, access: projectAccess, focusMaterialItem: sentMaterialItem, focusNoteItem: sentNoteItem)
                guard activeAgentRequestID == requestID else { return }
                try validateAgentConversationTarget(target, mustBeActive: false)
                let hostToolHandler = makeAgentHostToolHandler(target: target, focusItemIDs: Set([sentMaterialItemID, sentNoteItemID].compactMap { $0 }))
                let sourceReference = SourceReferenceTitle.parse(sentMaterialTitle), sessionMessages = studySession(withID: target.sessionID)?.messages ?? []
                let focus = replayContext != nil ? replayContext?.focus : StudyAgentFocus(chatID: target.sessionID.uuidString.lowercased(), courseID: target.courseID?.uuidString.lowercased(), materialItemID: sentMaterialItemID, materialTitle: sentMaterialItem.map(displayTitle), pageIndex: sourceReference.pageIndex, sectionTitle: sourceReference.sectionTitle, sectionLocationID: sourceReference.sectionLocationID, sectionOrdinal: sourceReference.sectionOrdinal, selectionText: sentSelectionText, actionSource: sentSelectionText == nil ? (sentMaterialItem == nil ? "chat" : "reader") : "selection")
                let request = StudyAgentRequest(id: requestID, reusingLastUserMessage: reusingLastUserMessage && (previousReply?.requestContext != nil || previousReply?.completionState == .completed), question: question, materialTitle: sentMaterialTitle, materialText: "", materialIsTruncated: false, noteTitle: sentNoteTitle, noteText: "", noteItemID: sentNoteItemID, noteBaselineContentDigest: Self.textDigest(capturedNoteText), selectionTitle: sentSelectionTitle, selectionText: sentSelectionText, selectionSources: sentSelectionSources, knownSources: sessionMessages.flatMap(\.sources), userEvidence: Dictionary(uniqueKeysWithValues: sessionMessages.filter { $0.role == .user }.map { ("[用户：\($0.id.uuidString.lowercased())]", $0.text) }), courseContext: courseContext, projectScope: projectAccess.scope, focus: focus, visualAssets: sentVisualAssets, learningContext: sentLearningContext, courseProfile: sentCourseProfile, language: sentLanguage, contextRevision: "\(requestWorkspaceRevision):\(requestID.uuidString.lowercased())", confirmedNotes: confirmedAgentNotes(in: target), reasoningEffort: reasoningEffort)
                _ = updateAgentMessage(assistantMessage.id, in: target.sessionID) { $0.requestContext = AgentRequestContext(request) }
                didStartModelRequest = true
                let reply: StudyAgentReply
#if DEBUG
                if WeiBeiSafetyTestMode.isEnabled, let selfCheckAgentResponder { reply = try await selfCheckAgentResponder(request) }
                else if capturesAgentRequestForSelfCheck, WeiBeiSafetyTestMode.isEnabled {
                    selfCheckCapturedAgentRequest = request
                    reply = StudyAgentReply(text: "课程请求授权自检完成")
                } else { reply = try await dispatchStudyAgentRequest(request, provider: requestProvider, target: target, replyMessageID: assistantMessage.id, hostToolHandler: hostToolHandler) }
#else
                reply = try await dispatchStudyAgentRequest(request, provider: requestProvider, target: target, replyMessageID: assistantMessage.id, hostToolHandler: hostToolHandler)
#endif
                try Task.checkCancellation()
                guard activeAgentRequestID == request.id else { return }
                recordAgentAuthenticationSuccess(provider: requestProvider, authMethod: requestAuthMethod)
                try validateAgentConversationTarget(target, mustBeActive: false)
                applyCompletedAgentReply(reply, messageID: replyMessageID, previousReply: previousReply, question: question, target: target, requestWorkspaceRevision: requestWorkspaceRevision)
                _ = await flushPendingWorkspaceSaveAsync()
                if let replyMessageID { startComposerPrediction(after: replyMessageID, in: agentRun) }
            } catch is CancellationError {
                guard activeAgentRequestID == requestID else { return }
                let userStopped = agentRuns[target.sessionID]?.isStoppingAgent == true
                if let replyMessageID { interruptAgentReply(requestID: requestID, messageID: replyMessageID, chatID: target.sessionID, kind: .cancelled, restoreDraft: questionOverride == nil && !userStopped) }
                if questionOverride == nil, !userStopped {
                    restoreComposerDraftIfEmpty(question, for: target.sessionID, quotes: sentQuotes)
                    if activeStudySessionID == target.sessionID { lastAgentFailureKind = .cancelled }
                }
            } catch {
                await handleAgentRequestFailure(error, requestID: requestID, target: target, replyMessageID: replyMessageID, previousReply: previousReply, didAppendUserMessage: didAppendUserMessage, didStartModelRequest: didStartModelRequest, requestProvider: requestProvider, requestAuthMethod: requestAuthMethod, question: question, visibleQuestionOverride: visibleQuestionOverride, questionOverride: questionOverride, sourceTitle: sourceTitle, sentQuotes: sentQuotes)
            }
        }
    }

    private func interruptAgentReply(requestID: UUID, messageID: UUID, chatID: UUID, kind: AgentFailureKind, fallbackText: String? = nil, restoreDraft: Bool = true) {
        guard activeAgentRequestID == requestID, activeAgentReplyMessageID == messageID, activeAgentReplyChatID == chatID, sessionMessage(id: messageID, in: chatID)?.completionState == .generating else { return }
        let updated = updateAgentMessage(messageID, in: chatID) {
            if !latestAgentStreamingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                $0.text = latestAgentStreamingText
            } else if let fallbackText, $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || Self.isAgentFailureMessage($0.text) {
                $0.text = fallbackText
            }
            ($0.completionState, $0.failureKind) = (.interrupted, kind)
        }
        if restoreDraft, let question = updated?.retryQuestion { restoreComposerDraftIfEmpty(question, for: chatID) }
        settleAgentStreamingDisplayImmediately()
        if activeStudySessionID == chatID { (lastAgentFailureKind, lastFailedAgentQuestion) = (kind, updated?.retryQuestion) }
    }

    /// A2: 用户主动停止（停止按钮、命令面板「停止回答」）不回填旧问题，输入框保持用户当下的状态。
    func cancelAgentRequest(in sessionID: UUID) { if let run = agentRuns[sessionID] { AgentConversationExecution.$run.withValue(run) { stopAgent(restoreDraft: false) } } }
    func cancelAgentRequest(restoreDraft: Bool = true) { stopAgent(restoreDraft: restoreDraft) }

    @discardableResult func cancelAgentRequestIfRunning(in courseID: UUID, completion: (@MainActor () -> Void)? = nil) -> Bool {
        let runs = agentRuns.values.filter { $0.agentRequestTask != nil && $0.courseID == courseID }
        guard !runs.isEmpty else { return false }
        for run in runs { AgentConversationExecution.$run.withValue(run) { stopAgent(restoreDraft: false) } }
        Task { @MainActor in
            for run in runs { await run.agentStopTask?.value }
            completion?()
        }
        return true
    }

    private func stopAgent(restoreDraft: Bool, completion: (@MainActor () -> Void)? = nil) {
        let run = agentRun
        guard !run.isStoppingAgent, let requestTask = run.agentRequestTask else { return }
        run.isStoppingAgent = true
        objectWillChange.send()
        if let requestID = run.activeAgentRequestID, let messageID = run.activeAgentReplyMessageID, let chatID = run.chatID {
            interruptAgentReply(requestID: requestID, messageID: messageID, chatID: chatID, kind: .cancelled, restoreDraft: restoreDraft)
        }
        requestTask.cancel()
        run.agentStopTask = Task { @MainActor [weak self] in
            await run.runtime?.cancel()
            await requestTask.value
            (run.agentRequestTask, run.isAskingAgent, run.isStoppingAgent, run.agentStopTask) = (nil, false, false, nil)
            self?.objectWillChange.send()
            completion?()
        }
    }

    func retryAgentRequest(_ question: String, targetCourseID: UUID? = nil, sessionID: UUID? = nil) {
        guard let id = sessionID ?? activeStudySessionID, !isAgentRunning(in: id), agentRuns[id]?.isStoppingAgent != true else { return }
        let cleaned = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if let reply = conversationMessages(in: id).last, reply.role == .assistant, reply.completionState == .interrupted,
           (reply.requestContext?.question ?? reply.retryQuestion) == cleaned { return replaceAgentAnswer(reply, in: id) }
        if id == activeStudySessionID { (lastFailedAgentQuestion, lastAgentFailureKind) = (nil, nil) }
        _ = askAgent(targetCourseID: targetCourseID, questionOverride: cleaned, targetSessionID: id)
    }

    func regenerateLastAssistantReply() { if lastRegeneratableAgentReplyID != nil, let sessionID = activeStudySessionID, let reply = messages.last { replaceAgentAnswer(reply, in: sessionID) } }
    private func replaceAgentAnswer(_ reply: AgentMessage, in sessionID: UUID) {
        guard !isAgentRunning(in: sessionID), let questionMessage = conversationMessages(in: sessionID).dropLast().last, questionMessage.role == .user else { return }
        let question = reply.requestContext?.question ?? reply.retryQuestion ?? questionMessage.text
        let selections = selectionAskThreads.first(where: { $0.messageIDs.contains(questionMessage.id) }).map { t in
            [SelectionContext(id: t.id, text: t.selectionText, source: t.source, ownerTitle: t.ownerTitle, itemID: t.itemID, isEditable: t.source == .note)]
        } ?? []
        _ = askAgent(reusingLastUserMessage: true, replayingSelections: selections, targetCourseID: reply.origin?.courseID, questionOverride: question, targetSessionID: sessionID)
    }
    func canRetryAgentRequest(question: String?, failureKind _: AgentFailureKind?, sessionID: UUID? = nil) -> Bool {
        guard let id = sessionID ?? activeStudySessionID, !isAgentRunning(in: id), agentRuns[id]?.isStoppingAgent != true else { return false }
        return !(question ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    static func isAgentFailureMessage(_ text: String) -> Bool { text.hasPrefix("请求失败") || text.hasPrefix("Agent 请求失败：") || text.hasPrefix("Request failed") }
    func cancelAllAgentRequests() {
        for run in Array(agentRuns.values) {
            discardComposerPrediction(in: run.chatID)
            AgentConversationExecution.$run.withValue(run) { stopAgent(restoreDraft: false) }
        }
    }
    func waitForAgentRequestsToStop(in courseID: UUID? = nil) async { for run in Array(agentRuns.values) where courseID == nil || run.courseID == courseID { await run.agentStopTask?.value } }
    func shutdownAgentRuntime() { cancelAllAgentRequests() }

    private static let agentToolActivityLabels: [String: (zh: String, en: String)] = [
        "weibei_search_workspace": ("正在搜索", "Searching"), "weibei_course_read": ("正在读取", "Reading"),
        "weibei_course_map": ("正在查找课程关联", "Finding course connections"), "weibei_read_learning_memory": ("正在回顾学习记忆", "Reviewing learning memory"),
        "weibei_update_learning_memory": ("正在整理学习进展", "Updating study progress"), "weibei_course_profile_update": ("正在更新课程档案", "Updating course profile"),
        "weibei_note_proposal": ("正在整理写入建议", "Preparing a note proposal"),
    ]

    func applyAgentProgress(_ progress: StudyAgentProgress, requestID: UUID, replyMessageID: UUID, chatID: UUID) {
        guard activeAgentRequestID == requestID, activeAgentReplyMessageID == replyMessageID, activeAgentReplyChatID == chatID else { return }
        switch progress {
        case .preparing:
            // The waiting indicator owns the localized default. Only describe actual tool work here.
            if agentStreaming.activityText != nil { agentStreaming.activityText = nil }
        case let .toolActivity(activity):
            _ = updateAgentMessage(replyMessageID, in: chatID) { message in
                if let index = message.toolActivities.firstIndex(where: { $0.id == activity.id }) { message.toolActivities[index] = message.toolActivities[index].merging(activity) }
                else { message.toolActivities.append(activity) }
            }
        case let .usingTool(name, detail):
            let label = Self.agentToolActivityLabels[name] ?? ("正在处理", "Working"), base = ui(label.zh, label.en)
            agentStreaming.activityText = detail.flatMap { $0.isEmpty ? nil : base + ui("：", ": ") + $0 } ?? base
        case let .text(text, blocks, sources):
            if sessionMessage(id: replyMessageID, in: chatID)?.sources != sources { _ = updateAgentMessage(replyMessageID, in: chatID) { $0.sources = sources } }
            latestAgentStreamingText = text
            if agentStreaming.isDisplaying(replyMessageID) {
                if !agentStreamingUsesReducedMotion && isAgentStreamingSurfaceVisible && agentStreaming.displayingChatID == activeStudySessionID { agentStreamingDisplayPump.enqueue(cumulativeText: text) }
                else { agentStreamingDisplayPump.replaceImmediately(cumulativeText: text) }
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { agentReplyIDsThatDisplayedStreamingText.insert(replyMessageID) }
            let now = DispatchTime.now().uptimeNanoseconds
            if !blocks.isEmpty, now &- lastAgentStreamingPublishNanoseconds >= 33_000_000 {
                lastAgentStreamingPublishNanoseconds = now
                let visibleBlocks = currentAgentVisualizationBlocks(blocks)
                if visibleBlocks.contains(where: { if case .visualization = $0 { true } else { false } }),
                   let sIdx = studySessionIndex(withID: chatID), let mIdx = studySessions[sIdx].messages.firstIndex(where: { $0.id == replyMessageID }) {
                    studySessions[sIdx].messages[mIdx].contentBlocks = visibleBlocks
                    syncActiveMessages(sessionIndex: sIdx)
                }
            }
            if agentStreaming.activityText != nil { agentStreaming.activityText = nil }
        case let .visualization(fragment, blocks):
            if let historicalMessageID = historicalAgentMessageID(containingVisualization: fragment.id, in: chatID, excluding: replyMessageID) {
                _ = updateAgentMessage(historicalMessageID, in: chatID) { message in
                    message.contentBlocks = message.contentBlocks.map { block in
                        guard case let .visualization(existing) = block, existing.id == fragment.id else { return block }
                        var replacement = fragment
                        replacement.stateJSON = existing.stateJSON
                        return .visualization(replacement)
                    }
                }
                agentVisualizationIDsUpdatingHistory.insert(fragment.id)
            }
            _ = updateAgentMessage(replyMessageID, in: chatID) { $0.contentBlocks = currentAgentVisualizationBlocks(blocks) }
            agentStreaming.activityText = ui("正在继续回答", "Continuing response")
        }
    }

    func historicalAgentMessageID(containingVisualization visualizationID: String, in chatID: UUID, excluding replyMessageID: UUID) -> UUID? {
        studySession(withID: chatID)?.messages.first(where: { message in
            message.id != replyMessageID && message.contentBlocks.contains { if case let .visualization(f) = $0 { return f.id == visualizationID } else { return false } }
        })?.id
    }

    private func currentAgentVisualizationBlocks(_ blocks: [AgentMessageContentBlock]) -> [AgentMessageContentBlock] {
        blocks.reduce(into: []) { result, block in
            if case let .visualization(fragment) = block, agentVisualizationIDsUpdatingHistory.contains(fragment.id) { return }
            if case let .text(text) = block, case let .text(previous)? = result.last { result[result.count - 1] = .text(previous + text) } else { result.append(block) }
        }
    }

    private func appOwnedFilesDirectory() -> URL {
        let directory = workspaceDirectory.appendingPathComponent("Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    func safeFileStem(_ value: String) -> String { MarkdownAttachmentStore.safeFileStem(value, fallback: ui("未命名", "Untitled"), limit: 80) }

    @discardableResult private func syncImportedItemFileMetadata(at index: Int, url: URL, identity: ImportedFileIdentity? = nil) -> Bool {
        let (title, subtitle, kind) = (url.deletingPathExtension().lastPathComponent, url.lastPathComponent, StudyItemKind.detect(from: url))
        let identityChanged = identity.map { importedItems[index].importedFileIdentity != $0 } ?? false
        guard importedItems[index].urlPath != url.path || importedItems[index].title != title || importedItems[index].subtitle != subtitle || importedItems[index].kind != kind || identityChanged else { return false }
        (importedItems[index].urlPath, importedItems[index].title, importedItems[index].subtitle, importedItems[index].kind) = (url.path, title, subtitle, kind)
        if let identity { importedItems[index].importedFileIdentity = identity }
        return true
    }

    @discardableResult private func resolvePersistedImportedFileBookmarks() -> Bool { importedItems.map(\.id).reduce(false) { changed, itemID in itemIndex(withID: itemID).map { resolveTrackedImportedFile(at: $0).changed || changed } ?? changed } }
    func resolveTrackedImportedFile(at index: Int) -> (url: URL?, changed: Bool) {
        guard importedItems.indices.contains(index) else { return (nil, false) }
        if case .courseOwned(let courseID, _) = importedItems[index].storage { return resolveCourseOwnedFile(at: index, ownerCourseID: courseID) }
        return forgetGoneImportedItem(at: index)
    }
    private func resolvedCourseOwnedEntry(itemID: String, courseID: UUID, role: CourseOwnedFileRole) -> (membershipIndex: Int, root: URL, url: URL)? {
        guard let mIdx = uniqueCourseOwnedMembershipIndex(itemID: itemID, courseID: courseID),
              let rel = courseItemMemberships[mIdx].courseRelativePath, let root = courseRootURL(for: courseID),
              let url = safeCourseOwnedFileURL(relativePath: rel, role: role, inside: root) else { return nil }
        return (mIdx, root, url)
    }
    func resolveCourseOwnedFile(at index: Int, ownerCourseID: UUID) -> (url: URL?, changed: Bool) {
        guard let entry = resolvedCourseOwnedEntry(itemID: importedItems[index].id, courseID: ownerCourseID, role: CourseOwnedFileRole(item: importedItems[index])),
              let identity = importedFileIdentityResolver(entry.url) else { return forgetGoneImportedItem(at: index) }
        // identity 只用于尽力找回、永不用于拒绝：路径下文件可读即接受，漂移时刷新记录。
        if importedItems[index].importedFileIdentity.map({ $0 != identity }) ?? false || courseItemMemberships[entry.membershipIndex].entryIdentity.map({ $0 != identity }) ?? false { WeiBeiLog.workspace.notice("course_file_identity_refreshed") }
        var changed = syncImportedItemFileMetadata(at: index, url: entry.url, identity: identity)
        let docID = courseFileDocumentIdentifier(at: entry.url)
        if courseItemMemberships[entry.membershipIndex].entryIdentity != identity || courseItemMemberships[entry.membershipIndex].documentIdentifier != docID {
            (courseItemMemberships[entry.membershipIndex].entryIdentity, courseItemMemberships[entry.membershipIndex].documentIdentifier, changed) = (identity, docID, true)
        }
        return (entry.url, changed)
    }
    func uniqueCourseOwnedMembershipIndex(itemID: String, courseID: UUID) -> Int? {
        let matches = membershipIndices(courseID: courseID, itemID: itemID).filter { courseItemMemberships[$0].courseRelativePath != nil }
        return matches.count == 1 ? matches[0] : nil
    }
    private struct VerifiedCourseOwnedNoteAccess {
        var courseID: UUID, root: URL, rootIdentity: ImportedFileIdentity, url: URL, fileIdentity: ImportedFileIdentity, membershipIndex: Int
        func matches(_ other: Self) -> Bool { courseID == other.courseID && rootIdentity == other.rootIdentity && fileIdentity == other.fileIdentity && CourseProjectPathPolicy.isSame(root, other.root) && CourseProjectPathPolicy.isSame(url, other.url) }
    }

    private func verifiedCourseOwnedNoteAccess(_ item: StudyItem, refreshTracking: Bool = true) -> VerifiedCourseOwnedNoteAccess? {
        guard item.isNotebookNote, case .courseOwned(let courseID, _) = item.storage, courseRootUnavailableReasons[courseID] == nil,
              let course = course(withID: courseID), course.sourceRootIdentity != nil,
              let entry = resolvedCourseOwnedEntry(itemID: item.id, courseID: courseID, role: .note),
              let rootIdentity = importedFileIdentityResolver(entry.root), let itemURL = item.url,
              CourseProjectPathPolicy.isSame(entry.url, itemURL), let fileIdentity = importedFileIdentityResolver(entry.url) else { return nil }
        if refreshTracking {
            if course.sourceRootIdentity != rootIdentity {
                if let courseIndex = courseIndex(withID: courseID) { courses[courseIndex].sourceRootIdentity = rootIdentity }
                WeiBeiLog.workspace.notice("note_access_root_identity_refreshed")
            }
            if item.importedFileIdentity != fileIdentity {
                if let itemIndex = itemIndex(withID: item.id) { importedItems[itemIndex].importedFileIdentity = fileIdentity }
                WeiBeiLog.workspace.notice("note_access_file_identity_refreshed")
            }
            if courseItemMemberships[entry.membershipIndex].entryIdentity != fileIdentity { courseItemMemberships[entry.membershipIndex].entryIdentity = fileIdentity }
        }
        return VerifiedCourseOwnedNoteAccess(courseID: courseID, root: entry.root, rootIdentity: rootIdentity, url: entry.url, fileIdentity: fileIdentity, membershipIndex: entry.membershipIndex)
    }

    func safeCourseOwnedFileURL(relativePath: String, role: CourseOwnedFileRole, inside root: URL) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, components.first != ".weibei", !components.contains("."), !components.contains(".."),
              isSupportedCourseFileName(components.last ?? "", role: role), let canonicalRoot = try? CourseProjectPathPolicy.existingDirectory(root) else { return nil }
        let rawURL = components.reduce(canonicalRoot) { $0.appendingPathComponent($1, isDirectory: false) }
        guard let rawValues = try? rawURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey]),
              rawValues.isRegularFile == true, rawValues.isSymbolicLink != true, rawValues.isAliasFile != true,
              CourseProjectPathPolicy.isSame(rawURL, rawURL.resolvingSymlinksInPath()),
              let resolved = CourseProjectPathPolicy.resolvedRelativePath(relativePath, inside: canonicalRoot),
              CourseProjectPathPolicy.contains(canonicalRoot, resolved, includingRoot: false) else { return nil }
        return resolved
    }

    @discardableResult func refreshImportedFileTracking(itemID: String, url: URL) -> StudyItem? {
        guard let index = itemIndex(withID: itemID), let identity = importedFileIdentityResolver(url) else { return nil }
        if case .courseOwned(let ownerCourseID, _) = importedItems[index].storage {
            guard let entry = resolvedCourseOwnedEntry(itemID: itemID, courseID: ownerCourseID, role: CourseOwnedFileRole(item: importedItems[index])),
                  CourseProjectPathPolicy.isSame(entry.url, url.resolvingSymlinksInPath()), let snapshot = try? courseFileSnapshot(at: entry.url) else { return nil }
            if let previousDigest = importedItems[index].contentDigest, previousDigest != snapshot.sha256 { importedItems[index].contentRevision &+= 1 }
            importedItems[index].contentDigest = snapshot.sha256
            syncImportedItemFileMetadata(at: index, url: entry.url, identity: identity)
            (courseItemMemberships[entry.membershipIndex].entryIdentity, courseItemMemberships[entry.membershipIndex].documentIdentifier) = (identity, courseFileDocumentIdentifier(at: entry.url))
            return importedItems[index]
        }
        syncImportedItemFileMetadata(at: index, url: url.standardizedFileURL, identity: identity)
        return importedItems[index]
    }

    func rebuildCourseMembershipsFromStorage() {
        var memberships = courseItemMemberships
        for item in importedItems {
            guard case .courseOwned(let courseID, let relativePath) = item.storage, !relativePath.isEmpty else { continue }
            if let index = memberships.firstIndex(where: { $0.courseID == courseID && $0.itemID == item.id }) {
                if memberships[index].courseRelativePath == nil { memberships[index].courseRelativePath = relativePath }
            } else { memberships.append(CourseItemMembership(courseID: courseID, itemID: item.id, courseRelativePath: relativePath)) }
        }
        courseItemMemberships = memberships
    }

    @discardableResult private func migrateLegacyImportedItemIdentities() -> Bool {
        var (changed, canonicalIDByIdentity, migratedItems, migratedByID) = (false, [ImportedFileIdentity: String](), [StudyItem](), [String: StudyItem]())
        for item in importedItems { if let identity = item.importedFileIdentity, canonicalIDByIdentity[identity] == nil { canonicalIDByIdentity[identity] = item.id } }
        migratedItems.reserveCapacity(importedItems.count)
        for var item in importedItems {
            let resolvedIdentity = item.importedFileIdentity ?? resolvedLibraryURL(for: item).flatMap(importedFileIdentityResolver)
            if item.importedFileIdentity != resolvedIdentity { (item.importedFileIdentity, changed) = (resolvedIdentity, true) }
            if let resolvedIdentity, let canonicalID = canonicalIDByIdentity[resolvedIdentity], canonicalID != item.id,
               let canonicalItem = migratedByID[canonicalID] ?? self.item(withID: canonicalID), canCoalesceDuplicateItem(item, into: canonicalItem) {
                replaceItemIDEverywhere(item.id, with: canonicalID)
                changed = true
                continue
            }
            if let resolvedIdentity, canonicalIDByIdentity[resolvedIdentity] == nil { canonicalIDByIdentity[resolvedIdentity] = item.id }
            migratedItems.append(item)
            migratedByID[item.id] = item
        }
        importedItems = migratedItems
        return changed
    }

    private func canCoalesceDuplicateItem(_ oldItem: StudyItem, into newItem: StudyItem) -> Bool {
        let (oldID, newID) = (oldItem.id, newItem.id)
        func eq<Value: Equatable>(_ a: Value?, _ b: Value?) -> Bool { a == nil || b == nil || a == b }
        func locMatch(_ map: [String: StudyLocation]) -> Bool {
            guard var old = map[oldID], let new = map[newID] else { return true }
            old.itemID = newID
            return old == new
        }
        let membershipsOK = courseItemMemberships.allSatisfy { m in
            guard m.itemID == oldID, let idx = membershipIndices(courseID: m.courseID, itemID: newID).first else { return true }
            let n = courseItemMemberships[idx]
            return eq(m.courseRelativePath, n.courseRelativePath) && eq(m.entryIdentity, n.entryIdentity) && eq(m.documentIdentifier, n.documentIdentifier)
        }
        return oldItem.isNotebookNote == newItem.isNotebookNote && oldItem.kind == newItem.kind && oldItem.isSample == newItem.isSample
            && oldItem.storage == newItem.storage && oldItem.contentRevision == newItem.contentRevision && oldItem.contentDigest == newItem.contentDigest
            && membershipsOK && eq(notesByItemID[oldID], notesByItemID[newID]) && eq(pendingNoteWritesByItemID[oldID], pendingNoteWritesByItemID[newID])
            && eq(noteBackingContentDigestsByItemID[oldID], noteBackingContentDigestsByItemID[newID])
            && eq(pendingNotePersistenceByItemID[oldID]?.markdown, pendingNotePersistenceByItemID[newID]?.markdown)
            && locMatch(studyLocationsByItemID) && studyLocationsByCourseID.values.allSatisfy(locMatch)
    }

    private static func migrateDictionaryKey<Value>(_ oldID: String, to newID: String, in map: inout [String: Value]) {
        if let value = map.removeValue(forKey: oldID), map[newID] == nil { map[newID] = value }
    }

    func replaceItemIDEverywhere(_ oldID: String, with newID: String) {
        guard oldID != newID else { return }
        func mapID(_ value: String?) -> String? { value == oldID ? newID : value }
        if let oldNote = notesByItemID[oldID] {
            setNoteDraft(nil, for: oldID)
            if notesByItemID[newID] == nil { setNoteDraft(oldNote, for: newID) }
        }
        Self.migrateDictionaryKey(oldID, to: newID, in: &pendingNoteWritesByItemID)
        Self.migrateDictionaryKey(oldID, to: newID, in: &noteBackingContentDigestsByItemID)
        Self.migrateDictionaryKey(oldID, to: newID, in: &lastSelfWrittenNoteDigestsByItemID)
        Self.migrateDictionaryKey(oldID, to: newID, in: &loadedCourseNoteTextByItemID)
        courseNoteLoadTasksByItemID.removeValue(forKey: oldID)?.cancel()
        courseNoteLoadGenerationByItemID.removeValue(forKey: oldID)
        if let oldIndex = readerTabIDs.firstIndex(of: oldID) {
            if !readerTabIDs.contains(newID) { readerTabIDs[oldIndex] = newID }
            readerTabIDs.removeAll { $0 == oldID }
        }
        (selectedItemID, activeNotebookItemID, courseWorkspaceTargetItemID) = (mapID(selectedItemID), mapID(activeNotebookItemID), mapID(courseWorkspaceTargetItemID))
        courseItemMemberships = CourseItemMemberships(values: courseItemMemberships.map { m in CourseItemMembership(id: m.id, courseID: m.courseID, itemID: m.itemID == oldID ? newID : m.itemID, courseRelativePath: m.courseRelativePath, entryIdentity: m.entryIdentity, documentIdentifier: m.documentIdentifier, createdAt: m.createdAt) }).values
        noteSourceLinks = NoteSourceRelations(links: noteSourceLinks.map { NoteSourceLink(id: $0.id, noteItemID: $0.noteItemID == oldID ? newID : $0.noteItemID, sourceItemID: $0.sourceItemID == oldID ? newID : $0.sourceItemID, createdAt: $0.createdAt) }).links
        func migrateLocation(in map: inout [String: StudyLocation]) {
            guard var loc = map.removeValue(forKey: oldID) else { return }
            loc.itemID = newID
            if map[newID] == nil { map[newID] = loc }
        }
        migrateLocation(in: &studyLocationsByItemID)
        for courseKey in Array(studyLocationsByCourseID.keys) where studyLocationsByCourseID[courseKey] != nil { migrateLocation(in: &studyLocationsByCourseID[courseKey]!) }
        for i in courseResumePoints.indices {
            if courseResumePoints[i].materialLocation?.itemID == oldID { courseResumePoints[i].materialLocation?.itemID = newID }
            courseResumePoints[i].noteItemID = mapID(courseResumePoints[i].noteItemID)
        }
        for i in studySessions.indices {
            studySessions[i].materialItemID = mapID(studySessions[i].materialItemID)
            var seen = Set<String>()
            studySessions[i].focusItemIDs = studySessions[i].focusItemIDs.map { $0 == oldID ? newID : $0 }.filter { seen.insert($0).inserted }
        }
        for i in selectionRemarkRecords.indices where selectionRemarkRecords[i].itemID == oldID { selectionRemarkRecords[i].itemID = newID }
        for i in selectionAskThreads.indices where selectionAskThreads[i].itemID == oldID { selectionAskThreads[i].itemID = newID }
        if notebookCreationDraft?.sourceItemID == oldID { notebookCreationDraft?.sourceItemID = newID }
        func rewritePairings(_ pairings: [String: String]) -> [String: String] {
            var result = pairings
            if let value = result.removeValue(forKey: oldID), result[newID] == nil { result[newID] = value == oldID ? newID : value }
            for key in Array(result.keys) where result[key] == oldID { result[key] = newID }
            return result
        }
        (materialNotePairings, noteMaterialPairings) = (rewritePairings(materialNotePairings), rewritePairings(noteMaterialPairings))
        pendingNotePersistenceTasks.removeValue(forKey: oldID)?.cancel()
        if var pending = pendingNotePersistenceByItemID.removeValue(forKey: oldID) {
            pending.item.id = newID
            scheduleNotePersistence(pending.markdown, for: pending.item)
        }
        func rewriteNav(_ stack: [NavigationSnapshot]) -> [NavigationSnapshot] {
            stack.map {
                var c = $0
                (c.selectedItemID, c.activeNotebookItemID) = (mapID(c.selectedItemID), mapID(c.activeNotebookItemID))
                return c
            }
        }
        (backNavigationStack, forwardNavigationStack) = (rewriteNav(backNavigationStack), rewriteNav(forwardNavigationStack))
    }

    @discardableResult func reportWorkspaceSaveFailure(_ kind: WorkspaceSaveFailure.Kind, _ userMessage: String, reason: String? = nil) -> String {
        WeiBeiLog.workspace.error("code=workspace_save_failed path=\(self.storageURL.path, privacy: .private) reason=\(reason ?? userMessage, privacy: .private)")
        if let data = "\(ISO8601DateFormatter().string(from: Date())) \(userMessage)\n".data(using: .utf8) {
            let url = storageURL.deletingLastPathComponent().appendingPathComponent("weibei-save-errors.log")
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else { try? data.write(to: url) }
        }
        workspaceSaveFailure = WorkspaceSaveFailure(kind: kind, message: userMessage)
        return userMessage
    }

    func invalidateAgentContext(restoreAgentDraft _: Bool = true) {
        agentContextRevision &+= 1
        lastAgentReplyContextRevision = nil
    }

    private func clearUnpinnedFloatingSelection(keepContext: Bool = true, invalidatesAgentContext: Bool = true) {
        if keepFloatingSelectionForAnswer && isFloatingChatRunning { return }
        if !keepContext {
            guard selectionContext != nil || selectionAnchor != nil || pinnedFloatingAgent || agentSurface == .selectionFloat else { return }
            if invalidatesAgentContext, selectionContext != nil { invalidateAgentContext() }
            interaction.rebaseSelectionNoteDraft(from: selectionContext, to: nil)
            selectionContext = nil
            let clearedPrompt = ui("当前选区", "Current selection")
            if floatingSelectionPrompt != clearedPrompt { floatingSelectionPrompt = clearedPrompt }
        } else { guard selectionAnchor != nil || agentSurface == .selectionFloat else { return } }
        (selectionAnchor, keepFloatingSelectionForAnswer) = (nil, false)
        if agentSurface == .selectionFloat { agentSurface = .hidden }
    }

    private func scheduleCourseNoteLoad(_ item: StudyItem) {
        guard !libraryMigrationInFlight, let access = verifiedCourseOwnedNoteAccess(item) else { return }
        if case .presentUnmaterialized = CourseProjectFileWorker.entryPresence(at: access.url) { setNoteFileError(ui("正在从 iCloud 下载…", "Downloading from iCloud…"), for: item.id) }
        let (url, identity, itemID) = (access.url, access.fileIdentity, item.id)
        guard courseNoteLoadTasksByItemID[itemID] == nil else { return }
        let generation = (courseNoteLoadGenerationByItemID[itemID] ?? 0) &+ 1, displayedText = activeNoteItemID == itemID ? noteText : nil
        courseNoteLoadGenerationByItemID[itemID] = generation
        courseNoteLoadTasksByItemID[itemID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if courseNoteLoadGenerationByItemID[itemID] == generation {
                    courseNoteLoadTasksByItemID[itemID] = nil
                    objectWillChange.send()
                }
            }
            do {
                let result = try await courseProjectFileWorker.readMarkdown(at: url, expectedIdentity: identity)
                guard courseNoteLoadGenerationByItemID[itemID] == generation, let idx = itemIndex(withID: itemID),
                      let currentAccess = verifiedCourseOwnedNoteAccess(importedItems[idx]), currentAccess.matches(access) else { return }
                (lastCourseNoteReadRanOnMainThread, loadedCourseNoteTextByItemID[itemID]) = (result.ranOnMainThread, result.markdown)
                fileMissingSinceByItemID.removeValue(forKey: itemID)
                if let previousDigest = importedItems[idx].contentDigest, previousDigest != result.snapshot.sha256 {
                    backUpUnsavedNoteContentBeforeAdopting(itemID: itemID)
                    importedItems[idx].contentRevision &+= 1
                }
                (importedItems[idx].contentDigest, importedItems[idx].fileByteCount, importedItems[idx].fileModificationTimeNanoseconds, importedItems[idx].importedFileIdentity, importedItems[idx].urlPath, noteBackingContentDigestsByItemID[itemID]) = (result.snapshot.sha256, result.metadata.byteCount, result.metadata.modificationTimeNanoseconds, result.metadata.identity, result.metadata.url.path, result.snapshot.sha256)
                if courseItemMemberships.indices.contains(currentAccess.membershipIndex) {
                    (courseItemMemberships[currentAccess.membershipIndex].entryIdentity, courseItemMemberships[currentAccess.membershipIndex].documentIdentifier) = (result.metadata.identity, result.documentIdentifier)
                }
                if notesByItemID[itemID] == nil {
                    lastSelfWrittenNoteDigestsByItemID[itemID] = result.snapshot.sha256
                    if activeNoteItemID == itemID, displayedText == noteText { noteText = result.markdown }
                    setNoteFileError(nil, for: itemID)
                }
                courseDocumentSearchIndex.schedule([importedItems[idx]])
                save()
            } catch {
                guard courseNoteLoadGenerationByItemID[itemID] == generation else { return }
                let unmaterialized = if case .presentUnmaterialized = CourseProjectFileWorker.entryPresence(at: url) { true } else { false }
                setNoteFileError(unmaterialized ? ui("当前不可用，iCloud 文件未下载。", "Currently unavailable; the iCloud file has not been downloaded.") : ui("无法读取原 Markdown：\(url.lastPathComponent)", "Could not read original Markdown: \(url.lastPathComponent)"), for: itemID)
            }
        }
    }

    func noteText(for item: StudyItem?) -> String {
        guard let item else { return defaultNote(for: nil) }
        if item.editsBackingMarkdownFile, let cached = notesByItemID[item.id] {
            if case .courseOwned = item.storage { scheduleCourseNoteLoad(item) }
            return cached
        }
        guard item.editsBackingMarkdownFile, let url = item.url else {
            if item.editsBackingMarkdownFile, notesByItemID[item.id] == nil { setNoteFileError(noteFileUnavailableMessage(for: item), for: item.id) }
            return notesByItemID[item.id] ?? defaultNote(for: item)
        }
        if case .courseOwned = item.storage {
            if let loaded = loadedCourseNoteTextByItemID[item.id] { return loaded }
            scheduleCourseNoteLoad(item)
            return notesByItemID[item.id] ?? defaultNote(for: item)
        }
        do {
            let data = try Data(contentsOf: url)
            guard let markdown = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            let digest = Self.noteContentDigest(data)
            (noteBackingContentDigestsByItemID[item.id], lastSelfWrittenNoteDigestsByItemID[item.id]) = (digest, digest)
            setNoteFileError(nil, for: item.id)
            return markdown
        } catch {
            if notesByItemID[item.id] == nil { setNoteFileError(ui("读不出笔记文件，所以这里只显示空白模板；已暂停写回，以免盖掉磁盘上的内容。", "The note file could not be read, so a template is shown instead of the note body. Automatic write-back is paused to protect the on-disk content."), for: item.id) }
            showImportantOperationError(ui("无法读取原 Markdown：\(url.lastPathComponent)", "Could not read original Markdown: \(url.lastPathComponent)"))
            return notesByItemID[item.id] ?? defaultNote(for: item)
        }
    }

    /// 从当前活动笔记的真实 Markdown 路径刷新。
    func refreshActiveNoteFromBackingFile() {
        guard let item = activeNoteItem, item.editsBackingMarkdownFile, let url = item.url, FileManager.default.fileExists(atPath: url.path) else { return }
        let itemID = item.id
        guard notesByItemID[itemID] == nil, pendingNotePersistenceByItemID[itemID] == nil, !courseNoteWritesInFlight.contains(itemID), courseNoteWriteTasksByItemID[itemID] == nil else { return }
        if case .courseOwned(let courseID, _) = item.storage, let index = itemIndex(withID: itemID) {
            guard resolveCourseOwnedFile(at: index, ownerCourseID: courseID).url != nil else { return }
            courseNoteLoadGenerationByItemID[itemID, default: 0] &+= 1
            courseNoteLoadTasksByItemID[itemID]?.cancel()
            (courseNoteLoadTasksByItemID[itemID], loadedCourseNoteTextByItemID[itemID]) = (nil, nil)
            return scheduleCourseNoteLoad(importedItems[index])
        }
        guard let data = try? Data(contentsOf: url), let markdown = String(data: data, encoding: .utf8) else { return }
        let diskDigest = Self.noteContentDigest(data)
        guard diskDigest != noteBackingContentDigestsByItemID[itemID] || diskDigest != Self.textDigest(noteText) else { return }
        (noteText, noteBackingContentDigestsByItemID[itemID], lastSelfWrittenNoteDigestsByItemID[itemID], loadedCourseNoteTextByItemID[itemID]) = (markdown, diskDigest, diskDigest, markdown)
        setNoteDraft(nil, for: itemID)
        setNoteFileError(nil, for: itemID)
    }

    func refreshCourseOwnedNoteMetadataAfterWrite(itemID: String, markdown: String, url: URL) {
        guard let index = itemIndex(withID: itemID), case .courseOwned = importedItems[index].storage else { return }
        let writtenDigest = Self.textDigest(markdown)
        if importedItems[index].contentDigest != writtenDigest { importedItems[index].contentRevision &+= 1 }
        importedItems[index].contentDigest = writtenDigest
        let membershipIndex = courseItemMemberships.firstIndex { $0.itemID == itemID }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .documentIdentifierKey]) {
            if let size = values.fileSize { importedItems[index].fileByteCount = UInt64(size) }
            if let ns = values.contentModificationDate.map({ $0.timeIntervalSince1970 * 1_000_000_000 }) { importedItems[index].fileModificationTimeNanoseconds = ns.isFinite ? Int64(ns) : nil }
            if let membershipIndex { courseItemMemberships[membershipIndex].documentIdentifier = values.documentIdentifier.flatMap { $0 >= 0 ? UInt64($0) : nil } }
        }
        let identity = importedFileIdentityResolver(url)
        if let identity, let membershipIndex { courseItemMemberships[membershipIndex].entryIdentity = identity }
        syncImportedItemFileMetadata(at: index, url: url, identity: identity)
        (noteBackingContentDigestsByItemID[itemID], lastSelfWrittenNoteDigestsByItemID[itemID], loadedCourseNoteTextByItemID[itemID]) = (writtenDigest, writtenDigest, markdown)
        courseDocumentSearchIndex.schedule([importedItems[index]])
    }

    func persistCourseOwnedNote(_ markdown: String, itemID: String) {
        guard let index = itemIndex(withID: itemID), importedItems[index].isNotebookNote,
              case .courseOwned = importedItems[index].storage, let url = importedItems[index].url else {
            retainUnreachableNoteDraft(markdown, itemID: itemID)
            return save()
        }
        if noteBackingContentDigestsByItemID[itemID] == nil, let digest = importedItems[index].contentDigest { noteBackingContentDigestsByItemID[itemID] = digest }
        if writeNoteMarkdownTriple(markdown, itemID: itemID, url: url) {
            refreshCourseOwnedNoteMetadataAfterWrite(itemID: itemID, markdown: markdown, url: url)
            lastCourseNoteWriteRanOnMainThread = true
        }
        save()
    }

    private static func decodeUUIDMap<Value>(_ raw: [String: Value]?) -> [UUID: Value] { Dictionary(uniqueKeysWithValues: (raw ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }) }
    private static func encodeUUIDMap<Value>(_ map: [UUID: Value]) -> [String: Value] { Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString.lowercased(), $0.value) }) }

    func load() {
        guard let snapshot = restoredSnapshotOrNotice(storageURL: storageURL) else { return }
        (lastWork, importedItems, pendingNoteWritesByItemID, noteBackingContentDigestsByItemID) = (snapshot.lastWork, snapshot.importedItems, snapshot.pendingNoteWritesByItemID ?? [:], snapshot.noteBackingContentDigestsByItemID ?? [:])
        replaceNoteDrafts(snapshot.notesByItemID)
        var seenTabIDs: Set<String> = []
        readerTabIDs = (snapshot.readerTabIDs ?? []).filter { seenTabIDs.insert($0).inserted && item(withID: $0)?.isCourseMaterial == true }
        (selectedItemID, activeNotebookItemID, courses) = (snapshot.selectedItemID, snapshot.activeNotebookItemID, snapshot.courses ?? [])
        (persistedWorkspaceCourseIDs, coursePortableStateRevisions, coursePortableStateDigests, dirtyPortableCourseIDs, courseItemMemberships, activeCourseID) =
            (Set(courses.map(\.id)), Self.decodeUUIDMap(snapshot.coursePortableStateRevisions), Self.decodeUUIDMap(snapshot.coursePortableStateDigests), Set(snapshot.dirtyPortableCourseIDs ?? []), snapshot.courseItemMemberships ?? [], snapshot.activeCourseID)
        (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, noteSourceLinks, materialNotePairings, noteMaterialPairings, studyLocationsByItemID, studyLocationsByCourseID, courseResumePoints) =
            (snapshot.courseLibraryRootPath, snapshot.courseLibraryRootIdentity, snapshot.courseLibraryRootBookmarkData, snapshot.noteSourceLinks ?? [], snapshot.materialNotePairings ?? [:], snapshot.noteMaterialPairings ?? [:], snapshot.studyLocationsByItemID ?? [:], snapshot.studyLocationsByCourseID ?? [:], snapshot.courseResumePoints ?? [])
        _ = sanitizeCourseStudyLocations()
        (learningMemoryStates, courseKnowledgeProfiles, learningMemoryScopeMigrationVersion, legacyLearningMemoryEntries, legacyLearningMemoryRevision) =
            (snapshot.learningMemoryStates ?? [], snapshot.courseKnowledgeProfiles ?? [], snapshot.learningMemoryScopeMigrationVersion ?? 0, snapshot.learningMemoryEntries ?? [], snapshot.learningMemoryRevision ?? 0)
        applyStudySessionsFromSnapshot(snapshot)
        (studySessionScopeMigrationVersion, activeStudySessionID) = (snapshot.studySessionScopeMigrationVersion ?? 0, snapshot.activeStudySessionID)
        if let persistedThreads = snapshot.selectionAskThreads {
            (loadedSelectionAskThreadsFromWorkspaceSnapshot, selectionAskThreads) = (true, persistedThreads)
            selectionAskThreadDefaults.removeObject(forKey: Self.legacySelectionAskThreadsDefaultsKey)
        }
        selectionRemarkRecords = snapshot.selectionRemarkRecords ?? selectionRemarkRecords
        if selectedItem?.isCourseMaterial == false, selectedItem?.isNotebookNote == true { (activeNotebookItemID, selectedItemID) = (selectedItemID, nil) }
        if let activeNotebookItemID, item(withID: activeNotebookItemID)?.isNotebookNote != true { self.activeNotebookItemID = nil }
        materialNotePairings = materialNotePairings.filter { $0.key != $0.value && item(withID: $0.key)?.isCourseMaterial == true && item(withID: $0.value)?.isNotebookNote == true }
        noteMaterialPairings = noteMaterialPairings.filter { $0.key != $0.value && item(withID: $0.key)?.isNotebookNote == true && item(withID: $0.value)?.isCourseMaterial == true }
        if let activeCourseID, course(withID: activeCourseID) == nil { self.activeCourseID = courses.first?.id }
        (modelName, agentProviderID, agentBaseURL, threePaneOrder) = (snapshot.modelName ?? modelName, snapshot.agentProviderID.flatMap(AgentProviderID.init(rawValue:)) ?? agentProviderID, snapshot.agentBaseURL ?? agentBaseURL, snapshot.threePaneOrder.map(WorkspacePaneRole.normalized) ?? threePaneOrder)
        (showReader, showAgent, showNotes, showDailyInspiration, adaptImportedDocumentColors) = (snapshot.showReader ?? true, snapshot.showAgent ?? true, snapshot.showNotes ?? true, snapshot.showDailyInspiration ?? true, snapshot.adaptImportedDocumentColors ?? true)
        if let mode = snapshot.appearanceModeRaw.flatMap(WeiBeiAppearanceMode.init(rawValue:)) { (appearanceMode, WeiBeiThemeRuntime.mode) = (mode, mode) }
        (interfaceLanguage, interfaceTextScale) = (snapshot.interfaceLanguageRaw.flatMap(WeiBeiInterfaceLanguage.init(rawValue:)) ?? interfaceLanguage, snapshot.interfaceTextScaleRaw.flatMap(WeiBeiTypography.TextScale.init(rawValue:)) ?? interfaceTextScale)
        noteText = noteText(for: activeNoteItem)
    }

    private func makePersistedWorkspaceSnapshot() -> (snapshot: PersistedWorkspace, resumePoints: [CourseResumePoint]) {
        commitCurrentReaderLocation()
        captureLastWork()
        let resumePoints = sanitizedCourseResumePoints(), unlinkedMemberships = courseItemMemberships.filter { $0.courseRelativePath == nil }
        let sessions = studySessions.filter { $0.id != freshlyCreatedEmptyStudySessionID || hasConversationContent($0) }.map { session -> StudySession in
            var persisted = sessionMessagePersistence.annotatingMessageCount(session)
            persisted.draft = session.id == activeStudySessionID ? agentDraft : sessionDrafts.textBySession[session.id] ?? session.draft
            return persisted
        }
        let nonSelectionSessions = sessions.filter { !selectionAskThreadIDs.contains($0.id) }
        let activeSessionID = nonSelectionSessions.contains(where: { $0.id == activeStudySessionID }) ? activeStudySessionID : nonSelectionSessions.max(by: { $0.updatedAt < $1.updatedAt })?.id
        let snapshot = PersistedWorkspace(
            lastWork: lastWork, importedItems: importedItems, notesByItemID: notesByItemID, pendingNoteWritesByItemID: pendingNoteWritesByItemID.isEmpty ? nil : pendingNoteWritesByItemID,
            noteBackingContentDigestsByItemID: noteBackingContentDigestsByItemID.isEmpty ? nil : noteBackingContentDigestsByItemID, selectedItemID: selectedItemID,
            readerTabIDs: readerTabIDs.isEmpty ? nil : readerTabIDs, activeNotebookItemID: activeNotebookItemID, courses: courses, courseItemMemberships: unlinkedMemberships.isEmpty ? nil : unlinkedMemberships,
            activeCourseID: activeCourseID, courseLibraryRootPath: courseLibraryRootPath, courseLibraryRootIdentity: courseLibraryRootIdentity, courseLibraryRootBookmarkData: courseLibraryRootBookmarkData,
            noteSourceLinks: noteSourceLinks, materialNotePairings: materialNotePairings, noteMaterialPairings: noteMaterialPairings, studyLocationsByItemID: studyLocationsByItemID,
            studyLocationsByCourseID: studyLocationsByCourseID, courseResumePoints: resumePoints, coursePortableStateRevisions: Self.encodeUUIDMap(coursePortableStateRevisions),
            coursePortableStateDigests: Self.encodeUUIDMap(coursePortableStateDigests), dirtyPortableCourseIDs: Self.sortedUUIDs(dirtyPortableCourseIDs), learningMemoryStates: learningMemoryStates,
            courseKnowledgeProfiles: sanitizedCourseKnowledgeProfiles(), learningMemoryScopeMigrationVersion: learningMemoryScopeMigrationVersion, studySessions: sessions,
            studySessionScopeMigrationVersion: studySessionScopeMigrationVersion, activeStudySessionID: activeSessionID, selectionAskThreads: selectionAskThreads,
            selectionRemarkRecords: selectionRemarkRecords, modelName: modelName, agentProviderID: agentProviderID.rawValue, agentBaseURL: agentBaseURL.isEmpty ? nil : agentBaseURL,
            threePaneOrder: normalizedThreePaneOrder, showReader: showReader, showAgent: showAgent, showNotes: showNotes, showDailyInspiration: showDailyInspiration,
            appearanceModeRaw: appearanceMode.rawValue, adaptImportedDocumentColors: adaptImportedDocumentColors, interfaceLanguageRaw: interfaceLanguage.rawValue, interfaceTextScaleRaw: interfaceTextScale.rawValue
        )
        return (snapshot, resumePoints)
    }

    private func removingCourse(_ courseID: UUID, from source: PersistedWorkspace) -> PersistedWorkspace {
        var w = source
        let removedIDs = Set(w.importedItems.compactMap { if case .courseOwned(let owner, _) = $0.storage, owner == courseID { $0.id } else { nil } })
        w.importedItems.removeAll { removedIDs.contains($0.id) }
        (w.notesByItemID, w.pendingNoteWritesByItemID, w.noteBackingContentDigestsByItemID, w.studyLocationsByItemID) = (w.notesByItemID.filter { !removedIDs.contains($0.key) }, w.pendingNoteWritesByItemID?.filter { !removedIDs.contains($0.key) }, w.noteBackingContentDigestsByItemID?.filter { !removedIDs.contains($0.key) }, w.studyLocationsByItemID?.filter { !removedIDs.contains($0.key) })
        if w.selectedItemID.map(removedIDs.contains) == true { w.selectedItemID = w.importedItems.first?.id }
        if w.activeNotebookItemID.map(removedIDs.contains) == true { w.activeNotebookItemID = w.importedItems.first(where: \.isNotebookNote)?.id }
        w.courses?.removeAll { $0.id == courseID }
        w.courseItemMemberships?.removeAll { $0.courseID == courseID }
        if w.activeCourseID == courseID { w.activeCourseID = w.courses?.first?.id }
        w.noteSourceLinks?.removeAll { removedIDs.contains($0.noteItemID) || removedIDs.contains($0.sourceItemID) }
        (w.materialNotePairings, w.noteMaterialPairings) = (w.materialNotePairings?.filter { !removedIDs.contains($0.key) && !removedIDs.contains($0.value) }, w.noteMaterialPairings?.filter { !removedIDs.contains($0.key) && !removedIDs.contains($0.value) })
        w.studyLocationsByCourseID?.removeValue(forKey: courseID.uuidString)
        w.courseResumePoints?.removeAll { $0.courseID == courseID }
        let portableKey = courseID.uuidString.lowercased()
        w.coursePortableStateRevisions?.removeValue(forKey: portableKey)
        w.coursePortableStateDigests?.removeValue(forKey: portableKey)
        w.dirtyPortableCourseIDs?.removeAll { $0 == courseID }
        w.learningMemoryStates?.removeAll { $0.scope == .course(courseID) }
        w.courseKnowledgeProfiles?.removeAll { $0.courseID == courseID }
        for index in w.studySessions?.indices ?? 0..<0 {
            w.studySessions?[index].relatedCourseIDs.removeAll { $0 == courseID }
            w.studySessions?[index].focusItemIDs.removeAll { removedIDs.contains($0) }
            if w.studySessions?[index].materialItemID.map(removedIDs.contains) == true { w.studySessions?[index].materialItemID = nil }
        }
        w.selectionAskThreads?.removeAll { $0.itemID.map(removedIDs.contains) == true }
        w.selectionRemarkRecords?.removeAll { $0.courseID == courseID || $0.itemID.map(removedIDs.contains) == true }
        return w
    }

    private func makeWorkspacePersistenceRequest(generation: UInt64, skippingPortableCourseIDs: Set<UUID>) throws -> (request: WorkspacePersistenceRequest, resumePoints: [CourseResumePoint]) {
        var persisted = makePersistedWorkspaceSnapshot()
        if let removingCourseID = workspacePersistenceRemovingCourseID {
            persisted.snapshot = removingCourse(removingCourseID, from: persisted.snapshot)
            persisted.resumePoints = persisted.snapshot.courseResumePoints ?? []
        }
        let removingCourseIDs = workspacePersistenceRemovingCourseID.map { Set([$0]) } ?? []
        let requestedCourseIDs = persistedWorkspaceCourseIDs.intersection(Set(courses.map(\.id))).subtracting(skippingPortableCourseIDs).subtracting(removingCourseIDs)
        let inputs = courses.compactMap { c -> CoursePortableStateSaveInput? in
            requestedCourseIDs.contains(c.id) ? CoursePortableStateSaveInput(courseID: c.id, rootURL: resolvedCourseRootURLs[c.id], knownRevision: coursePortableStateRevisions[c.id], knownDigest: coursePortableStateDigests[c.id]) : nil
        }
        let sessionPayloads = try sessionMessagePersistence.writes(for: persisted.snapshot.studySessions ?? [])
        let request = WorkspacePersistenceRequest(generation: generation, workspace: persisted.snapshot, courseItemMemberships: courseItemMemberships, storageURL: storageURL, portableInputs: inputs, requiredPortableCourseIDs: Set(activeCourseFileMutationCounts.keys).intersection(requestedCourseIDs), blockedPortableCourseIDs: blockedPortableCourseIDs.subtracting(removingCourseIDs), oversizedPortableCourseIDs: oversizedPortableCourseIDs.subtracting(removingCourseIDs), needsPortableBootstrap: needsPortableCourseStateBootstrap, sessionMessageWrites: sessionPayloads.writes, sessionMessageDeletions: sessionPayloads.deletions)
        return (request, persisted.resumePoints)
    }

    nonisolated private static func writeWorkspaceSnapshot(_ data: Data, to url: URL) throws {
        WorkspaceSnapshotRecovery.rotateBackups(primary: url)
        try data.write(to: url, options: [.atomic])
    }
    /// Queue a coalesced snapshot write. Call a flush API when the caller needs a disk receipt.
    func save() { scheduleDebouncedWorkspaceSave() }
    private func prepareImmediateWorkspacePersistence(skippingPortableCourseIDs: Set<UUID> = []) {
        pendingWorkspaceSaveTask?.cancel()
        (pendingWorkspaceSaveTask, workspacePersistenceSkippingCourseIDs) = (nil, skippingPortableCourseIDs)
        workspaceSaveGeneration &+= 1
    }
    private func startImmediateWorkspaceSave() -> Task<Bool, Never> {
        checkpointActiveAgentStreamingText()
        prepareImmediateWorkspacePersistence()
        return startWorkspacePersistenceLoop()
    }
    /// Only for synchronous lifecycle callbacks. Async callers must await the save directly.
    @discardableResult func flushPendingWorkspaceSave() -> Bool {
        let save = startImmediateWorkspaceSave()
        return (try? waitForCourseFileOperation { await save.value }) ?? false
    }
    @discardableResult func flushPendingWorkspaceSaveAsync() async -> Bool {
        await startImmediateWorkspaceSave().value
    }
    @discardableResult func persistWorkspaceNow(skippingPortableCourseIDs: Set<UUID> = []) async -> Bool {
        prepareImmediateWorkspacePersistence(skippingPortableCourseIDs: skippingPortableCourseIDs)
        return await startWorkspacePersistenceLoop().value
    }
    func persistWorkspaceRemovingCourse(_ courseID: UUID) async -> Bool {
        guard workspacePersistenceRemovingCourseID == nil else { return false }
        let prev = (coursePortableStateRevisions[courseID], coursePortableStateDigests[courseID], dirtyPortableCourseIDs.contains(courseID), blockedPortableCourseIDs.contains(courseID), oversizedPortableCourseIDs.contains(courseID), persistedWorkspaceCourseIDs.contains(courseID))
        (workspacePersistenceRemovingCourseID, workspaceRemovalCommitObserved) = (courseID, false)
        defer { (workspacePersistenceRemovingCourseID, workspaceRemovalCommitObserved) = (nil, false) }
        guard await persistWorkspaceNow() else {
            if workspaceRemovalCommitObserved {
                scheduleDebouncedWorkspaceSave()
                return true
            }
            (coursePortableStateRevisions[courseID], coursePortableStateDigests[courseID]) = (prev.0, prev.1)
            func restore(_ flag: Bool, in set: inout Set<UUID>) { if flag { set.insert(courseID) } else { set.remove(courseID) } }
            restore(prev.2, in: &dirtyPortableCourseIDs)
            restore(prev.3, in: &blockedPortableCourseIDs)
            restore(prev.4, in: &oversizedPortableCourseIDs)
            restore(prev.5, in: &persistedWorkspaceCourseIDs)
            return false
        }
        return true
    }
    private func scheduleDebouncedWorkspaceSave() {
        workspaceSaveGeneration &+= 1
        workspacePersistenceSkippingCourseIDs = []
        let generation = workspaceSaveGeneration
        pendingWorkspaceSaveTask?.cancel()
        pendingWorkspaceSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.workspaceSaveDebounceNanoseconds ?? 280_000_000)
            guard let self, !Task.isCancelled, self.workspaceSaveGeneration == generation else { return }
            _ = await self.startWorkspacePersistenceLoop().value
        }
    }
    private func startWorkspacePersistenceLoop() -> Task<Bool, Never> {
        if let workspacePersistenceTask { return workspacePersistenceTask }
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer { self.workspacePersistenceTask = nil }
            while true {
                let generation = self.workspaceSaveGeneration
                let saved = await self.performWorkspacePersistence(generation: generation, skippingPortableCourseIDs: self.workspacePersistenceSkippingCourseIDs)
                guard self.workspaceSaveGeneration != generation else { return saved }
                self.pendingWorkspaceSaveTask?.cancel()
                self.pendingWorkspaceSaveTask = nil
            }
        }
        workspacePersistenceTask = task
        return task
    }

    private func performWorkspacePersistence(generation: UInt64, skippingPortableCourseIDs: Set<UUID> = []) async -> Bool {
        let publishSpan = WeiBeiPerf.begin("workspace.save_transaction_to_ui_publish")
        var publishOutcome = "failed"
        defer { WeiBeiPerf.end(publishSpan, extra: "outcome=\(publishOutcome) generation=\(generation)") }
        func failSave(_ kind: WorkspaceSaveFailure.Kind, zh: String, en: String, reason: String? = nil) -> Bool {
            noteEditorWorkspaceSaveFailed(reportWorkspaceSaveFailure(kind, ui(zh, en), reason: reason))
            return false
        }
        func failPortableSave(_ reason: String?) -> Bool {
            failSave(.coursePortableStateUnsaved, zh: "这门课的记录没有成功保存。内容仍保留在魏碑里，但还没写入磁盘；请先不要退出，然后重试。", en: "Portable course state was not saved. This change remains in the current session but is not safely stored yet; do not close it, and retry.", reason: reason)
        }
        func superseded() -> Bool {
            publishOutcome = "superseded"
            return true
        }
        let prepared: (request: WorkspacePersistenceRequest, resumePoints: [CourseResumePoint])
        let snapshotSpan = WeiBeiPerf.begin("workspace.save_snapshot")
        do {
            prepared = try makeWorkspacePersistenceRequest(generation: generation, skippingPortableCourseIDs: skippingPortableCourseIDs)
            WeiBeiPerf.end(snapshotSpan, extra: "outcome=completed generation=\(generation)")
        } catch {
            WeiBeiPerf.end(snapshotSpan, extra: "outcome=failed generation=\(generation)")
            return failPortableSave(error.localizedDescription)
        }
        let noteEditorSaveReceipt = makeNoteEditorWorkspaceSaveReceipt(prepared.request.workspace)
        let result = await courseProjectFileWorker.persistWorkspace(prepared.request, portableStateWriter: { [coursePortableStateWriter, courseProjectMutationHook] data, url, directoryIdentity, previousData in
            try coursePortableStateWriter(data, url, directoryIdentity, previousData) { try courseProjectMutationHook(.beforeCoursePortableStateCASPlacement) }
        }, workspaceSnapshotWriter: workspaceSnapshotWriter)
        if result.failure == nil, let removingCourseID = workspacePersistenceRemovingCourseID,
           prepared.request.workspace.courses?.contains(where: { $0.id == removingCourseID }) != true { workspaceRemovalCommitObserved = true }
        lastWorkspacePersistenceRanOnMainThread = result.ranOnMainThread
        if case .stale? = result.failure { return superseded() }
        if workspaceSaveGeneration != generation {
            func mergeSet(_ committed: Set<UUID>, _ requested: Set<UUID>, _ live: Set<UUID>) -> Set<UUID> {
                let changed = requested.symmetricDifference(live)
                return committed.subtracting(changed).union(live.intersection(changed))
            }
            func mergeMap<Value: Equatable>(_ committed: [UUID: Value], _ requested: [UUID: Value], _ live: [UUID: Value]) -> [UUID: Value] {
                var merged = committed
                for key in Set(requested.keys).union(live.keys) where requested[key] != live[key] { merged[key] = live[key] }
                return merged
            }
            let req = prepared.request.workspace
            (coursePortableStateRevisions, coursePortableStateDigests, dirtyPortableCourseIDs, blockedPortableCourseIDs, oversizedPortableCourseIDs) = (
                mergeMap(result.portableStateRevisions, Self.decodeUUIDMap(req.coursePortableStateRevisions), coursePortableStateRevisions),
                mergeMap(result.portableStateDigests, Self.decodeUUIDMap(req.coursePortableStateDigests), coursePortableStateDigests),
                mergeSet(result.dirtyPortableCourseIDs, Set(req.dirtyPortableCourseIDs ?? []), dirtyPortableCourseIDs),
                mergeSet(result.blockedPortableCourseIDs, prepared.request.blockedPortableCourseIDs, blockedPortableCourseIDs),
                mergeSet(result.oversizedPortableCourseIDs, prepared.request.oversizedPortableCourseIDs, oversizedPortableCourseIDs)
            )
            if needsPortableCourseStateBootstrap == prepared.request.needsPortableBootstrap { needsPortableCourseStateBootstrap = result.needsPortableBootstrap }
        } else {
            (coursePortableStateRevisions, coursePortableStateDigests, dirtyPortableCourseIDs, blockedPortableCourseIDs, oversizedPortableCourseIDs, needsPortableCourseStateBootstrap) = (result.portableStateRevisions, result.portableStateDigests, result.dirtyPortableCourseIDs, result.blockedPortableCourseIDs, result.oversizedPortableCourseIDs, result.needsPortableBootstrap)
        }
        if let failure = result.failure {
            switch failure {
            case .portableState(let detail): return failPortableSave(detail)
            case .workspace(let detail): return failSave(.workspaceChangesUnwritten, zh: "这门课的更改还没写入磁盘。内容仍保留在魏碑里，但还没写入磁盘；请先不要退出，然后重试。", en: "Course changes were not saved to disk. This change remains in the current session but is not safely stored yet; do not close it, and retry.", reason: detail)
            case .rollbackConflict: return failSave(.courseStateConcurrentConflict, zh: "保存时发现另一处也在修改，魏碑已停止覆盖。内容仍保留在魏碑里，但还没写入磁盘；请先不要退出，然后重试。", en: "A concurrent change was detected while committing course state, so WeiBei stopped overwriting. This change remains in the current session; resolve the conflict, then retry.")
            case .stale: return superseded()
            }
        }
        persistedWorkspaceCourseIDs = result.persistedCourseIDs
        cleanupPersistedCourseTrashReceipts()
        guard workspaceSaveGeneration == generation else { return superseded() }
        courseResumePoints = prepared.resumePoints
        sessionMessagePersistence.noteSuccessfulPersist(writes: prepared.request.sessionMessageWrites, deletions: prepared.request.sessionMessageDeletions)
        if !oversizedPortableCourseIDs.isEmpty { reportWorkspaceSaveFailure(.coursePortableStateOversized, ui("工作台内容已保存，但这门课的记录超过 32 MB；课程文件夹里的原记录保持不变。请精简对话或未写入的草稿后再试。", "The workspace was saved, but a portable course state exceeds 32 MB. The state in the course folder was left unchanged. Reduce course chats or pending drafts, then retry.")) }
        else if !blockedPortableCourseIDs.isEmpty { reportWorkspaceSaveFailure(.coursePortableStateBlocked, ui("工作台内容已保存，但课程文件夹里的课程记录无法安全更新；原记录已保留。请处理冲突或损坏后再试。", "The workspace was saved, but the course state in the course folder could not be updated safely. The original state was preserved. Resolve the conflict or damage, then retry.")) }
        else { workspaceSaveFailure = nil }
        (needsSelectionAskThreadsWorkspaceMigration, loadedSelectionAskThreadsFromWorkspaceSnapshot) = (false, true)
        if shouldRemoveLegacySelectionAskThreadsAfterSave {
            selectionAskThreadDefaults.removeObject(forKey: Self.legacySelectionAskThreadsDefaultsKey)
            shouldRemoveLegacySelectionAskThreadsAfterSave = false
        }
        publishOutcome = "completed"
        noteEditorDidPersistWorkspace(noteEditorSaveReceipt)
        return true
    }

#if DEBUG
    func verifyBackgroundWorkspacePersistenceForSelfCheck(courseID: UUID) throws -> Bool {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return try waitForCourseFileOperation {
            var observedRealFailure = false
            let failureObservation = self.$workspaceSaveFailure.sink { if $0 != nil { observedRealFailure = true } }
            defer { withExtendedLifetime(failureObservation) {} }
            let initialRevision = self.coursePortableStateRevisions[courseID], untouchedCourseID = UUID()
            guard let courseIndex = self.courseIndex(withID: courseID) else { return false }
            self.blockedPortableCourseIDs.insert(untouchedCourseID)
            self.oversizedPortableCourseIDs.insert(untouchedCourseID)
            (self.courses[courseIndex].title, self.courses[courseIndex].updatedAt, self.modelName) = ("后台保存课程（第一代）", Date(), "background-save-generation-one")
            self.workspaceSaveGeneration &+= 1
            let firstGeneration = self.workspaceSaveGeneration
            await self.courseProjectFileWorker.prepareWorkspacePersistenceGateForSelfCheck(generation: firstGeneration)
            await self.courseProjectFileWorker.failWorkspacePersistenceForSelfCheck(generation: firstGeneration)
            let persistenceLoop = self.startWorkspacePersistenceLoop()
            await self.courseProjectFileWorker.waitUntilWorkspacePersistenceEnteredForSelfCheck(generation: firstGeneration)
            (self.courses[courseIndex].title, self.courses[courseIndex].updatedAt, self.modelName) = ("后台保存课程（第二代）", Date(), "background-save-generation-two")
            self.workspaceSaveGeneration &+= 1
            let joinedPersistenceLoop = self.startWorkspacePersistenceLoop()
            await self.courseProjectFileWorker.releaseWorkspacePersistenceForSelfCheck(generation: firstGeneration)
            guard await joinedPersistenceLoop.value, await persistenceLoop.value else { return false }
            let persisted = try JSONDecoder().decode(PersistedWorkspace.self, from: try Data(contentsOf: self.storageURL))
            return self.lastWorkspacePersistenceRanOnMainThread == false && persisted.modelName == "background-save-generation-two" && persisted.courses?.first(where: { $0.id == courseID })?.title == "后台保存课程（第二代）" && self.coursePortableStateRevisions[courseID] == (initialRevision ?? 0) + 1 && observedRealFailure && self.blockedPortableCourseIDs.contains(untouchedCourseID) && self.oversizedPortableCourseIDs.contains(untouchedCourseID)
        }
    }
#endif
}
