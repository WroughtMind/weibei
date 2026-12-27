#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import CryptoKit
import Darwin
import Foundation
import WeiBeiCore

private struct OrphanCourseFileTransactionJournal: Codable {
    var targetRelativePath: String?
    var replacedTargetIdentity: ImportedFileIdentity?
    var replacedTargetSnapshot: CourseFileSnapshot?
}

@MainActor
extension WorkspaceStore {
    private typealias PathPolicy = CourseProjectPathPolicy
    private typealias FileWorker = CourseProjectFileWorker
    private static let courseFileTxCleanupNames: Set<String> = ["journal.json", "payload"]
    private static let sharedTxCleanupNames: Set<String> = ["shared.json", "shared-link.json", "shared-link-removal.json", "payload"]
    private static let txFingerprintKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    private static let reservedCommonDirs: Set<String> = [CourseLibraryLayout.commonMaterialsDirectoryName, CourseLibraryLayout.commonNotesDirectoryName, "共享文稿"]

    private func runSelfCheck<T>(_ work: @escaping @MainActor () async throws -> T) throws -> T {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return try waitForCourseFileOperation(work)
    }

    private func captureCoreCourseRollback() -> @MainActor () -> Void {
        let snap = (courses, resolvedCourseRootURLs, courseRootUnavailableReasons, importedItems, courseItemMemberships, noteBackingContentDigestsByItemID)
        return { [self] in (courses, resolvedCourseRootURLs, courseRootUnavailableReasons, importedItems, courseItemMemberships, noteBackingContentDigestsByItemID) = snap }
    }

    func editCourseCard(_ id: UUID, title: String?, colorIndex: Int?) {
        guard activeCourseRemovalTokens[id] == nil, let index = courses.firstIndex(where: { $0.id == id }) else { return }
        var course = courses[index]
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { course.title = title }
        if let colorIndex { course.colorIndex = colorIndex }
        guard course != courses[index] else { return }
        course.updatedAt = Date()
        courses[index] = course
        save()
    }

    private func registerManagedCourse(id: UUID, title: String, relativePath: String, identity: ImportedFileIdentity, root: URL) -> Course {
        let course = Course(id: id, title: title, colorIndex: nextCourseColorIndex(), sourceRootRelativePath: relativePath, sourceRootIdentity: identity)
        courses.append(course)
        courseKnowledgeProfiles.append(CourseKnowledgeProfile(courseID: course.id))
        (activeCourseID, resolvedCourseRootURLs[course.id]) = (course.id, root)
        courseRootUnavailableReasons.removeValue(forKey: course.id)
        return course
    }

    private func persistOrWarnPortableState(skipping: Set<UUID> = [], zh: String, en: String) async {
        if !(await persistWorkspaceNow(skippingPortableCourseIDs: skipping)) { reportWorkspaceSaveFailure(.coursePortableStateUnwritten, ui(zh, en)) }
    }

    private func confirmDialog(title: String, message: String, action: String) async -> Bool {
        await WorkspaceFileDialog.choose(title: title, message: message, buttons: [ui("取消", "Cancel"), action]).index == 1
    }

    // MARK: - Course Creation, Library Configuration & Adoption

