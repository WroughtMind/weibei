import Combine
import Darwin
import Foundation
@testable import WeiBei
import WeiBeiCore

enum ImportedIdentitySelfCheck {
    @MainActor
    static func run() throws {
        try launchAndPrimaryEntriesStartBlank()
        try editorSelectionWaitsForCommandAndAcceptedSnapshot()
        try paneAndInteractionStateDoNotInvalidateWorkspaceStore()
        try agentFailureMessagesExposeOnlyUserFacingDetails()
        try storageModelsDecodeLegacySnapshotsAndRoundTrip()
        try selectionThreadMigrationWaitsForWorkspaceCommit()
        try duplicateIdentityMigrationPreservesConflictingDrafts()
        try duplicateIdentityPreservesConflictingStorageMetadata()
        try offlineLegacyPathMigratesWhenItReturns()
        try legacyChatScopesMigrateOnceAndPersist()
        try failedLearningMemoryMigrationKeepsLegacySnapshotRecoverable()
        try learningMemoryEditsPreserveFullTextAndRetrySave()
        try courseResumePointRestoresOneAtomicLearningScene()
        try runWithContext("改名后沿用当前文件身份并保留归属") {
            try renameUsesLiveFileIdentityAndKeepsAffiliations()
        }
        try runWithContext("新路径无身份时不沿用旧 identity") {
            try renameDoesNotKeepOriginalIdentityWhenNewPathHasNone()
        }
        try runWithContext("回滚解析失败时不回填旧 identity") {
            try renameRollbackDoesNotFillOriginalIdentityWhenResolverMisses()
        }
    }

    private static func runWithContext(_ label: String, _ operation: () throws -> Void) throws {
        do {
            try operation()
        } catch {
            throw CheckError.failed("\(label)：\(error.localizedDescription)")
        }
    }

    @MainActor
    private static func renameNotebookNoteAndWait(
        _ store: WorkspaceStore,
        itemID: String,
        to title: String
    ) throws {
        let task = store.renameNotebookNote(itemID: itemID, to: title)
        _ = try store.waitForCourseFileOperation { await task?.value }
    }

    @MainActor
    private static func editorSelectionWaitsForCommandAndAcceptedSnapshot() throws {
        let fixture = try WorkspaceFixture(name: "durable-editor-selection")
        defer { fixture.remove() }

        let notes = ["A", "B"].map { name in
            makeItem(
                id: "internal-note-\(name.lowercased())",
                title: "\(name) 笔记",
                subtitle: "\(name) 笔记",
                kind: .text,
                isNotebookNote: true,
                storage: .common(relativePath: "")
            )
        }
        let (noteA, noteB) = (notes[0], notes[1])
        try fixture.write(PersistedWorkspace(
            importedItems: notes,
            notesByItemID: [noteA.id: "# A笔记\n\n旧正文", noteB.id: "# B笔记\n\n正文"],
            activeNotebookItemID: noteA.id
        ))

        var rejectsWorkspaceWrite = false
        let store = fixture.makeStore(workspaceSnapshotWriter: { data, url in
            if rejectsWorkspaceWrite { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: [.atomic])
        })

        store.noteEditingSession.replaceDocument(with: noteA.id)
        var requests = [NoteEditorSnapshotRequest]()
        let bridgeToken = store.noteEditingSession.bindSnapshotRequestHandler { requests.append($0) }
        defer { store.noteEditingSession.unbindSnapshotRequestHandler(bridgeToken) }

        try check(
            store.noteEditingSession.receive(NoteEditorDirtyChangedEvent(
                documentID: noteA.id,
                documentGeneration: store.noteEditingSession.documentGeneration,
                revision: 1,
                dirty: true
            )),
            "A 的脏正文事件没有被编辑会话接收"
        )
        rejectsWorkspaceWrite = true
        store.select(itemID: noteB.id)
        let request = try require(requests.first, "脏正文切换没有请求真实快照")
        let latestA = "# A笔记\n\n最后一段编辑"
        try deliverSnapshot(request, markdown: latestA, to: store.noteEditingSession)
        try waitForCondition("等待写入失败状态超时") { store.canRetryPendingNoteSelection }
        let snapshotAfterFailure = try fixture.readSnapshot()
        try check(
            store.activeNoteItemID == noteA.id && snapshotAfterFailure.notesByItemID[noteA.id] != latestA,
            "工作区写入失败后离开了 A，或把内存快照误当成安全保存"
        )

        rejectsWorkspaceWrite = false
        requests.removeAll()
        store.retryPendingNoteSelection()
        let retry = try require(requests.first, "重试没有重新请求真实快照")
        try deliverSnapshot(retry, markdown: latestA, to: store.noteEditingSession)
        try waitForCondition("等待恢复写入超时") { store.activeNoteItemID == noteB.id }

        store.select(itemID: noteA.id)
        let snapshotAfterRetry = try fixture.readSnapshot()
        try check(
            store.noteText == latestA && snapshotAfterRetry.notesByItemID[noteA.id] == latestA,
            "重开 A 后最新正文不完整"
        )
    }

    @MainActor
    private static func agentFailureMessagesExposeOnlyUserFacingDetails() throws {
        let internalFailure = NativeLLMFailure(
            code: "protocol_failure",
            message: "before_agent_start failed in /private/tmp/AgentResources/extension.ts while running get_state"
        )
        let internalMessage = AgentFailureKind.classify(internalFailure).userMessage(
            language: .chinese,
            userFacingDetail: WorkspaceStore.userFacingAgentFailureDetail(for: internalFailure),
            draftPreserved: true
        )
        let forbiddenInternalText = [
            "/private", "/tmp", "extension.ts", "before_agent_start", "get_state", "PI 通信",
        ]
        try check(
            forbiddenInternalText.allSatisfy { !internalMessage.contains($0) },
            "Agent 内部路径或协议细节进入了用户失败气泡"
        )

        let authenticationFailure = NativeLLMFailure(
            code: "unauthorized",
            status: 401,
            message: "HTTP 401 refresh_token_reused provider response"
        )
        let authenticationKind = AgentFailureKind.classify(authenticationFailure)
        let authenticationMessage = authenticationKind.userMessage(
            language: .chinese,
            userFacingDetail: WorkspaceStore.userFacingAgentFailureDetail(for: authenticationFailure)
        )
        try check(
            authenticationKind == .unauthorized
                && !authenticationMessage.isEmpty
                && !authenticationMessage.contains("refresh_token_reused"),
            "认证失败没有保留安全的重新登录指引"
        )

        let targetFailure = WorkspaceStore.AgentConversationTargetError(
            message: "发送前 Chat 已经切换，这条问题没有发到其他 Chat。"
        )
        let targetMessage = AgentFailureKind.generic.userMessage(
            language: .chinese,
            userFacingDetail: WorkspaceStore.userFacingAgentFailureDetail(for: targetFailure)
        )
        try check(
            targetMessage.contains("发送前 Chat 已经切换"),
            "魏碑生成的可操作 Chat 状态没有进入安全失败气泡"
        )

        let resourceFailure = NativeAgentResourcesError.missing("system_prompt")
        let chineseResourceMessage = WorkspaceStore.agentFailureMessage(
            for: resourceFailure,
            kind: .generic,
            language: .chinese
        )
        let englishResourceMessage = WorkspaceStore.agentFailureMessage(
            for: resourceFailure,
            kind: .generic,
            language: .english
        )
        try check(
            chineseResourceMessage == "Agent 组件不完整，无法启动；请修复或重装魏碑"
                && englishResourceMessage == "Agent components are incomplete, so the Agent cannot start. Repair or reinstall WeiBei."
                && !englishResourceMessage.contains("组件")
                && !englishResourceMessage.contains("system.md"),
            "Agent 组件错误没有遵循当前界面语言或泄露了资源细节"
        )
    }

    @MainActor
    private static func launchAndPrimaryEntriesStartBlank() throws {
        let fixture = try WorkspaceFixture(name: "blank-primary-entries")
        defer { fixture.remove() }

        let materialURL = try fixture.writeImport("上次文稿.txt", contents: "上次打开的文稿")
        let noteURL = try fixture.writeImport("上次笔记.md", contents: "# 上次打开的笔记")
        let material = makeItem(id: "launch-material", title: "上次文稿", kind: .text, url: materialURL)
        let note = makeItem(
            id: "launch-note",
            title: "上次笔记",
            kind: .markdown,
            url: noteURL,
            isNotebookNote: true
        )
        let oldChat = StudySession(
            title: "上次会话",
            messages: [AgentMessage(role: .user, text: "上次问题", source: nil)]
        )
        try fixture.write(PersistedWorkspace(
            importedItems: [material, note],
            selectedItemID: material.id,
            activeNotebookItemID: note.id,
            studySessions: [oldChat],
            activeStudySessionID: oldChat.id,
            showReader: true,
            showAgent: true,
            showNotes: true
        ))

        let store = fixture.makeStore(startsAtBlankEntries: true)
        try check(
            store.selectedMaterialItem == nil
                && store.activeNoteItem == nil
                && !store.showReader
                && !store.showAgent
                && !store.showNotes,
            "冷启动恢复了上次具体内容或栏位，没有停在空白入口"
        )
        try check(
            store.activeStudySession?.messages.isEmpty == true
                && store.activeStudySessionID != oldChat.id
                && store.historicalStudySessions.contains { $0.id == oldChat.id },
            "冷启动没有创建空白 Chat，或错误删除了旧会话"
        )

        try assertToggleCycle(
            times: 6,
            expectedOdd: true,
            toggle: { store.toggleReader() },
            isOpen: { store.showReader },
            label: "文稿入口"
        )
        try check(!store.showReader, "文稿入口连续点击后状态错误")
        try assertToggleCycle(
            times: 6,
            expectedOdd: true,
            toggle: { store.toggleAgent() },
            isOpen: { store.showAgent },
            label: "Chat 入口"
        )
        try check(!store.showAgent, "Chat 入口连续点击后状态错误")

        store.selectionContext = SelectionContext(
            text: "开关自检选区",
            source: .document,
            ownerTitle: material.title,
            itemID: material.id
        )
        store.toggleAgent()
        try check(store.showAgent, "存在选区时，Chat 入口第一次点击没有打开栏位")
        store.toggleAgent()
        try check(!store.showAgent, "存在选区时，Chat 入口第二次点击没有关闭栏位")
        store.selectionContext = nil

        try assertToggleCycle(
            times: 6,
            expectedOdd: true,
            toggle: { store.toggleNotes() },
            isOpen: { store.showNotes },
            label: "笔记入口"
        )
        try check(!store.showNotes, "笔记入口连续点击后状态错误")

        store.openContextualItem(material.id, kind: .material)
        store.openContextualItem(note.id, kind: .note)
        try assertToggleCycle(
            times: 4,
            expectedOdd: false,
            toggle: { store.toggleReader() },
            isOpen: { store.showReader },
            label: "已有文稿—笔记配对时，文稿入口"
        )
        try assertToggleCycle(
            times: 4,
            expectedOdd: false,
            toggle: { store.toggleNotes() },
            isOpen: { store.showNotes },
            label: "已有文稿—笔记配对时，笔记入口"
        )

        store.showContextualBrowser(.note)
        try check(
            store.notePickerPresented
                && store.activeNoteItem?.id == note.id
                && store.selectedMaterialItem?.id == material.id,
            "笔记选择器未保留当前笔记；note=\(store.activeNoteItem?.id ?? "nil") material=\(store.selectedMaterialItem?.id ?? "nil")"
        )
        store.openContextualItem(note.id, kind: .note)
        store.showContextualBrowser(.material)
        try check(
            store.materialPickerPresented
                && store.selectedMaterialItem?.id == material.id
                && store.activeNoteItem?.id == note.id,
            "文稿列表应保留当前阅读现场"
        )
    }

