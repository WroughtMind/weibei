import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    private typealias PathPolicy = CourseProjectPathPolicy
    private typealias FileWorker = CourseProjectFileWorker

    var needsInitialLibrarySetup: Bool {
        courseLibraryRootPath == nil && courseLibraryRootIdentity == nil && courseLibraryRootBookmarkData == nil && courseLibraryRootURL == nil
    }

    var libraryLocationBusy: Bool { libraryLocationPickerPresented || libraryPlacementInFlight || libraryMigrationInFlight || libraryMigrationProgress != nil }

    func bootstrapDefaultLibraryIfNeeded() {
        guard needsInitialLibrarySetup, !libraryLocationBusy else { return }
        libraryPlacementInFlight = true
        defer { libraryPlacementInFlight = false }
        let root = CourseLibraryLayout.defaultRootURL()
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try configureCourseLibrary(at: root)
            dismissLibrarySetupFailure()
        } catch {
            recordCourseLibraryUIFailure(error, operation: "bootstrap_default_library", path: root)
            showImportantOperationError(ImportantOperationNotice.defaultLibraryBootstrapFailed, message: librarySetupFailureMessage(error))
        }
    }

    func retryBootstrapDefaultLibrary() {
        guard needsInitialLibrarySetup else {
            if courseLibraryRootURL != nil { dismissLibrarySetupFailure() }
            return
        }
        bootstrapDefaultLibraryIfNeeded()
    }

    @discardableResult
    func placeLibrary(at selectedURL: URL) async throws -> URL {
        guard !libraryPlacementInFlight, !libraryMigrationInFlight, libraryMigrationProgress == nil else { throw CourseProjectRootError.libraryOperationInProgress }
        libraryPlacementInFlight = true
        defer { libraryPlacementInFlight = false }
        let placedRoot: URL
        if courseLibraryRootURL != nil {
            placedRoot = try await migrateLibrary(to: selectedURL).destination
        } else {
            guard needsInitialLibrarySetup else { throw CourseProjectRootError.unavailableLibrary }
            let scoped = selectedURL.startAccessingSecurityScopedResource()
            defer { if scoped { selectedURL.stopAccessingSecurityScopedResource() } }
            let destination = try resolveMigrationDestinationFolder(try PathPolicy.existingDirectory(selectedURL))
            try validateLibraryRoot(destination)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try await configureCourseLibraryAsync(at: destination)
            placedRoot = destination
        }
        dismissLibrarySetupFailure()
        return placedRoot
    }

    // A new root is bound before the workspace save finishes. Until the
    // attempt resolves, keep the recovery notice with its launcher controls.
    var launcherLibraryFailure: String? {
        guard importantOperationNotice == .defaultLibraryBootstrapFailed, !showReader, !showAgent, !showNotes else { return nil }
        return importantOperationError
    }

    func librarySetupFailureMessage(_ error: Error) -> String {
        let reason: String
        switch (error as? CocoaError)?.code {
        case .fileWriteFileExists:
            reason = ui("这里已有同名文件，原文件已保留。", "A file with this name already exists. The original file is unchanged.")
        case .fileWriteVolumeReadOnly:
            reason = ui("所选位置是只读的。", "The selected location is read-only.")
        case .fileWriteNoPermission, .fileReadNoPermission:
            reason = ui("魏碑没有权限在这里建立资料库。", "WeiBei does not have permission to create a library here.")
        case .fileWriteOutOfSpace:
            reason = ui("所选位置的可用空间不足。", "There is not enough free space at this location.")
        default:
            reason = (error as? CourseProjectRootError)?.userFacingDescription(language: interfaceLanguage) ?? error.localizedDescription
        }
        return ui("资料库尚未建立。\(reason)\n可以重试，或选择其他位置。", "The library has not been created. \(reason)\nRetry or choose another location.")
    }

    private func dismissLibrarySetupFailure() {
        if importantOperationNotice == .defaultLibraryBootstrapFailed { dismissImportantOperationError() }
    }

    func copyExternalFileIntoLibrary(root: URL, sourceURL: URL, isNote: Bool) async throws -> URL {
        guard let expectedID = courseLibraryRootIdentity, courseLibraryRootURL.map({ PathPolicy.isSame($0, root) }) == true else {
            throw CourseProjectRootError.unavailableLibrary
        }
        let dirName = isNote ? CourseLibraryLayout.commonNotesDirectoryName : CourseLibraryLayout.commonMaterialsDirectoryName
        return try await courseProjectFileWorker.copyImportedFilePreservingOriginal(
            from: sourceURL, into: root.appendingPathComponent(dirName, isDirectory: true), libraryRoot: root, expectedLibraryRootIdentity: expectedID
        )
    }

    func libraryRelativePath(of url: URL) -> String? {
        courseLibraryRootURL.flatMap { PathPolicy.relativePath(of: url, inside: $0) }
    }

    func applyBoundLibraryRoot(_ resolvedRoot: URL, identity: ImportedFileIdentity?, bookmark: Data?, securityScope: URL? = nil) {
        if let securityScope { activeCourseSecurityScopes["library"] = securityScope }
        (courseLibraryRootURL, courseLibraryUnavailableReason) = (resolvedRoot, nil)
        if courseLibraryRootPath != resolvedRoot.path { courseLibraryRootPath = resolvedRoot.path }
        if let identity { courseLibraryRootIdentity = identity }
        if let bookmark { courseLibraryRootBookmarkData = bookmark }
        reconcileTransientNoteFileErrorsAfterLibraryBind()
    }

    func reconcileTransientNoteFileErrorsAfterLibraryBind() {
        for (itemID, _) in noteOperationErrorsByItemID {
            guard let item = importedItems.first(where: { $0.id == itemID }), item.editsBackingMarkdownFile,
                  notesByItemID[itemID] == nil, let url = resolvedLibraryURL(for: item),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            setNoteFileError(nil, for: itemID)
        }
    }

    func markLibraryUnavailable(_ reason: String) { courseLibraryUnavailableReason = reason }

    func resolveRegisteredCourseFolder(relativePath: String, expectedIdentity: ImportedFileIdentity?, courseID: UUID, inside libraryRoot: URL) -> URL? {
        let expectedURL = PathPolicy.resolvedRelativePath(relativePath, inside: libraryRoot)
        if let expectedURL, let expectedIdentity, let liveID = importedFileIdentityResolver(expectedURL), expectedIdentity.matchesAcrossVolumeDrift(liveID) { return expectedURL }
        if let expectedURL, courseManifestCourseID(at: expectedURL) == courseID { return expectedURL }
        return expectedIdentity.flatMap { findDirectory(with: $0, inside: libraryRoot) }
    }

    func courseManifestCourseID(at root: URL) -> UUID? {
        guard let data = try? FileWorker.readBoundedRegularFile(at: root.appendingPathComponent(".weibei/course.json"), maximumByteCount: 1_048_576),
              let manifest = try? JSONDecoder().decode(CourseProjectManifest.self, from: data) else { return nil }
        return manifest.courseID
    }

    @discardableResult
    func bindLibraryRootFromBookmark() -> Bool {
        guard let bookmark = courseLibraryRootBookmarkData, let expectedID = courseLibraryRootIdentity,
              let resolution = courseRootBookmarkResolver(bookmark), courseSecurityScopeStarter(resolution.url) else { return false }
        let scopedURL = resolution.url
        guard let resolvedRoot = try? PathPolicy.existingDirectory(scopedURL), let liveID = importedFileIdentityResolver(resolvedRoot),
              expectedID.matchesAcrossVolumeDrift(liveID), (try? validateLibraryRoot(resolvedRoot)) != nil else {
            courseSecurityScopeStopper(scopedURL)
            return false
        }
        applyBoundLibraryRoot(resolvedRoot, identity: liveID, bookmark: resolution.isStale ? courseRootBookmarkMaker(resolvedRoot) ?? bookmark : bookmark, securityScope: scopedURL)
        return true
    }

    @discardableResult
    func bindLibraryRootOnThisComputer() -> Bool {
        let candidates = CourseLibraryRootRecovery.candidates(storedPath: courseLibraryRootPath, defaultRoot: CourseLibraryLayout.defaultRootURL(), includePerUserDefault: !WeiBeiSafetyTestMode.isEnabled)
        for candidate in candidates {
            guard let resolvedRoot = try? PathPolicy.existingDirectory(candidate) else { continue }
            let liveID = importedFileIdentityResolver(resolvedRoot)
            let matching = courses.reduce(into: 0) { count, course in
                if let rel = course.sourceRootRelativePath, let folder = PathPolicy.resolvedRelativePath(rel, inside: resolvedRoot), courseManifestCourseID(at: folder) == course.id { count += 1 }
            }
            guard CourseLibraryRootRecovery.shouldAccept(liveIdentity: liveID, expectedIdentity: courseLibraryRootIdentity, matchingRegisteredCourseCount: matching) else { continue }
            do { try validateLibraryRoot(resolvedRoot) } catch {
                recordCourseLibraryUIFailure(error, operation: "restore_library_root", path: resolvedRoot)
                markLibraryUnavailable(ui("原资料库暂时无法连接；课程记录和文件仍在原位置。请重新选择原来的资料库。", "The original library could not be reconnected. Course records and files remain in their original location. Re-select the original library."))
                continue
            }
            applyBoundLibraryRoot(resolvedRoot, identity: liveID ?? courseLibraryRootIdentity, bookmark: courseRootBookmarkMaker(resolvedRoot))
            return true
        }
        return false
    }

    func refreshRuntimeItemURLs() {
        for index in importedItems.indices {
            guard let url = resolvedLibraryURL(for: importedItems[index]) else { continue }
            switch FileWorker.entryPresence(at: url) {
            case .absent, .inaccessible: importedItems[index].urlPath = nil
            case .presentUnmaterialized, .present: importedItems[index].urlPath = url.path
            }
        }
    }

    struct LibraryMigrationResult {
        let destination: URL
        let movedItemCount: Int
    }

    func migrateLibrary(to destination: URL) async throws -> LibraryMigrationResult {
        guard !libraryMigrationInFlight, libraryMigrationProgress == nil else { throw CourseProjectRootError.libraryOperationInProgress }
        guard let libraryRoot = courseLibraryRootURL else { throw CourseProjectRootError.missingLibrary }
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let canonicalDestination: URL
        if fm.fileExists(atPath: destination.path) {
            let existing = try PathPolicy.existingDirectory(destination)
            if existing.standardizedFileURL.path == libraryRoot.standardizedFileURL.path { throw CourseProjectRootError.destinationIsLibrary }
            canonicalDestination = try resolveMigrationDestinationFolder(existing)
        } else {
            canonicalDestination = try PathPolicy.existingDirectory(destination.deletingLastPathComponent()).appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        }
        let (rootPath, destPath) = (libraryRoot.standardizedFileURL.path, canonicalDestination.standardizedFileURL.path)
        if destPath == rootPath { throw CourseProjectRootError.destinationIsLibrary }
        if destPath.hasPrefix(rootPath + "/") { throw CourseProjectRootError.destinationInsideLibrary }
        if rootPath.hasPrefix(destPath + "/") { throw CourseProjectRootError.destinationContainsLibrary }

        try validateLibraryRoot(canonicalDestination)
        libraryMigrationProgress = .preparing
        defer { libraryMigrationProgress = nil }
        while courseReconciliationInFlight {
            await withCheckedContinuation { courseReconciliationWaiters.append($0) }
            try Task.checkCancellation()
        }
        guard await freshActiveNoteEditorSnapshot() else { throw CourseProjectRootError.workspaceSaveFailed }
        await flushPendingNotePersistenceAsync(flushWorkspace: false)
        guard await persistWorkspaceNow(), !noteEditingSession.dirty, noteEditingSession.saveStatus != .failed,
              noteEditingSession.saveStatus != .externallyModified else { throw CourseProjectRootError.workspaceSaveFailed }
        guard courseLibraryRootURL == libraryRoot, let oldID = courseLibraryRootIdentity,
              let actualID = FileWorker.identity(at: libraryRoot), oldID.matchesAcrossVolumeDrift(actualID)
        else { throw CourseProjectRootError.libraryIdentityMismatch }

        guard activeCourseFileMutationCounts.isEmpty, activeItemFileMutationIDs.isEmpty,
              activeCourseRemovalTransactionID == nil, courseFileOperationProgress == nil else {
            throw CourseProjectRootError.libraryOperationInProgress
        }
        libraryMigrationInFlight = true
        let previous = (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason)
        let unavailable = courseRootUnavailableReasons
        let originalScope = activeCourseSecurityScopes["library"]
        do {
            let transfer = try await courseProjectFileWorker.publishLibrary(
                from: libraryRoot, identity: actualID, to: canonicalDestination
            ) { [weak self] phase in self?.libraryMigrationProgress = phase }
            do {
                libraryMigrationProgress = .confirming
                guard let identity = importedFileIdentityResolver(canonicalDestination), identity == transfer.publishedID else {
                    throw CourseProjectRootError.rootIdentityUnavailable
                }
                for course in courses where course.sourceRootRelativePath != nil {
                    guard let rel = course.sourceRootRelativePath, let folder = PathPolicy.resolvedRelativePath(rel, inside: canonicalDestination),
                          !FileWorker.isSymbolicLink(at: folder), importedFileIdentityResolver(folder) != nil,
                          courseManifestCourseID(at: folder) == course.id else {
                        throw CourseProjectRootError.migrationFailed(ui("课程 \(course.title) 的文件核对未通过", "Course file check failed for \(course.title)"))
                    }
                }
                let (bookmark, scopedRoot, _) = try acquireSecurityScopedRoot(canonicalDestination, expectedIdentity: identity)
                applyBoundLibraryRoot(canonicalDestination, identity: identity, bookmark: bookmark, securityScope: scopedRoot)
                rebindCoursesInsideLibrary(canonicalDestination, clearingUnavailableReasons: true)
                guard await persistWorkspaceNow() else { throw CourseProjectRootError.workspaceSaveFailed }
            } catch {
                libraryMigrationProgress = .restoring
                let changedBinding = courseLibraryRootURL != libraryRoot
                let restored = await courseProjectFileWorker.undoPublication(transfer)
                if changedBinding {
                    (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason) = previous
                    if let newScope = activeCourseSecurityScopes["library"] { courseSecurityScopeStopper(newScope) }
                    activeCourseSecurityScopes["library"] = originalScope
                    courseRootUnavailableReasons = unavailable
                    if FileWorker.identity(at: libraryRoot) == actualID {
                        rebindCoursesInsideLibrary(libraryRoot, clearingUnavailableReasons: false)
                    }
                }
                guard restored else {
                    if FileWorker.identity(at: libraryRoot) != actualID { markLibraryUnavailable(ui("请核对迁移前后的资料库位置。", "Check both library locations.")) }
                    throw CourseProjectRootError.migrationRecoveryRequired(libraryRoot, canonicalDestination)
                }
                if changedBinding, !(await persistWorkspaceNow()) {
                    WeiBeiLog.workspace.error("code=library_migration_save_failed rollback_persisted=false")
                }
                throw error
            }
            if transfer.wasCopied {
                libraryMigrationProgress = .cleaning
                if !(await courseProjectFileWorker.retireOriginalLibrary(transfer)) {
                    showImportantOperationError(ui("已启用新资料库。旧库有变动或无法移入废纸篓，请保留并核对 \(libraryRoot.path)。",
                                                   "The new library is active. The original changed or could not be moved to Trash. Keep and review \(libraryRoot.path)."))
                }
            }
            // The final comparison and Trash operation still need access to the original folder.
            if let originalScope { courseSecurityScopeStopper(originalScope) }
            libraryMigrationInFlight = false
            await flushPendingNotePersistenceAsync(flushWorkspace: false)
            WeiBeiLog.workspace.notice("library_migration_completed")
            return LibraryMigrationResult(destination: canonicalDestination, movedItemCount: transfer.itemCount)
        } catch {
            libraryMigrationInFlight = false
            if courseLibraryRootURL == libraryRoot, FileWorker.identity(at: libraryRoot) == actualID {
                await flushPendingNotePersistenceAsync(flushWorkspace: false)
            }
            throw (error as? CourseProjectRootError) ?? .migrationFailed(error.localizedDescription)
        }
    }

    private func rebindCoursesInsideLibrary(_ root: URL, clearingUnavailableReasons: Bool) {
        for index in courses.indices {
            let course = courses[index]
            guard let rel = course.sourceRootRelativePath, let folder = PathPolicy.resolvedRelativePath(rel, inside: root) else { continue }
            // A verified copy has new directory identities. Update before resolving notes and saving portable state.
            if let identity = importedFileIdentityResolver(folder), identity != course.sourceRootIdentity {
                courses[index].sourceRootIdentity = identity
            }
            resolvedCourseRootURLs[course.id] = folder
            if clearingUnavailableReasons { courseRootUnavailableReasons.removeValue(forKey: course.id) }
            _ = resolveCourseOwnedItems(for: course.id)
        }
        refreshRuntimeItemURLs()
        for index in importedItems.indices {
            let item = importedItems[index]
            guard case .common = item.storage, let tracked = item.importedFileIdentity,
                  let url = item.url, !FileWorker.isSymbolicLink(at: url),
                  let live = importedFileIdentityResolver(url), live != tracked else { continue }
            importedItems[index].importedFileIdentity = live
        }
        courseDocumentSearchIndex.synchronize(allItems)
        invalidateAgentContext()
    }

    private func resolveMigrationDestinationFolder(_ selected: URL) throws -> URL {
        if courseManifestCourseID(at: selected) != nil { throw CourseProjectRootError.destinationIsLibrary }
        if try !FileWorker.hasLibraryDestinationContents(selected) { return selected }
        let nested = selected.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: nested.path) else { return nested }
        let nestedDir = try PathPolicy.existingDirectory(nested)
        if courseManifestCourseID(at: nestedDir) != nil { throw CourseProjectRootError.destinationIsLibrary }
        guard try !FileWorker.hasLibraryDestinationContents(nestedDir) else { throw CourseProjectRootError.destinationNotEmpty }
        return nestedDir
    }

    func applyImportedCommonFiles(_ files: [(url: URL, isNote: Bool)], selectsFirstImportedItem: Bool, reclassifiesExistingMarkdown: Bool) -> [StudyItem] {
        var roleChanged = false, didChangeItems = false, importedIDs: [String] = []
        for (url, isNote) in files {
            guard let rel = libraryRelativePath(of: url) else { continue }
            if let idx = importedItems.firstIndex(where: { $0.storage == .common(relativePath: rel) }) {
                importedIDs.append(importedItems[idx].id)
                var next = importedItems[idx]
                if next.isNotebookNote != isNote { roleChanged = true }
                (next.urlPath, next.title, next.subtitle, next.kind, next.isNotebookNote, next.appearsInMaterials) =
                    (url.path, url.deletingPathExtension().lastPathComponent, url.lastPathComponent, StudyItemKind.detect(from: url), isNote, !isNote)
                if next != importedItems[idx] { (importedItems[idx], didChangeItems) = (next, true) }
                continue
            }
            let item = StudyItem(
                id: Self.makeImportedItemID(), title: url.deletingPathExtension().lastPathComponent, subtitle: url.lastPathComponent,
                kind: StudyItemKind.detect(from: url), urlPath: url.path, isSample: false, isNotebookNote: isNote, appearsInMaterials: !isNote, storage: .common(relativePath: rel)
            )
            importedItems.append(item)
            importedIDs.append(item.id)
            didChangeItems = true
        }
        if roleChanged {
            if let selectedItemID, importedItems.first(where: { $0.id == selectedItemID })?.isCourseMaterial == false {
                self.selectedItemID = courseMaterials.first?.id
                readerLocationTitle = selectedMaterialItem.map { displayTitle(for: $0) }
                restoreCurrentStudyLocation()
            }
            if let activeNotebookItemID, importedItems.first(where: { $0.id == activeNotebookItemID })?.isNotebookNote == false {
                self.activeNotebookItemID = courseNotebookItems.first?.id
                noteText = noteText(for: activeNoteItem)
            }
            _ = sanitizeNoteSourceLinks()
            invalidateAgentContext()
        }
        courseDocumentSearchIndex.synchronize(allItems)
        let importedIDSet = Set(importedIDs)
        let selectedItems = importedItems.filter { importedIDSet.contains($0.id) }
        if selectsFirstImportedItem, let first = selectedItems.first(where: \.isCourseMaterial) { selectMeasured(itemID: first.id, opensNotebook: false) }
        else if didChangeItems { save() }
        return selectedItems
    }
}