    @discardableResult
    func createCourseInLibraryAsync(title rawTitle: String) async throws -> UUID {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CourseProjectRootError.emptyTitle }
        guard let libraryRoot = courseLibraryRootURL else { throw courseLibraryRootPath == nil ? CourseProjectRootError.missingLibrary : CourseProjectRootError.unavailableLibrary }
        let dirName = MarkdownAttachmentStore.safeFileStem(title, fallback: "", limit: 80).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !dirName.isEmpty else { throw CourseProjectRootError.invalidDirectoryName }
        return try await createCourseAsync(title: title, at: libraryRoot.appendingPathComponent(dirName, isDirectory: true), libraryRoot: libraryRoot)
    }

    @discardableResult
    func createCourse(title rawTitle: String, at rootURL: URL) throws -> UUID {
        try waitForCourseFileOperation { try await self.createCourseAsync(title: rawTitle, at: rootURL) }
    }

    @discardableResult
    private func createCourseAsync(title rawTitle: String, at rootURL: URL, libraryRoot providedLibraryRoot: URL? = nil) async throws -> UUID {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CourseProjectRootError.emptyTitle }
        guard let libraryRoot = providedLibraryRoot ?? courseLibraryRootURL else {
            throw courseLibraryRootPath == nil ? CourseProjectRootError.missingLibrary : CourseProjectRootError.unavailableLibrary
        }
        let courseID = UUID(), createdRoot = try createManagedCourseRoot(courseID: courseID, at: rootURL, libraryRoot: libraryRoot)
        let prev = (courses, courseKnowledgeProfiles, activeCourseID)
        do {
            let course = registerManagedCourse(id: courseID, title: title, relativePath: createdRoot.relativePath, identity: createdRoot.identity, root: createdRoot.root)
            guard await persistWorkspaceNow() else { throw CourseProjectRootError.workspaceSaveFailed }
            await persistOrWarnPortableState(zh: "课程已创建，但课程记录还没写入磁盘；本机内容已保留。请重试。", en: "The course was created, but its portable state was not written. Local content is preserved; please retry.")
            return course.id
        } catch {
            (courses, courseKnowledgeProfiles, activeCourseID) = prev
            resolvedCourseRootURLs.removeValue(forKey: courseID)
            courseRootUnavailableReasons.removeValue(forKey: courseID)
            safelyRemoveTransactionDirectory(at: createdRoot.root, expected: createdRoot.fingerprint)
            throw error
        }
    }

    private func createManagedCourseRoot(courseID: UUID, at rootURL: URL, libraryRoot: URL) throws -> CreatedManagedCourseRoot {
        let targetRoot = try PathPolicy.newDirectory(rootURL)
        try validateCourseProjectRoot(targetRoot, identity: nil, mustBeInsideLibrary: true)
        guard let relativePath = PathPolicy.relativePath(of: targetRoot, inside: libraryRoot) else { throw CourseProjectRootError.rootOutsideLibrary }
        let parent = targetRoot.deletingLastPathComponent()
        guard let parentIdentity = importedFileIdentityResolver(parent) else { throw CourseProjectRootError.rootIdentityUnavailable }
        let stagingRoot = parent.appendingPathComponent(".weibei-course-staging-\(courseID.uuidString.lowercased())", isDirectory: true)
        var placedRoot = false, fingerprint: TransactionDirectoryFingerprint?
        do {
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: false)
            guard let stagingID = importedFileIdentityResolver(stagingRoot), let createdFP = transactionDirectoryFingerprint(at: stagingRoot) else { throw CourseProjectRootError.rootIdentityUnavailable }
            fingerprint = createdFP
            try courseProjectMutationHook(.afterStagingDirectory)
            for name in ["文稿", "笔记", ".weibei"] { try FileManager.default.createDirectory(at: stagingRoot.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: false) }
            guard let preparedFP = transactionDirectoryFingerprint(at: stagingRoot) else { throw CourseProjectRootError.rootIdentityUnavailable }
            fingerprint = preparedFP
            try courseProjectMutationHook(.beforeManifestWrite)
            let manifestURL = stagingRoot.appendingPathComponent(".weibei/course.json")
            try CourseProjectManifest(courseID: courseID).encoded().write(to: manifestURL, options: [.atomic])
            let manifest = try CourseProjectManifest.read(from: manifestURL)
            guard manifest.courseID == courseID, manifest.schemaVersion == CourseProjectManifest.currentSchemaVersion, let completeFP = transactionDirectoryFingerprint(at: stagingRoot) else { throw CourseProjectRootError.manifestMismatch }
            fingerprint = completeFP
            try courseProjectMutationHook(.beforeAtomicPlacement)
            guard importedFileIdentityResolver(parent) == parentIdentity, !FileManager.default.fileExists(atPath: targetRoot.path) else { throw CourseProjectRootError.overlappingRoot }
            try validateCourseProjectRoot(targetRoot, identity: nil, mustBeInsideLibrary: true)
            try FileManager.default.moveItem(at: stagingRoot, to: targetRoot)
            placedRoot = true
            let canonicalRoot = try PathPolicy.existingDirectory(targetRoot)
            guard let identity = importedFileIdentityResolver(canonicalRoot), identity == stagingID, let finalFP = transactionDirectoryFingerprint(at: canonicalRoot) else { throw CourseProjectRootError.rootIdentityUnavailable }
            try validateCourseProjectRoot(canonicalRoot, identity: identity, mustBeInsideLibrary: true)
            return CreatedManagedCourseRoot(root: canonicalRoot, relativePath: relativePath, identity: identity, fingerprint: finalFP)
        } catch {
            if let fingerprint { safelyRemoveTransactionDirectory(at: placedRoot ? targetRoot : stagingRoot, expected: fingerprint) }
            throw error
        }
    }

    func configureCourseLibrary(at rootURL: URL) throws { try waitForCourseFileOperation { try await self.configureCourseLibraryAsync(at: rootURL) } }

    func configureCourseLibraryAsync(at rootURL: URL) async throws {
        await pendingCourseRecovery?.value
        let canonicalRoot = try PathPolicy.existingDirectory(rootURL)
        try validateLibraryRoot(canonicalRoot)
        guard let identity = importedFileIdentityResolver(canonicalRoot) else { throw CourseProjectRootError.rootIdentityUnavailable }
        if let persistedIdentity = courseLibraryRootIdentity, persistedIdentity != identity {
            showTransientNoteStatus(ui("已将课程资料库改绑到所选文件夹，课程记录保留。", "The course library was re-bound to the selected folder. Course records were kept."))
        }
        let (bookmark, scopedURL, resolvedRoot) = try acquireSecurityScopedRoot(canonicalRoot, expectedIdentity: identity)
        do { try await ensureCommonContentDirectories(at: resolvedRoot) } catch {
            courseSecurityScopeStopper(scopedURL)
            throw error
        }
        let prevScope = activeCourseSecurityScopes["library"], rollbackCore = captureCoreCourseRollback()
        let prevLib = (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason)
        (activeCourseSecurityScopes["library"], courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason) = (scopedURL, resolvedRoot.path, identity, bookmark, resolvedRoot, nil)
        let restored = restoreCourseReferencesInsideLibrary()
        if !restored.sealed.isEmpty { _ = await recoverSealedCourses(restored.sealed, in: resolvedRoot) }
        for course in courses where resolvedCourseRootURLs[course.id] != nil { _ = resolveCourseOwnedItems(for: course.id) }
        guard await persistWorkspaceNow(skippingPortableCourseIDs: Set(courses.map(\.id))) else {
            courseSecurityScopeStopper(scopedURL)
            activeCourseSecurityScopes["library"] = prevScope
            (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason) = prevLib
            rollbackCore()
            throw CourseProjectRootError.workspaceSaveFailed
        }
        _ = restorePortableCourseStates()
        await reconcileCourseFilesNow()
        courseDocumentSearchIndex.synchronize(allItems)
        invalidateAgentContext()
        if let prevScope {
            cancelAllAgentRequests()
            await waitForAgentRequestsToStop()
            courseSecurityScopeStopper(prevScope)
        }
    }

    func acquireSecurityScopedRoot(_ canonicalRoot: URL, expectedIdentity: ImportedFileIdentity) throws -> (bookmark: Data, scopedURL: URL, resolvedRoot: URL) {
        guard let bookmark = courseRootBookmarkMaker(canonicalRoot) else { throw CourseProjectRootError.bookmarkUnavailable }
        guard let resolution = courseRootBookmarkResolver(bookmark) else { throw CourseProjectRootError.bookmarkResolutionFailed }
        let scopedURL = resolution.url
        guard courseSecurityScopeStarter(scopedURL) else { throw CourseProjectRootError.securityScopeDenied }
        do {
            let resolvedRoot = try PathPolicy.existingDirectory(scopedURL)
            guard importedFileIdentityResolver(resolvedRoot) == expectedIdentity else { throw CourseProjectRootError.bookmarkResolutionFailed }
            return (bookmark, scopedURL, resolvedRoot)
        } catch {
            courseSecurityScopeStopper(scopedURL)
            throw error
        }
    }

    @discardableResult
    func adoptCourseFolder(at rootURL: URL, title rawTitle: String) throws -> UUID {
        try waitForCourseFileOperation { try await self.adoptCourseFolderAsync(at: rootURL, title: rawTitle) }
    }

    @discardableResult
    func adoptCourseFolderAsync(at rootURL: URL, title rawTitle: String) async throws -> UUID {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CourseProjectRootError.emptyTitle }
        let canonicalRoot = try PathPolicy.existingDirectory(rootURL)
        guard let identity = importedFileIdentityResolver(canonicalRoot) else { throw CourseProjectRootError.rootIdentityUnavailable }
        if let existing = existingCourse(at: canonicalRoot, identity: identity) { return try await refreshAdoptedCourse(existing, at: canonicalRoot, identity: identity) }
        guard let libraryRelativePath = courseLibraryRootURL.flatMap({ PathPolicy.relativePath(of: canonicalRoot, inside: $0) }),
              !libraryRelativePath.isEmpty, !libraryRelativePath.contains("/"), !libraryRelativePath.contains(".."),
              libraryRelativePath != CourseLibraryLayout.commonMaterialsDirectoryName, libraryRelativePath != CourseLibraryLayout.commonNotesDirectoryName else { throw CourseProjectRootError.rootOutsideLibrary }

        let metadataURL = canonicalRoot.appendingPathComponent(".weibei", isDirectory: true), manifestURL = metadataURL.appendingPathComponent("course.json")
        let metadataExists = FileManager.default.fileExists(atPath: metadataURL.path)
        var createdMetadataFingerprint: TransactionDirectoryFingerprint?, adoptionSnapshot: CoursePortableAdoptionSnapshot?
        let courseID: UUID

        if metadataExists && isRealNonSymlinkDirectory(at: metadataURL) && importedFileIdentityResolver(canonicalRoot) == identity {
            do {
                let snapshot = try await courseProjectFileWorker.adoptionSnapshot(at: canonicalRoot, expectedRootIdentity: identity)
                (adoptionSnapshot, courseID) = (snapshot, snapshot.manifest.courseID)
            } catch {
                WeiBeiLog.workspace.error("code=course_metadata_unreadable underlying=\(WeiBeiLog.code(error), privacy: .public)")
                guard await userOperationRisks.confirm(
                    title: ui("保留原状态并继续加入课程？", "Keep the original state and add this course?"), actionLabel: ui("按新课程加入", "Add as New Course"),
                    message: ui("资料文件可以使用，但旧课程状态无法读取。继续会把原状态完整留在课程文件夹的备份中，再按新课程加入；旧问答和进度暂时不会显示，资料原文件不受影响。", "The material files are available, but the old course state cannot be read. Continuing keeps that state in a backup in the course folder and adds a new course. Old conversations and progress will not appear; the material files are kept."),
                    context: .courseEntry
                ) else { throw CancellationError() }
                try validateCourseProjectRoot(canonicalRoot, identity: identity, mustBeInsideLibrary: true)
                guard importedFileIdentityResolver(canonicalRoot) == identity else { throw CourseProjectRootError.rootIdentityUnavailable }
                let backup = canonicalRoot.appendingPathComponent(".weibei.backup-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.moveItem(at: metadataURL, to: backup)
                let result = try await adoptCourseFolderAsync(at: canonicalRoot, title: title)
                showTransientNoteStatus(ui("原课程状态已保留在 \(backup.lastPathComponent)。", "The original course state is kept in \(backup.lastPathComponent)."), revealURL: backup)
                return result
            }
            if courses.contains(where: { $0.id == courseID }) { throw CourseProjectRootError.manifestMismatch }
            try validateCourseProjectRoot(canonicalRoot, identity: identity, mustBeInsideLibrary: false)
        } else {
            if metadataExists {
                let backup = canonicalRoot.appendingPathComponent(".weibei.backup-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
                try? FileManager.default.moveItem(at: metadataURL, to: backup)
                showTransientNoteStatus(ui("原课程元数据已备份为 \(backup.lastPathComponent)，将按新课程纳入。", "Previous course metadata was backed up as \(backup.lastPathComponent); adopting as a new course."))
            }
            try validateCourseProjectRoot(canonicalRoot, identity: identity, mustBeInsideLibrary: false)
            courseID = UUID()
            createdMetadataFingerprint = try createStagedCourseMetadata(courseID: courseID, inside: canonicalRoot, expectedRootIdentity: identity)
        }

        let restoreAdoption = makeAdoptionRollback()
        guard importedFileIdentityResolver(canonicalRoot) == identity else { throw CourseProjectRootError.rootIdentityUnavailable }
        let course = registerManagedCourse(id: courseID, title: title, relativePath: libraryRelativePath, identity: identity, root: canonicalRoot)
        do {
            if let portableStateData = adoptionSnapshot?.portableStateData {
                let state = try JSONDecoder().decode(CoursePortableState.self, from: portableStateData).validated(expectedCourseID: courseID)
                try applyCoursePortableState(state, courseID: courseID)
                (coursePortableStateRevisions[courseID], coursePortableStateDigests[courseID]) = (state.revision, try coursePortableStatePayloadDigest(state))
            } else { needsPortableCourseStateBootstrap = true }
            guard await persistWorkspaceNow() else { throw CourseProjectRootError.workspaceSaveFailed }
        } catch {
            restoreAdoption()
            if let createdMetadataFingerprint, importedFileIdentityResolver(canonicalRoot) == identity { safelyRemoveTransactionDirectory(at: metadataURL, expected: createdMetadataFingerprint) }
            throw error
        }

        try courseProjectMutationHook(.afterAdoptionWorkspaceSaveBeforeManifestNormalization)
        if let adoptionSnapshot, adoptionSnapshot.manifest.portableExport != nil {
            do {
                let confirmed = try await courseProjectFileWorker.adoptionSnapshot(at: canonicalRoot, expectedRootIdentity: identity)
                guard confirmed.metadataIdentity == adoptionSnapshot.metadataIdentity, confirmed.manifestData == adoptionSnapshot.manifestData,
                      confirmed.portableStateData == adoptionSnapshot.portableStateData, confirmed.completionData == adoptionSnapshot.completionData,
                      confirmed.manifest.portableExport != nil else { throw CourseProjectRootError.manifestMismatch }
                try await courseProjectFileWorker.normalizePortableCourseManifest(with: try CourseProjectManifest(courseID: courseID).encoded(), at: manifestURL, expectedDirectoryIdentity: confirmed.metadataIdentity, expectedPreviousData: confirmed.manifestData)
            } catch {
                isolateCourseAfterManifestNormalizationFailure(courseID: course.id, root: canonicalRoot, error: error)
                throw error
            }
        }
        await persistOrWarnPortableState(zh: "课程已记下，但课程记录还没写入磁盘；本机内容已保留。请重试。", en: "The course was registered, but its portable state was not written. Local content is preserved; please retry.")
        if !WeiBeiSafetyTestMode.isEnabled { Task { @MainActor [weak self] in await self?.reconcileCourseFilesNow(courseID: course.id) } }
        return course.id
    }

    private func makeAdoptionRollback() -> @MainActor () -> Void {
        let rollbackCore = captureCoreCourseRollback()
        let s1 = (activeCourseID, noteSourceLinks, studyLocationsByCourseID, courseResumePoints, learningMemoryStates, courseKnowledgeProfiles)
        let s2 = (studySessions, activeStudySessionID, messages, notesByItemID, pendingNoteWritesByItemID)
        let s3 = (coursePortableStateRevisions, coursePortableStateDigests, dirtyPortableCourseIDs, blockedPortableCourseIDs, oversizedPortableCourseIDs, needsPortableCourseStateBootstrap)
        return { [self] in
            rollbackCore()
            (activeCourseID, noteSourceLinks, studyLocationsByCourseID, courseResumePoints, learningMemoryStates, courseKnowledgeProfiles) = s1
            (studySessions, activeStudySessionID, messages, pendingNoteWritesByItemID) = (s2.0, s2.1, s2.2, s2.4)
            replaceNoteDrafts(s2.3)
            (coursePortableStateRevisions, coursePortableStateDigests, dirtyPortableCourseIDs, blockedPortableCourseIDs, oversizedPortableCourseIDs, needsPortableCourseStateBootstrap) = s3
        }
    }

    private func createStagedCourseMetadata(courseID: UUID, inside canonicalRoot: URL, expectedRootIdentity: ImportedFileIdentity) throws -> TransactionDirectoryFingerprint {
        let metadataURL = canonicalRoot.appendingPathComponent(".weibei", isDirectory: true)
        let stagedURL = canonicalRoot.appendingPathComponent(".weibei-adopt-staging-\(courseID.uuidString.lowercased())", isDirectory: true)
        var placed = false, fingerprint: TransactionDirectoryFingerprint?
        do {
            guard importedFileIdentityResolver(canonicalRoot) == expectedRootIdentity else { throw CourseProjectRootError.rootIdentityUnavailable }
            try FileManager.default.createDirectory(at: stagedURL, withIntermediateDirectories: false)
            guard let emptyFP = transactionDirectoryFingerprint(at: stagedURL) else { throw CourseProjectRootError.rootIdentityUnavailable }
            fingerprint = emptyFP
            try CourseProjectManifest(courseID: courseID).encoded().write(to: stagedURL.appendingPathComponent("course.json"), options: [.atomic])
            guard let completeFP = transactionDirectoryFingerprint(at: stagedURL), importedFileIdentityResolver(canonicalRoot) == expectedRootIdentity,
                  !FileManager.default.fileExists(atPath: metadataURL.path) else { throw CourseProjectRootError.rootIdentityUnavailable }
            fingerprint = completeFP
            try FileManager.default.moveItem(at: stagedURL, to: metadataURL)
            placed = true
            guard importedFileIdentityResolver(canonicalRoot) == expectedRootIdentity, !FileWorker.isSymbolicLink(at: metadataURL),
                  PathPolicy.isSame(metadataURL, metadataURL.resolvingSymlinksInPath()) else { throw CourseProjectRootError.rootIdentityUnavailable }
            return completeFP
        } catch {
            if let fingerprint { safelyRemoveTransactionDirectory(at: placed ? metadataURL : stagedURL, expected: fingerprint) }
            throw error
        }
    }

    private func isolateCourseAfterManifestNormalizationFailure(courseID: UUID, root: URL, error: Error) {
        for item in importedItems where item.isNotebookNote {
            if case .courseOwned(let ownerID, _) = item.storage, ownerID == courseID {
                courseNoteLoadGenerationByItemID[item.id, default: 0] &+= 1
                courseNoteLoadTasksByItemID.removeValue(forKey: item.id)?.cancel()
                courseNoteWriteTasksByItemID.removeValue(forKey: item.id)?.cancel()
                courseNoteWritesInFlight.remove(item.id)
            }
        }
        resolvedCourseRootURLs.removeValue(forKey: courseID)
        recordCourseLibraryUIFailure(error, operation: "adopt_course_manifest", path: root)
        courseRootUnavailableReasons[courseID] = ui("课程文件夹已保留，但当前无法安全接入；魏碑没有覆盖其中内容。请修复或重新选择该课程文件夹。", "The course folder is preserved but cannot be connected safely. WeiBei did not overwrite its contents. Repair or re-select the course folder.")
        releaseCourseSecurityScope(for: courseID, cancellingAgent: true)
        invalidateAgentContext()
    }

    private func releaseCourseSecurityScope(for courseID: UUID, cancellingAgent: Bool) {
        if let scopedURL = activeCourseSecurityScopes.removeValue(forKey: "course:\(courseID.uuidString)") {
            let stopScope = courseSecurityScopeStopper
            if !cancellingAgent || !cancelAgentRequestIfRunning(in: courseID, completion: { stopScope(scopedURL) }) { stopScope(scopedURL) }
        } else if cancellingAgent { cancelAgentRequestIfRunning(in: courseID) }
    }

    @discardableResult
    private func refreshAdoptedCourse(_ existing: Course, at canonicalRoot: URL, identity: ImportedFileIdentity) async throws -> UUID {
        guard activeCourseRemovalTokens[existing.id] == nil else { throw CoursePortableExportError.unstableCourseState }
        guard let courseIndex = courses.firstIndex(where: { $0.id == existing.id }) else { throw CourseProjectRootError.rootAlreadyRegistered }
        if existing.sourceRootRelativePath != nil, courseLibraryRootPath != nil, courseLibraryRootURL == nil { throw CourseProjectRootError.unavailableLibrary }
        let libraryRelativePath = courseLibraryRootURL.flatMap { PathPolicy.relativePath(of: canonicalRoot, inside: $0) }
        var resolvedRoot = canonicalRoot, newScopeURL: URL?
        if libraryRelativePath == nil {
            let acquired = try acquireSecurityScopedRoot(canonicalRoot, expectedIdentity: identity)
            (resolvedRoot, newScopeURL) = (acquired.resolvedRoot, acquired.scopedURL)
        }
        do { try await validateRestoredCourseRootAsync(resolvedRoot, course: existing, mustBeInsideLibrary: libraryRelativePath != nil) } catch {
            if let newScopeURL { courseSecurityScopeStopper(newScopeURL) }
            throw error
        }
        let scopeKey = "course:\(existing.id.uuidString)", prevScope = activeCourseSecurityScopes[scopeKey], rollbackCore = captureCoreCourseRollback()
        (courses[courseIndex].sourceRootRelativePath, courses[courseIndex].sourceRootIdentity, courses[courseIndex].updatedAt) = (libraryRelativePath, identity, Date())
        (resolvedCourseRootURLs[existing.id], activeCourseSecurityScopes[scopeKey]) = (resolvedRoot, newScopeURL)
        courseRootUnavailableReasons.removeValue(forKey: existing.id)
        _ = resolveCourseOwnedItems(for: existing.id)
        guard await persistWorkspaceNow(skippingPortableCourseIDs: Set(courses.map(\.id))) else {
            rollbackCore()
            activeCourseSecurityScopes[scopeKey] = prevScope
            if let newScopeURL { courseSecurityScopeStopper(newScopeURL) }
            throw CourseProjectRootError.workspaceSaveFailed
        }
        _ = restorePortableCourseStates()
        let keepsUnreadableState = blockedPortableCourseIDs.contains(existing.id)
        if keepsUnreadableState {
            guard courseRootURL(for: existing.id) == resolvedRoot, importedFileIdentityResolver(resolvedRoot) == identity else { throw CourseProjectRootError.rootIdentityUnavailable }
        }
        await reconcileCourseFilesNow(courseID: existing.id)
        await persistOrWarnPortableState(skipping: keepsUnreadableState ? [existing.id] : [], zh: "课程资料已重新连接，但最新连接信息或进度尚未保存。文件仍在原位置，请重试保存。", en: "The course materials are reconnected, but the latest connection or progress is not saved yet. Files remain in their original location; retry saving.")
        if let prevScope {
            let stopScope = courseSecurityScopeStopper
            if !cancelAgentRequestIfRunning(in: existing.id, completion: { stopScope(prevScope) }) { stopScope(prevScope) }
        }
        courseDocumentSearchIndex.synchronize(allItems)
        invalidateAgentContext()
        return existing.id
    }

    func courseHasUnstableState(_ courseID: UUID) -> Bool { activeCourseRemovalTokens[courseID] != nil }

    func itemIsInRemovingCourse(_ itemID: String) -> Bool {
        if let item = importedItems.first(where: { $0.id == itemID }), case .courseOwned(let courseID, _) = item.storage, activeCourseRemovalTokens[courseID] != nil { return true }
        return courseItemMemberships.contains { $0.itemID == itemID && activeCourseRemovalTokens[$0.courseID] != nil }
    }

    // MARK: - File Import, Move, Share & Link Transactions

    @discardableResult
    func importFileIntoCourse(_ sourceURL: URL, courseID: UUID, role: CourseOwnedFileRole, conflictResolution: CourseFileConflictResolution = .cancel) async throws -> CourseOwnedFileImportResult {
        let sourceInfo: CourseFileSourceInfo
        do { sourceInfo = try await courseProjectFileWorker.validatedRegularSource(sourceURL) } catch { throw CourseOwnedFileError.sourceMustBeRegularFile }
        return try await transactCourseOwnedFile(courseID: courseID, role: role, fileName: sourceInfo.url.lastPathComponent, sourceURL: sourceInfo.url, sourceIdentity: sourceInfo.identity, generatedData: nil, conflictResolution: conflictResolution)
    }

    @discardableResult
    func importFileIntoCourseForSelfCheck(_ sourceURL: URL, courseID: UUID, role: CourseOwnedFileRole, conflictResolution: CourseFileConflictResolution = .cancel) throws -> CourseOwnedFileImportResult {
        try runSelfCheck { try await self.importFileIntoCourse(sourceURL, courseID: courseID, role: role, conflictResolution: conflictResolution) }
    }

    @discardableResult
    func moveCommonItemIntoCourse(itemID: String, courseID: UUID, conflictResolution: CourseFileConflictResolution = .cancel) async throws -> CourseOwnedFileImportResult {
        guard let item = importedItems.first(where: { $0.id == itemID }), case .common = item.storage, !item.isNotebookNote || self.courseIDs(for: itemID).isEmpty, let sourceURL = item.url else { throw CourseOwnedFileError.sourceMustBeRegularFile }
        return try await moveExistingItem(item, sourceURL: sourceURL, toCourseID: courseID, additionalCourseIDs: [], conflictResolution: conflictResolution)
    }

    @discardableResult
    func moveCourseOwnedItem(itemID: String, toCourseID courseID: UUID, conflictResolution: CourseFileConflictResolution = .cancel) async throws -> CourseOwnedFileImportResult {
        guard let item = importedItems.first(where: { $0.id == itemID }), case .courseOwned(let ownerCourseID, _) = item.storage, ownerCourseID != courseID, let sourceURL = item.url else { throw CourseOwnedFileError.sourceMustBeRegularFile }
        return try await moveExistingItem(item, sourceURL: sourceURL, toCourseID: courseID, additionalCourseIDs: [ownerCourseID], conflictResolution: conflictResolution)
    }

    private func moveExistingItem(_ item: StudyItem, sourceURL: URL, toCourseID courseID: UUID, additionalCourseIDs: Set<UUID>, conflictResolution: CourseFileConflictResolution) async throws -> CourseOwnedFileImportResult {
        try await prepareNoteForMove(item)
        let sourceInfo = try await courseProjectFileWorker.validatedRegularSource(sourceURL)
        let role = CourseOwnedFileRole(item: item)
        return try await transactCourseOwnedFile(courseID: courseID, role: role, fileName: sourceInfo.url.lastPathComponent, sourceURL: sourceInfo.url, sourceIdentity: sourceInfo.identity, generatedData: nil, conflictResolution: conflictResolution, preservingItemID: item.id, additionalCourseIDs: additionalCourseIDs)
    }

    private func prepareNoteForMove(_ item: StudyItem) async throws {
        guard item.isNotebookNote else { return }
        if activeNoteItemID == item.id {
            guard await freshActiveNoteEditorSnapshot() else { throw CourseOwnedFileError.itemBusy }
        }
        await flushPendingNotePersistenceAsync(for: item.id)
        await courseNoteWriteTasksByItemID[item.id]?.value
        guard self.item(withID: item.id)?.url == item.url, noteReadyToMove(item.id) else { throw CourseOwnedFileError.itemBusy }
    }

    private func noteReadyToMove(_ id: String) -> Bool {
        noteEditorRecoveryConflictsByItemID[id] == nil && pendingNoteWritesByItemID[id] == nil &&
            pendingNotePersistenceByItemID[id] == nil && !courseNoteWritesInFlight.contains(id) &&
            (activeNoteItemID != id || !noteEditingSession.dirty)
    }

    private func acceptMovedNote(_ id: String, data: Data?, snapshot: CourseFileSnapshot) {
        noteBackingContentDigestsByItemID[id] = snapshot.sha256
        guard let data, let markdown = String(data: data, encoding: .utf8) else { return }
        loadedCourseNoteTextByItemID[id] = markdown
        if notesByItemID[id] != nil { setNoteDraft(markdown, for: id) }
        if activeNoteItemID == id && noteReadyToMove(id) { noteText = markdown }
    }

    private func resolveOwnedCourseItemSource(_ itemID: String, excludingCourseID: UUID? = nil) throws -> (itemIndex: Int, membershipIndex: Int, ownerCourseID: UUID, ownerRoot: URL, sourceURL: URL, libraryRoot: URL, role: CourseOwnedFileRole) {
        guard let itemIndex = importedItems.firstIndex(where: { $0.id == itemID }), case .courseOwned(let ownerCourseID, _) = importedItems[itemIndex].storage,
              activeCourseRemovalTokens[ownerCourseID] == nil, ownerCourseID != excludingCourseID, let ownerRoot = courseRootURL(for: ownerCourseID),
              let membershipIndex = uniqueCourseOwnedMembershipIndex(itemID: itemID, courseID: ownerCourseID),
              let relativePath = courseItemMemberships[membershipIndex].courseRelativePath, let libraryRoot = courseLibraryRootURL else { throw CourseOwnedFileError.courseRootUnavailable }
        let role = CourseOwnedFileRole(item: importedItems[itemIndex])
        guard let sourceURL = safeCourseOwnedFileURL(relativePath: relativePath, role: role, inside: ownerRoot) else {
            throw excludingCourseID == nil ? CourseOwnedFileError.verificationFailed : CourseOwnedFileError.courseRootUnavailable
        }
        return (itemIndex, membershipIndex, ownerCourseID, ownerRoot, sourceURL, libraryRoot, role)
    }

    private func prepareCommonPromotion(sourceURL: URL, role: CourseOwnedFileRole, libraryRoot: URL, conflictResolution: CourseFileConflictResolution) async throws -> (sourceInfo: CourseFileSourceInfo, sourceSnapshot: CourseFileSnapshot, data: Data?, payload: CourseFileSnapshot, commonDir: URL, commonDirID: ImportedFileIdentity, targetURL: URL) {
        let sourceInfo = try await courseProjectFileWorker.validatedRegularSource(sourceURL)
        let sourceSnapshot = try await courseProjectFileWorker.stableSnapshot(at: sourceInfo.url, expectedIdentity: sourceInfo.identity)
        let commonDir = try await courseProjectFileWorker.ensureRealDirectory(libraryRoot.appendingPathComponent(role.commonDirectoryName, isDirectory: true), inside: libraryRoot)
        let targetURL = try resolvedCourseImportTarget(fileName: sourceURL.lastPathComponent, destinationDirectory: commonDir, role: role, conflictResolution: conflictResolution)
        guard !FileManager.default.fileExists(atPath: targetURL.path), let commonDirID = importedFileIdentityResolver(commonDir) else { throw CourseOwnedFileError.replacementTargetIsShared }
        let data = role == .note ? try await courseProjectFileWorker.movedNoteData(at: sourceURL, snapshot: sourceSnapshot, to: commonDir, workspace: workspaceDirectory) : nil
        let payload: CourseFileSnapshot
        if let data { payload = await courseProjectFileWorker.snapshot(of: data) } else { payload = sourceSnapshot }
        return (sourceInfo, sourceSnapshot, data, payload, commonDir, commonDirID, targetURL)
    }

    private func stageAndPlaceInCommon(sourceURL: URL, payloadURL: URL, targetURL: URL, libraryRoot: URL, commonDir: URL, commonDirID: ImportedFileIdentity, data: Data?, snapshot: CourseFileSnapshot, afterStagingHook: CourseProjectMutationStage? = nil, afterPlacementHook: CourseProjectMutationStage? = nil, onStaged: (ImportedFileIdentity) -> Void = { _ in }) async throws -> ImportedFileIdentity {
        let stagedID = try await courseProjectFileWorker.copyAndVerify(from: sourceURL, generatedData: data, to: payloadURL, expectedSnapshot: snapshot)
        onStaged(stagedID)
        if let afterStagingHook { try courseProjectMutationHook(afterStagingHook) }
        let placedID = try await courseProjectFileWorker.placeWithoutReplacement(from: payloadURL, to: targetURL, courseRoot: libraryRoot, destinationDirectory: commonDir, expectedDestinationIdentity: commonDirID, expectedSnapshot: snapshot)
        if let afterPlacementHook { try courseProjectMutationHook(afterPlacementHook) }
        guard stagedID == placedID else { throw CourseOwnedFileError.verificationFailed }
        return placedID
    }

    private func applyCommonStorageMetadata(itemIndex: Int, targetURL: URL, identity: ImportedFileIdentity, relativePath: String, info: CourseFileSourceInfo, updateSubtitle: Bool) {
        (importedItems[itemIndex].urlPath, importedItems[itemIndex].importedFileIdentity, importedItems[itemIndex].storage) = (targetURL.path, identity, .common(relativePath: relativePath))
        if updateSubtitle { importedItems[itemIndex].subtitle = targetURL.lastPathComponent }
        (importedItems[itemIndex].fileByteCount, importedItems[itemIndex].fileModificationTimeNanoseconds) = (info.byteCount, info.modificationTimeNanoseconds)
    }

    private func prepareSymbolicLinkWithHook(at url: URL, destination: URL, hook: CourseProjectMutationStage) async throws -> ImportedFileIdentity {
        let id = try await courseProjectFileWorker.prepareSymbolicLink(at: url, destinationURL: destination)
        try courseProjectMutationHook(hook)
        return id
    }

    private func placeSymbolicLinkWithHook(from preparedURL: URL, to linkURL: URL, destination: URL, allowedRoot: URL, identity: ImportedFileIdentity, hook: CourseProjectMutationStage) async throws {
        try await courseProjectFileWorker.placePreparedSymbolicLink(from: preparedURL, to: linkURL, destinationURL: destination, allowedRoot: allowedRoot, expectedIdentity: identity)
        try courseProjectMutationHook(hook)
    }

    func shareCourseOwnedItem(itemID: String, withCourseID addedCourseID: UUID, conflictResolution: CourseFileConflictResolution = .cancel) async throws {
        guard activeCourseRemovalTokens[addedCourseID] == nil else { throw CoursePortableExportError.unstableCourseState }
        guard conflictResolution != .replace else { throw CourseOwnedFileError.replacementTargetIsShared }
        guard let item = importedItems.first(where: { $0.id == itemID }) else { throw CourseOwnedFileError.unsupportedFile }
        if case .common = item.storage {
            try await linkSharedItem(itemID: itemID, toCourseID: addedCourseID, conflictResolution: conflictResolution)
            return
        }
        try await prepareNoteForMove(item)
        let ctx = try resolveOwnedCourseItemSource(itemID, excludingCourseID: addedCourseID)
        guard let addedRoot = courseRootURL(for: addedCourseID) else { throw CourseOwnedFileError.courseRootUnavailable }
        try await withCourseFileMutation(courseIDs: [ctx.ownerCourseID, addedCourseID], itemIDs: [itemID]) {
            let prep = try await prepareCommonPromotion(sourceURL: ctx.sourceURL, role: ctx.role, libraryRoot: ctx.libraryRoot, conflictResolution: conflictResolution)
            let addedDir = try await courseProjectFileWorker.ensureRealDirectory(addedRoot.appendingPathComponent(ctx.role.directoryName, isDirectory: true), inside: addedRoot)
            let addedLinkURL = try resolvedCourseImportTarget(fileName: prep.targetURL.lastPathComponent, destinationDirectory: addedDir, role: ctx.role, conflictResolution: conflictResolution == .replace ? .cancel : conflictResolution)
            let txID = UUID(), (txDir, txDirID) = try createAndVerifyTransactionDirectory(transactionID: txID, inside: ctx.ownerRoot), ownerDir = ctx.sourceURL.deletingLastPathComponent()
            guard let libraryRootID = FileWorker.identity(at: ctx.libraryRoot), let ownerRootID = FileWorker.identity(at: ctx.ownerRoot),
                  let addedRootID = FileWorker.identity(at: addedRoot), let ownerDirID = FileWorker.identity(at: ownerDir), let addedDirID = FileWorker.identity(at: addedDir) else { throw CourseOwnedFileError.unsafeCoursePath }
            let txTag = txID.uuidString.lowercased()
            let payloadURL = prep.commonDir.appendingPathComponent(".\(prep.targetURL.lastPathComponent).weibei-share-stage-\(txTag)")
            let (preparedOwnerLinkURL, preparedAddedLinkURL) = (txDir.appendingPathComponent("prepared-owner-link"), txDir.appendingPathComponent("prepared-added-link"))
            let sourceQuarantineURL = ownerDir.appendingPathComponent(".\(ctx.sourceURL.lastPathComponent).weibei-share-\(txTag)")
            let sharedRel = PathPolicy.relativePath(of: prep.targetURL, inside: ctx.libraryRoot) ?? "\(ctx.role.commonDirectoryName)/\(prep.targetURL.lastPathComponent)"
            let addedRel = PathPolicy.relativePath(of: addedLinkURL, inside: addedRoot) ?? "\(ctx.role.directoryName)/\(addedLinkURL.lastPathComponent)"
            var sharedIdentity: ImportedFileIdentity?, ownerLinkIdentity: ImportedFileIdentity?, addedLinkIdentity: ImportedFileIdentity?, workspaceCommitted = false
            let prev = (importedItems, courseItemMemberships)

            func revalidateArtifacts(sharedID: ImportedFileIdentity, ownerID: ImportedFileIdentity, addedID: ImportedFileIdentity) async throws -> CourseFileSourceInfo {
                let dirsMatch = [(ctx.libraryRoot, libraryRootID), (ctx.ownerRoot, ownerRootID), (addedRoot, addedRootID), (prep.commonDir, prep.commonDirID), (ownerDir, ownerDirID), (addedDir, addedDirID)].allSatisfy { FileWorker.identity(at: $0.0) == $0.1 }
                guard dirsMatch, [prep.commonDir, ownerDir, addedDir].allSatisfy({ PathPolicy.isSame($0, $0.resolvingSymlinksInPath()) }),
                      FileWorker.identity(at: ctx.sourceURL) == ownerID, FileWorker.symbolicLink(at: ctx.sourceURL, pointsTo: prep.targetURL),
                      FileWorker.identity(at: addedLinkURL) == addedID, FileWorker.symbolicLink(at: addedLinkURL, pointsTo: prep.targetURL) else { throw CourseOwnedFileError.verificationFailed }
                return try await courseProjectFileWorker.stableMetadata(at: prep.targetURL, expectedIdentity: sharedID, expectedSnapshot: prep.payload)
            }

            do {
                let placedSharedID = try await stageAndPlaceInCommon(sourceURL: ctx.sourceURL, payloadURL: payloadURL, targetURL: prep.targetURL, libraryRoot: ctx.libraryRoot, commonDir: prep.commonDir, commonDirID: prep.commonDirID, data: prep.data, snapshot: prep.payload, afterStagingHook: .afterSharedSameVolumeStagingJournal, afterPlacementHook: .afterSharedFilePlacementBeforeJournal, onStaged: { sharedIdentity = $0 })
                guard await courseProjectFileWorker.isolateWithoutReplacement(from: ctx.sourceURL, to: sourceQuarantineURL) else { throw CourseOwnedFileError.verificationFailed }
                try courseProjectMutationHook(.afterSharedSourceIsolationBeforeJournal)
                _ = try await courseProjectFileWorker.stableSnapshot(at: sourceQuarantineURL, expectedIdentity: prep.sourceInfo.identity, expectedSnapshot: prep.sourceSnapshot)
                sharedIdentity = placedSharedID
                let preparedOwner = try await prepareSymbolicLinkWithHook(at: preparedOwnerLinkURL, destination: prep.targetURL, hook: .afterSharedOwnerLinkPrepareBeforeJournalIdentity)
                ownerLinkIdentity = preparedOwner
                let preparedAdded = try await prepareSymbolicLinkWithHook(at: preparedAddedLinkURL, destination: prep.targetURL, hook: .afterSharedAddedLinkPrepareBeforeJournalIdentity)
                addedLinkIdentity = preparedAdded
                try await placeSymbolicLinkWithHook(from: preparedOwnerLinkURL, to: ctx.sourceURL, destination: prep.targetURL, allowedRoot: ctx.ownerRoot, identity: preparedOwner, hook: .afterSharedOwnerLinkPlacementBeforeJournal)
                try await placeSymbolicLinkWithHook(from: preparedAddedLinkURL, to: addedLinkURL, destination: prep.targetURL, allowedRoot: addedRoot, identity: preparedAdded, hook: .afterSharedAddedLinkPlacementBeforeJournal)

                let sharedInfo = try await revalidateArtifacts(sharedID: placedSharedID, ownerID: preparedOwner, addedID: preparedAdded)
                applyCommonStorageMetadata(itemIndex: ctx.itemIndex, targetURL: prep.targetURL, identity: placedSharedID, relativePath: sharedRel, info: sharedInfo, updateSubtitle: false)
                (courseItemMemberships[ctx.membershipIndex].entryIdentity, courseItemMemberships[ctx.membershipIndex].documentIdentifier) = (preparedOwner, nil)
                courseItemMemberships.append(CourseItemMembership(courseID: addedCourseID, itemID: itemID, courseRelativePath: addedRel, entryIdentity: preparedAdded, documentIdentifier: nil))
                if ctx.role == .note {
                    guard noteReadyToMove(itemID) else { throw CourseOwnedFileError.itemBusy }
                    importedItems[ctx.itemIndex].contentDigest = prep.payload.sha256
                    importedItems[ctx.itemIndex].contentRevision &+= 1
                }
                guard await persistWorkspaceNow() else { throw CourseOwnedFileError.workspaceSaveFailed }
                if ctx.role == .note { acceptMovedNote(itemID, data: prep.data, snapshot: prep.payload) }
                workspaceCommitted = true
                try courseProjectMutationHook(.afterSharedWorkspaceSaveBeforeSourceCleanup)
                if (try? await revalidateArtifacts(sharedID: placedSharedID, ownerID: preparedOwner, addedID: preparedAdded)) != nil {
                    let cleanup = await courseProjectFileWorker.isolateAndRemoveVerifiedFile(at: sourceQuarantineURL, quarantineURL: txDir.appendingPathComponent("source-cleanup"), expectedIdentity: prep.sourceInfo.identity, expectedSnapshot: prep.sourceSnapshot, remover: { try FileManager.default.removeItem(at: $0) })
                    if case .removed = cleanup {
                        try courseProjectMutationHook(.afterSharedSourceCleanupBeforeTransactionCleanup)
                        await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.sharedTxCleanupNames)
                    }
                }
                courseDocumentSearchIndex.schedule([importedItems[ctx.itemIndex]])
                invalidateAgentContext()
            } catch {
                if !workspaceCommitted {
                    (importedItems, courseItemMemberships) = prev
                    await cleanupSymbolicLinks([
                        (addedLinkURL, txDir.appendingPathComponent("added-link-cleanup"), addedLinkIdentity), (ctx.sourceURL, txDir.appendingPathComponent("owner-link-cleanup"), ownerLinkIdentity),
                        (preparedAddedLinkURL, txDir.appendingPathComponent("prepared-added-link-cleanup"), addedLinkIdentity), (preparedOwnerLinkURL, txDir.appendingPathComponent("prepared-owner-link-cleanup"), ownerLinkIdentity),
                    ], destinationURL: prep.targetURL)
                    if !FileManager.default.fileExists(atPath: ctx.sourceURL.path) { _ = await courseProjectFileWorker.restoreIsolatedFile(from: sourceQuarantineURL, to: ctx.sourceURL) }
                    if let sharedIdentity { await cleanupVerifiedFiles([prep.targetURL, payloadURL], in: prep.commonDir, expectedIdentity: sharedIdentity, expectedSnapshot: prep.payload) }
                }
                await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.sharedTxCleanupNames)
                throw error
            }
        }
    }

    private func cleanupSymbolicLinks(_ links: [(url: URL, quarantineURL: URL, identity: ImportedFileIdentity?)], destinationURL: URL) async {
        for link in links { _ = await courseProjectFileWorker.isolateAndRemoveSymbolicLinkIfMatching(at: link.url, quarantineURL: link.quarantineURL, destinationURL: destinationURL, expectedIdentity: link.identity) }
    }

    private func cleanupVerifiedFiles(_ urls: [URL], in directory: URL, expectedIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot) async {
        for url in urls {
            _ = await courseProjectFileWorker.isolateAndRemoveVerifiedFile(at: url, quarantineURL: directory.appendingPathComponent(".\(url.lastPathComponent).weibei-cleanup-\(UUID().uuidString.lowercased())"), expectedIdentity: expectedIdentity, expectedSnapshot: expectedSnapshot, remover: { try FileManager.default.removeItem(at: $0) })
        }
    }

    private func linkSharedItem(itemID: String, toCourseID courseID: UUID, conflictResolution: CourseFileConflictResolution) async throws {
        try await withCourseFileMutation(courseIDs: [courseID], itemIDs: [itemID]) {
            guard conflictResolution != .replace else { throw CourseOwnedFileError.replacementTargetIsShared }
            guard let itemIndex = importedItems.firstIndex(where: { $0.id == itemID }), case .common(let sharedRel) = importedItems[itemIndex].storage,
                  let sharedURL = importedItems[itemIndex].url, let courseRoot = courseRootURL(for: courseID), let libraryRoot = courseLibraryRootURL,
                  let expectedSharedURL = PathPolicy.resolvedRelativePath(sharedRel, inside: libraryRoot), PathPolicy.isSame(expectedSharedURL, sharedURL) else { throw CourseOwnedFileError.courseRootUnavailable }
            let role = CourseOwnedFileRole(item: importedItems[itemIndex]), parts = sharedRel.split(separator: "/")
            let allowedDirs: Set<Substring> = role == .note ? [Substring(role.commonDirectoryName)] : [Substring(role.commonDirectoryName), "共享文稿"]
            guard parts.count == 2, allowedDirs.contains(parts[0]), parts[1] == Substring(sharedURL.lastPathComponent) else { throw CourseOwnedFileError.courseRootUnavailable }
            if courseItemMemberships.contains(where: { $0.courseID == courseID && $0.itemID == itemID && $0.courseRelativePath != nil }) { return }
            let sharedInfo = try await courseProjectFileWorker.validatedRegularSource(expectedSharedURL)
            let sharedSnap = try await courseProjectFileWorker.stableSnapshot(at: sharedInfo.url, expectedIdentity: sharedInfo.identity)
            if importedItems[itemIndex].contentDigest == nil { importedItems[itemIndex].contentDigest = sharedSnap.sha256 }
            let materialDir = try await courseProjectFileWorker.ensureRealDirectory(courseRoot.appendingPathComponent(role.directoryName, isDirectory: true), inside: courseRoot)
            let linkURL = try resolvedCourseImportTarget(fileName: sharedURL.lastPathComponent, destinationDirectory: materialDir, role: role, conflictResolution: conflictResolution == .replace ? .cancel : conflictResolution)
            guard let linkRel = PathPolicy.relativePath(of: linkURL, inside: courseRoot) else { throw CourseOwnedFileError.unsafeCoursePath }
            let (txDir, txDirID) = try createAndVerifyTransactionDirectory(transactionID: UUID(), inside: courseRoot), preparedLinkURL = txDir.appendingPathComponent("prepared-link")
            var linkIdentity: ImportedFileIdentity?
            let prevMemberships = courseItemMemberships
            do {
                let preparedID = try await courseProjectFileWorker.prepareSymbolicLink(at: preparedLinkURL, destinationURL: expectedSharedURL)
                linkIdentity = preparedID
                try courseProjectMutationHook(.afterSharedLinkPrepareBeforeJournalIdentity)
                try await placeSymbolicLinkWithHook(from: preparedLinkURL, to: linkURL, destination: expectedSharedURL, allowedRoot: courseRoot, identity: preparedID, hook: .afterSharedLinkPlacementBeforeJournal)
                if let idx = courseItemMemberships.firstIndex(where: { $0.courseID == courseID && $0.itemID == itemID && $0.courseRelativePath == nil }) {
                    (courseItemMemberships[idx].courseRelativePath, courseItemMemberships[idx].entryIdentity) = (linkRel, preparedID)
                } else { courseItemMemberships.append(CourseItemMembership(courseID: courseID, itemID: itemID, courseRelativePath: linkRel, entryIdentity: preparedID)) }
                guard await persistWorkspaceNow() else { throw CourseOwnedFileError.workspaceSaveFailed }
                await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.sharedTxCleanupNames)
                invalidateAgentContext()
            } catch {
                courseItemMemberships = prevMemberships
                await cleanupSymbolicLinks([(linkURL, txDir.appendingPathComponent("link-cleanup"), linkIdentity), (preparedLinkURL, txDir.appendingPathComponent("prepared-link-cleanup"), linkIdentity)], destinationURL: expectedSharedURL)
                await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.sharedTxCleanupNames)
                throw error
            }
        }
    }

    func courseFileSnapshotRunsOffMainForSelfCheck(_ url: URL) throws -> Bool {
        let evidence = try runSelfCheck { try await self.courseProjectFileWorker.snapshotWithThreadEvidence(at: url) }
        return evidence.snapshot.byteCount > 0 && !evidence.ranOnMainThread
    }
    func portableAdoptionReadRunsOffMainForSelfCheck() -> Bool {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return lastPortableAdoptionReadRanOnMainThread == false
    }
    func moveCourseOwnedItemForSelfCheck(itemID: String, toCourseID courseID: UUID, conflictResolution: CourseFileConflictResolution = .cancel) throws -> CourseOwnedFileImportResult {
        try runSelfCheck { try await self.moveCourseOwnedItem(itemID: itemID, toCourseID: courseID, conflictResolution: conflictResolution) }
    }

    func shareCourseOwnedItemForSelfCheck(itemID: String, withCourseID courseID: UUID, conflictResolution: CourseFileConflictResolution = .cancel, usesBackgroundWorkspacePersistence: Bool = false, requiringUnchangedCourseID: UUID? = nil) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