    private static func assertToggleCycle(
        times: Int,
        expectedOdd: Bool,
        toggle: () -> Void,
        isOpen: () -> Bool,
        label: String
    ) throws {
        for click in 1...times {
            toggle()
            let expected = click.isMultiple(of: 2) ? !expectedOdd : expectedOdd
            try check(isOpen() == expected, "\(label)第 \(click) 次点击没有切换栏位")
        }
    }

    /// Phase 3 红线：pane / interaction 子对象变更绝不转发 WorkspaceStore.objectWillChange。
    @MainActor
    private static func paneAndInteractionStateDoNotInvalidateWorkspaceStore() throws {
        let fixture = try WorkspaceFixture(name: "pane-interaction-isolation")
        defer { fixture.remove() }
        let store = fixture.makeStore(startsAtBlankEntries: true)

        var workspaceChanges = 0
        var paneChanges = 0
        var interactionChanges = 0
        let workspaceObservation = store.objectWillChange.sink { workspaceChanges += 1 }
        let paneObservation = store.paneState.objectWillChange.sink { paneChanges += 1 }
        let interactionObservation = store.interaction.objectWillChange.sink { interactionChanges += 1 }
        defer {
            withExtendedLifetime((workspaceObservation, paneObservation, interactionObservation)) {}
        }

        store.showReader = false
        store.showAgent = true
        store.showNotes = false
        store.paneState.setDocumentPanes(reader: store.showReader, agent: true, notes: true)
        store.focusedPane = .agent
        store.focusRequest += 1
        store.showDocumentSearch = true

        store.selectionContext = SelectionContext(text: "隔离自检选区", source: .document, ownerTitle: "资料")
        store.pinnedFloatingAgent = true
        store.keepFloatingSelectionForAnswer = true
        store.agentSurface = .selectionFloat
        store.selectionAnchor = SelectionPopoverAnchor(x: 8, y: 16)

        try check(workspaceChanges == 0, "pane/interaction 变更错误触发了 WorkspaceStore.objectWillChange")
        try check(paneChanges > 0, "paneState 未发布可见性/焦点变更")
        try check(interactionChanges > 0, "interaction 未发布选区/浮层变更")

        // 同时关闭笔记和对话只发布一次。
        let beforeRight = paneChanges
        store.paneState.setDocumentPanes(reader: store.showReader, agent: false, notes: false)
        try check(
            paneChanges == beforeRight + 1,
            "多栏显隐未收敛为单次 paneState 发布（实际 +\(paneChanges - beforeRight)）"
        )
        try check(!store.showAgent && !store.showNotes, "笔记和对话未同时关闭")
    }

    @MainActor
    private static func courseResumePointRestoresOneAtomicLearningScene() throws {
        let fixture = try WorkspaceFixture(name: "course-resume-point")
        defer { fixture.remove() }

        let materialURL = try fixture.writeImport(
            "通用资料/shared.html",
            contents: "<h1 id=\"a\">A</h1><h1 id=\"b\">B</h1>"
        )
        let noteURL = try fixture.writeImport("通用笔记/course-a-note.md", contents: "# 课程 A 笔记")
        let otherMaterialURL = try fixture.writeImport("通用资料/course-b.txt", contents: "课程 B 文稿")
        let otherNoteURL = try fixture.writeImport("通用笔记/course-b-note.md", contents: "# 课程 B 笔记")

        let libraryIdentity = makeIdentity(800, volumeID: 80, birthBase: 8_000, nanos: 80)
        let materialIdentity = makeIdentity(801, volumeID: 80, birthBase: 8_001, nanos: 81)
        let noteIdentity = makeIdentity(802, volumeID: 80, birthBase: 8_002, nanos: 82)
        let otherMaterialIdentity = makeIdentity(803, volumeID: 80, birthBase: 8_003, nanos: 83)
        let otherNoteIdentity = makeIdentity(804, volumeID: 80, birthBase: 8_004, nanos: 84)

        let courseA = Course(id: UUID(), title: "课程 A")
        let courseB = Course(id: UUID(), title: "课程 B")
        let chatOnlyCourse = Course(id: UUID(), title: "仅对话课程")
        let materialOnlyCourse = Course(id: UUID(), title: "仅文稿课程")

        let material = makeItem(
            id: "resume-shared-material",
            title: "共享文稿",
            kind: .html,
            url: materialURL,
            identity: materialIdentity,
            storage: .common(relativePath: "通用资料/shared.html")
        )
        let note = makeItem(
            id: "resume-course-a-note",
            title: "课程 A 笔记",
            kind: .markdown,
            url: noteURL,
            identity: noteIdentity,
            isNotebookNote: true,
            storage: .common(relativePath: "通用笔记/course-a-note.md")
        )
        let otherMaterial = makeItem(
            id: "resume-course-b-material",
            title: "课程 B 文稿",
            kind: .text,
            url: otherMaterialURL,
            identity: otherMaterialIdentity,
            storage: .common(relativePath: "通用资料/course-b.txt")
        )
        let otherNote = makeItem(
            id: "resume-course-b-note",
            title: "课程 B 笔记",
            kind: .markdown,
            url: otherNoteURL,
            identity: otherNoteIdentity,
            isNotebookNote: true,
            storage: .common(relativePath: "通用笔记/course-b-note.md")
        )
        let chatA1 = StudySession(
            id: UUID(),
            title: "课程 A Chat 1",
            messages: [AgentMessage(role: .user, text: "A1", source: nil)],
            courseID: courseA.id
        )
        let chatA2 = StudySession(
            id: UUID(),
            title: "课程 A Chat 2",
            messages: [AgentMessage(role: .user, text: "A2", source: nil)],
            courseID: courseA.id
        )
        let chatB = StudySession(
            id: UUID(),
            title: "课程 B Chat",
            messages: [AgentMessage(role: .user, text: "B", source: nil)],
            courseID: courseB.id
        )
        let chatOnly = StudySession(
            id: UUID(),
            title: "仅对话 Chat",
            messages: [AgentMessage(role: .user, text: "只聊课程", source: nil)],
            courseID: chatOnlyCourse.id
        )
        try fixture.write(PersistedWorkspace(
            importedItems: [material, note, otherMaterial, otherNote],
            courses: [courseA, courseB, chatOnlyCourse, materialOnlyCourse],
            courseItemMemberships: [
                CourseItemMembership(courseID: courseA.id, itemID: material.id),
                CourseItemMembership(courseID: courseB.id, itemID: material.id),
                CourseItemMembership(courseID: materialOnlyCourse.id, itemID: material.id),
                CourseItemMembership(courseID: courseA.id, itemID: note.id),
                CourseItemMembership(courseID: courseB.id, itemID: otherMaterial.id),
                CourseItemMembership(courseID: courseB.id, itemID: otherNote.id),
            ],
            activeCourseID: courseB.id,
            courseLibraryRootPath: fixture.importsDirectory.path,
            courseLibraryRootIdentity: libraryIdentity,
            courseLibraryRootBookmarkData: Data("library-root".utf8),
            studySessions: [chatA1, chatA2, chatB, chatOnly],
            studySessionScopeMigrationVersion: 1,
            activeStudySessionID: chatB.id
        ))

        let identityByPath: [String: ImportedFileIdentity] = [
            materialURL.path: materialIdentity,
            noteURL.path: noteIdentity,
            otherMaterialURL.path: otherMaterialIdentity,
            otherNoteURL.path: otherNoteIdentity,
            fixture.importsDirectory.path: libraryIdentity,
        ]
        func makeStore(
            workspaceSnapshotWriter: @escaping (Data, URL) throws -> Void = {
                try $0.write(to: $1, options: [.atomic])
            }
        ) -> WorkspaceStore {
            WorkspaceStore(
                workspaceDirectory: fixture.workspaceDirectory,
                importedFileIdentityResolver: { identityByPath[$0.path] },
                courseRootBookmarkResolver: { _ in
                    CourseProjectResolvedBookmark(url: fixture.importsDirectory, isStale: false)
                },
                courseSecurityScopeStarter: { _ in true },
                courseSecurityScopeStopper: { _ in },
                workspaceSnapshotWriter: workspaceSnapshotWriter,
                selectionAskThreadDefaults: fixture.selectionAskThreadDefaults,
                // 多个 store 实例共享同一 workspace.json；对账在本用例末尾经
                // reconcileCourseFilesForSelfCheck 显式覆盖，不依赖后台任务。
                startsCourseFileMaintenance: false
            )
        }

        let store = makeStore()
        store.activateCourse(courseA.id)
        try check(store.openCourseMaterial(material.id), "课程 A 无法打开共享文稿")
        store.updateReaderHTMLLocation(id: "section-a", title: "A 段", reason: "scroll")
        store.openCourseNote(note.id)
        try check(
            store.activateStudySession(chatA2.id, expectedCourseID: courseA.id, expectedScopeNeedsReview: false),
            "课程 A 无法切到指定 Chat"
        )
        store.paneState.setDocumentPanes(reader: true, agent: false, notes: false)
        store.updateReaderHTMLLocation(id: "section-a-deep", title: "A 深读段", reason: "scroll")
        store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
        let captureStartedAt = Date()
        try check(
            store.activateStudySession(chatA1.id, expectedCourseID: courseA.id, expectedScopeNeedsReview: false)
                && store.activateStudySession(chatA2.id, expectedCourseID: courseA.id, expectedScopeNeedsReview: false),
            "单开对话栏时无法切换并返回原对话"
        )
        let captureFinishedAt = Date()
        let pointA = try require(store.courseResumePoint(for: courseA.id), "课程 A 没有保存学习现场")
        try check(
            pointA.materialLocation?.locationID == "section-a-deep"
                && pointA.chatID == chatA2.id
                && pointA.noteItemID == note.id
                && pointA.savedAt.timeIntervalSince(captureStartedAt) >= 0
                && captureFinishedAt.timeIntervalSince(pointA.savedAt) >= 0,
            "单开阅读栏更新位置时丢掉了同一现场的对话或笔记"
        )

        store.activateCourse(courseB.id)
        try check(store.openCourseMaterial(material.id), "课程 B 无法打开共享文稿")
        try check(
            store.courseResumePoint(for: courseB.id)?.materialLocation?.locationID == nil
                && store.readerLocationID == nil,
            "课程 B 首次打开共享文稿时继承了课程 A 的位置"
        )
        store.updateReaderHTMLLocation(id: "section-b", title: "B 段", reason: "scroll")
        try check(
            store.activateStudySession(chatB.id, expectedCourseID: courseB.id, expectedScopeNeedsReview: false),
            "课程 B 无法切到自己的 Chat"
        )
        let pointB = try require(store.courseResumePoint(for: courseB.id), "课程 B 没有保存学习现场")
        try check(
            pointB.materialLocation?.locationID == "section-b"
                && pointB.chatID == chatB.id
                && pointB.noteItemID == nil,
            "共享文稿的课程 B 位置或 Chat 串进了课程 A"
        )
        try check(
            store.courseResumePoint(for: courseA.id)?.materialLocation?.locationID == "section-a-deep",
            "课程 B 的共享文稿位置覆盖了课程 A 的恢复位置"
        )

        try check(store.flushPendingWorkspaceSave(), "课程学习现场无法写入磁盘")
        let reopened = makeStore()
        try check(
            reopened.courseResumePoint(for: courseA.id) == pointA
                && reopened.courseResumePoint(for: courseB.id) == pointB,
            "重开后课程学习现场不一致"
        )

        try verifyCrossCourseQuestionRoutingAndRetry(
            makeStore: { makeStore(workspaceSnapshotWriter: $0) },
            courseA: courseA,
            courseB: courseB,
            note: note,
            chatA2: chatA2
        )

        let sessionCountBeforeReading = reopened.studySessions.count
        reopened.activateCourse(courseB.id)
        try check(reopened.openCourseMaterial(otherMaterial.id), "无法准备课程 B 的对照文稿")
        reopened.openCourseNote(otherNote.id)
        reopened.paneState.setDocumentPanes(reader: true, agent: true, notes: true)
        reopened.threePaneOrder = [.reader, .notes, .agent]
        let paneOrderBeforeReading = reopened.threePaneOrder
        reopened.presentCourseWorkspace(.hub, courseID: courseA.id)
        let chatBBeforeReading = try require(
            reopened.studySessions.first { $0.id == chatB.id },
            "重开后课程 B Chat 丢失"
        )
        try check(
            reopened.resumeCourseReading(courseA.id)
                && reopened.activeStudySessionID == chatB.id
                && reopened.selectedMaterialItem?.id == material.id
                && reopened.readerLocationID == "section-a-deep"
                && reopened.activeNotebookItemID == note.id
                && reopened.studySessions.first(where: { $0.id == chatB.id }) == chatBBeforeReading
                && reopened.studySessions.count == sessionCountBeforeReading
                && reopened.threePaneOrder == paneOrderBeforeReading
                && reopened.focusedPane == .reader
                && reopened.showReader && reopened.showAgent && reopened.showNotes
                && !reopened.courseWorkspacePresented,
            "继续阅读切换或改写了当前 Chat，或没有原样恢复课程 A 的位置、笔记和栏位顺序"
        )
        reopened.updateReaderHTMLLocation(id: "section-a-resumed", title: "A 继续阅读", reason: "scroll")
        try check(
            reopened.courseResumePoint(for: courseA.id)?.chatID == chatA2.id
                && reopened.courseResumePoint(for: courseA.id)?.noteItemID == note.id,
            "继续阅读后滚动时丢掉了原课程 Chat 或笔记"
        )

        reopened.activateCourse(courseB.id)
        try check(reopened.openCourseMaterial(otherMaterial.id, in: courseB.id), "无法准备继续对话前的课程 B 文稿现场")
        reopened.updateReaderHTMLLocation(id: "section-b-current", title: "B 当前阅读", reason: "scroll")
        reopened.openCourseNote(otherNote.id, in: courseB.id)
        let materialBeforeConversation = reopened.selectedMaterialItem?.id
        let locationBeforeConversation = reopened.readerLocationID
        let noteBeforeConversation = reopened.activeNotebookItemID
        reopened.presentCourseWorkspace(.hub, courseID: courseA.id)
        try check(
            reopened.resumeCourseConversation(courseA.id)
                && reopened.activeStudySessionID == chatA2.id
                && reopened.selectedMaterialItem?.id == materialBeforeConversation
                && reopened.readerLocationID == locationBeforeConversation
                && reopened.activeNotebookItemID == noteBeforeConversation
                && reopened.focusedPane == .agent
                && reopened.showReader && reopened.showAgent && reopened.showNotes
                && reopened.studySessions.count == sessionCountBeforeReading,
            "继续对话没有恢复精确 Chat，或覆盖了当前文稿、阅读位置和笔记现场"
        )

        try check(
            reopened.activateStudySession(chatOnly.id, expectedCourseID: chatOnlyCourse.id, expectedScopeNeedsReview: false),
            "无法准备仅有 Chat 的课程现场"
        )
        reopened.presentCourseWorkspace(.hub, courseID: chatOnlyCourse.id)
        try check(
            reopened.courseResumePoint(for: chatOnlyCourse.id)?.materialLocation == nil
                && reopened.courseResumePoint(for: chatOnlyCourse.id)?.noteItemID == nil
                && reopened.resumeCourseConversation(chatOnlyCourse.id)
                && reopened.activeStudySessionID == chatOnly.id
                && !reopened.courseWorkspacePresented,
            "仅有 Chat 的课程不能恢复对话"
        )

        reopened.activateCourse(materialOnlyCourse.id)
        try check(reopened.openCourseMaterial(material.id), "无法准备仅有文稿的课程现场")
        reopened.updateReaderHTMLLocation(id: "section-material-only", title: "仅文稿位置", reason: "scroll")
        reopened.presentCourseWorkspace(.hub, courseID: materialOnlyCourse.id)
        try check(
            reopened.courseResumePoint(for: materialOnlyCourse.id)?.chatID == nil
                && reopened.courseResumePoint(for: materialOnlyCourse.id)?.noteItemID == nil
                && reopened.resumeCourseReading(materialOnlyCourse.id)
                && reopened.readerLocationID == "section-material-only"
                && !reopened.courseWorkspacePresented,
            "仅有文稿的课程不能恢复阅读"
        )

        try check(
            reopened.activateStudySession(chatA2.id, expectedCourseID: courseA.id, expectedScopeNeedsReview: false),
            "可选状态检查后无法返回课程 A Chat"
        )
        try FileManager.default.removeItem(at: materialURL)
        reopened.presentCourseWorkspace(.hub, courseID: courseA.id)
        // 灰态保护：模拟两个对账周期后再移除（计划 §5 阶段2）。
        if reopened.importedItems.contains(where: { $0.id == material.id }) {
            reopened.fileMissingSinceByItemID[material.id] = Date().addingTimeInterval(-7)
            try reopened.reconcileCourseFilesForSelfCheck(courseID: courseA.id)
        }
        try check(
            !reopened.resumeCourseReading(courseA.id)
                && reopened.courseWorkspacePresented
                && !reopened.importedItems.contains { $0.id == material.id },
            "资料库可用时删除文稿没有去掉条目，或错误离开了课程首页"
        )
        try check(
            reopened.resumeCourseConversation(courseA.id)
                && !reopened.courseWorkspacePresented
                && reopened.activeStudySessionID == chatA2.id,
            "文稿删除后不应阻止恢复同一课程 Chat"
        )

        reopened.deleteStudySession(chatA2.id)
        try check(
            reopened.courseResumePoint(for: courseA.id)?.chatID == nil
                && reopened.courseResumePoint(for: courseA.id)?.noteItemID == note.id,
            "删除 Chat 时错误丢掉了仍有效的笔记现场"
        )
        reopened.removeCourseRegistrationImmediatelyForSelfCheck(courseB.id)
        try check(reopened.courseResumePoint(for: courseB.id) == nil, "删除课程后仍残留课程学习现场")
    }

