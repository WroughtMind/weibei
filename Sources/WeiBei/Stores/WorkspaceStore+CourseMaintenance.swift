import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    private typealias PathPolicy = CourseProjectPathPolicy
    private typealias FileWorker = CourseProjectFileWorker
    private static let commonDirectorySpecs: [(name: String, isNote: Bool)] = [
        (CourseOwnedFileRole.material.commonDirectoryName, false), (CourseOwnedFileRole.note.commonDirectoryName, true), ("共享文稿", false),
    ]

    @discardableResult
    func resolveCourseOwnedItems(for courseID: UUID) -> Bool {
        var changed = false
        let itemIDs = importedItems.compactMap { item -> String? in
            if case .courseOwned(let ownerID, _) = item.storage, ownerID == courseID { return item.id }
            return nil
        }
        for itemID in itemIDs {
            if let index = importedItems.firstIndex(where: { $0.id == itemID }), resolveCourseOwnedFile(at: index, ownerCourseID: courseID).changed { changed = true }
        }
        return changed
    }

    @discardableResult
    func reconcileCourseFilesNow(courseID requestedCourseID: UUID? = nil, persistsChanges: Bool = true) async -> Bool {
        guard !courseReconciliationInFlight, !libraryMigrationInFlight, libraryMigrationProgress == nil else { return false }
        courseReconciliationInFlight = true
        defer {
            courseReconciliationInFlight = false
            let waiters = courseReconciliationWaiters
            courseReconciliationWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        var succeeded = true
        func commitReconciledChanges() async {
            if persistsChanges, !(await persistWorkspaceNow()) { succeeded = false }
            courseDocumentSearchIndex.synchronize(allItems)
            invalidateAgentContext()
        }
        if let libraryRoot = courseLibraryRootURL {
            try? await ensureCommonContentDirectories(at: libraryRoot)
            discoverTopLevelCourseFolders()
        }
        if await reconcileSharedFilesNow() { await commitReconciledChanges() }
        for courseID in requestedCourseID.map({ [$0] }) ?? courses.map(\.id) {
            guard activeCourseRemovalTokens[courseID] == nil, courses.contains(where: { $0.id == courseID }), let root = courseRootURL(for: courseID) else {
                succeeded = false
                continue
            }
            do {
                let snapshot = try await courseProjectFileWorker.scanCourse(at: root)
                guard activeCourseRemovalTokens[courseID] == nil, courses.contains(where: { $0.id == courseID }), courseRootURL(for: courseID) == root else {
                    succeeded = false
                    continue
                }
                var changed = await applyCourseFileObservations(snapshot, courseID: courseID, root: root)
                if let libraryRoot = courseLibraryRootURL {
                    for spec in Self.commonDirectorySpecs {
                        let sharedDir = libraryRoot.appendingPathComponent(spec.name, isDirectory: true)
                        guard FileManager.default.fileExists(atPath: sharedDir.path) else { continue }
                        let sharedObs = try await courseProjectFileWorker.scanSharedLinks(at: root, sharedDirectory: sharedDir)
                        if applySharedLinkObservations(sharedObs, courseID: courseID, libraryRoot: libraryRoot, courseRoot: root) { changed = true }
                    }
                }
                if changed { await commitReconciledChanges() }
            } catch {
                succeeded = false
                recordCourseLibraryUIFailure(error, operation: "reconcile_course_folder", path: root)
                courseRootUnavailableReasons[courseID] = ui("课程文件夹暂时无法对账；磁盘内容没有被覆盖。请确认文件夹可访问后重试。", "The course folder could not be reconciled. Disk content was not overwritten. Make sure the folder is accessible, then try again.")
                if let expectedID = course(withID: courseID)?.sourceRootIdentity, importedFileIdentityResolver(root) != expectedID { cancelAgentRequestIfRunning(in: courseID) }
            }
        }
        refreshCourseFileWatchers()
        return succeeded
    }

    func reconcileCourseFilesForSelfCheck(courseID: UUID? = nil) throws {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        try waitForCourseFileOperation { _ = await self.reconcileCourseFilesNow(courseID: courseID) }
    }

    func courseReconciliationLookupCountForSelfCheck() -> Int {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return lastCourseReconciliationLookupCount
    }

    func ensureCommonContentDirectories(at libraryRoot: URL) async throws {
        for role in [CourseOwnedFileRole.material, .note] {
            _ = try await courseProjectFileWorker.ensureRealDirectory(libraryRoot.appendingPathComponent(role.commonDirectoryName, isDirectory: true), inside: libraryRoot)
        }
    }

    private func reconcileSharedFilesNow() async -> Bool {
        guard let libraryRoot = courseLibraryRootURL else { return false }
        var changed = false
        for spec in Self.commonDirectorySpecs { if await reconcileSharedFilesNow(libraryRoot: libraryRoot, directoryName: spec.name, isNote: spec.isNote) { changed = true } }
        return changed
    }

    private func resolvedObservedDigestAndRevision(for previous: StudyItem, url: URL, identityChanged: Bool, byteCount: UInt64, mtime: Int64) async throws -> (digest: String?, revision: UInt64) {
        let metadataChanged = previous.fileByteCount != nil && previous.fileModificationTimeNanoseconds != nil && (previous.fileByteCount != byteCount || previous.fileModificationTimeNanoseconds != mtime)
        guard identityChanged || metadataChanged else { return (previous.contentDigest, previous.contentRevision) }
        let snap = try await courseProjectFileWorker.snapshot(at: url)
        return (snap.sha256, previous.contentDigest == snap.sha256 ? previous.contentRevision : (previous.contentRevision &+ 1))
    }

    private func updatedObservedItem(from previous: StudyItem, url: URL, identity: ImportedFileIdentity, isNote: Bool, storage: StudyItemStorage? = nil, revision: UInt64, digest: String?, byteCount: UInt64, mtime: Int64) -> StudyItem {
        var next = previous
        (next.title, next.subtitle, next.kind, next.urlPath, next.importedFileIdentity) = (url.deletingPathExtension().lastPathComponent, url.lastPathComponent, StudyItemKind.detect(from: url), url.path, identity)
        if let storage { next.storage = storage }
        (next.appearsInMaterials, next.contentRevision, next.contentDigest, next.fileByteCount, next.fileModificationTimeNanoseconds) = (next.appearsInMaterials ?? !isNote, revision, digest, byteCount, mtime)
        return next
    }

    private func makeObservedItem(url: URL, identity: ImportedFileIdentity, isNote: Bool, storage: StudyItemStorage, byteCount: UInt64, mtime: Int64) -> StudyItem {
        StudyItem(id: Self.makeImportedItemID(), title: url.deletingPathExtension().lastPathComponent, subtitle: url.lastPathComponent, kind: StudyItemKind.detect(from: url), urlPath: url.path, importedFileIdentity: identity, isSample: false, isNotebookNote: isNote, appearsInMaterials: !isNote, storage: storage, contentRevision: 1, contentDigest: nil, fileByteCount: byteCount, fileModificationTimeNanoseconds: mtime)
    }

    func sharedLinkRepairs(_ entries: [CourseItemMembership], from oldURL: URL, to newURL: URL) -> [CourseProjectFileWorker.SharedLinkRepair] {
        entries.compactMap { entry in
            guard let relative = entry.courseRelativePath, let identity = entry.entryIdentity else { return nil }
            guard let root = courseRootURL(for: entry.courseID), let link = Self.backgroundRawRelativeURL(relative, inside: root) else {
                reportSharedLinkFailure(entry.courseID)
                return nil
            }
            do { try courseProjectMutationHook(.beforeSharedLinkRepair) }
            catch {
                recordCourseLibraryUIFailure(error, operation: "repair_renamed_shared_link", path: link)
                reportSharedLinkFailure(entry.courseID)
                return nil
            }
            return .init(entry: entry, link: link, root: root, oldURL: oldURL, newURL: newURL, expectedIdentity: identity)
        }
    }

    private func reportSharedLinkFailure(_ courseID: UUID) {
        courseRootUnavailableReasons[courseID] = ui("共享原件已改名并保留，但这门课程的入口暂时无法修复。请确认课程文件夹可访问后重试。", "The shared original was renamed and preserved, but this course entry could not be repaired. Make sure the course folder is accessible, then try again.")
    }

    func acceptSharedLinkRepair(_ repair: CourseProjectFileWorker.SharedLinkRepair, result: Result<ImportedFileIdentity, Error>) {
        guard let index = courseItemMemberships.firstIndex(of: repair.entry) else { return }
        switch result {
        case .success(let identity):
            // A second rename can happen before the next course scan.
            courseItemMemberships[index].entryIdentity = identity
        case .failure(let error):
            recordCourseLibraryUIFailure(error, operation: "repair_renamed_shared_link", path: repair.link)
            reportSharedLinkFailure(repair.entry.courseID)
        }
    }

    func repairSharedLinks(_ repairs: [CourseProjectFileWorker.SharedLinkRepair]) async {
        for repair in repairs {
            acceptSharedLinkRepair(repair, result: await courseProjectFileWorker.repairSharedLink(repair))
        }
    }

    private func reconcileSharedFilesNow(libraryRoot: URL, directoryName: String, isNote: Bool) async -> Bool {
        let sharedDir = libraryRoot.appendingPathComponent(directoryName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: sharedDir.path),
              let snapshot = try? await courseProjectFileWorker.scanSharedOriginals(at: sharedDir, isNote: isNote) else { return false }
        var changed = false, itemIndexByID: [String: Int] = [:], sharedMembershipsByItemID: [String: [CourseItemMembership]] = [:]
        for idx in importedItems.indices {
            if case .common(let rel) = importedItems[idx].storage, rel.hasPrefix("\(directoryName)/") { itemIndexByID[importedItems[idx].id] = idx }
        }
        let itemIDs = itemIndexByID.keys.sorted()
        for m in courseItemMemberships where itemIndexByID[m.itemID] != nil { sharedMembershipsByItemID[m.itemID, default: []].append(m) }
        var consumed = Set<Int>(), obsIndexByItemID: [String: Int] = [:], goneSharedIDs: [String] = []
        for itemID in itemIDs {
            guard let idx = itemIndexByID[itemID], case .common(let rel) = importedItems[idx].storage, rel.hasPrefix("\(directoryName)/") else { continue }
            let fileName = String(rel.dropFirst(directoryName.count + 1))
            if !fileName.contains("/"), let obsIdx = snapshot.indexByRelativePath[fileName], consumed.insert(obsIdx).inserted { obsIndexByItemID[itemID] = obsIdx }
        }
        for itemID in itemIDs where obsIndexByItemID[itemID] == nil {
            if let idx = itemIndexByID[itemID], let identity = importedItems[idx].importedFileIdentity,
               let obsIdx = snapshot.indexesByIdentity[identity]?.first(where: { consumed.insert($0).inserted }) { obsIndexByItemID[itemID] = obsIdx }
        }
        for itemID in itemIDs {
            guard let itemIndex = itemIndexByID[itemID] else { continue }
            guard let obsIdx = obsIndexByItemID[itemID] else {
                goneSharedIDs.append(itemID)
                continue
            }
            let obs = snapshot.observations[obsIdx], previous = importedItems[itemIndex]
            if let oldURL = previous.url, !PathPolicy.isSame(oldURL, obs.url), previous.importedFileIdentity == obs.identity {
                let entries = sharedMembershipsByItemID[itemID] ?? []
                await repairSharedLinks(sharedLinkRepairs(entries, from: oldURL, to: obs.url))
            }
            do {
                let (digest, revision) = try await resolvedObservedDigestAndRevision(for: previous, url: obs.url, identityChanged: previous.importedFileIdentity != obs.identity, byteCount: obs.byteCount, mtime: obs.modificationTimeNanoseconds)
                let next = updatedObservedItem(from: previous, url: obs.url, identity: obs.identity, isNote: isNote, storage: .common(relativePath: "\(directoryName)/\(obs.relativePath)"), revision: revision, digest: digest, byteCount: obs.byteCount, mtime: obs.modificationTimeNanoseconds)
                if next != previous { (importedItems[itemIndex], changed) = (next, true) }
            } catch { if keepUnavailableImportedItem(at: itemIndex).changed { changed = true } }
        }
        if forgetGoneImportedItems(ids: goneSharedIDs) { changed = true }
        for (idx, obs) in snapshot.observations.enumerated() where !consumed.contains(idx) {
            importedItems.append(makeObservedItem(url: obs.url, identity: obs.identity, isNote: isNote, storage: .common(relativePath: "\(directoryName)/\(obs.relativePath)"), byteCount: obs.byteCount, mtime: obs.modificationTimeNanoseconds))
            changed = true
        }
        return changed
    }

    private func applySharedLinkObservations(_ observations: [CourseSharedLinkObservation], courseID: UUID, libraryRoot: URL, courseRoot: URL) -> Bool {
        var itemIDByIdentity: [ImportedFileIdentity: String] = [:], itemIDByPath: [String: String] = [:], sharedItemIDs = Set<String>()
        for item in importedItems {
            guard case .common(let rel) = item.storage, let expectedURL = PathPolicy.resolvedRelativePath(rel, inside: libraryRoot) else { continue }
            sharedItemIDs.insert(item.id)
            itemIDByPath[expectedURL.standardizedFileURL.path] = item.id
            if let identity = item.importedFileIdentity { itemIDByIdentity[identity] = item.id }
        }
        let obsItemIDs = observations.map { itemIDByPath[$0.sharedURL.standardizedFileURL.path] ?? itemIDByIdentity[$0.sharedIdentity] }
        var obsByItemID: [String: [Int]] = [:], obsByLinkID: [ImportedFileIdentity: Int] = [:], obsByRelPath: [String: Int] = [:]
        for idx in observations.indices {
            guard let itemID = obsItemIDs[idx] else { continue }
            obsByItemID[itemID, default: []].append(idx)
            (obsByLinkID[observations[idx].linkIdentity], obsByRelPath[observations[idx].relativePath]) = (idx, idx)
        }
        var nextOffset: [String: Int] = [:], consumed = Set<Int>(), changed = false, removalIndexes = Set<Int>()
        func claim(_ index: Int?, expectedItemID: String) -> Int? {
            guard let index, obsItemIDs[index] == expectedItemID, consumed.insert(index).inserted else { return nil }
            return index
        }
        func firstUnconsumed(for itemID: String) -> Int? {
            guard let indexes = obsByItemID[itemID] else { return nil }
            var offset = nextOffset[itemID] ?? 0
            while offset < indexes.count {
                let idx = indexes[offset]
                offset += 1
                if consumed.insert(idx).inserted {
                    nextOffset[itemID] = offset
                    return idx
                }
            }
            nextOffset[itemID] = offset
            return nil
        }
        for mIdx in courseItemMemberships.indices {
            let m = courseItemMemberships[mIdx]
            guard m.courseID == courseID, sharedItemIDs.contains(m.itemID), m.courseRelativePath != nil || m.entryIdentity != nil else { continue }
            let matchIdx = claim(m.entryIdentity.flatMap { obsByLinkID[$0] }, expectedItemID: m.itemID) ?? claim(m.courseRelativePath.flatMap { obsByRelPath[$0] }, expectedItemID: m.itemID) ?? firstUnconsumed(for: m.itemID)
            guard let matchIdx else {
                if let rel = m.courseRelativePath, let rawURL = Self.backgroundRawRelativeURL(rel, inside: courseRoot), FileWorker.entryPresence(at: rawURL) != .absent {
                    courseRootUnavailableReasons[courseID] = ui("共享入口暂时无法读取；已保留课程成员关系，待入口恢复后继续对账。", "A shared entry is temporarily unreadable. Its course membership was preserved until the entry recovers.")
                    continue
                }
                removalIndexes.insert(mIdx)
                changed = true
                continue
            }
            let obs = observations[matchIdx]
            if courseItemMemberships[mIdx].courseRelativePath != obs.relativePath || courseItemMemberships[mIdx].entryIdentity != obs.linkIdentity || courseItemMemberships[mIdx].documentIdentifier != nil {
                (courseItemMemberships[mIdx].courseRelativePath, courseItemMemberships[mIdx].entryIdentity, courseItemMemberships[mIdx].documentIdentifier, changed) = (obs.relativePath, obs.linkIdentity, nil, true)
            }
        }
        if !removalIndexes.isEmpty { courseItemMemberships = courseItemMemberships.enumerated().compactMap { removalIndexes.contains($0.offset) ? nil : $0.element } }
        var existingIDs = Set(courseItemMemberships.compactMap { $0.courseID == courseID ? $0.itemID : nil })
        for idx in observations.indices where !consumed.contains(idx) {
            guard let itemID = obsItemIDs[idx], existingIDs.insert(itemID).inserted else { continue }
            let obs = observations[idx]
            courseItemMemberships.append(CourseItemMembership(courseID: courseID, itemID: itemID, courseRelativePath: obs.relativePath, entryIdentity: obs.linkIdentity))
            changed = true
        }
        return changed
    }

    private func applyCourseFileObservations(_ snapshot: CourseFileScanSnapshot, courseID: UUID, root: URL) async -> Bool {
        let observations = snapshot.observations
        var changed = false, lookupCount = 0, itemIndexByID: [String: Int] = [:], mIndexesByItemID: [String: [Int]] = [:]
        for idx in importedItems.indices {
            if case .courseOwned(let ownerID, _) = importedItems[idx].storage, ownerID == courseID { itemIndexByID[importedItems[idx].id] = idx }
        }
        for idx in courseItemMemberships.indices where courseItemMemberships[idx].courseID == courseID { mIndexesByItemID[courseItemMemberships[idx].itemID, default: []].append(idx) }
        let ownedItemIDs = itemIndexByID.keys.sorted()
        var matchedByItemID: [String: Int] = [:], consumed = Set<Int>(), goneIDs: [String] = []
        for itemID in ownedItemIDs {
            lookupCount += 1
            guard let mIndexes = mIndexesByItemID[itemID], mIndexes.count == 1, let rel = courseItemMemberships[mIndexes[0]].courseRelativePath,
                  let obsIdx = snapshot.indexByRelativePath[rel], consumed.insert(obsIdx).inserted else { continue }
            matchedByItemID[itemID] = obsIdx
        }
        func firstUnconsumed(_ indexes: [Int]?) -> Int? {
            guard let indexes else { return nil }
            for idx in indexes {
                lookupCount += 1
                if consumed.insert(idx).inserted { return idx }
            }
            return nil
        }
        for itemID in ownedItemIDs where matchedByItemID[itemID] == nil {
            lookupCount += 1
            guard let itemIndex = itemIndexByID[itemID], let mIndexes = mIndexesByItemID[itemID], mIndexes.count == 1 else { continue }
            let (item, m) = (importedItems[itemIndex], courseItemMemberships[mIndexes[0]])
            if let match = item.importedFileIdentity.flatMap({ firstUnconsumed(snapshot.indexesByIdentity[$0]) })
                ?? m.entryIdentity.flatMap({ firstUnconsumed(snapshot.indexesByIdentity[$0]) })
                ?? m.documentIdentifier.flatMap({ firstUnconsumed(snapshot.indexesByDocumentIdentifier[$0]) }) { matchedByItemID[itemID] = match }
        }
        for itemID in ownedItemIDs {
            lookupCount += 1
            guard let itemIndex = itemIndexByID[itemID], let mIndexes = mIndexesByItemID[itemID], mIndexes.count == 1 else { continue }
            let mIdx = mIndexes[0], (item, m) = (importedItems[itemIndex], courseItemMemberships[mIdx])
            guard let obsIdx = matchedByItemID[itemID] else {
                if let rel = m.courseRelativePath, snapshot.preservesExistingRecord(at: rel) { continue }
                goneIDs.append(itemID)
                continue
            }
            let obs = observations[obsIdx], (nextDigest, nextRevision): (String?, UInt64)
            do {
                (nextDigest, nextRevision) = try await resolvedObservedDigestAndRevision(for: item, url: obs.url, identityChanged: item.importedFileIdentity != obs.identity || m.entryIdentity != obs.identity, byteCount: obs.byteCount, mtime: obs.modificationTimeNanoseconds)
            } catch {
                if keepUnavailableImportedItem(at: itemIndex).changed { changed = true }
                continue
            }
            if nextDigest != item.contentDigest { backUpUnsavedNoteContentBeforeAdopting(itemID: itemID) }
            fileMissingSinceByItemID.removeValue(forKey: itemID)
            let next = updatedObservedItem(from: importedItems[itemIndex], url: obs.url, identity: obs.identity, isNote: obs.isNote, revision: nextRevision, digest: nextDigest, byteCount: obs.byteCount, mtime: obs.modificationTimeNanoseconds)
            if importedItems[itemIndex] != next { (importedItems[itemIndex], changed) = (next, true) }
            if obs.isNote, let nextDigest { noteBackingContentDigestsByItemID[itemID] = nextDigest }
            if courseItemMemberships[mIdx].courseRelativePath != obs.relativePath || courseItemMemberships[mIdx].entryIdentity != obs.identity || courseItemMemberships[mIdx].documentIdentifier != obs.documentIdentifier {
                (courseItemMemberships[mIdx].courseRelativePath, courseItemMemberships[mIdx].entryIdentity, courseItemMemberships[mIdx].documentIdentifier, changed) = (obs.relativePath, obs.identity, obs.documentIdentifier, true)
            }
        }
        if forgetGoneImportedItems(ids: goneIDs) { changed = true }
        for (idx, obs) in observations.enumerated() where !consumed.contains(idx) {
            lookupCount += 1
            let item = makeObservedItem(url: obs.url, identity: obs.identity, isNote: obs.isNote, storage: .courseOwned(ownerCourseID: courseID, relativePath: obs.relativePath), byteCount: obs.byteCount, mtime: obs.modificationTimeNanoseconds)
            importedItems.append(item)
            courseItemMemberships.append(CourseItemMembership(courseID: courseID, itemID: item.id, courseRelativePath: obs.relativePath, entryIdentity: obs.identity, documentIdentifier: obs.documentIdentifier))
            changed = true
        }
        lastCourseReconciliationLookupCount = lookupCount
        if changed { courseRootUnavailableReasons.removeValue(forKey: courseID) }
        return changed
    }

    // MARK: - Maintenance Loop & File Watching

    func startCourseFileMaintenance() {
        stopCourseFileMaintenance()
        let storeID = ObjectIdentifier(self), session = CourseFileWatchSession { [weak self] in Task { @MainActor in await self?.handleCourseFileWatchEvent() } }
        CourseFileWatchRegistry.attach(storeID, session: session)
        refreshCourseFileWatchers()
        courseReconciliationTask = Task.detached(priority: .utility) { [weak self] in
            defer { CourseFileWatchRegistry.removeIfCurrent(storeID, session: session) }
            guard !Task.isCancelled else { return }
            await self?.reconcileCourseFilesNow()
            guard !Task.isCancelled else { return }
            await self?.retryRestoredPendingNoteWrites()
            await self?.refreshCourseFileWatchers()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.reconcileCourseFilesNow()
                await self?.refreshCourseFileWatchers()
            }
        }
    }

    func pauseCourseFileWatchingForMutation() { CourseFileWatchRegistry.session(for: ObjectIdentifier(self))?.pause() }
    func resumeCourseFileWatchingForMutation() { CourseFileWatchRegistry.session(for: ObjectIdentifier(self))?.resume(watching: directoriesToWatch()) }
    func stopCourseFileMaintenance() {
        courseReconciliationTask?.cancel()
        courseReconciliationTask = nil
        CourseFileWatchRegistry.remove(ObjectIdentifier(self))
    }
    func courseFileWatchDirectoryCountForSelfCheck() -> Int {
        precondition(WeiBeiSafetyTestMode.isEnabled)
        return CourseFileWatchRegistry.session(for: ObjectIdentifier(self))?.watchedDirectoryCount ?? 0
    }

    private func handleCourseFileWatchEvent() async {
        guard let session = CourseFileWatchRegistry.session(for: ObjectIdentifier(self)), !session.isPaused,
              activeCourseFileMutationCounts.isEmpty, activeItemFileMutationIDs.isEmpty else { return }
        if courseReconciliationInFlight {
            session.poke()
            return
        }
        _ = await reconcileCourseFilesNow()
    }

    private func refreshCourseFileWatchers() {
        guard let session = CourseFileWatchRegistry.session(for: ObjectIdentifier(self)), !session.isPaused else { return }
        session.replaceDirectories(directoriesToWatch())
    }

    private func directoriesToWatch() -> [URL] {
        let libraryRoot = courseLibraryRootURL?.standardizedFileURL
        var roots = libraryRoot.map { [$0] } ?? [], directories: [URL] = [], seen = Set<String>()
        for course in courses {
            guard let root = courseRootURL(for: course.id)?.standardizedFileURL else { continue }
            if let libraryRoot, !root.lastPathComponent.hasPrefix("."), PathPolicy.contains(libraryRoot, root, includingRoot: true) { continue }
            roots.append(root)
        }
        for root in roots { for dir in Self.enumerableWatchDirectories(from: root) where seen.insert(dir.path).inserted { directories.append(dir) } }
        return directories
    }

    private static func enumerableWatchDirectories(from root: URL) -> [URL] {
        let rootURL = root.standardizedFileURL, keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        var result = [rootURL]
        guard let enumerator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in false }) else { return result }
        for case let url as URL in enumerator {
            let v = try? url.resourceValues(forKeys: keys)
            if v?.isDirectory == true, v?.isSymbolicLink != true { result.append(url.standardizedFileURL) }
        }
        return result
    }
}