#if DEBUG
        let prevMode = usesBackgroundWorkspacePersistenceForSelfCheck
        usesBackgroundWorkspacePersistenceForSelfCheck = usesBackgroundWorkspacePersistence
        defer { usesBackgroundWorkspacePersistenceForSelfCheck = prevMode }
#endif
        let additional = requiringUnchangedCourseID.map { Set([$0]) } ?? []
        try waitForCourseFileOperation {
            if !additional.isEmpty { try self.beginCourseFileMutation(courseIDs: additional) }
            defer { self.finishCourseFileMutation(courseIDs: additional) }
            try await self.shareCourseOwnedItem(itemID: itemID, withCourseID: courseID, conflictResolution: conflictResolution)
        }
    }

    func transactCourseOwnedFile(
        courseID: UUID, role: CourseOwnedFileRole, fileName: String,
        sourceURL: URL?, sourceIdentity: ImportedFileIdentity?, generatedData: Data?,
        conflictResolution: CourseFileConflictResolution = .cancel, preservingItemID: String? = nil, additionalCourseIDs: Set<UUID> = []
    ) async throws -> CourseOwnedFileImportResult {
        try await withCourseFileMutation(courseIDs: additionalCourseIDs.union([courseID]), itemIDs: preservingItemID.map { [$0] } ?? []) {
            guard let root = courseRootURL(for: courseID), let canonicalRoot = try? PathPolicy.existingDirectory(root),
                  let canonicalRootID = importedFileIdentityResolver(canonicalRoot) else { throw CourseOwnedFileError.courseRootUnavailable }
            if let sourceURL, PathPolicy.contains(canonicalRoot, sourceURL) { throw CourseOwnedFileError.sourceAlreadyInsideCourse }
            guard isSupportedCourseFileName(fileName, role: role) else { throw CourseOwnedFileError.unsupportedFile }
            let destinationDir = try realCourseOwnedDirectory(canonicalRoot.appendingPathComponent(role.directoryName, isDirectory: true), inside: canonicalRoot, createIfMissing: true)
            guard let destinationDirID = importedFileIdentityResolver(destinationDir) else { throw CourseOwnedFileError.unsafeCoursePath }
            let targetURL = try resolvedCourseImportTarget(fileName: fileName, destinationDirectory: destinationDir, role: role, conflictResolution: conflictResolution)
            guard PathPolicy.contains(destinationDir, targetURL, includingRoot: false), PathPolicy.contains(canonicalRoot, targetURL, includingRoot: false),
                  let targetRel = PathPolicy.relativePath(of: targetURL, inside: canonicalRoot) else { throw CourseOwnedFileError.unsafeCoursePath }
            let replacingItemIndex = try replacementItemIndex(at: targetURL, courseID: courseID, conflictResolution: conflictResolution)
            let replacementTargetItemID = replacingItemIndex.map { importedItems[$0].id }
            let replacesExistingTarget = conflictResolution == .replace && FileManager.default.fileExists(atPath: targetURL.path)
            if replacesExistingTarget, role == .note { try await captureNoteReplacementBackupOrConfirm(at: targetURL, itemID: replacementTargetItemID ?? preservingItemID ?? Self.makeImportedItemID()) }
            guard importedFileIdentityResolver(canonicalRoot) == canonicalRootID, importedFileIdentityResolver(destinationDir) == destinationDirID,
                  PathPolicy.isSame(canonicalRoot, canonicalRoot.resolvingSymlinksInPath()), PathPolicy.isSame(destinationDir, destinationDir.resolvingSymlinksInPath()) else { throw CourseOwnedFileError.unsafeCoursePath }

            let sourceSnapshot: CourseFileSnapshot
            if let sourceURL, let sourceIdentity {
                do { sourceSnapshot = try await courseProjectFileWorker.stableSnapshot(at: sourceURL, expectedIdentity: sourceIdentity) } catch { throw CourseOwnedFileError.sourceIdentityChanged }
            } else if let generatedData { sourceSnapshot = await courseProjectFileWorker.snapshot(of: generatedData) }
            else { throw CourseOwnedFileError.verificationFailed }
            let payloadData: Data?
            let movingNote = role == .note && preservingItemID != nil && sourceURL != nil
            if movingNote, let sourceURL {
                payloadData = try await courseProjectFileWorker.movedNoteData(at: sourceURL, snapshot: sourceSnapshot, to: destinationDir, workspace: workspaceDirectory)
            } else if let sourceURL {
                payloadData = try await courseProjectFileWorker.prepareHTMLImport(at: sourceURL) ?? generatedData
            } else { payloadData = generatedData }
            let payloadSnapshot: CourseFileSnapshot
            if let payloadData { payloadSnapshot = await courseProjectFileWorker.snapshot(of: payloadData) } else { payloadSnapshot = sourceSnapshot }

            let (txDir, txDirID) = try createAndVerifyTransactionDirectory(transactionID: UUID(), inside: canonicalRoot)
            let payloadURL = txDir.appendingPathComponent("payload", isDirectory: false)
            let replacementQuarantineURL = txDir.appendingPathComponent("replaced-target", isDirectory: false)
            let replacementRollbackURL = txDir.appendingPathComponent("replacement-rollback", isDirectory: false)
            let itemID = replacementTargetItemID ?? preservingItemID ?? Self.makeImportedItemID()
            let retiredSourceItemID = preservingItemID.flatMap { replacementTargetItemID != nil && replacementTargetItemID != $0 ? $0 : nil }
            let restoreState = makeTransactFileRollback(remappedIDs: Set([itemID, retiredSourceItemID].compactMap { $0 }))
            var stagedIdentity: ImportedFileIdentity?, placedTargetIdentity: ImportedFileIdentity?, replacedTargetIdentity: ImportedFileIdentity?
            var replacedTargetSnapshot: CourseFileSnapshot?, replacedRollbackIdentity: ImportedFileIdentity?, replacedTrashPath: String?, workspaceCommitted = false

            do {
                try courseProjectMutationHook(.beforeCourseFileStagingCopy)
                stagedIdentity = try await courseProjectFileWorker.copyAndVerify(from: sourceURL, generatedData: payloadData, to: payloadURL, expectedSnapshot: payloadSnapshot)
                try courseProjectMutationHook(.afterCourseFileStagingCopy)
                if let sourceURL, let sourceIdentity {
                    do { _ = try await courseProjectFileWorker.stableSnapshot(at: sourceURL, expectedIdentity: sourceIdentity, expectedSnapshot: sourceSnapshot) } catch { throw CourseOwnedFileError.sourceIdentityChanged }
                }
                if replacesExistingTarget {
                    guard let replacementID = importedFileIdentityResolver(targetURL) else { throw CourseOwnedFileError.targetConflict(targetURL) }
                    let replacementSnap = try await courseProjectFileWorker.stableSnapshot(at: targetURL, expectedIdentity: replacementID)
                    (replacedTargetIdentity, replacedTargetSnapshot) = (replacementID, replacementSnap)
                    let rollbackID = try await courseProjectFileWorker.reserveRollbackFile(at: replacementRollbackURL)
                    try courseProjectMutationHook(.afterCourseFileRollbackArtifactCreationBeforeJournalIdentity)
                    replacedRollbackIdentity = rollbackID
                    try await courseProjectFileWorker.isolateVerifiedReplacement(from: targetURL, to: replacementQuarantineURL, expectedSourceIdentity: replacementID, expectedSourceDirectoryIdentity: destinationDirID, expectedDestinationDirectoryIdentity: txDirID)
                    try courseProjectMutationHook(.afterCourseFileReplacementIsolationBeforeJournal)
                    _ = try await courseProjectFileWorker.stableSnapshot(at: replacementQuarantineURL, expectedIdentity: replacementID, expectedSnapshot: replacementSnap)
                    try await courseProjectFileWorker.fillReservedRollbackFile(from: replacementQuarantineURL, to: replacementRollbackURL, expectedDestinationIdentity: rollbackID, expectedSnapshot: replacementSnap)
                    try courseProjectMutationHook(.afterCourseFileReplacementRollbackCopyBeforeJournal)
                    let trashURL = try await courseProjectFileWorker.moveReplacedFileToTrash(at: replacementQuarantineURL, selfCheckDestination: txDir.appendingPathComponent("trashed-replaced-target"))
                    _ = try await courseProjectFileWorker.stableSnapshot(at: trashURL, expectedIdentity: replacementID, expectedSnapshot: replacementSnap)
                    try courseProjectMutationHook(.afterCourseFileReplacementTrashMoveBeforeJournal)
                    replacedTrashPath = trashURL.path
                    try courseProjectMutationHook(.afterCourseFileReplacementTrashed)
                }

                try courseProjectMutationHook(.beforeCourseFileAtomicPlacement)
                let targetIdentity: ImportedFileIdentity
                do {
                    targetIdentity = try await courseProjectFileWorker.placeWithoutReplacement(from: payloadURL, to: targetURL, courseRoot: canonicalRoot, destinationDirectory: destinationDir, expectedDestinationIdentity: destinationDirID, expectedSnapshot: payloadSnapshot, beforeRename: { try self.courseProjectMutationHook(.afterCourseFileDestinationValidationBeforeRename) })
                } catch CourseProjectFileWorkerError.targetExists { throw CourseOwnedFileError.targetConflict(targetURL) }
                catch { throw CourseOwnedFileError.verificationFailed }
                try courseProjectMutationHook(.afterCourseFileAtomicPlacement)

                let resolvedTarget = targetURL.resolvingSymlinksInPath().standardizedFileURL
                guard PathPolicy.isSame(targetURL, resolvedTarget), PathPolicy.contains(destinationDir, resolvedTarget, includingRoot: false),
                      PathPolicy.contains(canonicalRoot, resolvedTarget, includingRoot: false), targetIdentity == stagedIdentity else { throw CourseOwnedFileError.verificationFailed }
                placedTargetIdentity = targetIdentity
                func revalidateTarget() async throws {
                    _ = try await revalidatedCourseFileTargetInBackground(courseID: courseID, expectedRoot: canonicalRoot, expectedRootIdentity: canonicalRootID, role: role, expectedDestinationIdentity: destinationDirID, targetURL: resolvedTarget, expectedIdentity: targetIdentity, expectedSnapshot: payloadSnapshot)
                }
                try await revalidateTarget()

                let targetInfo = try await courseProjectFileWorker.metadata(at: resolvedTarget)
                if let retiredSourceItemID {
                    replaceItemIDEverywhere(retiredSourceItemID, with: itemID)
                    importedItems.removeAll { $0.id == retiredSourceItemID }
                }
                let itemStorage = StudyItemStorage.courseOwned(ownerCourseID: courseID, relativePath: targetRel)
                let existingIndex = importedItems.firstIndex { $0.id == itemID } ?? importedItems.firstIndex { $0.storage == itemStorage }
                let committedItemID = existingIndex.map { importedItems[$0].id } ?? itemID, prevRev = existingIndex.map { importedItems[$0].contentRevision }
                let item = StudyItem(
                    id: committedItemID, title: resolvedTarget.deletingPathExtension().lastPathComponent, subtitle: resolvedTarget.lastPathComponent,
                    kind: StudyItemKind.detect(from: resolvedTarget), urlPath: resolvedTarget.path, importedFileIdentity: targetIdentity,
                    isSample: false, isNotebookNote: role == .note, appearsInMaterials: role == .material, storage: itemStorage,
                    contentRevision: replacingItemIndex == nil && !movingNote ? (prevRev ?? 1) : (prevRev ?? 0) &+ 1,
                    contentDigest: payloadSnapshot.sha256, fileByteCount: targetInfo.byteCount, fileModificationTimeNanoseconds: targetInfo.modificationTimeNanoseconds
                )
                let membership = CourseItemMembership(courseID: courseID, itemID: committedItemID, courseRelativePath: targetRel, entryIdentity: targetIdentity, documentIdentifier: targetInfo.identity == targetIdentity ? courseFileDocumentIdentifier(at: resolvedTarget) : nil)
                if let existingIndex {
                    importedItems[existingIndex] = item
                    courseItemMemberships.removeAll { $0.itemID == item.id }
                } else { importedItems.append(item) }
                courseItemMemberships.append(membership)
                if role == .note { noteBackingContentDigestsByItemID[committedItemID] = payloadSnapshot.sha256 }

                try courseProjectMutationHook(.beforeCourseFileWorkspaceSave)
                try await revalidateTarget()
                if movingNote, let sourceURL, let sourceIdentity, let preservingItemID {
                    guard noteReadyToMove(preservingItemID) else { throw CourseOwnedFileError.itemBusy }
                    _ = try await courseProjectFileWorker.stableSnapshot(at: sourceURL, expectedIdentity: sourceIdentity, expectedSnapshot: sourceSnapshot)
                }
                guard await persistWorkspaceNow() else { throw CourseOwnedFileError.workspaceSaveFailed }
                workspaceCommitted = true

                var sourceCleanupPending = false
                if movingNote, let sourceURL, let sourceIdentity {
                    acceptMovedNote(committedItemID, data: payloadData, snapshot: payloadSnapshot)
                    // Never remove an external file that was only referenced from the library.
                    if let library = courseLibraryRootURL, PathPolicy.contains(library, sourceURL, includingRoot: false) {
                        let trash = contentSourceTrashMover
                        let quarantine = sourceURL.deletingLastPathComponent().appendingPathComponent(".weibei-move-\(UUID().uuidString)")
                        let cleanup = await courseProjectFileWorker.isolateAndRemoveVerifiedFile(at: sourceURL, quarantineURL: quarantine, expectedIdentity: sourceIdentity, expectedSnapshot: sourceSnapshot, remover: { _ = try trash($0) })
                        if case .removed = cleanup {} else {
                            sourceCleanupPending = true
                            showImportantOperationError(ui("笔记已移入目标课程，旧位置的副本未能移入废纸篓。", "The note was moved, but its previous copy could not be trashed."))
                        }
                    }
                }
                if let rollbackID = replacedRollbackIdentity, let replacedSnap = replacedTargetSnapshot {
                    do { try await courseProjectFileWorker.removeVerifiedFile(at: replacementRollbackURL, expectedIdentity: rollbackID, expectedSnapshot: replacedSnap, beforeRemoval: { try self.courseProjectMutationHook(.afterCourseFileCleanupValidationBeforeIsolation) }) } catch { sourceCleanupPending = true }
                }
                if let replacedTrashPath {
                    do { try await courseProjectFileWorker.finishSelfCheckTrash(at: URL(fileURLWithPath: replacedTrashPath)) } catch { sourceCleanupPending = true }
                }
                if !sourceCleanupPending { await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.courseFileTxCleanupNames) }
                courseDocumentSearchIndex.schedule([item])
                invalidateAgentContext()
                return CourseOwnedFileImportResult(item: item, sourceCleanupPending: sourceCleanupPending)
            } catch {
                if !workspaceCommitted {
                    restoreState()
                    let sourceStillVerified: Bool
                    if let sourceURL, let sourceIdentity {
                        sourceStillVerified = (try? await courseProjectFileWorker.stableSnapshot(at: sourceURL, expectedIdentity: sourceIdentity, expectedSnapshot: sourceSnapshot)) != nil
                    } else { sourceStillVerified = false }
                    if sourceStillVerified, let expectedID = placedTargetIdentity ?? stagedIdentity, FileManager.default.fileExists(atPath: targetURL.path) {
                        _ = await courseProjectFileWorker.isolateAndRemoveVerifiedFile(at: targetURL, quarantineURL: txDir.appendingPathComponent("target-quarantine", isDirectory: false), expectedIdentity: expectedID, expectedSnapshot: payloadSnapshot, remover: { try FileManager.default.removeItem(at: $0) })
                    }
                    if replacedTargetIdentity != nil, replacedTargetSnapshot != nil, sourceStillVerified, !FileManager.default.fileExists(atPath: targetURL.path),
                       let restoreURL = ([replacementQuarantineURL, replacementRollbackURL] + (replacedTrashPath.map { [URL(fileURLWithPath: $0)] } ?? [])).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                        _ = await courseProjectFileWorker.restoreIsolatedFile(from: restoreURL, to: targetURL)
                    }
                    await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.courseFileTxCleanupNames)
                }
                throw error
            }
        }
    }

    private func captureNoteReplacementBackupOrConfirm(at targetURL: URL, itemID: String) async throws {
        do { _ = try NoteBackupRing.capture(sourceURL: targetURL, itemID: itemID, rootURL: noteBackupRootURL) } catch {
            WeiBeiLog.noteRepair.error("code=note_backup_failed path=\(targetURL.path, privacy: .private) reason=\(error.localizedDescription, privacy: .private)")
            guard await userOperationRisks.confirm(
                title: ui("仍然替换这份笔记？", "Replace this note anyway?"), actionLabel: ui("替换笔记", "Replace Note"),
                message: ui("无法把“\(targetURL.lastPathComponent)”加入笔记备份。继续会替换它；魏碑仍会尝试把原文件移到废纸篓，但备份中可能找不到旧版本。", "WeiBei could not add \(targetURL.lastPathComponent) to note backups. Continuing replaces it. WeiBei will still attempt to move the original to Trash, but the old version may not be available in note backups."),
                context: confirmedFileImport?.stage == .importing ? .fileImport : .workspace
            ) else { throw CancellationError() }
        }
    }

    private func makeTransactFileRollback(remappedIDs: Set<String>) -> @MainActor () -> Void {
        let rollbackCore = captureCoreCourseRollback()
        let s1 = (notesByItemID, pendingNoteWritesByItemID, lastSelfWrittenNoteDigestsByItemID, loadedCourseNoteTextByItemID, selectedItemID, activeNotebookItemID, courseWorkspaceTargetItemID)
        let s2 = (noteSourceLinks, studyLocationsByItemID, studyLocationsByCourseID, studySessions, selectionAskThreads, notebookCreationDraft)
        let s3 = (pendingNotePersistenceByItemID, backNavigationStack, forwardNavigationStack)
        return { [self] in
            rollbackCore()
            replaceNoteDrafts(s1.0)
            (pendingNoteWritesByItemID, lastSelfWrittenNoteDigestsByItemID, loadedCourseNoteTextByItemID, selectedItemID, activeNotebookItemID, courseWorkspaceTargetItemID) = (s1.1, s1.2, s1.3, s1.4, s1.5, s1.6)
            (noteSourceLinks, studyLocationsByItemID, studyLocationsByCourseID, studySessions, selectionAskThreads, notebookCreationDraft) = s2
            (backNavigationStack, forwardNavigationStack) = (s3.1, s3.2)
            for id in remappedIDs { pendingNotePersistenceTasks.removeValue(forKey: id)?.cancel() }
            pendingNotePersistenceByItemID = s3.0
            for id in remappedIDs { if let pending = s3.0[id] { scheduleNotePersistence(pending.markdown, for: pending.item) } }
        }
    }

    // MARK: - File Validation, Transaction Cleanup & Orphan Recovery

    func isSupportedCourseFileName(_ fileName: String, role: CourseOwnedFileRole) -> Bool {
        guard !fileName.isEmpty, fileName != ".", fileName != "..", URL(fileURLWithPath: fileName).lastPathComponent == fileName else { return false }
        let fileURL = URL(fileURLWithPath: fileName)
        return role == .material ? Self.isSupportedCourseFile(fileURL) : Self.isMarkdownFile(fileURL)
    }

    private func resolvedCourseImportTarget(fileName: String, destinationDirectory: URL, role: CourseOwnedFileRole, conflictResolution: CourseFileConflictResolution) throws -> URL {
        let requestedName: String
        switch conflictResolution {
        case .cancel, .replace: requestedName = fileName
        case .keepBoth(let preferred): requestedName = preferred?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fileName
        }
        guard isSupportedCourseFileName(requestedName, role: role) else { throw CourseOwnedFileError.unsupportedFile }
        let requested = destinationDirectory.appendingPathComponent(requestedName, isDirectory: false).standardizedFileURL
        guard case .keepBoth = conflictResolution, FileManager.default.fileExists(atPath: requested.path) else { return requested }
        let (stem, ext) = (requested.deletingPathExtension().lastPathComponent, requested.pathExtension)
        for suffix in 2...9_999 {
            let candidate = destinationDirectory.appendingPathComponent(ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        throw CourseOwnedFileError.targetConflict(requested)
    }

    private func replacementItemIndex(at targetURL: URL, courseID: UUID, conflictResolution: CourseFileConflictResolution) throws -> Int? {
        let exists = FileManager.default.fileExists(atPath: targetURL.path)
        guard case .replace = conflictResolution else {
            if exists { throw CourseOwnedFileError.targetConflict(targetURL) }
            return nil
        }
        guard exists else { return nil }
        let membership = courseItemMemberships.first { $0.courseID == courseID && $0.courseRelativePath.map { PathPolicy.isSame(targetURL, courseRootURL(for: courseID)?.appendingPathComponent($0) ?? targetURL) } == true }
        guard let membership, let index = importedItems.firstIndex(where: { $0.id == membership.itemID }) else { return nil }
        if case .common = importedItems[index].storage { throw CourseOwnedFileError.replacementTargetIsShared }
        return index
    }

    private func isRealNonSymlinkDirectory(at url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey])
        return v?.isDirectory == true && v?.isSymbolicLink != true && v?.isAliasFile != true && !FileWorker.isSymbolicLink(at: url) && PathPolicy.isSame(url, url.resolvingSymlinksInPath())
    }

    private func realCourseOwnedDirectory(_ rawDirectory: URL, inside parent: URL, createIfMissing: Bool) throws -> URL {
        if !FileManager.default.fileExists(atPath: rawDirectory.path) {
            guard createIfMissing else { throw CourseOwnedFileError.unsafeCoursePath }
            try FileManager.default.createDirectory(at: rawDirectory, withIntermediateDirectories: false)
        }
        let v = try rawDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey])
        guard v.isDirectory == true, v.isSymbolicLink != true, v.isAliasFile != true else { throw CourseOwnedFileError.unsafeCoursePath }
        let directory = try PathPolicy.existingDirectory(rawDirectory)
        guard PathPolicy.isSame(rawDirectory.standardizedFileURL, directory), PathPolicy.contains(parent, directory, includingRoot: false) else { throw CourseOwnedFileError.unsafeCoursePath }
        return directory
    }

    private func createAndVerifyTransactionDirectory(transactionID: UUID, inside root: URL) throws -> (url: URL, identity: ImportedFileIdentity) {
        let metadata = try realCourseOwnedDirectory(root.appendingPathComponent(".weibei", isDirectory: true), inside: root, createIfMissing: false)
        let transactions = try realCourseOwnedDirectory(metadata.appendingPathComponent("transactions", isDirectory: true), inside: metadata, createIfMissing: true)
        let txDir = transactions.appendingPathComponent(transactionID.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: txDir, withIntermediateDirectories: false)
        let verified = try realCourseOwnedDirectory(txDir, inside: transactions, createIfMissing: false)
        guard let identity = importedFileIdentityResolver(verified) else { throw CourseOwnedFileError.unsafeCoursePath }
        return (verified, identity)
    }

    func courseFileSnapshot(at url: URL) throws -> CourseFileSnapshot {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256(), byteCount: UInt64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
            byteCount += UInt64(chunk.count)
        }
        return CourseFileSnapshot(byteCount: byteCount, sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    func courseFileDocumentIdentifier(at url: URL) -> UInt64? {
        guard let value = try? url.resourceValues(forKeys: [.documentIdentifierKey]).documentIdentifier, value >= 0 else { return nil }
        return UInt64(value)
    }

    private func revalidatedCourseFileTargetInBackground(courseID: UUID, expectedRoot: URL, expectedRootIdentity: ImportedFileIdentity, role: CourseOwnedFileRole, expectedDestinationIdentity: ImportedFileIdentity, targetURL: URL, expectedIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot) async throws -> URL {
        guard let registeredRoot = courseRootURL(for: courseID), let canonicalRoot = try? PathPolicy.existingDirectory(registeredRoot),
              PathPolicy.isSame(canonicalRoot, expectedRoot), importedFileIdentityResolver(canonicalRoot) == expectedRootIdentity,
              let destinationDir = try? realCourseOwnedDirectory(canonicalRoot.appendingPathComponent(role.directoryName, isDirectory: true), inside: canonicalRoot, createIfMissing: false),
              importedFileIdentityResolver(destinationDir) == expectedDestinationIdentity else { throw CourseOwnedFileError.unsafeCoursePath }
        let expectedTarget = destinationDir.appendingPathComponent(targetURL.lastPathComponent, isDirectory: false).standardizedFileURL
        let resolved = expectedTarget.resolvingSymlinksInPath().standardizedFileURL
        guard PathPolicy.isSame(expectedTarget, targetURL), PathPolicy.isSame(expectedTarget, resolved), PathPolicy.contains(destinationDir, resolved, includingRoot: false),
              PathPolicy.contains(expectedRoot, resolved, includingRoot: false), importedFileIdentityResolver(resolved) == expectedIdentity else { throw CourseOwnedFileError.unsafeCoursePath }
        do { _ = try await courseProjectFileWorker.stableSnapshot(at: resolved, expectedIdentity: expectedIdentity, expectedSnapshot: expectedSnapshot) } catch { throw CourseOwnedFileError.verificationFailed }
        return resolved
    }

    private func safelyRemoveTransactionDirectoryInBackground(_ transactionDirectory: URL, expectedIdentity: ImportedFileIdentity, allowedNames: Set<String>) async {
        await Task.detached(priority: .utility) {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey]
            guard FileWorker.identity(at: transactionDirectory) == expectedIdentity,
                  let entries = try? FileManager.default.contentsOfDirectory(at: transactionDirectory, includingPropertiesForKeys: Array(keys), options: []),
                  entries.allSatisfy({ allowedNames.contains($0.lastPathComponent) }) else { return }
            for entry in entries {
                guard let v = try? entry.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true, v.isAliasFile != true else { return }
            }
            for entry in entries { try? FileManager.default.removeItem(at: entry) }
            if (try? FileManager.default.contentsOfDirectory(atPath: transactionDirectory.path).isEmpty) == true { try? FileManager.default.removeItem(at: transactionDirectory) }
        }.value
    }

    /// H1：含 `replaced-target` / `replacement-rollback` 等用户内容崩溃备份的目录绝不误删；
    /// 其余仅当条目全部属于已知 staging/废件白名单时才清。
    @discardableResult
    func silentlyCleanupOrphanCourseTransactions() -> Bool {
        let fm = FileManager.default
        let safeNames: Set<String> = ["journal.json", "payload", "course-note.json", "shared.json", "shared-link.json", "shared-link-removal.json", "prepared-link", "prepared-owner-link", "prepared-added-link", "prepared-link-cleanup", "isolated-link", "isolated-link-cleanup", "link-cleanup", "target-quarantine"]
        let protectedNames: Set<String> = ["replaced-target", "replacement-rollback", "trashed-replaced-target"]
        for course in courses {
            guard let root = courseRootURL(for: course.id), let canonical = try? PathPolicy.existingDirectory(root) else { continue }
            let transactions = canonical.appendingPathComponent(".weibei/transactions", isDirectory: true)
            guard fm.fileExists(atPath: transactions.path), let children = try? fm.contentsOfDirectory(at: transactions, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { continue }
            for child in children {
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    try? fm.removeItem(at: child)
                    continue
                }
                guard let entries = try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey], options: []) else { continue }
                let names = Set(entries.map(\.lastPathComponent))
                if !names.isDisjoint(with: protectedNames) { _ = tryRestoreReplacedTargetFromOrphanTransaction(child, courseRoot: canonical) }
                else if names.isSubset(of: safeNames) { try? fm.removeItem(at: child) }
            }
            if (try? fm.contentsOfDirectory(at: transactions, includingPropertiesForKeys: nil).isEmpty) == true { try? fm.removeItem(at: transactions) }
        }
        return restoreOrphanCourseRootTrashIsolations()
    }

    @discardableResult
    private func tryRestoreReplacedTargetFromOrphanTransaction(_ txDir: URL, courseRoot: URL) -> Bool {
        let fm = FileManager.default, replacedURL = txDir.appendingPathComponent("replaced-target", isDirectory: false)
        guard fm.fileExists(atPath: replacedURL.path), let journalData = try? Data(contentsOf: txDir.appendingPathComponent("journal.json", isDirectory: false)),
              let journal = try? JSONDecoder().decode(OrphanCourseFileTransactionJournal.self, from: journalData),
              let relativePath = journal.targetRelativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !relativePath.isEmpty,
              let targetURL = Self.backgroundRawRelativeURL(relativePath, inside: courseRoot), !fm.fileExists(atPath: targetURL.path) else { return false }
        if let expectedID = journal.replacedTargetIdentity, importedFileIdentityResolver(replacedURL) != expectedID { return false }
        if let expectedSnap = journal.replacedTargetSnapshot {
            let data = (try? Data(contentsOf: replacedURL)) ?? Data()
            guard Self.noteContentDigest(data) == expectedSnap.sha256, UInt64(data.count) == expectedSnap.byteCount else { return false }
        }
        guard FileWorker.renameWithoutReplacement(from: replacedURL, to: targetURL) else { return false }
        if let remaining = try? fm.contentsOfDirectory(at: txDir, includingPropertiesForKeys: nil), remaining.allSatisfy({ Self.courseFileTxCleanupNames.contains($0.lastPathComponent) }) { try? fm.removeItem(at: txDir) }
        return true
    }

    func cleanupPersistedCourseTrashReceipts() {
        pendingCourseTrashReceiptCleanups.removeAll { !persistedWorkspaceCourseIDs.contains($0.courseID) && FileWorker.cleanupCourseTrashReceipt($0, identityResolver: importedFileIdentityResolver) }
    }

    @discardableResult
    private func restoreOrphanCourseRootTrashIsolations() -> Bool {
        var recovered: [CourseTrashReceiptCleanup] = [], seen = Set<UUID>()
        for course in courses {
            if let recovery = FileWorker.recoverCourseTrashReceipt(for: course, resolvedRootURL: courseRootURL(for: course.id), courseLibraryRootURL: courseLibraryRootURL, identityResolver: importedFileIdentityResolver),
               seen.insert(recovery.courseID).inserted { recovered.append(recovery) }
        }
        for recovery in recovered {
            removeCourseLocalRegistration(recovery.courseID)
            pendingCourseTrashReceiptCleanups.append(recovery)
        }
        return !recovered.isEmpty
    }

    nonisolated static func backgroundRawRelativeURL(_ relativePath: String, inside root: URL) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, components.first != ".weibei", !components.contains("."), !components.contains("..") else { return nil }
        let candidate = components.reduce(root) { $0.appendingPathComponent($1, isDirectory: false) }.standardizedFileURL
        return PathPolicy.contains(root, candidate, includingRoot: false) ? candidate : nil
    }

    private func readTransactionEntry(at url: URL) -> TransactionDirectoryFingerprint.Entry? {
        guard let v = try? url.resourceValues(forKeys: Self.txFingerprintKeys), v.isSymbolicLink != true, let identity = importedFileIdentityResolver(url) else { return nil }
        if v.isDirectory == true && v.isRegularFile != true { return .init(kind: .directory, identity: identity, data: nil) }
        if v.isRegularFile == true && v.isDirectory != true, let size = v.fileSize, size <= 1_048_576, let data = try? Data(contentsOf: url) { return .init(kind: .regularFile, identity: identity, data: data) }
        return nil
    }

    private func transactionDirectoryFingerprint(at root: URL) -> TransactionDirectoryFingerprint? {
        guard let rootEntry = readTransactionEntry(at: root), rootEntry.kind == .directory else { return nil }
        var encounteredError = false
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(Self.txFingerprintKeys), options: [], errorHandler: { _, _ in
            encounteredError = true
            return false
        }) else { return nil }
        let rootComponents = root.standardizedFileURL.pathComponents
        var entries: [String: TransactionDirectoryFingerprint.Entry] = [:]
        for case let entryURL as URL in enumerator {
            let entryComponents = entryURL.standardizedFileURL.pathComponents
            guard entryComponents.count > rootComponents.count, Array(entryComponents.prefix(rootComponents.count)) == rootComponents,
                  let entry = readTransactionEntry(at: entryURL) else { return nil }
            entries[entryComponents.dropFirst(rootComponents.count).joined(separator: "/")] = entry
        }
        return encounteredError ? nil : TransactionDirectoryFingerprint(rootIdentity: rootEntry.identity, entriesByRelativePath: entries)
    }

    private func safelyRemoveTransactionDirectory(at root: URL, expected: TransactionDirectoryFingerprint) {
        guard transactionDirectoryFingerprint(at: root) == expected, (try? courseProjectMutationHook(.beforeOwnedRollbackCleanup)) != nil else { return }
        let depth: (String) -> Int = { $0.split(separator: "/", omittingEmptySubsequences: true).count }
        let urlFor: (String) -> URL = { $0.split(separator: "/", omittingEmptySubsequences: true).reduce(root) { $0.appendingPathComponent(String($1)) } }
        for (rel, entry) in expected.entriesByRelativePath.filter({ $0.value.kind == .regularFile }).sorted(by: { depth($0.key) > depth($1.key) }) {
            let fileURL = urlFor(rel)
            guard readTransactionEntry(at: fileURL) == entry, fileURL.withUnsafeFileSystemRepresentation({ $0.map { Darwin.unlink($0) == 0 } ?? false }) else { return }
        }
        for (rel, entry) in expected.entriesByRelativePath.filter({ $0.value.kind == .directory }).sorted(by: { depth($0.key) > depth($1.key) }) {
            let dirURL = urlFor(rel)
            guard readTransactionEntry(at: dirURL) == entry, dirURL.withUnsafeFileSystemRepresentation({ $0.map { Darwin.rmdir($0) == 0 } ?? false }) else { return }
        }
        guard importedFileIdentityResolver(root) == expected.rootIdentity else { return }
        root.withUnsafeFileSystemRepresentation { path in
            if let path { _ = Darwin.rmdir(path) }
        }
    }

    // MARK: - Root Validation, Restoration & Discovery

    private func guardSafeRoot(_ root: URL) throws {
        let protected = [URL(fileURLWithPath: "/", isDirectory: true), URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first].compactMap { $0?.resolvingSymlinksInPath().standardizedFileURL }
        if protected.contains(where: { PathPolicy.contains(root, $0) }) || PathPolicy.overlaps(root, workspaceDirectory) { throw CourseProjectRootError.dangerousRoot }
    }

    func validateLibraryRoot(_ root: URL) throws {
        try guardSafeRoot(root)
        for course in courses {
            let candidates = [resolvedCourseRootURLs[course.id], course.sourceRootRelativePath.flatMap { PathPolicy.resolvedRelativePath($0, inside: root) }].compactMap { $0 }
            if candidates.contains(where: { PathPolicy.isSame($0, root) || PathPolicy.contains($0, root, includingRoot: false) }) { throw CourseProjectRootError.overlappingRoot }
        }
    }

    private func validateCourseProjectRoot(_ root: URL, identity: ImportedFileIdentity?, mustBeInsideLibrary: Bool, excludingCourseID: UUID? = nil) throws {
        try guardSafeRoot(root)
        if let libraryRoot = courseLibraryRootURL {
            if PathPolicy.isSame(root, libraryRoot) || PathPolicy.contains(root, libraryRoot, includingRoot: false) || Self.reservedCommonDirs.contains(where: { PathPolicy.overlaps(root, libraryRoot.appendingPathComponent($0, isDirectory: true)) }) { throw CourseProjectRootError.dangerousRoot }
            if mustBeInsideLibrary, !PathPolicy.contains(libraryRoot, root, includingRoot: false) { throw CourseProjectRootError.rootOutsideLibrary }
        } else if mustBeInsideLibrary { throw courseLibraryRootPath == nil ? CourseProjectRootError.missingLibrary : CourseProjectRootError.unavailableLibrary }
        for course in courses where course.id != excludingCourseID {
            if let identity, let existingID = course.sourceRootIdentity, identity == existingID { throw CourseProjectRootError.rootAlreadyRegistered }
            if let existingRoot = resolvedCourseRootURLs[course.id], PathPolicy.overlaps(root, existingRoot) { throw CourseProjectRootError.overlappingRoot }
        }
    }

    private func existingCourse(at root: URL, identity: ImportedFileIdentity) -> Course? {
        courses.first { course in
            if let storedID = course.sourceRootIdentity { return storedID == identity }
            return resolvedCourseRootURLs[course.id].map { PathPolicy.isSame($0, root) } ?? false
        }
    }

    @discardableResult
    func restoreCourseProjectRoots() -> Bool {
        guard pendingCourseRecovery == nil else { return false }
        var changed = false
        (courseLibraryRootURL, courseLibraryUnavailableReason) = (nil, nil)
        resolvedCourseRootURLs.removeAll()
        courseRootUnavailableReasons.removeAll()
        if bindLibraryRootFromBookmark() || bindLibraryRootOnThisComputer() { changed = true }
        else if courseLibraryRootPath != nil || courseLibraryRootIdentity != nil || courseLibraryRootBookmarkData != nil {
            courseLibraryUnavailableReason = courseLibraryUnavailableReason ?? ui("原资料库暂时无法连接；课程记录和文件仍在原位置。请重新选择原来的资料库。", "The original library could not be reconnected. Course records and files remain in their original location. Re-select the original library.")
        }
        let restored = restoreCourseReferencesInsideLibrary()
        // Only a crash between registering an import and consuming its export seal
        // needs a background tree check. Never pump the main run loop during init.
        if !restored.sealed.isEmpty, let libraryRoot = courseLibraryRootURL {
            pendingCourseRecovery = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { pendingCourseRecovery = nil }
                let recovered = await recoverSealedCourses(restored.sealed, in: libraryRoot)
                guard !recovered.isEmpty else { return }
                restorePortableCourseStates(only: recovered)
                rebuildCourseMembershipsFromStorage()
                for id in recovered { resolveCourseOwnedItems(for: id) }
                courseDocumentSearchIndex.synchronize(allItems)
                invalidateAgentContext()
                save()
            }
        }
        return restored.changed || changed
    }

    private struct SealedCourse {
        let id: UUID, root: URL, identity: ImportedFileIdentity, manifestData: Data
    }

    private func restoreCourseReferencesInsideLibrary() -> (changed: Bool, sealed: [SealedCourse]) {
        guard let libraryRoot = courseLibraryRootURL else {
            let reason = courseLibraryUnavailableReason ?? ui("课程文件夹暂时不可用；文件仍在原位置。请重新选择原来的资料库。", "The course folder is temporarily unavailable. Files remain in their original location. Re-select the original library.")
            for course in courses where course.sourceRootRelativePath != nil { courseRootUnavailableReasons[course.id] = reason }
            return (false, [])
        }
        var changed = false, sealed: [SealedCourse] = []
        for index in courses.indices {
            guard let relativePath = courses[index].sourceRootRelativePath else { continue }
            let courseID = courses[index].id
            guard let resolvedURL = resolveRegisteredCourseFolder(relativePath: relativePath, expectedIdentity: courses[index].sourceRootIdentity, courseID: courseID, inside: libraryRoot),
                  let nextRelPath = PathPolicy.relativePath(of: resolvedURL, inside: libraryRoot) else {
                courseRootUnavailableReasons[courseID] = ui("课程文件夹当前不可用；文件仍在原位置。请重新选择原来的资料库。", "The course folder is unavailable. Files remain in their original location. Re-select the original library.")
                continue
            }
            do {
                if let pending = try inspectRestoredCourseRoot(resolvedURL, course: courses[index], mustBeInsideLibrary: true) {
                    courseRootUnavailableReasons[courseID] = ui("正在核对上次导入的课程文件…", "Checking files from the interrupted course import…")
                    sealed.append(pending)
                    continue
                }
                if attachRestoredCourse(at: index, root: resolvedURL, relativePath: nextRelPath) { changed = true }
            } catch { recordInvalidCourseRoot(error, id: courseID, root: resolvedURL) }
        }
        return (changed, sealed)
    }

    private func attachRestoredCourse(at index: Int, root: URL, relativePath: String) -> Bool {
        let id = courses[index].id
        resolvedCourseRootURLs[id] = root
        courseRootUnavailableReasons.removeValue(forKey: id)
        var changed = false
        if let liveID = importedFileIdentityResolver(root), courses[index].sourceRootIdentity != liveID {
            courses[index].sourceRootIdentity = liveID
            changed = true
        }
        if courses[index].sourceRootRelativePath != relativePath {
            (courses[index].sourceRootRelativePath, courses[index].updatedAt) = (relativePath, Date())
            changed = true
        }
        return changed
    }

    private func recordInvalidCourseRoot(_ error: Error, id: UUID, root: URL) {
        recordCourseLibraryUIFailure(error, operation: "validate_restored_course_root", path: root)
        courseRootUnavailableReasons[id] = ui("课程文件夹当前无法安全读取；魏碑没有修改其中内容。请重新选择原来的资料库。", "The course folder cannot be read safely. WeiBei did not modify its contents. Re-select the original library.")
    }

    private func recoverSealedCourses(_ pending: [SealedCourse], in library: URL) async -> Set<UUID> {
        var recovered = Set<UUID>()
        for item in pending {
            guard courseLibraryRootURL == library, course(withID: item.id) != nil else { continue }
            do {
                try await normalizeSealedCourse(item)
                guard courseLibraryRootURL == library, let index = courses.firstIndex(where: { $0.id == item.id }) else { continue }
                guard importedFileIdentityResolver(item.root) == item.identity,
                      let relative = PathPolicy.relativePath(of: item.root, inside: library) else { throw CourseProjectRootError.manifestMismatch }
                _ = attachRestoredCourse(at: index, root: item.root, relativePath: relative)
                recovered.insert(item.id)
            } catch { recordInvalidCourseRoot(error, id: item.id, root: item.root) }
        }
        return recovered
    }

    func discoverTopLevelCourseFolders() {
        guard let libraryRoot = courseLibraryRootURL else { return }
        switch FileWorker.entryPresence(at: libraryRoot) {
        case .absent, .inaccessible: return
        case .present, .presentUnmaterialized: break
        }
        let children = (try? FileManager.default.contentsOfDirectory(at: libraryRoot, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
        for child in children {
            let v = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard v?.isDirectory == true, v?.isSymbolicLink != true, let identity = importedFileIdentityResolver(child) else { continue }
            let name = child.lastPathComponent
            guard !Self.reservedCommonDirs.contains(name) else { continue }
            if let index = courses.firstIndex(where: { $0.sourceRootRelativePath == name || courseRootURL(for: $0.id) == child }) {
                guard courseRootUnavailableReasons[courses[index].id] == nil else { continue }
                if courses[index].sourceRootIdentity != identity { courses[index].sourceRootIdentity = identity }
                ensureCourseScaffold(at: child)
                continue
            }
            let metadataURL = child.appendingPathComponent(".weibei", isDirectory: true), manifestURL = metadataURL.appendingPathComponent("course.json")
            var existingManifest: CourseProjectManifest?
            if FileManager.default.fileExists(atPath: metadataURL.path) {
                guard isRealNonSymlinkDirectory(at: metadataURL), let data = try? Data(contentsOf: manifestURL), let manifest = try? JSONDecoder().decode(CourseProjectManifest.self, from: data) else { continue }
                existingManifest = manifest
            }
            guard existingManifest?.portableExport == nil else { continue }
            if let existingID = existingManifest?.courseID, let index = courses.firstIndex(where: { $0.id == existingID }) {
                if courses[index].title == courses[index].sourceRootRelativePath { courses[index].title = name }
                (courses[index].sourceRootRelativePath, courses[index].sourceRootIdentity, resolvedCourseRootURLs[existingID]) = (name, identity, child)
                ensureCourseScaffold(at: child)
                continue
            }
            let courseID = existingManifest?.courseID ?? UUID()
            ensureCourseScaffold(at: child)
            if !FileManager.default.fileExists(atPath: manifestURL.path) { try? CourseProjectManifest(courseID: courseID).encoded().write(to: manifestURL, options: [.atomic]) }
            if !courses.contains(where: { $0.id == courseID }) { courses.append(Course(id: courseID, title: name, colorIndex: nextCourseColorIndex(), sourceRootRelativePath: name, sourceRootIdentity: identity)) }
            resolvedCourseRootURLs[courseID] = child
        }
    }

    private func ensureCourseScaffold(at root: URL) {
        for name in [CourseLibraryLayout.courseMaterialsDirectoryName, CourseLibraryLayout.courseNotesDirectoryName, ".weibei"] {
            try? FileManager.default.createDirectory(at: root.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
    }

    private func validateRestoredCourseRootAsync(_ root: URL, course: Course, mustBeInsideLibrary: Bool) async throws {
        if let sealed = try inspectRestoredCourseRoot(root, course: course, mustBeInsideLibrary: mustBeInsideLibrary) {
            try await normalizeSealedCourse(sealed)
        }
    }

    private func inspectRestoredCourseRoot(_ root: URL, course: Course, mustBeInsideLibrary: Bool) throws -> SealedCourse? {
        try validateCourseProjectRoot(root, identity: course.sourceRootIdentity, mustBeInsideLibrary: mustBeInsideLibrary, excludingCourseID: course.id)
        let liveID = importedFileIdentityResolver(root)
        let identityMatches = course.sourceRootIdentity.flatMap { expected in liveID.map { expected.matchesAcrossVolumeDrift($0) } } ?? false
        if !identityMatches, courseManifestCourseID(at: root) != course.id { throw CourseProjectRootError.manifestMismatch }
        let manifestURL = root.appendingPathComponent(".weibei/course.json")
        let manifestData = try FileWorker.readBoundedRegularFile(at: manifestURL, maximumByteCount: 1_048_576)
        let manifest = try JSONDecoder().decode(CourseProjectManifest.self, from: manifestData)
        guard manifest.courseID == course.id, manifest.schemaVersion == CourseProjectManifest.currentSchemaVersion else { throw CourseProjectRootError.manifestMismatch }
        guard manifest.portableExport != nil else { return nil }
        guard let expectedRootID = liveID ?? course.sourceRootIdentity else { throw CourseProjectRootError.manifestMismatch }
        return SealedCourse(id: course.id, root: root, identity: expectedRootID, manifestData: manifestData)
    }

    private func normalizeSealedCourse(_ item: SealedCourse) async throws {
        let snapshot = try await courseProjectFileWorker.adoptionSnapshot(at: item.root, expectedRootIdentity: item.identity)
        lastPortableAdoptionReadRanOnMainThread = false
        guard snapshot.manifest.courseID == item.id, snapshot.manifest.portableExport != nil,
              snapshot.manifestData == item.manifestData else { throw CourseProjectRootError.manifestMismatch }
        try await courseProjectFileWorker.normalizePortableCourseManifest(
            with: CourseProjectManifest(courseID: item.id).encoded(), at: item.root.appendingPathComponent(".weibei/course.json"),
            expectedDirectoryIdentity: snapshot.metadataIdentity, expectedPreviousData: snapshot.manifestData)
    }

    func findDirectory(with identity: ImportedFileIdentity, inside libraryRoot: URL) -> URL? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(at: libraryRoot, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return nil }
        for case let candidate as URL in enumerator {
            let v = try? candidate.resourceValues(forKeys: Set(keys))
            guard v?.isDirectory == true else { continue }
            if v?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            let canonical = candidate.resolvingSymlinksInPath().standardizedFileURL
            if let live = importedFileIdentityResolver(canonical), identity.matchesAcrossVolumeDrift(live) { return canonical }
        }
        return nil
    }

    // MARK: - Course Removal & Trash

    private typealias PreparedCourseRemoval = (course: Course, root: URL?, rootIdentity: ImportedFileIdentity?, token: UUID, allowsUnsavedRemoval: Bool)

    private func withCourseRemoval<T>(_ courseID: UUID, requiresAvailableRoot: Bool, riskContext: UserOperationRiskCenter.Context, body: (PreparedCourseRemoval) async throws -> T) async throws -> T {
        guard activeCourseRemovalTransactionID == nil, libraryMigrationProgress == nil else { throw CourseRemovalError.courseBusy }
        let txID = UUID()
        activeCourseRemovalTransactionID = txID
        defer { if activeCourseRemovalTransactionID == txID { activeCourseRemovalTransactionID = nil } }
        let prepared = try await prepareCourseRemoval(courseID, token: txID, requiresAvailableRoot: requiresAvailableRoot, riskContext: riskContext)
        let shouldDismiss = courseWorkspacePresented && courseWorkspaceCourseID == courseID
        do {
            let result = try await body(prepared)
            if shouldDismiss { courseWorkspacePresented = false }
            finishCourseRemovalAttempt(courseID, token: prepared.token, succeeded: true)
            return result
        } catch {
            finishCourseRemovalAttempt(courseID, token: prepared.token, succeeded: false)
            throw error
        }
    }

    func removeCourseFromWeiBei(_ courseID: UUID, riskContext: UserOperationRiskCenter.Context = .workspace) async throws {
        try await withCourseRemoval(courseID, requiresAvailableRoot: false, riskContext: riskContext) { _ in
            let saved = await persistWorkspaceRemovingCourse(courseID)
            if !saved {
                guard await userOperationRisks.confirm(
                    title: ui("仍然从魏碑移除课程？", "Remove this course from WeiBei anyway?"), actionLabel: ui("从魏碑移除课程", "Remove Course from WeiBei"),
                    message: ui("移除记录暂时无法保存。继续会在当前会话移除课程，文件仍保留；重启后课程记录可能再次出现。", "The removal record cannot be saved right now. Continuing removes the course in this session and keeps its files. The course record may reappear after restarting."), context: riskContext
                ) else { throw CancellationError() }
            }
            removeCourseLocalRegistration(courseID)
            if !saved {
                save()
                showImportantOperationError(ui("课程已从当前会话移除，原文件仍保留；移除记录尚未保存，重启后可能再次出现。", "The course is removed from this session and its files are kept. The removal record is not saved yet and may reappear after restarting."))
            }
        }
    }

    func courseHasNeverHadFolder(_ courseID: UUID) -> Bool { course(withID: courseID).map { $0.sourceRootRelativePath == nil && $0.sourceRootIdentity == nil } ?? false }

    func canOfferCourseDeletion(_ course: Course) async -> Bool {
        if courseHasNeverHadFolder(course.id) { return true }
        guard let root = courseRootURL(for: course.id), courseRootUnavailableReasons[course.id] == nil else { return false }
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? FileWorker.readBoundedRegularFile(at: root.appendingPathComponent(".weibei/course.json"), maximumByteCount: 1_048_576),
                  let manifest = try? JSONDecoder().decode(CourseProjectManifest.self, from: data) else { return false }
            return manifest.courseID == course.id && manifest.schemaVersion == CourseProjectManifest.currentSchemaVersion
        }.value
    }

    func reconnectCourseFolder(_ id: UUID) async throws {
        guard let course = course(withID: id), let path = course.sourceRootRelativePath, !libraryLocationBusy else {
            throw CourseRemovalError.courseRootUnavailable
        }
        if courseLibraryRootURL == nil { _ = bindLibraryRootFromBookmark() || bindLibraryRootOnThisComputer() }
        guard let library = courseLibraryRootURL,
              let root = resolveRegisteredCourseFolder(relativePath: path, expectedIdentity: course.sourceRootIdentity, courseID: id, inside: library),
              let identity = importedFileIdentityResolver(root), courseManifestCourseID(at: root) == id else {
            throw CourseRemovalError.courseRootUnavailable
        }
        _ = try await refreshAdoptedCourse(course, at: root, identity: identity)
        refreshRuntimeItemURLs()
    }

    func deleteCourse(_ courseID: UUID) async throws {
        guard course(withID: courseID) != nil else { throw CourseRemovalError.courseNotFound }
        if courseHasNeverHadFolder(courseID) { try await removeCourseFromWeiBei(courseID) } else { _ = try await moveCourseFolderToTrash(courseID) }
    }

    @discardableResult
    func moveCourseFolderToTrash(_ courseID: UUID, riskContext: UserOperationRiskCenter.Context = .workspace) async throws -> URL {
        try await withCourseRemoval(courseID, requiresAvailableRoot: true, riskContext: riskContext) { prepared in
            guard let root = prepared.root, let rootIdentity = prepared.rootIdentity else { throw CourseRemovalError.courseRootUnavailable }
            var isolation: CourseRootTrashIsolation?, receiptCleanup: CourseTrashReceiptCleanup?
            do {
                try courseProjectMutationHook(.beforeCourseRootTrashMove)
                guard course(withID: courseID) == prepared.course, activeCourseRemovalTokens[courseID] == prepared.token,
                      prepared.allowsUnsavedRemoval || coursePortableStateMatchesLastSaved(courseID),
                      let currentRoot = courseRootURL(for: courseID), PathPolicy.isSame(currentRoot, root),
                      importedFileIdentityResolver(currentRoot) == rootIdentity else { throw CourseRemovalError.courseRootChanged }
                let selfCheckDest = workspaceDirectory.appendingPathComponent("SelfCheckTrash/\(prepared.token.uuidString)", isDirectory: true)
                isolation = try await courseProjectFileWorker.isolateCourseRootForTrash(at: currentRoot, expectedIdentity: rootIdentity, expectedCourseID: courseID, transactionID: prepared.token, beforeIsolation: { try self.courseProjectMutationHook(.beforeCourseRootTrashIsolation) })
                try courseProjectMutationHook(.afterCourseRootTrashIsolationBeforeJournal)
                guard let activeIsolation = isolation else { throw CourseRemovalError.courseRootUnavailable }
                receiptCleanup = try FileWorker.writeCourseTrashReceipt(for: activeIsolation, courseID: courseID)
                let trashedRoot = try await courseProjectFileWorker.moveIsolatedCourseRootToTrash(activeIsolation, expectedCourseID: courseID, selfCheckDestination: selfCheckDest)
                isolation = nil
                try courseProjectMutationHook(.afterCourseRootTrashMoveBeforeJournal)
                try courseProjectMutationHook(.afterCourseRootTrashJournalBeforeWorkspaceSave)

                let persisted = await persistWorkspaceRemovingCourse(courseID)
                removeCourseLocalRegistration(courseID)
                if persisted {
                    if let receiptCleanup, !FileWorker.cleanupCourseTrashReceipt(receiptCleanup, identityResolver: importedFileIdentityResolver) { pendingCourseTrashReceiptCleanups.append(receiptCleanup) }
                } else {
                    if let receiptCleanup { pendingCourseTrashReceiptCleanups.append(receiptCleanup) }
                    save()
                }
                return trashedRoot
            } catch {
                if let isolation {
                    await courseProjectFileWorker.restoreCourseRootTrashIsolation(isolation)
                    if importedFileIdentityResolver(root) == rootIdentity, let receiptCleanup { FileWorker.cleanupCourseTrashReceipt(receiptCleanup, identityResolver: importedFileIdentityResolver) }
                }
                throw error
            }
        }
    }

    private func revealInFinder(_ url: URL) {
#if targetEnvironment(macCatalyst)
        CatalystDesktopWindow.shared.reveal(url)
#else
        NSWorkspace.shared.activateFileViewerSelecting([url])
#endif
    }

    func revealCourseRoot(_ courseID: UUID) { if let url = courseRootURL(for: courseID) { revealInFinder(url) } }
    func revealCourseLibraryRootInFinder() { if let url = courseLibraryRootURL { revealInFinder(url) } }
    func removeCourseFromWeiBeiForSelfCheck(_ courseID: UUID) throws { try runSelfCheck { try await self.removeCourseFromWeiBei(courseID) } }
    @discardableResult func moveCourseFolderToTrashForSelfCheck(_ courseID: UUID) throws -> URL { try runSelfCheck { try await self.moveCourseFolderToTrash(courseID) } }
    func removeSharedItemForSelfCheck(itemID: String, fromCourseID courseID: UUID) throws { try runSelfCheck { try await self.removeSharedItem(itemID: itemID, fromCourseID: courseID) } }
    func promoteCourseOwnedItemToCommonForSelfCheck(itemID: String, conflictResolution: CourseFileConflictResolution = .cancel) throws { try runSelfCheck { try await self.promoteCourseOwnedItemToCommon(itemID: itemID, conflictResolution: conflictResolution) } }
    func moveItemSourceToTrashForSelfCheck(_ itemID: String) throws { try runSelfCheck { try await self.moveItemSourceToTrash(itemID) } }
    func recoverCourseTransactionsForSelfCheck() throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        silentlyCleanupOrphanCourseTransactions()
    }

#if DEBUG
    func verifyCourseRemovalPersistenceRaceForSelfCheck(removing courseID: UUID, retaining retainedCourseID: UUID) throws -> Bool {
        try runSelfCheck {
            guard self.activeCourseRemovalTransactionID == nil else { throw CourseRemovalError.courseBusy }
            let txID = UUID()
            self.activeCourseRemovalTransactionID = txID
            defer {
                if self.activeCourseRemovalTransactionID == txID { self.activeCourseRemovalTransactionID = nil }
                self.usesBackgroundWorkspacePersistenceForSelfCheck = false
            }
            let prepared = try await self.prepareCourseRemoval(courseID, token: txID, requiresAvailableRoot: false, riskContext: .workspace)
            var removalSucceeded = false
            defer { self.finishCourseRemovalAttempt(courseID, token: prepared.token, succeeded: removalSucceeded) }
            self.usesBackgroundWorkspacePersistenceForSelfCheck = true
            let firstGen = self.workspaceSaveGeneration &+ 1
            await self.courseProjectFileWorker.prepareWorkspacePersistenceGateForSelfCheck(generation: firstGen)
            let removal = Task { @MainActor in await self.persistWorkspaceRemovingCourse(courseID) }
            await self.courseProjectFileWorker.waitUntilWorkspacePersistenceEnteredForSelfCheck(generation: firstGen)
            guard let retainedIndex = self.courses.firstIndex(where: { $0.id == retainedCourseID }) else {
                await self.courseProjectFileWorker.releaseWorkspacePersistenceForSelfCheck(generation: firstGen)
                _ = await removal.value
                return false
            }
            (self.courses[retainedIndex].title, self.courses[retainedIndex].updatedAt, self.modelName) = ("保留课程（第二代）", Date(), "课程移除第二代全局状态")
            self.workspaceSaveGeneration &+= 1
            await self.courseProjectFileWorker.failWorkspacePersistenceForSelfCheck(generation: self.workspaceSaveGeneration)
            await self.courseProjectFileWorker.releaseWorkspacePersistenceForSelfCheck(generation: firstGen)
            guard await removal.value, self.workspaceSaveError != nil else { return false }
            let firstCommitted = try JSONDecoder().decode(PersistedWorkspace.self, from: Data(contentsOf: self.storageURL))
            guard firstCommitted.courses?.contains(where: { $0.id == courseID }) != true else { return false }
            self.removeCourseLocalRegistration(courseID)
            (removalSucceeded, self.usesBackgroundWorkspacePersistenceForSelfCheck) = (true, false)
            guard await self.flushPendingWorkspaceSaveAsync() else { return false }
            let compensated = try JSONDecoder().decode(PersistedWorkspace.self, from: Data(contentsOf: self.storageURL))
            return self.course(withID: courseID) == nil && self.course(withID: retainedCourseID)?.title == "保留课程（第二代）" && self.modelName == "课程移除第二代全局状态"
                && compensated.courses?.contains(where: { $0.id == courseID }) != true && compensated.courses?.first(where: { $0.id == retainedCourseID })?.title == "保留课程（第二代）" && compensated.modelName == "课程移除第二代全局状态"
        }
    }
#endif

    func installCourseRemovalStateForSelfCheck(courseID: UUID, materialItemID: String, noteItemID: String, messageText: String, memoryText: String, globalMemoryText: String) throws -> UUID {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let material = importedItems.first(where: { $0.id == materialItemID }), let session = createStudySession(courseID: courseID),
              let sessionIndex = studySessions.firstIndex(where: { $0.id == session.id }) else { throw CourseRemovalError.courseNotFound }
        let message = AgentMessage(role: .user, text: messageText, source: nil)
        (studySessions[sessionIndex].messages, messages) = ([message], [message])
        let memory = LearningMemoryEntry(kind: .progress, text: memoryText, evidence: "A0c 自检", origin: .agentInference, sessionID: session.id, messageID: message.id)
        learningMemoryStates.removeAll { $0.scope == .course(courseID) || $0.scope == .global }
        learningMemoryStates.append(ScopedLearningMemoryState(scope: .course(courseID), revision: 1, entries: [memory]))
        learningMemoryStates.append(ScopedLearningMemoryState(scope: .global, revision: 1, entries: [LearningMemoryEntry(kind: .preference, text: globalMemoryText, evidence: "A0c 全局隔离自检", origin: .userStatement)]))
        let location = StudyLocation(itemID: materialItemID, itemTitle: material.title, locationID: "a0c-removal", locationTitle: "A0c 自检位置", pageIndex: 2, lastStudiedAt: Date(), visitCount: 1)
        studyLocationsByCourseID[courseID.uuidString, default: [:]][materialItemID] = location
        courseResumePoints.removeAll { $0.courseID == courseID }
        courseResumePoints.append(CourseResumePoint(courseID: courseID, materialLocation: location, chatID: session.id, noteItemID: noteItemID))
        return session.id
    }

    func removeCourseRegistrationImmediatelyForSelfCheck(_ courseID: UUID) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard courses.contains(where: { $0.id == courseID }) else { return }
        removeCourseLocalRegistration(courseID)
        resolvedCourseRootURLs.removeValue(forKey: courseID)
        courseRootUnavailableReasons.removeValue(forKey: courseID)
        courseDocumentSearchIndex.synchronize(allItems)
        invalidateAgentContext()
    }

    private func prepareCourseRemoval(_ courseID: UUID, token: UUID, requiresAvailableRoot: Bool, riskContext: UserOperationRiskCenter.Context) async throws -> PreparedCourseRemoval {
        guard let expectedCourse = course(withID: courseID) else { throw CourseRemovalError.courseNotFound }
        guard activeCourseRemovalTransactionID == token, activeCourseRemovalTokens[courseID] == nil else { throw CourseRemovalError.courseBusy }
        let noteItemIDs = Set(courseItemMemberships.lazy.filter { $0.courseID == courseID }.map(\.itemID))
        for itemID in noteItemIDs { await flushPendingNotePersistenceAsync(for: itemID) }
        for itemID in noteItemIDs { while let task = courseNoteWriteTasksByItemID[itemID] { await task.value } }
        guard course(withID: courseID) == expectedCourse, activeCourseRemovalTransactionID == token, activeCourseRemovalTokens[courseID] == nil else { throw CourseRemovalError.courseBusy }
        activeCourseRemovalTokens[courseID] = token
        do {
            while activeCourseFileMutationCounts[courseID, default: 0] > 0 { await Task.yield() }
            cancelAgentRequestIfRunning(in: courseID)
            await waitForAgentRequestsToStop(in: courseID)
            let reconciliationTask = courseReconciliationTask
            courseReconciliationTask?.cancel()
            courseReconciliationTask = nil
            await reconciliationTask?.value
            guard course(withID: courseID) == expectedCourse, activeCourseRemovalTransactionID == token, activeCourseRemovalTokens[courseID] == token, activeCourseFileMutationCounts[courseID, default: 0] == 0 else { throw CourseRemovalError.courseBusy }
            syncActiveStudySession()
            let root = courseRootURL(for: courseID), rootIdentity = root.flatMap(importedFileIdentityResolver)
            var allowsUnsavedRemoval = false
            if requiresAvailableRoot {
                guard let root, let expectedID = expectedCourse.sourceRootIdentity, rootIdentity == expectedID else { throw CourseRemovalError.courseRootUnavailable }
                try await validateRestoredCourseRootAsync(root, course: expectedCourse, mustBeInsideLibrary: expectedCourse.sourceRootRelativePath != nil)
                let saved = await persistWorkspaceNow()
                let fullySaved = saved && !dirtyPortableCourseIDs.contains(courseID) && !blockedPortableCourseIDs.contains(courseID) && !oversizedPortableCourseIDs.contains(courseID)
                    && coursePortableStateRevisions[courseID] != nil && coursePortableStateDigests[courseID] != nil && coursePortableStateMatchesLastSaved(courseID)
                if !fullySaved {
                    allowsUnsavedRemoval = await userOperationRisks.confirm(
                        title: ui("仍然把课程移到废纸篓？", "Move this course to Trash anyway?"), actionLabel: ui("将课程移到废纸篓", "Move Course to Trash"),
                        message: ui("最新问答、草稿或进度尚未完整保存。继续仍会把课程文件夹移到废纸篓，但废纸篓中的副本可能不包含这些最新修改，移除记录也可能尚未保存。", "The latest conversations, drafts or progress are not fully saved. Continuing moves the course folder to Trash, but that copy may not include the latest changes, and the removal record may remain unsaved."), context: riskContext
                    )
                    guard allowsUnsavedRemoval else { throw CancellationError() }
                }
            }
            return (expectedCourse, root, rootIdentity, token, allowsUnsavedRemoval)
        } catch {
            finishCourseRemovalAttempt(courseID, token: token, succeeded: false)
            throw error
        }
    }

    private func coursePortableStateMatchesLastSaved(_ courseID: UUID) -> Bool {
        guard let revision = coursePortableStateRevisions[courseID], let expectedDigest = coursePortableStateDigests[courseID],
              let state = try? makeCoursePortableState(courseID: courseID, revision: revision, savedAt: Date(timeIntervalSince1970: 0)),
              let digest = try? coursePortableStatePayloadDigest(state) else { return false }
        return digest == expectedDigest
    }

    private func removeCourseLocalRegistration(_ courseID: UUID) {
        let removedItemIDs = Set(importedItems.compactMap { item -> String? in
            if case .courseOwned(let ownerID, _) = item.storage, ownerID == courseID { return item.id }
            return nil
        })
        let (hadRemovedSelection, hadRemovedNote) = (selectedItemID.map(removedItemIDs.contains) == true, activeNotebookItemID.map(removedItemIDs.contains) == true)
        for itemID in removedItemIDs { removeItemRegistration(itemID) }
        courseItemMemberships.removeAll { $0.courseID == courseID }
        studyLocationsByCourseID.removeValue(forKey: courseID.uuidString)
        courseResumePoints.removeAll { $0.courseID == courseID }
        learningMemoryStates.removeAll { $0.scope == .course(courseID) }
        courseKnowledgeProfiles.removeAll { $0.courseID == courseID }
        courses.removeAll { $0.id == courseID }
        for index in studySessions.indices { studySessions[index].relatedCourseIDs.removeAll { $0 == courseID } }
        selectionAskThreads.removeAll { $0.itemID.map(removedItemIDs.contains) == true }
        if activeSelectionAskThreadID.map({ id in !selectionAskThreads.contains { $0.id == id } }) == true { activeSelectionAskThreadID = nil }
        if hadRemovedSelection { selectedItemID = importedItems.first(where: \.isCourseMaterial)?.id }
        if hadRemovedNote { activeNotebookItemID = importedItems.first(where: \.isNotebookNote)?.id }
        noteText = noteText(for: activeNoteItem)
        if activeCourseID == courseID { activeCourseID = courses.first?.id }
        if courseWorkspaceCourseID == courseID { (courseWorkspaceCourseID, courseWorkspaceDestination, courseWorkspaceTargetItemID) = (nil, .hub, nil) }
        ensureActiveStudySession()
        coursePortableStateRevisions.removeValue(forKey: courseID)
        coursePortableStateDigests.removeValue(forKey: courseID)
        dirtyPortableCourseIDs.remove(courseID)
        blockedPortableCourseIDs.remove(courseID)
        unreadableCourseHistoryIDs.remove(courseID)
        oversizedPortableCourseIDs.remove(courseID)
    }

    private func finishCourseRemovalAttempt(_ courseID: UUID, token: UUID, succeeded: Bool, restartMaintenance: Bool = true) {
        guard activeCourseRemovalTokens[courseID] == token else { return }
        activeCourseRemovalTokens.removeValue(forKey: courseID)
        if succeeded {
            releaseCourseSecurityScope(for: courseID, cancellingAgent: false)
            resolvedCourseRootURLs.removeValue(forKey: courseID)
            courseRootUnavailableReasons.removeValue(forKey: courseID)
            courseDocumentSearchIndex.synchronize(allItems)
            invalidateAgentContext()
        }
        if restartMaintenance, !WeiBeiSafetyTestMode.isEnabled { startCourseFileMaintenance() }
    }

    private func withCourseFileMutation<T>(courseIDs: Set<UUID>, itemIDs: Set<String> = [], _ body: () async throws -> T) async throws -> T {
        try beginCourseFileMutation(courseIDs: courseIDs, itemIDs: itemIDs)
        defer { finishCourseFileMutation(courseIDs: courseIDs, itemIDs: itemIDs) }
        return try await body()
    }

    private func beginCourseFileMutation(courseIDs: Set<UUID>, itemIDs: Set<String> = []) throws {
        guard !libraryMigrationInFlight else { throw CourseProjectRootError.libraryOperationInProgress }
        guard courseIDs.allSatisfy({ id in courses.contains { $0.id == id } }) else { throw CourseOwnedFileError.courseNotFound }
        guard courseIDs.allSatisfy({ activeCourseRemovalTokens[$0] == nil }) else { throw CoursePortableExportError.unstableCourseState }
        guard itemIDs.allSatisfy({ id in importedItems.contains { $0.id == id } }) else { throw CourseOwnedFileError.unsupportedFile }
        guard itemIDs.isDisjoint(with: activeItemFileMutationIDs) else { throw CourseOwnedFileError.itemBusy }
        let wasIdle = activeCourseFileMutationCounts.isEmpty && activeItemFileMutationIDs.isEmpty
        for courseID in courseIDs { activeCourseFileMutationCounts[courseID, default: 0] += 1 }
        activeItemFileMutationIDs.formUnion(itemIDs)
        if wasIdle { pauseCourseFileWatchingForMutation() }
    }

    private func finishCourseFileMutation(courseIDs: Set<UUID>, itemIDs: Set<String> = []) {
        for courseID in courseIDs {
            let count = activeCourseFileMutationCounts[courseID, default: 0]
            if count <= 1 { activeCourseFileMutationCounts.removeValue(forKey: courseID) } else { activeCourseFileMutationCounts[courseID] = count - 1 }
        }
        activeItemFileMutationIDs.subtract(itemIDs)
        if activeCourseFileMutationCounts.isEmpty && activeItemFileMutationIDs.isEmpty { resumeCourseFileWatchingForMutation() }
    }

    // MARK: - Promotion to Common, Course Relations & Item Trash

    func promoteCourseOwnedItemToCommon(itemID: String, conflictResolution: CourseFileConflictResolution) async throws {
        guard let item = item(withID: itemID) else { throw CourseOwnedFileError.unsupportedFile }
        try await prepareNoteForMove(item)
        let ctx = try resolveOwnedCourseItemSource(itemID)
        try await withCourseFileMutation(courseIDs: [ctx.ownerCourseID], itemIDs: [itemID]) {
            let prep = try await prepareCommonPromotion(sourceURL: ctx.sourceURL, role: ctx.role, libraryRoot: ctx.libraryRoot, conflictResolution: conflictResolution)
            let opTag = UUID().uuidString.lowercased(), payloadURL = prep.commonDir.appendingPathComponent(".\(prep.targetURL.lastPathComponent).weibei-promote-\(opTag)")
            let prev = (importedItems, courseItemMemberships)
            var sharedIdentity: ImportedFileIdentity?, workspaceCommitted = false
            do {
                let placedID = try await stageAndPlaceInCommon(sourceURL: ctx.sourceURL, payloadURL: payloadURL, targetURL: prep.targetURL, libraryRoot: ctx.libraryRoot, commonDir: prep.commonDir, commonDirID: prep.commonDirID, data: prep.data, snapshot: prep.payload)
                sharedIdentity = placedID
                let targetInfo = try await courseProjectFileWorker.stableMetadata(at: prep.targetURL, expectedIdentity: placedID, expectedSnapshot: prep.payload)
                guard let sharedRel = PathPolicy.relativePath(of: prep.targetURL, inside: ctx.libraryRoot) else { throw CourseOwnedFileError.unsafeCoursePath }
                applyCommonStorageMetadata(itemIndex: ctx.itemIndex, targetURL: prep.targetURL, identity: placedID, relativePath: sharedRel, info: targetInfo, updateSubtitle: true)
                courseItemMemberships.removeAll { $0.itemID == itemID && $0.courseID == ctx.ownerCourseID }
                if ctx.role == .note {
                    guard noteReadyToMove(itemID) else { throw CourseOwnedFileError.itemBusy }
                    importedItems[ctx.itemIndex].contentDigest = prep.payload.sha256
                    importedItems[ctx.itemIndex].contentRevision &+= 1
                }
                guard await persistWorkspaceNow() else { throw CourseOwnedFileError.workspaceSaveFailed }
                if ctx.role == .note { acceptMovedNote(itemID, data: prep.data, snapshot: prep.payload) }
                workspaceCommitted = true
                let cleanup = await courseProjectFileWorker.isolateAndRemoveVerifiedFile(at: ctx.sourceURL, quarantineURL: ctx.sourceURL.deletingLastPathComponent().appendingPathComponent(".\(ctx.sourceURL.lastPathComponent).weibei-promote-cleanup-\(opTag)"), expectedIdentity: prep.sourceInfo.identity, expectedSnapshot: prep.sourceSnapshot, remover: courseFileSourceRemover)
                if case .removed = cleanup {} else { showImportantOperationError(ui("课程关系已移除，但课程文件夹中的旧副本未能清理。", "The course relation was removed, but the old course copy could not be cleaned up.")) }
                courseDocumentSearchIndex.schedule([importedItems[ctx.itemIndex]])
                invalidateAgentContext()
            } catch {
                if !workspaceCommitted {
                    (importedItems, courseItemMemberships) = prev
                    if let sharedIdentity { await cleanupVerifiedFiles([prep.targetURL], in: prep.commonDir, expectedIdentity: sharedIdentity, expectedSnapshot: prep.payload) }
                    else if FileManager.default.fileExists(atPath: payloadURL.path) { try? FileManager.default.removeItem(at: payloadURL) }
                }
                throw error
            }
        }
    }

    func removeItem(_ itemID: String, fromCourseID courseID: UUID) {
        var memberships = Set(courseIDs(for: itemID))
        memberships.remove(courseID)
        setCourseIDs(memberships, for: itemID)
    }

    private func reportCourseRelationOperationFailure(_ error: Error, operation: String, path: URL?, item: StudyItem, courseID: UUID, shouldContainRelation: Bool) {
        recordCourseLibraryUIFailure(error, operation: operation, path: path)
        let matches = courseIDs(for: item.id).contains(courseID) == shouldContainRelation, title = displayTitle(for: item)
        let message: String
        switch (shouldContainRelation, matches) {
        case (true, true): message = ui("“\(title)”已加入目标课程，内容已保住；旧位置未清理完成。请恢复课程文件夹访问后重试清理。", "“\(title)” was added to the target course and its content is safe, but the old location was not fully cleaned up. Restore access to the course folder, then retry the cleanup.")
        case (true, false): message = ui("“\(title)”加入课程的操作未完整完成；磁盘文件和课程入口状态无法确认。请检查原位置、通用资料和课程文件夹后再试。", "The operation to add “\(title)” to the course did not fully complete. The disk file and course entry state could not be confirmed. Check the original location, common content, and course folder before trying again.")
        case (false, true): message = ui("“\(title)”已从课程移除，共享原件仍安全保留；旧课程入口未清理完成。请恢复课程文件夹访问后重试清理。", "“\(title)” was removed from the course and the shared original is still safe, but the old course entry was not fully cleaned up. Restore access to the course folder, then retry the cleanup.")
        case (false, false): message = ui("“\(title)”移出课程的操作未完整完成；磁盘文件和课程入口状态无法确认。请检查原位置、通用资料和课程文件夹后再试。", "The operation to remove “\(title)” from the course did not fully complete. The disk file and course entry state could not be confirmed. Check the original location, common content, and course folder before trying again.")
        }
        showImportantOperationError(message)
    }

    func setCourseIDs(_ courseIDs: Set<UUID>, for itemID: String) { Task { await setCourseIDsWithConfirmation(courseIDs, for: itemID) } }

    private func setCourseIDsWithConfirmation(_ courseIDs: Set<UUID>, for itemID: String) async {
        guard !activeItemFileMutationIDs.contains(itemID), let item = importedItems.first(where: { $0.id == itemID }) else { return }
        let requested = courseIDs.intersection(Set(courses.map(\.id))), current = Set(self.courseIDs(for: itemID))
        guard requested != current, requested.union(current).allSatisfy({ activeCourseRemovalTokens[$0] == nil }) else { return }
        let added = requested.subtracting(current), removed = current.subtracting(requested), role = CourseOwnedFileRole(item: item)
        func runRelationTask(operation: String, path: URL?, courseID: UUID, shouldContain: Bool, work: @escaping @MainActor (WorkspaceStore) async throws -> Void) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await work(self) } catch { self.reportCourseRelationOperationFailure(error, operation: operation, path: path, item: item, courseID: courseID, shouldContainRelation: shouldContain) }
            }
        }
        if case .common = item.storage, removed.isEmpty, let courseID = added.first, let sourceURL = item.url,
           await confirmManagedCourseMove(sourceURL: sourceURL, courseID: courseID, role: role, verb: ui("移入课程", "Move into Course")) {
            guard let resolution = await courseImportConflictResolution(sourceURL: sourceURL, courseID: courseID, role: role) else { return }
            runRelationTask(operation: "move_common_item_into_course", path: sourceURL, courseID: courseID, shouldContain: true) { _ = try await $0.moveCommonItemIntoCourse(itemID: itemID, courseID: courseID, conflictResolution: resolution) }
            return
        }
        if case .courseOwned(let ownerCourseID, _) = item.storage, added.count == 1, let courseID = added.first, let sourceURL = item.url {
            let movesOwnership = removed.contains(ownerCourseID)
            let verb = movesOwnership ? ui("移到另一门课程", "Move to Another Course") : ui("转为\(role.commonDirectoryName)", "Move to common content")
            guard await confirmManagedCourseMove(sourceURL: sourceURL, courseID: courseID, role: role, verb: verb, isSharing: !movesOwnership) else { return }
            let sharedTarget = movesOwnership ? nil : courseLibraryRootURL?.appendingPathComponent(role.commonDirectoryName, isDirectory: true).appendingPathComponent(sourceURL.lastPathComponent)
            guard let resolution = await courseImportConflictResolution(sourceURL: sourceURL, courseID: courseID, role: role, allowsReplace: movesOwnership, additionalProtectedTarget: sharedTarget) else { return }
            runRelationTask(operation: movesOwnership ? "move_course_owned_item" : "share_course_owned_item", path: sourceURL, courseID: courseID, shouldContain: true) {
                if movesOwnership { _ = try await $0.moveCourseOwnedItem(itemID: itemID, toCourseID: courseID, conflictResolution: resolution) } else { try await $0.shareCourseOwnedItem(itemID: itemID, withCourseID: courseID, conflictResolution: resolution) }
            }
            return
        }
        if case .courseOwned(let ownerCourseID, _) = item.storage, added.isEmpty, removed == [ownerCourseID], let sourceURL = item.url, let libraryRoot = courseLibraryRootURL {
            let commonTarget = libraryRoot.appendingPathComponent(role.commonDirectoryName, isDirectory: true).appendingPathComponent(sourceURL.lastPathComponent)
            let message = role == .note
                ? ui("「\(sourceURL.lastPathComponent)」和引用的附图会保存到通用笔记。其他笔记使用的原图会保留。",
                     "“\(sourceURL.lastPathComponent)” and its images will be saved in Common Notes. Images used by other notes will be kept.")
                : ui("原文件会先复制到通用目录，再解除课程关系。\n来源：\(sourceURL.path)\n目标：\(commonTarget.path)", "The source will be copied to common content before its course relation is removed.\nSource: \(sourceURL.path)\nTarget: \(commonTarget.path)")
            guard await confirmDialog(title: ui("从本课程移除", "Remove from This Course"), message: message, action: ui("移除关系", "Remove Relation")) else { return }
            let resolution: CourseFileConflictResolution
            if FileManager.default.fileExists(atPath: commonTarget.path) {
                let suggested = CourseKeepBothNaming.suggestedFileName(originalName: sourceURL.lastPathComponent, conflictingTargets: [commonTarget])
                let choice = await WorkspaceFileDialog.choose(title: ui("通用目录中已有同名文件", "A file with this name already exists"), message: "\(ui("冲突目标", "Conflicting target"))：\(commonTarget.path)", buttons: [ui("取消", "Cancel"), ui("保留两份", "Keep Both")], proposedName: suggested)
                guard choice.index == 1 else { return }
                resolution = .keepBoth(preferredFileName: choice.text?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? suggested)
            } else { resolution = .cancel }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await self.promoteCourseOwnedItemToCommon(itemID: itemID, conflictResolution: resolution) } catch {
                    self.recordCourseLibraryUIFailure(error, operation: "promote_course_item_to_common", path: sourceURL)
                    let becameCommon = self.importedItems.first { $0.id == itemID }.map {
                        if case .common = $0.storage { return true }
                        return false
                    } ?? false
                    let title = self.displayTitle(for: item)
                    self.showImportantOperationError(becameCommon
                        ? self.ui("“\(title)”已移出本课程，通用原件安全保留；课程文件夹中的旧副本未清理完成。请确认资料库可访问后重试清理。", "“\(title)” was removed from this course and the common original is safe, but the old course copy was not fully cleaned up. Make sure the library is accessible, then retry the cleanup.")
                        : self.ui("“\(title)”没有移出本课程；原文件和课程关系保持不变。请确认资料库可访问后重试。", "“\(title)” was not removed from this course. The original file and course relation are unchanged. Make sure the library is accessible, then try again."))
                }
            }
            return
        }
        if case .common = item.storage {
            if let courseID = added.first, let sourceURL = item.url,
               await confirmManagedCourseMove(sourceURL: sourceURL, courseID: courseID, role: role, verb: ui("加入另一门课程", "Add to Another Course")),
               let resolution = await courseImportConflictResolution(sourceURL: sourceURL, courseID: courseID, role: role, allowsReplace: false) {
                runRelationTask(operation: "link_common_item_to_course", path: sourceURL, courseID: courseID, shouldContain: true) { try await $0.shareCourseOwnedItem(itemID: itemID, withCourseID: courseID, conflictResolution: resolution) }
                return
            }
            if let courseID = removed.first {
                runRelationTask(operation: "remove_shared_item_from_course", path: item.url, courseID: courseID, shouldContain: false) { try await $0.removeSharedItem(itemID: itemID, fromCourseID: courseID) }
                return
            }
        }
        guard case .common = item.storage, added.isEmpty else { return }
        var memberships = courseMembershipIndex
        memberships.replaceCourses(for: itemID, courseIDs: requested)
        courseItemMemberships = memberships.values
        save()
    }

    func confirmMoveItemSourceToTrash(_ itemID: String) {
        _ = backfillSharedItemLocation(itemID: itemID)
        guard let item = importedItems.first(where: { $0.id == itemID }), !item.isSample, let sourceURL = item.url else {
            showImportantOperationError(ui("找不到这份内容的真实原文件；魏碑没有删除课程记录。请先重新连接资料库或在 Finder 中确认文件位置。", "The original file could not be found. WeiBei did not delete the course record. Reconnect the library or confirm the file location in Finder."))
            return
        }
        let affected = courseIDs(for: itemID).compactMap { course(withID: $0)?.title }
        let courseSummary = affected.isEmpty ? ui("没有课程关系", "No course relations") : affected.joined(separator: "、")
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await confirmDialog(title: ui("将原文件移到废纸篓？", "Move the Source File to Trash?"), message: ui("这会把唯一原文件移到废纸篓，并从所有课程中删除。\n文件：\(displayTitle(for: item))\n路径：\(sourceURL.path)\n受影响课程：\(courseSummary)", "This moves the only source file to Trash and deletes it from every course.\nFile: \(displayTitle(for: item))\nPath: \(sourceURL.path)\nAffected courses: \(courseSummary)"), action: ui("移到废纸篓", "Move to Trash")) else { return }
            do { try await self.moveItemSourceToTrash(itemID) } catch is CancellationError { return } catch {
                self.recordCourseLibraryUIFailure(error, operation: "move_content_source_to_trash", path: sourceURL)
                let message: String
                switch error as? ContentSourceRemovalError {
                case .itemUnavailable: message = self.ui("找不到这份内容的真实原文件；课程记录没有删除。请重新连接资料库或在 Finder 中确认文件位置。", "The original file could not be found, and the course record was not deleted. Reconnect the library or confirm the file location in Finder.")
                case .sourceChanged: message = self.ui("原文件在操作期间发生了变化；魏碑没有移动或覆盖它，课程关系保持不变。请核对文件后重试。", "The original file changed during the operation. WeiBei did not move or overwrite it, and course relations are unchanged. Check the file, then try again.")
                case .trashMoveFailed: message = self.ui("删除未完整完成，魏碑无法确认原文件当前位置；课程记录变更未完成提交。请检查原位置和废纸篓后再操作。", "Deletion did not fully complete, and WeiBei could not confirm the original file's current location. The course record change was not committed. Check the original location and Trash before continuing.")
                case nil: message = self.ui("原文件没有移到废纸篓，课程记录保持不变。请确认资料库和废纸篓可用后重试。", "The original file was not moved to Trash, and the course record is unchanged. Make sure the library and Trash are available, then try again.")
                }
                self.showImportantOperationError(message)
            }
        }
    }

    @discardableResult
    private func backfillSharedItemLocation(itemID: String) -> Bool {
        guard let index = importedItems.firstIndex(where: { $0.id == itemID }), case .common(let relativePath) = importedItems[index].storage,
              let root = courseLibraryRootURL, let resolved = PathPolicy.resolvedRelativePath(relativePath, inside: root) else { return false }
        if importedItems[index].urlPath == nil { importedItems[index].urlPath = resolved.path }
        if importedItems[index].importedFileIdentity == nil { importedItems[index].importedFileIdentity = importedFileIdentityResolver(resolved) }
        return importedItems[index].url != nil
    }

    func moveItemSourceToTrash(_ itemID: String) async throws {
        guard importedItems.contains(where: { $0.id == itemID }) else { throw ContentSourceRemovalError.itemUnavailable }
        try await withCourseFileMutation(courseIDs: Set(courseIDs(for: itemID)), itemIDs: [itemID]) {
            await flushPendingNotePersistenceAsync(for: itemID)
            while let task = courseNoteWriteTasksByItemID[itemID] { await task.value }
            if !(await flushPendingWorkspaceSaveAsync()) {
                guard await userOperationRisks.confirm(title: ui("仍然将原文件移到废纸篓？", "Move the source file to Trash anyway?"), actionLabel: ui("将原文件移到废纸篓", "Move File to Trash"), message: ui("部分草稿或删除记录尚未保存。继续仍会将原文件移到废纸篓；未保存的修改可能无法恢复，重启后旧入口可能再次出现。选择先不，会保留或恢复原文件。", "Some drafts or deletion records are not saved. Continuing moves the original file to Trash. Unsaved edits may be unrecoverable, and the old entry may reappear after restarting. Choosing Not Now keeps or restores the original file.")) else { throw CancellationError() }
            }
            guard let itemIndex = importedItems.firstIndex(where: { $0.id == itemID }) else { throw ContentSourceRemovalError.itemUnavailable }
            _ = backfillSharedItemLocation(itemID: itemID)
            if case .common = importedItems[itemIndex].storage { _ = resolveTrackedImportedFile(at: itemIndex) }
            guard let sourceURL = importedItems[itemIndex].url, let expectedIdentity = importedItems[itemIndex].importedFileIdentity else { throw ContentSourceRemovalError.itemUnavailable }
            var formerSharedLinks: [(url: URL, quarantineURL: URL, identity: ImportedFileIdentity?)] = []
            if case .common = importedItems[itemIndex].storage {
                formerSharedLinks = courseItemMemberships.compactMap { m in
                    guard m.itemID == itemID, let root = courseRootURL(for: m.courseID), let rel = m.courseRelativePath,
                          let linkURL = Self.backgroundRawRelativeURL(rel, inside: root), let identity = m.entryIdentity else { return nil }
                    return (linkURL, linkURL.deletingLastPathComponent().appendingPathComponent(".weibei-link-cleanup-\(UUID().uuidString.lowercased())"), identity)
                }
            }
            let sourceSnapshot: CourseFileSnapshot
            do { sourceSnapshot = try await courseProjectFileWorker.stableSnapshot(at: sourceURL, expectedIdentity: expectedIdentity) } catch { throw ContentSourceRemovalError.sourceChanged }
            let trashMover = contentSourceTrashMover
            var movedTrashURL: URL?
            do {
                let trashURL = try await Task.detached(priority: .userInitiated) { try trashMover(sourceURL) }.value
                movedTrashURL = trashURL
                _ = try await courseProjectFileWorker.stableSnapshot(at: trashURL, expectedIdentity: expectedIdentity, expectedSnapshot: sourceSnapshot)
            } catch {
                if let movedTrashURL { _ = await courseProjectFileWorker.restoreIsolatedFile(from: movedTrashURL, to: sourceURL) }
                throw ContentSourceRemovalError.trashMoveFailed
            }
            guard movedTrashURL != nil else { throw ContentSourceRemovalError.trashMoveFailed }
            removeItemRegistration(itemID)
            if !(await persistWorkspaceNow()) {
                save()
                showImportantOperationError(ui("原文件已移到废纸篓，但删除记录尚未保存，重启后可能再次显示旧入口。可以从废纸篓找回原文件，或重试保存。", "The original file is in Trash, but the deletion record is not saved yet. Its old entry may reappear after restarting. You can recover the file from Trash or retry saving."))
            }
            await cleanupSymbolicLinks(formerSharedLinks, destinationURL: sourceURL)
            courseDocumentSearchIndex.synchronize(allItems)
            invalidateAgentContext()
        }
    }

    private func confirmManagedCourseMove(sourceURL: URL, courseID: UUID, role: CourseOwnedFileRole, verb: String, isSharing: Bool = false) async -> Bool {
        guard let root = courseRootURL(for: courseID) else { return false }
        if role == .note, !isSharing, let course = course(withID: courseID) {
            let message = ui("将「\(sourceURL.lastPathComponent)」移到「\(course.title)」？附图会一起复制，其他笔记使用的原图会保留。",
                             "Move “\(sourceURL.lastPathComponent)” to “\(course.title)”? Its images will be copied and the originals kept for other notes.")
            return await confirmDialog(title: verb, message: message, action: verb)
        }
        let target = root.appendingPathComponent(role.directoryName, isDirectory: true).appendingPathComponent(sourceURL.lastPathComponent)
        return await confirmDialog(title: verb, message: "\(ui("来源", "Source"))：\(sourceURL.path)\n\(ui("目标", "Target"))：\(target.path)", action: verb)
    }

    private func removeSharedItem(itemID: String, fromCourseID courseID: UUID) async throws {
        try await withCourseFileMutation(courseIDs: [courseID], itemIDs: [itemID]) {
            guard let item = importedItems.first(where: { $0.id == itemID }), case .common = item.storage,
                  let sharedURL = item.url, let sharedIdentity = item.importedFileIdentity, let root = courseRootURL(for: courseID),
                  let membership = courseItemMemberships.first(where: { $0.courseID == courseID && $0.itemID == itemID }),
                  let relativePath = membership.courseRelativePath, let linkURL = Self.backgroundRawRelativeURL(relativePath, inside: root),
                  let linkIdentity = membership.entryIdentity else { return }
            _ = try await courseProjectFileWorker.stableSnapshot(at: sharedURL, expectedIdentity: sharedIdentity)
            let (txDir, txDirID) = try createAndVerifyTransactionDirectory(transactionID: UUID(), inside: root), isolatedLinkURL = txDir.appendingPathComponent("isolated-link"), previous = courseItemMemberships
            func rollbackLink() async {
                if FileWorker.identity(at: linkURL) == nil { _ = await courseProjectFileWorker.restoreIsolatedFile(from: isolatedLinkURL, to: linkURL) }
                await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.sharedTxCleanupNames)
            }
            do {
                try courseProjectMutationHook(.beforeSharedLinkIsolation)
                _ = try await courseProjectFileWorker.isolateSymbolicLinkIfMatching(at: linkURL, to: isolatedLinkURL, destinationURL: sharedURL, expectedIdentity: linkIdentity)
                try courseProjectMutationHook(.afterSharedLinkIsolationBeforeJournal)
            } catch {
                await rollbackLink()
                throw error
            }
            courseItemMemberships.removeAll { $0.courseID == courseID && $0.itemID == itemID }
            guard await persistWorkspaceNow() else {
                courseItemMemberships = previous
                await rollbackLink()
                return
            }
            try courseProjectMutationHook(.afterSharedLinkRemovalWorkspaceSaveBeforeJournal)
            guard await courseProjectFileWorker.isolateAndRemoveSymbolicLinkIfMatching(at: isolatedLinkURL, quarantineURL: txDir.appendingPathComponent("isolated-link-cleanup"), destinationURL: sharedURL, expectedIdentity: linkIdentity) else { throw CourseOwnedFileError.verificationFailed }
            await safelyRemoveTransactionDirectoryInBackground(txDir, expectedIdentity: txDirID, allowedNames: Self.sharedTxCleanupNames)
            invalidateAgentContext()
        }
    }