    @MainActor
    private static func verifyCrossCourseQuestionRoutingAndRetry(
        makeStore: @MainActor (@escaping (Data, URL) throws -> Void) -> WorkspaceStore,
        courseA: Course,
        courseB: Course,
        note: StudyItem,
        chatA2: StudySession
    ) throws {
        var rejectsCourseQuestionSave = false
        var rejectedCourseQuestionSaves = 0
        let courseQuestionStore = makeStore { data, url in
            if rejectsCourseQuestionSave {
                rejectedCourseQuestionSaves += 1
                throw CheckError.failed("预期中的课程相关问题保存失败")
            }
            try data.write(to: url, options: [.atomic])
        }
        courseQuestionStore.modelName = "test-model"
        var attemptedRequests = [StudyAgentRequest]()
        courseQuestionStore.selfCheckAgentResponder = { request in
            attemptedRequests.append(request)
            throw CheckError.failed("预期中的请求失败，用于验证原 Chat 重试")
        }
        defer {
            courseQuestionStore.selfCheckAgentResponder = nil
            courseQuestionStore.cancelAllAgentRequests()
        }

        courseQuestionStore.activateCourse(courseA.id)
        courseQuestionStore.openCourseNote(note.id)
        try check(
            courseQuestionStore.activateStudySession(chatA2.id, expectedCourseID: courseA.id, expectedScopeNeedsReview: false),
            "无法准备课程空间复用的全局 Chat"
        )
        let originalChatID = try require(courseQuestionStore.activeStudySessionID, "课程相关问题前没有活动 Chat")
        let originalSessionCount = courseQuestionStore.studySessions.count
        let originalMessages = try require(courseQuestionStore.activeStudySession?.messages, "课程相关问题前没有活动 Chat 历史")

        courseQuestionStore.presentCourseWorkspace(.hub, courseID: courseB.id)
        try check(
            courseQuestionStore.activeStudySessionID == originalChatID
                && courseQuestionStore.studySessions.count == originalSessionCount
                && courseQuestionStore.activeNotebookItemID == note.id,
            "打开另一门课程改变了全局 Chat 或清掉了原课程焦点"
        )

        let question = "在课程 B 的对话栏继续当前对话"
        rejectsCourseQuestionSave = true
        courseQuestionStore.activeCourseID = courseB.id
        courseQuestionStore.dismissCourseWorkspace(restoringFocus: false)
        courseQuestionStore.focus(.agent)
        courseQuestionStore.saveComposerDraft(question, for: originalChatID)
        courseQuestionStore.submitAgentDraft(targetCourseID: courseB.id)
        let routedChatID = courseQuestionStore.activeStudySessionID
        courseQuestionStore.submitAgentDraft(targetCourseID: courseB.id)
        try check(courseQuestionStore.agentDraft == question, "准备期间重复发送覆盖了原问题")
        try waitForCondition("对话保存失败时没有提供发送选择") {
            courseQuestionStore.userOperationRisks.pendingRequest != nil
        }
        try check(attemptedRequests.isEmpty, "用户尚未选择继续就发送了课程相关问题")
        let sendRisk = try require(courseQuestionStore.userOperationRisks.pendingRequest, "发送风险提示丢失")
        courseQuestionStore.userOperationRisks.respond(to: sendRisk.id, continuing: true)

        let failure = try waitForInterruptedReply(
            in: courseQuestionStore,
            question: question,
            requireSingleMatch: false,
            isIdle: { !courseQuestionStore.isAskingAgent },
            timeoutMessage: "用户选择继续后课程相关问题没有到达请求执行入口"
        )
        let routedMessages = try require(courseQuestionStore.activeStudySession?.messages, "课程相关问题后活动 Chat 丢失")
        try check(
            attemptedRequests.count == 1
                && attemptedRequests.first?.question == question
                && attemptedRequests.first?.projectScope.courseID == courseB.id.uuidString.lowercased()
                && courseQuestionStore.userOperationRisks.pendingRequest == nil
                && courseQuestionStore.workspaceSaveError != nil,
            "未保存的课程相关问题没有按用户选择发送，或重复确认、隐去了保存失败"
        )
        try check(
            routedChatID == originalChatID
                && courseQuestionStore.activeStudySessionID == originalChatID
                && courseQuestionStore.studySessions.count == originalSessionCount
                && Array(routedMessages.prefix(originalMessages.count)) == originalMessages
                && routedMessages.contains { $0.role == .user && $0.text == question },
            "课程相关问题新建了第二个 Chat 或破坏了原历史"
        )
        try check(
            failure.origin?.chatID == originalChatID && failure.origin?.courseID == courseB.id,
            "课程相关问题失败后丢掉了原 Chat 或目标课程"
        )
        try check(
            Set(courseQuestionStore.activeStudySession?.relatedCourseIDs ?? []) == Set([courseA.id, courseB.id]),
            "全局 Chat 错记或漏记了本轮实际使用的课程"
        )
        try check(
            courseQuestionStore.courseResumePoint(for: courseA.id)?.chatID == originalChatID
                && courseQuestionStore.courseResumePoint(for: courseB.id)?.chatID == originalChatID,
            "A/B 课程恢复点没有指向同一条全局 Chat"
        )

        let rejectedSavesBeforeRetry = rejectedCourseQuestionSaves
        courseQuestionStore.retryAgentRequest(question, targetCourseID: failure.origin?.courseID)
        try waitForCondition("保存仍然失败时重试没有提供发送选择") {
            courseQuestionStore.userOperationRisks.pendingRequest != nil
        }
        try check(attemptedRequests.count == 1, "重试未获用户同意就发送了问题")
        let retryRisk = try require(courseQuestionStore.userOperationRisks.pendingRequest, "重试风险提示丢失")
        courseQuestionStore.userOperationRisks.respond(to: retryRisk.id, continuing: true)

        let retryFailure = try waitForInterruptedReply(
            in: courseQuestionStore,
            question: question,
            requireSingleMatch: true,
            isIdle: { !courseQuestionStore.isAgentRunning(in: originalChatID) },
            timeoutMessage: "选择继续后课程相关问题重试没有到达请求执行入口"
        )
        try check(
            courseQuestionStore.activeStudySessionID == originalChatID
                && courseQuestionStore.studySessions.count == originalSessionCount
                && retryFailure.id == failure.id
                && courseQuestionStore.activeStudySession?.messages.count == routedMessages.count
                && rejectedCourseQuestionSaves > rejectedSavesBeforeRetry
                && attemptedRequests.count == 2
                && attemptedRequests.last?.question == question
                && attemptedRequests.last?.projectScope.courseID == courseB.id.uuidString.lowercased()
                && courseQuestionStore.userOperationRisks.pendingRequest == nil
                && retryFailure.origin?.chatID == originalChatID
                && retryFailure.origin?.courseID == courseB.id,
            "课程相关问题重试换了 Chat 或退回旧课程焦点"
        )

        rejectsCourseQuestionSave = false
        try check(courseQuestionStore.flushPendingWorkspaceSave(), "全局 Chat 跨课程关联无法在失败恢复后落盘")
        var recoveredRequest: StudyAgentRequest?
        courseQuestionStore.selfCheckAgentResponder = { request in
            recoveredRequest = request
            return StudyAgentReply(text: "保存恢复后的回答")
        }
        courseQuestionStore.retryAgentRequest(question, targetCourseID: courseB.id)
        try waitForCondition("保存恢复后无法重试原问题") {
            !courseQuestionStore.isAgentRunning(in: originalChatID)
        }
        try check(
            recoveredRequest?.reusingLastUserMessage == true
                && recoveredRequest?.question == question
                && recoveredRequest?.projectScope.courseID == courseB.id.uuidString.lowercased()
                && courseQuestionStore.activeStudySession?.messages.count == routedMessages.count
                && courseQuestionStore.activeStudySession?.messages.last?.id == failure.id
                && courseQuestionStore.activeStudySession?.messages.last?.completionState == .completed,
            "保存恢复后重复了可见消息、丢失了已发送请求的重试上下文或改变了目标课程"
        )

        let reopenedCourseQuestionStore = makeStore { try $0.write(to: $1, options: [.atomic]) }
        try check(
            reopenedCourseQuestionStore.studySessions.count == originalSessionCount
                && reopenedCourseQuestionStore.activeStudySessionID == originalChatID
                && reopenedCourseQuestionStore.activeStudySession?.messages.count == routedMessages.count
                && reopenedCourseQuestionStore.activeStudySession?.messages.last?.id == failure.id
                && reopenedCourseQuestionStore.activeStudySession?.messages.last?.text == "保存恢复后的回答"
                && reopenedCourseQuestionStore.activeStudySession?.messages.last?.completionState == .completed
                && Set(reopenedCourseQuestionStore.activeStudySession?.relatedCourseIDs ?? []) == Set([courseA.id, courseB.id])
                && reopenedCourseQuestionStore.courseResumePoint(for: courseA.id)?.chatID == originalChatID
                && reopenedCourseQuestionStore.courseResumePoint(for: courseB.id)?.chatID == originalChatID,
            "重开后回答没有真正保存，或全局 Chat 与 A/B 课程恢复点没有保持同一身份"
        )
    }