enum LibraryMigrationProgress: Equatable, Sendable {
    case preparing, copying(Int, Int), checking(Int, Int), moving, confirming, restoring, cleaning
}

extension CourseProjectFileWorker {
    struct LibraryPublication: Sendable {
        let original, publishedFrom, destination: URL
        let originalID, publishedID: ImportedFileIdentity
        let previousDestinationID: ImportedFileIdentity?
        let itemCount: Int
        var wasCopied: Bool { original != publishedFrom }
    }

    nonisolated static func hasLibraryDestinationContents(_ directory: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { name in
            guard name == ".DS_Store" || name == ".localized" else { return true }
            let url = directory.appendingPathComponent(name)
            return Self.isSymbolicLink(at: url) || (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) != true
        }
    }

    typealias ReportLibraryProgress = @MainActor @Sendable (LibraryMigrationProgress) -> Void

    func publishLibrary(from source: URL, identity: ImportedFileIdentity, to destination: URL,
                        progress: ReportLibraryProgress) async throws -> LibraryPublication {
        guard let parent = Self.identity(at: destination.deletingLastPathComponent()) else { throw CourseProjectRootError.rootIdentityUnavailable }
        if parent.volumeID != identity.volumeID {
            return try await copyAndPublishLibrary(from: source, identity: identity, to: destination, progress: progress)
        }
        await progress(.moving)
        let count = try FileManager.default.contentsOfDirectory(atPath: source.path).count
        return try publish(source, identity: identity, original: source, originalID: identity, destination: destination, count: count)
    }

