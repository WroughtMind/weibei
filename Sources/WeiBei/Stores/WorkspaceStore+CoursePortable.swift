import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    private typealias PathPolicy = CourseProjectPathPolicy
    private typealias FileWorker = CourseProjectFileWorker

    @discardableResult
    func exportPortableCourseCopy(courseID: UUID, to targetRoot: URL) async throws -> URL {
        try await exportPortableCourseCopy(courseID: courseID, to: targetRoot, stageHook: { _ in }).root
    }

    @discardableResult
    func exportPortableCourseCopyForSelfCheck(
        courseID: UUID, to targetRoot: URL, stageHook: @escaping @Sendable (CoursePortableExportStage) throws -> Void = { _ in }
    ) throws -> CoursePortableExportResult {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return try waitForCourseFileOperation { try await self.exportPortableCourseCopy(courseID: courseID, to: targetRoot, stageHook: stageHook) }
    }

    private func exportPortableCourseCopy(
        courseID: UUID, to targetRoot: URL, stageHook: @escaping @Sendable (CoursePortableExportStage) throws -> Void
    ) async throws -> CoursePortableExportResult {
        guard let course = course(withID: courseID), let rawRoot = courseRootURL(for: courseID),
              let sourceRoot = try? PathPolicy.existingDirectory(rawRoot), let sourceRootID = importedFileIdentityResolver(sourceRoot),
              course.sourceRootIdentity == sourceRootID else { throw CourseProjectRootError.unavailableLibrary }
        guard !courseHasUnstableState(courseID) else { throw CoursePortableExportError.unstableCourseState }

        var state = try makeCoursePortableState(courseID: courseID, revision: coursePortableStateRevisions[courseID] ?? 0, savedAt: Date())
        var itemsByID: [String: StudyItem] = [:], membershipsByItemID: [String: CourseItemMembership] = [:]
        for item in importedItems { guard itemsByID.updateValue(item, forKey: item.id) == nil else { throw CoursePortableStateError.duplicateItemID } }
        for m in courseItemMemberships where m.courseID == courseID {
            guard membershipsByItemID.updateValue(m, forKey: m.itemID) == nil else { throw CoursePortableStateError.duplicateItemID }
        }

        var sharedMaterials: [CoursePortableExportSharedMaterial] = []
        for index in state.items.indices {
            let portable = state.items[index]
            guard case let .sharedReference(sharedRelPath, expectedDigest) = portable.storage else { continue }
            guard let expectedDigest, let item = itemsByID[portable.itemID],
                  let m = membershipsByItemID[portable.itemID], m.courseRelativePath == portable.courseRelativePath,
                  case let .common(itemSharedPath) = item.storage, itemSharedPath == sharedRelPath,
                  item.contentDigest == expectedDigest, let sharedURL = item.url, let libraryRoot = courseLibraryRootURL,
                  let expectedSharedURL = canonicalSharedFileURL(relativePath: sharedRelPath, role: CourseOwnedFileRole(portableItem: portable), inside: libraryRoot),
                  PathPolicy.isSame(expectedSharedURL, sharedURL),
                  let linkURL = rawCourseItemURL(relativePath: portable.courseRelativePath, inside: sourceRoot),
                  let linkIdentity = FileWorker.identity(at: linkURL), FileWorker.isSymbolicLink(at: linkURL),
                  FileWorker.symbolicLink(at: linkURL, pointsTo: sharedURL) else { throw CoursePortableStateError.invalidItemStorage }
            let sourceInfo = try await wrapExportSourceStep("validate", path: portable.courseRelativePath, url: sharedURL) {
                try await courseProjectFileWorker.validatedRegularSource(sharedURL)
            }
            let sourceSnapshot = try await wrapExportSourceStep("snapshot", path: portable.courseRelativePath, url: sourceInfo.url) {
                try await courseProjectFileWorker.stableSnapshot(at: sourceInfo.url, expectedIdentity: sourceInfo.identity)
            }
            sharedMaterials.append(CoursePortableExportSharedMaterial(
                itemID: item.id, courseRelativePath: portable.courseRelativePath, sharedRelativePath: sharedRelPath,
                linkIdentity: linkIdentity, sourceURL: sourceInfo.url, sourceIdentity: sourceInfo.identity, sourceSnapshot: sourceSnapshot
            ))
            state.items[index].storage = .courseOwned
        }

        state = try state.validated(expectedCourseID: courseID)
        let sharedDirectory = sharedMaterials.isEmpty ? nil : courseLibraryRootURL
        if !sharedMaterials.isEmpty, sharedDirectory == nil { throw CourseProjectRootError.unavailableLibrary }
        return try await courseProjectFileWorker.exportPortableCourse(
            CoursePortableExportRequest(
                courseID: courseID, sourceRoot: sourceRoot, sourceRootIdentity: sourceRootID,
                sharedDirectory: sharedDirectory, targetRoot: targetRoot, portableStateData: try encodedCoursePortableState(state),
                requiredRegularRelativePaths: Set(state.items.map(\.courseRelativePath)), sharedMaterials: sharedMaterials
            ),
            stageHook: stageHook
        )
    }

    private func wrapExportSourceStep<T>(_ stage: String, path: String, url: URL, _ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch {
            WeiBeiLog.workspace.error("code=course_export_source_unavailable stage=\(stage, privacy: .public) underlying=\(WeiBeiLog.code(error), privacy: .public) path=\(url.path, privacy: .private) reason=\(WeiBeiLog.truncated(error.localizedDescription), privacy: .private)")
            throw CoursePortableExportError.invalidSourceEntry(path: path, reason: error.localizedDescription)
        }
    }

    // MARK: - Self-Check Adapters

    func isolatedCourseNoteOpenDoesNotReadForSelfCheck(itemID: String, courseID: UUID) -> Bool {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        courseNoteLoadGenerationByItemID[itemID, default: 0] &+= 1
        courseNoteLoadTasksByItemID.removeValue(forKey: itemID)?.cancel()
        loadedCourseNoteTextByItemID.removeValue(forKey: itemID)
        lastCourseNoteReadRanOnMainThread = nil
        openCourseNote(itemID, in: courseID)
        return activeNotebookItemID == itemID && courseNoteLoadTasksByItemID[itemID] == nil && loadedCourseNoteTextByItemID[itemID] == nil && lastCourseNoteReadRanOnMainThread == nil
    }

    func courseMarkdownRoundTripRunsOffMainForSelfCheck(itemID: String, markdown: String) throws -> (read: Bool, write: Bool) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return try waitForCourseFileOperation {
            guard let item = self.importedItems.first(where: { $0.id == itemID }), item.isNotebookNote,
                  case .courseOwned = item.storage, let url = item.url, let identity = item.importedFileIdentity else { throw CourseOwnedFileError.verificationFailed }
            let read = try await self.courseProjectFileWorker.readMarkdown(at: url, expectedIdentity: identity)
            self.lastCourseNoteReadRanOnMainThread = read.ranOnMainThread
            await self.persistNoteAsync(markdown, for: item)
            self.lastCourseNoteWriteRanOnMainThread = true
            return (!read.ranOnMainThread, true)
        }
    }

    func writeCourseMarkdownForSelfCheck(itemID: String, markdown: String) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let item = importedItems.first(where: { $0.id == itemID }), item.isNotebookNote, case .courseOwned = item.storage else { throw CourseOwnedFileError.verificationFailed }
        persistCourseOwnedNote(markdown, itemID: itemID)
        if notesByItemID[itemID] != nil { throw CourseOwnedFileError.verificationFailed }
    }

    func leaveCourseNoteDraftAfterFailedWriteForSelfCheck(itemID: String, markdown: String) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard importedItems.contains(where: { $0.id == itemID && $0.isNotebookNote }) else { throw CourseOwnedFileError.verificationFailed }
        setNoteDraft(markdown, for: itemID)
        pendingNoteWritesByItemID.removeValue(forKey: itemID)
        for m in courseItemMemberships where m.itemID == itemID { dirtyPortableCourseIDs.insert(m.courseID) }
        save()
    }

    func lastSelfWrittenNoteDigestForSelfCheck(itemID: String) -> String? {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return lastSelfWrittenNoteDigestsByItemID[itemID]
    }

    func seedLastSelfWrittenNoteDigestForSelfCheck(itemID: String, digest: String?) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        lastSelfWrittenNoteDigestsByItemID[itemID] = digest
    }

    func portableNoteDraftsForSelfCheck(courseID: UUID) throws -> [CoursePortableNoteDraft] {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return try makeCoursePortableState(courseID: courseID, revision: coursePortableStateRevisions[courseID] ?? 0, savedAt: Date()).pendingNoteDrafts
    }

    func forcePersistPortableCourseStatesForSelfCheck(courseIDs: Set<UUID>) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        dirtyPortableCourseIDs.formUnion(courseIDs)
        persistedWorkspaceCourseIDs.formUnion(courseIDs)
        let skipping = Set(courses.map(\.id)).subtracting(courseIDs)
        _ = try waitForCourseFileOperation { await self.persistWorkspaceNow(skippingPortableCourseIDs: skipping) }
    }

    func reapplyPortableCourseStateWithoutLocalDraftWipeForSelfCheck(courseID: UUID) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let stateURL = coursePortableStateURL(for: courseID), let data = try? Data(contentsOf: stateURL) else { throw CourseOwnedFileError.verificationFailed }
        try applyCoursePortableState(try JSONDecoder().decode(CoursePortableState.self, from: data).validated(expectedCourseID: courseID), courseID: courseID)
    }

    func pendingCourseMarkdownDraftForSelfCheck(itemID: String) -> String? {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return notesByItemID[itemID]
    }

    func waitForCourseNoteWritesForSelfCheck() throws { try waitUntilForSelfCheck { self.courseNoteWritesInFlight.isEmpty } }
    func waitForCourseNoteLoadsForSelfCheck() throws { try waitUntilForSelfCheck { self.courseNoteLoadTasksByItemID.isEmpty } }

    private func waitUntilForSelfCheck(_ satisfied: () -> Bool) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        let deadline = Date(timeIntervalSinceNow: 20)
        while !satisfied(), Date() < deadline { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
        guard satisfied() else { throw CourseOwnedFileError.verificationFailed }
    }

    func stagePendingCourseNoteForSelfCheck(itemID: String, markdown: String) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        guard let item = importedItems.first(where: { $0.id == itemID && $0.isNotebookNote }) else { throw CourseOwnedFileError.verificationFailed }
        scheduleNotePersistence(markdown, for: item)
    }

    func discardPendingCourseNoteForSelfCheck(itemID: String) {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        cancelPendingNotePersistence(for: itemID)
        pendingNotePersistenceByItemID.removeValue(forKey: itemID)
    }

    // MARK: - Course Note Open & Creation

    @discardableResult
    func openCourseNote(_ itemID: String, in requestedCourseID: UUID? = nil, keepLibraryOpen: Bool = false) -> Bool {
        guard importedItems.contains(where: { $0.id == itemID && $0.isNotebookNote }) else { return false }
        if let requestedCourseID {
            guard itemIsAvailableInCourseContext(itemID: itemID, courseID: requestedCourseID) else { return false }
            activeCourseID = requestedCourseID
        }
        guard fileMissingSinceByItemID[itemID] == nil else { return false }
        dismissCourseWorkspace(restoringFocus: false)
        if !keepLibraryOpen { showLibrary = false }
        select(itemID: itemID)
        return true
    }

    @discardableResult
    func createCourseNotebookNote(courseID: UUID, title rawTitle: String) async -> String? {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            showTransientNoteStatus(ui("笔记名不能为空。", "Note name cannot be empty."))
            return nil
        }
        return await createCourseNotebookNote(courseID: courseID, title: safeFileStem(title), markdown: defaultNotebookNote())
    }

    func createCourseNotebookNote(
        courseID: UUID, title: String, markdown: String, revealInWorkspace: Bool = true,
        conflictResolution: CourseFileConflictResolution = .cancel, presentsError: Bool = true
    ) async -> String? {
        do {
            let result = try await transactCourseOwnedFile(
                courseID: courseID, role: .note, fileName: "\(safeFileStem(title)).md",
                sourceURL: nil, sourceIdentity: nil, generatedData: Data(markdown.utf8), conflictResolution: conflictResolution
            )
            if revealInWorkspace {
                requestNoteSelectionTransition(to: result.item.id) { [weak self] in
                    guard let self else { return }
                    (activeNotebookItemID, noteText) = (result.item.id, markdown)
                    revealRichWritingSurface()
                    focus(.notes)
                }
            }
            return result.item.id
        } catch {
            if presentsError {
                recordCourseLibraryUIFailure(error, operation: "create_course_note", path: courseRootURL(for: courseID))
                showImportantOperationError(ui("课程笔记未完成登记；现有笔记未被覆盖，但课程“笔记”目录可能留有已写入副本。请检查后再重试。", "The course note was not fully registered. Existing notes were not overwritten, but a written copy may remain in the course Notes folder. Check the folder before trying again."))
            }
            return nil
        }
    }

    func createCourseNotebookNoteForSelfCheck(courseID: UUID, title: String) -> String? {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return try? waitForCourseFileOperation { await self.createCourseNotebookNote(courseID: courseID, title: title) }
    }

    // MARK: - Portable State Construction & Restore

    private func coursePortableStateURL(for courseID: UUID) -> URL? {
        guard let root = courseRootURL(for: courseID),
              let metadata = try? PathPolicy.existingDirectory(root.appendingPathComponent(".weibei", isDirectory: true)),
              PathPolicy.contains(root, metadata, includingRoot: false), PathPolicy.isSame(metadata, metadata.resolvingSymlinksInPath()) else { return nil }
        return metadata.appendingPathComponent("course-state.json", isDirectory: false)
    }

    func makeCoursePortableState(courseID: UUID, revision: UInt64, savedAt: Date) throws -> CoursePortableState {
        let workspace = PersistedWorkspace(
            importedItems: importedItems, notesByItemID: notesByItemID, courses: courses, noteSourceLinks: noteSourceLinks,
            studyLocationsByItemID: studyLocationsByItemID, studyLocationsByCourseID: studyLocationsByCourseID,
            courseResumePoints: courseResumePoint(for: courseID).map { [$0] },
            learningMemoryStates: learningMemoryStates, courseKnowledgeProfiles: courseKnowledgeProfiles, studySessions: studySessions
        )
        return try FileWorker.makePortableState(courseID: courseID, revision: revision, savedAt: savedAt, workspace: workspace, courseItemMemberships: courseItemMemberships)
    }

    private func encodedCoursePortableState(_ state: CoursePortableState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }

    func coursePortableStatePayloadDigest(_ state: CoursePortableState) throws -> String {
        var normalized = state
        (normalized.revision, normalized.savedAt) = (0, Date(timeIntervalSince1970: 0))
        return Self.noteContentDigest(try encodedCoursePortableState(normalized))
    }

    private func readCoursePortableState(at url: URL, expectedCourseID: UUID) throws -> CoursePortableState {
        guard let dirID = FileWorker.identity(at: url.deletingLastPathComponent()) else { throw CoursePortableStateError.unsafeRelativePath }
        return try JSONDecoder().decode(CoursePortableState.self, from: FileWorker.readPortableState(at: url, expectedDirectoryIdentity: dirID)).validated(expectedCourseID: expectedCourseID)
    }

    @discardableResult
    func restorePortableCourseStates() -> Bool {
        var changed = false, unreadable = unreadableCourseHistoryIDs.intersection(courses.map(\.id))
        for courseID in courses.map(\.id) {
            guard let stateURL = coursePortableStateURL(for: courseID) else { continue }
            guard FileManager.default.fileExists(atPath: stateURL.path) else {
                needsPortableCourseStateBootstrap = true
                if coursePortableStateDigests[courseID] != nil { dirtyPortableCourseIDs.insert(courseID) }
                continue
            }
            do {
                let state = try readCoursePortableState(at: stateURL, expectedCourseID: courseID)
                let diskDigest = try coursePortableStatePayloadDigest(state)
                try applyCoursePortableState(state, courseID: courseID)
                (coursePortableStateRevisions[courseID], coursePortableStateDigests[courseID]) = (state.revision, diskDigest)
                dirtyPortableCourseIDs.remove(courseID)
                blockedPortableCourseIDs.remove(courseID)
                oversizedPortableCourseIDs.remove(courseID)
                unreadable.remove(courseID)
                changed = true
            } catch {
                unreadable.insert(courseID)
                blockedPortableCourseIDs.insert(courseID)
                dirtyPortableCourseIDs.insert(courseID)
                needsPortableCourseStateBootstrap = true
                let title = course(withID: courseID)?.title
                reportWorkspaceSaveFailure(.courseStateUnreadable, ui(
                    "“\(title ?? "课程")”的课程状态无法读取；课程文件没有被覆盖。请恢复该课程的状态文件或重新连接原课程文件夹后重试。",
                    "The course state for “\(title ?? "Course")” could not be read. Course files were not overwritten. Restore that course's state file or reconnect its original folder, then retry."
                ), reason: error.localizedDescription)
                changed = true
            }
        }
        if unreadable != unreadableCourseHistoryIDs { unreadableCourseHistoryIDs = unreadable }
        return changed
    }

    private func rawCourseItemURL(relativePath: String, inside root: URL) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let resolvedParent = components.dropLast().reduce(canonicalRoot) { $0.appendingPathComponent(String($1), isDirectory: true) }.resolvingSymlinksInPath().standardizedFileURL
        guard PathPolicy.contains(canonicalRoot, resolvedParent, includingRoot: true) else { return nil }
        let candidate = resolvedParent.appendingPathComponent(String(components.last!), isDirectory: false).standardizedFileURL
        return PathPolicy.contains(canonicalRoot, candidate, includingRoot: false) ? candidate : nil
    }

    private func canonicalSharedFileURL(relativePath: String, role: CourseOwnedFileRole, inside libraryRoot: URL) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        let allowedDirs: Set<Substring> = role == .note ? [Substring(role.commonDirectoryName)] : [Substring(role.commonDirectoryName), "共享文稿"]
        guard components.count == 2, allowedDirs.contains(components[0]),
              let candidate = PathPolicy.resolvedRelativePath(relativePath, inside: libraryRoot),
              PathPolicy.isSame(candidate.deletingLastPathComponent(), libraryRoot.appendingPathComponent(String(components[0]), isDirectory: true).resolvingSymlinksInPath().standardizedFileURL) else { return nil }
        return candidate
    }

    private func validatedRegularNonSymlinkIdentity(at candidate: URL, expectedKind: StudyItemKind, inaccessibleError: CoursePortableStateError, invalidError: CoursePortableStateError) throws -> ImportedFileIdentity? {
        switch FileWorker.entryPresence(at: candidate) {
        case .absent, .presentUnmaterialized: return nil
        case .inaccessible: throw inaccessibleError
        case .present: break
        }
        let v = try candidate.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey])
        guard v.isRegularFile == true, v.isDirectory != true, v.isSymbolicLink != true, v.isAliasFile != true,
              !FileWorker.isSymbolicLink(at: candidate), PathPolicy.isSame(candidate, candidate.resolvingSymlinksInPath()),
              StudyItemKind.detect(from: candidate) == expectedKind, let identity = importedFileIdentityResolver(candidate) else { throw invalidError }
        return identity
    }

    private func resolvedSharedPortableFile(relativePath: String, expectedDigest: String, expectedKind: StudyItemKind) throws -> (url: URL, identity: ImportedFileIdentity)? {
        guard let libraryRoot = courseLibraryRootURL else { return nil }
        let first = relativePath.split(separator: "/", omittingEmptySubsequences: false).first
        let role: CourseOwnedFileRole = (first == Substring(CourseLibraryLayout.commonMaterialsDirectoryName) || first == "共享文稿") ? .material : .note
        guard let candidate = canonicalSharedFileURL(relativePath: relativePath, role: role, inside: libraryRoot) else { throw CoursePortableStateError.crossCourseReference }
        guard let identity = try validatedRegularNonSymlinkIdentity(at: candidate, expectedKind: expectedKind, inaccessibleError: .crossCourseReference, invalidError: .crossCourseReference) else { return nil }
        let snapshot = try FileWorker.snapshotFile(at: candidate)
        return (snapshot.sha256 == expectedDigest && importedFileIdentityResolver(candidate) == identity) ? (candidate, identity) : nil
    }

    private func validatedPortableSharedLink(at candidate: URL, sharedURL: URL) throws -> ImportedFileIdentity? {
        switch FileWorker.entryPresence(at: candidate) {
        case .absent, .presentUnmaterialized: return nil
        case .inaccessible: throw CoursePortableStateError.invalidItemStorage
        case .present: break
        }
        guard FileWorker.isSymbolicLink(at: candidate), let identity = importedFileIdentityResolver(candidate),
              FileWorker.symbolicLink(at: candidate, pointsTo: sharedURL), importedFileIdentityResolver(candidate) == identity else { throw CoursePortableStateError.invalidItemStorage }
        return identity
    }

    func applyCoursePortableState(_ rawState: CoursePortableState, courseID: UUID) throws {
        let state = try rawState.validated(expectedCourseID: courseID)
        guard let courseIndex = courses.firstIndex(where: { $0.id == courseID }), let root = courseRootURL(for: courseID) else { throw CoursePortableStateError.courseIdentityMismatch }
        let previousMemberships = courseItemMemberships.filter { $0.courseID == courseID }
        let previousItemIDs = Set(previousMemberships.map(\.itemID))
        let pathlessMemberships = previousMemberships.filter { $0.courseRelativePath == nil }
        let (stateItemIDs, stateRelPaths) = (Set(state.items.map(\.itemID)), Set(state.items.map(\.courseRelativePath)))
        let itemsByID = Dictionary(importedItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unlistedOwned = previousMemberships.filter { m in
            guard let rel = m.courseRelativePath, !stateItemIDs.contains(m.itemID), !stateRelPaths.contains(rel),
                  let item = itemsByID[m.itemID], case .courseOwned(let ownerID, _) = item.storage, ownerID == courseID else { return false }
            if notesByItemID[m.itemID] != nil || pendingNoteWritesByItemID[m.itemID] != nil { return true }
            return rawCourseItemURL(relativePath: rel, inside: root).map { FileWorker.entryPresence(at: $0) != .absent } ?? false
        }
        let retainedLocalIDs = Set(pathlessMemberships.map(\.itemID)).union(unlistedOwned.map(\.itemID))
        let previousNoteIDs = Set(importedItems.lazy.filter { previousItemIDs.contains($0.id) && $0.isNotebookNote }.map(\.id))
        let retainedLocalNoteIDs = previousNoteIDs.intersection(retainedLocalIDs)
        let otherCourseItemIDs = Set(courseItemMemberships.lazy.filter { $0.courseID != courseID }.map(\.itemID))
        let previousRelationIDs = Set(noteSourceLinks.lazy.filter { previousItemIDs.contains($0.noteItemID) && previousItemIDs.contains($0.sourceItemID) }.map(\.id))
        guard Set(noteSourceLinks.lazy.filter { !previousRelationIDs.contains($0.id) }.map(\.id)).isDisjoint(with: Set(state.noteSourceLinks.map(\.id))) else { throw CoursePortableStateError.invalidRelation }
        let recordedLibraryRoot = courseLibraryRootURL ?? courseLibraryRootPath.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL : nil }

        var restoredItemsByID: [String: StudyItem] = [:], restoredMemberships: [CourseItemMembership] = []
        for portable in state.items {
            guard let candidate = rawCourseItemURL(relativePath: portable.courseRelativePath, inside: root) else { throw CoursePortableStateError.unsafeRelativePath }
            let existing = itemsByID[portable.itemID]
            let storage: StudyItemStorage, itemURL: URL?, itemIdentity, membershipIdentity: ImportedFileIdentity?, membershipDocID: UInt64?
            var preservedExistingShared: StudyItem?

            switch portable.storage {
            case .courseOwned:
                storage = .courseOwned(ownerCourseID: courseID, relativePath: portable.courseRelativePath)
                if let id = try validatedRegularNonSymlinkIdentity(at: candidate, expectedKind: portable.kind, inaccessibleError: .unsafeRelativePath, invalidError: .invalidItemStorage) {
                    guard importedFileIdentityResolver(candidate) == id else { throw CoursePortableStateError.invalidItemStorage }
                    let docID = try candidate.resourceValues(forKeys: [.documentIdentifierKey]).documentIdentifier.flatMap { $0 >= 0 ? UInt64($0) : nil }
                    guard importedFileIdentityResolver(candidate) == id else { throw CoursePortableStateError.invalidItemStorage }
                    (itemIdentity, membershipIdentity, membershipDocID, itemURL) = (id, id, docID, candidate)
                } else { (itemIdentity, membershipIdentity, membershipDocID, itemURL) = (nil, nil, nil, nil) }
            case let .sharedReference(sharedRelPath, expectedDigest):
                guard let expectedDigest else { throw CoursePortableStateError.invalidItemStorage }
                storage = .common(relativePath: sharedRelPath)
                if let existing, existingSharedMatches(existing, sharedRelativePath: sharedRelPath, knownItemIDs: previousItemIDs.union(otherCourseItemIDs)) {
                    guard case let .common(existingPath) = existing.storage, existingPath == sharedRelPath else { throw CoursePortableStateError.crossCourseReference }
                    (preservedExistingShared, itemURL, itemIdentity) = (existing, existing.url, existing.importedFileIdentity)
                } else {
                    let resolved = try resolvedSharedPortableFile(relativePath: sharedRelPath, expectedDigest: expectedDigest, expectedKind: portable.kind)
                    (itemURL, itemIdentity) = (resolved?.url, resolved?.identity)
                }
                if let recordedLibraryRoot {
                    guard let linkTarget = PathPolicy.resolvedRelativePath(sharedRelPath, inside: recordedLibraryRoot) else { throw CoursePortableStateError.invalidItemStorage }
                    membershipIdentity = try validatedPortableSharedLink(at: candidate, sharedURL: linkTarget)
                } else { membershipIdentity = nil }
                membershipDocID = nil
            }
            if let existing, !previousItemIDs.contains(existing.id), existing.storage != storage { throw CoursePortableStateError.crossCourseReference }
            restoredItemsByID[portable.itemID] = preservedExistingShared ?? StudyItem(
                id: portable.itemID, title: portable.title, subtitle: candidate.lastPathComponent, kind: portable.kind,
                urlPath: itemURL?.path, importedFileIdentity: itemIdentity, isSample: false,
                isNotebookNote: portable.isNotebookNote, appearsInMaterials: portable.appearsInMaterials, storage: storage,
                contentRevision: portable.contentRevision, contentDigest: portable.contentDigest,
                fileByteCount: portable.fileByteCount, fileModificationTimeNanoseconds: portable.fileModificationTimeNanoseconds
            )
            restoredMemberships.append(CourseItemMembership(
                courseID: courseID, itemID: portable.itemID, courseRelativePath: portable.courseRelativePath,
                entryIdentity: membershipIdentity, documentIdentifier: membershipDocID, createdAt: portable.membershipCreatedAt
            ))
        }

        importedItems.removeAll { previousItemIDs.contains($0.id) && !otherCourseItemIDs.contains($0.id) && !retainedLocalIDs.contains($0.id) }
        for item in restoredItemsByID.values.sorted(by: { $0.id < $1.id }) {
            if let idx = importedItems.firstIndex(where: { $0.id == item.id }) { importedItems[idx] = item } else { importedItems.append(item) }
        }
        courseItemMemberships.removeAll { $0.courseID == courseID }
        courseItemMemberships.append(contentsOf: restoredMemberships)
        let restoredIDs = Set(restoredMemberships.map(\.itemID))
        for m in pathlessMemberships + unlistedOwned where !restoredIDs.contains(m.itemID) { courseItemMemberships.append(m) }

        (courses[courseIndex].title, courses[courseIndex].colorIndex, courses[courseIndex].createdAt, courses[courseIndex].updatedAt) =
            (state.metadata.title, state.metadata.colorIndex, state.metadata.createdAt, state.metadata.updatedAt)
        if state.schemaVersion == 1 { mergeLegacyPortableSessions(state.studySessions, courseID: courseID) }
        if let chatID = state.resumePoint?.chatID, let idx = studySessions.firstIndex(where: { $0.id == chatID }), !studySessions[idx].relatedCourseIDs.contains(courseID) {
            studySessions[idx].relatedCourseIDs.append(courseID)
            studySessions[idx].relatedCourseIDs.sort { $0.uuidString < $1.uuidString }
        }
        if let activeStudySessionID, let active = studySessions.first(where: { $0.id == activeStudySessionID }) { messages = active.messages }

        learningMemoryStates.removeAll { $0.scope == .course(courseID) }
        if let memoryState = state.learningMemoryState { learningMemoryStates.append(memoryState) }
        courseKnowledgeProfiles.removeAll { $0.courseID == courseID }
        courseKnowledgeProfiles.append(state.courseKnowledgeProfile ?? CourseKnowledgeProfile(courseID: courseID))
        noteSourceLinks.removeAll { previousRelationIDs.contains($0.id) }
        noteSourceLinks.append(contentsOf: state.noteSourceLinks)
        studyLocationsByCourseID[courseID.uuidString] = state.studyLocationsByItemID
        if !courseResumePoints.contains(where: { $0.courseID == courseID }), let resumePoint = state.resumePoint { courseResumePoints.append(resumePoint) }

        let restoredNoteIDs = Set(state.items.lazy.filter(\.isNotebookNote).map(\.itemID))
        for itemID in previousNoteIDs.union(restoredNoteIDs) where notesByItemID[itemID] == nil && !retainedLocalNoteIDs.contains(itemID) {
            setNoteDraft(nil, for: itemID)
            pendingNoteWritesByItemID.removeValue(forKey: itemID)
            noteBackingContentDigestsByItemID.removeValue(forKey: itemID)
            lastSelfWrittenNoteDigestsByItemID.removeValue(forKey: itemID)
        }
        for item in state.items where item.isNotebookNote && notesByItemID[item.itemID] == nil {
            noteBackingContentDigestsByItemID[item.itemID] = item.contentDigest
            if let digest = item.contentDigest { lastSelfWrittenNoteDigestsByItemID[item.itemID] = digest }
        }
        for draft in state.pendingNoteDrafts where notesByItemID[draft.itemID] == nil {
            setNoteDraft(draft.markdown, for: draft.itemID)
            pendingNoteWritesByItemID[draft.itemID] = PendingNoteWriteState()
        }
        rebuildCourseMembershipsFromStorage()
        refreshRuntimeItemURLs()
    }

    private func existingSharedMatches(_ existing: StudyItem, sharedRelativePath: String, knownItemIDs: Set<String>) -> Bool {
        if case let .common(existingPath) = existing.storage, existingPath == sharedRelativePath { return true }
        let belongsToKnown: Bool
        if case .common = existing.storage { belongsToKnown = true } else { belongsToKnown = knownItemIDs.contains(existing.id) }
        guard belongsToKnown, let existingURL = existing.url, let existingID = existing.importedFileIdentity, let existingDigest = existing.contentDigest,
              let current = try? resolvedSharedPortableFile(relativePath: sharedRelativePath, expectedDigest: existingDigest, expectedKind: existing.kind),
              PathPolicy.isSame(current.url, existingURL), current.identity == existingID else { return false }
        return true
    }

    private func mergeLegacyPortableSessions(_ legacySessions: [StudySession], courseID: UUID) {
        for var legacy in legacySessions {
            if let idx = studySessions.firstIndex(where: { $0.id == legacy.id }) {
                studySessions[idx].relatedCourseIDs = Set(studySessions[idx].relatedCourseIDs).union(legacy.relatedCourseIDs).union([courseID]).sorted { $0.uuidString < $1.uuidString }
                if studySessions[idx].messages.isEmpty, !legacy.messages.isEmpty {
                    (studySessions[idx].messages, studySessions[idx].messageCount) = (legacy.messages, legacy.messages.count)
                }
            } else {
                legacy.relatedCourseIDs = Set(legacy.relatedCourseIDs + [courseID]).sorted { $0.uuidString < $1.uuidString }
                studySessions.append(legacy)
            }
            sessionMessagePersistence.markLoaded(legacy.id)
        }
    }
}