    @MainActor
    private static func waitForInterruptedReply(
        in store: WorkspaceStore,
        question: String,
        requireSingleMatch: Bool,
        isIdle: () -> Bool,
        timeoutMessage: String
    ) throws -> AgentMessage {
        let deadline = Date(timeIntervalSinceNow: 20)
        var matched: AgentMessage?
        repeat {
            let failures = store.activeStudySession?.messages.filter {
                $0.role == .assistant && $0.retryQuestion == question && $0.completionState == .interrupted
            } ?? []
            let candidate = requireSingleMatch ? (failures.count == 1 ? failures.last : nil) : failures.last
            if let candidate, isIdle() {
                matched = candidate
                break
            }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        } while Date() < deadline
        return try require(matched, timeoutMessage)
    }

    @MainActor
    private static func failedLearningMemoryMigrationKeepsLegacySnapshotRecoverable() throws {
        let fixture = try WorkspaceFixture(name: "learning-memory-migration-failure")
        defer { fixture.remove() }

        let course = Course(id: UUID(), title: "迁移恢复课程")
        let session = StudySession(id: UUID(), title: "迁移恢复 Chat", courseID: course.id, scopeNeedsReview: false)
        let memory = LearningMemoryEntry(
            kind: .confusion,
            text: "迁移失败后仍要保留",
            evidence: "旧工作区",
            origin: .agentInference,
            sessionID: session.id
        )
        try fixture.write(PersistedWorkspace(
            courses: [course],
            learningMemoryEntries: [memory],
            learningMemoryRevision: 3,
            studySessions: [session],
            studySessionScopeMigrationVersion: 1,
            activeStudySessionID: session.id
        ))

        do {
            let failedStore = fixture.makeStore(workspaceSnapshotWriter: { _, _ in
                throw CheckError.failed("预期中的迁移保存失败")
            })
            try waitForCondition("学习记忆迁移没有触发预期中的保存失败") { failedStore.workspaceSaveError != nil }
            try check(
                failedStore.learningMemoryEntries(in: .course(course.id)).map(\.id) == [memory.id],
                "保存失败时内存中的旧记忆无法继续使用"
            )
            let unchangedSnapshot = try fixture.readSnapshot()
            try check(
                unchangedSnapshot.learningMemoryEntries?.map(\.id) == [memory.id]
                    && unchangedSnapshot.learningMemoryStates == nil
                    && unchangedSnapshot.learningMemoryScopeMigrationVersion == nil,
                "迁移保存失败破坏了旧工作区快照"
            )
        }

        let recoveredStore = fixture.makeStore()
        try waitForCondition("保存恢复后旧记忆迁移没有完成真实落盘") {
            guard let snapshot = try? fixture.readSnapshot() else { return false }
            return snapshot.learningMemoryEntries == nil && snapshot.learningMemoryScopeMigrationVersion == 1
        }
        try check(
            recoveredStore.learningMemoryEntries(in: .course(course.id)).map(\.id) == [memory.id]
                && recoveredStore.learningMemoryRevision(in: .course(course.id)) == 1,
            "保存恢复后旧记忆无法安全重试迁移"
        )
    }

    @MainActor
    private static func learningMemoryEditsPreserveFullTextAndRetrySave() throws {
        final class SaveSwitch: @unchecked Sendable {
            private let lock = NSLock()
            private var failsAfterNextWrite = false
            func arm() { lock.withLock { failsAfterNextWrite = true } }
            func write(_ data: Data, to url: URL) throws {
                let shouldFail = lock.withLock {
                    defer { failsAfterNextWrite = false }
                    return failsAfterNextWrite
                }
                if shouldFail { throw CheckError.failed("预期中的学习记忆保存失败") }
                WorkspaceSnapshotRecovery.rotateBackups(primary: url)
                try data.write(to: url, options: [.atomic])
            }
        }

        let fixture = try WorkspaceFixture(name: "learning-memory-edit-save")
        defer { fixture.remove() }

        let memory = LearningMemoryEntry(kind: .confusion, text: "旧内容", evidence: "旧工作区", origin: .agentInference)
        let scope = LearningMemoryScope.course(UUID())
        try fixture.write(PersistedWorkspace(
            learningMemoryStates: [ScopedLearningMemoryState(scope: scope, revision: 1, entries: [memory])],
            learningMemoryScopeMigrationVersion: 1,
            studySessionScopeMigrationVersion: 2
        ))

        let saveSwitch = SaveSwitch()
        let store = fixture.makeStore(workspaceSnapshotWriter: { try saveSwitch.write($0, to: $1) })
        let fullText = String(repeating: "这段学习记忆需要完整保留。", count: 80)
        let savedFullText = try store.waitForCourseFileOperation { await store.updateLearningMemory(memory.id, in: scope, kind: .progress, text: fullText) }
        let fullTextSnapshot = try fixture.readSnapshot()
        try check(
            savedFullText
                && store.learningMemoryEntries(in: scope).first?.text == fullText
                && fullTextSnapshot.learningMemoryStates?.first?.entries.first?.text == fullText,
            "用户学习记忆没有完整保存全文"
        )

        saveSwitch.arm()
        let editedText = "已完成第一轮复习"
        try check(
            !(try store.waitForCourseFileOperation { await store.updateLearningMemory(memory.id, in: scope, kind: .progress, text: editedText) })
                && store.workspaceSaveError != nil,
            "学习记忆写盘失败却返回成功"
        )
        try check(
            try fixture.readSnapshot().learningMemoryStates?.first?.entries.first?.text == fullText,
            "学习记忆保存失败破坏了旧快照"
        )

        try check(
            try store.waitForCourseFileOperation { await store.updateLearningMemory(memory.id, in: scope, kind: .progress, text: editedText) },
            "学习记忆修改没有写入正式工作区快照"
        )
        try check(
            try fixture.readSnapshot().learningMemoryStates?.first?.entries.first?.text == editedText,
            "学习记忆重试成功后没有落盘"
        )

        let revisionBeforeDelete = store.learningMemoryRevision(in: scope)
        saveSwitch.arm()
        try check(
            !(try store.waitForCourseFileOperation { await store.deleteLearningMemory(memory.id, in: scope) })
                && store.learningMemoryEntries(in: scope).first?.text == editedText
                && store.learningMemoryRevision(in: scope) == revisionBeforeDelete,
            "删除学习记忆写盘失败后没有恢复条目和修订号"
        )
        let reopenedAfterFailure = fixture.makeStore()
        try check(
            reopenedAfterFailure.learningMemoryEntries(in: scope).first?.text == editedText
                && reopenedAfterFailure.learningMemoryRevision(in: scope) == revisionBeforeDelete,
            "删除失败后的回滚没有经过正式异步写盘，重开后条目或修订丢失"
        )
        try check(try store.waitForCourseFileOperation { await store.deleteLearningMemory(memory.id, in: scope) }, "用户无法删除单条学习记忆")
        let snapshotAfterDelete = try fixture.readSnapshot()
        try check(
            store.learningMemoryEntries(in: scope).isEmpty
                && snapshotAfterDelete.learningMemoryStates?.first?.entries.isEmpty == true
                && store.learningMemoryRevision(in: scope) == revisionBeforeDelete + 1,
            "删除单条学习记忆后没有同步更新内存、修订号和落盘快照"
        )
    }

