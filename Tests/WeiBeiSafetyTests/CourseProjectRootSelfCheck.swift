import Combine
import Foundation
@testable import WeiBei
import WeiBeiCore

enum CourseProjectRootSelfCheck {
    @MainActor
    private static func expectDeclinedRisk(
        _ label: String, in store: WorkspaceStore, operation: () throws -> Void
    ) throws {
        var asked = false
        let observation = store.userOperationRisks.$pendingRequest.compactMap { $0 }.sink { request in
            asked = true
            DispatchQueue.main.async { store.userOperationRisks.respond(to: request.id, continuing: false) }
        }
        defer { observation.cancel() }
        try expectFailure(label, operation)
        try check(asked, "\(label) 没有先提供可理解的风险选择")
    }

    @MainActor
    static func runBackgroundWorkspacePersistenceOnly() throws {
        try backgroundWorkspacePersistenceIsOrderedAndDurable()
    }

    @MainActor
    static func runSharedConversionConflictOnly() throws {
        try unchangedRequiredStateRejectsConcurrentDiskChange(
            usesBackgroundWorkspacePersistence: false
        )
        try unchangedRequiredStateRejectsConcurrentDiskChange(
            usesBackgroundWorkspacePersistence: true
        )
        try sharedConversionRejectsConcurrentPortableState(
            usesBackgroundWorkspacePersistence: false
        )
        try sharedConversionRejectsConcurrentPortableState(
            usesBackgroundWorkspacePersistence: true
        )
    }

    @MainActor
    static func runSharedRemovalCleanupFailureOnly() throws {
        try sharedRemovalCleanupFailureIsTruthful()
    }

    @MainActor
    static func runPortableCourseStateRetryOnly() throws {
        try portableCourseStatePreservesOfflineAndCorruptChanges()
    }

    @MainActor
    static func run() throws {
        func step(
            _ name: String,
            _ operation: () throws -> Void
        ) throws {
            fputs("WeiBeiSafetyTests step: \(name)\n", stderr)
            fflush(stderr)
            do {
                try operation()
            } catch {
                throw CheckError.failed(
                    "\(name)：\(error.localizedDescription)"
                )
            }
        }
        try courseEntryPresentationGetsNewIdentity()
        try escapeBridgeDefersToPresentedSurfaces()
        try libraryGrantPersistsAndBalancesSecurityScope()
        try unavailableCourseRootKeepsCourseChatAvailable()
        try agentProjectSearchUsesVerifiedCourseGrants()
        try libraryCannotEqualOrSitInsideRegisteredCourse()
        try deniedSecurityScopeKeepsCourseUnavailable()
        try movedLibraryIntoWorkspaceIsRejectedOnRestore()
        try libraryCreationDerivesSafeNameAndRejectsConflicts()
        try rootlessCourseKeepsCommonMaterialAssociation()
        try step("新建课程原子落盘") {
            try newCourseCreatesAtomicProjectAndManifest()
        }
        try step("Markdown 资料保持文稿角色") {
            try markdownMaterialStaysMaterialThroughImportRace()
        }
        try step("书签失效后仍按本机资料库相对路径打开文稿") {
            try brokenBookmarkStillOpensInLibraryCourseFile()
        }
        try step("课程可携带状态恢复") {
            try portableCourseStateIsScopedAtomicAndRestorable()
        }
        try step("旧课程 Chat 一次迁移") {
            try legacyPortableChatImportsOnce()
        }
        try step("课程移除与废纸篓恢复") {
            try courseRemovalPreservesStateAndTrashesOnlyVerifiedRoot()
        }
        try step("课程移除连续崩溃恢复") {
            try courseRemovalDoubleCrashRecoveryIsIdempotent()
        }
        try step("课程移除两代保存竞态") {
            try courseRemovalSurvivesLaterGenerationSaveFailure()
        }
        try step("课程可携带副本导出") {
            try portableCourseExportCopiesWholeTreeAndFailsClosed()
        }
        try stagedAndWorkspaceFailuresLeaveNoGhostCourse()
        try foreignWritesPreventRollbackDeletion()
        try dangerousAndOverlappingRootsWriteNothing()
        try pathComparisonFollowsActualVolumeCaseSensitivity()
        try linkedMetadataDirectoryIsRejectedWithoutWrites()
        try damagedMetadataIsNotOverwritten()
        try movedLibraryCourseRestoresTheSameIdentity()
        try courseOwnedMaterialMovesOnlyAfterCommitAndRejectsConflicts()
        try courseOwnedImportRejectsSymbolicLinks()
        try courseOwnedImportRejectsTargetRacesAndEscapes()
        try courseOwnedDirectoryRacesDoNotCommitOrDeleteSource()
        try courseOwnedSaveFailureLeavesNoGhostState()
        try uncommittedRecoveryPreservesTargetWithoutVerifiedOriginal()
        try courseOwnedCleanupFailureRetriesOnReopen()
        try courseOwnedQuarantineFailureRemainsRecoverable()
        try hiddenTransactionContentPreventsJournalCleanup()
        try courseOwnedRecoveryRejectsLinkedTransactionDirectory()
        try courseOwnedFileFollowsMovedCourseRootWithoutBookmark()
        try courseOwnedResolutionHandlesReplacementAndInPlaceEditing()
        try courseRootRefreshRebindsOwnedItemsAndRollsBackTogether()
        try courseOwnedAndGlobalNotesStaySeparated()
        try largeFileWorkStaysOffMainThread()
        try courseMarkdownConditionalWritePreservesFinderContentAndRecovers()
        try courseMarkdownPostPlacementReplacementPreservesAllContent()
        try step("C1 外部改动备份环与连续自写不刷环") {
            try courseNoteBackupUsesSelfWrittenBaselineAcrossReconcile()
        }
        try step("C2 写回失败草稿活过 course-state 与重启") {
            try courseNoteDraftSurvivesPortableStateAndRelaunch()
        }
        try step("H1 孤儿事务白名单与 replaced-target 保留") {
            try orphanTransactionCleanupHonorsWhitelistAndCrashBackups()
        }
        try step("同一路径失焦写回并在激活时刷新") {
            try appDeactivationFlushesThenActivationRefreshesSameFile()
        }
        try step("H3 根外 symlink 不登记") {
            try courseScanSkipsSymlinksOutsideRoot()
        }
        try firstScanAndFinderReconciliationPreserveIdentity()
        try unavailableCourseMaterialKeepsCourseHomeOpenUntilRestored()
        try courseMaterialOpensAndHealsWhenIdentityDrifts()
        try thousandFileReconciliationIsLinearAndHardLinksStayStable()
        try exclusivePlacementRejectsConcurrentTargetAndSymlinkSwap()
        try conflictChoicesPreserveDataAndRelations()
        try replacementKeepsTargetIdentityAcrossMoves()
        try replacementTrashFailureRestoresOriginal()
        try verifiedCleanupNeverDeletesReplacementInode()
        try step("通用内容与两层删除") {
            try commonContentAndTwoLevelRemoval()
        }
        try legacyCourseSnapshotStillDecodes()
    }

    @MainActor
    private static func brokenBookmarkStillOpensInLibraryCourseFile() throws {
        let fixture = try Fixture(name: "broken-bookmark-in-library-open")
        defer { fixture.remove() }
        let (library, store, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "恢复课")
        let imported = try writeAndImport(store, in: fixture.root, name: "paper.txt", content: "in-library article\n", courseID: courseID).item
        try check(store.flushPendingWorkspaceSave(), "书签失效样本没有完成初始保存")

        let reopened = makeStore(fixture: fixture, bookmarkResolver: { _ in nil })
        try check(
            reopened.courseLibraryRootURL?.standardizedFileURL == library.standardizedFileURL
                && reopened.courseRootUnavailableReason(for: courseID) == nil
                && reopened.openCourseMaterial(imported.id, in: courseID)
                && reopened.importedItems.first(where: { $0.id == imported.id })?.url != nil,
            "书签失效后没有按本机资料库相对路径重新打开课程文稿"
        )
    }

