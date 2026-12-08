import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    private typealias PathPolicy = CourseProjectPathPolicy
    private typealias FileWorker = CourseProjectFileWorker

    var needsInitialLibrarySetup: Bool {
        courseLibraryRootPath == nil && courseLibraryRootIdentity == nil && courseLibraryRootBookmarkData == nil && courseLibraryRootURL == nil
    }

    var libraryLocationBusy: Bool { libraryLocationPickerPresented || libraryPlacementInFlight || libraryMigrationInFlight }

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
        guard !libraryPlacementInFlight, !libraryMigrationInFlight else { throw CourseProjectRootError.libraryOperationInProgress }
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

    func librarySetupFailureMessage(_ error: Error) -> String {
        let reason = (error as? CourseProjectRootError)?.userFacingDescription(language: interfaceLanguage) ?? error.localizedDescription
        return ui("资料库尚未建立。原因：\(reason) 可以重试，或选择其他位置。", "The library has not been created. Reason: \(reason) Retry or choose another location.")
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
        guard let libraryRoot = courseLibraryRootURL else { throw CourseProjectRootError.missingLibrary }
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

        await flushPendingNotePersistenceAsync(flushWorkspace: false)
        guard await persistWorkspaceNow() else { throw CourseProjectRootError.workspaceSaveFailed }
        libraryMigrationInFlight = true
        defer { libraryMigrationInFlight = false }

        let sameVolume = Self.volumeDeviceID(of: libraryRoot) == Self.volumeDeviceID(of: canonicalDestination.deletingLastPathComponent())
        var movedBack: [URL] = []
        do {
            if sameVolume {
                if fm.fileExists(atPath: canonicalDestination.path) { try fm.removeItem(at: canonicalDestination) }
                try fm.moveItem(at: libraryRoot, to: canonicalDestination)
            } else {
                let staging = canonicalDestination.deletingLastPathComponent().appendingPathComponent(canonicalDestination.lastPathComponent + "-weibei-migrating", isDirectory: true)
                try? fm.removeItem(at: staging)
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                for entry in try fm.contentsOfDirectory(at: libraryRoot, includingPropertiesForKeys: nil) {
                    let target = staging.appendingPathComponent(entry.lastPathComponent)
                    try fm.moveItem(at: entry, to: target)
                    movedBack.append(target)
                }
                if fm.fileExists(atPath: canonicalDestination.path) { try fm.removeItem(at: canonicalDestination) }
                try fm.moveItem(at: staging, to: canonicalDestination)
            }
        } catch {
            for staged in movedBack.reversed() { try? fm.moveItem(at: staged, to: libraryRoot.appendingPathComponent(staged.lastPathComponent)) }
            throw CourseProjectRootError.migrationFailed(error.localizedDescription)
        }

        let prev = (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason)
        guard let identity = importedFileIdentityResolver(canonicalDestination), let bookmark = courseRootBookmarkMaker(canonicalDestination) else {
            applyBoundLibraryRoot(libraryRoot, identity: prev.1, bookmark: prev.2)
            throw CourseProjectRootError.rootIdentityUnavailable
        }
        applyBoundLibraryRoot(canonicalDestination, identity: identity, bookmark: bookmark)
        rebindCoursesInsideLibrary(canonicalDestination, clearingUnavailableReasons: true)
        for course in courses {
            guard let rel = course.sourceRootRelativePath, let folder = PathPolicy.resolvedRelativePath(rel, inside: canonicalDestination),
                  courseManifestCourseID(at: folder) == course.id else {
                throw CourseProjectRootError.migrationFailed(ui("课程 \(course.title) 的文件核对未通过", "Course file check failed for \(course.title)"))
            }
        }
        libraryMigrationInFlight = false
        await flushPendingNotePersistenceAsync(flushWorkspace: false)
        guard await persistWorkspaceNow() else {
            if sameVolume {
                try fm.moveItem(at: canonicalDestination, to: libraryRoot)
            } else {
                for entry in try fm.contentsOfDirectory(at: canonicalDestination, includingPropertiesForKeys: nil) { try fm.moveItem(at: entry, to: libraryRoot.appendingPathComponent(entry.lastPathComponent)) }
                try fm.removeItem(at: canonicalDestination)
            }
            (courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData, courseLibraryRootURL, courseLibraryUnavailableReason) = prev
            rebindCoursesInsideLibrary(libraryRoot, clearingUnavailableReasons: false)
            let rollbackPersisted = await persistWorkspaceNow()
            WeiBeiLog.workspace.error("code=library_migration_save_failed rollback_persisted=\(rollbackPersisted, privacy: .public)")
            throw CourseProjectRootError.workspaceSaveFailed
        }
        WeiBeiLog.workspace.notice("library_migration_completed")
        return LibraryMigrationResult(destination: canonicalDestination, movedItemCount: (try? fm.contentsOfDirectory(at: canonicalDestination, includingPropertiesForKeys: nil))?.count ?? 0)
    }

    private func rebindCoursesInsideLibrary(_ root: URL, clearingUnavailableReasons: Bool) {
        for course in courses {
            guard let rel = course.sourceRootRelativePath, let folder = PathPolicy.resolvedRelativePath(rel, inside: root) else { continue }
            resolvedCourseRootURLs[course.id] = folder
            if clearingUnavailableReasons { courseRootUnavailableReasons.removeValue(forKey: course.id) }
            _ = resolveCourseOwnedItems(for: course.id)
        }
        refreshRuntimeItemURLs()
        courseDocumentSearchIndex.synchronize(allItems)
        invalidateAgentContext()
    }

    private func resolveMigrationDestinationFolder(_ selected: URL) throws -> URL {
        if courseManifestCourseID(at: selected) != nil { throw CourseProjectRootError.destinationIsLibrary }
        if try !Self.hasVisibleEntries(selected) { return selected }
        let nested = selected.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: nested.path) else { return nested }
        let nestedDir = try PathPolicy.existingDirectory(nested)
        if courseManifestCourseID(at: nestedDir) != nil { throw CourseProjectRootError.destinationIsLibrary }
        guard try !Self.hasVisibleEntries(nestedDir) else { throw CourseProjectRootError.destinationNotEmpty }
        return nestedDir
    }

    private static func hasVisibleEntries(_ directory: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { !$0.hasPrefix(".") }
    }

    private static func volumeDeviceID(of url: URL) -> dev_t? {
        var st = stat()
        return stat(url.path, &st) == 0 ? st.st_dev : nil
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