    @MainActor
    private static func legacyChatScopesMigrateOnceAndPersist() throws {
        let fixture = try WorkspaceFixture(name: "legacy-chat-scope")
        defer { fixture.remove() }

        let courseA = Course(id: UUID(), title: "课程 A")
        let courseB = Course(id: UUID(), title: "课程 B")
        let uniqueItem = makeItem(id: "legacy-chat-unique", title: "课程 A 文稿", subtitle: "a.txt", kind: .text)
        let sharedItem = makeItem(id: "legacy-chat-shared", title: "共享文稿", subtitle: "shared.txt", kind: .text)
        let uniqueCourseBItem = makeItem(id: "legacy-chat-unique-b", title: "课程 B 文稿", subtitle: "b.txt", kind: .text)
        let orphanItem = makeItem(id: "legacy-chat-orphan", title: "未归类文稿", subtitle: "orphan.txt", kind: .text)

        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let updatedAt = Date(timeIntervalSince1970: 1_700_000_100)
        let uniqueSession = StudySession(
            id: UUID(),
            title: "只属于课程 A",
            messages: [AgentMessage(role: .user, text: "解释课程 A", source: nil, createdAt: createdAt)],
            focusItemIDs: [uniqueItem.id],
            materialItemID: uniqueItem.id,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
        let sharedSession = StudySession(
            id: UUID(),
            title: "共享文稿对话",
            messages: [AgentMessage(role: .user, text: "这份共享文稿讲什么", source: nil)],
            focusItemIDs: [sharedItem.id],
            materialItemID: sharedItem.id
        )
        let courseBSession = StudySession(
            id: UUID(),
            title: "只属于课程 B",
            messages: [AgentMessage(role: .user, text: "解释课程 B", source: nil)],
            focusItemIDs: [uniqueCourseBItem.id],
            materialItemID: uniqueCourseBItem.id
        )
        let orphanSession = StudySession(
            id: UUID(),
            title: "没有课程证据",
            messages: [AgentMessage(role: .user, text: "继续", source: nil)],
            focusItemIDs: [orphanItem.id],
            materialItemID: orphanItem.id
        )
        let blankSession = StudySession(id: UUID(), title: "新学习会话")

        let courseLearningMemory = LearningMemoryEntry(
            kind: .nextStep, text: "继续完成课程 A 的复习", evidence: "当前 Chat 中的学习建议",
            origin: .agentInference, sessionID: uniqueSession.id
        )
        let ambiguousLearningMemory = LearningMemoryEntry(
            kind: .confusion, text: "共享文稿属于哪门课还不明确", evidence: "共享文稿 Chat",
            origin: .userStatement, sessionID: sharedSession.id
        )
        let orphanLearningMemory = LearningMemoryEntry(
            kind: .goal, text: "先保留无法归类的学习目标", evidence: "旧 Chat 已经不存在",
            origin: .agentInference, sessionID: UUID()
        )
        let courseBLearningMemory = LearningMemoryEntry(
            kind: .understood, text: "已经理解课程 B 的第一章", evidence: "课程 B Chat",
            origin: .agentInference, sessionID: courseBSession.id
        )

        let snapshot = PersistedWorkspace(
            importedItems: [uniqueItem, sharedItem, uniqueCourseBItem, orphanItem],
            selectedItemID: uniqueItem.id,
            courses: [courseA, courseB],
            courseItemMemberships: [
                CourseItemMembership(courseID: courseA.id, itemID: uniqueItem.id),
                CourseItemMembership(courseID: courseA.id, itemID: sharedItem.id),
                CourseItemMembership(courseID: courseB.id, itemID: sharedItem.id),
                CourseItemMembership(courseID: courseB.id, itemID: uniqueCourseBItem.id),
            ],
            activeCourseID: courseB.id,
            learningMemoryEntries: [
                courseLearningMemory, courseBLearningMemory, ambiguousLearningMemory, orphanLearningMemory,
            ],
            learningMemoryRevision: 7,
            studySessions: [uniqueSession, courseBSession, sharedSession, orphanSession, blankSession],
            activeStudySessionID: uniqueSession.id
        )
        let encoded = try JSONEncoder().encode(snapshot)
        var legacyObject = try require(JSONSerialization.jsonObject(with: encoded) as? [String: Any], "无法建立旧 Chat 迁移样本")
        var legacySessions = try require(legacyObject["studySessions"] as? [[String: Any]], "旧 Chat 迁移样本缺少会话")
        for index in legacySessions.indices {
            legacySessions[index].removeValue(forKey: "relatedCourseIDs")
            legacySessions[index].removeValue(forKey: "courseID")
            legacySessions[index].removeValue(forKey: "scopeNeedsReview")
        }
        legacyObject["studySessions"] = legacySessions
        legacyObject.removeValue(forKey: "studySessionScopeMigrationVersion")
        try fixture.writeRawWorkspace(try JSONSerialization.data(withJSONObject: legacyObject))

        let store = fixture.makeStore()
        let migratedUnique = try require(store.studySessions.first { $0.id == uniqueSession.id }, "唯一课程旧 Chat 在迁移时丢失")
        let migratedShared = try require(store.studySessions.first { $0.id == sharedSession.id }, "共享文稿旧 Chat 在迁移时丢失")
        let migratedOrphan = try require(store.studySessions.first { $0.id == orphanSession.id }, "无归属旧 Chat 在迁移时丢失")
        let migratedBlank = try require(store.studySessions.first { $0.id == blankSession.id }, "空白旧 Chat 在迁移时丢失")

        try check(migratedUnique.relatedCourseIDs == [courseA.id], "唯一课程旧 Chat 没有迁入唯一课程")
        try check(Set(migratedShared.relatedCourseIDs) == Set([courseA.id, courseB.id]), "共享文稿旧 Chat 没有同时关联真实相关课程")
        try check(migratedOrphan.relatedCourseIDs.isEmpty, "无课程证据的旧 Chat 被猜测关联")
        try check(migratedBlank.relatedCourseIDs.isEmpty, "无内容空白旧 Chat 不应关联课程")
        try check(migratedUnique.title == uniqueSession.title, "旧 Chat 迁移改变了标题")
        try check(migratedUnique.messages == uniqueSession.messages, "旧 Chat 迁移改变了消息")
        try check(migratedUnique.createdAt == createdAt, "旧 Chat 迁移改变了创建时间")
        try check(migratedUnique.updatedAt == updatedAt, "旧 Chat 迁移改变了更新时间")
        try check(
            Set(store.sessionsTouchingCourse(courseA.id).map(\.id)) == Set([uniqueSession.id, sharedSession.id])
                && Set(store.sessionsTouchingCourse(courseB.id).map(\.id)) == Set([courseBSession.id, sharedSession.id]),
            "课程记录没有按旧 Chat 的真实资料证据恢复多课程关联"
        )

        let courseMemories = store.learningMemoryEntries(in: .course(courseA.id))
        let courseBMemories = store.learningMemoryEntries(in: .course(courseB.id))
        let globalMemories = store.learningMemoryEntries(in: .global)
        try check(courseMemories.map(\.id) == [courseLearningMemory.id], "唯一课程旧记忆没有迁入来源 Chat 的课程")
        try check(courseBMemories.map(\.id) == [courseBLearningMemory.id], "课程 B 旧记忆没有保持独立作用域")
        try check(
            Set(globalMemories.map(\.id)) == Set([ambiguousLearningMemory.id, orphanLearningMemory.id]),
            "共享、待归类或孤儿旧记忆没有保留为全局记忆"
        )
        let allMemories = courseMemories + courseBMemories + globalMemories
        try check(
            Set(allMemories.map(\.id)).count == 4 && allMemories.allSatisfy { $0.revisions?.first?.actor == .migration },
            "旧记忆迁移复制了稳定 ID，或没有留下迁移历史"
        )

        try waitForCondition("旧 Chat 或旧记忆迁移没有完成真实落盘") {
            guard let snapshot = try? fixture.readSnapshot() else { return false }
            return snapshot.studySessionScopeMigrationVersion == 2
                && snapshot.learningMemoryScopeMigrationVersion == 1
                && snapshot.learningMemoryEntries == nil
        }
        let migratedSnapshot = try fixture.readSnapshot()
        try check(
            migratedSnapshot.studySessionScopeMigrationVersion == 2
                && migratedSnapshot.learningMemoryScopeMigrationVersion == 1
                && migratedSnapshot.learningMemoryStates?.count == 3
                && migratedSnapshot.learningMemoryEntries == nil
                && migratedSnapshot.learningMemoryRevision == nil,
            "旧 Chat 或旧记忆迁移没有写入可重复识别的新格式"
        )

        let reopened = fixture.makeStore()
        // 外置后重开只预载当前会话；对齐后再比，避免把懒加载误判成二次迁移。
        reopened.ensureAllStudySessionMessagesLoaded()
        store.ensureAllStudySessionMessagesLoaded()
        try check(reopened.studySessions == store.studySessions, "重开工作区后旧 Chat 迁移结果发生二次漂移")
        try check(reopened.learningMemoryStates == store.learningMemoryStates, "重开工作区后旧记忆迁移发生重复或作用域漂移")

        let globalRevisionBeforeCourseEdit = reopened.learningMemoryRevision(in: .global)
        let courseBRevisionBeforeCourseEdit = reopened.learningMemoryRevision(in: .course(courseB.id))
        let courseRevisionBeforeEdit = reopened.learningMemoryRevision(in: .course(courseA.id))
        let edited = try reopened.waitForCourseFileOperation {
            await reopened.updateLearningMemory(courseLearningMemory.id, in: .course(courseA.id), kind: .understood, text: "已经完成课程 A 的第一轮复习")
        }
        try check(edited, "用户无法修改课程记忆")
        let editedCourseMemory = try require(
            reopened.learningMemoryEntries(in: .course(courseA.id)).first { $0.id == courseLearningMemory.id },
            "用户修改课程记忆后稳定 ID 丢失"
        )
        try check(
            editedCourseMemory.kind == .understood
                && editedCourseMemory.text == "已经完成课程 A 的第一轮复习"
                && editedCourseMemory.revisions?.last?.actor == .user
                && reopened.learningMemoryRevision(in: .course(courseA.id)) == courseRevisionBeforeEdit + 1
                && reopened.learningMemoryRevision(in: .course(courseB.id)) == courseBRevisionBeforeCourseEdit
                && reopened.learningMemoryRevision(in: .global) == globalRevisionBeforeCourseEdit,
            "用户修改没有追加历史，或错误推进了其他作用域修订号"
        )

        try check(
            reopened.activateStudySession(uniqueSession.id, expectedCourseID: courseA.id, expectedScopeNeedsReview: false),
            "无法激活已迁移的旧 Chat"
        )
        let courseSessionID = reopened.createStudySession(courseID: courseA.id)?.id
        try check(reopened.activeStudySession?.relatedCourseIDs.isEmpty == true, "新建 Chat 被入口课程提前固定作用域")
        try check(
            reopened.activateStudySession(sharedSession.id, expectedCourseID: nil, expectedScopeNeedsReview: true),
            "无法激活关联多课程的旧 Chat"
        )
        try check(
            Set(reopened.activeStudySession?.relatedCourseIDs ?? []) == Set([courseA.id, courseB.id]),
            "关联多课程的旧 Chat 被强行归入单一课程"
        )
        try check(
            courseSessionID.map { sessionID in !reopened.studySessions.contains { $0.id == sessionID } } == true,
            "未发送消息的空白 Chat 在切换后被错误保存"
        )
        reopened.createStudySession(courseID: nil)
        try check(reopened.activeStudySession?.relatedCourseIDs.isEmpty == true, "新建统一 Chat 继承了旧会话课程关联")

        reopened.removeCourseRegistrationImmediatelyForSelfCheck(courseA.id)
        try check(
            reopened.studySessions.contains { $0.id == uniqueSession.id && !$0.relatedCourseIDs.contains(courseA.id) },
            "从魏碑移除课程时删除了统一 Chat，或残留课程关联"
        )
        try check(
            reopened.studySessions.first { $0.id == sharedSession.id }?.relatedCourseIDs == [courseB.id],
            "移除课程时破坏了 Chat 与其他课程的关联"
        )
        try check(reopened.learningMemoryEntries(in: .course(courseA.id)).isEmpty, "从魏碑移除课程后仍残留课程学习记忆")
    }

    private static func storageModelsDecodeLegacySnapshotsAndRoundTrip() throws {
        let legacyExternalData = Data(
            """
            {"id":"file:/tmp/legacy.txt","title":"旧资料","subtitle":"legacy.txt","kind":"text","urlPath":"/tmp/legacy.txt","isSample":false,"isNotebookNote":false}
            """.utf8
        )
        do {
            _ = try JSONDecoder().decode(StudyItem.self, from: legacyExternalData)
            throw CheckError.failed("缺少 storage 的条目仍被当成有效资料")
        } catch CheckError.failed(let message) {
            throw CheckError.failed(message)
        } catch {
            // Old snapshots without storage are discarded, not guessed.
        }

        let legacySampleData = Data(
            """
            {"id":"sample","title":"内置样例","subtitle":"样例","kind":"html","urlPath":null,"isSample":true}
            """.utf8
        )
        let legacySample = try JSONDecoder().decode(StudyItem.self, from: legacySampleData)
        try check(legacySample.storage == .bundledSample, "旧内置样例被误标成外部资料")

        let ownerCourseID = UUID()
        let ownedItem = StudyItem(
            id: "imported:owned",
            title: "课程文稿",
            subtitle: "课程文稿.pdf",
            kind: .pdf,
            urlPath: "/tmp/课程/文稿/课程文稿.pdf",
            isSample: false,
            storage: .courseOwned(ownerCourseID: ownerCourseID, relativePath: "文稿/课程文稿.pdf"),
            contentRevision: 7,
            contentDigest: "sha256:owned"
        )
        let sharedItem = StudyItem(
            id: "imported:shared",
            title: "共享文稿",
            subtitle: "共享文稿.pdf",
            kind: .pdf,
            urlPath: "/tmp/共享文稿/共享文稿.pdf",
            isSample: false,
            storage: .common(relativePath: "共享文稿/共享文稿.pdf"),
            contentRevision: 3,
            contentDigest: "sha256:shared"
        )
        for item in [ownedItem, sharedItem, legacySample] {
            let decoded = try JSONDecoder().decode(StudyItem.self, from: JSONEncoder().encode(item))
            try check(
                decoded.storage == item.storage
                    && decoded.contentRevision == item.contentRevision
                    && decoded.contentDigest == item.contentDigest
                    && decoded.urlPath == nil,
                "资料存储归属、修订号或摘要编码往返不一致"
            )
        }

        struct LegacyMembership: Encodable {
            var id: UUID
            var courseID: UUID
            var itemID: String
            var createdAt: Date
        }
        let legacyMembership = LegacyMembership(
            id: UUID(),
            courseID: ownerCourseID,
            itemID: ownedItem.id,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let decodedLegacyMembership = try JSONDecoder().decode(
            CourseItemMembership.self,
            from: JSONEncoder().encode(legacyMembership)
        )
        try check(decodedLegacyMembership.courseRelativePath == nil, "旧课程关系被伪造了相对路径")
        try check(decodedLegacyMembership.entryIdentity == nil, "旧课程关系被伪造了入口身份")
        try check(decodedLegacyMembership.documentIdentifier == nil, "旧课程关系被伪造了系统文稿身份")

        let entryIdentity = makeIdentity(34, volumeID: 12, birthBase: 56, nanos: 78)
        let membership = CourseItemMembership(
            courseID: ownerCourseID,
            itemID: sharedItem.id,
            courseRelativePath: "文稿/共享文稿.pdf",
            entryIdentity: entryIdentity,
            documentIdentifier: 9_001
        )
        let decodedMembership = try JSONDecoder().decode(
            CourseItemMembership.self,
            from: JSONEncoder().encode(membership)
        )
        try check(decodedMembership == membership, "课程入口路径和身份编码往返不一致")
        try check(decodedMembership.entryIdentity == entryIdentity, "系统文稿身份改变了文件入口身份等式")

        let resumePoint = CourseResumePoint(
            courseID: ownerCourseID,
            materialLocation: StudyLocation(itemID: ownedItem.id, itemTitle: ownedItem.title, pageIndex: 18),
            chatID: UUID(),
            noteItemID: "imported:note",
            savedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let restoredResumeSnapshot = try JSONDecoder().decode(
            PersistedWorkspace.self,
            from: JSONEncoder().encode(PersistedWorkspace(courseResumePoints: [resumePoint]))
        )
        try check(
            restoredResumeSnapshot.courseResumePoints == [resumePoint],
            "课程恢复点的文稿位置、Chat、笔记或时间编码往返不一致"
        )

        let oldestMembershipID = UUID()
        let partialMemberships = CourseItemMemberships(values: [
            CourseItemMembership(
                id: oldestMembershipID,
                courseID: ownerCourseID,
                itemID: sharedItem.id,
                courseRelativePath: "文稿/共享文稿.pdf",
                createdAt: Date(timeIntervalSince1970: 1)
            ),
            CourseItemMembership(
                courseID: ownerCourseID,
                itemID: sharedItem.id,
                entryIdentity: entryIdentity,
                documentIdentifier: 9_001,
                createdAt: Date(timeIntervalSince1970: 2)
            ),
        ])
        try check(partialMemberships.values.count == 1, "同一课程入口的互补元数据没有安全合并")
        try check(partialMemberships.values.first?.id == oldestMembershipID, "互补元数据合并没有保留最早关系身份")
        try check(partialMemberships.values.first?.courseRelativePath == "文稿/共享文稿.pdf", "互补元数据合并丢失课程路径")
        try check(partialMemberships.values.first?.entryIdentity == entryIdentity, "互补元数据合并丢失入口身份")
        try check(partialMemberships.values.first?.documentIdentifier == 9_001, "互补元数据合并丢失系统文稿身份")

        let conflictingMemberships = CourseItemMemberships(values: [
            membership,
            CourseItemMembership(
                courseID: ownerCourseID,
                itemID: sharedItem.id,
                courseRelativePath: "文稿/另一个入口.pdf",
                entryIdentity: entryIdentity,
                documentIdentifier: 9_001
            ),
        ])
        try check(conflictingMemberships.values.count == 2, "同一课程入口的冲突元数据被静默丢弃")
    }

    @MainActor
    private static func duplicateIdentityMigrationPreservesConflictingDrafts() throws {
        let fixture = try WorkspaceFixture(name: "duplicate-identity-conflict")
        defer { fixture.remove() }

        let noteURL = try fixture.writeImport("重复身份笔记.md", contents: "# 重复身份笔记\n\n磁盘正文")
        let identity = makeIdentity(500, volumeID: 50, birthBase: 5_000, nanos: 50)
        let canonicalID = "imported:canonical-note"
        let legacyID = "file:\(noteURL.path)"
        try fixture.write(PersistedWorkspace(
            importedItems: [
                makeItem(id: canonicalID, title: "重复身份笔记", kind: .markdown, url: noteURL, identity: identity, isNotebookNote: true),
                makeItem(id: legacyID, title: "重复身份笔记旧项", kind: .markdown, url: noteURL, identity: identity, isNotebookNote: true),
            ],
            notesByItemID: [canonicalID: "规范项草稿", legacyID: "旧项不同草稿"],
            pendingNoteWritesByItemID: [canonicalID: PendingNoteWriteState(), legacyID: PendingNoteWriteState()],
            noteBackingContentDigestsByItemID: [canonicalID: "canonical-digest", legacyID: "legacy-digest"],
            activeNotebookItemID: legacyID,
            studyLocationsByItemID: [
                canonicalID: StudyLocation(itemID: canonicalID, itemTitle: "规范项", locationTitle: "规范位置"),
                legacyID: StudyLocation(itemID: legacyID, itemTitle: "旧项", locationTitle: "旧位置"),
            ]
        ))

        let resolver: (URL) -> ImportedFileIdentity? = { $0.path == noteURL.path ? identity : nil }
        let store = fixture.makeStore(importedFileIdentityResolver: resolver)
        let diskBytesBeforeMigration = try Data(contentsOf: noteURL)
        store.flushPendingNotePersistence()
        let persisted = try fixture.readSnapshot()
        let preservedLegacyID = try require(
            persisted.notesByItemID.first { $0.value == "旧项不同草稿" }?.key,
            "同身份冲突迁移丢失了旧项草稿"
        )
        try check(preservedLegacyID == legacyID, "同一文件的两份冲突草稿没有保留各自原来的身份")
        try check(
            store.importedItems.contains { $0.id == canonicalID }
                && store.importedItems.contains { $0.id == legacyID },
            "同身份冲突迁移删除了其中一个可达项"
        )
        // S2 写出时尽量清空 pendingNoteWrites；草稿正文仍在 notesByItemID。
        try check(persisted.notesByItemID[canonicalID] == "规范项草稿", "同身份冲突迁移丢失了规范项草稿正文")
        try check(persisted.notesByItemID[preservedLegacyID] == "旧项不同草稿", "同身份冲突迁移丢失了旧项草稿正文")
        try check(persisted.noteBackingContentDigestsByItemID?[canonicalID] == "canonical-digest", "同身份冲突迁移破坏了规范项磁盘摘要")
        try check(persisted.noteBackingContentDigestsByItemID?[preservedLegacyID] != nil, "同身份冲突迁移丢失了旧项磁盘摘要")
        try check(persisted.studyLocationsByItemID?[canonicalID]?.locationTitle == "规范位置", "同身份冲突迁移破坏了规范项阅读位置")
        try check(persisted.studyLocationsByItemID?[preservedLegacyID]?.locationTitle == "旧位置", "同身份冲突迁移丢失了旧项阅读位置")
        try check(persisted.activeNotebookItemID == preservedLegacyID, "同身份冲突迁移没有保留旧项的活动笔记引用")

        let firstPassIDs = Set(store.importedItems.map(\.id))
        let reopenedStore = fixture.makeStore(importedFileIdentityResolver: resolver)
        reopenedStore.flushPendingNotePersistence()
        let reopenedSnapshot = try fixture.readSnapshot()
        try check(Set(reopenedStore.importedItems.map(\.id)) == firstPassIDs, "同身份冲突迁移第二次启动又生成了新身份")
        try check(reopenedSnapshot.notesByItemID[canonicalID] == "规范项草稿", "同身份冲突迁移第二次启动丢失规范项草稿")
        try check(reopenedSnapshot.notesByItemID[preservedLegacyID] == "旧项不同草稿", "同身份冲突迁移第二次启动丢失旧项草稿")
        try check(try Data(contentsOf: noteURL) == diskBytesBeforeMigration, "同身份冲突迁移修改了真实 Markdown 文件")
    }

    @MainActor
    private static func selectionThreadMigrationWaitsForWorkspaceCommit() throws {
        let legacyKey = "weibei.selectionAskThreads.v1"
        let injectedSaveFailure: (Data, URL) throws -> Void = { _, _ in
            throw NSError(
                domain: "WeiBei.ImportedIdentitySelfCheck",
                code: 75,
                userInfo: [NSLocalizedDescriptionKey: "injected selection-thread migration save failure"]
            )
        }

        do {
            let fixture = try WorkspaceFixture(name: "selection-thread-commit-order")
            defer { fixture.remove() }

            let materialURL = try fixture.writeImport("提交顺序.txt", contents: "提交顺序正文")
            let oldID = "file:\(materialURL.path)"
            let identity = makeIdentity(502, volumeID: 52, birthBase: 5_002, nanos: 52)
            let thread = SelectionAskThread(
                selectionText: "提交顺序",
                source: .document,
                ownerTitle: "提交顺序",
                itemID: oldID,
                messageIDs: [UUID()]
            )
            try fixture.setLegacySelectionThreads([thread], forKey: legacyKey)
            try fixture.writeRawWorkspace(Data(
                """
                {"importedItems":[{"id":"\(oldID)","title":"提交顺序","subtitle":"\(materialURL.lastPathComponent)","kind":"text","urlPath":"\(materialURL.path)","isSample":false}],"selectedItemID":"\(oldID)","noteSourceLinksMigrationVersion":1}
                """.utf8
            ))

            var failedStore: WorkspaceStore? = fixture.makeStore(
                importedFileIdentityResolver: { $0.path == materialURL.path ? identity : nil },
                workspaceSnapshotWriter: injectedSaveFailure
            )
            try check(failedStore?.importedItems.isEmpty == true, "缺少 storage 的旧 file: 快照仍被读进工作区")
            failedStore = nil
        }

        do {
            let fixture = try WorkspaceFixture(name: "selection-thread-explicit-empty")
            defer { fixture.remove() }
            let staleThread = SelectionAskThread(
                selectionText: "不应复活",
                source: .document,
                ownerTitle: "旧线程",
                itemID: "file:/tmp/stale"
            )
            try fixture.setLegacySelectionThreads([staleThread], forKey: legacyKey)
            try fixture.write(PersistedWorkspace(selectionAskThreads: []))

            var store: WorkspaceStore? = fixture.makeStore()
            try check(store?.selectionAskThreads.isEmpty == true, "工作区显式空线程被旧值复活")
            try check(fixture.selectionAskThreadDefaults.object(forKey: legacyKey) == nil, "显式空线程没有清理无效旧值")
            store = nil

            try fixture.setLegacySelectionThreads([staleThread], forKey: legacyKey)
            let reopenedStore = fixture.makeStore()
            try check(reopenedStore.selectionAskThreads.isEmpty, "重开后显式空线程被后来出现的旧值复活")
            try check(fixture.selectionAskThreadDefaults.object(forKey: legacyKey) == nil, "重开显式空线程后没有清理无效旧值")
        }

        for malformedWorkspace in [false, true] {
            let fixture = try WorkspaceFixture(
                name: malformedWorkspace ? "selection-thread-malformed-workspace" : "selection-thread-missing-workspace"
            )
            defer { fixture.remove() }
            let legacyThread = SelectionAskThread(
                selectionText: malformedWorkspace ? "损坏快照恢复" : "缺失快照恢复",
                source: .document,
                ownerTitle: "旧线程",
                itemID: "file:/tmp/legacy"
            )
            try fixture.setLegacySelectionThreads([legacyThread], forKey: legacyKey)
            if malformedWorkspace {
                try fixture.writeRawWorkspace(Data("{not-json".utf8))
            }

            let store = fixture.makeStore()
            try check(store.selectionAskThreads.first?.id == legacyThread.id, "工作区缺失或损坏时没有恢复旧选区问答")
            try waitForCondition("恢复的旧选区问答没有完成真实落盘") {
                (try? fixture.readSnapshot().selectionAskThreads?.first?.id) == legacyThread.id
                    && fixture.selectionAskThreadDefaults.object(forKey: legacyKey) == nil
            }
            let migratedSnapshot = try fixture.readSnapshot()
            try check(migratedSnapshot.selectionAskThreads?.first?.id == legacyThread.id, "恢复的旧选区问答没有写入工作区快照")
            try check(fixture.selectionAskThreadDefaults.object(forKey: legacyKey) == nil, "恢复成功后没有清理旧选区问答值")
        }
    }

    @MainActor
    private static func duplicateIdentityPreservesConflictingStorageMetadata() throws {
        let identity = makeIdentity(501, volumeID: 51, birthBase: 5_001, nanos: 51)
        let courseID = UUID()

        do {
            let fixture = try WorkspaceFixture(name: "duplicate-storage-conflict")
            defer { fixture.remove() }
            let url = try fixture.writeImport("存储归属冲突.txt", contents: "相同文件，不同归属")
            try fixture.write(PersistedWorkspace(importedItems: [
                makeItem(
                    id: "imported:storage-canonical", title: "课程文稿", kind: .text, url: url, identity: identity,
                    storage: .courseOwned(ownerCourseID: courseID, relativePath: ""),
                    contentRevision: 2, contentDigest: "digest:course"
                ),
                makeItem(
                    id: "file:\(url.path)", title: "旧外部文稿", kind: .text, url: url, identity: identity,
                    storage: .common(relativePath: ""), contentRevision: 1
                ),
            ]))

            let store = fixture.makeStore(importedFileIdentityResolver: { $0.path == url.path ? identity : nil })
            try check(store.importedItems.count == 2, "同文件身份但存储归属或内容版本冲突的资料被静默合并")
            try check(
                Set(store.importedItems.map(\.storage)) == [
                    .courseOwned(ownerCourseID: courseID, relativePath: ""),
                    .common(relativePath: ""),
                ],
                "存储归属冲突迁移丢失了一方"
            )
        }

        do {
            let fixture = try WorkspaceFixture(name: "duplicate-membership-conflict")
            defer { fixture.remove() }
            let url = try fixture.writeImport("课程入口冲突.txt", contents: "相同文件，不同课程入口")
            let canonicalID = "imported:membership-canonical"
            let legacyID = "file:\(url.path)"
            let canonicalEntryIdentity = makeIdentity(601, volumeID: 51, birthBase: 6_001, nanos: 61)
            let legacyEntryIdentity = makeIdentity(602, volumeID: 51, birthBase: 6_002, nanos: 62)
            try fixture.write(PersistedWorkspace(
                importedItems: [
                    makeItem(id: canonicalID, title: "入口一", kind: .text, url: url, identity: identity),
                    makeItem(id: legacyID, title: "入口二", kind: .text, url: url, identity: identity),
                ],
                courses: [Course(id: courseID, title: "入口冲突课程")],
                courseItemMemberships: [
                    CourseItemMembership(
                        courseID: courseID, itemID: canonicalID, courseRelativePath: "文稿/入口一.txt",
                        entryIdentity: canonicalEntryIdentity, documentIdentifier: 6_001
                    ),
                    CourseItemMembership(
                        courseID: courseID, itemID: legacyID, courseRelativePath: "文稿/入口二.txt",
                        entryIdentity: legacyEntryIdentity, documentIdentifier: 6_002
                    ),
                ]
            ))

            let store = fixture.makeStore(importedFileIdentityResolver: { $0.path == url.path ? identity : nil })
            try check(store.importedItems.count == 2, "同课程入口元数据冲突的资料被静默合并")
            try check(store.courseItemMemberships.count == 2, "同课程入口元数据冲突时丢失了一条归属")
            try check(
                Set(store.courseItemMemberships.compactMap(\.courseRelativePath)) == ["文稿/入口一.txt", "文稿/入口二.txt"],
                "课程入口路径冲突迁移丢失了一方"
            )
            try check(
                Set(store.courseItemMemberships.compactMap(\.documentIdentifier)) == [6_001, 6_002],
                "课程入口系统文稿身份冲突迁移丢失了一方"
            )
        }

        do {
            let fixture = try WorkspaceFixture(name: "duplicate-membership-enrichment")
            defer { fixture.remove() }
            let url = try fixture.writeImport("课程入口补全.txt", contents: "相同文件，互补课程入口")
            let canonicalID = "imported:membership-enrichment"
            let legacyID = "file:\(url.path)"
            let entryIdentity = makeIdentity(701, volumeID: 51, birthBase: 7_001, nanos: 71)
            let item = makeItem(id: canonicalID, title: "入口补全", kind: .text, url: url, identity: identity)
            var legacyItem = item
            legacyItem.id = legacyID
            try fixture.write(PersistedWorkspace(
                importedItems: [item, legacyItem],
                courses: [Course(id: courseID, title: "入口补全课程")],
                courseItemMemberships: [
                    CourseItemMembership(
                        courseID: courseID, itemID: canonicalID,
                        courseRelativePath: "文稿/课程入口补全.txt", documentIdentifier: 7_001
                    ),
                    CourseItemMembership(courseID: courseID, itemID: legacyID, entryIdentity: entryIdentity),
                ]
            ))

            let store = fixture.makeStore(importedFileIdentityResolver: { $0.path == url.path ? identity : nil })
            try check(store.importedItems.count == 1, "同课程入口互补元数据阻止了安全的资料去重")
            let mergedMembership = try require(store.courseItemMemberships.first, "资料去重后课程入口关系丢失")
            try check(store.courseItemMemberships.count == 1, "资料去重后课程入口关系重复")
            try check(mergedMembership.itemID == canonicalID, "资料去重后课程入口没有指向规范身份")
            try check(mergedMembership.courseRelativePath == "文稿/课程入口补全.txt", "资料去重后课程路径没有补全")
            try check(mergedMembership.entryIdentity == entryIdentity, "资料去重后入口身份没有补全")
            try check(mergedMembership.documentIdentifier == 7_001, "资料去重后系统文稿身份没有补全")
        }
    }

    @MainActor
    private static func offlineLegacyPathMigratesWhenItReturns() throws {
        let fixture = try WorkspaceFixture(name: "offline-legacy")
        defer { fixture.remove() }

        let materialURL = fixture.importsDirectory.appendingPathComponent("离线资料.txt")
        let noteURL = try fixture.writeImport("离线资料笔记.md", contents: "# 离线资料笔记\n\n等待资料恢复")
        let legacyMaterialID = "file:\(materialURL.path)"
        let legacyNoteID = "file:\(noteURL.path)"
        // Raw JSON: StudyItem.init would inject common(""), which is not a
        // historical snapshot. Missing storage must discard file: leftovers.
        try fixture.writeRawWorkspace(Data(
            """
            {"importedItems":[{"id":"\(legacyMaterialID)","title":"离线资料","subtitle":"\(materialURL.lastPathComponent)","kind":"text","urlPath":"\(materialURL.path)","isSample":false},{"id":"\(legacyNoteID)","title":"离线资料笔记","subtitle":"\(noteURL.lastPathComponent)","kind":"markdown","urlPath":"\(noteURL.path)","isSample":false,"isNotebookNote":true}],"selectedItemID":"\(legacyMaterialID)","activeNotebookItemID":"\(legacyNoteID)","noteSourceLinksMigrationVersion":1}
            """.utf8
        ))

        var store: WorkspaceStore? = fixture.makeStore()
        try check(store?.importedItems.contains { $0.id == legacyMaterialID } == false, "原文件不在时旧资料还留在魏碑里")
        try check(store?.importedItems.contains { $0.id.hasPrefix("file:") } != true, "缺少 storage 的旧 file: 身份仍被路径接回")

        let library = fixture.root.appendingPathComponent("资料库", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try store?.configureCourseLibrary(at: library)
        try Data("恢复后的离线资料".utf8).write(to: materialURL)
        let restoredMaterial = try require(
            importFilesAndWait(store, [materialURL], selectsFirstImportedItem: false).first,
            "恢复后的旧资料无法重新导入"
        )
        try check(restoredMaterial.id.hasPrefix("imported:"), "恢复后的旧资料仍使用路径身份")
        try check(
            store?.importedItems.filter {
                $0.storage == .common(relativePath: "通用资料/\(materialURL.lastPathComponent)")
            }.count == 1,
            "恢复后的旧资料产生了重复项"
        )
        let restoredNote = try require(
            importFilesAndWait(store, [noteURL], selectsFirstImportedItem: false, markdownNotePaths: [noteURL.path]).first,
            "恢复后的旧笔记无法重新导入"
        )
        try check(restoredNote.id.hasPrefix("imported:"), "恢复后的旧笔记仍使用路径身份")
        store?.flushPendingNotePersistence()
        store = nil

        store = fixture.makeStore()
        try check(store?.importedItems.contains { $0.id == legacyMaterialID } == false, "重启后仍残留离线旧路径身份")
        try check(store?.importedItems.contains { $0.id == restoredNote.id } == true, "重启后重新导入的笔记丢失")
    }

    @MainActor
    private static func renameUsesLiveFileIdentityAndKeepsAffiliations() throws {
        try withCourseNoteFixture(
            name: "weibei-rename-live-identity",
            courseTitle: "归属课",
            noteTitle: "归属笔记",
            noteFailureLabel: "改名归属场景无法建立课内笔记"
        ) { root, store, courseID, noteID in
            let materialSource = root.appendingPathComponent("关联资料.txt")
            try Data("关联资料正文".utf8).write(to: materialSource)
            let material = try store.importFileIntoCourseForSelfCheck(
                materialSource,
                courseID: courseID,
                role: .material
            ).item
            store.setLinkedSourceIDs([material.id], for: noteID)
            store.setNoteCustomDisplayTitle("我的速记", for: noteID)
            store.select(itemID: noteID)
            try renameNotebookNoteAndWait(store, itemID: noteID, to: "改名后的归属笔记")

            let renamed = try require(store.courseNotebookItems.first { $0.id == noteID }, "改名后原笔记条目丢失")
            try check(renamed.urlPath?.hasSuffix("改名后的归属笔记.md") == true, "改名后没有落到新文件名")
            try check(store.courseIDs(for: renamed.id).contains(courseID), "改名后课程归属丢失")
            try check(store.linkedSourceIDs(for: renamed.id) == [material.id], "改名后关联资料丢失")
            try check(renamed.customDisplayTitle == "我的速记", "改名后自定义显示名丢失")
            try check(renamed.importedFileIdentity != nil, "改名后当前文件身份为空")
        }
    }

    @MainActor
    private static func renameDoesNotKeepOriginalIdentityWhenNewPathHasNone() throws {
        var originalPath: String?
        try withCourseNoteFixture(
            name: "weibei-rename-nil-new-identity",
            courseTitle: "无身份课",
            noteTitle: "原身份笔记",
            noteFailureLabel: "新路径无身份场景无法建立课内笔记",
            importedFileIdentityResolver: { url in
                if let originalPath {
                    return pathKey(url) == originalPath ? liveFileIdentity(at: url) : nil
                }
                return liveFileIdentity(at: url)
            }
        ) { _, store, _, noteID in
            let note = try require(store.courseNotebookItems.first { $0.id == noteID }, "新路径无身份场景找不到笔记")
            originalPath = try require(store.resolvedLibraryURL(for: note).map(pathKey), "新路径无身份场景没有真实文件路径")
            store.select(itemID: noteID)
            try renameNotebookNoteAndWait(store, itemID: noteID, to: "无身份新路径")

            let renamed = try require(store.courseNotebookItems.first { $0.id == noteID }, "新路径无身份时改名后原条目丢失")
            try check(renamed.urlPath?.hasSuffix("无身份新路径.md") == true, "新路径无身份时改名没有落到新文件")
            try check(renamed.importedFileIdentity == nil, "新路径解析不到身份时仍沿用了旧文件身份")
        }
    }

    @MainActor
    private static func renameRollbackDoesNotFillOriginalIdentityWhenResolverMisses() throws {
        var resolverEnabled = true
        try withCourseNoteFixture(
            name: "weibei-rename-rollback-nil-identity",
            courseTitle: "回滚课",
            noteTitle: "回滚笔记",
            noteFailureLabel: "回滚无身份场景无法建立课内笔记",
            importedFileIdentityResolver: { url in
                resolverEnabled ? liveFileIdentity(at: url) : nil
            },
            notebookFileMover: { source, destination in
                if destination.lastPathComponent == "不应留下的改名.md" {
                    throw NSError(
                        domain: "WeiBei.ImportedIdentitySelfCheck",
                        code: 74,
                        userInfo: [NSLocalizedDescriptionKey: "injected rename move failure"]
                    )
                }
                try FileManager.default.moveItem(at: source, to: destination)
            }
        ) { _, store, _, noteID in
            store.select(itemID: noteID)
            resolverEnabled = false
            try renameNotebookNoteAndWait(store, itemID: noteID, to: "不应留下的改名")

            let retained = try require(store.courseNotebookItems.first { $0.id == noteID }, "回滚后原笔记条目丢失")
            try check(retained.urlPath?.hasSuffix("回滚笔记.md") == true, "写失败回滚后没有回到原路径")
            try check(retained.importedFileIdentity == nil, "回滚时解析失败仍回填了旧文件身份")
        }
    }

    @MainActor
    private static func withCourseNoteFixture(
        name: String,
        courseTitle: String,
        noteTitle: String,
        noteFailureLabel: String,
        importedFileIdentityResolver: @escaping (URL) -> ImportedFileIdentity? = { liveFileIdentity(at: $0) },
        notebookFileMover: @escaping (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) },
        body: (URL, WorkspaceStore, UUID, String) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let library = root.appendingPathComponent("资料库", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)

        let store = makeCourseCapableStore(
            workspace: workspace,
            importedFileIdentityResolver: importedFileIdentityResolver,
            notebookFileMover: notebookFileMover
        )
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: courseTitle)
        store.activateCourse(courseID)
        let noteID = try require(
            store.createCourseNotebookNoteForSelfCheck(courseID: courseID, title: noteTitle),
            noteFailureLabel
        )
        try body(root, store, courseID, noteID)
    }

    private static func pathKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func liveFileIdentity(at url: URL) -> ImportedFileIdentity? {
        var fileStat = Darwin.stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return Darwin.lstat(path, &fileStat) == 0
        }) else {
            return nil
        }
        return ImportedFileIdentity(
            volumeID: UInt64(fileStat.st_dev),
            fileID: UInt64(fileStat.st_ino),
            birthTimeSeconds: Int64(fileStat.st_birthtimespec.tv_sec),
            birthTimeNanoseconds: Int64(fileStat.st_birthtimespec.tv_nsec)
        )
    }