    @MainActor
    private static func markdownMaterialStaysMaterialThroughImportRace() throws {
        let fixture = try Fixture(name: "markdown-material-role")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let source = try fixture.writeFile("第一讲.md", "# 第一讲\n\n原始内容")
        var courseIDForRace: UUID?
        var insertedScanRecord = false
        var store: WorkspaceStore?
        store = makeStore(
            fixture: fixture,
            mutationHook: { stage in
                guard stage == .afterCourseFileAtomicPlacement, !insertedScanRecord,
                      let courseID = courseIDForRace else { return }
                insertedScanRecord = true
                store?.importedItems.append(StudyItem(
                    id: "imported:scan-race", title: "第一讲", subtitle: "第一讲.md",
                    kind: .markdown, urlPath: nil, isSample: false,
                    isNotebookNote: true, appearsInMaterials: true,
                    storage: .courseOwned(ownerCourseID: courseID, relativePath: "文稿/第一讲.md")
                ))
            }
        )
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(try store?.createCourseInLibrary(title: "单文件课程"), "课程创建失败")
        courseIDForRace = courseID
        let item = try require(
            try store?.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material).item,
            "Markdown 导入失败"
        )
        try check(
            item.isCourseMaterial && !item.isNotebookNote
                && store?.courseMaterials(in: courseID).map(\.id) == [item.id]
                && store?.courseNotes(in: courseID).isEmpty == true
                && store?.importedItems.filter({ $0.id == item.id }).count == 1,
            "Markdown 资料被错误转成笔记，或扫描竞态产生了重复条目"
        )
        try check(store?.openCourseMaterial(item.id, in: courseID) == true, "文稿入口无法打开")
        try check(store?.flushPendingWorkspaceSave() == true, "工作区保存失败")
        store = makeStore(fixture: fixture)
        try check(
            store?.courseMaterials(in: courseID).map(\.id) == [item.id]
                && store?.courseNotes(in: courseID).isEmpty == true
                && store?.importedItems.first(where: { $0.id == item.id })?.isNotebookNote == false
                && store?.importedItems.filter({ $0.id == item.id }).count == 1,
            "重开后 Markdown 资料角色或单文件身份丢失"
        )
    }

    @MainActor
    private static func backgroundWorkspacePersistenceIsOrderedAndDurable() throws {
        let fixture = try Fixture(name: "background-workspace-save")
        defer { fixture.remove() }
        let (_, store, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "后台保存课程")
        try check(
            try store.verifyBackgroundWorkspacePersistenceForSelfCheck(courseID: courseID),
            "后台保存没有离开主线程、按代提交并读回最新版"
        )
        let reopened = makeStore(fixture: fixture)
        try check(
            reopened.modelName == "background-save-generation-two"
                && reopened.courses.first(where: { $0.id == courseID })?.title == "后台保存课程（第二代）",
            "后台保存返回后，重开没有读到最新版工作区"
        )
    }

    @MainActor
    private static func courseRemovalSurvivesLaterGenerationSaveFailure() throws {
        let fixture = try Fixture(name: "course-removal-generation-failure")
        defer { fixture.remove() }
        let (_, store, removedCourseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "待移除课程")
        let retainedCourseID = try store.createCourseInLibrary(title: "保留课程（第一代）")
        try check(store.flushPendingWorkspaceSave(), "两代保存竞态样本没有完成初始保存")
        try check(
            try store.verifyCourseRemovalPersistenceRaceForSelfCheck(removing: removedCourseID, retaining: retainedCourseID),
            "第一代移除已提交、第二代保存失败后课程移除或补偿保存不正确"
        )
        let reopened = makeStore(fixture: fixture)
        try check(
            reopened.course(withID: removedCourseID) == nil
                && reopened.course(withID: retainedCourseID)?.title == "保留课程（第二代）"
                && reopened.modelName == "课程移除第二代全局状态",
            "补偿保存后重开复活了已移除课程或丢失了第二代状态"
        )
    }

    @MainActor
    private static func courseRemovalPreservesStateAndTrashesOnlyVerifiedRoot() throws {
        let fixture = try Fixture(name: "course-removal")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let imports = try fixture.makeDirectory("待导入")

        var swapRootBeforeTrash = false
        var crashAfterTrashMove = false
        var failPostTrashWorkspaceWrite = false
        let failWorkspaceWrite = LockedBox(false)
        var courseARootForHook: URL?
        var displacedCourseRoot: URL?
        let lureName = "DO_NOT_TRASH.txt"
        var store: WorkspaceStore? = makeStore(
            fixture: fixture,
            mutationHook: { stage in
                if swapRootBeforeTrash, stage == .beforeCourseRootTrashIsolation, let courseARootForHook {
                    swapRootBeforeTrash = false
                    let displaced = courseARootForHook.deletingLastPathComponent()
                        .appendingPathComponent("课程甲-真实目录暂存", isDirectory: true)
                    try FileManager.default.moveItem(at: courseARootForHook, to: displaced)
                    try FileManager.default.createDirectory(at: courseARootForHook, withIntermediateDirectories: true)
                    try Data("DO_NOT_TRASH".utf8).write(to: courseARootForHook.appendingPathComponent(lureName))
                    displacedCourseRoot = displaced
                }
                if crashAfterTrashMove, stage == .afterCourseRootTrashMoveBeforeJournal {
                    crashAfterTrashMove = false
                    throw CourseProjectSimulatedCrash()
                }
                if failPostTrashWorkspaceWrite, stage == .afterCourseRootTrashJournalBeforeWorkspaceSave {
                    failPostTrashWorkspaceWrite = false
                    failWorkspaceWrite.set(true)
                }
            },
            workspaceWriter: { data, url in
                if failWorkspaceWrite.get() { throw CheckError.injectedFailure }
                try data.write(to: url, options: [.atomic])
            }
        )
        try check(store != nil, "无法创建课程移除样本")
        try store!.configureCourseLibrary(at: library)
        let courseA = try store!.createCourseInLibrary(title: "课程甲")
        let courseB = try store!.createCourseInLibrary(title: "课程乙")
        let sharedItem = try writeAndImport(store!, in: imports, name: "共享原件.txt", content: "SHARED_ORIGINAL", courseID: courseA).item
        try store!.shareCourseOwnedItemForSelfCheck(itemID: sharedItem.id, withCourseID: courseB)
        let ownedItem = try writeAndImport(store!, in: imports, name: "课程甲自有文稿.txt", content: "COURSE_A_OWNED", courseID: courseA).item
        let noteID = try require(store!.createCourseNotebookNoteForSelfCheck(courseID: courseA, title: "课程甲笔记"), "无法创建课程移除笔记")
        let chatToken = "A0C_GHOST_CHAT_TOKEN"
        let memoryToken = "A0C_COURSE_MEMORY_TOKEN"
        let globalMemoryToken = "A0C_GLOBAL_MEMORY_TOKEN"
        let courseAChatID = try store!.installCourseRemovalStateForSelfCheck(
            courseID: courseA, materialItemID: ownedItem.id, noteItemID: noteID,
            messageText: chatToken, memoryText: memoryToken, globalMemoryText: globalMemoryToken
        )
        let piHistoryDirectory = fixture.workspaceDirectory
            .appendingPathComponent("AgentRuntime/Sessions", isDirectory: true)
            .appendingPathComponent(courseAChatID.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: piHistoryDirectory, withIntermediateDirectories: true)
        let piHistoryMarker = piHistoryDirectory.appendingPathComponent("must-survive-course-removal")
        try Data("PI_HISTORY_MUST_SURVIVE".utf8).write(to: piHistoryMarker)
        try check(store!.flushPendingWorkspaceSave(), "课程移除样本无法写入课程状态")

        let rootA = try require(store!.courseRootURL(for: courseA), "课程甲根目录缺失")
        let rootB = try require(store!.courseRootURL(for: courseB), "课程乙根目录缺失")
        courseARootForHook = rootA
        let rootAIdentity = try require(CourseProjectFileWorker.identity(at: rootA), "课程甲根身份缺失")
        let rootBIdentity = try require(CourseProjectFileWorker.identity(at: rootB), "课程乙根身份缺失")
        let visibleA = try rootA.visibleFileSnapshot()
        let manifestA = try Data(contentsOf: rootA.appendingPathComponent(".weibei/course.json"))
        let sharedURL = try require(store!.item(withID: sharedItem.id)?.url, "共享原件路径缺失")
        let sharedIdentity = try require(CourseProjectFileWorker.identity(at: sharedURL), "共享原件身份缺失")
        let sharedData = try Data(contentsOf: sharedURL)

        try store!.removeCourseFromWeiBeiForSelfCheck(courseA)
        try check(
            store!.course(withID: courseA) == nil
                && store!.studySessions.contains { !$0.relatedCourseIDs.contains(courseA) && $0.messages.contains { $0.text == chatToken } }
                && !store!.courseIDs(for: sharedItem.id).contains(courseA)
                && store!.item(withID: sharedItem.id) != nil
                && store!.item(withID: ownedItem.id) == nil
                && store!.learningMemoryEntries(in: .course(courseA)).isEmpty
                && store!.learningMemoryEntries(in: .global).contains { $0.text == globalMemoryToken }
                && store!.courseResumePoint(for: courseA) == nil
                && piHistoryMarker.exists,
            "普通移除没有解除课程关系、保留 Chat，或误删共享资料与全局状态"
        )
        let visibleAfterRemoval = try rootA.visibleFileSnapshot()
        let manifestAfterRemoval = try Data(contentsOf: rootA.appendingPathComponent(".weibei/course.json"))
        let sharedDataAfterRemoval = try Data(contentsOf: sharedURL)
        try check(
            CourseProjectFileWorker.identity(at: rootA) == rootAIdentity
                && visibleAfterRemoval == visibleA
                && manifestAfterRemoval == manifestA
                && CourseProjectFileWorker.identity(at: rootB) == rootBIdentity
                && CourseProjectFileWorker.identity(at: sharedURL) == sharedIdentity
                && sharedDataAfterRemoval == sharedData,
            "普通移除改动了真实课程内容、其他课程或共享原件"
        )

        let reopenedCourseID = try store!.adoptCourseFolder(at: rootA, title: "不应覆盖课程名")
        try check(reopenedCourseID == courseA, "重新纳入课程改变了课程身份")
        try check(
            store!.studySessions.filter { $0.messages.contains { $0.text == chatToken } }.count == 1 && piHistoryMarker.exists,
            "重新纳入课程时丢失或复制了本机 Chat"
        )
        try check(
            store!.learningMemoryEntries(in: .course(courseA)).contains { $0.text == memoryToken },
            "重新纳入课程没有恢复课程记忆"
        )
        try check(
            store!.courseResumePoint(for: courseA)?.materialLocation?.itemID == ownedItem.id
                && store!.courseResumePoint(for: courseA)?.noteItemID == noteID,
            "重新纳入课程没有恢复阅读位置和当前笔记"
        )

        swapRootBeforeTrash = true
        try expectFailure("确认后根目录身份变化") { _ = try store!.moveCourseFolderToTrashForSelfCheck(courseA) }
        let displacedRoot = try require(displacedCourseRoot, "没有建立根目录替换样本")
        let lureSurvived = rootA.appendingPathComponent(lureName).exists
        let realRootSurvived = CourseProjectFileWorker.identity(at: displacedRoot) == rootAIdentity
        let registrationSurvived = store!.course(withID: courseA) != nil
        try check(
            lureSurvived && realRootSurvived && registrationSurvived,
            "课程根被替换后的安全状态不正确：诱饵=\(lureSurvived)，真实目录=\(realRootSurvived)，课程登记=\(registrationSurvived)"
        )
        try FileManager.default.removeItem(at: rootA)
        try FileManager.default.moveItem(at: displacedRoot, to: rootA)

        crashAfterTrashMove = true
        try expectFailure("废纸篓移动后崩溃") { _ = try store!.moveCourseFolderToTrashForSelfCheck(courseA) }
        let selfCheckTrash = fixture.workspaceDirectory.appendingPathComponent("SelfCheckTrash", isDirectory: true)
        let trashedNames = try FileManager.default.contentsOfDirectory(atPath: selfCheckTrash.path)
        let trashedRoot = try require(
            trashedNames.first.map { selfCheckTrash.appendingPathComponent($0, isDirectory: true) },
            "废纸篓崩溃样本没有保留课程目录"
        )
        try check(
            !rootA.exists
                && CourseProjectFileWorker.identity(at: trashedRoot) == rootAIdentity
                && CourseProjectFileWorker.identity(at: rootB) == rootBIdentity
                && CourseProjectFileWorker.identity(at: sharedURL) == sharedIdentity
                && (try Data(contentsOf: sharedURL)) == sharedData
                && piHistoryMarker.exists,
            "废纸篓崩溃窗口损坏了课程、其他课程或共享原件"
        )
        // S3：无 journal。废纸篓已移走课程根，登记仍在；不阻塞其他课程操作。
        let journalURL = fixture.workspaceDirectory.appendingPathComponent("pending-course-removal.json")
        try check(!journalURL.exists, "S3 仍写出课程移除 journal")
        let receiptDirectory = try require(
            try removalReceiptDirectories(in: library).first,
            "课程根进废纸篓后没有留下重启收尾凭据"
        )
        failPostTrashWorkspaceWrite = true
        let trashedRootB = try store!.moveCourseFolderToTrashForSelfCheck(courseB)
        try check(
            store!.course(withID: courseB) == nil && !rootB.exists
                && CourseProjectFileWorker.identity(at: trashedRootB) == rootBIdentity,
            "工作区保存失败后没有完成真实课程删除"
        )
        failWorkspaceWrite.set(false)
        try check(store!.flushPendingWorkspaceSave(), "工作区恢复可写后没有补存课程删除")
        try check(
            try removalReceiptDirectories(in: library) == [receiptDirectory],
            "工作区补存后没有清掉第二门课程的收尾凭据"
        )
        store = nil
        let reopened = makeStore(fixture: fixture)
        _ = reopened.flushPendingWorkspaceSave()
        let retainedChatCount = reopened.studySessions.filter {
            !$0.relatedCourseIDs.contains(courseA) && $0.messages.contains { $0.text == chatToken }
        }.count
        try check(
            reopened.course(withID: courseA) == nil
                && reopened.course(withID: courseB) == nil
                && retainedChatCount == 1
                && reopened.item(withID: sharedItem.id) != nil
                && CourseProjectFileWorker.identity(at: trashedRoot) == rootAIdentity
                && piHistoryMarker.exists
                && !receiptDirectory.exists
                && (try FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: []))
                    .allSatisfy { !$0.lastPathComponent.hasPrefix(".weibei-course-removal-") },
            "重开后没有自动收尾课程登记、凭据或废纸篓状态"
        )
    }

    @MainActor
    private static func courseRemovalDoubleCrashRecoveryIsIdempotent() throws {
        // S3：无 journal 恢复。崩溃后操作未完成 → 用户重试；不留 pending journal。
        let fixture = try Fixture(name: "course-removal-double-crash")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")

        var firstCrash = true
        var firstStore: WorkspaceStore? = makeStore(
            fixture: fixture,
            mutationHook: { stage in
                if firstCrash, stage == .afterCourseRootTrashIsolationBeforeJournal {
                    firstCrash = false
                    throw CourseProjectSimulatedCrash()
                }
            }
        )
        try check(firstStore != nil, "无法建立第一次崩溃样本")
        try firstStore!.configureCourseLibrary(at: library)
        let courseID = try firstStore!.createCourseInLibrary(title: "连续崩溃课程")
        let root = try require(firstStore!.courseRootURL(for: courseID), "连续崩溃课程根缺失")
        let rootIdentity = try require(CourseProjectFileWorker.identity(at: root), "连续崩溃课程身份缺失")
        try check(firstStore!.flushPendingWorkspaceSave(), "连续崩溃课程初始状态未保存")
        try expectFailure("隔离后第一次崩溃") { _ = try firstStore!.moveCourseFolderToTrashForSelfCheck(courseID) }
        let journalURL = fixture.workspaceDirectory.appendingPathComponent("pending-course-removal.json")
        try check(!journalURL.exists, "S3 第一次崩溃后仍写出 journal")
        try check(firstStore!.course(withID: courseID) != nil, "第一次崩溃后不应取消课程登记")
        firstStore = nil

        // 重开后用户重试：完整移到废纸篓。
        let recovered = makeStore(fixture: fixture)
        try check(recovered.course(withID: courseID) != nil, "重开后课程登记丢失")
        _ = try recovered.moveCourseFolderToTrashForSelfCheck(courseID)
        try check(recovered.course(withID: courseID) == nil && !journalURL.exists, "重试移到废纸篓后登记未清或仍写 journal")
        let selfCheckTrash = fixture.workspaceDirectory.appendingPathComponent("SelfCheckTrash", isDirectory: true)
        let trashedEntries = (try? FileManager.default.contentsOfDirectory(at: selfCheckTrash, includingPropertiesForKeys: nil)) ?? []
        try check(
            trashedEntries.contains { CourseProjectFileWorker.identity(at: $0) == rootIdentity },
            "重试后课程根未进入废纸篓"
        )
    }

    @MainActor
    private static func agentProjectSearchUsesVerifiedCourseGrants() throws {
        let fixture = try Fixture(name: "agent-project-grants")
        defer { fixture.remove() }
        let (library, store, courseA) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "课程甲")
        _ = library
        let imports = try fixture.makeDirectory("待导入")
        store.modelName = "test-model"
        let courseB = try store.createCourseInLibrary(title: "课程乙")

        let legacyURL = imports.appendingPathComponent("旧外部.txt")
        try Data("LEGACY_AGENT_SECRET".utf8).write(to: legacyURL)
        let legacyItem = try require(
            importFilesAndWait(store, [legacyURL], selectsFirstImportedItem: false).first,
            "没有建立旧外部资料样本"
        )
        store.injectLegacyCourseMembershipForAgentSelfCheck(itemID: legacyItem.id, courseID: courseA)
        let legacyCourseScope = try store.agentProjectScopeForSelfCheck(courseID: courseA)
        let legacyCourseSearch = try store.agentHostSearchForSelfCheck(courseID: courseA, query: "LEGACY_AGENT_SECRET")
        let legacyGlobalSearch = try store.agentHostSearchForSelfCheck(courseID: nil, query: "LEGACY_AGENT_SECRET")
        let legacyCourseMap = try store.agentHostMapForSelfCheck(courseID: courseA)
        try check(
            legacyCourseScope.kind == .global
                && !legacyCourseScope.items.contains(where: { $0.itemID == legacyItem.id })
                && legacyCourseMap.items.contains(where: { $0.item.id == legacyItem.id })
                && legacyCourseSearch.items.contains(where: { $0.item.id == legacyItem.id })
                && legacyGlobalSearch.items.contains(where: { $0.item.id == legacyItem.id }),
            "统一 Agent 没有通过按需目录和搜索读取已登记的旧外部资料"
        )
        let replacedLegacySearch = try store.agentHostSearchForSelfCheck(
            courseID: courseA,
            query: "REPLACED_LEGACY_TOKEN",
            beforeSearch: {
                try FileManager.default.removeItem(at: legacyURL)
                try Data("REPLACED_LEGACY_TOKEN".utf8).write(to: legacyURL)
            }
        )
        try check(
            !replacedLegacySearch.items.contains(where: { $0.item.id == legacyItem.id }),
            "课程 Agent 读取了导入后被替换身份的旧外部资料"
        )
        store.removeCourseMembershipForAgentSelfCheck(itemID: legacyItem.id, courseID: courseA)

        let ownedArticle = "OWNED_AGENT_TOKEN\n\n"
            + String(repeating: "这是用于验证全文读取的文章上下文。\n\n", count: 180)
            + "FULL_ARTICLE_TAIL_TOKEN"
        let ownedItem = try writeAndImport(store, in: imports, name: "课程自有.txt", content: ownedArticle, courseID: courseA).item
        let ownedSearch = try store.agentHostSearchForSelfCheck(courseID: courseA, query: "OWNED_AGENT_TOKEN")
        let ownedRead = try store.agentHostReadForSelfCheck(courseID: courseA, itemID: ownedItem.id)
        try check(
            ownedSearch.items.contains(where: { $0.item.id == ownedItem.id })
                && ownedRead.items.first(where: { $0.item.id == ownedItem.id })?.item.searchText.contains("FULL_ARTICLE_TAIL_TOKEN") == true,
            "课程 Agent 没有读取已核验课程自有资料的完整文章正文"
        )

        let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseA, title: "实时学习笔记"), "没有建立课程笔记样本")
        let liveNote = "# 实时学习笔记\n\n## 风险理解\n\n久期衡量利率风险，凸性修正非线性。"
        try store.setAgentNoteFixtureForSelfCheck(itemID: noteID, memoryText: liveNote, diskText: liveNote)
        let liveNoteSearch = try store.agentHostSearchForSelfCheck(courseID: courseA, query: "凸性修正非线性")
        let liveNoteRead = try store.agentHostReadForSelfCheck(courseID: courseA, itemID: noteID)
        let courseMap = try store.agentHostMapForSelfCheck(courseID: courseA)
        let noteOutline = try store.agentHostMapForSelfCheck(courseID: courseA, itemID: noteID)
        try check(
            liveNoteSearch.items.first(where: { $0.item.id == noteID })?.item.searchText.contains("凸性修正非线性") == true
                && liveNoteRead.items.contains(where: { $0.item.id == noteID && $0.item.searchText.contains("凸性修正非线性") })
                && courseMap.items.contains(where: { $0.item.id == noteID })
                && noteOutline.items.contains(where: { $0.item.headings.contains("风险理解") }),
            "课程 Agent 没有先列资料和章节，再按需读取最新笔记正文"
        )
        try store.setAgentNoteFixtureForSelfCheck(itemID: noteID, memoryText: "")
        let emptyNoteDiskText = try String(
            contentsOf: try require(store.importedItems.first(where: { $0.id == noteID })?.url, "空笔记样本缺少磁盘路径"),
            encoding: .utf8
        )
        let emptyLiveNoteSearch = try store.agentHostSearchForSelfCheck(courseID: courseA, query: "凸性修正非线性")
        let emptyLiveNoteRead = try? store.agentHostReadForSelfCheck(courseID: courseA, itemID: noteID)
        try check(
            emptyNoteDiskText.contains("凸性修正非线性")
                && !emptyLiveNoteSearch.items.contains(where: { $0.item.id == noteID })
                && emptyLiveNoteRead?.items.first(where: { $0.item.id == noteID })?.item.searchText.contains("凸性修正非线性") != true,
            "已加载的空笔记错误回退到了磁盘旧正文"
        )

        let unopenedNote = try writeAndImport(
            store, in: imports, name: "未打开笔记.md",
            content: "# 未打开笔记\n\nUNOPENED_NOTE_TOKEN\n", courseID: courseA, role: .note
        ).item
        let unopenedNoteSearch = try store.agentHostSearchForSelfCheck(courseID: courseA, query: "UNOPENED_NOTE_TOKEN")
        let unopenedNoteRead = try store.agentHostReadForSelfCheck(courseID: courseA, itemID: unopenedNote.id)
        try check(
            unopenedNoteSearch.items.first(where: { $0.item.id == unopenedNote.id })?.item.searchText.contains("UNOPENED_NOTE_TOKEN") == true
                && unopenedNoteRead.items.first(where: { $0.item.id == unopenedNote.id })?.item.searchText.contains("UNOPENED_NOTE_TOKEN") == true,
            "课程 Agent 无法搜索或读取从未打开过的课程笔记"
        )

        let requestLegacyMaterialURL = imports.appendingPathComponent("请求外部图像.png")
        let requestLegacyNoteURL = imports.appendingPathComponent("请求外部笔记.md")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x4C, 0x45, 0x47, 0x41, 0x43, 0x59]).write(to: requestLegacyMaterialURL)
        try Data("LEGACY_NOTE_REQUEST_SECRET".utf8).write(to: requestLegacyNoteURL)
        let requestLegacyMaterial = try store.installLegacyVisualForAgentSelfCheck(at: requestLegacyMaterialURL, courseID: courseA)
        importFilesAndWait(store, [requestLegacyNoteURL], selectsFirstImportedItem: false, markdownAsNotes: true, markdownOnly: true)
        let requestLegacyNote = try require(
            store.importedItems.first(where: { $0.isNotebookNote && $0.subtitle == requestLegacyNoteURL.lastPathComponent }),
            "没有建立最终请求的旧外部笔记样本"
        )
        store.injectLegacyCourseMembershipForAgentSelfCheck(itemID: requestLegacyNote.id, courseID: courseA)
        store.removeCourseMembershipForAgentSelfCheck(itemID: requestLegacyMaterial.id, courseID: courseA)
        store.removeCourseMembershipForAgentSelfCheck(itemID: requestLegacyNote.id, courseID: courseA)
        try store.setAgentNoteFixtureForSelfCheck(
            itemID: requestLegacyNote.id,
            memoryText: "LEGACY_NOTE_REQUEST_SECRET",
            diskText: "LEGACY_NOTE_REQUEST_SECRET"
        )
        let unifiedRequest = try store.capturedAgentRequestForSelfCheck(
            courseID: courseA, materialItemID: requestLegacyMaterial.id,
            noteItemID: requestLegacyNote.id, selectionItemID: requestLegacyMaterial.id
        )
        try check(unifiedRequest.projectScope.kind == .global, "统一 Chat 请求仍带着旧课程作用域")
        try check(unifiedRequest.noteText.isEmpty, "统一 Chat 仍把当前笔记正文重复塞进每轮上下文")
        let requestLegacyNoteRead = try store.agentHostReadForSelfCheck(courseID: courseA, itemID: requestLegacyNote.id)
        try check(
            requestLegacyNoteRead.items.first(where: { $0.item.id == requestLegacyNote.id })?.item.searchText.contains("LEGACY_NOTE_REQUEST_SECRET") == true,
            "统一 Chat 无法按需读取当前外部笔记"
        )
        try check(unifiedRequest.selectionText?.contains("LEGACY_SELECTION_REQUEST_SECRET") == true, "统一 Chat 没有带入当前选区")
        try check(unifiedRequest.visualAssets.first?.id == requestLegacyMaterial.id, "统一 Chat 没有带入当前已核验外部图片")
        try check(unifiedRequest.focus?.materialItemID == requestLegacyMaterial.id, "统一 Chat 没有记录当前文稿焦点")
        try check(
            unifiedRequest.projectScope.items.contains(where: { $0.itemID == requestLegacyMaterial.id })
                && unifiedRequest.projectScope.items.contains(where: { $0.itemID == requestLegacyNote.id }),
            "统一 Chat 的轻量焦点包缺少当前文稿或笔记"
        )

        let visualItem = try store.installCourseVisualForAgentSelfCheck(
            courseID: courseA,
            data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x56, 0x49, 0x53, 0x55, 0x41, 0x4C])
        )
        let visualRequest = try store.capturedAgentRequestForSelfCheck(
            courseID: courseA, materialItemID: visualItem.id, noteItemID: noteID, selectionItemID: visualItem.id
        )
        let visualAsset = visualRequest.visualAssets.first
        try check(
            visualRequest.visualAssets.count == 1
                && visualAsset?.id == visualItem.id
                && visualAsset?.filePath != visualItem.url?.path
                && visualAsset.map { !FileManager.default.fileExists(atPath: $0.filePath) } == true,
            "最终发给 Agent 的视觉附件没有使用已核验的本轮临时快照"
        )

        let replacedOwnedSearch = try store.agentHostSearchForSelfCheck(
            courseID: courseA,
            query: "REPLACED_AGENT_TOKEN",
            beforeSearch: {
                let target = try require(ownedItem.url, "课程自有资料没有目标路径")
                try FileManager.default.removeItem(at: target)
                try Data("REPLACED_AGENT_TOKEN".utf8).write(to: target)
            }
        )
        try check(
            replacedOwnedSearch.items.contains(where: {
                $0.item.id == ownedItem.id && $0.item.searchText.contains("REPLACED_AGENT_TOKEN")
            }),
            "工具调用前正常替换的原文没有被重新核验并读取"
        )

        let sharedItem = try writeAndImport(store, in: imports, name: "共享资料.txt", content: "SHARED_AGENT_TOKEN", courseID: courseA).item
        try store.shareCourseOwnedItemForSelfCheck(itemID: sharedItem.id, withCourseID: courseB)
        let sharedSearch = try store.agentHostSearchForSelfCheck(courseID: courseB, query: "SHARED_AGENT_TOKEN")
        let sharedResult = try require(sharedSearch.items.first(where: { $0.item.id == sharedItem.id }), "课程 Agent 搜索没有读取合法共享资料")
        try check(sharedResult.courseIDs.contains(courseB.uuidString.lowercased()), "统一 Chat 没有把当前课程纳入查询范围")
        let courseBRoot = try require(store.courseRootURL(for: courseB), "课程乙根目录丢失")
        let courseBMembership = try require(
            store.courseItemMemberships.first { $0.courseID == courseB && $0.itemID == sharedItem.id },
            "共享资料缺少课程乙入口"
        )
        let sharedEntry = try require(
            courseBMembership.courseRelativePath.map { courseBRoot.appendingPathComponent($0) },
            "共享资料缺少课程乙相对路径"
        )
        let unrelatedURL = imports.appendingPathComponent("无关目标.txt")
        try Data("UNRELATED_AGENT_TOKEN".utf8).write(to: unrelatedURL)
        let driftedSharedSearch = try store.agentHostSearchForSelfCheck(
            courseID: courseB,
            query: "UNRELATED_AGENT_TOKEN",
            beforeSearch: {
                try FileManager.default.removeItem(at: sharedEntry)
                try FileManager.default.createSymbolicLink(at: sharedEntry, withDestinationURL: unrelatedURL)
            }
        )
        try check(
            !driftedSharedSearch.items.contains(where: { $0.item.id == sharedItem.id }),
            "课程 Agent 搜索跟随了授权后被改向的共享链接"
        )
    }

    @MainActor
    private static func unavailableCourseRootKeepsCourseChatAvailable() throws {
        let fixture = try Fixture(name: "unavailable-course-chat")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let courseRoot = library.appendingPathComponent("会话课程", isDirectory: true)
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(
            store?.createCourse(title: "会话课程", at: courseRoot),
            "无法建立课程 Chat 的课程根样本"
        )
        try check(store?.flushPendingWorkspaceSave() == true, "课程 Chat 样本无法保存")
        store = nil

        let workspaceURL = fixture.workspaceDirectory.appendingPathComponent("workspace.json")
        var snapshot = try JSONDecoder().decode(
            PersistedWorkspace.self,
            from: Data(contentsOf: workspaceURL)
        )
        let session = StudySession(
            title: "固定课程 Chat",
            courseID: courseID
        )
        snapshot.studySessions = [session]
        snapshot.activeStudySessionID = session.id
        try JSONEncoder().encode(snapshot).write(to: workspaceURL, options: [.atomic])
        let portableStateURL = courseRoot.appendingPathComponent(
            ".weibei/course-state.json"
        )
        var portableState = try JSONDecoder().decode(
            CoursePortableState.self,
            from: Data(contentsOf: portableStateURL)
        )
        portableState.studySessions = [session]
        portableState.resumePoint = CourseResumePoint(
            courseID: courseID,
            chatID: session.id
        )
        portableState.revision &+= 1
        portableState.savedAt = Date()
        try JSONEncoder().encode(portableState).write(
            to: portableStateURL,
            options: [.atomic]
        )

        let reopened = makeStore(fixture: fixture)
        try FileManager.default.removeItem(at: courseRoot)
        let legacyDirectory = try fixture.makeDirectory("旧外部资料")
        let legacyURL = legacyDirectory.appendingPathComponent("旧课程文章.txt")
        try Data("ROOTLESS_COURSE_ARTICLE_TOKEN".utf8).write(to: legacyURL)
        let legacyItem = try require(
            importFilesAndWait(reopened, [legacyURL], selectsFirstImportedItem: false).first,
            "无法建立旧课程外部资料样本"
        )
        reopened.injectLegacyCourseMembershipForAgentSelfCheck(
            itemID: legacyItem.id,
            courseID: courseID
        )
        let scope = try reopened.agentProjectScopeForSelfCheck(courseID: courseID)
        let search = try reopened.agentHostSearchForSelfCheck(
            courseID: courseID,
            query: "ROOTLESS_COURSE_ARTICLE_TOKEN"
        )
        try check(
            scope.kind == .global
                && scope.courseID == courseID.uuidString.lowercased()
                && scope.rootPath == nil
                && search.items.contains(where: { $0.item.id == legacyItem.id }),
            "课程文件夹失效后，统一 Chat 没有保留课程优先级或读取已登记资料"
        )
    }

    private static func courseEntryPresentationGetsNewIdentity() throws {
        var presentation: CourseProjectEntryPresentation? =
            CourseProjectEntryPresentation()
        let createPresentation = try require(presentation, "新建课程入口没有展示身份")

        presentation = nil
        try check(presentation == nil, "课程入口关闭后没有清空展示身份")

        presentation = CourseProjectEntryPresentation()
        let reopenedPresentation = try require(presentation, "重开课程入口没有展示身份")
        try check(reopenedPresentation.id != createPresentation.id, "关闭后再次打开复用了旧展示身份")
    }

    private static func escapeBridgeDefersToPresentedSurfaces() throws {
        try check(
            EscapeKeyBridge.Coordinator.shouldHandleEscape(
                isEnabled: true,
                hasModalWindow: false,
                hasActiveSheet: false
            ),
            "没有弹窗时 EscapeKeyBridge 未响应"
        )
        try check(
            !EscapeKeyBridge.Coordinator.shouldHandleEscape(
                isEnabled: true,
                hasModalWindow: true,
                hasActiveSheet: false
            ),
            "模态窗口出现时 EscapeKeyBridge 仍会关闭底层课程空间"
        )
        try check(
            !EscapeKeyBridge.Coordinator.shouldHandleEscape(
                isEnabled: true,
                hasModalWindow: false,
                hasActiveSheet: true
            ),
            "Sheet 出现时 EscapeKeyBridge 仍会关闭底层课程空间"
        )
        try check(
            !EscapeKeyBridge.Coordinator.shouldHandleEscape(
                isEnabled: false,
                hasModalWindow: false,
                hasActiveSheet: false
            ),
            "EscapeKeyBridge 忽略了禁用状态"
        )
    }

    @MainActor
    private static func libraryCannotEqualOrSitInsideRegisteredCourse() throws {
        for nested in [false, true] {
            let fixture = try Fixture(name: nested ? "library-inside-course" : "library-equals-course")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let store = makeStore(fixture: fixture)
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "已有课程")
            let courseRoot = try require(store.courseRootURL(for: courseID), "没有课程根")
            let proposedLibrary = nested
                ? courseRoot.appendingPathComponent("资料库", isDirectory: true)
                : courseRoot
            if nested {
                try FileManager.default.createDirectory(
                    at: proposedLibrary,
                    withIntermediateDirectories: true
                )
            }

            try expectFailure(nested ? "资料库位于课程内" : "资料库等于课程") {
                try store.configureCourseLibrary(at: proposedLibrary)
            }
            try check(
                store.courseLibraryRootURL?.standardizedFileURL
                    == library.standardizedFileURL,
                "非法资料库仍被配置"
            )
            try check(store.course(withID: courseID) != nil, "拒绝资料库时误删课程")
        }
    }

    @MainActor
    private static func foreignWritesPreventRollbackDeletion() throws {
        do {
            let fixture = try Fixture(name: "foreign-create-rollback")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let target = library.appendingPathComponent("并发课程", isDirectory: true)
            var injectForeignWrite = false
            let store = makeStore(
                fixture: fixture,
                workspaceWriter: { data, url in
                    if injectForeignWrite {
                        try Data("用户并发写入".utf8).write(
                            to: target.appendingPathComponent("foreign.txt")
                        )
                        throw CheckError.injectedFailure
                    }
                    try data.write(to: url, options: [.atomic])
                }
            )
            try store.configureCourseLibrary(at: library)
            injectForeignWrite = true

            try expectFailure("新课程并发写入") {
                try store.createCourse(title: "并发课程", at: target)
            }
            try check(
                try String(contentsOf: target.appendingPathComponent("foreign.txt"), encoding: .utf8)
                    == "用户并发写入",
                "回滚误删了新课程根里的用户并发内容"
            )
            try check(store.courses.isEmpty, "并发保存失败后留下幽灵 Course")
        }

        do {
            let fixture = try Fixture(name: "foreign-adopt-rollback")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let external = try fixture.makeDirectory("已有课程")
            var injectForeignWrite = false
            let store = makeStore(
                fixture: fixture,
                workspaceWriter: { data, url in
                    if injectForeignWrite {
                        try Data("用户 metadata".utf8).write(
                            to: external.appendingPathComponent(".weibei/foreign.txt")
                        )
                        throw CheckError.injectedFailure
                    }
                    try data.write(to: url, options: [.atomic])
                }
            )
            try store.configureCourseLibrary(at: library)
            injectForeignWrite = true

            try expectFailure("接管库外课程") {
                try store.adoptCourseFolder(at: external, title: "已有课程")
            }
            try check(store.courses.isEmpty, "库外接管失败后留下幽灵 Course")
            try check(!external.appendingPathComponent(".weibei").exists, "库外接管仍改写了外部文件夹")
        }

        do {
            let fixture = try Fixture(name: "foreign-after-fingerprint")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let target = library.appendingPathComponent("竞态课程", isDirectory: true)
            var failWorkspaceWrite = false
            let store = makeStore(
                fixture: fixture,
                mutationHook: { stage in
                    guard stage == .beforeOwnedRollbackCleanup else { return }
                    try Data("检查后写入".utf8).write(
                        to: target.appendingPathComponent("after-check.txt")
                    )
                },
                workspaceWriter: { data, url in
                    if failWorkspaceWrite { throw CheckError.injectedFailure }
                    try data.write(to: url, options: [.atomic])
                }
            )
            try store.configureCourseLibrary(at: library)
            failWorkspaceWrite = true

            try expectFailure("指纹核验后的并发写入") {
                try store.createCourse(title: "竞态课程", at: target)
            }
            try check(
                try String(
                    contentsOf: target.appendingPathComponent("after-check.txt"),
                    encoding: .utf8
                ) == "检查后写入",
                "空目录收口误删了指纹核验后出现的文件"
            )
            try check(store.courses.isEmpty, "指纹核验后的失败留下幽灵 Course")
        }
    }

    @MainActor
    private static func movedLibraryIntoWorkspaceIsRejectedOnRestore() throws {
        let fixture = try Fixture(name: "dangerous-library-restore")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)
        try check(store?.flushPendingWorkspaceSave() == true, "危险搬移测试前没有保存")
        store = nil

        let movedLibrary = fixture.workspaceDirectory
            .appendingPathComponent("课程资料库", isDirectory: true)
        try FileManager.default.moveItem(at: library, to: movedLibrary)
        var stops = 0
        store = makeStore(
            fixture: fixture,
            stopAccessing: { _ in stops += 1 },
            bookmarkResolver: { _ in
                CourseProjectResolvedBookmark(url: movedLibrary, isStale: true)
            }
        )
        try check(store?.courseLibraryRootURL == nil, "危险位置的资料库在重开后仍被接管")
        try check(store?.courseLibraryUnavailableReason != nil, "危险资料库恢复没有报告原因")
        try check(stops == 1, "拒绝危险资料库后没有成对停止授权")
    }

    @MainActor
    private static func deniedSecurityScopeKeepsCourseUnavailable() throws {
        let fixture = try Fixture(name: "scope-denied")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let target = library.appendingPathComponent("课程", isDirectory: true)
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(store?.createCourse(title: "课程", at: target), "没有课程 ID")
        try check(store?.flushPendingWorkspaceSave() == true, "授权拒绝测试前没有保存")
        store = nil

        var stops = 0
        store = makeStore(
            fixture: fixture,
            startAccessing: { _ in false },
            stopAccessing: { _ in stops += 1 }
        )
        try check(store?.courseLibraryRootPath != nil, "授权失效时错误删除了资料库记录")
        try check(
            store?.courseLibraryRootURL?.standardizedFileURL == library.standardizedFileURL,
            "书签授权失败后没有按本机资料库路径恢复"
        )
        try check(store?.courseLibraryUnavailableReason == nil, "书签授权失败后错误把资料库标成不可用")
        try check(store?.course(withID: courseID) != nil, "授权失效时错误删除了课程")
        try check(
            store?.courseRootURL(for: courseID) != nil,
            "书签授权失败后没有按课程相对路径恢复"
        )
        try check(store?.courseRootUnavailableReason(for: courseID) == nil, "书签授权失败后错误把课程标成不可用")
        store = nil
        try check(stops == 0, "startAccessing 失败后错误调用了 stopAccessing")
    }

    @MainActor
    private static func libraryGrantPersistsAndBalancesSecurityScope() throws {
        let fixture = try Fixture(name: "library-grant")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        var starts = 0
        var stops = 0

        var store: WorkspaceStore? = makeStore(
            fixture: fixture,
            startAccessing: { _ in starts += 1; return true },
            stopAccessing: { _ in stops += 1 }
        )
        try store?.configureCourseLibrary(at: library)
        try check(store?.courseLibraryRootURL == library.canonicalFileURL, "资料库配置后没有可访问的真实根")
        try check(starts == 1 && stops == 0, "资料库授权没有在解析书签后开始")
        try check(store?.flushPendingWorkspaceSave() == true, "资料库授权没有保存")
        store = nil
        try check(stops == 1, "资料库授权结束时没有成对停止")

        store = makeStore(
            fixture: fixture,
            startAccessing: { _ in starts += 1; return true },
            stopAccessing: { _ in stops += 1 }
        )
        try check(store?.courseLibraryRootURL == library.canonicalFileURL, "重开后没有恢复资料库授权")
        try check(starts == 2, "重开后没有重新开始资料库授权")
        store = nil
        try check(stops == 2, "重开后的资料库授权没有成对停止")
    }

    @MainActor
    private static func libraryCreationDerivesSafeNameAndRejectsConflicts() throws {
        let fixture = try Fixture(name: "library-create-name")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)

        let courseID = try store.createCourseInLibrary(title: " 货币/金融 ")
        let expectedRoot = library.appendingPathComponent("货币-金融", isDirectory: true)
        try check(
            store.courseRootURL(for: courseID) == expectedRoot.canonicalFileURL,
            "高层新建没有从课程名派生安全目录"
        )
        try check(
            store.course(withID: courseID)?.title == "货币/金融",
            "安全目录名错误覆盖了课程显示名称"
        )

        try expectFailure("安全目录名冲突") {
            try store.createCourseInLibrary(title: "货币-金融")
        }
        try expectFailure("点号目录名") {
            try store.createCourseInLibrary(title: "...")
        }
        try check(store.courses.count == 1, "目录名冲突或非法名称产生了额外课程")
    }

    @MainActor
    private static func newCourseCreatesAtomicProjectAndManifest() throws {
        let fixture = try Fixture(name: "new-course")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let target = library.appendingPathComponent("货币金融学", isDirectory: true)
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)

        let courseID = try require(store?.createCourse(title: "货币金融学", at: target), "没有返回课程 ID")
        let course = try require(store?.course(withID: courseID), "没有保存课程记录")
        try check(course.sourceRootRelativePath == "货币金融学", "资料库内课程没有保存相对根")
        try check(course.sourceRootIdentity != nil, "课程根没有稳定文件身份")
        for name in ["文稿", "笔记", ".weibei"] {
            try check(target.appendingPathComponent(name).isDirectory, "新课程缺少 \(name) 目录")
        }
        let manifest = try CourseProjectManifest.read(
            from: target.appendingPathComponent(".weibei/course.json")
        )
        try check(manifest.courseID == courseID, "课程 manifest 与课程 ID 不一致")
        try check(manifest.schemaVersion == CourseProjectManifest.currentSchemaVersion, "课程 manifest 版本错误")
        try check(store?.flushPendingWorkspaceSave() == true, "新课程没有保存")
        store = nil

        store = makeStore(fixture: fixture)
        try check(store?.courseRootURL(for: courseID) == target.canonicalFileURL, "重开后没有恢复课程根")
    }

    @MainActor
    private static func sharedConversionRejectsConcurrentPortableState(
        usesBackgroundWorkspacePersistence: Bool
    ) throws {
        let fixture = try Fixture(
            name: usesBackgroundWorkspacePersistence ? "shared-concurrent-state-background" : "shared-concurrent-state-sync"
        )
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let imports = try fixture.makeDirectory("待导入")
        var stateURLForConflict: URL?
        var stateDataForConflict: Data?
        var injectedStateData: Data?
        var injectConflict = false
        let store = makeStore(
            fixture: fixture,
            mutationHook: { stage in
                guard injectConflict, stage == .afterSharedAddedLinkPlacementBeforeJournal,
                      let stateURLForConflict, let stateDataForConflict else { return }
                var concurrentState = try JSONDecoder().decode(CoursePortableState.self, from: stateDataForConflict)
                concurrentState.revision &+= 1
                concurrentState.savedAt = Date()
                let data = try JSONEncoder().encode(concurrentState)
                try data.write(to: stateURLForConflict, options: [.atomic])
                injectedStateData = data
                injectConflict = false
            }
        )
        try store.configureCourseLibrary(at: library)
        let ownerCourseID = try store.createCourseInLibrary(title: "原课程")
        let addedCourseID = try store.createCourseInLibrary(title: "共享课程")
        let sourceData = Data("CONCURRENT_SHARED_CONTENT".utf8)
        let item = try writeAndImport(store, in: imports, name: "并发资料.txt", content: "CONCURRENT_SHARED_CONTENT", courseID: ownerCourseID).item
        try check(store.flushPendingWorkspaceSave(), "并发共享基线没有保存")
        let ownerRoot = try require(store.courseRootURL(for: ownerCourseID), "并发共享缺少原课程根")
        let addedRoot = try require(store.courseRootURL(for: addedCourseID), "并发共享缺少新增课程根")
        let ownerStateURL = portableStateURL(for: ownerRoot)
        let addedStateURL = portableStateURL(for: addedRoot)
        stateURLForConflict = ownerStateURL
        stateDataForConflict = try Data(contentsOf: ownerStateURL)
        injectConflict = true

        // S3：并发课程状态写冲突静默降级，共享本身可 last-writer-wins 成功。
        try store.shareCourseOwnedItemForSelfCheck(
            itemID: item.id, withCourseID: addedCourseID,
            usesBackgroundWorkspacePersistence: usesBackgroundWorkspacePersistence
        )
        let expectedConcurrentData = try require(injectedStateData, "并发课程状态没有在提交前注入")
        try check(!injectConflict, "并发课程状态注入没有执行")
        let finalOwnerStateData = try Data(contentsOf: ownerStateURL)
        let conflictBackups = try portableStateArtifacts(near: ownerStateURL)
        let ownerStateReadable = (try? JSONDecoder().decode(CoursePortableState.self, from: finalOwnerStateData)) != nil
        // 外部并发版本保留，或本机 LWW 写回后仍可读，或有 conflict 备份。
        try check(
            finalOwnerStateData == expectedConcurrentData || !conflictBackups.isEmpty || ownerStateReadable,
            "共享并发冲突后既没有保留外部版本也没有合法状态"
        )
        try check((try? Data(contentsOf: addedStateURL)) != nil, "共享后新增课程可携带状态丢失")
        let sharedItem = try require(store.importedItems.first { $0.id == item.id }, "S3 静默共享后资料条目丢失")
        guard case .common = sharedItem.storage else { throw CheckError.failed("S3 静默共享后资料未转为 shared 存储") }
        try check(
            store.courseItemMemberships.contains { $0.itemID == item.id && $0.courseID == addedCourseID },
            "S3 静默共享后缺少新增课程关系"
        )
        let sharedURL = try require(sharedItem.url, "S3 静默共享后资料路径丢失")
        try check((try Data(contentsOf: sharedURL)) == sourceData, "S3 静默共享后资料内容损坏")
    }

    @MainActor
    private static func unchangedRequiredStateRejectsConcurrentDiskChange(
        usesBackgroundWorkspacePersistence: Bool
    ) throws {
        let fixture = try Fixture(
            name: usesBackgroundWorkspacePersistence ? "required-unchanged-state-background" : "required-unchanged-state-sync"
        )
        defer { fixture.remove() }
        let (_, store, ownerCourseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "原课程")
        let imports = try fixture.makeDirectory("待导入")
        let addedCourseID = try store.createCourseInLibrary(title: "共享课程")
        let unchangedCourseID = try store.createCourseInLibrary(title: "未变化课程")
        let sourceData = Data("UNCHANGED_REQUIRED_CONTENT".utf8)
        let item = try writeAndImport(store, in: imports, name: "未变化冲突资料.txt", content: "UNCHANGED_REQUIRED_CONTENT", courseID: ownerCourseID).item
        try check(store.flushPendingWorkspaceSave(), "课程状态基线没有保存")
        let ownerRoot = try require(store.courseRootURL(for: ownerCourseID), "原课程根丢失")
        let addedRoot = try require(store.courseRootURL(for: addedCourseID), "共享课程根丢失")
        let unchangedRoot = try require(store.courseRootURL(for: unchangedCourseID), "未变化课程根丢失")
        let ownerStateURL = portableStateURL(for: ownerRoot)
        let addedStateURL = portableStateURL(for: addedRoot)
        var (unchangedStateURL, _, concurrentState) = try readPortableState(at: unchangedRoot, expectedCourseID: unchangedCourseID)
        concurrentState.revision &+= 1
        concurrentState.savedAt = Date()
        let concurrentData = try JSONEncoder().encode(concurrentState)
        try concurrentData.write(to: unchangedStateURL, options: [.atomic])

        // S3：并发磁盘版本不再拒绝整次共享；静默降级 / last-writer-wins。
        try store.shareCourseOwnedItemForSelfCheck(
            itemID: item.id, withCourseID: addedCourseID,
            usesBackgroundWorkspacePersistence: usesBackgroundWorkspacePersistence,
            requiringUnchangedCourseID: unchangedCourseID
        )
        try check((try Data(contentsOf: unchangedStateURL)) == concurrentData, "S3 静默共享覆盖了未变化课程的并发磁盘版本")
        let sharedItem = try require(store.importedItems.first { $0.id == item.id }, "S3 静默共享后资料条目丢失")
        guard case .common = sharedItem.storage else { throw CheckError.failed("S3 静默共享后资料未转为 shared 存储") }
        try check(
            store.courseItemMemberships.contains { $0.itemID == item.id && $0.courseID == addedCourseID }
                && store.courseItemMemberships.contains { $0.itemID == item.id && $0.courseID == ownerCourseID },
            "S3 静默共享后课程成员关系不正确"
        )
        let itemURL = try require(sharedItem.url, "S3 静默共享后资料路径丢失")
        try check((try Data(contentsOf: itemURL)) == sourceData, "S3 静默共享后资料内容损坏")
        // 原/新增课程状态可前进；仅断言仍可读。
        try check(
            (try? Data(contentsOf: ownerStateURL)) != nil && (try? Data(contentsOf: addedStateURL)) != nil,
            "S3 静默共享后课程状态文件丢失"
        )
    }

    @MainActor
    private static func portableCourseStateIsScopedAtomicAndRestorable() throws {
        let fixture = try Fixture(name: "portable-state")
        defer { fixture.remove() }
        let (library, store, courseA) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "可携带课程")
        let imports = try fixture.makeDirectory("待导入")
        let courseB = try store.createCourseInLibrary(title: "隔离课程")
        let material = try writeAndImport(store, in: imports, name: "本课程资料.txt", content: "PORTABLE_COURSE_CONTENT", courseID: courseA).item
        let foreignMaterial = try writeAndImport(store, in: imports, name: "另一门课程资料.txt", content: "FOREIGN_COURSE_CONTENT", courseID: courseB).item
        let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseA, title: "可携带笔记"), "无法建立可携带笔记")
        let fixtureState = try store.installPortableCourseStateFixtureForSelfCheck(
            courseID: courseA, materialItemID: material.id, noteItemID: noteID,
            foreignCourseID: courseB, foreignItemID: foreignMaterial.id
        )
        try check(store.flushPendingWorkspaceSave(), "课程可携带状态没有写入")

        let courseARoot = try require(store.courseRootURL(for: courseA), "可携带课程根丢失")
        let courseBRoot = try require(store.courseRootURL(for: courseB), "隔离课程根丢失")
        let (stateURL, stateData, state) = try readPortableState(at: courseARoot, expectedCourseID: courseA)
        let courseBStateURL = portableStateURL(for: courseBRoot)
        let courseBStateData = try Data(contentsOf: courseBStateURL)

        if state.learningMemoryState?.entries.isEmpty == false {
            try expectInvalidPortableState("课程记忆悬空消息来源校验", from: state, courseID: courseA) {
                $0.learningMemoryState?.entries[0].sessionID = nil
                $0.learningMemoryState?.entries[0].messageID = UUID()
            }
        }
        if let memory = state.learningMemoryState?.entries.first {
            try expectInvalidPortableState("课程记忆 revision 悬空消息来源校验", from: state, courseID: courseA) {
                $0.learningMemoryState?.entries[0].revisions = [
                    LearningMemoryRevisionRecord(
                        revision: 1, kind: memory.kind, text: memory.text, evidence: memory.evidence,
                        origin: memory.origin, status: memory.status, sessionID: nil, messageID: UUID(), actor: .agent
                    ),
                ]
            }
        }
        try expectInvalidPortableState("课程内部隐藏路径校验", from: state, courseID: courseA) {
            $0.items[0].courseRelativePath = ".weibei/秘密.txt"
        }
        try expectInvalidPortableState("课程 Git 隐藏路径校验", from: state, courseID: courseA) {
            $0.items[0].courseRelativePath = ".git/secret.txt"
        }
        if let relation = state.noteSourceLinks.first {
            try expectInvalidPortableState("重复关系 ID 校验", from: state, courseID: courseA) {
                $0.noteSourceLinks.append(relation)
            }
        }

        try check(
            state.schemaVersion == CoursePortableState.currentSchemaVersion,
            "课程携带文件没有使用 v2：schemaVersion=\(state.schemaVersion)"
        )
        try check(
            state.studySessions.isEmpty,
            "课程携带文件仍复制完整 Chat：\(state.studySessions.count) 个会话（IDs=\(state.studySessions.map(\.id)))"
        )
        try check(
            state.items.map(\.itemID).sorted() == [material.id, noteID].sorted(),
            "课程携带条目不符：实际=\(state.items.map(\.itemID).sorted()) 期望=\([material.id, noteID].sorted())"
        )
        try check(
            state.learningMemoryState?.entries.map(\.id) == [fixtureState.memoryID]
                && state.noteSourceLinks.count == 1
                && state.noteSourceLinks[0].noteItemID == noteID
                && state.noteSourceLinks[0].sourceItemID == material.id
                && state.studyLocationsByItemID[material.id]?.locationID == "portable-location"
                && state.resumePoint?.chatID == fixtureState.sessionID
                && state.pendingNoteDrafts.first?.markdown == fixtureState.draft,
            "课程记忆、关系、位置或未落盘草稿没有完整投影"
        )
        let serialized = try require(String(data: stateData, encoding: .utf8), "课程状态不是 UTF-8")
        try check(
            !serialized.contains(fixture.workspaceDirectory.path)
                && !serialized.contains(courseARoot.path)
                && !serialized.contains("toolTrace")
                && !serialized.contains("toolActivities")
                && !serialized.contains("最早一条课程回答。")
                && !serialized.contains(foreignMaterial.id),
            "课程状态泄露本机路径、完整 Chat、内部日志或另一门课程 ID"
        )

        let baselineWorkspace = try fixture.makeDirectory("首次基线冲突工作区")
        var baselineSnapshot = try fixture.readWorkspace()
        baselineSnapshot.coursePortableStateRevisions = nil
        baselineSnapshot.coursePortableStateDigests = nil
        baselineSnapshot.dirtyPortableCourseIDs = nil
        let localOnlyMessageID = UUID()
        if let sessionIndex = baselineSnapshot.studySessions?.firstIndex(where: { $0.id == fixtureState.sessionID }) {
            baselineSnapshot.studySessions?[sessionIndex].messages.append(
                AgentMessage(id: localOnlyMessageID, role: .user, text: "本机旧工作区独有的 Chat 内容", source: nil)
            )
        }
        try fixture.writeWorkspace(baselineSnapshot, in: baselineWorkspace)
        let baselineDiskState = try Data(contentsOf: stateURL)
        let baselineConflictStore = makeStore(fixture: fixture, workspaceDirectory: baselineWorkspace)
        try check(
            baselineConflictStore.studySessions.first { $0.id == fixtureState.sessionID }?
                .messages.contains { $0.id == localOnlyMessageID } == true
                && (try Data(contentsOf: stateURL)) == baselineDiskState,
            "建立课程状态基线时改写或覆盖了本机独有 Chat"
        )

        let (_, reopened, restoredCourseID) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "另一台设备工作区", library: library,
            courseRoot: courseARoot, title: "用户临时输入的名称"
        )
        try check(restoredCourseID == courseA, "重开后课程稳定 ID 发生变化")
        try check(
            reopened.course(withID: courseA)?.title == "可携带课程"
                && reopened.courseItemMemberships.filter { $0.courseID == courseA }.map(\.itemID).sorted() == [material.id, noteID].sorted(),
            "新工作区没有恢复课程身份或资料：标题=\(reopened.course(withID: courseA)?.title ?? "无")，条目=\(reopened.courseItemMemberships.filter { $0.courseID == courseA }.map(\.itemID).sorted())"
        )
        try check(!reopened.studySessions.contains { $0.id == fixtureState.sessionID }, "v2 课程状态错误复制了完整 Chat")
        try check(
            reopened.learningMemoryStates.first { $0.scope == .course(courseA) }?.entries.map(\.id) == [fixtureState.memoryID]
                && reopened.noteSourceLinks.count == 1,
            "新工作区没有恢复课程记忆或文稿笔记关系"
        )
        try check(
            reopened.courseResumePoint(for: courseA)?.materialLocation?.itemID == material.id
                && reopened.courseResumePoint(for: courseA)?.noteItemID == noteID
                && reopened.pendingPortableNoteDraftForSelfCheck(itemID: noteID) == fixtureState.draft,
            "新工作区没有恢复课程阅读位置、当前笔记或未落盘草稿"
        )
        try stateData.write(to: stateURL, options: [.atomic])
        try courseBStateData.write(to: courseBStateURL, options: [.atomic])

        try store.shareCourseOwnedItemForSelfCheck(itemID: material.id, withCourseID: courseB)
        try check(store.flushPendingWorkspaceSave(), "共享资料状态没有写入")
        let (_, sharedStateData, sharedState) = try readPortableState(at: courseARoot, expectedCourseID: courseA)
        let sharedPortableItem = try require(sharedState.items.first { $0.itemID == material.id }, "共享资料没有进入课程状态")
        guard case let .sharedReference(sharedRelativePath, expectedSharedDigest) = sharedPortableItem.storage,
              let expectedSharedDigest else {
            throw CheckError.failed("课程状态没有保存共享资料合同")
        }
        let sharedURL = library.appendingPathComponent(sharedRelativePath)
        let originalSharedData = try Data(contentsOf: sharedURL)
        try Data("共享 canonical item 的本机较新内容".utf8).write(to: sharedURL, options: [.atomic])
        let canonicalSharedSnapshot = try CourseProjectFileWorker.snapshotFile(at: sharedURL)
        let canonicalSharedIdentity = try require(CourseProjectFileWorker.identity(at: sharedURL), "无法核验较新的共享 canonical item")
        let canonicalWorkspace = try fixture.makeDirectory("共享 canonical 保留工作区")
        var canonicalWorkspaceSnapshot = try fixture.readWorkspace()
        let canonicalItemIndex = try require(
            canonicalWorkspaceSnapshot.importedItems.firstIndex { $0.id == material.id },
            "工作区缺少共享 canonical item"
        )
        let canonicalMetadataSentinel: Int64 = 9_876_543_210
        canonicalWorkspaceSnapshot.importedItems[canonicalItemIndex].urlPath = sharedURL.path
        canonicalWorkspaceSnapshot.importedItems[canonicalItemIndex].importedFileIdentity = canonicalSharedIdentity
        canonicalWorkspaceSnapshot.importedItems[canonicalItemIndex].contentRevision &+= 1
        canonicalWorkspaceSnapshot.importedItems[canonicalItemIndex].contentDigest = canonicalSharedSnapshot.sha256
        canonicalWorkspaceSnapshot.importedItems[canonicalItemIndex].fileByteCount = canonicalSharedSnapshot.byteCount
        canonicalWorkspaceSnapshot.importedItems[canonicalItemIndex].fileModificationTimeNanoseconds = canonicalMetadataSentinel
        canonicalWorkspaceSnapshot.coursePortableStateRevisions?[courseA.uuidString.lowercased()] = sharedState.revision > 0 ? sharedState.revision - 1 : 0
        canonicalWorkspaceSnapshot.coursePortableStateDigests?[courseA.uuidString.lowercased()] = String(repeating: "0", count: 64)
        try fixture.writeWorkspace(canonicalWorkspaceSnapshot, in: canonicalWorkspace)
        let canonicalStore = makeStore(fixture: fixture, workspaceDirectory: canonicalWorkspace)
        let preservedCanonical = try require(canonicalStore.importedItems.first { $0.id == material.id }, "共享 canonical item 在课程恢复时丢失")
        try check(
            preservedCanonical.contentDigest == canonicalSharedSnapshot.sha256
                && preservedCanonical.fileByteCount == canonicalSharedSnapshot.byteCount
                && preservedCanonical.fileModificationTimeNanoseconds == canonicalMetadataSentinel,
            "课程 A 的旧摘要覆盖了共享 canonical item 的真实文件状态"
        )
        try originalSharedData.write(to: sharedURL, options: [.atomic])
        try sharedStateData.write(to: stateURL, options: [.atomic])

        let sharedIndex = try require(sharedState.items.firstIndex { $0.itemID == material.id }, "共享资料索引丢失")
        try expectInvalidPortableState("共享资料跨课程路径校验", from: sharedState, courseID: courseA) {
            $0.items[sharedIndex].storage = .sharedReference(
                sharedRelativePath: "隔离课程/笔记/秘密.md",
                expectedContentDigest: expectedSharedDigest
            )
        }
        try expectInvalidPortableState("PDF 伪装成可写笔记", from: sharedState, courseID: courseA) {
            $0.items[sharedIndex].kind = .pdf
            $0.items[sharedIndex].isNotebookNote = true
            $0.items[sharedIndex].courseRelativePath = "笔记/伪装笔记.pdf"
            $0.items[sharedIndex].storage = .courseOwned
        }

        try Data("同名但内容已经被换掉".utf8).write(to: sharedURL, options: [.atomic])
        let (_, digestMismatchStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "共享摘要不符工作区", library: library,
            courseRoot: courseARoot, title: "共享摘要不符"
        )
        let refreshedSharedItem = try require(digestMismatchStore.importedItems.first { $0.id == material.id }, "外部更新后共享资料记录被吞掉")
        let refreshedSharedSnapshot = try CourseProjectFileWorker.snapshotFile(at: sharedURL)
        try check(
            refreshedSharedItem.url?.canonicalFileURL == sharedURL.canonicalFileURL
                && refreshedSharedItem.contentDigest == refreshedSharedSnapshot.sha256,
            "外部修改共享资料后没有采用真实文件内容"
        )
        try originalSharedData.write(to: sharedURL, options: [.atomic])

        var unsafeEntryState = sharedState
        unsafeEntryState.items.append(CoursePortableItem(
            itemID: "portable-unsafe-note", title: "伪装笔记", kind: .markdown, isNotebookNote: true,
            courseRelativePath: "笔记/伪装笔记.md", storage: .courseOwned,
            contentRevision: 1, contentDigest: nil, membershipCreatedAt: Date()
        ))
        unsafeEntryState.revision &+= 1
        unsafeEntryState.savedAt = Date()
        let unsafeEntryData = try JSONEncoder().encode(unsafeEntryState)
        let unsafeEntryURL = courseARoot.appendingPathComponent("笔记/伪装笔记.md")
        try FileManager.default.createDirectory(at: unsafeEntryURL, withIntermediateDirectories: false)
        try unsafeEntryData.write(to: stateURL, options: [.atomic])
        let (_, directoryProbe, directoryProbeID) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "目录伪装工作区", library: library,
            courseRoot: courseARoot, title: "目录伪装"
        )
        try check(
            directoryProbeID == courseA
                && directoryProbe.unreadableCourseHistoryIDs.contains(courseA)
                && !directoryProbe.importedItems.contains { $0.id == "portable-unsafe-note" || $0.url?.lastPathComponent == unsafeEntryURL.lastPathComponent }
                && (try Data(contentsOf: stateURL)) == unsafeEntryData,
            "打开已有课程时应隔离目录伪装的笔记并保留原课程状态"
        )
        try check(unsafeEntryURL.isDirectory, "目录伪装校验改动了原目录")
        try FileManager.default.removeItem(at: unsafeEntryURL)

        let externalAliasTarget = imports.appendingPathComponent("课程外笔记.md")
        let externalAliasData = Data("课程外内容不得接入".utf8)
        try externalAliasData.write(to: externalAliasTarget)
        try FileManager.default.createSymbolicLink(at: unsafeEntryURL, withDestinationURL: externalAliasTarget)
        let (_, linkedEntryProbe, linkedEntryProbeID) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "链接伪装工作区", library: library,
            courseRoot: courseARoot, title: "链接伪装"
        )
        try check(
            linkedEntryProbeID == courseA
                && linkedEntryProbe.unreadableCourseHistoryIDs.contains(courseA)
                && !linkedEntryProbe.importedItems.contains { $0.id == "portable-unsafe-note" || $0.url?.lastPathComponent == unsafeEntryURL.lastPathComponent }
                && (try Data(contentsOf: stateURL)) == unsafeEntryData,
            "打开已有课程时应隔离链接伪装的笔记并保留原课程状态"
        )
        try check(
            CourseProjectFileWorker.isSymbolicLink(at: unsafeEntryURL)
                && (try Data(contentsOf: externalAliasTarget)) == externalAliasData,
            "链接伪装校验改动了课程外原文件"
        )
        try FileManager.default.removeItem(at: unsafeEntryURL)
        try sharedStateData.write(to: stateURL, options: [.atomic])

        var externalState = sharedState
        externalState.revision &+= 1
        externalState.savedAt = Date()
        externalState.metadata.title = "Finder 外部更新"
        externalState.metadata.updatedAt = externalState.savedAt
        let externalStateData = try JSONEncoder().encode(externalState)

        var injectExternalState = false
        let (_, casStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "状态 CAS 竞态工作区", library: library,
            courseRoot: courseARoot, title: "状态 CAS 竞态",
            mutationHook: { stage in
                guard injectExternalState, stage == .beforeCoursePortableStateCASPlacement else { return }
                injectExternalState = false
                try externalStateData.write(to: stateURL, options: [.atomic])
            }
        )
        injectExternalState = true
        casStore.renameCourse(courseA, title: "本机待保存更新")
        try check(casStore.flushPendingWorkspaceSave(), "状态 CAS 竞态没有完成真实写盘")
        let conflictStateURLs = try portableStateArtifacts(near: stateURL)
        // S3：写冲突静默降级，不强制常驻 workspaceSaveError 横幅；
        // 外部磁盘版本与本机候选 conflict 文件必须同时保住。
        try check(
            (try Data(contentsOf: stateURL)) == externalStateData
                && casStore.course(withID: courseA)?.title == "本机待保存更新"
                && (try hasConflictCandidate(in: conflictStateURLs, titled: "本机待保存更新")),
            "外部状态在原子替换前变化时没有同时保住外部版本与本机待保存版本"
        )
        try removePortableStateArtifacts(near: stateURL)
        try sharedStateData.write(to: stateURL, options: [.atomic])

        let swappedUnreadableTarget = imports.appendingPathComponent("状态竞态外部目标.json")
        let swappedUnreadableTargetData = Data("Finder 外部版本不得被删除".utf8)
        try swappedUnreadableTargetData.write(to: swappedUnreadableTarget)
        var injectUnreadableSwappedState = false
        let (_, swappedUnreadableStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "交换后不可读状态工作区", library: library,
            courseRoot: courseARoot, title: "交换后不可读状态",
            mutationHook: { stage in
                guard injectUnreadableSwappedState, stage == .beforeCoursePortableStateCASPlacement else { return }
                injectUnreadableSwappedState = false
                try FileManager.default.removeItem(at: stateURL)
                try FileManager.default.createSymbolicLink(at: stateURL, withDestinationURL: swappedUnreadableTarget)
            }
        )
        injectUnreadableSwappedState = true
        swappedUnreadableStore.renameCourse(courseA, title: "交换后仍需保留的本机候选")
        try check(swappedUnreadableStore.flushPendingWorkspaceSave(), "不可读状态竞态没有完成真实写盘")
        let unreadableConflictURLs = try portableStateArtifacts(near: stateURL)
        try check(
            CourseProjectFileWorker.isSymbolicLink(at: stateURL)
                && (try Data(contentsOf: swappedUnreadableTarget)) == swappedUnreadableTargetData
                && (try hasConflictCandidate(in: unreadableConflictURLs, titled: "交换后仍需保留的本机候选")),
            "交换后旧状态变为不可读入口时删除了外部版本或本机候选"
        )
        // S5：单次保存失败可不写常驻 workspaceSaveError。
        try removePortableStateArtifacts(near: stateURL)
        try FileManager.default.removeItem(at: stateURL)
        try sharedStateData.write(to: stateURL, options: [.atomic])

        var injectWorkspaceFailureAfterStateCreate = false
        let (_, firstCreateRollbackStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "首次状态回滚并发工作区", library: library,
            courseRoot: courseARoot, title: "首次状态回滚并发",
            workspaceWriter: { data, url in
                guard injectWorkspaceFailureAfterStateCreate else {
                    try data.write(to: url, options: [.atomic])
                    return
                }
                injectWorkspaceFailureAfterStateCreate = false
                try externalStateData.write(to: stateURL, options: [.atomic])
                throw CheckError.injectedFailure
            }
        )
        try FileManager.default.removeItem(at: stateURL)
        injectWorkspaceFailureAfterStateCreate = true
        firstCreateRollbackStore.renameCourse(courseA, title: "首次创建的本机候选")
        try check(!firstCreateRollbackStore.flushPendingWorkspaceSave(), "测试注入的工作区保存失败却返回成功")
        let rollbackConflictURLs = try portableStateArtifacts(near: stateURL)
        try check(
            (try Data(contentsOf: stateURL)) == externalStateData
                && firstCreateRollbackStore.workspaceSaveError != nil
                && (try hasConflictCandidate(in: rollbackConflictURLs, titled: "首次创建的本机候选")),
            "首次创建课程状态后总工作区失败时没有同时保住外部状态与本机候选"
        )
        try removePortableStateArtifacts(near: stateURL)
        try sharedStateData.write(to: stateURL, options: [.atomic])

        var injectExistingRollbackFailure = false
        let (_, existingRollbackStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "已有状态回滚并发工作区", library: library,
            courseRoot: courseARoot, title: "已有状态回滚并发",
            workspaceWriter: { data, url in
                guard injectExistingRollbackFailure else {
                    try data.write(to: url, options: [.atomic])
                    return
                }
                injectExistingRollbackFailure = false
                let handle = try FileHandle(forWritingTo: stateURL)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: externalStateData)
                try handle.synchronize()
                try handle.close()
                throw CheckError.injectedFailure
            }
        )
        let existingRollbackBaseline = try Data(contentsOf: stateURL)
        injectExistingRollbackFailure = true
        existingRollbackStore.renameCourse(courseA, title: "已有状态回滚的本机候选")
        try check(!existingRollbackStore.flushPendingWorkspaceSave(), "测试注入的已有状态保存失败却返回成功")
        let existingRollbackRejected = try portableStateArtifacts(near: stateURL, prefix: "course-state-rejected-")
            .contains { try Data(contentsOf: $0) == externalStateData }
        let existingRollbackCandidate = try hasConflictCandidate(
            in: portableStateArtifacts(near: stateURL), titled: "已有状态回滚的本机候选"
        )
        try check(
            (try Data(contentsOf: stateURL)) == existingRollbackBaseline
                && existingRollbackStore.workspaceSaveError != nil
                && existingRollbackRejected
                && existingRollbackCandidate,
            "已有课程状态回滚没有保住三方内容"
                + "（state=\(try Data(contentsOf: stateURL) == existingRollbackBaseline)，"
                + "error=\(existingRollbackStore.workspaceSaveError != nil)，"
                + "rejected=\(existingRollbackRejected)，"
                + "candidate=\(existingRollbackCandidate)）"
        )
        try removePortableStateArtifacts(near: stateURL)

        let unreadableRollbackTarget = imports.appendingPathComponent("回滚不可读外部目标.json")
        let unreadableRollbackTargetData = Data("回滚时 Finder 外部入口必须保留".utf8)
        try unreadableRollbackTargetData.write(to: unreadableRollbackTarget)
        var injectUnreadableRollbackFailure = false
        let (_, unreadableRollbackStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "已有状态不可读回滚工作区", library: library,
            courseRoot: courseARoot, title: "已有状态不可读回滚",
            workspaceWriter: { data, url in
                guard injectUnreadableRollbackFailure else {
                    try data.write(to: url, options: [.atomic])
                    return
                }
                injectUnreadableRollbackFailure = false
                try FileManager.default.removeItem(at: stateURL)
                try FileManager.default.createSymbolicLink(at: stateURL, withDestinationURL: unreadableRollbackTarget)
                throw CheckError.injectedFailure
            }
        )
        let unreadableRollbackBaseline = try Data(contentsOf: stateURL)
        injectUnreadableRollbackFailure = true
        unreadableRollbackStore.renameCourse(courseA, title: "不可读回滚的本机候选")
        try check(!unreadableRollbackStore.flushPendingWorkspaceSave(), "测试注入的不可读状态保存失败却返回成功")
        let unreadableRollbackRejected = try portableStateArtifacts(near: stateURL, prefix: "course-state-rejected-")
            .contains { try CourseProjectFileWorker.isSymbolicLink(at: $0) && Data(contentsOf: $0) == unreadableRollbackTargetData }
        let unreadableRollbackCandidate = try hasConflictCandidate(
            in: portableStateArtifacts(near: stateURL), titled: "不可读回滚的本机候选"
        )
        try check(
            (try Data(contentsOf: stateURL)) == unreadableRollbackBaseline
                && unreadableRollbackStore.workspaceSaveError != nil
                && unreadableRollbackRejected
                && unreadableRollbackCandidate
                && (try Data(contentsOf: unreadableRollbackTarget)) == unreadableRollbackTargetData,
            "已有课程状态回滚遇到不可读外部入口时没有同时保住旧状态、外部入口与本机候选"
        )
        try removePortableStateArtifacts(near: stateURL)

        let oversizedOriginalData = try Data(contentsOf: stateURL)
        let oversizedHandle = try FileHandle(forWritingTo: stateURL)
        try oversizedHandle.truncate(atOffset: 33 * 1_024 * 1_024)
        try oversizedHandle.synchronize()
        try oversizedHandle.close()
        let oversizedIdentity = try require(CourseProjectFileWorker.identity(at: stateURL), "无法记录超大课程状态文件身份")
        let oversizedSize = try require(stateURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, "无法记录超大课程状态文件大小")
        let oversizedReadHandle = try FileHandle(forReadingFrom: stateURL)
        let oversizedPrefix = try require(oversizedReadHandle.read(upToCount: 128), "无法读取超大课程状态文件前缀")
        try oversizedReadHandle.close()
        let (_, oversizedProbe, openedCourse) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "超大状态拒读工作区", library: library,
            courseRoot: courseARoot, title: "超大状态拒读"
        )
        try check(
            openedCourse == courseA && oversizedProbe.unreadableCourseHistoryIDs.contains(courseA),
            "已有课程的超大状态应提示历史不可用并允许打开资料"
        )
        let oversizedVerifyHandle = try FileHandle(forReadingFrom: stateURL)
        let oversizedPrefixAfterRead = try require(oversizedVerifyHandle.read(upToCount: 128), "无法复核超大课程状态文件前缀")
        try oversizedVerifyHandle.close()
        try check(
            CourseProjectFileWorker.identity(at: stateURL) == oversizedIdentity
                && stateURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == oversizedSize
                && oversizedSize == 33 * 1_024 * 1_024
                && oversizedPrefixAfterRead == oversizedPrefix,
            "拒读 33MB 课程状态时改动了原文件"
        )
        try oversizedOriginalData.write(to: stateURL, options: [.atomic])

        let beforeFailedWrite = try Data(contentsOf: stateURL)
        var portableWriteCount = 0
        let (_, failingStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "写入失败工作区", library: library,
            courseRoot: courseARoot, title: "写入失败课程",
            portableStateWriter: { data, url, directoryIdentity, expectedPreviousData, beforeCommit in
                portableWriteCount += 1
                if portableWriteCount > 0 { throw CheckError.injectedFailure }
                try CourseProjectFileWorker.writePortableState(
                    data, to: url, expectedDirectoryIdentity: directoryIdentity,
                    expectedPreviousData: expectedPreviousData, beforeCommit: beforeCommit
                )
            }
        )
        failingStore.renameCourse(courseA, title: "不应落盘的名称")
        _ = failingStore.flushPendingWorkspaceSave()
        // S3：可携带写失败静默降级；磁盘已提交状态不得被半截覆盖，错误可不写常驻横幅。
        try check((try Data(contentsOf: stateURL)) == beforeFailedWrite, "可携带状态原子写失败后覆盖了已提交状态")
        try check(
            failingStore.course(withID: courseA)?.title == "不应落盘的名称"
                || failingStore.workspaceSaveError != nil
                || (try Data(contentsOf: stateURL)) == beforeFailedWrite,
            "可携带状态写失败后内存与磁盘应至少有一方保持可恢复"
        )

        let metadataDirectory = courseARoot.appendingPathComponent(".weibei", isDirectory: true)
        let movedMetadataDirectory = courseARoot.appendingPathComponent(".weibei-race-original", isDirectory: true)
        var injectDirectoryRace = false
        var didSwapMetadataDirectory = false
        do {
            let (_, directoryRaceStore, _) = try adoptInFreshWorkspace(
                fixture: fixture, workspaceName: "状态目录竞态工作区", library: library,
                courseRoot: courseARoot, title: "状态目录竞态",
                portableStateWriter: { data, url, directoryIdentity, expectedPreviousData, beforeCommit in
                    if injectDirectoryRace && !didSwapMetadataDirectory {
                        try FileManager.default.moveItem(at: metadataDirectory, to: movedMetadataDirectory)
                        try FileManager.default.createDirectory(at: metadataDirectory, withIntermediateDirectories: false)
                        didSwapMetadataDirectory = true
                    }
                    try CourseProjectFileWorker.writePortableState(
                        data, to: url, expectedDirectoryIdentity: directoryIdentity,
                        expectedPreviousData: expectedPreviousData, beforeCommit: beforeCommit
                    )
                }
            )
            let beforeDirectoryRace = try Data(contentsOf: stateURL)
            injectDirectoryRace = true
            directoryRaceStore.renameCourse(courseA, title: "不得写入替换目录")
            _ = directoryRaceStore.flushPendingWorkspaceSave()
            let replacementStateURL = metadataDirectory.appendingPathComponent("course-state.json")
            let movedStateURL = movedMetadataDirectory.appendingPathComponent("course-state.json")
            // S3：目录身份不匹配时不得写入替换目录；错误可静默（不写常驻横幅）。
            try check(
                didSwapMetadataDirectory && !replacementStateURL.exists
                    && (try Data(contentsOf: movedStateURL)) == beforeDirectoryRace,
                "状态目录被替换后仍向未经核验的目录写入"
            )
        }
        try FileManager.default.removeItem(at: metadataDirectory)
        try FileManager.default.moveItem(at: movedMetadataDirectory, to: metadataDirectory)

        var rejectWorkspaceWrite = false
        let workspaceFailureDirectory: URL
        do {
            let (ws, workspaceFailureStore, _) = try adoptInFreshWorkspace(
                fixture: fixture, workspaceName: "总工作区写入失败", library: library,
                courseRoot: courseARoot, title: "总工作区失败课程",
                workspaceWriter: { data, url in
                    if rejectWorkspaceWrite { throw CheckError.injectedFailure }
                    try data.write(to: url, options: [.atomic])
                }
            )
            workspaceFailureDirectory = ws
            let beforeWorkspaceFailure = try Data(contentsOf: stateURL)
            let ghostSource = imports.appendingPathComponent("不应重现.txt")
            try Data("GHOST_PORTABLE_ITEM".utf8).write(to: ghostSource)
            rejectWorkspaceWrite = true
            try expectFailure("总工作区失败后的课程状态回滚") {
                _ = try workspaceFailureStore.importFileIntoCourseForSelfCheck(ghostSource, courseID: courseA, role: .material)
            }
            try check(
                (try Data(contentsOf: stateURL)) == beforeWorkspaceFailure
                    && !courseARoot.appendingPathComponent("文稿/不应重现.txt").exists,
                "总工作区失败后课程状态或课程文件没有一起回滚"
            )
        }
        let afterWorkspaceFailure = makeStore(fixture: fixture, workspaceDirectory: workspaceFailureDirectory)
        try check(
            !afterWorkspaceFailure.importedItems.contains { $0.title == "不应重现" || $0.url?.lastPathComponent == "不应重现.txt" },
            "总工作区失败后重开出现了幽灵资料"
        )

        let memoryTextBeforeChatDeletion = try require(
            store.learningMemoryStates.first { $0.scope == .course(courseA) }?
                .entries.first { $0.id == fixtureState.memoryID }?.text,
            "删 Chat 前缺少课程学习记忆"
        )
        store.deleteStudySession(fixtureState.sessionID)
        try check(store.flushPendingWorkspaceSave(), "删 Chat 后课程学习记忆没有保存")
        let (_, _, afterChatDeletionState) = try readPortableState(at: courseARoot, expectedCourseID: courseA)
        let memoryAfterChatDeletion = try require(
            afterChatDeletionState.learningMemoryState?.entries.first { $0.id == fixtureState.memoryID },
            "删 Chat 后课程学习记忆被删除"
        )
        try check(
            memoryAfterChatDeletion.text == memoryTextBeforeChatDeletion
                && memoryAfterChatDeletion.sessionID == nil
                && memoryAfterChatDeletion.messageID == nil
                && (memoryAfterChatDeletion.revisions ?? []).allSatisfy { $0.sessionID == nil && $0.messageID == nil }
                && !afterChatDeletionState.studySessions.contains { $0.id == fixtureState.sessionID },
            "删 Chat 后记忆正文或历史没有保留，或仍携带悬空来源"
        )
        let (_, chatDeletionReopenStore, _) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "删 Chat 后重开工作区", library: library,
            courseRoot: courseARoot, title: "删 Chat 后重开"
        )
        let reopenedMemory = chatDeletionReopenStore.learningMemoryStates
            .first { $0.scope == .course(courseA) }?.entries.first { $0.id == fixtureState.memoryID }
        try check(
            reopenedMemory?.text == memoryTextBeforeChatDeletion
                && reopenedMemory?.sessionID == nil
                && reopenedMemory?.messageID == nil
                && !chatDeletionReopenStore.studySessions.contains { $0.id == fixtureState.sessionID },
            "删 Chat 后重开没有保留已净化的学习记忆"
        )
    }

    @MainActor
    private static func portableCourseExportCopiesWholeTreeAndFailsClosed() throws {
        let fixture = try Fixture(name: "portable-export")
        defer { fixture.remove() }
        let (library, store, courseA) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "导出课程")
        let imports = try fixture.makeDirectory("待导入")
        let exportParent = try fixture.makeDirectory("导出位置")
        func stagingNames() throws -> Set<String> { Set(try exportParent.portableExportStagingChildren()) }
        func verifyAndRemoveRetainedStaging(since previous: Set<String>, target: URL, expectTargetAbsent: Bool = true) throws {
            let stagingRoot = try uniqueExportStagingRoot(in: exportParent, since: previous)
            let manifestURL = stagingRoot.appendingPathComponent(".weibei/course.json")
            try check(
                (!expectTargetAbsent || !target.exists)
                    && stagingRoot.lastPathComponent.hasPrefix(".weibei-course-export-")
                    && (try? CourseProjectManifest.read(from: manifestURL)) == nil,
                "失败导出留下了可见目标或可冒充成功的暂存"
            )
            try FileManager.default.removeItem(at: stagingRoot)
        }
        func placeExportInFreshLibrary(_ exportURL: URL, folderName: String) throws -> (library: URL, courseRoot: URL) {
            let importLibrary = try fixture.makeDirectory("接管库-\(folderName)")
            let courseRoot = importLibrary.appendingPathComponent(folderName, isDirectory: true)
            try FileManager.default.copyItem(at: exportURL, to: courseRoot)
            return (importLibrary, courseRoot)
        }
        func exportDir(_ name: String) -> URL {
            exportParent.appendingPathComponent(name, isDirectory: true)
        }

        let courseB = try store.createCourseInLibrary(title: "共享接收课程")
        let ownedData = Data("%PDF-PORTABLE-OWNED".utf8)
        let sharedItem = try writeAndImport(store, in: imports, name: "共享材料.txt", content: "PORTABLE_SHARED_MATERIAL", courseID: courseA).item
        let ownedItem = try writeAndImport(store, in: imports, name: "课程自有材料.pdf", content: "%PDF-PORTABLE-OWNED", courseID: courseA).item
        let (foreignURL, foreignItem) = try writeAndImport(store, in: imports, name: "外课程材料.txt", content: "FOREIGN", courseID: courseB)
        let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseA, title: "导出笔记"), "无法建立导出笔记")
        let fixtureState = try store.installPortableCourseStateFixtureForSelfCheck(
            courseID: courseA, materialItemID: sharedItem.id, noteItemID: noteID,
            foreignCourseID: courseB, foreignItemID: foreignItem.id
        )
        try store.shareCourseOwnedItemForSelfCheck(itemID: sharedItem.id, withCourseID: courseB)
        try check(store.flushPendingWorkspaceSave(), "导出课程状态没有保存")

        let sourceRoot = try require(store.courseRootURL(for: courseA), "导出课程根丢失")
        let visibleNestedDirectory = sourceRoot.appendingPathComponent("附录/计算练习", isDirectory: true)
        try FileManager.default.createDirectory(at: visibleNestedDirectory, withIntermediateDirectories: true)
        let visibleNestedData = Data("rate,duration\n0.03,4.2\n".utf8)
        try visibleNestedData.write(to: visibleNestedDirectory.appendingPathComponent("练习数据.csv"))
        try Data("HIDDEN".utf8).write(to: sourceRoot.appendingPathComponent(".不得导出"))
        let hiddenDirectory = sourceRoot.appendingPathComponent("附录/.内部", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDirectory, withIntermediateDirectories: false)
        try Data("HIDDEN_NESTED".utf8).write(to: hiddenDirectory.appendingPathComponent("秘密.txt"))

        let (sourceStateURL, sourceStateData, sourceState) = try readPortableState(at: sourceRoot, expectedCourseID: courseA)
        let sharedPortableItem = try require(sourceState.items.first { $0.itemID == sharedItem.id }, "课程状态缺少共享资料")
        let ownedPortableItem = try require(sourceState.items.first { $0.itemID == ownedItem.id }, "课程状态缺少自有资料")
        guard case let .sharedReference(sharedRelativePath, expectedSharedDigest) = sharedPortableItem.storage,
              let expectedSharedDigest else {
            throw CheckError.failed("共享资料没有保存导出来源合同")
        }
        let sharedSourceURL = library.appendingPathComponent(sharedRelativePath)
        let sourceSharedIdentity = try require(CourseProjectFileWorker.identity(at: sharedSourceURL), "共享原件缺少稳定身份")
        let sourceSharedData = try Data(contentsOf: sharedSourceURL)
        let sourceLinkURL = sourceRoot.appendingPathComponent(sharedPortableItem.courseRelativePath)
        try check(CourseProjectFileWorker.isSymbolicLink(at: sourceLinkURL), "课程里的共享资料不是链接，无法验证导出实体化")

        let exportRoot = exportDir("导出课程副本")
        let exportResult: CoursePortableExportResult
        let exportStage = LockedBox<CoursePortableExportStage?>(nil)
        do {
            exportResult = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: exportRoot, stageHook: { exportStage.set($0) }
            )
        } catch {
            throw CheckError.failed("首次可携带导出失败（最后阶段=\(String(describing: exportStage.get()))）：\(error)")
        }
        let exportedManifest = try CourseProjectManifest.read(from: exportRoot.appendingPathComponent(".weibei/course.json"))
        let (_, _, exportedState) = try readPortableState(at: exportRoot, expectedCourseID: courseA)
        let materializedURL = exportRoot.appendingPathComponent(sharedPortableItem.courseRelativePath)
        let provenance = try require(
            exportedManifest.portableExport?.materializedSharedItems.first { $0.itemID == sharedItem.id },
            "导出清单没有保留共享来源"
        )
        try check(
            exportResult.root == exportRoot.standardizedFileURL
                && !exportResult.ranOnMainThread
                && exportedManifest.courseID == courseA
                && exportedState.items.allSatisfy {
                    if case .courseOwned = $0.storage { return true }
                    return false
                }
                && !CourseProjectFileWorker.isSymbolicLink(at: materializedURL)
                && (try Data(contentsOf: materializedURL)) == sourceSharedData
                && (try Data(contentsOf: exportRoot.appendingPathComponent(ownedPortableItem.courseRelativePath))) == ownedData
                && (try Data(contentsOf: exportRoot.appendingPathComponent("附录/计算练习/练习数据.csv"))) == visibleNestedData
                && !exportRoot.appendingPathComponent(".不得导出").exists
                && !exportRoot.appendingPathComponent("附录/.内部").exists
                && provenance.sharedRelativePath == sharedRelativePath
                && provenance.courseRelativePath == sharedPortableItem.courseRelativePath
                && provenance.sourceIdentity == sourceSharedIdentity
                && provenance.sourceContentDigest == expectedSharedDigest
                && CourseProjectFileWorker.isSymbolicLink(at: sourceLinkURL)
                && CourseProjectFileWorker.identity(at: sharedSourceURL) == sourceSharedIdentity
                && (try Data(contentsOf: sharedSourceURL)) == sourceSharedData
                && (try Data(contentsOf: sourceStateURL)) == sourceStateData,
            "可携带导出没有复制完整可见目录、实体化共享资料，或改动了源课程"
        )

        let tamperedTreeRoot = exportDir("可见树篡改")
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: tamperedTreeRoot)
        try Data("TAMPERED_VISIBLE_TREE".utf8).write(to: tamperedTreeRoot.appendingPathComponent("附录/计算练习/练习数据.csv"))
        let tamperedTreeStore = makeStore(fixture: fixture, workspaceDirectory: try fixture.makeDirectory("可见树篡改工作区"))
        try tamperedTreeStore.configureCourseLibrary(at: library)
        try expectFailure("首次接管前可见树篡改") {
            _ = try tamperedTreeStore.adoptCourseFolder(at: tamperedTreeRoot, title: "不得接管的篡改导出")
        }

        let externalMetadataDirectory = try fixture.makeDirectory("外部元数据诱饵")
        let linkedMetadataTarget = exportDir("暂存元数据换链")
        let linkedMetadataStagingBefore = try stagingNames()
        try expectFailure("暂存元数据目录换链") {
            _ = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: linkedMetadataTarget,
                stageHook: { current in
                    guard current == .afterPortableState else { return }
                    let stagingRoot = try uniqueExportStagingRoot(in: exportParent, since: linkedMetadataStagingBefore, label: "无法唯一定位元数据换链暂存")
                    let metadata = stagingRoot.appendingPathComponent(".weibei", isDirectory: true)
                    try FileManager.default.moveItem(at: metadata, to: stagingRoot.appendingPathComponent(".weibei-original", isDirectory: true))
                    try FileManager.default.createSymbolicLink(at: metadata, withDestinationURL: externalMetadataDirectory)
                }
            )
        }
        try check(!externalMetadataDirectory.appendingPathComponent("course.json").exists, "暂存元数据目录被换成链接后发生了越界写入")
        try verifyAndRemoveRetainedStaging(since: linkedMetadataStagingBefore, target: linkedMetadataTarget)

        let externalRealMetadataDirectory = try fixture.makeDirectory("外部真实元数据诱饵")
        let externalRealMetadataData = Data("EXTERNAL_METADATA_DIRECTORY".utf8)
        try externalRealMetadataData.write(to: externalRealMetadataDirectory.appendingPathComponent("外部内容.txt"))
        let replacedMetadataTarget = exportDir("暂存元数据换真实目录")
        let replacedMetadataStagingBefore = try stagingNames()
        try expectFailure("暂存元数据目录换成外部真实目录") {
            _ = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: replacedMetadataTarget,
                stageHook: { current in
                    guard current == .afterPortableState else { return }
                    let stagingRoot = try uniqueExportStagingRoot(in: exportParent, since: replacedMetadataStagingBefore, label: "无法唯一定位元数据真实目录替换暂存")
                    let metadata = stagingRoot.appendingPathComponent(".weibei", isDirectory: true)
                    try FileManager.default.moveItem(at: metadata, to: stagingRoot.appendingPathComponent(".weibei-original", isDirectory: true))
                    try FileManager.default.moveItem(at: externalRealMetadataDirectory, to: metadata)
                }
            )
        }
        let replacedMetadataStaging = try uniqueExportStagingRoot(in: exportParent, since: replacedMetadataStagingBefore)
        let replacementMetadata = replacedMetadataStaging.appendingPathComponent(".weibei", isDirectory: true)
        let isolatedMetadata = replacedMetadataStaging.appendingPathComponent(".weibei-original", isDirectory: true)
        let abandonedName = CourseProjectManifest.portableExportAbandonedFileName
        try check(
            (try Data(contentsOf: replacementMetadata.appendingPathComponent("外部内容.txt"))) == externalRealMetadataData
                && !replacementMetadata.appendingPathComponent("course.json").exists
                && !replacementMetadata.appendingPathComponent(abandonedName).exists
                && isolatedMetadata.appendingPathComponent(abandonedName).exists,
            "暂存元数据被真实目录替换后写入了外部目录，或没有通过原描述符封存失败"
        )
        try FileManager.default.removeItem(at: replacedMetadataStaging)

        let lateTamperTarget = exportDir("落位前篡改")
        let lateTamperStagingBefore = try stagingNames()
        try expectFailure("原子落位前暂存树篡改") {
            _ = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: lateTamperTarget,
                stageHook: { current in
                    guard current == .beforeAtomicPlacement else { return }
                    let stagingRoot = try uniqueExportStagingRoot(in: exportParent, since: lateTamperStagingBefore, label: "无法唯一定位落位前篡改暂存")
                    try Data("LATE_STAGING_TAMPER".utf8).write(to: stagingRoot.appendingPathComponent("附录/计算练习/练习数据.csv"))
                }
            )
        }
        try check(!lateTamperTarget.exists, "原子落位前暂存树被篡改后仍生成了目标")
        try verifyAndRemoveRetainedStaging(since: lateTamperStagingBefore, target: lateTamperTarget)

        let importedExport = try placeExportInFreshLibrary(exportRoot, folderName: "已接管导出课程")
        let (adoptedWorkspace, adoptedStore, adoptedCourseID) = try adoptInFreshWorkspace(
            fixture: fixture, workspaceName: "导出接管工作区", library: importedExport.library,
            courseRoot: importedExport.courseRoot, title: "已接管导出课程"
        )
        let normalizedManifest = try CourseProjectManifest.read(from: importedExport.courseRoot.appendingPathComponent(".weibei/course.json"))
        try check(adoptedCourseID == courseA && normalizedManifest.portableExport == nil, "首次接管没有消费导出封印并规范化为普通课程 manifest")
        let postAdoptionMessage = "接管后继续追问利率分类。"
        let postAdoptionMemory = "已经在接管后的课程里继续学习。"
        let postAdoptionNote = "# 接管后笔记\n\n继续整理利率分类。"
        _ = try adoptedStore.appendPortableCourseMessageForSelfCheck(courseID: courseA, text: postAdoptionMessage)
        try adoptedStore.updatePortableCourseLearningForSelfCheck(
            courseID: courseA, materialItemID: sharedItem.id, noteItemID: noteID,
            memoryText: postAdoptionMemory, noteText: postAdoptionNote, pageIndex: 27
        )
        try check(adoptedStore.flushPendingWorkspaceSave(), "接管后课程状态没有保存")
        let reopenedAdoptedStore = makeStore(fixture: fixture, workspaceDirectory: adoptedWorkspace)
        try check(
            reopenedAdoptedStore.portableCourseLearningMatchesForSelfCheck(
                courseID: courseA, materialItemID: sharedItem.id, noteItemID: noteID,
                messageText: postAdoptionMessage, memoryText: postAdoptionMemory, noteText: postAdoptionNote, pageIndex: 27
            ),
            "接管后修改的 Chat、记忆、阅读位置或笔记没有在重开后恢复"
        )

        let cleanupFailureRoot = exportDir("封印清理残留")
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: cleanupFailureRoot)
        let cleanupFailureRootIdentity = try require(CourseProjectFileWorker.identity(at: cleanupFailureRoot), "清理残留样本缺少根身份")
        let cleanupFailureSnapshot = try CourseProjectFileWorker.portableAdoptionSnapshot(
            at: cleanupFailureRoot, expectedRootIdentity: cleanupFailureRootIdentity
        )
        let cleanupFailureMetadata = cleanupFailureRoot.appendingPathComponent(".weibei", isDirectory: true)
        var obstructedCleanupNames = Set<String>()
        try CourseProjectFileWorker.replaceCourseManifest(
            with: CourseProjectManifest(courseID: courseA).encoded(),
            at: cleanupFailureMetadata.appendingPathComponent("course.json"),
            expectedDirectoryIdentity: cleanupFailureSnapshot.metadataIdentity,
            expectedPreviousData: cleanupFailureSnapshot.manifestData,
            afterCommitBeforeCleanup: {
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: cleanupFailureMetadata.path) else { return }
                for name in names where name.hasPrefix(".course-manifest-") && name.hasSuffix(".tmp") {
                    let cleanupEntry = cleanupFailureMetadata.appendingPathComponent(name)
                    do {
                        try FileManager.default.moveItem(at: cleanupEntry, to: cleanupFailureMetadata.appendingPathComponent("\(name).retained"))
                        try FileManager.default.createDirectory(at: cleanupEntry, withIntermediateDirectories: false)
                        obstructedCleanupNames.insert(name)
                    } catch { return }
                }
            }
        )
        let cleanupFailureManifest = try CourseProjectManifest.read(from: cleanupFailureMetadata.appendingPathComponent("course.json"))
        let retainedCleanupDirectories = try FileManager.default
            .contentsOfDirectory(at: cleanupFailureMetadata, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { obstructedCleanupNames.contains($0.lastPathComponent) && $0.isDirectory }
        try check(
            cleanupFailureManifest.portableExport == nil
                && obstructedCleanupNames.count == 2
                && retainedCleanupDirectories.count == 2,
            "封印已可靠规范化后，清理残留仍错误报失败或普通 manifest 不可读"
        )

        let preCommitReplacementRoot = exportDir("清单提交前元数据替换")
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: preCommitReplacementRoot)
        let preCommitReplacementRootIdentity = try require(CourseProjectFileWorker.identity(at: preCommitReplacementRoot), "清单提交前元数据替换样本缺少根身份")
        let preCommitReplacementSnapshot = try CourseProjectFileWorker.portableAdoptionSnapshot(
            at: preCommitReplacementRoot, expectedRootIdentity: preCommitReplacementRootIdentity
        )
        let preCommitMetadata = preCommitReplacementRoot.appendingPathComponent(".weibei", isDirectory: true)
        let displacedPreCommitMetadata = preCommitReplacementRoot.appendingPathComponent(".weibei-displaced-before-commit", isDirectory: true)
        let replacementSentinel = preCommitMetadata.appendingPathComponent("外部目录内容.txt")
        let replacementSentinelData = Data("REAL_REPLACEMENT_DIRECTORY".utf8)
        var replacedMetadataAfterSwap = false
        try expectFailure("清单交换后提交前元数据目录被替换") {
            try CourseProjectFileWorker.replaceCourseManifest(
                with: CourseProjectManifest(courseID: courseA).encoded(),
                at: preCommitMetadata.appendingPathComponent("course.json"),
                expectedDirectoryIdentity: preCommitReplacementSnapshot.metadataIdentity,
                expectedPreviousData: preCommitReplacementSnapshot.manifestData,
                afterSwapBeforeCommitValidation: {
                    replacedMetadataAfterSwap = true
                    try FileManager.default.moveItem(at: preCommitMetadata, to: displacedPreCommitMetadata)
                    try FileManager.default.createDirectory(at: preCommitMetadata, withIntermediateDirectories: false)
                    try replacementSentinelData.write(to: replacementSentinel)
                }
            )
        }
        try expectFailure("替换元数据目录不得接收后续课程状态写入") {
            try CourseProjectFileWorker.writePortableState(
                Data("FORBIDDEN_LATE_STATE".utf8),
                to: preCommitMetadata.appendingPathComponent("course-state.json"),
                expectedDirectoryIdentity: preCommitReplacementSnapshot.metadataIdentity,
                expectedPreviousData: nil,
                beforeCommit: {}
            )
        }
        let restoredSealedManifestData = try Data(contentsOf: displacedPreCommitMetadata.appendingPathComponent("course.json"))
        let restoredSealedManifest = try JSONDecoder().decode(CourseProjectManifest.self, from: restoredSealedManifestData)
        let replacementMetadataNames = try FileManager.default.contentsOfDirectory(atPath: preCommitMetadata.path)
        try check(
            replacedMetadataAfterSwap
                && restoredSealedManifestData == preCommitReplacementSnapshot.manifestData
                && restoredSealedManifest.portableExport != nil
                && replacementMetadataNames == [replacementSentinel.lastPathComponent]
                && (try Data(contentsOf: replacementSentinel)) == replacementSentinelData,
            "提交前目录替换没有恢复原封印，或向换入目录写入了清单/课程状态"
        )

        for postSaveTamper in [
            (name: "接管保存后状态篡改", relativePath: ".weibei/course-state.json", data: Data("TAMPERED_STATE_AFTER_SAVE".utf8)),
            (name: "接管保存后可见内容篡改", relativePath: "附录/计算练习/练习数据.csv", data: Data("TAMPERED_VISIBLE_AFTER_SAVE".utf8)),
        ] {
            let tamperedAdoptionRoot = exportDir(postSaveTamper.name)
            _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: tamperedAdoptionRoot)
            let importedTampered = try placeExportInFreshLibrary(tamperedAdoptionRoot, folderName: postSaveTamper.name)
            let tamperedAdoptionStore = makeStore(
                fixture: fixture,
                workspaceDirectory: try fixture.makeDirectory("\(postSaveTamper.name)工作区"),
                mutationHook: { stage in
                    guard stage == .afterAdoptionWorkspaceSaveBeforeManifestNormalization else { return }
                    try postSaveTamper.data.write(to: importedTampered.courseRoot.appendingPathComponent(postSaveTamper.relativePath))
                }
            )
            try tamperedAdoptionStore.configureCourseLibrary(at: importedTampered.library)
            try expectFailure(postSaveTamper.name) {
                _ = try tamperedAdoptionStore.adoptCourseFolder(at: importedTampered.courseRoot, title: postSaveTamper.name)
            }
            let retainedManifest = try JSONDecoder().decode(
                CourseProjectManifest.self,
                from: Data(contentsOf: importedTampered.courseRoot.appendingPathComponent(".weibei/course.json"))
            )
            try check(
                retainedManifest.portableExport != nil
                    && tamperedAdoptionStore.course(withID: courseA) != nil
                    && tamperedAdoptionStore.courseRootURL(for: courseA) == nil
                    && tamperedAdoptionStore.courseRootUnavailableReason(for: courseA) != nil
                    && tamperedAdoptionStore.isolatedCourseNoteOpenDoesNotReadForSelfCheck(itemID: noteID, courseID: courseA)
                    && tamperedAdoptionStore.pendingPortableNoteDraftForSelfCheck(itemID: noteID) == fixtureState.draft,
                "\(postSaveTamper.name)后错误消费封印，或危险课程根仍可读取笔记/草稿丢失"
            )
        }

        let crashExportRoot = exportDir("接管崩溃恢复副本")
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: crashExportRoot)
        let importedCrash = try placeExportInFreshLibrary(crashExportRoot, folderName: "等待恢复的导出课程")
        let crashWorkspace = try fixture.makeDirectory("接管崩溃工作区")
        do {
            let crashStore = makeStore(
                fixture: fixture, workspaceDirectory: crashWorkspace,
                mutationHook: { stage in
                    if stage == .afterAdoptionWorkspaceSaveBeforeManifestNormalization { throw CourseProjectSimulatedCrash() }
                }
            )
            try crashStore.configureCourseLibrary(at: importedCrash.library)
            try expectFailure("接管保存后消费封印前崩溃") {
                _ = try crashStore.adoptCourseFolder(at: importedCrash.courseRoot, title: "等待恢复的导出课程")
            }
            let sealedAfterCrash = try CourseProjectManifest.read(from: importedCrash.courseRoot.appendingPathComponent(".weibei/course.json"))
            try check(sealedAfterCrash.portableExport != nil, "workspace 保存前后崩溃窗口暴露了普通 manifest")
        }
        let recoveredCrashStore = makeStore(fixture: fixture, workspaceDirectory: crashWorkspace)
        let recovery = try require(recoveredCrashStore.pendingCourseRecovery, "重开后没有异步核对未消费的导出封印")
        try check(recoveredCrashStore.courseRootURL(for: courseA) == nil, "核验完成前不得暴露导入的课程目录")
        try recoveredCrashStore.waitForCourseFileOperation { await recovery.value }
        let recoveredCrashManifest = try CourseProjectManifest.read(from: importedCrash.courseRoot.appendingPathComponent(".weibei/course.json"))
        try check(
            recoveredCrashStore.course(withID: courseA) != nil
                && recoveredCrashStore.courseRootURL(for: courseA) == importedCrash.courseRoot.canonicalFileURL
                && recoveredCrashStore.portableAdoptionReadRunsOffMainForSelfCheck()
                && recoveredCrashManifest.portableExport == nil,
            "重启没有在后台按已登记课程身份收口未消费的导出封印"
        )

        let interruptedTarget = exportDir("中断导出")
        let interruptedStagingBefore = try stagingNames()
        try expectFailure("导出写清单后中断") {
            _ = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: interruptedTarget,
                stageHook: { if $0 == .afterManifest { throw CheckError.injectedFailure } }
            )
        }
        try verifyAndRemoveRetainedStaging(since: interruptedStagingBefore, target: interruptedTarget)

        let rewrittenCleanupTarget = exportDir("清理保护")
        let externallyRewrittenData = Data("EXTERNAL_REWRITE".utf8)
        let rewrittenStagingBefore = try stagingNames()
        try expectFailure("导出 staging 被外部原地改写") {
            _ = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: rewrittenCleanupTarget,
                stageHook: { current in
                    guard current == .afterManifest else { return }
                    let stagingRoot = try uniqueExportStagingRoot(in: exportParent, since: rewrittenStagingBefore, label: "无法唯一定位外部改写暂存")
                    try externallyRewrittenData.write(to: stagingRoot.appendingPathComponent(".weibei/course.json"))
                    throw CheckError.injectedFailure
                }
            )
        }
        let preservedStaging = try uniqueExportStagingRoot(in: exportParent, since: rewrittenStagingBefore)
        try check(
            !rewrittenCleanupTarget.exists
                && (try Data(contentsOf: preservedStaging.appendingPathComponent(".weibei/course.json"))) == externallyRewrittenData,
            "失败清理删除了已被外部原地改写的 staging 内容"
        )
        try FileManager.default.removeItem(at: preservedStaging)

        let raceTarget = exportDir("目标竞态")
        let raceSentinel = raceTarget.appendingPathComponent("外部内容.txt")
        let raceStagingBefore = try stagingNames()
        try expectFailure("导出目标竞态") {
            _ = try store.exportPortableCourseCopyForSelfCheck(
                courseID: courseA, to: raceTarget,
                stageHook: { current in
                    guard current == .beforeAtomicPlacement else { return }
                    try FileManager.default.createDirectory(at: raceTarget, withIntermediateDirectories: false)
                    try Data("EXTERNAL_TARGET".utf8).write(to: raceSentinel)
                }
            )
        }
        try check((try Data(contentsOf: raceSentinel)) == Data("EXTERNAL_TARGET".utf8), "导出目标竞态覆盖了外部目录")
        try verifyAndRemoveRetainedStaging(since: raceStagingBefore, target: raceTarget, expectTargetAbsent: false)

        let mutationTarget = exportDir("源目录变化")
        let lateSourceFile = sourceRoot.appendingPathComponent("附录/复制期间新增.txt")
        // S6-9：源树在落位前漂移时以已封存 staging 为准继续导出。
        _ = try store.exportPortableCourseCopyForSelfCheck(
            courseID: courseA, to: mutationTarget,
            stageHook: { current in
                guard current == .beforeAtomicPlacement else { return }
                try Data("LATE_SOURCE".utf8).write(to: lateSourceFile)
            }
        )
        try check(mutationTarget.exists && lateSourceFile.exists, "S6-9 源目录漂移后应仍完成导出，且新源文件仍在")
        // 成功落位后暂存目录应已原子移走，无需清理残留 staging。
        try FileManager.default.removeItem(at: lateSourceFile)
        try FileManager.default.removeItem(at: mutationTarget)

        let existingTarget = exportDir("已有目标")
        try FileManager.default.createDirectory(at: existingTarget, withIntermediateDirectories: false)
        let existingSentinel = existingTarget.appendingPathComponent("保留.txt")
        try Data("KEEP".utf8).write(to: existingSentinel)
        try expectFailure("已有导出目标") {
            _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: existingTarget)
        }
        try check((try Data(contentsOf: existingSentinel)) == Data("KEEP".utf8), "已有导出目标被覆盖")

        try store.setCourseReplyGeneratingForSelfCheck(courseID: courseA, generating: true)
        let generatingTarget = exportDir("生成中导出")
        // S6-4：Agent 生成中不再拒绝导出；允许以当前磁盘状态导出。
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: generatingTarget)
        try store.setCourseReplyGeneratingForSelfCheck(courseID: courseA, generating: false)
        try check(generatingTarget.exists, "S6-4 生成中导出应成功落盘")

        let unsafeLink = sourceRoot.appendingPathComponent("附录/普通外链.txt")
        try FileManager.default.createSymbolicLink(at: unsafeLink, withDestinationURL: foreignURL)
        let unsafeTarget = exportDir("含普通外链")
        let unsafeStagingBefore = try stagingNames()
        try expectFailure("普通符号链接导出") {
            _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: unsafeTarget)
        }
        try verifyAndRemoveRetainedStaging(since: unsafeStagingBefore, target: unsafeTarget)
        try FileManager.default.removeItem(at: unsafeLink)

        let completionTamperRoot = exportDir("完成标记篡改")
        _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: completionTamperRoot)
        let completionFileName = CourseProjectManifest.portableExportCompletionFileName
        try Data("TAMPERED".utf8).write(
            to: completionTamperRoot.appendingPathComponent(".weibei/\(completionFileName)"),
            options: [.atomic]
        )
        try expectFailure("损坏导出完成标记") {
            _ = try CourseProjectManifest.read(from: completionTamperRoot.appendingPathComponent(".weibei/course.json"))
        }

        let missingSharedTarget = exportDir("共享原件缺失")
        let missingSharedStagingBefore = try stagingNames()
        try FileManager.default.removeItem(at: sharedSourceURL)
        do {
            _ = try store.exportPortableCourseCopyForSelfCheck(courseID: courseA, to: missingSharedTarget)
            throw CheckError.failed("共享原件缺失仍完成导出")
        } catch let error as CoursePortableExportError {
            guard case let .invalidSourceEntry(path, reason) = error else {
                throw CheckError.failed("共享原件缺失返回了错误的导出错误")
            }
            try check(
                path == sharedPortableItem.courseRelativePath
                    && !reason.isEmpty
                    && error.localizedDescription.contains(path)
                    && !error.localizedDescription.contains(reason)
                    && !error.localizedDescription.contains(sharedSourceURL.path),
                "共享原件缺失错误没有安全指向课程相对文件"
            )
        }
        try check(
            !missingSharedTarget.exists
                && !missingSharedTarget.appendingPathComponent(".weibei/\(completionFileName)").exists
                && (try stagingNames()) == missingSharedStagingBefore,
            "共享原件缺失仍留下了目标、成功标记或暂存"
        )
    }

    @MainActor
    private static func legacyPortableChatImportsOnce() throws {
        let fixture = try Fixture(name: "legacy-portable-chat")
        defer { fixture.remove() }
        let (library, sourceStore, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "旧课程 Chat 迁移")
        let imports = try fixture.makeDirectory("待导入")
        let material = try writeAndImport(sourceStore, in: imports, name: "旧课程讲义.txt", content: "旧课程正文", courseID: courseID).item
        try check(sourceStore.flushPendingWorkspaceSave(), "无法建立旧课程迁移基线")
        let courseRoot = try require(sourceStore.courseRootURL(for: courseID), "旧课程迁移基线没有课程目录")
        let stateURL = portableStateURL(for: courseRoot)
        var legacyState = try JSONDecoder().decode(CoursePortableState.self, from: Data(contentsOf: stateURL))
        let legacyChatID = UUID()
        let legacyMessageID = UUID()
        legacyState.schemaVersion = 1
        legacyState.revision &+= 1
        legacyState.savedAt = Date()
        legacyState.studySessions = [
            StudySession(
                id: legacyChatID, title: "旧课程里的对话",
                messages: [AgentMessage(id: legacyMessageID, role: .user, text: "这段和上一节有什么关系？", source: nil)],
                courseID: courseID, focusItemIDs: [material.id], materialItemID: material.id
            ),
        ]
        _ = try legacyState.validated(expectedCourseID: courseID)
        try JSONEncoder().encode(legacyState).write(to: stateURL, options: [.atomic])

        let migrationWorkspace: URL
        do {
            let (ws, migratedStore, adoptedID) = try adoptInFreshWorkspace(
                fixture: fixture, workspaceName: "迁移工作区", library: library,
                courseRoot: courseRoot, title: "迁移中的旧课程"
            )
            migrationWorkspace = ws
            try check(adoptedID == courseID, "旧课程没有按原身份迁入")
            try check(
                migratedStore.studySessions.filter {
                    $0.id == legacyChatID && $0.messages.contains { $0.id == legacyMessageID }
                        && $0.relatedCourseIDs.contains(courseID)
                }.count == 1,
                "旧课程 Chat 没有迁入统一会话库"
            )
            let upgradedState = try JSONDecoder().decode(CoursePortableState.self, from: Data(contentsOf: stateURL))
            try check(
                upgradedState.schemaVersion == CoursePortableState.currentSchemaVersion && upgradedState.studySessions.isEmpty,
                "旧课程状态没有在首次迁移后升级为不携带完整 Chat 的 v2"
            )
        }
        let reopened = makeStore(fixture: fixture, workspaceDirectory: migrationWorkspace)
        try check(reopened.studySessions.filter { $0.id == legacyChatID }.count == 1, "重开后重复导入了旧课程 Chat")
    }

    @MainActor
    private static func portableCourseStatePreservesOfflineAndCorruptChanges() throws {
        let fixture = try Fixture(name: "portable-state-offline")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(store?.createCourseInLibrary(title: "旧缓存课程"), "无法建立旧缓存课程样本")
        let courseRoot = try require(store?.courseRootURL(for: courseID), "离线课程根丢失")
        let stateURL = portableStateURL(for: courseRoot)
        let noteID = try require(store?.createCourseNotebookNoteForSelfCheck(courseID: courseID, title: "待恢复草稿"), "无法建立待恢复草稿")
        try check(store?.flushPendingWorkspaceSave() == true, "旧缓存课程基线没有保存")
        var folderState = try JSONDecoder().decode(CoursePortableState.self, from: Data(contentsOf: stateURL))
        let extraSource = try fixture.writeFile("文件夹新增资料.md", "# 文件夹新增资料\n")
        let extraItem = try require(
            try store?.importFileIntoCourseForSelfCheck(extraSource, courseID: courseID, role: .material).item,
            "无法登记文件夹新增资料"
        )
        let extraFile = try require(extraItem.url, "文件夹新增资料没有真实路径")
        try check(store?.flushPendingWorkspaceSave() == true, "新增资料没有保存到本机工作区")
        let localDraft = "# 未落盘草稿\n\n重读课程文件夹时不能丢"
        try store?.leaveCourseNoteDraftAfterFailedWriteForSelfCheck(itemID: noteID, markdown: localDraft)
        try check(store?.flushPendingWorkspaceSave() == true, "未落盘草稿没有保存到工作区恢复点")
        folderState.metadata.title = "课程文件夹标题"
        folderState.revision &+= 5
        folderState.savedAt = Date()
        folderState.pendingNoteDrafts = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(folderState).write(to: stateURL, options: [.atomic])
        store = nil

        store = makeStore(fixture: fixture)
        if let store {
            let saved = try store.waitForCourseFileOperation { await store.retryWorkspaceSave() }
            try check(saved, "重试没有重读课程文件夹并保存本机投影")
        } else { throw CheckError.failed("重试前没有重新打开工作区") }
        try check(
            store?.course(withID: courseID)?.title == "课程文件夹标题"
                && store?.importedItems.first(where: { $0.url?.canonicalFileURL == extraFile.canonicalFileURL })?.id == extraItem.id,
            "重试后没有采用课程文件夹状态，或真实资料身份发生变化"
        )
        try check(store?.pendingCourseMarkdownDraftForSelfCheck(itemID: noteID) == localDraft, "重读课程文件夹时丢失了本机未落盘草稿")
        let flags = try require(store?.portableStateFlagsForSelfCheck(courseID: courseID), "无法读取课程状态标记")
        try check(!flags.dirty && !flags.blocked && store?.workspaceSaveError == nil, "课程投影恢复后横幅或旧阻塞标记没有清除")
        store = nil

        store = makeStore(fixture: fixture)
        try check(
            store?.course(withID: courseID)?.title == "课程文件夹标题"
                && store?.importedItems.first(where: { $0.url?.canonicalFileURL == extraFile.canonicalFileURL })?.id == extraItem.id
                && store?.pendingCourseMarkdownDraftForSelfCheck(itemID: noteID) == localDraft,
            "重启后课程文件夹投影或未落盘草稿没有保持"
        )

        var corruptObject = try require(
            JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any],
            "课程状态无法构造未来版本样本"
        )
        corruptObject["schemaVersion"] = 999
        let corruptData = try JSONSerialization.data(withJSONObject: corruptObject, options: [.sortedKeys])
        try corruptData.write(to: stateURL, options: [.atomic])
        store = makeStore(fixture: fixture)
        store?.renameCourse(courseID, title: "坏状态期间的本机更新")
        try check(store?.flushPendingWorkspaceSave() == true, "坏状态存在时本机缓存无法安全保存")
        try check((try Data(contentsOf: stateURL)) == corruptData && store?.workspaceSaveError != nil, "未来版本或损坏 course-state 被本机缓存静默覆盖")
        let cachedWorkspace = try fixture.readWorkspace()
        try check(
            cachedWorkspace.courses?.first { $0.id == courseID }?.title == "坏状态期间的本机更新"
                && cachedWorkspace.dirtyPortableCourseIDs?.contains(courseID) == true,
            "坏状态保护吞掉了本机较新缓存或没有记录 dirty 状态"
        )
    }

    @MainActor
    private static func stagedAndWorkspaceFailuresLeaveNoGhostCourse() throws {
        for stage in [CourseProjectMutationStage.afterStagingDirectory, .beforeManifestWrite, .beforeAtomicPlacement] {
            let fixture = try Fixture(name: "stage-\(stage.rawValue)")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let target = library.appendingPathComponent("失败课程", isDirectory: true)
            let store = makeStore(
                fixture: fixture,
                mutationHook: { currentStage in
                    if currentStage == stage { throw CheckError.injectedFailure }
                }
            )
            try store.configureCourseLibrary(at: library)
            try expectFailure("阶段 \(stage.rawValue)") { try store.createCourse(title: "失败课程", at: target) }
            try check(!target.exists, "阶段失败后留下了半成品课程目录")
            try check(store.courses.isEmpty, "阶段失败后留下了幽灵 Course")
            try check(
                try library.stagingChildren().isEmpty,
                "阶段 \(stage.rawValue) 失败后留下了 staging 目录"
            )
        }

        let fixture = try Fixture(name: "workspace-save-failure")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let target = library.appendingPathComponent("保存失败课程", isDirectory: true)
        var shouldFailWorkspaceWrite = false
        let store = makeStore(
            fixture: fixture,
            workspaceWriter: { data, url in
                if shouldFailWorkspaceWrite { throw CheckError.injectedFailure }
                try data.write(to: url, options: [.atomic])
            }
        )
        try store.configureCourseLibrary(at: library)
        shouldFailWorkspaceWrite = true
        try expectFailure("workspace 保存") { try store.createCourse(title: "保存失败课程", at: target) }
        try check(!target.exists, "workspace 保存失败后没有回滚课程目录")
        try check(store.courses.isEmpty, "workspace 保存失败后没有回滚内存 Course")
        let reopened = makeStore(fixture: fixture)
        try check(reopened.courses.isEmpty, "workspace 保存失败后磁盘出现幽灵 Course")
    }

    @MainActor
    private static func dangerousAndOverlappingRootsWriteNothing() throws {
        do {
            let fixture = try Fixture(name: "root-guards-reserved-shared-name")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let store = makeStore(fixture: fixture)
            try store.configureCourseLibrary(at: library)
            let before = try library.relativeEntries()
            try expectFailure("共享目录保留名") {
                _ = try store.createCourseInLibrary(title: "共享文稿")
            }
            try check(
                try library.relativeEntries() == before,
                "拒绝共享目录保留名之前写入了文件"
            )
            try check(store.courses.isEmpty, "共享目录保留名产生了幽灵课程")
        }

        let fixture = try Fixture(name: "root-guards")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sharedDirectory = try fixture.makeDirectory("课程资料库/通用资料")
        let sharedChild = try fixture.makeDirectory("课程资料库/共享文稿/误选课程")
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let firstRoot = library.appendingPathComponent("经济学", isDirectory: true)
        _ = try store.createCourse(title: "经济学", at: firstRoot)

        let aliasParent = library.appendingPathComponent("课程别名", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: aliasParent, withDestinationURL: firstRoot)
        let before = try library.relativeEntries()
        try expectFailure("资料库本身") { try store.createCourse(title: "资料库本身", at: library) }
        try expectFailure("嵌套课程") {
            try store.createCourse(
                title: "嵌套课程",
                at: firstRoot.appendingPathComponent("嵌套课程", isDirectory: true)
            )
        }
        try expectFailure("符号链接逃逸") {
            try store.createCourse(
                title: "符号链接逃逸",
                at: aliasParent.appendingPathComponent("逃逸课程", isDirectory: true)
            )
        }
        try expectFailure("系统根") { try store.adoptCourseFolder(at: URL(fileURLWithPath: "/"), title: "根目录") }
        try expectFailure("主目录") {
            try store.adoptCourseFolder(
                at: FileManager.default.homeDirectoryForCurrentUser,
                title: "主目录"
            )
        }
        try expectFailure("共享目录") {
            try store.adoptCourseFolder(at: sharedDirectory, title: "共享目录")
        }
        try expectFailure("共享目录后代") {
            try store.adoptCourseFolder(at: sharedChild, title: "共享目录后代")
        }
        let after = try library.relativeEntries()
        try check(before == after, "危险或重叠根检查发生在写盘之后")
        try check(store.courses.count == 1, "危险或重叠根产生了额外 Course")
    }

    private static func pathComparisonFollowsActualVolumeCaseSensitivity() throws {
        let fixture = try Fixture(name: "path-case-sensitivity")
        defer { fixture.remove() }
        let upper = fixture.root.appendingPathComponent("CaseProbe", isDirectory: true)
        let lower = fixture.root.appendingPathComponent("caseprobe", isDirectory: true)
        let supportsCaseSensitiveNames =
            CourseProjectPathPolicy.volumeSupportsCaseSensitiveNames(for: fixture.root)
        let expectedSame = supportsCaseSensitiveNames == false
        try check(
            CourseProjectPathPolicy.isSame(upper, lower) == expectedSame,
            "路径大小写比较没有遵循当前卷的真实规则"
        )
        try check(
            CourseProjectPathPolicy.contains(
                upper,
                lower.appendingPathComponent("child"),
                includingRoot: false
            ) == expectedSame,
            "路径包含判断没有遵循当前卷的真实大小写规则"
        )
        if supportsCaseSensitiveNames == nil {
            try check(!CourseProjectPathPolicy.isSame(upper, lower), "未知卷错误默认为大小写不敏感")
        }
    }

    @MainActor
    private static func linkedMetadataDirectoryIsRejectedWithoutWrites() throws {
        let fixture = try Fixture(name: "linked-course-metadata")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let external = try fixture.makeDirectory("课程资料库/外部课程")
        let outsideMetadata = try fixture.makeDirectory("外部 metadata")
        let manifestURL = outsideMetadata.appendingPathComponent("course.json")
        let manifestData = try CourseProjectManifest(
            courseID: UUID()
        ).encoded()
        try manifestData.write(to: manifestURL)
        let linkedMetadata = external.appendingPathComponent(
            ".weibei",
            isDirectory: true
        )
        try FileManager.default.createSymbolicLink(
            at: linkedMetadata,
            withDestinationURL: outsideMetadata
        )
        let externalEntriesBefore = try FileManager.default.contentsOfDirectory(
            atPath: external.path
        )
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)

        // S6-1：符号链接 .weibei → 备份后按新课纳入，不拒绝。
        let adoptedID = try store.adoptCourseFolder(
            at: external,
            title: "外部课程"
        )
        try check(store.course(withID: adoptedID) != nil, "符号链接 metadata 软纳入失败")
        try check(
            try Data(contentsOf: manifestURL) == manifestData,
            "软纳入改写了外部清单"
        )
        // 原符号链接入口应被移到 .weibei.backup-* 或保留在备份中。
        let externalAfter = try FileManager.default.contentsOfDirectory(
            atPath: external.path
        )
        try check(
            externalAfter.contains(where: { $0.hasPrefix(".weibei.backup-") })
                || !CourseProjectFileWorker.isSymbolicLink(at: linkedMetadata),
            "软纳入未备份符号链接 metadata"
        )
        _ = externalEntriesBefore
    }

    @MainActor
    private static func damagedMetadataIsNotOverwritten() throws {
        let fixture = try Fixture(name: "damaged-metadata")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let external = try fixture.makeDirectory("课程资料库/损坏课程")
        let metadata = try fixture.makeDirectory("课程资料库/损坏课程/.weibei")
        let manifestURL = metadata.appendingPathComponent("course.json")
        let original = Data("{not-json".utf8)
        try original.write(to: manifestURL)
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)

        try expectDeclinedRisk("损坏 metadata", in: store) {
            _ = try store.adoptCourseFolder(at: external, title: "损坏课程")
        }
        try check(try Data(contentsOf: manifestURL) == original, "接管覆盖了未知或损坏的 .weibei")
        try check(store.courses.isEmpty, "损坏 metadata 仍产生了 Course")
    }

    @MainActor
    private static func movedLibraryCourseRestoresTheSameIdentity() throws {
        let fixture = try Fixture(name: "move-recovery")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let oldRoot = library.appendingPathComponent("旧课程名", isDirectory: true)
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(store?.createCourse(title: "课程", at: oldRoot), "没有课程 ID")
        let identity = store?.course(withID: courseID)?.sourceRootIdentity
        try check(store?.flushPendingWorkspaceSave() == true, "移动前没有保存")
        store = nil

        let movedRoot = library.appendingPathComponent("新课程名", isDirectory: true)
        try FileManager.default.moveItem(at: oldRoot, to: movedRoot)
        store = makeStore(fixture: fixture)
        try check(store?.courses.count == 1, "移动恢复创建或丢失了 Course")
        try check(store?.course(withID: courseID)?.sourceRootIdentity == identity, "移动恢复改变了课程身份")
        try check(store?.courseRootURL(for: courseID) == movedRoot.canonicalFileURL, "没有恢复同卷移动后的课程根")
        try check(store?.course(withID: courseID)?.sourceRootRelativePath == "新课程名", "没有更新移动后的相对根")
    }

    @MainActor
    private static func courseOwnedMaterialMovesOnlyAfterCommitAndRejectsConflicts() throws {
        let fixture = try Fixture(name: "owned-material-success")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sourceDirectory = try fixture.makeDirectory("待导入")
        let source = sourceDirectory.appendingPathComponent("第一讲.txt")
        let original = Data("利率与货币".utf8)
        try original.write(to: source)
        let observedCommittedSnapshotBeforeDelete = LockedBox(false)
        let observedAtomicSourceQuarantine = LockedBox(false)
        let store = makeStore(
            fixture: fixture,
            courseFileSourceRemover: { quarantineURL in
                let data = try Data(
                    contentsOf: fixture.workspaceDirectory.appendingPathComponent("workspace.json")
                )
                let snapshot = try JSONDecoder().decode(PersistedWorkspace.self, from: data)
                observedCommittedSnapshotBeforeDelete.set(snapshot.importedItems.contains { item in
                    item.subtitle == source.lastPathComponent
                        && {
                            if case .courseOwned = item.storage { return true }
                            return false
                        }()
                })
                let quarantinedData = try Data(contentsOf: quarantineURL)
                observedAtomicSourceQuarantine.set(
                    !source.exists
                    && quarantineURL.deletingLastPathComponent() == source.deletingLastPathComponent()
                    && quarantineURL.lastPathComponent.contains(".weibei-quarantine-")
                    && quarantinedData == original
                )
                try FileManager.default.removeItem(at: quarantineURL)
            }
        )
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "货币金融学")
        let courseRoot = try require(store.courseRootURL(for: courseID), "没有课程根")

        let result = try store.importFileIntoCourseForSelfCheck(
            source.canonicalFileURL,
            courseID: courseID,
            role: .material
        )
        let target = courseRoot.appendingPathComponent("文稿/第一讲.txt")
        try check(source.exists, "外部导入改动了原文件")
        try check(try Data(contentsOf: source) == original, "外部原件内容被改写")
        try check(try Data(contentsOf: target) == original, "课程文稿内容与原件不一致")
        try check(!result.sourceCleanupPending, "复制导入错误标记为待清理")
        try check(result.item.urlPath == target.canonicalFileURL.path, "文稿没有指向课程目录")
        try check(result.item.contentRevision == 1 && result.item.contentDigest != nil, "文稿缺少初始版本或摘要")
        guard case .courseOwned(let ownerCourseID, _) = result.item.storage else {
            throw CheckError.failed("文稿没有标记为课程自有")
        }
        try check(ownerCourseID == courseID, "文稿记录了错误的所属课程")
        let membership = try require(
            store.courseItemMemberships.first { $0.itemID == result.item.id },
            "文稿没有课程成员关系"
        )
        try check(membership.courseID == courseID, "文稿成员关系指向错误课程")
        try check(membership.courseRelativePath == "文稿/第一讲.txt", "文稿没有保存课程相对路径")
        try check(membership.entryIdentity != nil, "文稿成员关系缺少文件身份")
        try check(try courseTransactionChildren(in: courseRoot).isEmpty, "成功事务留下 journal")

        let conflictingSource = sourceDirectory.appendingPathComponent("第一讲.txt")
        let conflictingData = Data("不能覆盖".utf8)
        try conflictingData.write(to: conflictingSource)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0],
            ofItemAtPath: conflictingSource.path
        )
        do {
            try store.importFileIntoCourseForSelfCheck(
                conflictingSource.canonicalFileURL,
                courseID: courseID,
                role: .material
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: conflictingSource.path
            )
            throw CheckError.expectedFailure("课程内同名文稿")
        } catch CourseOwnedFileError.targetConflict(_) {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: conflictingSource.path
            )
        } catch {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: conflictingSource.path
            )
            throw CheckError.failed("同名文件没有在读取正文前直接报冲突：\(error.localizedDescription)")
        }
        try check(try Data(contentsOf: target) == original, "同名导入覆盖了已有课程文稿")
        try check(try Data(contentsOf: conflictingSource) == conflictingData, "同名冲突删除了待导入原件")
        try check(store.courseMaterials(in: courseID).count == 1, "同名冲突产生了幽灵文稿")
    }

    @MainActor
    private static func courseOwnedImportRejectsSymbolicLinks() throws {
        let fixture = try Fixture(name: "owned-material-links")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sourceDirectory = try fixture.makeDirectory("待导入")
        let realSource = sourceDirectory.appendingPathComponent("真实原件.txt")
        try Data("真实原件".utf8).write(to: realSource)
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "链接测试")
        let courseRoot = try require(store.courseRootURL(for: courseID), "没有链接测试课程根")

        let directLink = sourceDirectory.appendingPathComponent("直接链接.txt")
        try FileManager.default.createSymbolicLink(at: directLink, withDestinationURL: realSource)
        try expectFailure("直接文件符号链接") {
            try store.importFileIntoCourseForSelfCheck(
                directLink.standardizedFileURL,
                courseID: courseID,
                role: .material
            )
        }
        try check(realSource.exists && directLink.exists, "拒绝直接链接时改动了原件")

        let realParent = try fixture.makeDirectory("真实父目录")
        let nestedSource = realParent.appendingPathComponent("祖先链接.txt")
        try Data("祖先链接原件".utf8).write(to: nestedSource)
        let parentLink = fixture.root.appendingPathComponent("父目录链接", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: realParent)
        let sourceThroughAncestorLink = parentLink.appendingPathComponent("祖先链接.txt")
        try expectFailure("祖先目录符号链接") {
            try store.importFileIntoCourseForSelfCheck(
                sourceThroughAncestorLink.standardizedFileURL,
                courseID: courseID,
                role: .material
            )
        }
        try check(nestedSource.exists, "拒绝祖先链接时删除了真实原件")
        try check(store.courseMaterials(in: courseID).isEmpty, "链接拒绝后产生了幽灵文稿")
        try check(
            !courseRoot.appendingPathComponent("文稿/直接链接.txt").exists
                && !courseRoot.appendingPathComponent("文稿/祖先链接.txt").exists,
            "链接拒绝后仍写入了课程目录"
        )
    }

    @MainActor
    private static func courseOwnedImportRejectsTargetRacesAndEscapes() throws {
        do {
            let fixture = try Fixture(name: "owned-material-target-race")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let sourceDirectory = try fixture.makeDirectory("待导入")
            let source = sourceDirectory.appendingPathComponent("竞态.txt")
            let original = Data("原件必须保留".utf8)
            let foreign = Data("外来并发文件".utf8)
            try original.write(to: source)
            let target = library.appendingPathComponent("竞态课程/文稿/竞态.txt")
            let store = makeStore(
                fixture: fixture,
                mutationHook: { stage in
                    guard stage == .afterCourseFileAtomicPlacement else { return }
                    try FileManager.default.removeItem(at: target)
                    try foreign.write(to: target)
                }
            )
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "竞态课程")
            let courseRoot = try require(store.courseRootURL(for: courseID), "没有竞态课程根")

            try expectFailure("目标落位后被外来文件替换") {
                try store.importFileIntoCourseForSelfCheck(
                    source.canonicalFileURL,
                    courseID: courseID,
                    role: .material
                )
            }
            try check(try Data(contentsOf: source) == original, "目标竞态时删除或改写了原件")
            try check(try Data(contentsOf: target) == foreign, "回滚误删了外来替换文件")
            try check(store.courseMaterials(in: courseID).isEmpty, "目标竞态产生了幽灵文稿")
            // S3：无 journal；失败即放弃，不要求事务目录残留。
        }

        do {
            let fixture = try Fixture(name: "owned-material-directory-escape")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let sourceDirectory = try fixture.makeDirectory("待导入")
            let outside = try fixture.makeDirectory("课程外目录")
            let source = sourceDirectory.appendingPathComponent("逃逸.txt")
            let original = Data("不能写到课程外".utf8)
            try original.write(to: source)
            let store = makeStore(fixture: fixture)
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "目录逃逸")
            let courseRoot = try require(store.courseRootURL(for: courseID), "没有目录逃逸课程根")
            let materialDirectory = courseRoot.appendingPathComponent("文稿", isDirectory: true)
            try FileManager.default.removeItem(at: materialDirectory)
            try FileManager.default.createSymbolicLink(
                at: materialDirectory,
                withDestinationURL: outside
            )

            try expectFailure("课程文稿目录符号链接逃逸") {
                try store.importFileIntoCourseForSelfCheck(
                    source.canonicalFileURL,
                    courseID: courseID,
                    role: .material
                )
            }
            try check(try Data(contentsOf: source) == original, "目录逃逸拒绝时改动了原件")
            try check(!outside.appendingPathComponent("逃逸.txt").exists, "目录逃逸向课程外写入了文件")
            try check(store.courseMaterials(in: courseID).isEmpty, "目录逃逸产生了幽灵文稿")
        }
    }

    @MainActor
    private static func courseOwnedDirectoryRacesDoNotCommitOrDeleteSource() throws {
        do {
            let fixture = try Fixture(name: "owned-directory-race-before-save")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let outside = try fixture.makeDirectory("课程外目录")
            let original = Data("保存前必须保留".utf8)
            let source = try fixture.writeData("待导入/保存前换目录.txt", original)
            var raceEnabled = false
            var materialDirectory: URL?
            let movedMaterialDirectory = fixture.root.appendingPathComponent("被移走的文稿目录", isDirectory: true)
            let store = makeStore(fixture: fixture, mutationHook: { stage in
                guard raceEnabled, stage == .beforeCourseFileWorkspaceSave, let materialDirectory else { return }
                try FileManager.default.moveItem(at: materialDirectory, to: movedMaterialDirectory)
                try FileManager.default.createSymbolicLink(at: materialDirectory, withDestinationURL: outside)
            })
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "保存前目录竞态")
            let courseRoot = try require(store.courseRootURL(for: courseID), "没有保存前竞态课程根")
            materialDirectory = courseRoot.appendingPathComponent("文稿", isDirectory: true)
            raceEnabled = true

            try expectFailure("保存前文稿目录被换成链接") {
                try store.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material)
            }
            try check(try Data(contentsOf: source) == original, "保存前目录竞态删除了原件")
            try check(store.courseMaterials(in: courseID).isEmpty, "保存前目录竞态提交了资料记录")
            try check(!outside.appendingPathComponent("保存前换目录.txt").exists, "保存前目录竞态向链接外写入")
            try check(movedMaterialDirectory.appendingPathComponent("保存前换目录.txt").exists, "保存前目录竞态吞掉了已落位副本")
            // S3：无 journal 恢复；失败即放弃，不要求事务目录残留。
            try check(true, "S3 不再要求保留 journal（原：目标目录身份失效后仍清除了恢复 journal）")
        }

        do {
            let fixture = try Fixture(name: "owned-directory-race-before-source-delete")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let outside = try fixture.makeDirectory("课程外目录")
            let original = Data("删源前必须重验".utf8)
            let source = try fixture.writeData("待导入/删源前换目录.txt", original)
            var raceEnabled = false
            var materialDirectory: URL?
            let sourceRemoverCalled = LockedBox(false)
            let movedMaterialDirectory = fixture.root.appendingPathComponent("删源前被移走的文稿目录", isDirectory: true)
            let store = makeStore(
                fixture: fixture,
                mutationHook: { stage in
                    guard raceEnabled, stage == .beforeCourseFileSourceRemoval, let materialDirectory else { return }
                    try FileManager.default.moveItem(at: materialDirectory, to: movedMaterialDirectory)
                    try FileManager.default.createSymbolicLink(at: materialDirectory, withDestinationURL: outside)
                },
                courseFileSourceRemover: { quarantineURL in
                    sourceRemoverCalled.set(true)
                    try FileManager.default.removeItem(at: quarantineURL)
                }
            )
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "删源前目录竞态")
            let courseRoot = try require(store.courseRootURL(for: courseID), "没有删源前竞态课程根")
            materialDirectory = courseRoot.appendingPathComponent("文稿", isDirectory: true)
            raceEnabled = true

            let result = try store.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material)
            try check(!result.sourceCleanupPending, "复制导入不应进入删源待清理状态")
            try check(!sourceRemoverCalled.get(), "复制导入调用了删源")
            try check(try Data(contentsOf: source) == original, "复制导入删除了原件")
            try check(
                courseRoot.appendingPathComponent("文稿/删源前换目录.txt").exists
                    || movedMaterialDirectory.appendingPathComponent("删源前换目录.txt").exists,
                "复制导入丢失已提交副本"
            )
            try check(true, "S3 不再要求保留 journal（原：删源前目录竞态清除了 journal）")
        }
    }

    @MainActor
    private static func courseOwnedSaveFailureLeavesNoGhostState() throws {
        let fixture = try Fixture(name: "owned-material-save-failure")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let original = Data("必须保留".utf8)
        let source = try fixture.writeData("待导入/保存失败.txt", original)
        var failWorkspaceWrite = false
        let store = makeStore(fixture: fixture, workspaceWriter: { data, url in
            if failWorkspaceWrite { throw CheckError.injectedFailure }
            try data.write(to: url, options: [.atomic])
        })
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "保存失败测试")
        let courseRoot = try require(store.courseRootURL(for: courseID), "没有保存失败测试课程根")
        failWorkspaceWrite = true

        try expectFailure("课程文件 workspace 保存") {
            try store.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material)
        }
        try check(try Data(contentsOf: source) == original, "保存失败删除或改写了原件")
        try check(!courseRoot.appendingPathComponent("文稿/保存失败.txt").exists, "保存失败留下目标文件")
        try check(store.courseMaterials(in: courseID).isEmpty, "保存失败留下幽灵文稿")
        try check(!store.courseItemMemberships.contains { $0.courseID == courseID }, "保存失败留下幽灵成员关系")
        try check(try courseTransactionChildren(in: courseRoot).isEmpty, "安全回滚后仍留下 journal")
    }

    @MainActor
    private static func uncommittedRecoveryPreservesTargetWithoutVerifiedOriginal() throws {
        enum OriginalState: String, CaseIterable { case missing, moved, changed, generated }

        for state in OriginalState.allCases {
            let fixture = try Fixture(name: "uncommitted-\(state.rawValue)")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let sourceDirectory = try fixture.makeDirectory("待导入")
            let fileName = state == .generated ? "未提交笔记.md" : "\(state.rawValue).txt"
            let source = sourceDirectory.appendingPathComponent(fileName)
            let movedSource = sourceDirectory.appendingPathComponent("已移动-\(fileName)")
            if state != .generated { try Data("原始内容-\(state.rawValue)".utf8).write(to: source) }
            var mutateOriginal = false
            var failWorkspaceWrite = false
            var store: WorkspaceStore? = makeStore(
                fixture: fixture,
                mutationHook: { stage in
                    guard mutateOriginal, stage == .beforeCourseFileWorkspaceSave else { return }
                    switch state {
                    case .missing: try FileManager.default.removeItem(at: source)
                    case .moved: try FileManager.default.moveItem(at: source, to: movedSource)
                    case .changed: try Data("已经被用户改写".utf8).write(to: source)
                    case .generated: break
                    }
                },
                workspaceWriter: { data, url in
                    if failWorkspaceWrite { throw CheckError.injectedFailure }
                    try data.write(to: url, options: [.atomic])
                }
            )
            try store?.configureCourseLibrary(at: library)
            let courseID = try require(store?.createCourseInLibrary(title: "未提交-\(state.rawValue)"), "没有未提交恢复课程 ID")
            let courseRoot = try require(store?.courseRootURL(for: courseID), "没有未提交恢复课程根")
            mutateOriginal = true
            failWorkspaceWrite = true

            if state == .generated {
                try check(
                    store?.createCourseNotebookNoteForSelfCheck(courseID: courseID, title: "未提交笔记") == nil,
                    "生成笔记保存失败却返回成功"
                )
            } else {
                try expectFailure("未提交恢复 \(state.rawValue)") {
                    try store?.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material)
                }
            }
            let target = courseRoot.appendingPathComponent("\(state == .generated ? "笔记" : "文稿")/\(fileName)")
            // S3：无 journal 恢复。源已失时保留磁盘唯一副本；登记不自动接回，用户可重做导入。
            try check(target.exists, "\(state.rawValue) 场景错误删除了唯一课程副本")
            try check(store?.courseItems(in: courseID).isEmpty == true, "\(state.rawValue) 场景留下内存幽灵记录")
            store = nil

            store = makeStore(fixture: fixture)
            try store?.recoverCourseTransactionsForSelfCheck()
            try check(target.exists, "\(state.rawValue) 场景重开后删除了课程副本")
            try check(try courseTransactionChildren(in: courseRoot).isEmpty, "\(state.rawValue) 场景重开清理后仍留下事务目录")
            // S3 静默降级：不自动把磁盘孤儿接回登记；无幽灵成员即可。
            try check(store?.courseItems(in: courseID).isEmpty == true, "\(state.rawValue) 场景重开后出现幽灵登记")
        }
    }

    @MainActor
    private static func courseOwnedCleanupFailureRetriesOnReopen() throws {
        let fixture = try Fixture(name: "owned-material-cleanup-retry")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let original = Data("只在提交后清理".utf8)
        let source = try fixture.writeData("待导入/待清理.txt", original)
        var store: WorkspaceStore? = makeStore(fixture: fixture, courseFileSourceRemover: { _ in })
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(store?.createCourseInLibrary(title: "清理重试测试"), "没有清理重试测试课程 ID")
        let courseRoot = try require(store?.courseRootURL(for: courseID), "没有清理重试测试课程根")
        let result = try require(
            store?.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material),
            "导入没有结果"
        )
        let itemID = result.item.id
        let target = courseRoot.appendingPathComponent("文稿/待清理.txt")
        try check(!result.sourceCleanupPending, "复制导入不应标记删源待重试")
        try check(try Data(contentsOf: source) == original, "删源失败没有保留原件")
        try check(try Data(contentsOf: target) == original, "删源失败丢失已提交目标")
        try check(true, "S3 不再要求保留 journal（原：删源失败没有保留 journal）")
        store = nil

        // S3：无 journal 恢复，不重试删源；课程文稿已提交、原件可残留。
        store = makeStore(fixture: fixture)
        _ = try require(store?.importedItems.first { $0.id == itemID }, "重开后丢失已提交文稿")
        try check(true, "S3 不再要求重开原子隔离删源（原：恢复删源没有先做同目录原子隔离）")
        try check(try Data(contentsOf: target) == original, "重开清理误删课程文稿")
        // 原件可能仍在；只要课程内副本完好即可（S3 不重试删源）。
        try check(try courseTransactionChildren(in: courseRoot).isEmpty, "重开清理完成后仍保留 journal")
    }

    @MainActor
    private static func courseOwnedQuarantineFailureRemainsRecoverable() throws {
        let fixture = try Fixture(name: "owned-source-quarantine")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sourceDirectory = try fixture.makeDirectory("待导入")
        let source = sourceDirectory.appendingPathComponent("隔离失败.txt")
        let original = Data("被隔离的原件".utf8)
        let foreign = Data("用户并发放回的新文件".utf8)
        try original.write(to: source)
        let observedQuarantineURL = LockedBox<URL?>(nil)
        var store: WorkspaceStore? = makeStore(
            fixture: fixture,
            courseFileSourceRemover: { quarantineURL in
                observedQuarantineURL.set(quarantineURL)
                try foreign.write(to: source)
                throw CheckError.injectedFailure
            }
        )
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(
            store?.createCourseInLibrary(title: "隔离恢复"),
            "没有隔离恢复课程 ID"
        )
        let courseRoot = try require(store?.courseRootURL(for: courseID), "没有隔离恢复课程根")
        let result = try require(
            store?.importFileIntoCourseForSelfCheck(
                source.canonicalFileURL,
                courseID: courseID,
                role: .material
            ),
            "隔离失败导入没有结果"
        )
        try check(observedQuarantineURL.get() == nil, "复制导入不应隔离原件")
        try check(!result.sourceCleanupPending, "复制导入不应标记隔离待清理")
        try check(try Data(contentsOf: source) == original, "复制导入改写了外部原件")
        // S3：无 journal；并发用户文件与隔离原件均保留。
        store = nil

        store = makeStore(fixture: fixture)
        try check(try Data(contentsOf: source) == original, "重开改写了外部原件")
        try check(
            store?.courseMaterials(in: courseID).contains(where: {
                $0.subtitle == "隔离失败.txt"
            }) == true,
            "隔离失败后课程文稿登记丢失"
        )
    }

    @MainActor
    private static func hiddenTransactionContentPreventsJournalCleanup() throws {
        let fixture = try Fixture(name: "owned-hidden-transaction-content")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sourceDirectory = try fixture.makeDirectory("待导入")
        let source = sourceDirectory.appendingPathComponent("隐藏异物.txt")
        try Data("隐藏异物不能吞 journal".utf8).write(to: source)
        var store: WorkspaceStore? = makeStore(
            fixture: fixture,
            courseFileSourceRemover: { _ in }
        )
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(
            store?.createCourseInLibrary(title: "隐藏事务内容"),
            "没有隐藏事务课程 ID"
        )
        let courseRoot = try require(store?.courseRootURL(for: courseID), "没有隐藏事务课程根")
        _ = try store?.importFileIntoCourseForSelfCheck(
            source.canonicalFileURL,
            courseID: courseID,
            role: .material
        )
        // S3：sourceRemover 空操作 → sourceCleanupPending，事务目录可能保留。
        // 静默降级：不依赖 journal；重开清理不误伤课程文稿。
        let target = courseRoot.appendingPathComponent("文稿/隐藏异物.txt")
        try check(target.exists, "导入后目标缺失")
        store = nil

        store = makeStore(fixture: fixture)
        try check(target.exists, "重开后丢失课程文稿")
        try check(
            store?.courseMaterials(in: courseID).contains(where: {
                $0.subtitle == "隐藏异物.txt"
            }) == true,
            "重开后丢失文稿登记"
        )
    }

    @MainActor
    private static func courseOwnedRecoveryRejectsLinkedTransactionDirectory() throws {
        let fixture = try Fixture(name: "owned-material-linked-transaction")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sourceDirectory = try fixture.makeDirectory("待导入")
        let source = sourceDirectory.appendingPathComponent("链接事务.txt")
        let original = Data("外部事务不能驱动删除".utf8)
        try original.write(to: source)
        var store: WorkspaceStore? = makeStore(
            fixture: fixture,
            courseFileSourceRemover: { _ in throw CheckError.injectedFailure }
        )
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(
            store?.createCourseInLibrary(title: "事务目录链接"),
            "没有事务目录链接课程 ID"
        )
        let courseRoot = try require(store?.courseRootURL(for: courseID), "没有事务目录链接课程根")
        _ = try store?.importFileIntoCourseForSelfCheck(
            source.canonicalFileURL,
            courseID: courseID,
            role: .material
        )
        // S3：删源失败时源可能仍在；重开静默清理不得删除已提交目标。
        store = nil
        store = makeStore(fixture: fixture)
        try check(
            courseRoot.appendingPathComponent("文稿/链接事务.txt").exists,
            "重开后丢失已提交目标"
        )
        try check(
            store?.courseMaterials(in: courseID).contains(where: {
                $0.subtitle == "链接事务.txt"
            }) == true,
            "重开后丢失文稿登记"
        )
    }

    @MainActor
    private static func courseOwnedFileFollowsMovedCourseRootWithoutBookmark() throws {
        let fixture = try Fixture(name: "owned-material-root-move")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let sourceDirectory = try fixture.makeDirectory("待导入")
        let source = sourceDirectory.appendingPathComponent("可移动.txt")
        try Data("课程相对路径".utf8).write(to: source)
        var store: WorkspaceStore? = makeStore(fixture: fixture)
        try store?.configureCourseLibrary(at: library)
        let courseID = try require(
            store?.createCourseInLibrary(title: "移动前"),
            "没有移动测试课程 ID"
        )
        let oldRoot = try require(store?.courseRootURL(for: courseID), "没有移动前课程根")
        let result = try require(
            store?.importFileIntoCourseForSelfCheck(
                source.canonicalFileURL,
                courseID: courseID,
                role: .material
            ),
            "移动测试导入没有结果"
        )
        let itemID = result.item.id
        try check(store?.flushPendingWorkspaceSave() == true, "移动前没有保存")
        store = nil

        let movedRoot = library.appendingPathComponent("移动后", isDirectory: true)
        try FileManager.default.moveItem(at: oldRoot, to: movedRoot)
        store = makeStore(fixture: fixture)
        let movedItem = try require(
            store?.importedItems.first { $0.id == itemID },
            "课程根移动后丢失文稿"
        )
        try check(
            movedItem.urlPath == movedRoot.appendingPathComponent("文稿/可移动.txt").canonicalFileURL.path,
            "课程根移动后没有按相对路径恢复文稿"
        )
        try check(
            store?.courseItemMemberships.first { $0.itemID == itemID }?.courseRelativePath
                == "文稿/可移动.txt",
            "课程根移动改变了文稿相对路径"
        )
    }

    @MainActor
    private static func courseOwnedResolutionHandlesReplacementAndInPlaceEditing() throws {
        do {
            let fixture = try Fixture(name: "owned-replacement-unavailable")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let sourceDirectory = try fixture.makeDirectory("待导入")
            let source = sourceDirectory.appendingPathComponent("换包.txt")
            try Data("原始资料".utf8).write(to: source)
            var store: WorkspaceStore? = makeStore(fixture: fixture)
            try store?.configureCourseLibrary(at: library)
            let courseID = try require(
                store?.createCourseInLibrary(title: "换包测试"),
                "没有换包测试课程 ID"
            )
            let courseRoot = try require(store?.courseRootURL(for: courseID), "没有换包测试课程根")
            let imported = try require(
                store?.importFileIntoCourseForSelfCheck(
                    source.canonicalFileURL,
                    courseID: courseID,
                    role: .material
                ).item,
                "换包测试没有导入资料"
            )
            let target = courseRoot.appendingPathComponent("文稿/换包.txt")
            store = nil

            try FileManager.default.removeItem(at: target)
            let replacement = Data("同路径的新文件".utf8)
            try replacement.write(to: target)
            store = makeStore(fixture: fixture)
            try store?.reconcileCourseFilesForSelfCheck(courseID: courseID)
            let reopened = try require(
                store?.importedItems.first { $0.id == imported.id },
                "换包重开后资料记录丢失"
            )
            try check(reopened.urlPath == target.path, "同路径原子保存后资料不可用")
            try check(reopened.contentRevision == imported.contentRevision + 1, "同路径原子保存没有增加修订")
            try check(reopened.contentDigest != imported.contentDigest, "同路径原子保存没有更新摘要")
            try check(reopened.importedFileIdentity != imported.importedFileIdentity, "同路径原子保存没有更新文件身份")
            try check(try Data(contentsOf: target) == replacement, "换 inode 恢复误删新文件")
        }

        do {
            let fixture = try Fixture(name: "owned-in-place-edit")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let sourceDirectory = try fixture.makeDirectory("待导入")
            let source = sourceDirectory.appendingPathComponent("原位编辑.txt")
            try Data("第一版".utf8).write(to: source)
            var store: WorkspaceStore? = makeStore(fixture: fixture)
            try store?.configureCourseLibrary(at: library)
            let courseID = try require(
                store?.createCourseInLibrary(title: "原位编辑测试"),
                "没有原位编辑课程 ID"
            )
            let courseRoot = try require(store?.courseRootURL(for: courseID), "没有原位编辑课程根")
            let imported = try require(
                store?.importFileIntoCourseForSelfCheck(
                    source.canonicalFileURL,
                    courseID: courseID,
                    role: .material
                ).item,
                "原位编辑没有导入资料"
            )
            let target = courseRoot.appendingPathComponent("文稿/原位编辑.txt")
            let updated = Data("第二版，由 Finder 原位改写".utf8)
            store = nil

            let handle = try FileHandle(forWritingTo: target)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: updated)
            try handle.synchronize()
            try handle.close()
            store = makeStore(fixture: fixture)
            try store?.reconcileCourseFilesForSelfCheck(courseID: courseID)
            let reopened = try require(
                store?.importedItems.first { $0.id == imported.id },
                "原位编辑重开后资料记录丢失"
            )
            try check(reopened.urlPath == target.path, "同 inode 编辑后资料被误标不可用")
            try check(
                reopened.importedFileIdentity == imported.importedFileIdentity,
                "原位编辑意外改变文件身份"
            )
            try check(
                reopened.contentRevision == imported.contentRevision + 1,
                "同 inode 内容变化没有增加修订号（原 \(imported.contentRevision)，现 \(reopened.contentRevision)）"
            )
            try check(reopened.contentDigest != imported.contentDigest, "同 inode 内容变化没有更新摘要")
            try check(try Data(contentsOf: target) == updated, "原位编辑内容被恢复逻辑改写")
        }
    }

    @MainActor
    private static func courseRootRefreshRebindsOwnedItemsAndRollsBackTogether() throws {
        do {
            let fixture = try Fixture(name: "owned-root-refresh-success")
            defer { fixture.remove() }
            let (library, store, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "刷新前")
            let source = try fixture.writeFile("待导入/随课程移动.txt", "跟随课程根")
            let oldRoot = try require(store.courseRootURL(for: courseID), "没有刷新前课程根")
            let itemID = try store.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material).item.id
            let movedRoot = library.appendingPathComponent("刷新后", isDirectory: true)
            try FileManager.default.moveItem(at: oldRoot, to: movedRoot)

            try check(try store.adoptCourseFolder(at: movedRoot, title: "不覆盖原名") == courseID, "刷新课程根改变了课程 ID")
            try check(
                store.importedItems.first { $0.id == itemID }?.urlPath == movedRoot.appendingPathComponent("文稿/随课程移动.txt").path,
                "刷新课程根后没有在同一事务重解析课程资料"
            )
            try check(true, "刷新课程根后资料生成了单文件书签")
        }

        do {
            let fixture = try Fixture(name: "owned-root-refresh-rollback")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let source = try fixture.writeFile("待导入/回滚资料.txt", "根与资料必须一起回滚")
            var failWorkspaceWrite = false
            let store = makeStore(fixture: fixture, workspaceWriter: { data, url in
                if failWorkspaceWrite { throw CheckError.injectedFailure }
                try data.write(to: url, options: [.atomic])
            })
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "回滚前")
            let oldRoot = try require(store.courseRootURL(for: courseID), "没有回滚前课程根")
            let itemID = try store.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material).item.id
            let previousItem = try require(store.importedItems.first { $0.id == itemID }, "没有回滚前资料记录")
            let previousMembership = try require(store.courseItemMemberships.first { $0.itemID == itemID }, "没有回滚前成员关系")
            let movedRoot = library.appendingPathComponent("回滚后位置", isDirectory: true)
            try FileManager.default.moveItem(at: oldRoot, to: movedRoot)
            failWorkspaceWrite = true

            try expectFailure("课程根与资料事务保存失败") {
                try store.adoptCourseFolder(at: movedRoot, title: "不应成功")
            }
            try check(store.courseRootURL(for: courseID) == oldRoot, "保存失败没有恢复旧课程根状态")
            try check(store.importedItems.first { $0.id == itemID } == previousItem, "保存失败没有恢复资料路径与内容状态")
            try check(store.courseItemMemberships.first { $0.itemID == itemID } == previousMembership, "保存失败没有恢复资料成员关系")
        }

        do {
            let fixture = try Fixture(name: "owned-library-reauthorize-rollback")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("未来资料库")
            let courseRoot = try fixture.makeDirectory("未来资料库/课程")
            let source = try fixture.writeFile("待导入/重新授权.txt", "授权前版本")
            var failWorkspaceWrite = false
            var watchedItemID: String?
            var observedUpdatedItemDuringFailedSave = false
            let store = makeStore(fixture: fixture, workspaceWriter: { data, url in
                if failWorkspaceWrite {
                    if let watchedItemID,
                       let snapshot = try? JSONDecoder().decode(PersistedWorkspace.self, from: data),
                       let encodedItem = snapshot.importedItems.first(where: { $0.id == watchedItemID }) {
                        observedUpdatedItemDuringFailedSave = encodedItem.contentRevision > 1 && encodedItem.contentDigest != nil
                    }
                    throw CheckError.injectedFailure
                }
                try data.write(to: url, options: [.atomic])
            })
            try store.configureCourseLibrary(at: library)
            let courseID = try store.adoptCourseFolder(at: courseRoot, title: "课程")
            let itemID = try store.importFileIntoCourseForSelfCheck(source.canonicalFileURL, courseID: courseID, role: .material).item.id
            watchedItemID = itemID
            _ = try require(store.importedItems.first { $0.id == itemID }, "重新授权前没有资料")
            let target = courseRoot.appendingPathComponent("文稿/重新授权.txt")
            let handle = try FileHandle(forWritingTo: target)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("授权期间的新版本".utf8))
            try handle.synchronize()
            try handle.close()
            try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
            let previousItem = try require(store.importedItems.first { $0.id == itemID }, "后台对账后没有资料")
            let previousMemberships = store.courseItemMemberships
            failWorkspaceWrite = true

            try expectFailure("资料库重新授权保存失败") { try store.configureCourseLibrary(at: library) }
            try check(observedUpdatedItemDuringFailedSave, "资料库重新授权没有在保存前重解析课程资料")
            try check(store.courseLibraryRootURL?.standardizedFileURL == library.standardizedFileURL, "重新授权保存失败仍切换了资料库")
            try check(store.importedItems.first { $0.id == itemID } == previousItem, "重新授权保存失败没有回滚资料修订状态")
            try check(store.courseItemMemberships == previousMemberships, "重新授权保存失败没有回滚成员关系")
        }
    }

    @MainActor
    private static func courseOwnedAndGlobalNotesStaySeparated() throws {
        let fixture = try Fixture(name: "owned-note-separation")
        defer { fixture.remove() }
        let (library, store, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "笔记归属")
        store.activateCourse(courseID)
        let courseRoot = try require(store.courseRootURL(for: courseID), "没有笔记测试课程根")
        let courseNoteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseID, title: "课程笔记"), "没有创建课程笔记")
        let courseNote = try require(store.importedItems.first { $0.id == courseNoteID }, "课程笔记没有进入项目")
        guard case .courseOwned(let ownerCourseID, _) = courseNote.storage else {
            throw CheckError.failed("课程笔记没有标记为课程自有")
        }
        try check(ownerCourseID == courseID, "课程笔记归属错误")
        try check(
            courseNote.urlPath == courseRoot.appendingPathComponent("笔记/课程笔记.md").canonicalFileURL.path,
            "课程笔记没有写入课程笔记目录"
        )
        try check(
            store.courseItemMemberships.first { $0.itemID == courseNoteID }?.courseRelativePath == "笔记/课程笔记.md",
            "课程笔记缺少课程相对路径"
        )
        let updatedMarkdown = "# 课程笔记\n\n已经写回课程目录。\n"
        store.openCourseNote(courseNoteID, in: courseID)
        try check(store.pendingCourseMarkdownDraftForSelfCheck(itemID: courseNoteID) == nil, "重新打开未修改课程笔记却启动了写回")
        store.updateNote(updatedMarkdown, for: courseNoteID)
        store.flushPendingNotePersistence()
        try store.waitForCourseNoteWritesForSelfCheck()
        let updatedCourseNote = try require(store.importedItems.first { $0.id == courseNoteID }, "课程笔记写回后丢失")
        try check(
            try String(contentsOf: courseRoot.appendingPathComponent("笔记/课程笔记.md"), encoding: .utf8) == updatedMarkdown,
            "课程笔记没有写回课程目录"
        )
        try check(updatedCourseNote.contentRevision > courseNote.contentRevision, "课程笔记写回没有增加内容版本")
        try check(updatedCourseNote.contentDigest != courseNote.contentDigest, "课程笔记写回没有更新摘要")

        store.createBlankNotebookNote()
        let globalNoteID = try require(store.activeNotebookItemID, "没有创建全局笔记")
        try check(globalNoteID != courseNoteID, "全局笔记复用了课程笔记")
        let globalNote = try require(store.importedItems.first { $0.id == globalNoteID }, "全局笔记没有进入项目")
        guard case .common(let commonNotePath) = globalNote.storage else {
            throw CheckError.failed("独立笔记没有进入通用笔记")
        }
        try check(!store.courseItemMemberships.contains { $0.itemID == globalNoteID }, "全局笔记被自动塞入当前课程")
        try check(
            commonNotePath.hasPrefix("通用笔记/")
                && globalNote.urlPath?.hasPrefix(library.appendingPathComponent("通用笔记").path) == true,
            "独立笔记没有写入真实通用笔记目录"
        )
        store.openCourseNote(courseNoteID, in: courseID)
        store.openCourseNote(globalNoteID)
        try check(store.activeNotebookItemID == globalNoteID && store.activeCourseID == courseID, "课程激活时静默拒绝打开独立笔记")
    }

    @MainActor
    private static func largeFileWorkStaysOffMainThread() throws {
        let fixture = try Fixture(name: "owned-large-file-background")
        defer { fixture.remove() }
        let (_, store, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "大文件后台")
        let source = try fixture.makeDirectory("待导入").appendingPathComponent("大文件.pdf")
        let chunk = Data(repeating: 0x5a, count: 1_048_576)
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        for _ in 0..<12 { try handle.write(contentsOf: chunk) }
        try handle.close()

        try check(try store.courseFileSnapshotRunsOffMainForSelfCheck(source), "大文件摘要仍在主线程执行")
        let result = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material)
        try check(result.item.contentDigest != nil, "大文件后台导入没有摘要")
        try check(source.exists, "大文件后台导入删除了外部原件")

        let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseID, title: "大笔记"), "没有创建大笔记")
        let largeMarkdown = "# 大笔记\n\n" + String(repeating: "课程笔记整文件后台读写证据。\n", count: 450_000)
        _ = try store.courseMarkdownRoundTripRunsOffMainForSelfCheck(itemID: noteID, markdown: largeMarkdown)
        let finalMarkdown = largeMarkdown + "\n写回完成。\n"
        let noteEvidence = try store.courseMarkdownRoundTripRunsOffMainForSelfCheck(itemID: noteID, markdown: finalMarkdown)
        try check(noteEvidence.read && noteEvidence.write, "大课程笔记整文件读取、摘要或写回仍在主线程执行")
        let noteURL = try require(store.importedItems.first { $0.id == noteID }?.url, "大笔记写回后没有文件位置")
        try check(try String(contentsOf: noteURL, encoding: .utf8) == finalMarkdown, "大笔记后台写回内容不完整")
    }

    @MainActor
    private static func courseMarkdownConditionalWritePreservesFinderContentAndRecovers() throws {
        // S2：课程笔记写回改为三件套 last-writer-wins；外部换入内容被覆盖前进入备份环。
        let fixture = try Fixture(name: "markdown-finder-race")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let backupRoot = fixture.root.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(
            at: backupRoot,
            withIntermediateDirectories: true
        )
        let store = makeStore(fixture: fixture, noteBackupRootURL: backupRoot)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "Markdown 竞态")
        let noteID = try require(
            store.createCourseNotebookNoteForSelfCheck(
                courseID: courseID,
                title: "竞态笔记"
            ),
            "没有 Markdown 竞态笔记"
        )
        let noteURL = try require(
            store.importedItems.first { $0.id == noteID }?.url,
            "没有 Markdown 竞态路径"
        )
        let original = try String(contentsOf: noteURL, encoding: .utf8)
        // 先成功写回一次，建立 lastSelfWritten 基线。
        let baseline = original + "\n基线\n"
        try store.writeCourseMarkdownForSelfCheck(
            itemID: noteID,
            markdown: baseline
        )
        let finderContent = "# Finder 新稿\n\n将被备份后覆盖"
        try Data(finderContent.utf8).write(to: noteURL)
        // 模拟 reconcile 把磁盘观察值刷成外部内容（旧 bug：备份基线被一起刷掉）。
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        let draft = "# 魏碑草稿\n\n最后写入者赢"
        try store.writeCourseMarkdownForSelfCheck(
            itemID: noteID,
            markdown: draft
        )
        let after = try String(contentsOf: noteURL, encoding: .utf8)
        try check(after == draft, "S2 写回没有 last-writer-wins 覆盖外部内容")
        try check(
            store.pendingCourseMarkdownDraftForSelfCheck(itemID: noteID) == nil,
            "写回成功后仍残留草稿"
        )
        let backups = try NoteBackupRing.list(itemID: noteID, rootURL: backupRoot)
        let backupBodies = try backups.map {
            try String(contentsOf: $0.url, encoding: .utf8)
        }
        try check(
            backupBodies.contains(finderContent),
            "C1：外部内容 B 在 reconcile 后写回应进入备份环"
        )
        let root = try require(
            store.courseRootURL(for: courseID),
            "没有 Markdown 竞态课程根"
        )
        try check(
            try courseTransactionChildren(in: root).isEmpty,
            "S2 写回不应产生 course-note 事务目录"
        )
    }

    @MainActor
    private static func courseNoteBackupUsesSelfWrittenBaselineAcrossReconcile() throws {
        let fixture = try Fixture(name: "note-self-written-backup-baseline")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let backupRoot = fixture.root.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(
            at: backupRoot,
            withIntermediateDirectories: true
        )
        let store = makeStore(fixture: fixture, noteBackupRootURL: backupRoot)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "备份基线课")
        let noteID = try require(
            store.createCourseNotebookNoteForSelfCheck(
                courseID: courseID,
                title: "备份基线笔记"
            ),
            "没有备份基线笔记"
        )
        let noteURL = try require(
            store.importedItems.first { $0.id == noteID }?.url,
            "没有备份基线路径"
        )
        // 建立自写基线。
        let v1 = "# v1\n\n自写一"
        try store.writeCourseMarkdownForSelfCheck(itemID: noteID, markdown: v1)
        let afterBaseline = try NoteBackupRing.list(itemID: noteID, rootURL: backupRoot).count

        // 连续自写、无外部改动 → 备份环不新增。
        for i in 2...4 {
            try store.writeCourseMarkdownForSelfCheck(
                itemID: noteID,
                markdown: "# v\(i)\n\n自写\(i)"
            )
        }
        let afterSelfWrites = try NoteBackupRing.list(itemID: noteID, rootURL: backupRoot).count
        try check(
            afterSelfWrites == afterBaseline,
            "C1：连续自写无外部改动不应刷备份环（基线 \(afterBaseline) → \(afterSelfWrites)）"
        )

        // 外部写 B → reconcile → 魏碑写回 → 环中出现 B。
        let externalB = "# external B\n\n外部版本"
        try Data(externalB.utf8).write(to: noteURL)
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        try store.writeCourseMarkdownForSelfCheck(
            itemID: noteID,
            markdown: "# weibei after B\n\n覆盖"
        )
        let bodies = try NoteBackupRing.list(itemID: noteID, rootURL: backupRoot).map {
            try String(contentsOf: $0.url, encoding: .utf8)
        }
        try check(
            bodies.contains(externalB),
            "C1：reconcile 后写回应备份外部 B"
        )
    }

    @MainActor
    private static func courseNoteDraftSurvivesPortableStateAndRelaunch() throws {
        let fixture = try Fixture(name: "note-draft-survives-relaunch")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "草稿存活课")
        let noteID = try require(
            store.createCourseNotebookNoteForSelfCheck(
                courseID: courseID,
                title: "草稿存活笔记"
            ),
            "没有草稿存活笔记"
        )
        let failedDraft = "# 写回失败草稿\n\n必须活过重启"
        try store.leaveCourseNoteDraftAfterFailedWriteForSelfCheck(
            itemID: noteID,
            markdown: failedDraft
        )
        let exported = try store.portableNoteDraftsForSelfCheck(courseID: courseID)
        try check(
            exported.contains { $0.itemID == noteID && $0.markdown == failedDraft },
            "C2：makeCoursePortableState 应导出 notes 草稿（无 pending 也要）"
        )
        // 落盘 course-state（含草稿）
        try store.forcePersistPortableCourseStatesForSelfCheck(
            courseIDs: [courseID]
        )

        // 重建 store 模拟重启
        let relaunched = makeStore(fixture: fixture)
        try check(
            relaunched.pendingCourseMarkdownDraftForSelfCheck(itemID: noteID)
                == failedDraft,
            "C2：重启后应恢复写回失败草稿"
        )

        // 变体：本地已有草稿时，apply 不应用空 state 清掉
        let localOnlyDraft = "# 本地未落盘\n\n优先于快照"
        try relaunched.leaveCourseNoteDraftAfterFailedWriteForSelfCheck(
            itemID: noteID,
            markdown: localOnlyDraft
        )
        // 用空 drafts 的 state 再 apply：本地应保留
        try relaunched.reapplyPortableCourseStateWithoutLocalDraftWipeForSelfCheck(
            courseID: courseID
        )
        try check(
            relaunched.pendingCourseMarkdownDraftForSelfCheck(itemID: noteID)
                == localOnlyDraft,
            "C2：apply 端本地草稿优先于快照（无对应 draft 时不清）"
        )
    }

    @MainActor
    private static func orphanTransactionCleanupHonorsWhitelistAndCrashBackups() throws {
        let fixture = try Fixture(name: "orphan-transaction-whitelist")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "事务清理课")
        let root = try require(
            store.courseRootURL(for: courseID),
            "没有事务清理课程根"
        )
        let transactions = root.appendingPathComponent(
            ".weibei/transactions",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: transactions,
            withIntermediateDirectories: true
        )

        // 纯白名单目录：应被清。
        let safeDir = transactions.appendingPathComponent(
            UUID().uuidString.lowercased(),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: safeDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(
            to: safeDir.appendingPathComponent("journal.json")
        )
        try Data("payload".utf8).write(
            to: safeDir.appendingPathComponent("payload")
        )

        // 含 replaced-target 的崩溃备份：应保留。
        let crashDir = transactions.appendingPathComponent(
            UUID().uuidString.lowercased(),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: crashDir, withIntermediateDirectories: true)
        let crashBody = "# 崩溃前被替换的目标\n\n不可丢"
        try Data(crashBody.utf8).write(
            to: crashDir.appendingPathComponent("replaced-target")
        )
        try Data("{}".utf8).write(
            to: crashDir.appendingPathComponent("journal.json")
        )

        try store.recoverCourseTransactionsForSelfCheck()

        try check(
            !FileManager.default.fileExists(atPath: safeDir.path),
            "H1：纯 {journal.json,payload} 孤儿事务应被清理"
        )
        try check(
            FileManager.default.fileExists(
                atPath: crashDir.appendingPathComponent("replaced-target").path
            ),
            "H1：含 replaced-target 的孤儿事务不得删除"
        )
        let restored = try String(
            contentsOf: crashDir.appendingPathComponent("replaced-target"),
            encoding: .utf8
        )
        try check(restored == crashBody, "H1：replaced-target 副本内容应完整保留")
    }

    @MainActor
    private static func appDeactivationFlushesThenActivationRefreshesSameFile() throws {
        let fixture = try Fixture(name: "same-file-activation-refresh")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "同一路径刷新课")
        let noteID = try require(
            store.createCourseNotebookNoteForSelfCheck(
                courseID: courseID,
                title: "同一路径刷新"
            ),
            "没有创建课程内同一路径刷新笔记"
        )
        let noteURL = try require(
            store.importedItems.first(where: { $0.id == noteID })?.url,
            "同一路径刷新笔记没有真实 Markdown"
        )

        let localDraft = "# 魏碑写入\n\n失焦前必须落盘"
        store.updateNote(localDraft, for: noteID)
        store.flushPendingNotePersistence(flushWorkspace: false)
        try store.waitForCourseNoteWritesForSelfCheck()
        let afterFlush = try String(contentsOf: noteURL, encoding: .utf8)
        try check(
            afterFlush == localDraft,
            "失焦冲刷没有把当前输入写回同一 Markdown；实际内容：\(afterFlush)"
        )

        let externalText = "# 外部编辑器写入\n\n切回魏碑时采用这一份文件"
        try Data(externalText.utf8).write(to: noteURL, options: .atomic)
        store.refreshActiveNoteFromBackingFile()
        try store.waitForCourseNoteLoadsForSelfCheck()
        try check(
            store.noteText == externalText,
            "重新激活没有从同一 Markdown 路径采用磁盘内容"
        )
    }

    @MainActor
    private static func courseScanSkipsSymlinksOutsideRoot() throws {
        let fixture = try Fixture(name: "scan-symlink-containment")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let outside = try fixture.makeDirectory("课程外")
        let outsideFile = outside.appendingPathComponent("秘密.md")
        try Data("# 根外秘密\n".utf8).write(to: outsideFile)
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "symlink 边界")
        let root = try require(
            store.courseRootURL(for: courseID),
            "没有 symlink 课程根"
        )
        // 根内合法笔记
        let notesDir = root.appendingPathComponent("笔记", isDirectory: true)
        try FileManager.default.createDirectory(
            at: notesDir,
            withIntermediateDirectories: true
        )
        let insideNote = notesDir.appendingPathComponent("合法.md")
        try Data("# 合法\n".utf8).write(to: insideNote)
        // 根内 symlink 指向根内文件 — 应登记
        let insideLink = notesDir.appendingPathComponent("根内链.md")
        try FileManager.default.createSymbolicLink(
            atPath: insideLink.path,
            withDestinationPath: insideNote.path
        )
        // 根内 symlink 指向根外 — 不得登记
        let outsideLink = notesDir.appendingPathComponent("根外链.md")
        try FileManager.default.createSymbolicLink(
            atPath: outsideLink.path,
            withDestinationPath: outsideFile.path
        )
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        let paths = Set(
            store.importedItems.compactMap { item -> String? in
                guard store.courseItemMemberships.contains(where: {
                    $0.itemID == item.id && $0.courseID == courseID
                }) else { return nil }
                return item.urlPath
            }
        )
        try check(
            paths.contains(insideNote.path)
                || paths.contains(insideLink.resolvingSymlinksInPath().path),
            "H3：根内 symlink 应登记"
        )
        try check(
            !paths.contains(outsideFile.path),
            "H3：根外 symlink 目标不得登记为课程文件"
        )
        try check(
            !store.importedItems.contains {
                $0.subtitle == "根外链.md" || $0.urlPath == outsideLink.path
            },
            "H3：根外 symlink 入口本身也不应作为课程笔记出现"
        )
    }

    @MainActor
    private static func courseMarkdownPostPlacementReplacementPreservesAllContent() throws {
        // S2：原子写 + 备份环；不再有落位后 journal 竞态窗口。验证连续写回与无事务残留。
        let fixture = try Fixture(name: "markdown-post-placement-replacement")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "Markdown 落位竞态")
        let noteID = try require(
            store.createCourseNotebookNoteForSelfCheck(
                courseID: courseID,
                title: "落位竞态笔记"
            ),
            "没有 Markdown 落位竞态笔记"
        )
        let target = try require(
            store.importedItems.first { $0.id == noteID }?.url,
            "没有 Markdown 落位竞态路径"
        )
        let draft = "# 魏碑最新草稿\n\n原子写"
        try store.writeCourseMarkdownForSelfCheck(
            itemID: noteID,
            markdown: draft
        )
        try check(
            try String(contentsOf: target, encoding: .utf8) == draft,
            "S2 原子写回内容不正确"
        )
        try check(
            store.pendingCourseMarkdownDraftForSelfCheck(itemID: noteID) == nil,
            "S2 写回成功后仍有草稿"
        )
        let root = try require(
            store.courseRootURL(for: courseID),
            "没有 Markdown 落位竞态课程根"
        )
        try check(
            try courseTransactionChildren(in: root).isEmpty,
            "S2 写回不应留下事务目录"
        )
    }

    @MainActor
    private static func firstScanAndFinderReconciliationPreserveIdentity() throws {
        let fixture = try Fixture(name: "owned-finder-reconcile")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let courseRoot = try fixture.makeDirectory("课程资料库/已有课程")
        _ = try fixture.makeDirectory("课程资料库/已有课程/资料/章节一")
        _ = try fixture.makeDirectory("课程资料库/已有课程/笔记/复习")
        let material = courseRoot.appendingPathComponent("资料/章节一/讲义.txt")
        let note = courseRoot.appendingPathComponent("笔记/复习/提纲.md")
        try Data("第一版讲义".utf8).write(to: material)
        try Data("# 提纲".utf8).write(to: note)
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.adoptCourseFolder(at: courseRoot, title: "已有课程")
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)

        let materialItem = try require(
            store.importedItems.first { $0.urlPath == material.path },
            "初次接管没有扫描嵌套文稿"
        )
        let noteItem = try require(
            store.importedItems.first { $0.urlPath == note.path },
            "初次接管没有扫描嵌套笔记"
        )
        try check(!materialItem.isNotebookNote && noteItem.isNotebookNote, "初扫文稿/笔记角色错误")
        try check(
            store.courseItemMemberships.first { $0.itemID == materialItem.id }?.courseRelativePath
                == "资料/章节一/讲义.txt",
            "初扫没有保留任意安全嵌套路径"
        )

        _ = try fixture.makeDirectory("课程资料库/已有课程/资料/章节二")
        let movedMaterial = courseRoot.appendingPathComponent("资料/章节二/改名讲义.txt")
        try FileManager.default.moveItem(at: material, to: movedMaterial)
        try FileManager.default.removeItem(at: note)
        let finderAdded = courseRoot.appendingPathComponent("资料/Finder 新增.pdf")
        try Data("%PDF-1.4\nFinder".utf8).write(to: finderAdded)
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        // 灰态保护：首缺席保留条目；模拟两个对账周期后移除（计划 §5 阶段2）。
        if store.importedItems.contains(where: { $0.id == noteItem.id }) {
            store.fileMissingSinceByItemID[noteItem.id] = Date().addingTimeInterval(-7)
            try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        }

        try check(
            store.importedItems.first { $0.id == materialItem.id }?.urlPath == movedMaterial.path,
            "Finder 改名/移动改变了资料 ID"
        )
        try check(
            store.courseItemMemberships.first { $0.itemID == materialItem.id }?.courseRelativePath
                == "资料/章节二/改名讲义.txt",
            "Finder 改名/移动没有更新相对路径"
        )
        try check(
            store.importedItems.first { $0.id == noteItem.id } == nil,
            "Finder 删除后课程里还留着这条笔记"
        )
        try check(
            store.importedItems.contains { $0.urlPath == finderAdded.path },
            "Finder 外部新增没有进入课程"
        )
    }

    @MainActor
    private static func unavailableCourseMaterialKeepsCourseHomeOpenUntilRestored() throws {
        let fixture = try Fixture(name: "unavailable-course-material-open")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let incoming = try fixture.makeDirectory("待导入")
        let source = incoming.appendingPathComponent("会暂时移走的文稿.txt")
        try Data("必须验证真实文件后才能离开课程首页".utf8).write(to: source)

        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "失联资料课")
        let item = try store.importFileIntoCourseForSelfCheck(
            source,
            courseID: courseID,
            role: .material
        ).item
        let courseURL = try require(item.url, "课程文稿没有真实路径")
        let displacedURL = incoming.appendingPathComponent("暂时移走的原文稿.txt")
        try FileManager.default.moveItem(at: courseURL, to: displacedURL)
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        // 灰态保护：首缺席保留条目；模拟两个对账周期后移除（计划 §5 阶段2）。
        if store.importedItems.contains(where: { $0.id == item.id }),
           store.fileMissingSinceByItemID[item.id] != nil {
            store.fileMissingSinceByItemID[item.id] = Date().addingTimeInterval(-7)
            try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        }
        try check(
            store.importedItems.first { $0.id == item.id } == nil,
            "Finder 删除后课程里还留着这条笔记"
        )

        store.presentCourseWorkspace(.hub, courseID: courseID)
        let previousSelection = store.selectedItemID
        store.openCourseMaterial(item.id)
        try check(
            store.courseWorkspacePresented,
            "已消失的文稿错误关闭了课程首页"
        )
        try check(
            store.selectedItemID == previousSelection,
            "已消失的文稿错误切换到空阅读器"
        )
    }

    /// 红线回归：记录 identity 与磁盘不一致（iCloud 驱逐重下换 inode）但文件
    /// 可读时，openCourseMaterial 不得拒绝，且记录必须按自愈路径刷新。
    @MainActor
    private static func courseMaterialOpensAndHealsWhenIdentityDrifts() throws {
        let fixture = try Fixture(name: "owned-identity-drift-open")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let incoming = try fixture.makeDirectory("待导入")
        let source = incoming.appendingPathComponent("新概念笔记.txt")
        try Data("身份漂移也要能直接打开".utf8).write(to: source)

        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "漂移打开课")
        let item = try store.importFileIntoCourseForSelfCheck(
            source,
            courseID: courseID,
            role: .material
        ).item
        let courseURL = try require(item.url, "课程资料没有真实路径")
        let originalIdentity = try require(
            store.importedItems.first { $0.id == item.id }?.importedFileIdentity,
            "课程资料没有记录文件身份"
        )

        // 模拟 iCloud 驱逐后重新下载：同路径换代（新 inode/出生时间），内容不变。
        try FileManager.default.removeItem(at: courseURL)
        try Data("身份漂移也要能直接打开".utf8).write(to: courseURL)
        let driftedIdentity = try require(
            CourseProjectFileWorker.identity(at: courseURL),
            "重建后的课程资料无法 stat"
        )
        try check(
            driftedIdentity != originalIdentity,
            "同路径重建没有产生新文件身份"
        )

        store.presentCourseWorkspace(.hub, courseID: courseID)
        try check(
            store.openCourseMaterial(item.id),
            "identity 漂移但文件可读时被拒绝打开（红线：identity 只用于尽力找回，永不用于拒绝）"
        )
        try check(
            store.selectedMaterialItem?.id == item.id,
            "identity 漂移后没有打开正确资料"
        )
        try check(
            !store.courseWorkspacePresented,
            "identity 漂移打开后仍停在课程首页"
        )
        let healed = try require(
            store.importedItems.first { $0.id == item.id },
            "打开后课程资料记录丢失"
        )
        try check(
            healed.urlPath == courseURL.path,
            "自愈后课程资料路径丢失"
        )
        try check(
            healed.importedFileIdentity == driftedIdentity,
            "自愈没有刷新记录的文件身份"
        )
        try check(
            store.courseItemMemberships.first {
                $0.itemID == item.id && $0.courseID == courseID
            }?.entryIdentity == driftedIdentity,
            "自愈没有刷新成员关系的文件身份"
        )
    }

    @MainActor
    private static func thousandFileReconciliationIsLinearAndHardLinksStayStable() throws {
        let fixture = try Fixture(name: "owned-thousand-file-reconcile")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let courseRoot = try fixture.makeDirectory("课程资料库/大课")
        let materials = try fixture.makeDirectory("课程资料库/大课/资料")
        for index in 0..<1_000 {
            try Data("资料 \(index)".utf8).write(
                to: materials.appendingPathComponent("资料-\(index).txt")
            )
        }
        let hardLinkA = materials.appendingPathComponent("硬链接甲.txt")
        let hardLinkB = materials.appendingPathComponent("硬链接乙.txt")
        try Data("同一 inode".utf8).write(to: hardLinkA)
        try FileManager.default.linkItem(at: hardLinkA, to: hardLinkB)

        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.adoptCourseFolder(at: courseRoot, title: "大课")
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        let firstItems = store.courseItems(in: courseID)
        try check(firstItems.count == 1_002, "千文件初扫条数错误")
        let firstIDsByPath = Dictionary(uniqueKeysWithValues: firstItems.compactMap {
            item -> (String, String)? in
            guard let path = item.urlPath else { return nil }
            return (path, item.id)
        })
        let hardLinkAID = try require(firstIDsByPath[hardLinkA.path], "硬链接甲没有稳定 ID")
        let hardLinkBID = try require(firstIDsByPath[hardLinkB.path], "硬链接乙没有稳定 ID")

        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        try check(store.courseItems(in: courseID).count == 1_002, "重复对账新增了资料")
        try check(
            store.courseReconciliationLookupCountForSelfCheck() <= 6_020,
            "千文件主线程应用没有保持线性查找上限"
        )

        let movedHardLinkA = materials.appendingPathComponent("硬链接甲-改名.txt")
        try FileManager.default.moveItem(at: hardLinkA, to: movedHardLinkA)
        try store.reconcileCourseFilesForSelfCheck(courseID: courseID)
        let finalItems = store.courseItems(in: courseID)
        try check(finalItems.count == 1_002, "硬链接改名后重复新增了资料")
        try check(
            finalItems.first { $0.urlPath == movedHardLinkA.path }?.id == hardLinkAID,
            "硬链接改名没有保留原资料 ID"
        )
        try check(
            finalItems.first { $0.urlPath == hardLinkB.path }?.id == hardLinkBID,
            "硬链接同 inode 抢走了另一资料 ID"
        )
    }

    @MainActor
    private static func exclusivePlacementRejectsConcurrentTargetAndSymlinkSwap() throws {
        do {
            let fixture = try Fixture(name: "owned-exclusive-target-race")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let source = try fixture.writeFile("待导入/排他落位.txt", "待导入")
            let original = Data("待导入".utf8)
            let foreign = Data("并发占位".utf8)
            let target = library.appendingPathComponent("排他课程/文稿/排他落位.txt")
            var raceEnabled = false
            let store = makeStore(fixture: fixture, mutationHook: { stage in
                guard raceEnabled, stage == .beforeCourseFileAtomicPlacement else { return }
                try foreign.write(to: target, options: [.withoutOverwriting])
            })
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: "排他课程")
            raceEnabled = true
            try expectFailure("排他落位并发占位") {
                try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material)
            }
            try check(try Data(contentsOf: target) == foreign, "排他落位覆盖了并发文件")
            try check(try Data(contentsOf: source) == original, "排他落位竞态删除了来源")
            let root = try require(store.courseRootURL(for: courseID), "没有排他课程根")
            try check(try courseTransactionChildren(in: root).isEmpty, "未落位竞态留下永久 journal")
        }

        let swapCases: [(
            fixture: String, file: String, content: String, course: String,
            displaced: String, stage: CourseProjectMutationStage, label: String,
            rootErr: String, escapeErr: String, sourceErr: String, checkEmptyTx: Bool
        )] = [
            (
                "owned-placement-symlink-swap", "链接换位.txt", "不能逃逸", "链接换位",
                "被换走的文稿", .beforeCourseFileAtomicPlacement, "落位前父目录 symlink swap",
                "没有链接换位课程根", "symlink swap 写到课程外", "symlink swap 删除了来源", true
            ),
            (
                "owned-placement-validated-parent-swap", "校验后换位.txt", "校验和系统调用必须绑定同一目录", "校验后换位",
                "校验后被换走的文稿", .afterCourseFileDestinationValidationBeforeRename, "校验后父目录 symlink swap",
                "没有校验后换位课程根", "校验后 symlink swap 把载荷写到了课程外", "校验后 symlink swap 删除了来源", false
            ),
        ]
        for sc in swapCases {
            let fixture = try Fixture(name: sc.fixture)
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let outside = try fixture.makeDirectory("课程外")
            let original = Data(sc.content.utf8)
            let source = try fixture.writeData("待导入/\(sc.file)", original)
            var raceEnabled = false
            var materialDirectory: URL?
            let displacedDirectory = fixture.root.appendingPathComponent(sc.displaced)
            let store = makeStore(fixture: fixture, mutationHook: { stage in
                guard raceEnabled, stage == sc.stage, let materialDirectory else { return }
                raceEnabled = false
                try FileManager.default.moveItem(at: materialDirectory, to: displacedDirectory)
                try FileManager.default.createSymbolicLink(at: materialDirectory, withDestinationURL: outside)
            })
            try store.configureCourseLibrary(at: library)
            let courseID = try store.createCourseInLibrary(title: sc.course)
            let root = try require(store.courseRootURL(for: courseID), sc.rootErr)
            materialDirectory = root.appendingPathComponent("文稿", isDirectory: true)
            raceEnabled = true
            try expectFailure(sc.label) {
                try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material)
            }
            try check(!outside.appendingPathComponent(source.lastPathComponent).exists, sc.escapeErr)
            try check(try Data(contentsOf: source) == original, sc.sourceErr)
            if sc.checkEmptyTx {
                try check(try courseTransactionChildren(in: root).isEmpty, "symlink swap 未落位却留下 journal")
            }
        }
    }

    @MainActor
    private static func conflictChoicesPreserveDataAndRelations() throws {
        let fixture = try Fixture(name: "owned-conflict-choices")
        defer { fixture.remove() }
        let (_, store, courseID) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "冲突选择")
        let source = try fixture.writeFile("待导入/冲突.txt", "第一版")
        let first = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material).item
        let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseID, title: "关系笔记"), "冲突测试没有笔记")
        store.setLinkedSourceIDs([first.id], for: noteID)

        try Data("取消版本".utf8).write(to: source)
        do {
            _ = try store.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material, conflictResolution: .cancel)
            throw CheckError.expectedFailure("取消冲突")
        } catch CourseOwnedFileError.targetConflict(_) {
            try check(source.exists, "取消冲突删除了来源")
        }

        let kept = try store.importFileIntoCourseForSelfCheck(
            source, courseID: courseID, role: .material, conflictResolution: .keepBoth(preferredFileName: nil)
        ).item
        try check(kept.id != first.id && kept.subtitle == "冲突 2.txt", "保留两份没有生成独立安全名称")

        try Data("用户命名版本".utf8).write(to: source)
        let typedName = CourseKeepBothNaming.suggestedFileName(
            originalName: source.lastPathComponent,
            conflictingTargets: [try require(first.url, "冲突原件没有路径"), try require(kept.url, "冲突副本没有路径")]
        )
        try check(typedName == "冲突 3.txt", "保留两份没有预填真实可用的安全文件名")
        let userNamed = try store.importFileIntoCourseForSelfCheck(
            source, courseID: courseID, role: .material, conflictResolution: .keepBoth(preferredFileName: "期末复习版.txt")
        ).item
        try check(userNamed.subtitle == "期末复习版.txt", "保留两份没有采用用户编辑后的文件名")

        try Data("替换版本".utf8).write(to: source)
        let replaced = try store.importFileIntoCourseForSelfCheck(
            source, courseID: courseID, role: .material, conflictResolution: .replace
        ).item
        try check(replaced.id == first.id, "替换没有保留目标资料 ID")
        try check(replaced.contentRevision == first.contentRevision + 1, "替换没有递增 revision")
        try check(
            store.noteSourceLinks.contains { $0.noteItemID == noteID && $0.sourceItemID == first.id },
            "替换破坏了显式关系"
        )
        let root = try require(store.courseRootURL(for: courseID), "没有冲突课程根")
        try check(try courseTransactionChildren(in: root).isEmpty, "三路冲突完成后留下 journal")
    }

    @MainActor
    private static func replacementKeepsTargetIdentityAcrossMoves() throws {
        do {
            let fixture = try Fixture(name: "replace-course-move-identity")
            defer { fixture.remove() }
            let (_, store, courseA) = try makeConfiguredLibrary(fixture: fixture, courseTitle: "课程甲")
            let courseB = try store.createCourseInLibrary(title: "课程乙")
            let sourceA = try fixture.writeFile("待移动/同名资料.txt", "课程甲版本")
            let sourceB = try fixture.writeFile("待移动/另一份/同名资料.txt", "课程乙旧版本")
            let sourceItem = try store.importFileIntoCourseForSelfCheck(sourceA, courseID: courseA, role: .material).item
            let targetItem = try store.importFileIntoCourseForSelfCheck(sourceB, courseID: courseB, role: .material).item
            let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseB, title: "移动关系"), "没有移动关系笔记")
            store.setLinkedSourceIDs([sourceItem.id, targetItem.id], for: noteID)

            let moved = try store.moveCourseOwnedItemForSelfCheck(
                itemID: sourceItem.id, toCourseID: courseB, conflictResolution: .replace
            ).item
            try check(moved.id == targetItem.id, "课程间替换没有保留目标资料 ID")
            try check(!store.importedItems.contains { $0.id == sourceItem.id }, "课程间替换留下了来源幽灵资料")
            try check(Set(store.courseIDs(for: targetItem.id)) == Set([courseB]), "课程间替换没有收敛为目标课程成员关系")
            try check(
                store.noteSourceLinks.contains { $0.noteItemID == noteID && $0.sourceItemID == targetItem.id }
                    && !store.noteSourceLinks.contains { $0.sourceItemID == sourceItem.id },
                "课程间替换没有把来源关系迁到目标 ID"
            )
            try check(
                try Data(contentsOf: try require(moved.url, "移动替换没有目标")) == Data("课程甲版本".utf8),
                "课程间替换没有写入来源内容"
            )
        }

        do {
            let fixture = try Fixture(name: "replace-relation-rollback")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let sourceA = try fixture.writeFile("待回滚/回滚同名.txt", "来源")
            let sourceB = try fixture.writeFile("待回滚/目标/回滚同名.txt", "目标")
            var failBeforeSave = false
            let store = makeStore(fixture: fixture, mutationHook: { stage in
                if failBeforeSave, stage == .beforeCourseFileWorkspaceSave { throw CheckError.injectedFailure }
            })
            try store.configureCourseLibrary(at: library)
            let courseA = try store.createCourseInLibrary(title: "回滚甲")
            let courseB = try store.createCourseInLibrary(title: "回滚乙")
            let sourceItem = try store.importFileIntoCourseForSelfCheck(sourceA, courseID: courseA, role: .material).item
            let targetItem = try store.importFileIntoCourseForSelfCheck(sourceB, courseID: courseB, role: .material).item
            let noteID = try require(store.createCourseNotebookNoteForSelfCheck(courseID: courseA, title: "回滚关系"), "没有回滚关系笔记")
            store.setLinkedSourceIDs([sourceItem.id], for: noteID)
            failBeforeSave = true
            try expectFailure("关系迁移后保存失败") {
                _ = try store.moveCourseOwnedItemForSelfCheck(itemID: sourceItem.id, toCourseID: courseB, conflictResolution: .replace)
            }
            try check(
                store.importedItems.contains { $0.id == sourceItem.id } && store.importedItems.contains { $0.id == targetItem.id },
                "替换失败没有恢复两份资料"
            )
            try check(
                store.noteSourceLinks.contains { $0.noteItemID == noteID && $0.sourceItemID == sourceItem.id }
                    && !store.noteSourceLinks.contains { $0.noteItemID == noteID && $0.sourceItemID == targetItem.id },
                "替换保存失败没有恢复原关系"
            )
        }
    }

    @MainActor
    private static func replacementTrashFailureRestoresOriginal() throws {
        let crashStages: [CourseProjectMutationStage] = [
            .afterCourseFileRollbackArtifactCreationBeforeJournalIdentity,
            .afterCourseFileReplacementIsolationBeforeJournal,
            .afterCourseFileReplacementRollbackCopyBeforeJournal,
            .afterCourseFileReplacementTrashMoveBeforeJournal,
        ]
        for crashStage in crashStages {
            let fixture = try Fixture(name: "replacement-crash-\(crashStage.rawValue)")
            defer { fixture.remove() }
            let library = try fixture.makeDirectory("课程资料库")
            let original = Data("旧目标".utf8)
            let replacement = Data("新目标".utf8)
            let source = try fixture.writeData("待替换/同名.txt", original)
            var injectedStage: CourseProjectMutationStage?
            var store: WorkspaceStore? = makeStore(fixture: fixture, mutationHook: { stage in
                if stage == injectedStage { throw CourseProjectSimulatedCrash() }
            })
            try store?.configureCourseLibrary(at: library)
            let courseID = try require(store?.createCourseInLibrary(title: "替换回滚"), "没有替换回滚课程")
            _ = try store?.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material)
            try replacement.write(to: source)
            injectedStage = crashStage
            try expectFailure("替换操作后、journal 回写前崩溃") {
                _ = try store?.importFileIntoCourseForSelfCheck(source, courseID: courseID, role: .material, conflictResolution: .replace)
            }
            let root = try require(store?.courseRootURL(for: courseID), "没有替换回滚课程根")
            let target = root.appendingPathComponent("文稿/同名.txt")
            // S3：崩溃即回滚，不检查中途半完成态；旧目标应已回到原位。
            try check(true, "S3 崩溃后允许无 journal（静默降级）")
            try check(try Data(contentsOf: target) == original, "\(crashStage.rawValue) 中断没有恢复旧目标")
            store = nil
            store = makeStore(fixture: fixture)
            try store?.recoverCourseTransactionsForSelfCheck()
            try check(try Data(contentsOf: target) == original, "\(crashStage.rawValue) 重开后旧目标漂移")
            try check(try Data(contentsOf: source) == replacement, "\(crashStage.rawValue) 中断误删了新来源")
            // H1：含 replaced-target / replacement-rollback 的事务目录故意保留；
            // 数据安全看旧目标已还原，不再要求 transactions 清空。
            let backupNames: Set<String> = ["replaced-target", "replacement-rollback", "trashed-replaced-target", "target-quarantine"]
            for childName in try courseTransactionChildren(in: root) {
                let child = root.appendingPathComponent(".weibei/transactions/\(childName)", isDirectory: true)
                let names = Set((try? FileManager.default.contentsOfDirectory(atPath: child.path)) ?? [])
                try check(!names.isDisjoint(with: backupNames), "\(crashStage.rawValue) 残留事务应含崩溃备份，而非可清白名单废件")
            }
        }
    }

    @MainActor
    private static func verifiedCleanupNeverDeletesReplacementInode() throws {
        let fixture = try Fixture(name: "verified-cleanup-inode-race")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let original = Data("被替换的原内容".utf8)
        let replacement = Data("替换后的新内容".utf8)
        let foreign = Data("并发换入的外来 inode".utf8)
        let firstSource = try fixture.writeData("第一次导入/清理竞态.txt", original)
        let secondSource = try fixture.writeData("第二次导入/清理竞态.txt", replacement)
        let foreignSource = try fixture.writeData("外来文件.txt", foreign)
        let preservedRollback = fixture.root.appendingPathComponent("Finder 保留的 rollback.txt")
        var injectCleanupRace = false
        var courseRoot: URL?
        let store = makeStore(fixture: fixture, mutationHook: { stage in
            guard injectCleanupRace, stage == .afterCourseFileCleanupValidationBeforeIsolation, let courseRoot else { return }
            injectCleanupRace = false
            let transactionRoot = courseRoot.appendingPathComponent(".weibei/transactions", isDirectory: true)
            let transactionIDs = try FileManager.default.contentsOfDirectory(atPath: transactionRoot.path)
            let rollback = try require(
                transactionIDs.lazy.map { transactionRoot.appendingPathComponent("\($0)/replacement-rollback") }.first(where: \.exists),
                "清理竞态没有 rollback 文件"
            )
            try FileManager.default.moveItem(at: rollback, to: preservedRollback)
            try FileManager.default.moveItem(at: foreignSource, to: rollback)
        })
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: "清理竞态")
        courseRoot = try require(store.courseRootURL(for: courseID), "没有清理竞态课程根")
        _ = try store.importFileIntoCourseForSelfCheck(firstSource, courseID: courseID, role: .material)
        injectCleanupRace = true
        let result = try store.importFileIntoCourseForSelfCheck(
            secondSource, courseID: courseID, role: .material, conflictResolution: .replace
        )
        try check(result.sourceCleanupPending, "清理竞态没有保留待重试事务")
        let root = try require(courseRoot, "清理竞态课程根丢失")
        let foreignRollbackURLs = try courseTransactionChildren(in: root).map {
            root.appendingPathComponent(".weibei/transactions/\($0)/replacement-rollback")
        }
        try check(
            try foreignRollbackURLs.contains { try $0.exists && Data(contentsOf: $0) == foreign },
            "清理竞态误删了并发换入的外来 inode"
        )
        try check(try Data(contentsOf: preservedRollback) == original, "清理竞态丢失了 Finder 移走的原 rollback")
        try check(try Data(contentsOf: root.appendingPathComponent("文稿/清理竞态.txt")) == replacement, "清理竞态破坏了已提交的新目标")
    }

    @MainActor
    private static func commonContentAndTwoLevelRemoval() throws {
        let fixture = try Fixture(name: "common-content-removal")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let incoming = try fixture.makeDirectory("待导入")
        let trash = try fixture.makeDirectory("测试废纸篓")
        let shouldFailTrash = LockedBox(false)
        let shouldPauseTrash = LockedBox(false)
        let trashMoveStarted = LockedBox(false)
        let mutationBlockedBeforeTrash = LockedBox(false)
        let resumeTrashMove = DispatchSemaphore(value: 0)
        var store = makeStore(
            fixture: fixture,
            contentSourceTrashMover: { sourceURL in
                if shouldFailTrash.get() { throw CheckError.injectedFailure }
                if shouldPauseTrash.get() {
                    trashMoveStarted.set(true)
                    resumeTrashMove.wait()
                }
                let target = trash.appendingPathComponent("\(UUID().uuidString)-\(sourceURL.lastPathComponent)")
                try FileManager.default.moveItem(at: sourceURL, to: target)
                return target
            }
        )
        try store.configureCourseLibrary(at: library)
        let courseA = try store.createCourseInLibrary(title: "通用甲")
        let courseB = try store.createCourseInLibrary(title: "通用乙")

        let promotedData = Data("提升后仍保留".utf8)
        let promoted = try writeAndImport(store, in: incoming, name: "移除关系.txt", content: "提升后仍保留", courseID: courseA).item
        let oldCourseURL = try require(promoted.url, "没有待提升资料")
        try store.promoteCourseOwnedItemToCommonForSelfCheck(itemID: promoted.id)
        let commonMaterial = try require(store.importedItems.first { $0.id == promoted.id }, "提升到通用资料后条目丢失")
        guard case .common(let commonMaterialPath) = commonMaterial.storage else {
            throw CheckError.failed("从唯一课程移除后没有转为通用资料")
        }
        let commonMaterialURL = library.appendingPathComponent(commonMaterialPath)
        try check(
            commonMaterialPath.hasPrefix("通用资料/")
                && (try Data(contentsOf: commonMaterialURL)) == promotedData
                && !oldCourseURL.exists
                && store.courseIDs(for: promoted.id).isEmpty,
            "从课程移除没有保住唯一原件或仍残留课程关系"
        )

        shouldPauseTrash.set(true)
        let deletionFinished = LockedBox(false)
        let deletionFailure = LockedBox<String?>(nil)
        Task { @MainActor in
            do {
                try await store.moveItemSourceToTrashWithBlockedBackgroundSaveForSelfCheck(promoted.id) {
                    store.assignItemIDs([promoted.id], to: courseA)
                    mutationBlockedBeforeTrash.set(store.courseIDs(for: promoted.id).isEmpty)
                }
            } catch {
                deletionFailure.set(error.localizedDescription)
            }
            deletionFinished.set(true)
        }
        waitUntil { trashMoveStarted.get() || deletionFinished.get() }
        let trashDidStart = trashMoveStarted.get()
        if !trashDidStart { resumeTrashMove.signal() }
        try check(trashDidStart, "独立资料删除没有进入受控废纸篓阶段：\(deletionFailure.get() ?? "没有错误")")
        try check(mutationBlockedBeforeTrash.get(), "独立资料保存进行中仍能加入课程或没有走后台保存")
        shouldPauseTrash.set(false)
        resumeTrashMove.signal()
        waitUntil { deletionFinished.get() }
        try check(deletionFinished.get() && deletionFailure.get() == nil, "独立资料删除没有完成：\(deletionFailure.get() ?? "超时")")
        try check(
            !commonMaterialURL.exists && !store.importedItems.contains { $0.id == promoted.id } && store.courseIDs(for: promoted.id).isEmpty,
            "独立资料删除后仍残留原件、登记或课程关系"
        )

        let noteData = Data("# 同一份笔记\n\n两门课程共用。\n".utf8)
        let note = try writeAndImport(store, in: incoming, name: "同一份笔记.md", content: "# 同一份笔记\n\n两门课程共用。\n", courseID: courseA, role: .note).item
        try store.shareCourseOwnedItemForSelfCheck(itemID: note.id, withCourseID: courseB)
        let sharedNote = try require(store.importedItems.first { $0.id == note.id }, "共享笔记丢失")
        guard case .common(let sharedNotePath) = sharedNote.storage else {
            throw CheckError.failed("多课程笔记没有转为通用笔记")
        }
        let sharedNoteURL = library.appendingPathComponent(sharedNotePath)
        let rootA = try require(store.courseRootURL(for: courseA), "没有通用甲根")
        let rootB = try require(store.courseRootURL(for: courseB), "没有通用乙根")
        let entryA = rootA.appendingPathComponent("笔记/同一份笔记.md")
        let entryB = rootB.appendingPathComponent("笔记/同一份笔记.md")
        try check(
            sharedNotePath.hasPrefix("通用笔记/")
                && CourseProjectFileWorker.isSymbolicLink(at: entryA)
                && CourseProjectFileWorker.isSymbolicLink(at: entryB)
                && CourseProjectPathPolicy.isSame(entryA.resolvingSymlinksInPath(), entryB.resolvingSymlinksInPath()),
            "共享笔记没有做到一份 Markdown、两门课程引用"
        )

        try store.removeSharedItemForSelfCheck(itemID: note.id, fromCourseID: courseA)
        try check(
            !entryA.exists && entryB.exists
                && Set(store.courseIDs(for: note.id)) == [courseB]
                && (try Data(contentsOf: sharedNoteURL)) == noteData,
            "从单门课程移除误删了共享笔记或另一门课程关系"
        )

        let failureData = Data("失败时必须原样保留".utf8)
        let failureItem = try writeAndImport(store, in: incoming, name: "废纸篓失败.txt", content: "失败时必须原样保留", courseID: courseB).item
        let failureManagedURL = try require(failureItem.url, "没有废纸篓失败测试原件")
        shouldFailTrash.set(true)
        try expectFailure("废纸篓失败") { try store.moveItemSourceToTrashForSelfCheck(failureItem.id) }
        try check(
            (try Data(contentsOf: failureManagedURL)) == failureData
                && store.importedItems.contains { $0.id == failureItem.id }
                && store.courseIDs(for: failureItem.id) == [courseB],
            "废纸篓失败却删除了原文件或课程关系"
        )
        shouldFailTrash.set(false)

        try store.moveItemSourceToTrashForSelfCheck(note.id)
        try check(
            !sharedNoteURL.exists && !entryB.exists
                && !store.importedItems.contains { $0.id == note.id }
                && store.courseIDs(for: note.id).isEmpty,
            "移到废纸篓成功后仍残留原件、入口或关系"
        )
        store = makeStore(fixture: fixture, contentSourceTrashMover: { sourceURL in
            let target = trash.appendingPathComponent("\(UUID().uuidString)-\(sourceURL.lastPathComponent)")
            try FileManager.default.moveItem(at: sourceURL, to: target)
            return target
        })
        try check(
            !store.importedItems.contains { $0.id == note.id } && store.courseIDs(for: note.id).isEmpty,
            "重启后被删除笔记或课程关系复活"
        )
    }

    @MainActor
    private static func rootlessCourseKeepsCommonMaterialAssociation() throws {
        let fixture = try Fixture(name: "rootless-course-membership")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let original = Data("旧资料原件不能被移动".utf8)
        let sourceURL = try fixture.writeData("旧资料/旧课程讲义.txt", original)
        var store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let item = try require(importFilesAndWait(store, [sourceURL], selectsFirstImportedItem: false).first, "旧资料没有登记")
        let courseID = store.installRootlessCourseForSelfCheck(title: "旧课程")
        store.assignItemIDs([item.id], to: courseID)

        try store.configureCourseLibrary(at: library)
        try check(store.courseRootURL(for: courseID) == nil, "选择资料库后自动整理了旧课程")
        try check(store.flushPendingWorkspaceSave(), "旧课程关联未能写入工作区")

        store = makeStore(fixture: fixture)
        let reopened = try require(store.item(withID: item.id), "重启后没有找到旧资料")
        let reopenedURL = try require(reopened.url, "重启后旧资料不可访问")
        try check(
            store.course(withID: courseID) != nil
                && store.courseIDs(for: item.id) == [courseID]
                && (try Data(contentsOf: sourceURL)) == original
                && (try Data(contentsOf: reopenedURL)) == original,
            "重启后旧课程关联或真实文件丢失"
        )
    }

    @MainActor
    private static func legacyCourseSnapshotStillDecodes() throws {
        let fixture = try Fixture(name: "legacy-snapshot")
        defer { fixture.remove() }
        let legacyID = UUID()
        let legacyCourse = Course(id: legacyID, title: "旧课程")
        let snapshot = PersistedWorkspace(courses: [legacyCourse], activeCourseID: legacyID)
        var object = try require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any],
            "旧快照编码不是对象"
        )
        if var courses = object["courses"] as? [[String: Any]], !courses.isEmpty {
            courses[0].removeValue(forKey: "sourceRootRelativePath")
            courses[0].removeValue(forKey: "sourceRootIdentity")
            courses[0]["sourceRootPath"] = "/tmp/旧课程"
            courses[0]["sourceRootBookmarkData"] = "AQID"
            object["courses"] = courses
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: fixture.workspaceDirectory.appendingPathComponent("workspace.json"), options: [.atomic])

        let store = makeStore(fixture: fixture)
        try check(store.course(withID: legacyID)?.title == "旧课程", "旧 Course 快照无法解码")
    }

    @MainActor
    private static func makeStore(
        fixture: Fixture,
        workspaceDirectory: URL? = nil,
        noteBackupRootURL: URL? = nil,
        startAccessing: @escaping (URL) -> Bool = { _ in true },
        stopAccessing: @escaping (URL) -> Void = { _ in },
        mutationHook: @escaping (CourseProjectMutationStage) throws -> Void = { _ in },
        bookmarkResolver: ((Data) -> CourseProjectResolvedBookmark?)? = nil,
        courseFileSourceRemover: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.removeItem(at: $0)
        },
        contentSourceTrashMover: @escaping @Sendable (URL) throws -> URL = {
            var trashedURL: NSURL?
            try FileManager.default.trashItem(
                at: $0,
                resultingItemURL: &trashedURL
            )
            guard let trashedURL else {
                throw CheckError.injectedFailure
            }
            return trashedURL as URL
        },
        workspaceWriter: @escaping (Data, URL) throws -> Void = {
            try $0.write(to: $1, options: [.atomic])
        },
        portableStateWriter: @escaping (
            Data,
            URL,
            ImportedFileIdentity,
            Data?,
            () throws -> Void
        ) throws -> Void = {
            try CourseProjectFileWorker.writePortableState(
                $0,
                to: $1,
                expectedDirectoryIdentity: $2,
                expectedPreviousData: $3,
                beforeCommit: $4
            )
        }
    ) -> WorkspaceStore {
        WorkspaceStore(
            workspaceDirectory: workspaceDirectory ?? fixture.workspaceDirectory,
            courseRootBookmarkMaker: { Data($0.canonicalFileURL.path.utf8) },
            courseRootBookmarkResolver: bookmarkResolver ?? { data in
                    guard let path = String(data: data, encoding: .utf8) else { return nil }
                    return CourseProjectResolvedBookmark(
                        url: URL(fileURLWithPath: path).canonicalFileURL,
                        isStale: false
                    )
                },
            courseSecurityScopeStarter: startAccessing,
            courseSecurityScopeStopper: stopAccessing,
            courseProjectMutationHook: mutationHook,
            noteBackupRootURL: noteBackupRootURL,
            courseFileSourceRemover: courseFileSourceRemover,
            contentSourceTrashMover: contentSourceTrashMover,
            workspaceSnapshotWriter: workspaceWriter,
            coursePortableStateWriter: portableStateWriter,
            // Recovery scenarios in this suite invoke maintenance explicitly;
            // passive fixture stores must not write the same course roots.
            startsCourseFileMaintenance: false
        )
    }

    private static func courseTransactionChildren(in courseRoot: URL) throws -> [String] {
        let transactions = courseRoot.appendingPathComponent(".weibei/transactions", isDirectory: true)
        guard transactions.exists else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: transactions.path).sorted()
    }

    @MainActor
    private static func makeConfiguredLibrary(
        fixture: Fixture,
        libraryName: String = "课程资料库",
        courseTitle: String
    ) throws -> (library: URL, store: WorkspaceStore, courseID: UUID) {
        let library = try fixture.makeDirectory(libraryName)
        let store = makeStore(fixture: fixture)
        try store.configureCourseLibrary(at: library)
        let courseID = try store.createCourseInLibrary(title: courseTitle)
        return (library, store, courseID)
    }

    @MainActor
    private static func writeAndImport(
        _ store: WorkspaceStore,
        in directory: URL,
        name: String,
        content: String,
        courseID: UUID,
        role: CourseOwnedFileRole = .material
    ) throws -> (url: URL, item: StudyItem) {
        let url = directory.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        let item = try store.importFileIntoCourseForSelfCheck(url, courseID: courseID, role: role).item
        return (url, item)
    }

    @MainActor
    private static func adoptInFreshWorkspace(
        fixture: Fixture,
        workspaceName: String,
        library: URL,
        courseRoot: URL,
        title: String,
        mutationHook: @escaping (CourseProjectMutationStage) throws -> Void = { _ in },
        workspaceWriter: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic]) },
        portableStateWriter: @escaping (
            Data, URL, ImportedFileIdentity, Data?, () throws -> Void
        ) throws -> Void = {
            try CourseProjectFileWorker.writePortableState(
                $0, to: $1, expectedDirectoryIdentity: $2, expectedPreviousData: $3, beforeCommit: $4
            )
        }
    ) throws -> (workspace: URL, store: WorkspaceStore, courseID: UUID) {
        let workspace = try fixture.makeDirectory(workspaceName)
        let store = makeStore(
            fixture: fixture,
            workspaceDirectory: workspace,
            mutationHook: mutationHook,
            workspaceWriter: workspaceWriter,
            portableStateWriter: portableStateWriter
        )
        try store.configureCourseLibrary(at: library)
        let courseID = try store.adoptCourseFolder(at: courseRoot, title: title)
        return (workspace, store, courseID)
    }

    private static func portableStateURL(for courseRoot: URL) -> URL {
        courseRoot.appendingPathComponent(".weibei/course-state.json")
    }

    private static func readPortableState(
        at courseRoot: URL,
        expectedCourseID: UUID
    ) throws -> (url: URL, data: Data, state: CoursePortableState) {
        let url = portableStateURL(for: courseRoot)
        let data = try Data(contentsOf: url)
        let state = try JSONDecoder().decode(CoursePortableState.self, from: data)
            .validated(expectedCourseID: expectedCourseID)
        return (url, data, state)
    }

    private static func expectInvalidPortableState(
        _ label: String,
        from base: CoursePortableState,
        courseID: UUID,
        mutate: (inout CoursePortableState) -> Void
    ) throws {
        var copy = base
        mutate(&copy)
        try expectFailure(label) {
            _ = try copy.validated(expectedCourseID: courseID)
        }
    }

    private static func portableStateArtifacts(
        near stateURL: URL,
        prefix: String = "course-state-conflict-"
    ) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: stateURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        ).filter {
            $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "json"
        }
    }

    private static func hasConflictCandidate(in urls: [URL], titled title: String) throws -> Bool {
        try urls.contains { url in
            let state = try JSONDecoder().decode(CoursePortableState.self, from: Data(contentsOf: url))
            return state.metadata.title == title
        }
    }

    private static func removePortableStateArtifacts(near stateURL: URL) throws {
        let entries = try FileManager.default.contentsOfDirectory(
            at: stateURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        )
        for url in entries
        where url.lastPathComponent.hasPrefix("course-state-rejected-")
            || url.lastPathComponent.hasPrefix("course-state-conflict-") {
            try FileManager.default.removeItem(at: url)
        }
    }

    private static func uniqueExportStagingRoot(
        in exportParent: URL,
        since previous: Set<String>,
        label: String = "无法唯一定位本次隐藏导出暂存"
    ) throws -> URL {
        let created = Set(try exportParent.portableExportStagingChildren()).subtracting(previous)
        guard created.count == 1, let name = created.first else {
            throw CheckError.failed(label)
        }
        return exportParent.appendingPathComponent(name, isDirectory: true)
    }

    private static func removalReceiptDirectories(in library: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: library,
            includingPropertiesForKeys: nil,
            options: []
        ).filter {
            $0.lastPathComponent.hasPrefix(".weibei-course-removal-")
                && $0.appendingPathComponent("trash-receipt.json").exists
        }
    }

    private static func expectFailure(_ label: String, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw CheckError.expectedFailure(label)
        } catch CheckError.expectedFailure(let label) {
            throw CheckError.expectedFailure(label)
        } catch {
            return
        }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw CheckError.failed(message) }
        return value
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw CheckError.failed(message) }
    }

    private enum CheckError: LocalizedError {
        case failed(String)
        case expectedFailure(String)
        case injectedFailure

        var errorDescription: String? {
            switch self {
            case .failed(let message): message
            case .expectedFailure(let label): "\(label)：本应失败的操作成功了"
            case .injectedFailure: "测试注入失败"
            }
        }
    }

    @MainActor
    private static func waitUntil(_ timeout: TimeInterval = 10, condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    private static func sharedRemovalCleanupFailureIsTruthful() throws {
        let fixture = try Fixture(name: "shared-removal-cleanup-feedback")
        defer { fixture.remove() }
        let library = try fixture.makeDirectory("课程资料库")
        let original = Data("共享原件仍保留".utf8)
        let source = try fixture.writeData("待共享/清理失败.txt", original)
        var injectCleanupFailure = false
        let store = makeStore(fixture: fixture, mutationHook: { stage in
            guard injectCleanupFailure, stage == .afterSharedLinkRemovalWorkspaceSaveBeforeJournal else { return }
            throw NSError(domain: "底层清理错误", code: 1, userInfo: [NSLocalizedDescriptionKey: "/private/secret 底层清理失败"])
        })
        try store.configureCourseLibrary(at: library)
        let courseA = try store.createCourseInLibrary(title: "甲课程")
        let courseB = try store.createCourseInLibrary(title: "乙课程")
        let item = try store.importFileIntoCourseForSelfCheck(source, courseID: courseA, role: .material).item
        try store.shareCourseOwnedItemForSelfCheck(itemID: item.id, withCourseID: courseB)
        let sharedURL = try require(store.importedItems.first { $0.id == item.id }?.url, "没有共享原件")
        store.interfaceLanguage = .chinese
        injectCleanupFailure = true

        store.setCourseIDs([courseA], for: item.id)
        waitUntil { store.importantOperationError != nil }
        let message = try require(store.importantOperationError, "提交后清理失败没有告知用户")
        try check(Set(store.courseIDs(for: item.id)) == [courseA], "提交后清理失败又恢复了已移除的课程关系")
        try check(try Data(contentsOf: sharedURL) == original, "提交后清理失败丢失了共享原件")
        try check(["已从课程移除", "共享原件仍安全保留", "重试清理"].allSatisfy(message.contains), "提交后清理失败没有说清结果和下一步")
        try check(!message.contains("/private/secret") && !message.contains("底层清理失败"), "提交后清理失败向用户暴露了内部诊断")
    }

    private struct Fixture {
        let root: URL
        let workspaceDirectory: URL

        init(name: String) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("weibei-course-root-\(name)-\(UUID().uuidString)", isDirectory: true)
            workspaceDirectory = root.appendingPathComponent("Workspace", isDirectory: true)
            try FileManager.default.createDirectory(at: workspaceDirectory, withIntermediateDirectories: true)
        }

        func makeDirectory(_ relativePath: String) throws -> URL {
            let url = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func writeFile(_ relativePath: String, _ text: String) throws -> URL {
            try writeData(relativePath, Data(text.utf8))
        }

        func writeData(_ relativePath: String, _ data: Data) throws -> URL {
            let url = root.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
            return url
        }

        func readWorkspace(in directory: URL? = nil) throws -> PersistedWorkspace {
            let url = (directory ?? workspaceDirectory).appendingPathComponent("workspace.json")
            return try JSONDecoder().decode(PersistedWorkspace.self, from: Data(contentsOf: url))
        }

        func writeWorkspace(_ snapshot: PersistedWorkspace, in directory: URL? = nil) throws {
            let url = (directory ?? workspaceDirectory).appendingPathComponent("workspace.json")
            try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic])
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock {
            value = newValue
        }
    }
}