#if DEBUG
    func moveItemSourceToTrashWithBlockedBackgroundSaveForSelfCheck(_ itemID: String, whileBlocked: @escaping @MainActor () -> Void) async throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        let prevMode = usesBackgroundWorkspacePersistenceForSelfCheck
        usesBackgroundWorkspacePersistenceForSelfCheck = true
        defer { usesBackgroundWorkspacePersistenceForSelfCheck = prevMode }
        let generation = workspaceSaveGeneration &+ 1
        await courseProjectFileWorker.prepareWorkspacePersistenceGateForSelfCheck(generation: generation)
        let deletion = Task { @MainActor in try await self.moveItemSourceToTrash(itemID) }
        await courseProjectFileWorker.waitUntilWorkspacePersistenceEnteredForSelfCheck(generation: generation)
        whileBlocked()
        await courseProjectFileWorker.releaseWorkspacePersistenceForSelfCheck(generation: generation)
        try await deletion.value
    }
#endif

    func installRootlessCourseForSelfCheck(title: String) -> UUID {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        let course = Course(title: title, colorIndex: nextCourseColorIndex())
        courses.append(course)
        courseKnowledgeProfiles.append(CourseKnowledgeProfile(courseID: course.id))
        activeCourseID = course.id
        save()
        return course.id
    }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