    private static func makeIdentity(
        _ fileID: UInt64,
        volumeID: UInt64,
        birthBase: Int64,
        nanos: Int64
    ) -> ImportedFileIdentity {
        ImportedFileIdentity(
            volumeID: volumeID,
            fileID: fileID,
            birthTimeSeconds: birthBase,
            birthTimeNanoseconds: nanos
        )
    }

    private static func makeItem(
        id: String,
        title: String,
        subtitle: String? = nil,
        kind: StudyItemKind,
        url: URL? = nil,
        identity: ImportedFileIdentity? = nil,
        isNotebookNote: Bool = false,
        storage: StudyItemStorage? = nil,
        contentRevision: UInt64 = 1,
        contentDigest: String? = nil
    ) -> StudyItem {
        StudyItem(
            id: id,
            title: title,
            subtitle: subtitle ?? url?.lastPathComponent ?? title,
            kind: kind,
            urlPath: url?.path,
            importedFileIdentity: identity,
            isSample: false,
            isNotebookNote: isNotebookNote,
            storage: storage,
            contentRevision: contentRevision,
            contentDigest: contentDigest
        )
    }

    @MainActor
    private static func makeCourseCapableStore(
        workspace: URL,
        importedFileIdentityResolver: @escaping (URL) -> ImportedFileIdentity? = { liveFileIdentity(at: $0) },
        notebookMarkdownWriter: @escaping (String, URL) throws -> Void = {
            try $0.write(to: $1, atomically: true, encoding: .utf8)
        },
        notebookFileMover: @escaping (URL, URL) throws -> Void = {
            try FileManager.default.moveItem(at: $0, to: $1)
        }
    ) -> WorkspaceStore {
        WorkspaceStore(
            workspaceDirectory: workspace,
            importedFileIdentityResolver: importedFileIdentityResolver,
            courseRootBookmarkMaker: {
                Data($0.resolvingSymlinksInPath().standardizedFileURL.path.utf8)
            },
            courseRootBookmarkResolver: { data in
                guard let path = String(data: data, encoding: .utf8) else { return nil }
                return CourseProjectResolvedBookmark(
                    url: URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL,
                    isStale: false
                )
            },
            courseSecurityScopeStarter: { _ in true },
            courseSecurityScopeStopper: { _ in },
            notebookMarkdownWriter: notebookMarkdownWriter,
            notebookFileMover: notebookFileMover,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw CheckError.failed(message) }
        return value
    }