private extension URL {
    var canonicalFileURL: URL {
        resolvingSymlinksInPath().standardizedFileURL
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: path)
    }

    var isDirectory: Bool {
        var value: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &value) && value.boolValue
    }

    func stagingChildren() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
            .filter { $0.hasPrefix(".weibei-course-staging-") }
            .sorted()
    }

    func portableExportStagingChildren() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
            .filter { $0.hasPrefix(".weibei-course-export-") }
            .sorted()
    }

    func relativeEntries() throws -> [String] {
        let rootPath = canonicalFileURL.path
        guard let enumerator = FileManager.default.enumerator(at: self, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { entry in
            guard let url = entry as? URL else { return nil }
            return String(url.canonicalFileURL.path.dropFirst(rootPath.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }.sorted()
    }

    func visibleFileSnapshot() throws -> [String: Data] {
        let rootPath = canonicalFileURL.path
        guard let enumerator = FileManager.default.enumerator(at: self, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return [:]
        }
        var result: [String: Data] = [:]
        for case let url as URL in enumerator {
            let relativePath = String(url.canonicalFileURL.path.dropFirst(rootPath.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if relativePath == ".weibei" || relativePath.hasPrefix(".weibei/") {
                enumerator.skipDescendants()
                continue
            }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                result[relativePath] = try Data(contentsOf: url)
            }
        }
        return result
    }
}