    // Keep the original tree intact until the copy, manifests, bookmark and workspace are all confirmed.
    func copyAndPublishLibrary(from source: URL, identity: ImportedFileIdentity, to destination: URL,
                               progress: ReportLibraryProgress) async throws -> LibraryPublication {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".weibei-migrating-\(UUID())", isDirectory: true)
        guard Self.identity(at: source) == identity else { throw CourseProjectRootError.libraryIdentityMismatch }
        let entries = try fm.contentsOfDirectory(atPath: source.path)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard let stagedID = Self.identity(at: staging) else { throw CourseProjectRootError.rootIdentityUnavailable }
        do {
            await progress(.copying(0, entries.count))
            for (index, name) in entries.enumerated() {
                guard Self.identity(at: staging) == stagedID, Self.identity(at: source) == identity else { throw CourseProjectRootError.libraryIdentityMismatch }
                try fm.copyItem(at: source.appendingPathComponent(name), to: staging.appendingPathComponent(name))
                await progress(.copying(index + 1, entries.count))
            }
            await progress(.checking(0, entries.count))
            for (index, name) in entries.enumerated() {
                guard fm.contentsEqual(atPath: source.appendingPathComponent(name).path, andPath: staging.appendingPathComponent(name).path) else {
                    throw CourseProjectFileWorkerError.verificationFailed
                }
                await progress(.checking(index + 1, entries.count))
            }
            await progress(.moving)
            guard Self.identity(at: source) == identity, Set(try fm.contentsOfDirectory(atPath: source.path)) == Set(entries),
                  Set(try fm.contentsOfDirectory(atPath: staging.path)) == Set(entries) else { throw CourseProjectFileWorkerError.verificationFailed }
            return try publish(staging, identity: stagedID, original: source, originalID: identity, destination: destination, count: entries.count)
        } catch {
            if Self.identity(at: staging) == stagedID { try? fm.removeItem(at: staging) }
            throw error
        }
    }

    private func publish(_ source: URL, identity: ImportedFileIdentity, original: URL, originalID: ImportedFileIdentity,
                         destination: URL, count: Int) throws -> LibraryPublication {
        let previous = Self.identity(at: destination)
        if previous != nil {
            guard !Self.isSymbolicLink(at: destination), try !Self.hasLibraryDestinationContents(destination) else {
                throw CourseProjectRootError.destinationNotEmpty
            }
        }
        guard Self.identity(at: source) == identity, Self.identity(at: destination) == previous else { throw CourseProjectRootError.libraryIdentityMismatch }
        // Swap an existing empty directory so a rollback can restore it, including its Finder metadata.
        let moved = previous != nil ? Self.renameSwap(from: source, to: destination) : Self.renameWithoutReplacement(from: source, to: destination)
        guard moved else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return LibraryPublication(original: original, publishedFrom: source, destination: destination, originalID: originalID,
                                  publishedID: identity, previousDestinationID: previous, itemCount: count)
    }

    func undoPublication(_ move: LibraryPublication) -> Bool {
        guard Self.identity(at: move.destination) == move.publishedID, Self.identity(at: move.publishedFrom) == move.previousDestinationID else { return false }
        let restored = move.previousDestinationID == nil
            ? Self.renameWithoutReplacement(from: move.destination, to: move.publishedFrom)
            : Self.renameSwap(from: move.destination, to: move.publishedFrom)
        guard restored, Self.identity(at: move.publishedFrom) == move.publishedID else { return false }
        if move.wasCopied {
            // A published folder may contain new user files. Keep it recoverable even on rollback.
            return moveToLibraryTrash(move.publishedFrom)
        }
        return true
    }

    func retireOriginalLibrary(_ move: LibraryPublication) -> Bool {
        guard move.wasCopied, Self.identity(at: move.destination) == move.publishedID,
              FileManager.default.contentsEqual(atPath: move.original.path, andPath: move.destination.path),
              Self.identity(at: move.original) == move.originalID else { return false }
        if let id = move.previousDestinationID, Self.identity(at: move.publishedFrom) == id {
            _ = rmdir(move.publishedFrom.path)
        }
        return moveToLibraryTrash(move.original)
    }

    private func moveToLibraryTrash(_ url: URL) -> Bool {
        let isolated = url.deletingLastPathComponent().appendingPathComponent(".weibei-test-trash-\(UUID())")
        return (try? moveReplacedFileToTrash(at: url, selfCheckDestination: isolated)) != nil
    }
}