    @MainActor
    private static func deliverSnapshot(
        _ request: NoteEditorSnapshotRequest,
        markdown: String,
        to session: NoteEditingSession
    ) throws {
        try check(
            session.receive(NoteEditorSnapshotReadyEvent(
                requestID: request.requestID ?? "",
                documentID: request.documentID,
                documentGeneration: request.documentGeneration,
                revision: 1,
                markdown: markdown
            )),
            "真实快照没有被编辑会话接收"
        )
    }

    @MainActor
    private static func waitForCondition(_ timeoutMessage: String, condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        try check(condition(), timeoutMessage)
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw CheckError.failed(message) }
    }

    private enum CheckError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message): message
            }
        }
    }

    private struct WorkspaceFixture {
        let root: URL
        let workspaceDirectory: URL
        let importsDirectory: URL
        let selectionAskThreadDefaults: UserDefaults
        private let selectionAskThreadDefaultsSuiteName: String

        init(name: String) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("weibei-stable-identity-\(name)-\(UUID().uuidString)", isDirectory: true)
            workspaceDirectory = root.appendingPathComponent("Workspace", isDirectory: true)
            importsDirectory = root.appendingPathComponent("Imports", isDirectory: true)
            selectionAskThreadDefaultsSuiteName = "weibei.imported-identity-self-check.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: selectionAskThreadDefaultsSuiteName) else {
                throw CheckError.failed("无法建立隔离的选区问答自检存储")
            }
            selectionAskThreadDefaults = defaults
            defaults.removePersistentDomain(forName: selectionAskThreadDefaultsSuiteName)
            try FileManager.default.createDirectory(at: workspaceDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: importsDirectory, withIntermediateDirectories: true)
        }

        @MainActor
        func makeStore(
            importedFileIdentityResolver: ((URL) -> ImportedFileIdentity?)? = nil,
            workspaceSnapshotWriter: ((Data, URL) throws -> Void)? = nil,
            startsAtBlankEntries: Bool = false
        ) -> WorkspaceStore {
            switch (importedFileIdentityResolver, workspaceSnapshotWriter) {
            case (nil, nil):
                return WorkspaceStore(
                    workspaceDirectory: workspaceDirectory,
                    selectionAskThreadDefaults: selectionAskThreadDefaults,
                    startsAtBlankEntries: startsAtBlankEntries,
                    startsCourseFileMaintenance: false
                )
            case (let resolver?, nil):
                return WorkspaceStore(
                    workspaceDirectory: workspaceDirectory,
                    importedFileIdentityResolver: resolver,
                    selectionAskThreadDefaults: selectionAskThreadDefaults,
                    startsAtBlankEntries: startsAtBlankEntries,
                    startsCourseFileMaintenance: false
                )
            case (nil, let writer?):
                return WorkspaceStore(
                    workspaceDirectory: workspaceDirectory,
                    workspaceSnapshotWriter: writer,
                    selectionAskThreadDefaults: selectionAskThreadDefaults,
                    startsAtBlankEntries: startsAtBlankEntries,
                    startsCourseFileMaintenance: false
                )
            case (let resolver?, let writer?):
                return WorkspaceStore(
                    workspaceDirectory: workspaceDirectory,
                    importedFileIdentityResolver: resolver,
                    workspaceSnapshotWriter: writer,
                    selectionAskThreadDefaults: selectionAskThreadDefaults,
                    startsAtBlankEntries: startsAtBlankEntries,
                    startsCourseFileMaintenance: false
                )
            }
        }

        func writeImport(_ relativePath: String, contents: String) throws -> URL {
            let url = importsDirectory.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(contents.utf8).write(to: url)
            return url
        }

        func setLegacySelectionThreads(_ threads: [SelectionAskThread], forKey key: String) throws {
            selectionAskThreadDefaults.set(try JSONEncoder().encode(threads), forKey: key)
        }

        func writeRawWorkspace(_ data: Data) throws {
            try data.write(to: workspaceDirectory.appendingPathComponent("workspace.json"), options: [.atomic])
        }

        func write(_ snapshot: PersistedWorkspace) throws {
            try writeRawWorkspace(try JSONEncoder().encode(snapshot))
        }

        func readSnapshot() throws -> PersistedWorkspace {
            let data = try Data(contentsOf: workspaceDirectory.appendingPathComponent("workspace.json"))
            return try JSONDecoder().decode(PersistedWorkspace.self, from: data)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
            selectionAskThreadDefaults.removePersistentDomain(forName: selectionAskThreadDefaultsSuiteName)
        }
    }
}
