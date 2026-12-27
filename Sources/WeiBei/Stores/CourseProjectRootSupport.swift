import Foundation
import CryptoKit
import Darwin
import WeiBeiCore

extension CourseOwnedFileRole {
    init(item: StudyItem) {
        switch item.storage {
        case .courseOwned(_, let path), .common(let path):
            let dir = path.split(separator: "/").first.map(String.init)
            self = dir == CourseLibraryLayout.courseMaterialsDirectoryName
                || dir == CourseLibraryLayout.commonMaterialsDirectoryName || dir == "共享文稿" ? .material : .note
        case .bundledSample: self = .material
        }
    }

    init(portableItem: CoursePortableItem) {
        self = portableItem.courseRelativePath.split(separator: "/").first
            == Substring(CourseLibraryLayout.courseMaterialsDirectoryName) ? .material : .note
    }
}

struct CourseProjectResolvedBookmark {
    var url: URL
    var isStale: Bool
}

struct CourseFileSnapshot: Codable, Equatable, Sendable {
    var byteCount: UInt64
    var sha256: String
}

struct CourseFileMetadata: Equatable, Sendable {
    var url: URL
    var relativePath: String
    var identity: ImportedFileIdentity
    var documentIdentifier: UInt64?
    var byteCount: UInt64
    var modificationTimeNanoseconds: Int64
    var isNote: Bool
}

struct CourseFileScanSnapshot: Sendable {
    var observations: [CourseFileMetadata]
    var indexByRelativePath: [String: Int]
    var indexesByIdentity: [ImportedFileIdentity: [Int]]
    var indexesByDocumentIdentifier: [UInt64: [Int]]
    var ignoredDirectoryRelativePaths: Set<String> = []

    func preservesExistingRecord(at relativePath: String) -> Bool {
        let candidate = relativePath.lowercased()
        return ignoredDirectoryRelativePaths.contains {
            let ignored = $0.lowercased()
            return candidate == ignored || candidate.hasPrefix("\(ignored)/")
        }
    }
}

struct CourseSharedLinkObservation: Equatable, Sendable {
    var url: URL
    var relativePath: String
    var linkIdentity: ImportedFileIdentity
    var sharedURL: URL
    var sharedIdentity: ImportedFileIdentity
}

struct CourseFileSourceInfo: Equatable, Sendable {
    var url: URL
    var identity: ImportedFileIdentity
    var byteCount: UInt64
    var modificationTimeNanoseconds: Int64
}

enum CourseFileEntryPresence: Equatable, Sendable {
    case present(ImportedFileIdentity)
    /// iCloud 占位符在而实体未下载（计划 §5 阶段3）：永不判 absent。
    case presentUnmaterialized(ImportedFileIdentity)
    case absent, inaccessible
}

struct CourseMarkdownReadResult: Sendable {
    var markdown: String
    var snapshot: CourseFileSnapshot
    var metadata: CourseFileSourceInfo
    var documentIdentifier: UInt64?
    var ranOnMainThread: Bool
}

struct CoursePortableExportSharedMaterial: Sendable {
    var itemID: String
    var courseRelativePath: String
    var sharedRelativePath: String
    var linkIdentity: ImportedFileIdentity
    var sourceURL: URL
    var sourceIdentity: ImportedFileIdentity
    var sourceSnapshot: CourseFileSnapshot
}

struct CoursePortableExportRequest: Sendable {
    var courseID: UUID
    var sourceRoot: URL
    var sourceRootIdentity: ImportedFileIdentity
    var sharedDirectory: URL?
    var targetRoot: URL
    var portableStateData: Data
    var requiredRegularRelativePaths: Set<String>
    var sharedMaterials: [CoursePortableExportSharedMaterial]
}

struct CoursePortableExportResult: Sendable {
    var root: URL
    var ranOnMainThread: Bool
}

enum CoursePortableExportStage: Equatable, Sendable {
    case afterStagingDirectory, afterVisibleTree, afterPortableState
    case afterManifest, afterCompletionMarker, beforeAtomicPlacement
}

private enum PortableExportTreeEntryKind: String, Codable, Equatable {
    case directory, regularFile
}

private struct PortableExportDigestEntry: Codable {
    var path: String
    var kind: PortableExportTreeEntryKind
    var byteCount: UInt64?
    var sha256: String?
}

private struct FileStatStamp: Equatable {
    var identity: ImportedFileIdentity
    var byteCount: Int64
    var mtimeNsec: Int64
    var ctimeNsec: Int64

    init(stat: Darwin.stat, identity: ImportedFileIdentity) {
        self.identity = identity
        self.byteCount = Int64(stat.st_size)
        self.mtimeNsec = Int64(stat.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(stat.st_mtimespec.tv_nsec)
        self.ctimeNsec = Int64(stat.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(stat.st_ctimespec.tv_nsec)
    }
}

private func encodeSortedJSON<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(value)
}

private enum PortableExportStagedStamp: Equatable {
    case directory(ImportedFileIdentity)
    case regularFile(FileStatStamp)
}

private enum PortableExportSourceStamp: Equatable {
    case directory(ImportedFileIdentity)
    case regularFile(FileStatStamp)
    case materializedSharedLink(linkIdentity: ImportedFileIdentity, source: FileStatStamp)
}

enum CourseProjectFileWorkerError: Error {
    case unsafePath, unsupportedFile, fileTooLarge, targetExists, contentConflict, verificationFailed
}

struct CoursePortableAdoptionSnapshot: Sendable {
    var metadataIdentity: ImportedFileIdentity
    var manifest: CourseProjectManifest
    var manifestData: Data
    var portableStateData: Data?
    var completionData: Data?
}

struct CoursePortableStateSaveInput: Sendable {
    var courseID: UUID
    var rootURL: URL?
    var knownRevision: UInt64?
    var knownDigest: String?
}

struct WorkspacePersistenceRequest: Sendable {
    var generation: UInt64
    var workspace: PersistedWorkspace
    var courseItemMemberships: [CourseItemMembership]
    var storageURL: URL
    var portableInputs: [CoursePortableStateSaveInput]
    var requiredPortableCourseIDs: Set<UUID>
    var blockedPortableCourseIDs: Set<UUID>
    var oversizedPortableCourseIDs: Set<UUID>
    var needsPortableBootstrap: Bool
    var sessionMessageWrites: [StudySessionMessageWrite]
    var sessionMessageDeletions: [URL]
}

enum WorkspacePersistenceFailure: Sendable {
    case portableState(String), workspace(String), rollbackConflict, stale
}

struct WorkspacePersistenceResult: Sendable {
    var generation: UInt64
    var failure: WorkspacePersistenceFailure?
    var portableStateRevisions: [UUID: UInt64]
    var portableStateDigests: [UUID: String]
    var dirtyPortableCourseIDs: Set<UUID>
    var blockedPortableCourseIDs: Set<UUID>
    var oversizedPortableCourseIDs: Set<UUID>
    var needsPortableBootstrap: Bool
    var persistedCourseIDs: Set<UUID>
    var ranOnMainThread: Bool
}

struct CourseRootTrashIsolation: Sendable {
    var originalURL: URL
    var transactionDirectory: URL
    var transactionDirectoryIdentity: ImportedFileIdentity
    var isolatedURL: URL
    var identity: ImportedFileIdentity
}

struct CourseTrashReceiptCleanup: Sendable {
    let courseID: UUID
    fileprivate let receiptURL: URL
    fileprivate let transactionDirectory: URL
    fileprivate let transactionDirectoryIdentity: ImportedFileIdentity
}

enum CoursePortableExportError: LocalizedError {
    case unstableCourseState
    case invalidSourceEntry(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .unstableCourseState:
            return "这门课程仍有回答、笔记或动作尚未保存。请先等待完成或中断，再继续。"
        case let .invalidSourceEntry(path, _):
            return "课程内容“\(path)”无法导出，未生成导出文件。请确认该文件仍可在 Finder 中打开，然后重试。"
        }
    }
}

actor CourseProjectFileWorker {
    nonisolated static let portableStateMaximumByteCount = 32 * 1024 * 1024
    nonisolated static let markdownMaximumByteCount = 32 * 1024 * 1024
    nonisolated static let markdownImageMaximumByteCount = MarkdownAttachmentStore.maximumAnimatedImageByteCount
    nonisolated private static let streamBufferByteCount = 256 * 1024

    nonisolated private static func ignoresImportDirectory(_ url: URL) -> Bool {
        url.lastPathComponent.caseInsensitiveCompare("node_modules") == .orderedSame
    }

    private let fileManager = FileManager.default
    private var highestWorkspaceSaveGeneration: UInt64 = 0

#if DEBUG
    private var selfCheckGatedWorkspaceGeneration: UInt64?
    private var selfCheckWorkspaceGenerationEntered = false
    private var selfCheckWorkspaceEntryWaiters: [CheckedContinuation<Void, Never>] = []
    private var selfCheckWorkspaceRelease: CheckedContinuation<Void, Never>?
    private var selfCheckFailingWorkspaceGeneration: UInt64?

    func prepareWorkspacePersistenceGateForSelfCheck(generation: UInt64) {
        selfCheckGatedWorkspaceGeneration = generation
        selfCheckWorkspaceGenerationEntered = false
        selfCheckWorkspaceEntryWaiters = []
        selfCheckWorkspaceRelease = nil
    }

    func waitUntilWorkspacePersistenceEnteredForSelfCheck(generation: UInt64) async {
        guard selfCheckGatedWorkspaceGeneration == generation, !selfCheckWorkspaceGenerationEntered else { return }
        await withCheckedContinuation { selfCheckWorkspaceEntryWaiters.append($0) }
    }

    func releaseWorkspacePersistenceForSelfCheck(generation: UInt64) {
        guard selfCheckGatedWorkspaceGeneration == generation else { return }
        selfCheckWorkspaceRelease?.resume()
        selfCheckWorkspaceRelease = nil
    }

    func failWorkspacePersistenceForSelfCheck(generation: UInt64) {
        selfCheckFailingWorkspaceGeneration = generation
    }

    private func pauseWorkspacePersistenceForSelfCheck(generation: UInt64) async {
        guard selfCheckGatedWorkspaceGeneration == generation else { return }
        selfCheckWorkspaceGenerationEntered = true
        let waiters = selfCheckWorkspaceEntryWaiters
        selfCheckWorkspaceEntryWaiters = []
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { selfCheckWorkspaceRelease = $0 }
        selfCheckGatedWorkspaceGeneration = nil
        selfCheckWorkspaceGenerationEntered = false
    }
#endif

    func persistWorkspace(
        _ request: WorkspacePersistenceRequest,
        portableStateWriter: @escaping @Sendable (Data, URL, ImportedFileIdentity, Data?) throws -> Void,
        workspaceSnapshotWriter: @escaping @Sendable (Data, URL) throws -> Void
    ) async -> WorkspacePersistenceResult {
        let ranOnMainThread = pthread_main_np() != 0
        let initialRevisions = Self.decodedUUIDMap(request.workspace.coursePortableStateRevisions)
        let initialDigests = Self.decodedUUIDMap(request.workspace.coursePortableStateDigests)
        let initialDirty = Set(request.workspace.dirtyPortableCourseIDs ?? [])
        let persistedIDs = Set(request.workspace.courses?.map(\.id) ?? [])
        func makeResult(
            failure: WorkspacePersistenceFailure?,
            revisions: [UUID: UInt64] = initialRevisions, digests: [UUID: String] = initialDigests,
            dirty: Set<UUID> = initialDirty, blocked: Set<UUID> = request.blockedPortableCourseIDs,
            oversized: Set<UUID> = request.oversizedPortableCourseIDs, needsBootstrap: Bool = request.needsPortableBootstrap
        ) -> WorkspacePersistenceResult {
            WorkspacePersistenceResult(
                generation: request.generation, failure: failure, portableStateRevisions: revisions,
                portableStateDigests: digests, dirtyPortableCourseIDs: dirty, blockedPortableCourseIDs: blocked,
                oversizedPortableCourseIDs: oversized, needsPortableBootstrap: needsBootstrap,
                persistedCourseIDs: persistedIDs, ranOnMainThread: ranOnMainThread
            )
        }
        guard request.generation > highestWorkspaceSaveGeneration else { return makeResult(failure: .stale) }
        highestWorkspaceSaveGeneration = request.generation
#if DEBUG
        await pauseWorkspacePersistenceForSelfCheck(generation: request.generation)
#endif

        var revisions = initialRevisions, digests = initialDigests, dirty = initialDirty
        var blocked = request.blockedPortableCourseIDs, oversized = request.oversizedPortableCourseIDs
        var needsBootstrap = request.needsPortableBootstrap
        var committedWrites: [PortableWorkspaceWrite] = []
        var conflictedCourseIDs = Set<UUID>(), durablePortableCourseIDs = Set<UUID>()

        func markBlocked(_ id: UUID, oversized isOversized: Bool = false, conflict: Bool = false) {
            dirty.insert(id)
            blocked.insert(id)
            if isOversized {
                oversized.insert(id)
                needsBootstrap = true
            }
            if conflict {
                conflictedCourseIDs.insert(id)
                needsBootstrap = true
            }
        }
        func verifiedDiskData(at stateURL: URL, dirID: ImportedFileIdentity, courseID: UUID, revision: UInt64, digest: String?) -> Data? {
            guard let digest,
                  let raw = try? Self.readPortableState(at: stateURL, expectedDirectoryIdentity: dirID),
                  let disk = try? Self.decodeValidatedPortableState(raw, expectedCourseID: courseID),
                  disk.revision == revision, (try? Self.portablePayloadDigest(disk)) == digest else { return nil }
            return raw
        }

        do {
            for input in request.portableInputs {
                let courseID = input.courseID, currentRev = revisions[courseID] ?? 0, knownDigest = input.knownDigest
                let stateURL = portableStateURL(rootURL: input.rootURL)
                let hasHistory = input.knownRevision != nil || knownDigest != nil || dirty.contains(courseID) || blocked.contains(courseID)
                guard stateURL != nil || hasHistory else { continue }

                let candidate: CoursePortableState
                do {
                    candidate = try Self.makePortableState(
                        courseID: courseID, revision: 0, savedAt: Date(timeIntervalSince1970: 0),
                        workspace: request.workspace, courseItemMemberships: request.courseItemMemberships
                    )
                } catch {
                    guard stateURL == nil, hasHistory else { throw error }
                    markBlocked(courseID)
                    continue
                }
                let normalizedData = try encodeSortedJSON(candidate)
                if normalizedData.count > Self.portableStateMaximumByteCount {
                    markBlocked(courseID, oversized: true)
                    continue
                }
                let payloadDigest = Self.hexDigest(SHA256.hash(data: normalizedData))
                guard let stateURL else {
                    if normalizedData.count > Self.portableStateMaximumByteCount - 64 {
                        var probe = candidate
                        probe.revision = currentRev &+ 1
                        probe.savedAt = Date()
                        if try encodeSortedJSON(probe).count > Self.portableStateMaximumByteCount {
                            markBlocked(courseID, oversized: true)
                            continue
                        }
                    }
                    oversized.remove(courseID)
                    if knownDigest != payloadDigest { dirty.insert(courseID) }
                    continue
                }

                let stateExists = fileManager.fileExists(atPath: stateURL.path)
                guard let dirID = Self.identity(at: stateURL.deletingLastPathComponent()) else { throw CourseProjectFileWorkerError.unsafePath }
                if oversized.remove(courseID) != nil { blocked.remove(courseID) }
                if blocked.contains(courseID) {
                    if knownDigest != payloadDigest { dirty.insert(courseID) }
                    continue
                }
                if knownDigest == payloadDigest, stateExists {
                    if request.requiredPortableCourseIDs.contains(courseID),
                       verifiedDiskData(at: stateURL, dirID: dirID, courseID: courseID, revision: currentRev, digest: knownDigest) == nil {
                        markBlocked(courseID)
                        continue
                    }
                    dirty.remove(courseID)
                    durablePortableCourseIDs.insert(courseID)
                    continue
                }
                let previousData: Data?
                if stateExists {
                    guard let raw = verifiedDiskData(at: stateURL, dirID: dirID, courseID: courseID, revision: currentRev, digest: knownDigest) else {
                        markBlocked(courseID)
                        continue
                    }
                    previousData = raw
                } else {
                    previousData = nil
                }

                var committed = candidate
                committed.revision = currentRev &+ 1
                committed.savedAt = Date()
                let committedData = try encodeSortedJSON(committed)
                if committedData.count > Self.portableStateMaximumByteCount {
                    markBlocked(courseID, oversized: true)
                    continue
                }
                do {
                    try portableStateWriter(committedData, stateURL, dirID, previousData)
                    let writtenData = try Self.readPortableState(at: stateURL, expectedDirectoryIdentity: dirID)
                    if writtenData != committedData {
                        let verified = try Self.decodeValidatedPortableState(writtenData, expectedCourseID: courseID)
                        guard verified.revision == committed.revision, try Self.portablePayloadDigest(verified) == payloadDigest else {
                            throw CourseProjectFileWorkerError.verificationFailed
                        }
                    }
                } catch CourseProjectFileWorkerError.contentConflict {
                    // S3：写冲突静默记入 conflicted/dirty/blocked，不拒绝整次保存。
                    markBlocked(courseID, conflict: true)
                    continue
                } catch {
                    try Self.restorePortableState(at: stateURL, previousData: previousData, attemptedData: committedData, expectedDirectoryIdentity: dirID)
                    throw error
                }
                committedWrites.append(PortableWorkspaceWrite(url: stateURL, previousData: previousData, committedData: committedData, expectedDirectoryIdentity: dirID))
                revisions[courseID] = committed.revision
                digests[courseID] = payloadDigest
                dirty.remove(courseID)
                durablePortableCourseIDs.insert(courseID)
            }
            let unresolved = request.requiredPortableCourseIDs.subtracting(durablePortableCourseIDs)
            if !unresolved.isEmpty {
                conflictedCourseIDs.formUnion(unresolved.intersection(blocked).subtracting(oversized))
                dirty.formUnion(unresolved)
                blocked.formUnion(unresolved)
                needsBootstrap = true
            }
        } catch {
            let rollbackFailed = Self.rollbackPortableWrites(committedWrites)
            return makeResult(
                failure: rollbackFailed ? .rollbackConflict : .portableState(error.localizedDescription),
                dirty: initialDirty.union(conflictedCourseIDs), blocked: request.blockedPortableCourseIDs.union(conflictedCourseIDs),
                needsBootstrap: request.needsPortableBootstrap || !conflictedCourseIDs.isEmpty
            )
        }

        needsBootstrap = !dirty.isEmpty
        var workspace = request.workspace
        workspace.coursePortableStateRevisions = Dictionary(uniqueKeysWithValues: revisions.map { ($0.key.uuidString.lowercased(), $0.value) })
        workspace.coursePortableStateDigests = Dictionary(uniqueKeysWithValues: digests.map { ($0.key.uuidString.lowercased(), $0.value) })
        workspace.dirtyPortableCourseIDs = dirty.sorted { $0.uuidString < $1.uuidString }

        func failSave(_ message: String, sessionWrites: [SessionMessageWorkspaceWrite] = []) -> WorkspacePersistenceResult {
            if !sessionWrites.isEmpty { Self.rollbackSessionMessageWrites(sessionWrites) }
            return makeResult(failure: Self.rollbackPortableWrites(committedWrites) ? .rollbackConflict : .workspace(message))
        }
        let committedSessionWrites: [SessionMessageWorkspaceWrite]
        do { committedSessionWrites = try commitSessionMessageWrites(request) } catch { return failSave(error.localizedDescription) }
#if DEBUG
        if selfCheckFailingWorkspaceGeneration == request.generation {
            selfCheckFailingWorkspaceGeneration = nil
            return failSave("测试注入失败", sessionWrites: committedSessionWrites)
        }
#endif
        do {
            let snapshot = workspace.strippingEmbeddedStudySessionMessages()
            let data = try await Self.measureOffMain("workspace.save_encode", generation: request.generation) { try JSONEncoder().encode(snapshot) }
            let storageURL = request.storageURL
            try await Self.measureOffMain("workspace.save_disk_commit_and_verify", generation: request.generation) {
                try workspaceSnapshotWriter(data, storageURL)
                guard try Data(contentsOf: storageURL) == data else { throw CourseProjectFileWorkerError.verificationFailed }
            }
        } catch {
            return failSave(error.localizedDescription, sessionWrites: committedSessionWrites)
        }
        return makeResult(failure: nil, revisions: revisions, digests: digests, dirty: dirty, blocked: blocked, oversized: oversized, needsBootstrap: needsBootstrap)
    }

    private struct PortableWorkspaceWrite {
        var url: URL
        var previousData: Data?
        var committedData: Data
        var expectedDirectoryIdentity: ImportedFileIdentity
    }

    private struct SessionMessageWorkspaceWrite {
        var url: URL
        var previousData: Data?
    }

    nonisolated private static func measureOffMain<T: Sendable>(
        _ spanName: String, generation: UInt64, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let span = WeiBeiPerf.begin(spanName)
        do {
            let value = pthread_main_np() != 0 ? try await Task.detached(priority: .utility, operation: work).value : try work()
            WeiBeiPerf.end(span, extra: "outcome=completed generation=\(generation) offMain=1")
            return value
        } catch {
            WeiBeiPerf.end(span, extra: "outcome=failed generation=\(generation)")
            throw error
        }
    }

    private func commitSessionMessageWrites(_ request: WorkspacePersistenceRequest) throws -> [SessionMessageWorkspaceWrite] {
        var committed: [SessionMessageWorkspaceWrite] = []
        do {
            if !request.sessionMessageWrites.isEmpty || !request.sessionMessageDeletions.isEmpty {
                try fileManager.createDirectory(at: StudySessionMessageFile.directory(in: request.storageURL.deletingLastPathComponent()), withIntermediateDirectories: true)
            }
            for write in request.sessionMessageWrites {
                let previous = try? Data(contentsOf: write.url)
                try write.data.write(to: write.url, options: .atomic)
                guard try Data(contentsOf: write.url) == write.data else { throw CourseProjectFileWorkerError.verificationFailed }
                committed.append(SessionMessageWorkspaceWrite(url: write.url, previousData: previous))
            }
            for url in request.sessionMessageDeletions {
                let previous = try? Data(contentsOf: url)
                if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
                committed.append(SessionMessageWorkspaceWrite(url: url, previousData: previous))
            }
            return committed
        } catch {
            Self.rollbackSessionMessageWrites(committed)
            throw error
        }
    }

    nonisolated private static func rollbackSessionMessageWrites(_ writes: [SessionMessageWorkspaceWrite]) {
        let fileManager = FileManager.default
        for write in writes.reversed() {
            if let previousData = write.previousData { try? previousData.write(to: write.url, options: .atomic) }
            else if fileManager.fileExists(atPath: write.url.path) { try? fileManager.removeItem(at: write.url) }
        }
    }

    nonisolated private static func decodedUUIDMap<Value>(_ raw: [String: Value]?) -> [UUID: Value] {
        Dictionary(uniqueKeysWithValues: (raw ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    private func portableStateURL(rootURL: URL?) -> URL? {
        guard let rootURL,
              let root = try? CourseProjectPathPolicy.existingDirectory(rootURL),
              let metadata = try? CourseProjectPathPolicy.existingDirectory(root.appendingPathComponent(".weibei", isDirectory: true)),
              CourseProjectPathPolicy.contains(root, metadata, includingRoot: false),
              CourseProjectPathPolicy.isSame(metadata, metadata.resolvingSymlinksInPath()) else { return nil }
        return metadata.appendingPathComponent("course-state.json", isDirectory: false)
    }

    nonisolated static func makePortableState(
        courseID: UUID, revision: UInt64, savedAt: Date,
        workspace: PersistedWorkspace, courseItemMemberships: [CourseItemMembership]
    ) throws -> CoursePortableState {
        guard let course = workspace.courses?.first(where: { $0.id == courseID }) else { throw CoursePortableStateError.courseIdentityMismatch }
        var memberships = courseItemMemberships.filter { $0.courseID == courseID }
        var memberItemIDs = Set(memberships.map(\.itemID))
        var importedItemsByID: [String: StudyItem] = [:]
        importedItemsByID.reserveCapacity(workspace.importedItems.count)
        for item in workspace.importedItems {
            if importedItemsByID[item.id] == nil { importedItemsByID[item.id] = item }
            if case .courseOwned(let ownerCourseID, let relativePath) = item.storage,
               ownerCourseID == courseID, !relativePath.isEmpty, memberItemIDs.insert(item.id).inserted {
                memberships.append(CourseItemMembership(courseID: courseID, itemID: item.id, courseRelativePath: relativePath))
            }
        }
        memberships.sort { ($0.courseRelativePath ?? "").localizedStandardCompare($1.courseRelativePath ?? "") == .orderedAscending }

        var portableItems: [CoursePortableItem] = []
        portableItems.reserveCapacity(memberships.count)
        for membership in memberships {
            guard let item = importedItemsByID[membership.itemID] else { throw CoursePortableStateError.missingCourseItem }
            guard let relativePath = membership.courseRelativePath else {
                if case .common = item.storage { continue }
                throw CoursePortableStateError.missingCourseItem
            }
            let storage: CoursePortableItemStorage
            switch item.storage {
            case .courseOwned(let owner, _) where owner == courseID: storage = .courseOwned
            case let .common(sharedPath): storage = .sharedReference(sharedRelativePath: sharedPath, expectedContentDigest: item.contentDigest)
            default: throw CoursePortableStateError.invalidItemStorage
            }
            portableItems.append(CoursePortableItem(
                itemID: item.id, title: item.title, kind: item.kind, isNotebookNote: item.isNotebookNote,
                appearsInMaterials: item.appearsInMaterials, courseRelativePath: relativePath, storage: storage,
                contentRevision: item.contentRevision, contentDigest: item.contentDigest, fileByteCount: item.fileByteCount,
                fileModificationTimeNanoseconds: item.fileModificationTimeNanoseconds, membershipCreatedAt: membership.createdAt
            ))
        }

        let noteItemIDs = Set(portableItems.lazy.filter(\.isNotebookNote).map(\.itemID))
        let materialItemIDs = Set(portableItems.lazy.filter(\.isCourseMaterial).map(\.itemID))
        let rawMemoryState = workspace.learningMemoryStates?.first { $0.scope == .course(courseID) }
        let courseKnowledgeProfile = workspace.courseKnowledgeProfiles?.first { $0.courseID == courseID }
        let relations = (workspace.noteSourceLinks ?? [])
            .filter { noteItemIDs.contains($0.noteItemID) && materialItemIDs.contains($0.sourceItemID) }
            .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }

        var memoryState = rawMemoryState
        if var sanitized = memoryState {
            var messageIDsBySessionID: [UUID: Set<UUID>] = [:]
            for session in workspace.studySessions ?? [] where session.courseID == courseID && session.scopeNeedsReview == false {
                messageIDsBySessionID[session.id] = Set(session.messages.map(\.id))
            }
            func sanitize(_ sID: UUID?, _ mID: UUID?) -> (UUID?, UUID?) {
                guard let sID, let live = messageIDsBySessionID[sID] else { return (nil, nil) }
                guard let mID else { return (sID, nil) }
                return (live.isEmpty || live.contains(mID)) ? (sID, mID) : (sID, nil)
            }
            for i in sanitized.entries.indices {
                (sanitized.entries[i].sessionID, sanitized.entries[i].messageID) = sanitize(sanitized.entries[i].sessionID, sanitized.entries[i].messageID)
                if var revs = sanitized.entries[i].revisions {
                    for j in revs.indices { (revs[j].sessionID, revs[j].messageID) = sanitize(revs[j].sessionID, revs[j].messageID) }
                    sanitized.entries[i].revisions = revs
                }
            }
            memoryState = sanitized
        }

        let membershipsByItemID = Dictionary(grouping: courseItemMemberships, by: \.itemID)
        let resumePoint = workspace.courseResumePoints?.filter { $0.courseID == courseID }.sorted { $0.savedAt > $1.savedAt }.first
        var locations: [String: StudyLocation] = [:]
        for itemID in materialItemIDs.sorted() {
            let scoped = workspace.studyLocationsByCourseID?[courseID.uuidString]?[itemID]
                ?? (resumePoint?.materialLocation?.itemID == itemID ? resumePoint?.materialLocation : nil)
                ?? ((membershipsByItemID[itemID]?.count ?? 0) > 1 ? nil : workspace.studyLocationsByItemID?[itemID])
            if var scoped {
                scoped.itemID = itemID
                locations[itemID] = scoped
            }
        }
        // C2：草稿以 notesByItemID 为准；baseline 有 pending 则取，无则 nil。
        let drafts = noteItemIDs.sorted().compactMap { id in
            workspace.notesByItemID[id].map { CoursePortableNoteDraft(itemID: id, markdown: $0, baselineContentDigest: nil) }
        }
        return try CoursePortableState(
            courseID: courseID, revision: revision, savedAt: savedAt,
            metadata: CoursePortableMetadata(title: course.title, colorIndex: course.colorIndex, createdAt: course.createdAt, updatedAt: course.updatedAt),
            items: portableItems, studySessions: [], learningMemoryState: memoryState,
            courseKnowledgeProfile: courseKnowledgeProfile, noteSourceLinks: relations,
            studyLocationsByItemID: locations, resumePoint: resumePoint, pendingNoteDrafts: drafts
        ).validated(expectedCourseID: courseID)
    }

    nonisolated private static func portablePayloadDigest(_ state: CoursePortableState) throws -> String {
        var normalized = state
        normalized.revision = 0
        normalized.savedAt = Date(timeIntervalSince1970: 0)
        return hexDigest(SHA256.hash(data: try encodeSortedJSON(normalized)))
    }

    nonisolated private static func decodeValidatedPortableState(_ data: Data, expectedCourseID: UUID) throws -> CoursePortableState {
        try JSONDecoder().decode(CoursePortableState.self, from: data).validated(expectedCourseID: expectedCourseID)
    }

    nonisolated private static func rollbackPortableWrites(_ writes: [PortableWorkspaceWrite]) -> Bool {
        var failed = false
        for write in writes.reversed() {
            do {
                try restorePortableState(at: write.url, previousData: write.previousData, attemptedData: write.committedData, expectedDirectoryIdentity: write.expectedDirectoryIdentity)
            } catch { failed = true }
        }
        return failed
    }

    func exportPortableCourse(
        _ request: CoursePortableExportRequest,
        stageHook: @Sendable (CoursePortableExportStage) throws -> Void = { _ in }
    ) throws -> CoursePortableExportResult {
        let ranOnMainThread = Thread.isMainThread
        let sourceRoot = try CourseProjectPathPolicy.existingDirectory(request.sourceRoot)
        guard Self.identity(at: sourceRoot) == request.sourceRootIdentity,
              request.portableStateData.count <= Self.portableStateMaximumByteCount else { throw CourseProjectFileWorkerError.verificationFailed }
        let targetRoot = try CourseProjectPathPolicy.newDirectory(request.targetRoot)
        let targetParent = try CourseProjectPathPolicy.existingDirectory(targetRoot.deletingLastPathComponent())
        guard let targetParentID = Self.identity(at: targetParent), !CourseProjectPathPolicy.overlaps(sourceRoot, targetRoot) else {
            throw CourseProjectFileWorkerError.unsafePath
        }
        if let rawShared = request.sharedDirectory {
            let sharedDir = try CourseProjectPathPolicy.existingDirectory(rawShared)
            guard !CourseProjectPathPolicy.overlaps(sharedDir, targetRoot) else { throw CourseProjectFileWorkerError.unsafePath }
        }

        let stagingName = ".weibei-course-export-\(UUID().uuidString.lowercased())"
        let stagingRoot = targetParent.appendingPathComponent(stagingName, isDirectory: true)
        let targetParentFD = try Self.openDirectory(targetParent, expectedIdentity: targetParentID)
        defer { Darwin.close(targetParentFD) }
        _ = try Self.createDirectory(named: stagingName, relativeTo: targetParentFD)
        let stagingFD = try Self.openDirectory(named: stagingName, relativeTo: targetParentFD)
        defer { Darwin.close(stagingFD) }
        guard let stagingID = Self.identity(ofOpenDescriptor: stagingFD) else { throw CourseProjectFileWorkerError.verificationFailed }

        var exportCommitted = false
        var metadataFD: Int32?
        defer {
            if !exportCommitted, let metadataFD { try? Self.markPortableExportAbandoned(relativeTo: metadataFD, rootDescriptor: stagingFD) }
            if let metadataFD { Darwin.close(metadataFD) }
        }

        try stageHook(.afterStagingDirectory)
        var sharedByPath: [String: CoursePortableExportSharedMaterial] = [:]
        for shared in request.sharedMaterials {
            guard sharedByPath.updateValue(shared, forKey: shared.courseRelativePath) == nil else { throw CourseProjectFileWorkerError.verificationFailed }
        }

        var digestEntries: [String: PortableExportDigestEntry] = [:]
        var stagedStamps: [String: PortableExportStagedStamp] = [:]
        let sourceStamps = try Self.withStreamBuffer { buffer in
            try walkPortableExportSource(
                at: sourceRoot, expectedRootIdentity: request.sourceRootIdentity,
                sharedByCoursePath: sharedByPath, staging: (stagingFD, buffer),
                digestEntries: &digestEntries, stagedStamps: &stagedStamps
            )
        }
        func scanSourceStamps() throws -> [String: PortableExportSourceStamp] {
            var unusedDigests: [String: PortableExportDigestEntry] = [:], unusedStamps: [String: PortableExportStagedStamp] = [:]
            return try walkPortableExportSource(
                at: sourceRoot, expectedRootIdentity: request.sourceRootIdentity,
                sharedByCoursePath: sharedByPath, staging: nil, digestEntries: &unusedDigests, stagedStamps: &unusedStamps
            )
        }
        guard try scanSourceStamps() == sourceStamps else { throw CourseProjectFileWorkerError.contentConflict }
        for path in request.requiredRegularRelativePaths {
            guard digestEntries[path]?.kind == .regularFile else { throw CourseProjectFileWorkerError.verificationFailed }
        }
        let visibleTreeSHA256 = try Self.visibleTreeSHA256(from: digestEntries)
        try stageHook(.afterVisibleTree)

        let metadataID = try Self.createDirectory(named: ".weibei", relativeTo: stagingFD)
        let openedMetaFD = try Self.openDirectory(named: ".weibei", relativeTo: stagingFD)
        metadataFD = openedMetaFD
        guard Self.identity(ofOpenDescriptor: openedMetaFD) == metadataID else { throw CourseProjectFileWorkerError.verificationFailed }
        stagedStamps[".weibei"] = .directory(metadataID)
        func writeMetadata(_ data: Data, named name: String) throws -> String {
            stagedStamps[".weibei/\(name)"] = .regularFile(try Self.writeExclusiveData(data, named: name, relativeTo: openedMetaFD))
            return Self.snapshot(of: data).sha256
        }

        let stateSHA = try writeMetadata(request.portableStateData, named: "course-state.json")
        try stageHook(.afterPortableState)

        let provenance = request.sharedMaterials.map {
            CourseProjectSharedMaterialProvenance(
                itemID: $0.itemID, courseRelativePath: $0.courseRelativePath, sharedRelativePath: $0.sharedRelativePath,
                sourceIdentity: $0.sourceIdentity, sourceContentDigest: $0.sourceSnapshot.sha256
            )
        }.sorted { $0.courseRelativePath < $1.courseRelativePath }
        let manifest = CourseProjectManifest(
            courseID: request.courseID,
            portableExport: CourseProjectPortableExportMetadata(
                portableStateSHA256: stateSHA, visibleTreeSHA256: visibleTreeSHA256, materializedSharedItems: provenance
            )
        )
        let manifestData = try manifest.encoded()
        let manifestSHA = try writeMetadata(manifestData, named: "course.json")
        try stageHook(.afterManifest)

        let completionData = try CourseProjectPortableExportCompletion(
            courseID: request.courseID, manifestSHA256: manifestSHA, portableStateSHA256: stateSHA, visibleTreeSHA256: visibleTreeSHA256
        ).encoded()
        _ = try writeMetadata(completionData, named: CourseProjectManifest.portableExportCompletionFileName)
        guard Darwin.fsync(openedMetaFD) == 0, Darwin.fsync(stagingFD) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
        if let portableExport = manifest.portableExport {
            try CourseProjectManifest.validatePortableExport(
                portableExport, manifest: manifest, manifestData: manifestData,
                stateData: request.portableStateData, completionData: completionData, visibleTreeSHA256: visibleTreeSHA256
            )
        }
        try Self.verifyStagedTreeStamps(relativeTo: stagingFD, expected: stagedStamps)
        try stageHook(.afterCompletionMarker)
        try stageHook(.beforeAtomicPlacement)

        // S6-9：源树在导出期间若仅 digest/条目漂移，以已封存的 staging 为准继续落位；源根身份变化或 staging 自损仍失败。
        guard Self.identity(at: sourceRoot) == request.sourceRootIdentity,
              Self.identity(at: targetParent) == targetParentID,
              Self.identity(at: stagingRoot) == stagingID else { throw CourseProjectFileWorkerError.verificationFailed }
        try Self.verifyStagedTreeStamps(relativeTo: stagingFD, expected: stagedStamps)
        if (try? scanSourceStamps()) != sourceStamps { WeiBeiLog.workspace.notice("export_source_tree_drifted") }
        _ = try Self.renameWithoutReplacementAnchored(
            from: stagingRoot, to: targetRoot, expectedSourceIdentity: stagingID,
            expectedDestinationDirectoryIdentity: targetParentID, beforeRename: {}
        )
        guard Self.identity(at: targetRoot) == stagingID else { throw CourseProjectFileWorkerError.verificationFailed }
        let placedFD = try Self.openDirectory(targetRoot, expectedIdentity: stagingID)
        defer { Darwin.close(placedFD) }
        try Self.verifyStagedTreeStamps(relativeTo: placedFD, expected: stagedStamps)
        exportCommitted = true
        return CoursePortableExportResult(root: targetRoot, ranOnMainThread: ranOnMainThread)
    }

    private func walkPortableExportSource(
        at sourceRoot: URL, expectedRootIdentity: ImportedFileIdentity,
        sharedByCoursePath: [String: CoursePortableExportSharedMaterial],
        staging: (descriptor: Int32, buffer: UnsafeMutableRawBufferPointer)?,
        digestEntries: inout [String: PortableExportDigestEntry],
        stagedStamps: inout [String: PortableExportStagedStamp]
    ) throws -> [String: PortableExportSourceStamp] {
        var sourceStamps: [String: PortableExportSourceStamp] = [:], foundSharedPaths = Set<String>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey]
        let keySet = Set(keys)

        func stageFile(
            from url: URL, expectedIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot?,
            relativePath: String, staging: (descriptor: Int32, buffer: UnsafeMutableRawBufferPointer)
        ) throws -> FileStatStamp {
            do {
                let info = try validatedRegularSource(url)
                guard info.identity == expectedIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
                let copied = try Self.copyRegularFile(
                    from: info.url, expectedIdentity: expectedIdentity, toRelativePath: relativePath,
                    rootDescriptor: staging.descriptor, buffer: staging.buffer
                )
                if let expectedSnapshot, copied.snapshot != expectedSnapshot { throw CourseProjectFileWorkerError.verificationFailed }
                digestEntries[relativePath] = PortableExportDigestEntry(
                    path: relativePath, kind: .regularFile, byteCount: copied.snapshot.byteCount, sha256: copied.snapshot.sha256
                )
                stagedStamps[relativePath] = .regularFile(copied.destStamp)
                return copied.sourceStamp
            } catch {
                throw CoursePortableExportError.invalidSourceEntry(path: relativePath, reason: error.localizedDescription)
            }
        }

        func walk(_ directory: URL) throws {
            guard Self.identity(at: sourceRoot) == expectedRootIdentity,
                  let dirID = Self.identity(at: directory), !Self.isSymbolicLink(at: directory) else { throw CourseProjectFileWorkerError.verificationFailed }
            var entries = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
            if staging != nil { entries.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } }
            for sourceURL in entries {
                guard !sourceURL.lastPathComponent.hasPrefix(".") else { continue }
                guard let rel = strictPortableExportRelativePath(of: sourceURL, inside: sourceRoot) else {
                    if staging != nil { throw CourseProjectFileWorkerError.unsafePath }
                    continue
                }
                let values = try sourceURL.resourceValues(forKeys: keySet)
                if let shared = sharedByCoursePath[rel] {
                    guard Self.isSymbolicLink(at: sourceURL), Self.identity(at: sourceURL) == shared.linkIdentity,
                          Self.symbolicLink(at: sourceURL, pointsTo: shared.sourceURL),
                          sourceStamps[rel] == nil, !foundSharedPaths.contains(rel) else {
                        if staging != nil { throw CoursePortableExportError.invalidSourceEntry(path: rel, reason: "共享链接身份或目标不一致") }
                        throw CourseProjectFileWorkerError.verificationFailed
                    }
                    let srcStamp: FileStatStamp
                    if let staging {
                        srcStamp = try stageFile(from: shared.sourceURL, expectedIdentity: shared.sourceIdentity, expectedSnapshot: shared.sourceSnapshot, relativePath: rel, staging: staging)
                    } else {
                        guard let st = Self.lstatEntry(at: shared.sourceURL), Self.isRegular(st), Self.identity(from: st) == shared.sourceIdentity else {
                            throw CourseProjectFileWorkerError.verificationFailed
                        }
                        srcStamp = FileStatStamp(stat: st, identity: shared.sourceIdentity)
                    }
                    sourceStamps[rel] = .materializedSharedLink(linkIdentity: shared.linkIdentity, source: srcStamp)
                    foundSharedPaths.insert(rel)
                    continue
                }
                guard values.isSymbolicLink != true, values.isAliasFile != true, !Self.isSymbolicLink(at: sourceURL),
                      CourseProjectPathPolicy.isSame(sourceURL, sourceURL.resolvingSymlinksInPath()),
                      let entryStat = Self.lstatEntry(at: sourceURL) else { throw CourseProjectFileWorkerError.unsafePath }
                let entryID = Self.identity(from: entryStat)
                if values.isDirectory == true {
                    guard sourceStamps.updateValue(.directory(entryID), forKey: rel) == nil else { throw CourseProjectFileWorkerError.verificationFailed }
                    if let staging {
                        let stagedID = try Self.createDirectory(atRelativePath: rel, rootDescriptor: staging.descriptor)
                        digestEntries[rel] = PortableExportDigestEntry(path: rel, kind: .directory, byteCount: nil, sha256: nil)
                        stagedStamps[rel] = .directory(stagedID)
                        do { try walk(sourceURL) } catch let error as CoursePortableExportError { throw error } catch {
                            throw CoursePortableExportError.invalidSourceEntry(path: rel, reason: error.localizedDescription)
                        }
                    } else {
                        try walk(sourceURL)
                    }
                } else if values.isRegularFile == true {
                    let srcStamp = try staging.map {
                        try stageFile(from: sourceURL, expectedIdentity: entryID, expectedSnapshot: nil, relativePath: rel, staging: $0)
                    } ?? FileStatStamp(stat: entryStat, identity: entryID)
                    guard sourceStamps.updateValue(.regularFile(srcStamp), forKey: rel) == nil else { throw CourseProjectFileWorkerError.verificationFailed }
                } else {
                    throw CourseProjectFileWorkerError.unsupportedFile
                }
            }
            guard Self.identity(at: directory) == dirID, Self.identity(at: sourceRoot) == expectedRootIdentity else {
                throw CourseProjectFileWorkerError.verificationFailed
            }
        }
        try walk(sourceRoot)
        guard foundSharedPaths == Set(sharedByCoursePath.keys) else { throw CourseProjectFileWorkerError.verificationFailed }
        return sourceStamps
    }

    nonisolated private static func verifyStagedTreeStamps(relativeTo rootFD: Int32, expected: [String: PortableExportStagedStamp]) throws {
        var observed: [String: PortableExportStagedStamp] = [:]
        observed.reserveCapacity(expected.count)
        try walkDirectoryFD(rootFD, includeHidden: true) { path, _, _, stat, isDir in
            let id = identity(from: stat)
            observed[path] = isDir ? .directory(id) : .regularFile(FileStatStamp(stat: stat, identity: id))
        }
        guard observed == expected else { throw CourseProjectFileWorkerError.verificationFailed }
    }

    nonisolated private static func visibleTreeSHA256(from entries: [String: PortableExportDigestEntry]) throws -> String {
        let sorted = entries.keys.sorted().compactMap { path in
            path.split(separator: "/").allSatisfy { !$0.hasPrefix(".") } ? entries[path] : nil
        }
        return snapshot(of: try encodeSortedJSON(sorted)).sha256
    }

    private func strictPortableExportRelativePath(of child: URL, inside root: URL) -> String? {
        let rootParts = root.standardizedFileURL.pathComponents, childParts = child.standardizedFileURL.pathComponents
        guard childParts.count > rootParts.count, childParts.prefix(rootParts.count).elementsEqual(rootParts) else { return nil }
        let suffix = childParts.dropFirst(rootParts.count)
        guard suffix.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else { return nil }
        return suffix.joined(separator: "/")
    }

    func snapshot(at url: URL) throws -> CourseFileSnapshot { try Self.snapshotFile(at: url) }
    func snapshot(of data: Data) -> CourseFileSnapshot { Self.snapshot(of: data) }
    func metadata(at url: URL) throws -> CourseFileSourceInfo { try validatedRegularSource(url) }
    func prepareHTMLImport(at url: URL) throws -> Data? { try HTMLResourceImport.dataIfHTML(at: url) }

    func snapshotWithThreadEvidence(at url: URL) throws -> (snapshot: CourseFileSnapshot, ranOnMainThread: Bool) {
        (try Self.snapshotFile(at: url), Thread.isMainThread)
    }

    func adoptionSnapshot(at rootURL: URL, expectedRootIdentity: ImportedFileIdentity) throws -> CoursePortableAdoptionSnapshot {
        try Self.portableAdoptionSnapshot(at: rootURL, expectedRootIdentity: expectedRootIdentity)
    }

    func normalizePortableCourseManifest(with data: Data, at url: URL, expectedDirectoryIdentity: ImportedFileIdentity, expectedPreviousData: Data) throws {
        try Self.replaceCourseManifest(with: data, at: url, expectedDirectoryIdentity: expectedDirectoryIdentity, expectedPreviousData: expectedPreviousData)
    }

    nonisolated static func snapshotFile(at url: URL) throws -> CourseFileSnapshot {
        let fd = try openURL(url, flags: O_RDONLY | O_CLOEXEC)
        defer { Darwin.close(fd) }
        return try withStreamBuffer { try streamTransfer(from: fd, to: nil, buffer: $0) }
    }

    func validatedRegularSource(_ rawURL: URL) throws -> CourseFileSourceInfo {
        try Self.checkedRegularSource(rawURL)
    }

    nonisolated private static func checkedRegularSource(_ rawURL: URL) throws -> CourseFileSourceInfo {
        guard rawURL.isFileURL else { throw CourseProjectFileWorkerError.unsafePath }
        let source = rawURL.standardizedFileURL, resolved = source.resolvingSymlinksInPath().standardizedFileURL
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true,
              CourseProjectPathPolicy.isSame(source, resolved), let identity = Self.identity(at: resolved) else {
            throw CourseProjectFileWorkerError.unsafePath
        }
        return CourseFileSourceInfo(
            url: resolved, identity: identity, byteCount: UInt64(max(0, values.fileSize ?? 0)),
            modificationTimeNanoseconds: Self.nanoseconds(values.contentModificationDate)
        )
    }

    func stableMetadata(at url: URL, expectedIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot) throws -> CourseFileSourceInfo {
        let result = try validatedRegularSource(url)
        guard result.identity == expectedIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        _ = try stableSnapshot(at: url, expectedIdentity: expectedIdentity, expectedSnapshot: expectedSnapshot)
        return result
    }

    func stableSnapshot(at url: URL, expectedIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot? = nil) throws -> CourseFileSnapshot {
        guard Self.identity(at: url) == expectedIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        let result = try snapshot(at: url)
        guard Self.identity(at: url) == expectedIdentity, expectedSnapshot.map({ $0 == result }) ?? true else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return result
    }

    func readMarkdown(at url: URL, expectedIdentity: ImportedFileIdentity) throws -> CourseMarkdownReadResult {
        try Task.checkCancellation()
        let ranOnMainThread = Thread.isMainThread
        let source = try validatedRegularSource(url)
        guard source.identity == expectedIdentity, ["md", "markdown"].contains(source.url.pathExtension.lowercased()) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        let data = try Self.readBoundedRegularFile(at: source.url, maximumByteCount: Self.markdownMaximumByteCount)
        try Task.checkCancellation()
        guard let markdown = String(data: data, encoding: .utf8), Self.identity(at: source.url) == expectedIdentity else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        let metadata = try validatedRegularSource(source.url)
        guard metadata.identity == expectedIdentity, metadata.byteCount == UInt64(data.count) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        let docID = (try source.url.resourceValues(forKeys: [.documentIdentifierKey])).documentIdentifier.flatMap { $0 >= 0 ? UInt64($0) : nil }
        return CourseMarkdownReadResult(markdown: markdown, snapshot: Self.snapshot(of: data), metadata: metadata, documentIdentifier: docID, ranOnMainThread: ranOnMainThread)
    }

    private static let noteImagePaths = [
        try! NSRegularExpression(pattern: #"!\[\[([^\]|\r\n]+?)(?:\\?\|[^\]\r\n]*)?\]\]"#),
        try! NSRegularExpression(pattern: #"!\[(?:[^\[\]\\]|\\.|\[[^\]\r\n]*\])*\]\(\s*(?:<([^>\r\n]+)>|((?:\([^\s()]*\)|[^\s)])+)(?=\s|\)))"#),
        try! NSRegularExpression(pattern: #"(?i)<img(?=\s)(?:"[^"]*"|'[^']*'|[^"'<>])*?\ssrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>]+))"#)
    ]

    // Keep the source images. A second notebook may still refer to the same file.
    func movedNoteData(at source: URL, snapshot: CourseFileSnapshot, to directory: URL, workspace: URL) throws -> Data? {
        let bytes = try Self.readBoundedRegularFile(at: source, maximumByteCount: Int(snapshot.byteCount))
        guard Self.snapshot(of: bytes) == snapshot, let markdown = String(data: bytes, encoding: .utf8) else {
            throw CourseOwnedFileError.sourceIdentityChanged
        }
        let result = try relocatingImages(in: markdown, from: source.deletingLastPathComponent(), to: directory, workspace: workspace)
        return result == markdown ? nil : Data(result.utf8)
    }

    func relocatingImages(in markdown: String, from base: URL?, to directory: URL, workspace: URL) throws -> String {
        guard markdown.contains("![") || markdown.range(of: "<img", options: .caseInsensitive) != nil else { return markdown }
        let full = NSRange(markdown.startIndex..., in: markdown)
        let ranges = Self.noteImagePaths.flatMap { pattern in
            pattern.matches(in: markdown, range: full).compactMap { match in
                (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: markdown) }.first
            }
        }.sorted { $0.lowerBound < $1.lowerBound }
        let assets = directory.appendingPathComponent(".weibei-assets", isDirectory: true)
        let global = workspace.appendingPathComponent("Files/Attachments", isDirectory: true)
        var copies = [URL: String]()
        var result = "", cursor = markdown.startIndex
        for range in ranges where range.lowerBound >= cursor {
            let raw = String(markdown[range]).trimmingCharacters(in: .whitespaces)
            var path = String(raw.prefix { $0 != "?" })
            if let hash = path.firstIndex(of: "#"), MarkdownAttachmentStore.isSupportedImageExtension((String(path[..<hash]) as NSString).pathExtension) {
                path.removeSubrange(hash...)
            }
            let suffix = String(raw.dropFirst(path.count))
            let decoded = (path.removingPercentEncoding ?? path).replacingOccurrences(of: "&amp;", with: "&")
            let parts = decoded.dropFirst(decoded.hasPrefix("./") ? 2 : 0).components(separatedBy: "/")
            guard let name = parts.last, !name.isEmpty, !name.contains("\0"),
                  MarkdownAttachmentStore.isSupportedImageExtension((name as NSString).pathExtension) else { continue }
            let source: URL
            switch Array(parts.dropLast()) {
            case [".weibei-assets"]:
                guard let base else { continue }
                source = base.appendingPathComponent(".weibei-assets").appendingPathComponent(name)
            case ["Attachments"], ["Files", "Attachments"]:
                let sibling = base?.appendingPathComponent(decoded)
                if let sibling, fileManager.fileExists(atPath: sibling.path) { source = sibling }
                else { source = global.appendingPathComponent(name) }
            default: continue
            }

            if copies[source] == nil {
                let info = try validatedRegularSource(source)
                let expected = try stableSnapshot(at: source, expectedIdentity: info.identity)
                let folder = try ensureRealDirectory(assets, inside: directory)
                var target = folder.appendingPathComponent(name)
                if fileManager.fileExists(atPath: target.path) {
                    let existing = try validatedRegularSource(target)
                    if try stableSnapshot(at: target, expectedIdentity: existing.identity) != expected {
                        target = ImportFileCopy.uniqueCopyURL(in: folder, preferred: target)
                    }
                }
                if !fileManager.fileExists(atPath: target.path) {
                    _ = try copyAndVerify(from: source, generatedData: nil, to: target, expectedSnapshot: expected)
                }
                let placed = try validatedRegularSource(target)
                _ = try stableSnapshot(at: target, expectedIdentity: placed.identity, expectedSnapshot: expected)
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
                guard let escaped = target.lastPathComponent.addingPercentEncoding(withAllowedCharacters: allowed) else {
                    throw CourseOwnedFileError.unsafeCoursePath
                }
                copies[source] = ".weibei-assets/" + escaped
            }
            guard let local = copies[source] else { throw CourseOwnedFileError.verificationFailed }
            result += markdown[cursor..<range.lowerBound] + local + suffix
            cursor = range.upperBound
        }
        return result + markdown[cursor...]
    }

    func copyAndVerify(from source: URL?, generatedData: Data?, to destination: URL, expectedSnapshot: CourseFileSnapshot) throws -> ImportedFileIdentity {
        if let generatedData {
            guard Self.snapshot(of: generatedData) == expectedSnapshot else { throw CourseProjectFileWorkerError.verificationFailed }
            return try Self.writeExclusiveRegularURL(generatedData, to: destination).identity
        }
        guard let source else { throw CourseProjectFileWorkerError.verificationFailed }
        let copied = try Self.withStreamBuffer { try Self.copyRegularURL(from: source, to: destination, buffer: $0) }
        guard copied.snapshot == expectedSnapshot else {
            try? fileManager.removeItem(at: destination)
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return copied.destStamp.identity
    }

    func copyImportedFilePreservingOriginal(
        from rawSourceURL: URL, into rawDestinationDirectory: URL,
        libraryRoot rawLibraryRoot: URL, expectedLibraryRootIdentity: ImportedFileIdentity
    ) throws -> URL {
        let source = try validatedRegularSource(rawSourceURL)
        let standardizedLibraryRoot = rawLibraryRoot.standardizedFileURL
        let libraryRoot = try CourseProjectPathPolicy.existingDirectory(standardizedLibraryRoot)
        func checkLibraryRoot() throws {
            guard Self.identity(at: libraryRoot) == expectedLibraryRootIdentity else { throw CourseProjectFileWorkerError.unsafePath }
        }
        guard CourseProjectPathPolicy.isSame(standardizedLibraryRoot, libraryRoot) else { throw CourseProjectFileWorkerError.unsafePath }
        try checkLibraryRoot()
        let destinationDirectory = try ensureRealDirectory(rawDestinationDirectory, inside: libraryRoot)
        guard let destinationDirID = Self.identity(at: destinationDirectory) else { throw CourseProjectFileWorkerError.unsafePath }
        try checkLibraryRoot()

        let preparedHTML = try prepareHTMLImport(at: source.url)
        let preferredURL = destinationDirectory.appendingPathComponent(source.url.lastPathComponent)
        var verifiedSourceSnapshot: CourseFileSnapshot?
        let targetURL: URL
        if !fileManager.fileExists(atPath: preferredURL.path) {
            targetURL = preferredURL
        } else {
            let existingSource = try validatedRegularSource(preferredURL)
            if existingSource.byteCount == (preparedHTML.map { UInt64($0.count) } ?? source.byteCount) {
                let payloadSnapshot: CourseFileSnapshot
                if let preparedHTML {
                    payloadSnapshot = Self.snapshot(of: preparedHTML)
                } else {
                    let srcSnap = try stableSnapshot(at: source.url, expectedIdentity: source.identity)
                    verifiedSourceSnapshot = srcSnap
                    payloadSnapshot = srcSnap
                }
                if try stableSnapshot(at: preferredURL, expectedIdentity: existingSource.identity) == payloadSnapshot {
                    let currentDirectory = try ensureRealDirectory(rawDestinationDirectory, inside: libraryRoot)
                    guard Self.identity(at: source.url) == source.identity,
                          CourseProjectPathPolicy.isSame(currentDirectory, destinationDirectory),
                          Self.identity(at: currentDirectory) == destinationDirID,
                          Self.identity(at: existingSource.url) == existingSource.identity else { throw CourseProjectFileWorkerError.unsafePath }
                    try checkLibraryRoot()
                    return existingSource.url
                }
            }
            targetURL = ImportFileCopy.uniqueCopyURL(in: destinationDirectory, preferred: preferredURL)
        }

        let rawStaging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destinationDirectory, create: true)
        defer { try? fileManager.removeItem(at: rawStaging) }
        let stagingDir = try verifiedRealDirectory(rawStaging)
        guard Self.identity(at: stagingDir)?.volumeID == destinationDirID.volumeID else { throw CourseProjectFileWorkerError.unsafePath }

        let payloadURL = stagingDir.appendingPathComponent("payload")
        let stagedStamp: FileStatStamp
        if let preparedHTML {
            stagedStamp = try Self.writeExclusiveRegularURL(preparedHTML, to: payloadURL)
            guard Self.identity(at: source.url) == source.identity else { throw CourseProjectFileWorkerError.verificationFailed }
        } else {
            let copied = try Self.withStreamBuffer {
                try Self.copyRegularURL(from: source.url, expectedSourceIdentity: source.identity, to: payloadURL, buffer: $0)
            }
            if let verifiedSourceSnapshot, copied.snapshot != verifiedSourceSnapshot { throw CourseProjectFileWorkerError.verificationFailed }
            stagedStamp = copied.destStamp
        }
        try checkLibraryRoot()

        try validateDestination(targetURL, courseRoot: libraryRoot, destinationDirectory: destinationDirectory, expectedDestinationIdentity: destinationDirID, mustExist: false)
        let placedID = try Self.renameWithoutReplacementAnchored(
            from: payloadURL, to: targetURL, expectedSourceIdentity: stagedStamp.identity,
            expectedDestinationDirectoryIdentity: destinationDirID, beforeRename: {}
        )
        try validateDestination(targetURL, courseRoot: libraryRoot, destinationDirectory: destinationDirectory, expectedDestinationIdentity: destinationDirID, mustExist: true)
        guard placedID == stagedStamp.identity, let finalStat = Self.lstatEntry(at: targetURL), Self.isRegular(finalStat) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        let finalStamp = FileStatStamp(stat: finalStat, identity: Self.identity(from: finalStat))
        guard finalStamp.identity == stagedStamp.identity, finalStamp.byteCount == stagedStamp.byteCount,
              finalStamp.mtimeNsec == stagedStamp.mtimeNsec,
              Self.identity(at: libraryRoot) == expectedLibraryRootIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        return targetURL
    }

    nonisolated static func writePortableState(
        _ data: Data, to url: URL, expectedDirectoryIdentity: ImportedFileIdentity,
        expectedPreviousData: Data?, beforeCommit: () throws -> Void
    ) throws {
        guard data.count <= portableStateMaximumByteCount else { throw CourseProjectFileWorkerError.fileTooLarge }
        guard url.lastPathComponent == "course-state.json" else { throw CourseProjectFileWorkerError.unsafePath }
        try withAnchoredDirectory(url.deletingLastPathComponent(), expectedIdentity: expectedDirectoryIdentity) { dirFD in
            try compareAndSwapPortableStateData(data, expectedPreviousData: expectedPreviousData, named: url.lastPathComponent, relativeTo: dirFD, beforeCommit: beforeCommit)
        }
    }

    nonisolated static func readPortableState(at url: URL, expectedDirectoryIdentity: ImportedFileIdentity) throws -> Data {
        guard url.lastPathComponent == "course-state.json" else { throw CourseProjectFileWorkerError.unsafePath }
        return try withAnchoredDirectory(url.deletingLastPathComponent(), expectedIdentity: expectedDirectoryIdentity) {
            try readRequiredRegularFile(named: url.lastPathComponent, relativeTo: $0, maximumByteCount: portableStateMaximumByteCount)
        }
    }

    nonisolated static func readBoundedRegularFile(at url: URL, maximumByteCount: Int) throws -> Data {
        let dir = url.deletingLastPathComponent()
        guard maximumByteCount >= 0, let dirID = identity(at: dir) else { throw CourseProjectFileWorkerError.unsafePath }
        return try withAnchoredDirectory(dir, expectedIdentity: dirID) {
            try readRequiredRegularFile(named: url.lastPathComponent, relativeTo: $0, maximumByteCount: maximumByteCount)
        }
    }

    nonisolated static func readBoundedRegularFile(at url: URL, inside root: URL, maximumByteCount: Int) throws -> Data {
        guard maximumByteCount >= 0, let relativePath = CourseProjectPathPolicy.relativePath(of: url, inside: root),
              let rootID = identity(at: root) else { throw CourseProjectFileWorkerError.unsafePath }
        return try withAnchoredDirectory(root, expectedIdentity: rootID) { rootFD in
            try withRelativeParentFD(for: relativePath, rootDescriptor: rootFD) { parentFD, name in
                try readRequiredRegularFile(named: name, relativeTo: parentFD, maximumByteCount: maximumByteCount)
            }
        }
    }

    nonisolated static func restorePortableState(
        at url: URL, previousData: Data?, attemptedData: Data, expectedDirectoryIdentity: ImportedFileIdentity
    ) throws {
        guard url.lastPathComponent == "course-state.json" else { throw CourseProjectFileWorkerError.unsafePath }
        let directory = url.deletingLastPathComponent(), name = url.lastPathComponent
        try withAnchoredDirectory(directory, expectedIdentity: expectedDirectoryIdentity) { dirFD in
            guard let previousData else {
                if try readRegularFile(named: name, relativeTo: dirFD, maximumByteCount: portableStateMaximumByteCount) == nil { return }
                try removePortableStateIfMatching(attemptedData, named: name, relativeTo: dirFD)
                guard Darwin.fsync(dirFD) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
                return
            }
            let currentData: Data?
            let unreadable: Bool
            do {
                currentData = try readRegularFile(named: name, relativeTo: dirFD, maximumByteCount: portableStateMaximumByteCount)
                unreadable = false
            } catch {
                currentData = nil
                unreadable = true
            }
            if !unreadable, currentData == previousData { return }
            if !unreadable, currentData == attemptedData {
                try compareAndSwapPortableStateData(previousData, expectedPreviousData: attemptedData, named: name, relativeTo: dirFD, beforeCommit: {})
            } else {
                _ = try writeExclusiveData(attemptedData, named: "course-state-conflict-\(UUID().uuidString.lowercased()).json", relativeTo: dirFD)
                guard Darwin.fsync(dirFD) == 0, identity(at: directory) == expectedDirectoryIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
                let quarantine = "course-state-rejected-\(UUID().uuidString.lowercased()).json"
                if renameAt(dirFD, name, dirFD, quarantine, flags: UInt32(RENAME_EXCL)) != 0, errno != ENOENT { throw CourseProjectFileWorkerError.verificationFailed }
                guard Darwin.fsync(dirFD) == 0, identity(at: directory) == expectedDirectoryIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
                try compareAndSwapPortableStateData(previousData, expectedPreviousData: nil, named: name, relativeTo: dirFD, beforeCommit: {})
            }
        }
    }

    func placeWithoutReplacement(
        from source: URL, to destination: URL, courseRoot: URL, destinationDirectory: URL,
        expectedDestinationIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot, beforeRename: () throws -> Void = {}
    ) throws -> ImportedFileIdentity {
        try validateDestination(destination, courseRoot: courseRoot, destinationDirectory: destinationDirectory, expectedDestinationIdentity: expectedDestinationIdentity, mustExist: false)
        guard let sourceID = Self.identity(at: source) else { throw CourseProjectFileWorkerError.verificationFailed }
        let identity = try Self.renameWithoutReplacementAnchored(
            from: source, to: destination, expectedSourceIdentity: sourceID,
            expectedDestinationDirectoryIdentity: expectedDestinationIdentity, beforeRename: beforeRename
        )
        try validateDestination(destination, courseRoot: courseRoot, destinationDirectory: destinationDirectory, expectedDestinationIdentity: expectedDestinationIdentity, mustExist: true)
        guard Self.identity(at: destination) == identity,
              try stableSnapshot(at: destination, expectedIdentity: identity, expectedSnapshot: expectedSnapshot) == expectedSnapshot else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return identity
    }

    func isolateWithoutReplacement(from source: URL, to destination: URL) -> Bool {
        Self.renameWithoutReplacement(from: source, to: destination)
    }

    func isolateVerifiedReplacement(
        from source: URL, to destination: URL, expectedSourceIdentity: ImportedFileIdentity,
        expectedSourceDirectoryIdentity: ImportedFileIdentity, expectedDestinationDirectoryIdentity: ImportedFileIdentity
    ) throws {
        _ = try Self.renameWithoutReplacementAnchored(
            from: source, to: destination, expectedSourceIdentity: expectedSourceIdentity,
            expectedSourceDirectoryIdentity: expectedSourceDirectoryIdentity,
            expectedDestinationDirectoryIdentity: expectedDestinationDirectoryIdentity, beforeRename: {}
        )
    }

    func isolateAndRemoveVerifiedFile(
        at originalURL: URL, quarantineURL: URL, expectedIdentity: ImportedFileIdentity,
        expectedSnapshot: CourseFileSnapshot, remover: @Sendable (URL) throws -> Void
    ) -> CourseFileRemovalOutcome {
        guard fileManager.fileExists(atPath: originalURL.path) else {
            return fileManager.fileExists(atPath: quarantineURL.path) ? .quarantined(quarantineURL) : .removed
        }
        guard !fileManager.fileExists(atPath: quarantineURL.path),
              Self.renameWithoutReplacement(from: originalURL, to: quarantineURL) else {
            return fileManager.fileExists(atPath: quarantineURL.path) ? .quarantined(quarantineURL) : .restored
        }
        guard (try? stableSnapshot(at: quarantineURL, expectedIdentity: expectedIdentity, expectedSnapshot: expectedSnapshot)) != nil else {
            return restoreIsolatedFile(from: quarantineURL, to: originalURL)
        }
        _ = try? remover(quarantineURL)
        return fileManager.fileExists(atPath: quarantineURL.path) ? restoreIsolatedFile(from: quarantineURL, to: originalURL) : .removed
    }

    func restoreIsolatedFile(from quarantineURL: URL, to originalURL: URL) -> CourseFileRemovalOutcome {
        guard fileManager.fileExists(atPath: quarantineURL.path), !fileManager.fileExists(atPath: originalURL.path),
              Self.renameWithoutReplacement(from: quarantineURL, to: originalURL) else { return .quarantined(quarantineURL) }
        return .restored
    }

    private func trashItemOrSelfCheckMove(at url: URL, selfCheckDestination: URL, createParent: Bool) throws -> URL {
        if WeiBeiSafetyTestMode.isEnabled {
            if createParent { try fileManager.createDirectory(at: selfCheckDestination.deletingLastPathComponent(), withIntermediateDirectories: true) }
            guard !createParent || !fileManager.fileExists(atPath: selfCheckDestination.path),
                  Self.renameWithoutReplacement(from: url, to: selfCheckDestination) else { throw Self.posixError() }
            return selfCheckDestination
        }
        var resultingURL: NSURL?
        try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
        guard let resultingURL else { throw CourseProjectFileWorkerError.verificationFailed }
        return (resultingURL as URL).standardizedFileURL
    }

    func moveReplacedFileToTrash(at url: URL, selfCheckDestination: URL) throws -> URL {
        try trashItemOrSelfCheckMove(at: url, selfCheckDestination: selfCheckDestination, createParent: false)
    }

    func isolateCourseRootForTrash(
        at rawRoot: URL, expectedIdentity: ImportedFileIdentity, expectedCourseID: UUID,
        transactionID: UUID, beforeIsolation: () throws -> Void = {}
    ) throws -> CourseRootTrashIsolation {
        let root = try CourseProjectPathPolicy.existingDirectory(rawRoot)
        guard CourseProjectPathPolicy.isSame(rawRoot, root), Self.identity(at: root) == expectedIdentity else { throw CourseProjectFileWorkerError.unsafePath }
        _ = try verifiedRealDirectory(root.appendingPathComponent(".weibei", isDirectory: true), inside: root)
        guard Self.hasVerifiedCourseManifest(at: root, expectedIdentity: expectedIdentity, expectedCourseID: expectedCourseID) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }

        let txDir = root.deletingLastPathComponent().appendingPathComponent(".weibei-course-removal-\(transactionID.uuidString.lowercased())", isDirectory: true)
        guard !fileManager.fileExists(atPath: txDir.path) else { throw CourseProjectFileWorkerError.targetExists }
        try fileManager.createDirectory(at: txDir, withIntermediateDirectories: false)
        guard let txDirID = Self.identity(at: txDir), CourseProjectPathPolicy.isSame(txDir, txDir.resolvingSymlinksInPath()) else {
            throw CourseProjectFileWorkerError.unsafePath
        }
        let isolatedRoot = txDir.appendingPathComponent(root.lastPathComponent, isDirectory: true)
        do {
            _ = try Self.renameWithoutReplacementAnchored(
                from: root, to: isolatedRoot, expectedSourceIdentity: expectedIdentity,
                expectedDestinationDirectoryIdentity: txDirID, beforeRename: beforeIsolation
            )
            guard Self.hasVerifiedCourseManifest(at: isolatedRoot, expectedIdentity: expectedIdentity, expectedCourseID: expectedCourseID) else {
                throw CourseProjectFileWorkerError.verificationFailed
            }
            return CourseRootTrashIsolation(
                originalURL: root, transactionDirectory: txDir, transactionDirectoryIdentity: txDirID,
                isolatedURL: isolatedRoot, identity: expectedIdentity
            )
        } catch {
            if Self.identity(at: isolatedRoot) == expectedIdentity, !fileManager.fileExists(atPath: root.path) {
                _ = Self.renameWithoutReplacement(from: isolatedRoot, to: root)
            }
            if !fileManager.fileExists(atPath: isolatedRoot.path) { removeEmptyDirectory(txDir, expectedIdentity: txDirID) }
            throw error
        }
    }

    /// S3：隔离后后续步骤失败时，把课程根尽力还原到原路径并清掉空事务目录。
    func restoreCourseRootTrashIsolation(_ isolation: CourseRootTrashIsolation) {
        if Self.identity(at: isolation.isolatedURL) == isolation.identity, Self.identity(at: isolation.originalURL) != isolation.identity {
            _ = Self.renameWithoutReplacement(from: isolation.isolatedURL, to: isolation.originalURL)
        }
        if !fileManager.fileExists(atPath: isolation.isolatedURL.path) {
            removeEmptyDirectory(isolation.transactionDirectory, expectedIdentity: isolation.transactionDirectoryIdentity)
        }
    }

    func moveIsolatedCourseRootToTrash(_ isolation: CourseRootTrashIsolation, expectedCourseID: UUID, selfCheckDestination: URL) throws -> URL {
        let isolatedRoot = try CourseProjectPathPolicy.existingDirectory(isolation.isolatedURL)
        guard CourseProjectPathPolicy.isSame(isolatedRoot, isolation.isolatedURL),
              Self.hasVerifiedCourseManifest(at: isolatedRoot, expectedIdentity: isolation.identity, expectedCourseID: expectedCourseID) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        let movedRoot = try trashItemOrSelfCheckMove(at: isolatedRoot, selfCheckDestination: selfCheckDestination, createParent: true)
        guard Self.identity(at: isolation.originalURL) != isolation.identity, Self.identity(at: movedRoot) == isolation.identity else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        removeEmptyDirectory(isolation.transactionDirectory, expectedIdentity: isolation.transactionDirectoryIdentity)
        return movedRoot
    }

    private func removeEmptyDirectory(_ url: URL, expectedIdentity: ImportedFileIdentity) {
        guard Self.identity(at: url) == expectedIdentity else { return }
        _ = url.withUnsafeFileSystemRepresentation { $0.map { Darwin.rmdir($0) } ?? -1 }
    }

    func reserveRollbackFile(at url: URL) throws -> ImportedFileIdentity {
        let fd = try Self.openURL(url, flags: O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode: S_IRUSR | S_IWUSR)
        guard Darwin.close(fd) == 0, let identity = Self.identity(at: url) else {
            try? fileManager.removeItem(at: url)
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return identity
    }

    func fillReservedRollbackFile(from source: URL, to destination: URL, expectedDestinationIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot) throws {
        guard Self.identity(at: destination) == expectedDestinationIdentity, !Self.isSymbolicLink(at: destination) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        let srcFD = try Self.openURL(source, flags: O_RDONLY | O_CLOEXEC)
        defer { Darwin.close(srcFD) }
        let dstFD = try Self.openURL(destination, flags: O_WRONLY | O_TRUNC | O_CLOEXEC | O_NOFOLLOW)
        defer { Darwin.close(dstFD) }
        guard Self.identity(ofOpenDescriptor: dstFD) == expectedDestinationIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        let copiedSnap = try Self.withStreamBuffer { try Self.streamTransfer(from: srcFD, to: dstFD, buffer: $0) }
        guard Darwin.fsync(dstFD) == 0, copiedSnap == expectedSnapshot,
              Self.identity(at: destination) == expectedDestinationIdentity,
              try snapshot(at: destination) == expectedSnapshot,
              Self.identity(at: destination) == expectedDestinationIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
    }

    func removeVerifiedFile(at url: URL, expectedIdentity: ImportedFileIdentity, expectedSnapshot: CourseFileSnapshot, beforeRemoval: () throws -> Void = {}) throws {
        _ = try stableSnapshot(at: url, expectedIdentity: expectedIdentity, expectedSnapshot: expectedSnapshot)
        try beforeRemoval()
        let quarantineURL = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).weibei-remove-\(UUID().uuidString.lowercased())")
        let outcome = isolateAndRemoveVerifiedFile(
            at: url, quarantineURL: quarantineURL, expectedIdentity: expectedIdentity,
            expectedSnapshot: expectedSnapshot, remover: { try FileManager.default.removeItem(at: $0) }
        )
        guard case .removed = outcome else { throw CourseProjectFileWorkerError.verificationFailed }
    }

    func finishSelfCheckTrash(at url: URL) throws {
        if WeiBeiSafetyTestMode.isEnabled { try fileManager.removeItem(at: url) }
    }

    private static func matchesResolvedSymbolicLink(at linkURL: URL, destinationURL: URL, expectedIdentity: ImportedFileIdentity? = nil) -> ImportedFileIdentity? {
        guard isSymbolicLink(at: linkURL), let id = identity(at: linkURL),
              expectedIdentity.map({ id == $0 }) ?? true,
              CourseProjectPathPolicy.isSame(linkURL.resolvingSymlinksInPath(), destinationURL.resolvingSymlinksInPath()) else { return nil }
        return id
    }

    func prepareSymbolicLink(at preparedURL: URL, destinationURL: URL) throws -> ImportedFileIdentity {
        guard !fileManager.fileExists(atPath: preparedURL.path) else { throw CourseProjectFileWorkerError.targetExists }
        try fileManager.createSymbolicLink(at: preparedURL, withDestinationURL: destinationURL)
        guard let identity = Self.matchesResolvedSymbolicLink(at: preparedURL, destinationURL: destinationURL) else {
            try? fileManager.removeItem(at: preparedURL)
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return identity
    }

    func placePreparedSymbolicLink(from preparedURL: URL, to linkURL: URL, destinationURL: URL, allowedRoot: URL, expectedIdentity: ImportedFileIdentity) throws {
        let parent = linkURL.deletingLastPathComponent()
        let canonicalRoot = try CourseProjectPathPolicy.existingDirectory(allowedRoot)
        let canonicalParent = try CourseProjectPathPolicy.existingDirectory(parent)
        guard let parentID = Self.identity(at: canonicalParent),
              CourseProjectPathPolicy.isSame(parent, canonicalParent),
              CourseProjectPathPolicy.contains(canonicalRoot, canonicalParent, includingRoot: false),
              Self.matchesResolvedSymbolicLink(at: preparedURL, destinationURL: destinationURL, expectedIdentity: expectedIdentity) != nil,
              !fileManager.fileExists(atPath: linkURL.path) else { throw CourseProjectFileWorkerError.verificationFailed }
        let placedID = try Self.renameWithoutReplacementAnchored(
            from: preparedURL, to: linkURL, expectedSourceIdentity: expectedIdentity,
            expectedDestinationDirectoryIdentity: parentID, beforeRename: {}
        )
        guard placedID == expectedIdentity,
              Self.matchesResolvedSymbolicLink(at: linkURL, destinationURL: destinationURL, expectedIdentity: expectedIdentity) != nil else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
    }

    func isolateSymbolicLinkIfMatching(at linkURL: URL, to quarantineURL: URL, destinationURL: URL, expectedIdentity: ImportedFileIdentity?) throws -> ImportedFileIdentity {
        guard Self.identity(at: quarantineURL) == nil, Self.renameWithoutReplacement(from: linkURL, to: quarantineURL) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        guard Self.isSymbolicLink(at: quarantineURL), let isolatedID = Self.identity(at: quarantineURL),
              expectedIdentity.map({ isolatedID == $0 }) ?? true,
              Self.symbolicLink(at: quarantineURL, pointsTo: destinationURL) else {
            _ = Self.renameWithoutReplacement(from: quarantineURL, to: linkURL)
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return isolatedID
    }

    func isolateAndRemoveSymbolicLinkIfMatching(at linkURL: URL, quarantineURL: URL, destinationURL: URL, expectedIdentity: ImportedFileIdentity?) -> Bool {
        do {
            _ = try isolateSymbolicLinkIfMatching(at: linkURL, to: quarantineURL, destinationURL: destinationURL, expectedIdentity: expectedIdentity)
            try fileManager.removeItem(at: quarantineURL)
            return Self.identity(at: quarantineURL) == nil
        } catch { return false }
    }

    private func enumerateCourseTree(
        at canonicalRoot: URL, keys: [URLResourceKey], options: FileManager.DirectoryEnumerationOptions,
        visit: (URL, String, FileManager.DirectoryEnumerator) throws -> Void
    ) throws {
        guard let enumerator = fileManager.enumerator(at: canonicalRoot, includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in false }) else { return }
        for case let rawURL as URL in enumerator {
            guard let relativePath = CourseProjectPathPolicy.relativePath(of: rawURL, inside: canonicalRoot),
                  relativePath != ".weibei", !relativePath.hasPrefix(".weibei/") else {
                enumerator.skipDescendants()
                continue
            }
            try visit(rawURL, relativePath, enumerator)
        }
    }

    func scanCourse(at root: URL) throws -> CourseFileScanSnapshot {
        let canonicalRoot = try CourseProjectPathPolicy.existingDirectory(root)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey, .contentModificationDateKey, .documentIdentifierKey]
        var result: [CourseFileMetadata] = [], ignoredDirs = Set<String>(), visited = Set<String>()
        // 不跳过隐藏文件：iCloud 占位符 `.名字.md.icloud` 是隐藏文件，必须识别为逻辑路径。
        try enumerateCourseTree(at: canonicalRoot, keys: Array(keys), options: [.skipsPackageDescendants]) { rawURL, relativePath, enumerator in
            let icloudName = Self.logicalName(forICloudPlaceholderFileName: rawURL.lastPathComponent)
            if rawURL.lastPathComponent.hasPrefix("."), icloudName == nil {
                if (try? rawURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { enumerator.skipDescendants() }
                return
            }
            let values = try rawURL.resourceValues(forKeys: keys)
            if values.isDirectory == true {
                if Self.ignoresImportDirectory(rawURL) {
                    ignoredDirs.insert(relativePath)
                    enumerator.skipDescendants()
                } else if values.isSymbolicLink == true || values.isAliasFile == true {
                    enumerator.skipDescendants()
                }
                return
            }
            let fileURL: URL, fileValues: URLResourceValues
            if values.isSymbolicLink == true || values.isAliasFile == true {
                fileURL = rawURL.resolvingSymlinksInPath().standardizedFileURL
                guard CourseProjectPathPolicy.contains(canonicalRoot, fileURL, includingRoot: false) else {
                    WeiBeiLog.workspace.notice("scan_skipped_symlink_outside_root")
                    return
                }
                guard let resolved = try? fileURL.resourceValues(forKeys: keys),
                      resolved.isRegularFile == true, resolved.isSymbolicLink != true, resolved.isAliasFile != true else { return }
                fileValues = resolved
            } else {
                guard values.isRegularFile == true else { return }
                fileURL = rawURL.standardizedFileURL
                fileValues = values
            }
            let effectiveName = icloudName ?? fileURL.lastPathComponent
            let effectiveRelativePath: String = {
                guard let icloudName else { return relativePath }
                let dir = (relativePath as NSString).deletingLastPathComponent
                return dir.isEmpty ? icloudName : "\(dir)/\(icloudName)"
            }()
            let ext = URL(fileURLWithPath: effectiveName).pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext), let id = Self.identity(at: fileURL),
                  visited.insert("\(id.volumeID).\(id.fileID).\(effectiveRelativePath)").inserted else { return }
            let isNote = effectiveRelativePath.split(separator: "/", omittingEmptySubsequences: true).first == "笔记" && (ext == "md" || ext == "markdown")
            result.append(Self.makeFileMetadata(url: fileURL, relativePath: effectiveRelativePath, identity: id, values: fileValues, isNote: isNote))
        }
        return Self.buildScanSnapshot(from: result, ignoredDirectoryRelativePaths: ignoredDirs)
    }

    func scanSharedOriginals(at sharedDirectory: URL, isNote: Bool = false) throws -> CourseFileScanSnapshot {
        let canonicalDirectory = try CourseProjectPathPolicy.existingDirectory(sharedDirectory)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey, .contentModificationDateKey, .documentIdentifierKey]
        let entries = try fileManager.contentsOfDirectory(at: canonicalDirectory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var observations: [CourseFileMetadata] = []
        for rawURL in entries {
            let values = try rawURL.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true,
                  Self.supportedExtensions.contains(rawURL.pathExtension.lowercased()),
                  CourseProjectPathPolicy.isSame(rawURL, rawURL.resolvingSymlinksInPath()),
                  let id = Self.identity(at: rawURL) else { continue }
            observations.append(Self.makeFileMetadata(url: rawURL.standardizedFileURL, relativePath: rawURL.lastPathComponent, identity: id, values: values, isNote: isNote))
        }
        return Self.buildScanSnapshot(from: observations)
    }

    private static func makeFileMetadata(
        url: URL, relativePath: String, identity: ImportedFileIdentity, values: URLResourceValues, isNote: Bool
    ) -> CourseFileMetadata {
        CourseFileMetadata(
            url: url, relativePath: relativePath, identity: identity,
            documentIdentifier: values.documentIdentifier.flatMap { $0 >= 0 ? UInt64($0) : nil },
            byteCount: UInt64(max(0, values.fileSize ?? 0)),
            modificationTimeNanoseconds: nanoseconds(values.contentModificationDate), isNote: isNote
        )
    }

    private static func buildScanSnapshot(
        from rawObservations: [CourseFileMetadata], ignoredDirectoryRelativePaths: Set<String> = []
    ) -> CourseFileScanSnapshot {
        let observations = rawObservations.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        var byPath: [String: Int] = [:], byID: [ImportedFileIdentity: [Int]] = [:], byDocID: [UInt64: [Int]] = [:]
        byPath.reserveCapacity(observations.count)
        for (index, obs) in observations.enumerated() {
            byPath[obs.relativePath] = index
            byID[obs.identity, default: []].append(index)
            if let docID = obs.documentIdentifier { byDocID[docID, default: []].append(index) }
        }
        return CourseFileScanSnapshot(
            observations: observations, indexByRelativePath: byPath, indexesByIdentity: byID,
            indexesByDocumentIdentifier: byDocID, ignoredDirectoryRelativePaths: ignoredDirectoryRelativePaths
        )
    }

    struct SharedLinkRepair: Sendable {
        let entry: CourseItemMembership
        let link, root, oldURL, newURL: URL
        let expectedIdentity: ImportedFileIdentity
    }

    func repairSharedLink(_ repair: SharedLinkRepair) -> Result<ImportedFileIdentity, Error> {
        Result { try Self.repairSharedLink(repair) }
    }

    nonisolated static func repairSharedLink(_ repair: SharedLinkRepair) throws -> ImportedFileIdentity {
        let linkURL = repair.link, expectedLinkIdentity = repair.expectedIdentity, fileManager = FileManager.default
        let canonicalRoot = try CourseProjectPathPolicy.existingDirectory(repair.root)
        let canonicalNewShared = try checkedRegularSource(repair.newURL).url
        let linkParent = linkURL.deletingLastPathComponent()
        let canonicalLinkParent = try CourseProjectPathPolicy.existingDirectory(linkParent)
        let canonicalOldShared = Self.canonicalizingParent(repair.oldURL)
        func matchesLink(_ url: URL, identity expected: ImportedFileIdentity, target: URL) -> Bool {
            Self.isSymbolicLink(at: url) && Self.identity(at: url) == expected && Self.symbolicLink(at: url, pointsTo: target)
        }
        guard CourseProjectPathPolicy.contains(canonicalRoot, linkURL, includingRoot: false),
              CourseProjectPathPolicy.isSame(linkParent, canonicalLinkParent),
              CourseProjectPathPolicy.contains(canonicalRoot, canonicalLinkParent, includingRoot: false),
              Self.supportedExtensions.contains(linkURL.pathExtension.lowercased()),
              matchesLink(linkURL, identity: expectedLinkIdentity, target: canonicalOldShared) else { throw CourseProjectFileWorkerError.verificationFailed }
        let temporary = linkParent.appendingPathComponent(".\(linkURL.lastPathComponent).weibei-repair-\(UUID().uuidString.lowercased())")
        try fileManager.createSymbolicLink(at: temporary, withDestinationURL: canonicalNewShared)
        guard let preparedID = Self.identity(at: temporary),
              matchesLink(temporary, identity: preparedID, target: canonicalNewShared),
              Self.isSymbolicLink(at: linkURL), Self.identity(at: linkURL) == expectedLinkIdentity,
              Self.renameSwap(from: temporary, to: linkURL) else {
            try? fileManager.removeItem(at: temporary)
            throw CourseProjectFileWorkerError.verificationFailed
        }
        guard matchesLink(temporary, identity: expectedLinkIdentity, target: canonicalOldShared),
              matchesLink(linkURL, identity: preparedID, target: canonicalNewShared) else {
            _ = Self.renameSwap(from: temporary, to: linkURL)
            throw CourseProjectFileWorkerError.verificationFailed
        }
        try fileManager.removeItem(at: temporary)
        return preparedID
    }

    func scanSharedLinks(at root: URL, sharedDirectory: URL) throws -> [CourseSharedLinkObservation] {
        let canonicalRoot = try CourseProjectPathPolicy.existingDirectory(root)
        guard fileManager.fileExists(atPath: sharedDirectory.path) else { return [] }
        let canonicalSharedDir = try CourseProjectPathPolicy.existingDirectory(sharedDirectory)
        var result: [CourseSharedLinkObservation] = []
        try enumerateCourseTree(at: canonicalRoot, keys: [.isDirectoryKey, .isAliasFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) { rawURL, relativePath, enumerator in
            if (try? rawURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, Self.ignoresImportDirectory(rawURL) {
                enumerator.skipDescendants()
                return
            }
            guard Self.isSymbolicLink(at: rawURL) else { return }
            enumerator.skipDescendants()
            guard Self.supportedExtensions.contains(rawURL.pathExtension.lowercased()), let linkID = Self.identity(at: rawURL) else { return }
            let resolvedTarget = rawURL.resolvingSymlinksInPath().standardizedFileURL
            guard CourseProjectPathPolicy.isSame(resolvedTarget.deletingLastPathComponent(), canonicalSharedDir),
                  let sharedInfo = try? validatedRegularSource(resolvedTarget),
                  Self.matchesResolvedSymbolicLink(at: rawURL, destinationURL: sharedInfo.url, expectedIdentity: linkID) != nil,
                  Self.identity(at: sharedInfo.url) == sharedInfo.identity else { return }
            result.append(CourseSharedLinkObservation(
                url: rawURL.standardizedFileURL, relativePath: relativePath, linkIdentity: linkID,
                sharedURL: sharedInfo.url, sharedIdentity: sharedInfo.identity
            ))
        }
        return result.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    nonisolated static func expandedSupportedFiles(from urls: [URL], markdownOnly: Bool) -> [URL] {
        expandedImportSelection(from: urls, markdownOnly: markdownOnly).supported
    }

    nonisolated static func expandedImportSelection(
        from urls: [URL], markdownOnly: Bool
    ) -> (supported: [URL], unsupportedNames: [String], unavailableSourceURLs: [URL]) {
        let fileManager = FileManager.default
        var seenSupported = Set<String>(), seenUnsupported = Set<String>(), seenUnavailable = Set<String>()
        var supported: [URL] = [], unsupportedNames: [String] = [], unavailableSourceURLs: [URL] = []

        func recordUnavailable(_ url: URL) {
            let std = url.standardizedFileURL
            if seenUnavailable.insert(std.path).inserted { unavailableSourceURLs.append(std) }
        }
        func recordEntry(_ rawURL: URL, displayName: String) {
            if let values = try? rawURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey]) {
                guard values.isRegularFile != false, values.isSymbolicLink != true, values.isAliasFile != true else { return }
            }
            let url = rawURL.standardizedFileURL, ext = rawURL.pathExtension.lowercased()
            if supportedExtensions.contains(ext), !markdownOnly || ext == "md" || ext == "markdown" {
                if seenSupported.insert(url.path).inserted { supported.append(url) }
            } else if seenUnsupported.insert(url.path).inserted {
                unsupportedNames.append(displayName)
            }
        }
        func handleUnavailableMetadata(_ url: URL) {
            if supportedExtensions.contains(url.pathExtension.lowercased()) {
                WeiBeiLog.workspace.info("code=import_metadata_unavailable copy_will_validate_source")
                recordEntry(url, displayName: url.lastPathComponent)
            } else {
                recordUnavailable(url)
            }
        }

        let probeKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey]
        for rawURL in urls {
            guard let rootValues = try? rawURL.resourceValues(forKeys: probeKeys) else {
                handleUnavailableMetadata(rawURL)
                continue
            }
            guard rootValues.isSymbolicLink != true, rootValues.isAliasFile != true else { continue }
            if rootValues.isDirectory != true {
                recordEntry(rawURL, displayName: rawURL.lastPathComponent)
                continue
            }
            guard !ignoresImportDirectory(rawURL) else { continue }
            guard let enumerator = fileManager.enumerator(
                at: rawURL, includingPropertiesForKeys: Array(probeKeys.union([.isRegularFileKey])),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { failedURL, _ in
                    recordUnavailable(failedURL)
                    return true
                }
            ) else {
                recordUnavailable(rawURL)
                continue
            }
            let rootPath = rawURL.standardizedFileURL.path
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: probeKeys) else {
                    handleUnavailableMetadata(fileURL)
                    enumerator.skipDescendants()
                    continue
                }
                if values.isSymbolicLink == true || values.isAliasFile == true || (ignoresImportDirectory(fileURL) && values.isDirectory == true) {
                    enumerator.skipDescendants()
                    continue
                }
                let filePath = fileURL.standardizedFileURL.path
                let rel = filePath.hasPrefix(rootPath + "/") ? String(filePath.dropFirst(rootPath.count + 1)) : fileURL.lastPathComponent
                recordEntry(fileURL, displayName: "\(rawURL.lastPathComponent)/\(rel)")
            }
        }
        return (
            supported.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
            unsupportedNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            unavailableSourceURLs.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        )
    }

    func ensureRealDirectory(_ rawDirectory: URL, inside parent: URL) throws -> URL {
        if !fileManager.fileExists(atPath: rawDirectory.path) { try fileManager.createDirectory(at: rawDirectory, withIntermediateDirectories: false) }
        return try verifiedRealDirectory(rawDirectory, inside: parent)
    }

    private func verifiedRealDirectory(_ raw: URL, inside parent: URL? = nil) throws -> URL {
        let values = try raw.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey])
        let canonical = try CourseProjectPathPolicy.existingDirectory(raw)
        guard values.isDirectory == true, values.isSymbolicLink != true, values.isAliasFile != true,
              CourseProjectPathPolicy.isSame(raw, canonical),
              parent.map({ CourseProjectPathPolicy.contains($0, canonical, includingRoot: false) }) ?? true else {
            throw CourseProjectFileWorkerError.unsafePath
        }
        return canonical
    }

    private func validateDestination(
        _ destination: URL, courseRoot: URL, destinationDirectory: URL, expectedDestinationIdentity: ImportedFileIdentity, mustExist: Bool
    ) throws {
        let canonicalRoot = try CourseProjectPathPolicy.existingDirectory(courseRoot)
        let canonicalDir = try CourseProjectPathPolicy.existingDirectory(destinationDirectory)
        guard Self.identity(at: canonicalDir) == expectedDestinationIdentity,
              CourseProjectPathPolicy.contains(canonicalRoot, canonicalDir, includingRoot: false),
              CourseProjectPathPolicy.contains(canonicalDir, destination, includingRoot: false),
              CourseProjectPathPolicy.contains(canonicalRoot, destination, includingRoot: false) else { throw CourseProjectFileWorkerError.unsafePath }
        if mustExist {
            let resolved = destination.resolvingSymlinksInPath().standardizedFileURL
            guard CourseProjectPathPolicy.isSame(destination, resolved),
                  CourseProjectPathPolicy.contains(canonicalDir, resolved, includingRoot: false),
                  CourseProjectPathPolicy.contains(canonicalRoot, resolved, includingRoot: false) else { throw CourseProjectFileWorkerError.unsafePath }
        } else if fileManager.fileExists(atPath: destination.path) {
            throw CourseProjectFileWorkerError.targetExists
        }
    }

    nonisolated private static func hasVerifiedCourseManifest(at root: URL, expectedIdentity: ImportedFileIdentity, expectedCourseID: UUID) -> Bool {
        guard identity(at: root) == expectedIdentity,
              let data = try? readBoundedRegularFile(at: root.appendingPathComponent(".weibei/course.json"), maximumByteCount: 1_048_576),
              let manifest = try? JSONDecoder().decode(CourseProjectManifest.self, from: data) else { return false }
        return manifest.courseID == expectedCourseID && manifest.schemaVersion == CourseProjectManifest.currentSchemaVersion && identity(at: root) == expectedIdentity
    }

    nonisolated static func identity(at url: URL) -> ImportedFileIdentity? { lstatEntry(at: url).map(identity(from:)) }
    nonisolated static func isSymbolicLink(at url: URL) -> Bool { lstatEntry(at: url).map { ($0.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK) } ?? false }
    nonisolated static func renameWithoutReplacement(from source: URL, to destination: URL) -> Bool { renamexURL(from: source, to: destination, flags: UInt32(RENAME_EXCL)) }
    nonisolated static func renameSwap(from source: URL, to destination: URL) -> Bool { renamexURL(from: source, to: destination, flags: UInt32(RENAME_SWAP)) }

    nonisolated static func entryPresence(at url: URL) -> CourseFileEntryPresence {
        var st = Darwin.stat()
        if url.withUnsafeFileSystemRepresentation({ $0.map { Darwin.lstat($0, &st) == 0 } ?? false }) { return .present(identity(from: st)) }
        guard errno == ENOENT || errno == ENOTDIR else { return .inaccessible }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return lstatEntry(at: placeholder).map { .presentUnmaterialized(identity(from: $0)) } ?? .absent
    }

    /// iCloud 占位符文件名 `.讲义.md.icloud` ⇒ 逻辑名 `讲义.md`；非占位符返回 nil。
    nonisolated static func logicalName(forICloudPlaceholderFileName fileName: String) -> String? {
        guard fileName.hasPrefix("."), fileName.hasSuffix(".icloud") else { return nil }
        let base = fileName.dropFirst().dropLast(".icloud".count)
        return !base.isEmpty && base.contains(".") ? String(base) : nil
    }

    nonisolated private static func renamexURL(from source: URL, to destination: URL, flags: UInt32) -> Bool {
        source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { return false }
                return Darwin.renamex_np(src, dst, flags) == 0
            }
        }
    }

    nonisolated static func symbolicLink(at linkURL: URL, pointsTo destinationURL: URL) -> Bool {
        guard isSymbolicLink(at: linkURL), let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else { return false }
        let rawDest = dest.hasPrefix("/") ? URL(fileURLWithPath: dest).standardizedFileURL : linkURL.deletingLastPathComponent().appendingPathComponent(dest).standardizedFileURL
        return CourseProjectPathPolicy.isSame(canonicalizingParent(rawDest), canonicalizingParent(destinationURL))
    }

    nonisolated private static func canonicalizingParent(_ url: URL) -> URL {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).standardizedFileURL
    }

    nonisolated private static func renameWithoutReplacementAnchored(
        from source: URL, to destination: URL, expectedSourceIdentity: ImportedFileIdentity,
        expectedSourceDirectoryIdentity: ImportedFileIdentity? = nil,
        expectedDestinationDirectoryIdentity: ImportedFileIdentity, beforeRename: () throws -> Void
    ) throws -> ImportedFileIdentity {
        let sourceDir = source.deletingLastPathComponent(), destDir = destination.deletingLastPathComponent()
        guard let sourceDirID = expectedSourceDirectoryIdentity ?? identity(at: sourceDir) else { throw CourseProjectFileWorkerError.verificationFailed }
        let srcFD = try openDirectory(sourceDir, expectedIdentity: sourceDirID)
        defer { Darwin.close(srcFD) }
        let dstFD = try openDirectory(destDir, expectedIdentity: expectedDestinationDirectoryIdentity)
        defer { Darwin.close(dstFD) }
        let srcName = source.lastPathComponent, dstName = destination.lastPathComponent
        guard identity(named: srcName, relativeTo: srcFD) == expectedSourceIdentity,
              identity(named: dstName, relativeTo: dstFD) == nil else { throw CourseProjectFileWorkerError.targetExists }
        try beforeRename()
        guard identity(at: sourceDir) == sourceDirID, identity(at: destDir) == expectedDestinationDirectoryIdentity,
              identity(named: srcName, relativeTo: srcFD) == expectedSourceIdentity,
              identity(named: dstName, relativeTo: dstFD) == nil else { throw CourseProjectFileWorkerError.unsafePath }
        guard renameAt(srcFD, srcName, dstFD, dstName, flags: UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            throw code == EEXIST ? CourseProjectFileWorkerError.targetExists : posixError(code)
        }
        guard let resultID = identity(named: dstName, relativeTo: dstFD), resultID == expectedSourceIdentity else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return resultID
    }

    nonisolated private static func withAnchoredDirectory<T>(_ directory: URL, expectedIdentity: ImportedFileIdentity, _ body: (Int32) throws -> T) throws -> T {
        let dirFD = try openDirectory(directory, expectedIdentity: expectedIdentity)
        defer { Darwin.close(dirFD) }
        let result = try body(dirFD)
        guard identity(at: directory) == expectedIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        return result
    }

    nonisolated private static func openDirectory(_ url: URL, expectedIdentity: ImportedFileIdentity) throws -> Int32 {
        let fd = try openURL(url, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard identity(ofOpenDescriptor: fd) == expectedIdentity else {
            Darwin.close(fd)
            throw CourseProjectFileWorkerError.unsafePath
        }
        return fd
    }

    nonisolated private static func openDirectory(named name: String, relativeTo dirFD: Int32) throws -> Int32 {
        guard isSafeEntryName(name) else { throw CourseProjectFileWorkerError.unsafePath }
        let fd = openAt(dirFD, name, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw posixError() }
        guard let st = fstatFD(fd), isDirectory(st) else {
            Darwin.close(fd)
            throw CourseProjectFileWorkerError.unsafePath
        }
        return fd
    }

    nonisolated private static func openDirectory(atRelativePath relativePath: String, rootDescriptor: Int32) throws -> Int32 {
        let components = try safeRelativePathComponents(relativePath, allowEmpty: true)
        var current = Darwin.dup(rootDescriptor)
        guard current >= 0 else { throw posixError() }
        do {
            for component in components {
                let next = try openDirectory(named: component, relativeTo: current)
                Darwin.close(current)
                current = next
            }
            return current
        } catch {
            Darwin.close(current)
            throw error
        }
    }

    nonisolated private static func withRelativeParentFD<T>(for relativePath: String, rootDescriptor: Int32, _ body: (Int32, String) throws -> T) throws -> T {
        let components = try safeRelativePathComponents(relativePath)
        guard let name = components.last else { throw CourseProjectFileWorkerError.unsafePath }
        let parentFD = try openDirectory(atRelativePath: components.dropLast().joined(separator: "/"), rootDescriptor: rootDescriptor)
        defer { Darwin.close(parentFD) }
        return try body(parentFD, name)
    }

    @discardableResult
    nonisolated private static func createDirectory(named name: String, relativeTo dirFD: Int32) throws -> ImportedFileIdentity {
        guard isSafeEntryName(name) else { throw CourseProjectFileWorkerError.unsafePath }
        guard name.withCString({ Darwin.mkdirat(dirFD, $0, S_IRWXU) }) == 0 else {
            throw errno == EEXIST ? CourseProjectFileWorkerError.targetExists : posixError()
        }
        guard let st = entryStat(named: name, relativeTo: dirFD), isDirectory(st) else { throw CourseProjectFileWorkerError.verificationFailed }
        return identity(from: st)
    }

    @discardableResult
    nonisolated private static func createDirectory(atRelativePath relativePath: String, rootDescriptor: Int32) throws -> ImportedFileIdentity {
        try withRelativeParentFD(for: relativePath, rootDescriptor: rootDescriptor) { try createDirectory(named: $1, relativeTo: $0) }
    }

    nonisolated private static func markPortableExportAbandoned(relativeTo metadataFD: Int32, rootDescriptor: Int32) throws {
        let name = CourseProjectManifest.portableExportAbandonedFileName
        if entryStat(named: name, relativeTo: metadataFD) == nil {
            _ = try writeExclusiveData(Data(#"{"schemaVersion":1}"#.utf8), named: name, relativeTo: metadataFD)
        }
        guard Darwin.fsync(metadataFD) == 0, Darwin.fsync(rootDescriptor) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
    }

    nonisolated private static func safeRelativePathComponents(_ relativePath: String, allowEmpty: Bool = false) throws -> [String] {
        if allowEmpty, relativePath.isEmpty { return [] }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy(isSafeEntryName) else { throw CourseProjectFileWorkerError.unsafePath }
        return components
    }

    nonisolated private static func isSafeEntryName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    nonisolated private static func copyRegularFDs(
        from srcFD: Int32, expectedSourceIdentity: ImportedFileIdentity?, to dstFD: Int32, buffer: UnsafeMutableRawBufferPointer
    ) throws -> (snapshot: CourseFileSnapshot, destStamp: FileStatStamp, sourceStamp: FileStatStamp) {
        guard let srcStart = fstatFD(srcFD), isRegular(srcStart) else { throw CourseProjectFileWorkerError.verificationFailed }
        let srcID = identity(from: srcStart)
        if let expectedSourceIdentity, srcID != expectedSourceIdentity { throw CourseProjectFileWorkerError.verificationFailed }
        let startStamp = FileStatStamp(stat: srcStart, identity: srcID)
        let snap = try streamTransfer(from: srcFD, to: dstFD, buffer: buffer)
        guard let srcEnd = fstatFD(srcFD), FileStatStamp(stat: srcEnd, identity: identity(from: srcEnd)) == startStamp,
              srcEnd.st_size == Int64(snap.byteCount),
              let dstEnd = fstatFD(dstFD), isRegular(dstEnd), dstEnd.st_size == Int64(snap.byteCount) else {
            throw CourseProjectFileWorkerError.verificationFailed
        }
        return (snap, FileStatStamp(stat: dstEnd, identity: identity(from: dstEnd)), startStamp)
    }

    nonisolated private static func copyRegularFile(
        from sourceURL: URL, expectedIdentity: ImportedFileIdentity, toRelativePath relativePath: String,
        rootDescriptor: Int32, buffer: UnsafeMutableRawBufferPointer
    ) throws -> (snapshot: CourseFileSnapshot, destStamp: FileStatStamp, sourceStamp: FileStatStamp) {
        try withRelativeParentFD(for: relativePath, rootDescriptor: rootDescriptor) { parentFD, name in
            let srcFD = try openURL(sourceURL, flags: O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            defer { Darwin.close(srcFD) }
            let dstFD = openAt(parentFD, name, flags: O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode: S_IRUSR | S_IWUSR)
            guard dstFD >= 0 else { throw posixError() }
            defer { Darwin.close(dstFD) }
            return try copyRegularFDs(from: srcFD, expectedSourceIdentity: expectedIdentity, to: dstFD, buffer: buffer)
        }
    }

    nonisolated private static func copyRegularURL(
        from sourceURL: URL, expectedSourceIdentity: ImportedFileIdentity? = nil, to destinationURL: URL, buffer: UnsafeMutableRawBufferPointer
    ) throws -> (snapshot: CourseFileSnapshot, destStamp: FileStatStamp) {
        let srcFD = try openURL(sourceURL, flags: expectedSourceIdentity != nil ? (O_RDONLY | O_CLOEXEC | O_NOFOLLOW) : (O_RDONLY | O_CLOEXEC))
        defer { Darwin.close(srcFD) }
        let dstFD = try openURL(destinationURL, flags: O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode: S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        defer { Darwin.close(dstFD) }
        let copied = try copyRegularFDs(from: srcFD, expectedSourceIdentity: expectedSourceIdentity, to: dstFD, buffer: buffer)
        return (copied.snapshot, copied.destStamp)
    }

    nonisolated private static func writeExclusiveRegularURL(_ data: Data, to url: URL) throws -> FileStatStamp {
        let fd = try openURL(url, flags: O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode: S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        defer { Darwin.close(fd) }
        return try writeAndStatFD(fd, data: data, sync: false)
    }

    nonisolated private static func regularFileSnapshot(named name: String, relativeTo dirFD: Int32, buffer: UnsafeMutableRawBufferPointer) throws -> CourseFileSnapshot? {
        guard isSafeEntryName(name) else { throw CourseProjectFileWorkerError.unsafePath }
        let fd = openAt(dirFD, name, flags: O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        defer { Darwin.close(fd) }
        guard let initial = fstatFD(fd), isRegular(initial) else { throw CourseProjectFileWorkerError.unsafePath }
        let snap = try streamTransfer(from: fd, to: nil, buffer: buffer)
        guard let final = fstatFD(fd), identity(from: final) == identity(from: initial),
              initial.st_size == final.st_size, final.st_size == Int64(snap.byteCount) else { throw CourseProjectFileWorkerError.contentConflict }
        return snap
    }

    nonisolated private static func directoryEntryNames(relativeTo dirFD: Int32) throws -> [String] {
        let scanFD = Darwin.openat(dirFD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard scanFD >= 0 else { throw posixError() }
        guard let dir = Darwin.fdopendir(scanFD) else {
            Darwin.close(scanFD)
            throw posixError()
        }
        defer { Darwin.closedir(dir) }
        var names: [String] = []
        errno = 0
        while let entry = Darwin.readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { String(cString: $0) }
            }
            if name != ".", name != "..", isSafeEntryName(name) { names.append(name) }
        }
        guard errno == 0 else { throw posixError() }
        return names.sorted()
    }

    nonisolated private static func walkDirectoryFD(_ rootFD: Int32, includeHidden: Bool, visit: (String, Int32, String, Darwin.stat, Bool) throws -> Void) throws {
        func step(_ dirFD: Int32, parentPath: String) throws {
            for name in try directoryEntryNames(relativeTo: dirFD) {
                if !includeHidden, name.hasPrefix(".") { continue }
                guard let st = entryStat(named: name, relativeTo: dirFD) else { throw CourseProjectFileWorkerError.contentConflict }
                let path = parentPath.isEmpty ? name : "\(parentPath)/\(name)", id = identity(from: st)
                if isDirectory(st) {
                    let childFD = try openDirectory(named: name, relativeTo: dirFD)
                    defer { Darwin.close(childFD) }
                    guard identity(ofOpenDescriptor: childFD) == id else { throw CourseProjectFileWorkerError.contentConflict }
                    try visit(path, dirFD, name, st, true)
                    try step(childFD, parentPath: path)
                    guard let after = entryStat(named: name, relativeTo: dirFD), identity(from: after) == id else { throw CourseProjectFileWorkerError.contentConflict }
                } else if isRegular(st) {
                    try visit(path, dirFD, name, st, false)
                } else {
                    throw CourseProjectFileWorkerError.unsafePath
                }
            }
        }
        try step(rootFD, parentPath: "")
    }

    nonisolated private static func visibleTreeSHA256(relativeTo rootFD: Int32) throws -> String {
        var entries: [String: PortableExportDigestEntry] = [:]
        try withStreamBuffer { buffer in
            try walkDirectoryFD(rootFD, includeHidden: false) { path, dirFD, name, st, isDir in
                if isDir {
                    guard entries.updateValue(PortableExportDigestEntry(path: path, kind: .directory, byteCount: nil, sha256: nil), forKey: path) == nil else {
                        throw CourseProjectFileWorkerError.verificationFailed
                    }
                } else {
                    guard let snap = try regularFileSnapshot(named: name, relativeTo: dirFD, buffer: buffer),
                          let current = entryStat(named: name, relativeTo: dirFD), identity(from: current) == identity(from: st) else {
                        throw CourseProjectFileWorkerError.contentConflict
                    }
                    guard entries.updateValue(PortableExportDigestEntry(path: path, kind: .regularFile, byteCount: snap.byteCount, sha256: snap.sha256), forKey: path) == nil else {
                        throw CourseProjectFileWorkerError.verificationFailed
                    }
                }
            }
        }
        return try visibleTreeSHA256(from: entries)
    }

    nonisolated static func portableAdoptionSnapshot(at rootURL: URL, expectedRootIdentity: ImportedFileIdentity) throws -> CoursePortableAdoptionSnapshot {
        let rootFD = try openDirectory(rootURL, expectedIdentity: expectedRootIdentity)
        defer { Darwin.close(rootFD) }
        guard identity(ofOpenDescriptor: rootFD) == expectedRootIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        let metaFD = try openDirectory(named: ".weibei", relativeTo: rootFD)
        defer { Darwin.close(metaFD) }
        guard entryStat(named: CourseProjectManifest.portableExportAbandonedFileName, relativeTo: metaFD) == nil,
              let metaID = identity(ofOpenDescriptor: metaFD),
              let manifestData = try readRegularFile(named: "course.json", relativeTo: metaFD, maximumByteCount: 1_048_576) else {
            throw CourseProjectRootError.manifestMismatch
        }
        let manifest = try JSONDecoder().decode(CourseProjectManifest.self, from: manifestData)
        guard manifest.schemaVersion == CourseProjectManifest.currentSchemaVersion else { throw CourseProjectRootError.manifestMismatch }
        let stateData = try readRegularFile(named: "course-state.json", relativeTo: metaFD, maximumByteCount: portableStateMaximumByteCount)
        var completionData: Data?
        if let portableExport = manifest.portableExport {
            guard let stateData,
                  let sealed = try readRegularFile(named: CourseProjectManifest.portableExportCompletionFileName, relativeTo: metaFD, maximumByteCount: 1_048_576) else {
                throw CourseProjectRootError.manifestMismatch
            }
            completionData = sealed
            try CourseProjectManifest.validatePortableExport(
                portableExport, manifest: manifest, manifestData: manifestData, stateData: stateData,
                completionData: sealed, visibleTreeSHA256: try visibleTreeSHA256(relativeTo: rootFD)
            )
        }
        guard identity(ofOpenDescriptor: rootFD) == expectedRootIdentity, identity(ofOpenDescriptor: metaFD) == metaID else {
            throw CourseProjectFileWorkerError.contentConflict
        }
        return CoursePortableAdoptionSnapshot(metadataIdentity: metaID, manifest: manifest, manifestData: manifestData, portableStateData: stateData, completionData: completionData)
    }

    nonisolated static func replaceCourseManifest(
        with data: Data, at url: URL, expectedDirectoryIdentity: ImportedFileIdentity, expectedPreviousData: Data,
        afterSwapBeforeCommitValidation: () throws -> Void = {}, afterCommitBeforeCleanup: () -> Void = {}
    ) throws {
        guard url.lastPathComponent == "course.json", data.count <= 1_048_576 else { throw CourseProjectFileWorkerError.unsafePath }
        let directory = url.deletingLastPathComponent()
        let dirFD = try openDirectory(directory, expectedIdentity: expectedDirectoryIdentity)
        defer { Darwin.close(dirFD) }
        func checkDir() throws {
            guard identity(at: directory) == expectedDirectoryIdentity else { throw CourseProjectFileWorkerError.verificationFailed }
        }
        try compareAndSwapPortableStateData(
            data, expectedPreviousData: expectedPreviousData, named: "course.json", relativeTo: dirFD,
            maximumByteCount: 1_048_576, temporaryBaseName: "course-manifest", beforeCommit: checkDir,
            afterSwapBeforeCommitValidation: {
                try afterSwapBeforeCommitValidation()
                try checkDir()
            },
            afterCommitBeforeCleanup: afterCommitBeforeCleanup
        )
    }

    nonisolated private static func compareAndSwapPortableStateData(
        _ data: Data, expectedPreviousData: Data?, named name: String, relativeTo dirFD: Int32,
        maximumByteCount: Int = portableStateMaximumByteCount, temporaryBaseName: String = "course-state",
        beforeCommit: () throws -> Void, afterSwapBeforeCommitValidation: () throws -> Void = {}, afterCommitBeforeCleanup: () -> Void = {}
    ) throws {
        guard data.count <= maximumByteCount, isSafeEntryName(temporaryBaseName) else { throw CourseProjectFileWorkerError.fileTooLarge }
        let opID = UUID().uuidString.lowercased()
        let tempName = ".\(temporaryBaseName)-\(opID).tmp", backupName = ".\(temporaryBaseName)-candidate-\(opID).tmp"
        let fd = openAt(dirFD, tempName, flags: O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode: S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw posixError() }

        var removeTemp = true, removeBackup = true
        defer {
            Darwin.close(fd)
            if removeTemp { _ = unlinkAt(dirFD, tempName) }
            if removeBackup { _ = unlinkAt(dirFD, backupName) }
        }

        func rename(_ src: String, _ dst: String, _ flags: Int32) -> Int32 { renameAt(dirFD, src, dirFD, dst, flags: UInt32(flags)) }
        func preserveCandidate(named candidateName: String, keepsTemp: Bool) throws {
            if keepsTemp { removeTemp = false } else { removeBackup = false }
            let conflict = "\(temporaryBaseName)-conflict-\(UUID().uuidString.lowercased()).json"
            guard rename(candidateName, conflict, RENAME_EXCL) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
        }
        func rollBackSwapAndPreserve() throws {
            guard rename(tempName, name, RENAME_SWAP) == 0 else {
                removeTemp = false
                throw CourseProjectFileWorkerError.verificationFailed
            }
            try preserveCandidate(named: tempName, keepsTemp: true)
        }
        func assertFileMatches(_ fileName: String, expected: Data?, onMismatch: () throws -> Void) throws {
            let observed: Data?
            do { observed = try readRegularFile(named: fileName, relativeTo: dirFD, maximumByteCount: maximumByteCount) } catch {
                try onMismatch()
                throw CourseProjectFileWorkerError.contentConflict
            }
            guard observed == expected else {
                try onMismatch()
                throw CourseProjectFileWorkerError.contentConflict
            }
        }

        try writeAll(fd, data: data)
        guard Darwin.fsync(fd) == 0 else { throw posixError() }
        try assertFileMatches(name, expected: expectedPreviousData) { try preserveCandidate(named: tempName, keepsTemp: true) }
        try beforeCommit()
        _ = try writeExclusiveData(data, named: backupName, relativeTo: dirFD)

        if expectedPreviousData == nil {
            guard rename(tempName, name, RENAME_EXCL) == 0 else {
                if errno == EEXIST {
                    try preserveCandidate(named: tempName, keepsTemp: true)
                    throw CourseProjectFileWorkerError.contentConflict
                }
                throw posixError()
            }
            removeTemp = false
            try assertFileMatches(name, expected: data) { try preserveCandidate(named: backupName, keepsTemp: false) }
            guard unlinkAt(dirFD, backupName) == 0 else {
                removeBackup = false
                throw CourseProjectFileWorkerError.verificationFailed
            }
            removeBackup = false
            guard Darwin.fsync(dirFD) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
            return
        }

        guard rename(tempName, name, RENAME_SWAP) == 0 else {
            if errno == ENOENT {
                try preserveCandidate(named: tempName, keepsTemp: true)
                throw CourseProjectFileWorkerError.contentConflict
            }
            throw posixError()
        }
        try assertFileMatches(tempName, expected: expectedPreviousData, onMismatch: rollBackSwapAndPreserve)
        try assertFileMatches(name, expected: data, onMismatch: rollBackSwapAndPreserve)
        do { try afterSwapBeforeCommitValidation() } catch {
            try rollBackSwapAndPreserve()
            guard Darwin.fsync(dirFD) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
            throw error
        }
        guard Darwin.fsync(dirFD) == 0 else {
            try rollBackSwapAndPreserve()
            throw CourseProjectFileWorkerError.verificationFailed
        }
        removeTemp = false
        removeBackup = false
        afterCommitBeforeCleanup()
        _ = unlinkAt(dirFD, tempName)
        _ = unlinkAt(dirFD, backupName)
    }

    nonisolated private static func removePortableStateIfMatching(_ attemptedData: Data, named name: String, relativeTo dirFD: Int32) throws {
        let isolatedName = "course-state-rollback-\(UUID().uuidString.lowercased()).json"
        if renameAt(dirFD, name, dirFD, isolatedName, flags: UInt32(RENAME_EXCL)) != 0 {
            if errno == ENOENT { return }
            throw posixError()
        }
        func restoreIsolated() throws {
            if renameAt(dirFD, isolatedName, dirFD, name, flags: UInt32(RENAME_EXCL)) == 0 { return }
            let conflict = "course-state-conflict-\(UUID().uuidString.lowercased()).json"
            guard renameAt(dirFD, isolatedName, dirFD, conflict, flags: UInt32(RENAME_EXCL)) == 0 else { throw CourseProjectFileWorkerError.verificationFailed }
            throw CourseProjectFileWorkerError.contentConflict
        }
        let isolatedData: Data
        do { isolatedData = try readRequiredRegularFile(named: isolatedName, relativeTo: dirFD, maximumByteCount: portableStateMaximumByteCount) } catch {
            try restoreIsolated()
            throw error
        }
        guard isolatedData == attemptedData else {
            do { _ = try writeExclusiveData(attemptedData, named: "course-state-conflict-\(UUID().uuidString.lowercased()).json", relativeTo: dirFD) } catch {
                try restoreIsolated()
                throw error
            }
            try restoreIsolated()
            return
        }
        guard unlinkAt(dirFD, isolatedName) == 0 else {
            try restoreIsolated()
            throw CourseProjectFileWorkerError.verificationFailed
        }
    }

    @discardableResult
    nonisolated private static func writeExclusiveData(_ data: Data, named name: String, relativeTo dirFD: Int32) throws -> FileStatStamp {
        guard data.count <= portableStateMaximumByteCount else { throw CourseProjectFileWorkerError.fileTooLarge }
        let fd = openAt(dirFD, name, flags: O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode: S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw posixError() }
        defer { Darwin.close(fd) }
        return try writeAndStatFD(fd, data: data, sync: true)
    }

    nonisolated private static func writeAndStatFD(_ fd: Int32, data: Data, sync: Bool) throws -> FileStatStamp {
        try writeAll(fd, data: data)
        if sync { guard Darwin.fsync(fd) == 0 else { throw posixError() } }
        guard let st = fstatFD(fd), isRegular(st), st.st_size == Int64(data.count) else { throw CourseProjectFileWorkerError.verificationFailed }
        return FileStatStamp(stat: st, identity: identity(from: st))
    }

    nonisolated private static func readRequiredRegularFile(named name: String, relativeTo dirFD: Int32, maximumByteCount: Int) throws -> Data {
        guard let data = try readRegularFile(named: name, relativeTo: dirFD, maximumByteCount: maximumByteCount) else { throw CourseProjectFileWorkerError.verificationFailed }
        return data
    }

    nonisolated private static func readRegularFile(named name: String, relativeTo dirFD: Int32, maximumByteCount: Int) throws -> Data? {
        let fd = openAt(dirFD, name, flags: O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        defer { Darwin.close(fd) }
        guard let initial = fstatFD(fd), isRegular(initial) else { throw CourseProjectFileWorkerError.unsafePath }
        guard initial.st_size >= 0, initial.st_size <= Int64(maximumByteCount) else { throw CourseProjectFileWorkerError.fileTooLarge }
        let initialID = identity(from: initial)
        var data = Data()
        if initial.st_size > 0, initial.st_size <= Int64(Int.max) { data.reserveCapacity(Int(initial.st_size)) }
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: min(max(Int(initial.st_size), 4096), 64 * 1024), alignment: 64)
        defer { buf.deallocate() }
        while true {
            let n = try retryingEINTR { Darwin.read(fd, buf.baseAddress, buf.count) }
            if n == 0 { break }
            data.append(buf.baseAddress!.assumingMemoryBound(to: UInt8.self), count: n)
            guard data.count <= maximumByteCount else { throw CourseProjectFileWorkerError.fileTooLarge }
        }
        guard let final = fstatFD(fd), identity(from: final) == initialID,
              final.st_size == initial.st_size, final.st_size == Int64(data.count) else { throw CourseProjectFileWorkerError.contentConflict }
        return data
    }

    nonisolated private static func withStreamBuffer<T>(_ body: (UnsafeMutableRawBufferPointer) throws -> T) rethrows -> T {
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: streamBufferByteCount, alignment: 64)
        defer { buf.deallocate() }
        return try body(buf)
    }

    nonisolated private static func streamTransfer(from srcFD: Int32, to dstFD: Int32?, buffer: UnsafeMutableRawBufferPointer) throws -> CourseFileSnapshot {
        guard let base = buffer.baseAddress else { throw CourseProjectFileWorkerError.verificationFailed }
        var hasher = SHA256(), byteCount: UInt64 = 0
        while true {
            let n = try retryingEINTR { Darwin.read(srcFD, base, buffer.count) }
            if n == 0 { break }
            if let dstFD { try writeAll(dstFD, baseAddress: base, count: n) }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
            byteCount += UInt64(n)
        }
        return CourseFileSnapshot(byteCount: byteCount, sha256: hexDigest(hasher.finalize()))
    }

    nonisolated private static func writeAll(_ fd: Int32, data: Data) throws {
        try data.withUnsafeBytes {
            if let base = $0.baseAddress, $0.count > 0 { try writeAll(fd, baseAddress: base, count: $0.count) }
        }
    }

    nonisolated private static func writeAll(_ fd: Int32, baseAddress: UnsafeRawPointer, count: Int) throws {
        var offset = 0
        while offset < count {
            let n = try retryingEINTR { Darwin.write(fd, baseAddress.advanced(by: offset), count - offset) }
            guard n > 0 else { throw POSIXError(.EIO) }
            offset += n
        }
    }

    nonisolated private static func retryingEINTR(_ op: () -> Int) throws -> Int {
        while true {
            let n = op()
            if n >= 0 { return n }
            if errno != EINTR { throw posixError() }
        }
    }

    nonisolated private static func snapshot(of data: Data) -> CourseFileSnapshot {
        CourseFileSnapshot(byteCount: UInt64(data.count), sha256: hexDigest(SHA256.hash(data: data)))
    }

    nonisolated fileprivate static func hexDigest(_ digest: SHA256.Digest) -> String {
        let hex: [UInt8] = [0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66]
        var out = [UInt8](repeating: 0, count: 64), i = 0
        for byte in digest {
            out[i] = hex[Int(byte >> 4)]
            out[i + 1] = hex[Int(byte & 0x0F)]
            i += 2
        }
        return String(decoding: out, as: UTF8.self)
    }

    nonisolated private static func openURL(_ url: URL, flags: Int32, mode: mode_t = 0) throws -> Int32 {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return mode == 0 ? Darwin.open(path, flags) : Darwin.open(path, flags, mode)
        }
        guard fd >= 0 else { throw posixError() }
        return fd
    }

    nonisolated private static func lstatEntry(at url: URL) -> Darwin.stat? {
        var st = Darwin.stat()
        return url.withUnsafeFileSystemRepresentation { $0.map { Darwin.lstat($0, &st) == 0 } ?? false } ? st : nil
    }

    nonisolated private static func entryStat(named name: String, relativeTo dirFD: Int32) -> Darwin.stat? {
        var st = Darwin.stat()
        return name.withCString { Darwin.fstatat(dirFD, $0, &st, AT_SYMLINK_NOFOLLOW) == 0 } ? st : nil
    }

    nonisolated private static func fstatFD(_ fd: Int32) -> Darwin.stat? {
        var st = Darwin.stat()
        return Darwin.fstat(fd, &st) == 0 ? st : nil
    }

    nonisolated private static func isRegular(_ st: Darwin.stat) -> Bool { (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) }
    nonisolated private static func isDirectory(_ st: Darwin.stat) -> Bool { (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) }
    nonisolated private static func identity(named name: String, relativeTo dirFD: Int32) -> ImportedFileIdentity? { entryStat(named: name, relativeTo: dirFD).map(identity(from:)) }
    nonisolated private static func identity(ofOpenDescriptor fd: Int32) -> ImportedFileIdentity? { fstatFD(fd).map(identity(from:)) }
    nonisolated private static func identity(from st: Darwin.stat) -> ImportedFileIdentity {
        ImportedFileIdentity(volumeID: UInt64(st.st_dev), fileID: UInt64(st.st_ino), birthTimeSeconds: Int64(st.st_birthtimespec.tv_sec), birthTimeNanoseconds: Int64(st.st_birthtimespec.tv_nsec))
    }
    nonisolated private static func openAt(_ dirFD: Int32, _ name: String, flags: Int32, mode: mode_t = 0) -> Int32 {
        name.withCString { mode == 0 ? Darwin.openat(dirFD, $0, flags) : Darwin.openat(dirFD, $0, flags, mode) }
    }
    nonisolated private static func renameAt(_ srcFD: Int32, _ src: String, _ dstFD: Int32, _ dst: String, flags: UInt32) -> Int32 {
        src.withCString { s in dst.withCString { d in Darwin.renameatx_np(srcFD, s, dstFD, d, flags) } }
    }
    nonisolated private static func unlinkAt(_ dirFD: Int32, _ name: String) -> Int32 { name.withCString { Darwin.unlinkat(dirFD, $0, 0) } }
    nonisolated private static func posixError(_ code: Int32 = errno) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    private static func nanoseconds(_ date: Date?) -> Int64 { date.map { Int64(($0.timeIntervalSince1970 * 1_000_000_000).rounded()) } ?? 0 }
    private static let supportedExtensions = StudyItemKind.materialExtensions
}

extension CourseProjectFileWorker {
    private struct CourseTrashReceipt: Codable {
        var courseID: UUID
        var rootIdentity: ImportedFileIdentity
        var transactionDirectoryIdentity: ImportedFileIdentity
    }

    nonisolated static func writeCourseTrashReceipt(for isolation: CourseRootTrashIsolation, courseID: UUID) throws -> CourseTrashReceiptCleanup {
        let receiptURL = isolation.transactionDirectory.appendingPathComponent("trash-receipt.json", isDirectory: false)
        let receipt = CourseTrashReceipt(courseID: courseID, rootIdentity: isolation.identity, transactionDirectoryIdentity: isolation.transactionDirectoryIdentity)
        try JSONEncoder().encode(receipt).write(to: receiptURL, options: [.atomic])
        return CourseTrashReceiptCleanup(
            courseID: courseID, receiptURL: receiptURL, transactionDirectory: isolation.transactionDirectory,
            transactionDirectoryIdentity: isolation.transactionDirectoryIdentity
        )
    }

    @discardableResult
    nonisolated static func cleanupCourseTrashReceipt(_ cleanup: CourseTrashReceiptCleanup, identityResolver: (URL) -> ImportedFileIdentity?) -> Bool {
        guard identityResolver(cleanup.transactionDirectory)?.matchesAcrossVolumeDrift(cleanup.transactionDirectoryIdentity) == true else { return false }
        try? FileManager.default.removeItem(at: cleanup.receiptURL)
        guard entryPresence(at: cleanup.receiptURL) == .absent else { return false }
        _ = cleanup.transactionDirectory.withUnsafeFileSystemRepresentation { $0.map { Darwin.rmdir($0) } ?? -1 }
        return true
    }

    nonisolated static func recoverCourseTrashReceipt(
        for course: Course, resolvedRootURL: URL?, courseLibraryRootURL: URL?, identityResolver: (URL) -> ImportedFileIdentity?
    ) -> CourseTrashReceiptCleanup? {
        guard let expectedID = course.sourceRootIdentity else { return nil }
        let originalCandidates: [URL] = [
            resolvedRootURL,
            course.sourceRootRelativePath.flatMap { rel in courseLibraryRootURL.flatMap { CourseProjectPathPolicy.resolvedRelativePath(rel, inside: $0) } },
        ].compactMap { $0 }
        let parentPaths = Set(originalCandidates.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        let fm = FileManager.default
        var recovered: CourseTrashReceiptCleanup?
        for parentPath in parentPaths {
            let parent = URL(fileURLWithPath: parentPath, isDirectory: true)
            guard let siblings = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { continue }
            for sibling in siblings where sibling.lastPathComponent.hasPrefix(".weibei-course-removal-") {
                let receiptURL = sibling.appendingPathComponent("trash-receipt.json", isDirectory: false)
                let siblingID = identityResolver(sibling)
                let receipt = try? JSONDecoder().decode(CourseTrashReceipt.self, from: readBoundedRegularFile(at: receiptURL, maximumByteCount: 65_536))
                let hasVerifiedReceipt = receipt.flatMap { r in
                    siblingID.map { r.courseID == course.id && r.rootIdentity == expectedID && $0.matchesAcrossVolumeDrift(r.transactionDirectoryIdentity) }
                } ?? false
                guard let children = try? fm.contentsOfDirectory(at: sibling, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { continue }
                for child in children where identityResolver(child)?.matchesAcrossVolumeDrift(expectedID) == true {
                    if let target = originalCandidates.first(where: { !fm.fileExists(atPath: $0.path) }) {
                        _ = renameWithoutReplacement(from: child, to: target)
                    } else if originalCandidates.contains(where: { identityResolver($0)?.matchesAcrossVolumeDrift(expectedID) == true }) {
                        try? fm.removeItem(at: child)
                    }
                }
                let originalsAbsent = !originalCandidates.isEmpty && originalCandidates.allSatisfy { entryPresence(at: $0) == .absent }
                let remaining = try? fm.contentsOfDirectory(at: sibling, includingPropertiesForKeys: nil)
                if hasVerifiedReceipt, originalsAbsent, recovered == nil, let siblingID, remaining?.map(\.lastPathComponent) == [receiptURL.lastPathComponent] {
                    recovered = CourseTrashReceiptCleanup(courseID: course.id, receiptURL: receiptURL, transactionDirectory: sibling, transactionDirectoryIdentity: siblingID)
                } else if hasVerifiedReceipt, let siblingID, originalCandidates.contains(where: { identityResolver($0)?.matchesAcrossVolumeDrift(expectedID) == true }) {
                    cleanupCourseTrashReceipt(CourseTrashReceiptCleanup(courseID: course.id, receiptURL: receiptURL, transactionDirectory: sibling, transactionDirectoryIdentity: siblingID), identityResolver: identityResolver)
                } else if remaining?.isEmpty == true {
                    try? fm.removeItem(at: sibling)
                }
            }
        }
        return recovered
    }
}

enum CourseProjectMutationStage: String, CaseIterable {
    case afterStagingDirectory, beforeManifestWrite, beforeAtomicPlacement, beforeOwnedRollbackCleanup
    case beforeCourseFileStagingCopy, afterCourseFileStagingCopy, beforeCourseFileAtomicPlacement
    case afterCourseFileDestinationValidationBeforeRename, afterCourseFileReplacementIsolationBeforeJournal
    case afterCourseFileReplacementRollbackCopyBeforeJournal, afterCourseFileReplacementTrashMoveBeforeJournal
    case afterCourseFileReplacementTrashed, afterCourseFileAtomicPlacement
    case afterSharedFilePlacementBeforeJournal, afterSharedSameVolumeStagingJournal
    case afterSharedSourceIsolationBeforeJournal, afterSharedOwnerLinkPrepareBeforeJournalIdentity
    case afterSharedAddedLinkPrepareBeforeJournalIdentity, afterSharedOwnerLinkPlacementBeforeJournal
    case afterSharedAddedLinkPlacementBeforeJournal, afterSharedWorkspaceSaveBeforeSourceCleanup
    case afterSharedSourceCleanupBeforeTransactionCleanup, afterSharedLinkPrepareBeforeJournalIdentity
    case afterSharedLinkPlacementBeforeJournal, beforeSharedLinkIsolation
    case afterSharedLinkIsolationBeforeJournal, afterSharedLinkRemovalWorkspaceSaveBeforeJournal
    case beforeSharedLinkRepair, afterCourseFileRollbackArtifactCreationBeforeJournalIdentity
    case afterCourseFileCleanupValidationBeforeIsolation, beforeCourseMarkdownTargetIsolation
    case afterCourseMarkdownTargetIsolationBeforeJournal, afterCourseMarkdownTargetPlacementBeforeJournal
    case beforeCourseFileWorkspaceSave, beforeCourseFileSourceRemoval, beforeCoursePortableStateCASPlacement
    case afterAdoptionWorkspaceSaveBeforeManifestNormalization, beforeCourseRootTrashMove
    case beforeCourseRootTrashIsolation, afterCourseRootTrashIsolationBeforeJournal
    case afterCourseRootTrashMoveBeforeJournal, afterCourseRootTrashJournalBeforeWorkspaceSave
}

struct CourseProjectSimulatedCrash: Error {}

struct CourseProjectSharedMaterialProvenance: Codable, Equatable, Sendable {
    var itemID: String
    var courseRelativePath: String
    var sharedRelativePath: String
    var sourceIdentity: ImportedFileIdentity
    var sourceContentDigest: String
}

struct CourseProjectPortableExportMetadata: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2
    var schemaVersion: Int = currentSchemaVersion
    var portableStateSHA256: String
    var visibleTreeSHA256: String
    var materializedSharedItems: [CourseProjectSharedMaterialProvenance]
}

struct CourseProjectPortableExportCompletion: Codable, Equatable {
    static let currentSchemaVersion = 2
    var schemaVersion: Int = currentSchemaVersion
    var courseID: UUID
    var manifestSHA256: String
    var portableStateSHA256: String
    var visibleTreeSHA256: String

    func encoded() throws -> Data { try encodeSortedJSON(self) }
}

struct CourseProjectManifest: Codable, Equatable {
    static let currentSchemaVersion = 1
    static let portableExportCompletionFileName = "export-complete.json"
    static let portableExportAbandonedFileName = "export-abandoned.json"

    var courseID: UUID
    var schemaVersion: Int = currentSchemaVersion
    var portableExport: CourseProjectPortableExportMetadata? = nil

    static func read(from url: URL) throws -> CourseProjectManifest {
        guard url.lastPathComponent == "course.json" else { throw CourseProjectRootError.manifestMismatch }
        let manifestData = try CourseProjectFileWorker.readBoundedRegularFile(at: url, maximumByteCount: 1_048_576)
        let manifest = try JSONDecoder().decode(CourseProjectManifest.self, from: manifestData)
        guard manifest.schemaVersion == currentSchemaVersion else { throw CourseProjectRootError.manifestMismatch }
        if manifest.portableExport != nil {
            let metaDir = url.deletingLastPathComponent(), root = metaDir.deletingLastPathComponent()
            guard metaDir.lastPathComponent == ".weibei", let rootID = CourseProjectFileWorker.identity(at: root) else { throw CourseProjectRootError.manifestMismatch }
            let snap = try CourseProjectFileWorker.portableAdoptionSnapshot(at: root, expectedRootIdentity: rootID)
            guard snap.manifestData == manifestData else { throw CourseProjectRootError.manifestMismatch }
            return snap.manifest
        }
        return manifest
    }

    func encoded() throws -> Data { try encodeSortedJSON(self) }

    static func validatePortableExport(
        _ portableExport: CourseProjectPortableExportMetadata, manifest: CourseProjectManifest,
        manifestData: Data, stateData: Data, completionData: Data, visibleTreeSHA256: String
    ) throws {
        let shared = portableExport.materializedSharedItems
        guard portableExport.schemaVersion == CourseProjectPortableExportMetadata.currentSchemaVersion,
              isSHA256(portableExport.portableStateSHA256), isSHA256(portableExport.visibleTreeSHA256),
              Set(shared.map(\.itemID)).count == shared.count, Set(shared.map(\.courseRelativePath)).count == shared.count,
              shared.allSatisfy({
                  !$0.itemID.isEmpty && isSafeRelativePath($0.courseRelativePath)
                      && isStrictCommonContentPath($0.sharedRelativePath) && isSHA256($0.sourceContentDigest)
              }) else { throw CourseProjectRootError.manifestMismatch }
        let completion = try JSONDecoder().decode(CourseProjectPortableExportCompletion.self, from: completionData)
        guard completion.schemaVersion == CourseProjectPortableExportCompletion.currentSchemaVersion,
              completion.courseID == manifest.courseID,
              completion.manifestSHA256 == sha256(manifestData),
              completion.portableStateSHA256 == sha256(stateData),
              completion.portableStateSHA256 == portableExport.portableStateSHA256,
              completion.visibleTreeSHA256 == visibleTreeSHA256,
              completion.visibleTreeSHA256 == portableExport.visibleTreeSHA256 else { throw CourseProjectRootError.manifestMismatch }
    }

    private static func sha256(_ data: Data) -> String { CourseProjectFileWorker.hexDigest(SHA256.hash(data: data)) }
    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { (48...57).contains($0.value) || (97...102).contains($0.value) }
    }
    private static func isSafeRelativePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }
    }
    private static func isStrictCommonContentPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return isSafeRelativePath(path) && parts.count == 2 && ["通用资料", "通用笔记", "共享文稿"].contains(parts[0])
    }
}

enum CourseProjectRootError: LocalizedError {
    case emptyTitle, invalidDirectoryName, nonFileURL, missingLibrary, unavailableLibrary
    case libraryOperationInProgress, rootMustNotExist, rootMustExist, rootMustBeDirectory
    case rootOutsideLibrary, dangerousRoot, overlappingRoot, rootAlreadyRegistered
    case rootIdentityUnavailable, bookmarkUnavailable, bookmarkResolutionFailed, securityScopeDenied
    case libraryIdentityMismatch, metadataConflict, manifestMismatch, workspaceSaveFailed
    case destinationInsideLibrary, destinationContainsLibrary, destinationIsLibrary, destinationNotEmpty
    case migrationFailed(String), migrationRecoveryRequired(URL, URL)

    var errorDescription: String? { userFacingDescription(language: .chinese) }

    func userFacingDescription(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .emptyTitle: return language.text("课程名称不能为空。", "The course name cannot be empty.")
        case .invalidDirectoryName: return language.text("这个课程名称无法生成安全的文件夹名，请换一个名称。", "This course name cannot become a safe folder name. Choose another name.")
        case .nonFileURL: return language.text("课程根目录必须是本地文件夹。", "The course root must be a local folder.")
        case .missingLibrary: return language.text("请先配置课程资料库。", "Set up a course library first.")
        case .unavailableLibrary: return language.text("课程资料库当前不可访问。", "The course library is not accessible right now.")
        case .libraryOperationInProgress: return language.text("资料库正在处理上一次操作，请稍候。", "The previous library operation is still running. Please wait.")
        case .rootMustNotExist: return language.text("新建课程的位置已经存在。请换一个课程名，或先在 Finder 中整理资料库里的文件夹。", "A folder with this course name already exists. Choose another name, or tidy the library folder in Finder first.")
        case .rootMustExist: return language.text("要接管的课程文件夹不存在。", "The course folder to take over does not exist.")
        case .rootMustBeDirectory: return language.text("课程根必须是文件夹。", "The course root must be a folder.")
        case .rootOutsideLibrary: return language.text("新建课程必须位于已配置的课程资料库内。", "A new course must live inside the configured course library.")
        case .dangerousRoot: return language.text("不能把系统根、主目录、文稿目录、资料库根或魏碑共享状态目录作为课程根。", "The system root, home folder, Documents, the library root, or WeiBei’s shared state folder cannot be a course root.")
        case .overlappingRoot: return language.text("课程根不能与已有课程互相包含。", "A course root cannot contain or sit inside another course.")
        case .rootAlreadyRegistered: return language.text("这个课程文件夹已经被魏碑纳入。", "WeiBei already includes this course folder.")
        case .rootIdentityUnavailable: return language.text("无法确认课程根的本地文件身份。", "The course root’s local file identity could not be confirmed.")
        case .bookmarkUnavailable: return language.text("无法保存文件夹访问授权。", "The folder access bookmark could not be saved.")
        case .bookmarkResolutionFailed: return language.text("无法恢复文件夹访问授权。", "The folder access bookmark could not be restored.")
        case .securityScopeDenied: return language.text("系统没有授予文件夹访问权限。", "The system did not grant access to the folder.")
        case .libraryIdentityMismatch: return language.text("所选文件夹不是原来的课程资料库；更换资料库需要单独迁移，不能静默改绑。", "That folder is not the original course library. Switching libraries is a separate move and is not done silently.")
        case .metadataConflict: return language.text("这个文件夹已有未知或损坏的 .weibei 元数据，魏碑不会覆盖它。", "This folder already has unknown or damaged .weibei metadata. WeiBei will not overwrite it.")
        case .manifestMismatch: return language.text("课程 manifest 与当前课程记录冲突。", "The course manifest conflicts with the current course record.")
        case .workspaceSaveFailed: return language.text("课程状态没有成功保存。魏碑只撤销能确认属于本次操作的内容；如果磁盘内容已经变化，会原样保留。", "The course state was not saved. WeiBei only undoes what it can confirm belongs to this operation; disk changes that already happened are left as they are.")
        case .destinationInsideLibrary: return language.text("所选位置在当前资料库内部，请选择资料库之外的位置。", "That location is inside the current library. Choose a place outside it.")
        case .destinationContainsLibrary: return language.text("所选位置是当前资料库的上级目录，请选择其他位置。", "That location is a parent of the current library. Choose another place.")
        case .destinationIsLibrary: return language.text("所选位置已经是一个魏碑资料库，可以直接认领。", "That location is already a WeiBei library and can be claimed directly.")
        case .destinationNotEmpty: return language.text("所选位置下的「魏碑资料库」文件夹里已有内容，不能覆盖。请换一个位置。", "The WeiBei library folder in that location already has contents and cannot be overwritten. Choose another place.")
        case .migrationRecoveryRequired(let first, let second):
            return language.text("资料库位置未能恢复。请保留这两个位置的文件，核对后再重新连接。\n\(first.path)\n\(second.path)",
                                 "The library location could not be restored. Keep both folders and check them before reconnecting.\n\(first.path)\n\(second.path)")
        case .migrationFailed(let detail):
            return detail.isEmpty
                ? language.text("资料库迁移未完成，原资料库保持不变。", "The library move did not finish. The original library is unchanged.")
                : language.text("资料库迁移未完成：\(detail)。原资料库保持不变。", "The library move did not finish: \(detail). The original library is unchanged.")
        }
    }
}

enum CourseProjectPathPolicy {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var prefixCaseSensitivityCache: [String: Bool] = [:]
    private nonisolated(unsafe) static var mountCaseSensitivityCache: [String: Bool] = [:]
    private nonisolated(unsafe) static var nonStandardMountPrefixes: [String] = []

    static func existingDirectory(_ url: URL) throws -> URL {
        guard url.isFileURL else { throw CourseProjectRootError.nonFileURL }
        let canonical = try resolveAliasIfNeeded(url.standardizedFileURL).resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDir) else { throw CourseProjectRootError.rootMustExist }
        guard isDir.boolValue else { throw CourseProjectRootError.rootMustBeDirectory }
        return canonical
    }

    static func newDirectory(_ url: URL) throws -> URL {
        guard url.isFileURL else { throw CourseProjectRootError.nonFileURL }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CourseProjectRootError.rootMustNotExist }
        let parent = try existingDirectory(url.standardizedFileURL.deletingLastPathComponent())
        let component = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !component.isEmpty, component != ".", component != ".." else { throw CourseProjectRootError.dangerousRoot }
        return parent.appendingPathComponent(component, isDirectory: true).standardizedFileURL
    }

    static func isSame(_ lhs: URL, _ rhs: URL) -> Bool { isSamePath(standardizedPath(of: lhs), standardizedPath(of: rhs)) }
    static func overlaps(_ lhs: URL, _ rhs: URL) -> Bool { contains(lhs, rhs) || contains(rhs, lhs) }
    static func relativePath(of child: URL, inside root: URL) -> String? {
        relativePath(ofPath: standardizedPath(of: child), insideRootPath: standardizedPath(of: root))
    }

    static func contains(_ root: URL, _ candidate: URL, includingRoot: Bool = true) -> Bool {
        let rootPath = standardizedPath(of: root), candidatePath = standardizedPath(of: candidate)
        if rootPath == candidatePath { return includingRoot }
        if relativePath(ofPath: candidatePath, insideRootPath: rootPath) != nil { return true }
        return includingRoot && isSamePath(rootPath, candidatePath)
    }

    static func resolvedRelativePath(_ relativePath: String, inside root: URL) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, !components.contains("."), !components.contains("..") else { return nil }
        let resolved = components.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }.resolvingSymlinksInPath().standardizedFileURL
        return contains(root, resolved, includingRoot: false) ? resolved : nil
    }

    static func volumeSupportsCaseSensitiveNames(for url: URL) -> Bool? {
        url.isFileURL ? volumeSupportsCaseSensitiveNames(forStandardizedPath: standardizedPath(of: url)) : nil
    }

    private static func isSamePath(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let fold = shouldFoldCase(a, b)
        if isASCII(a.utf8), isASCII(b.utf8) { return fold && asciiEqualIgnoringCase(a.utf8, b.utf8) }
        return normalizedComponents(rawPathComponents(a), foldCase: fold) == normalizedComponents(rawPathComponents(b), foldCase: fold)
    }

    private static func relativePath(ofPath childPath: String, insideRootPath rootPath: String) -> String? {
        if rootPath == "/" {
            guard childPath.utf8.first == 0x2F, childPath.utf8.count > 1 else { return nil }
            return String(childPath.dropFirst())
        }
        let fastMatch: String? = rootPath.utf8.withContiguousStorageIfAvailable { rb -> String? in
            childPath.utf8.withContiguousStorageIfAvailable { cb -> String? in
                let rl = rb.count, cl = cb.count
                guard cl > rl, cb[rl] == 0x2F, memcmp(cb.baseAddress!, rb.baseAddress!, rl) == 0 else { return nil }
                return String(decoding: cb[(rl + 1)...], as: UTF8.self)
            } ?? nil
        } ?? nil
        if let fastMatch { return fastMatch }
        let rootLen = rootPath.utf8.count, childLen = childPath.utf8.count
        if childLen > rootLen, childPath.utf8.starts(with: rootPath.utf8) {
            let sep = childPath.utf8.index(childPath.utf8.startIndex, offsetBy: rootLen)
            if childPath.utf8[sep] == 0x2F { return String(childPath[childPath.utf8.index(after: sep)...]) }
        }
        let fold = shouldFoldCase(rootPath, childPath)
        if childLen > rootLen, isASCII(rootPath.utf8) {
            let sep = childPath.utf8.index(childPath.utf8.startIndex, offsetBy: rootLen)
            if childPath.utf8[sep] == 0x2F {
                let prefix = childPath.utf8[..<sep]
                if isASCII(prefix) {
                    return (fold && asciiEqualIgnoringCase(rootPath.utf8, prefix)) ? String(childPath[childPath.utf8.index(after: sep)...]) : nil
                }
            }
        }
        let rawRoot = rawPathComponents(rootPath), rawChild = rawPathComponents(childPath)
        guard rawChild.count > rawRoot.count,
              normalizedComponents(Array(rawChild.prefix(rawRoot.count)), foldCase: fold) == normalizedComponents(rawRoot, foldCase: fold) else { return nil }
        return rawChild.dropFirst(rawRoot.count).joined(separator: "/")
    }

    private static func resolveAliasIfNeeded(_ url: URL) throws -> URL {
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true else { return url }
        return try URL(resolvingAliasFileAt: url, options: [.withoutUI])
    }

    private static func standardizedPath(of url: URL) -> String {
        guard url.isFileURL else { return url.standardizedFileURL.path }
        let raw = url.path
        let fast: String? = raw.utf8.withContiguousStorageIfAvailable { buf -> String? in
            let n = buf.count
            guard n > 0, buf[0] == 0x2F else { return nil }
            var i = 0
            while i < n {
                if buf[i] == 0x2F, i + 1 < n {
                    let b1 = buf[i + 1]
                    if b1 == 0x2F { return nil }
                    if b1 == 0x2E {
                        if i + 2 == n || buf[i + 2] == 0x2F { return nil }
                        if buf[i + 2] == 0x2E, (i + 3 == n || buf[i + 3] == 0x2F) { return nil }
                    }
                }
                i += 1
            }
            // Fast check for "/private/" prefix (0x2F 0x70 0x72 ...):
            let start: Int
            if n >= 12, buf[1] == 0x70, buf[2] == 0x72, buf[3] == 0x69, buf[4] == 0x76, buf[5] == 0x61, buf[6] == 0x74, buf[7] == 0x65, buf[8] == 0x2F,
               (n == 12 || buf[12] == 0x2F),
               ((buf[9] == 0x76 && buf[10] == 0x61 && buf[11] == 0x72)
                || (buf[9] == 0x74 && buf[10] == 0x6D && buf[11] == 0x70)
                || (buf[9] == 0x65 && buf[10] == 0x74 && buf[11] == 0x63)) {
                start = 8
            } else {
                start = 0
            }
            let end = (n - start > 1 && buf[n - 1] == 0x2F) ? (n - 1) : n
            return (start == 0 && end == n) ? raw : String(decoding: buf[start..<end], as: UTF8.self)
        } ?? nil
        if let fast { return fast }
        return stripPrivateSymlinkPrefix(url.standardizedFileURL.path)
    }

    private static func stripPrivateSymlinkPrefix(_ path: String) -> String {
        guard path.hasPrefix("/private/") else { return path }
        let rest = path.dropFirst("/private".count)
        if rest == "/var" || rest.hasPrefix("/var/")
            || rest == "/tmp" || rest.hasPrefix("/tmp/")
            || rest == "/etc" || rest.hasPrefix("/etc/") {
            return String(rest)
        }
        return path
    }

    private static func shouldFoldCase(_ lhsPath: String, _ rhsPath: String) -> Bool {
        volumeSupportsCaseSensitiveNames(forStandardizedPath: lhsPath) == false
            && volumeSupportsCaseSensitiveNames(forStandardizedPath: rhsPath) == false
    }

    private static func isASCII<S: Sequence>(_ bytes: S) -> Bool where S.Element == UInt8 { bytes.allSatisfy { $0 < 0x80 } }

    private static func asciiEqualIgnoringCase<S1: Collection, S2: Collection>(_ lhs: S1, _ rhs: S2) -> Bool where S1.Element == UInt8, S2.Element == UInt8 {
        guard lhs.count == rhs.count else { return false }
        var i1 = lhs.startIndex, i2 = rhs.startIndex
        while i1 < lhs.endIndex {
            let b1 = lhs[i1], b2 = rhs[i2]
            if b1 != b2 {
                let l1 = (b1 >= 0x41 && b1 <= 0x5A) ? (b1 &+ 0x20) : b1
                let l2 = (b2 >= 0x41 && b2 <= 0x5A) ? (b2 &+ 0x20) : b2
                if l1 != l2 { return false }
            }
            lhs.formIndex(after: &i1)
            rhs.formIndex(after: &i2)
        }
        return true
    }

    private static func rawPathComponents(_ path: String) -> [String] {
        if path == "/" { return ["/"] }
        if path.utf8.first == 0x2F { return ["/"] + path.dropFirst().split(separator: "/").map(String.init) }
        return URL(fileURLWithPath: path).standardizedFileURL.pathComponents
    }

    private static func normalizedComponents(_ raw: [String], foldCase: Bool) -> [String] {
        raw.map { component in
            let norm = isASCII(component.utf8) ? component : component.precomposedStringWithCanonicalMapping
            return foldCase ? norm.folding(options: [.caseInsensitive], locale: posixLocale) : norm
        }
    }

    private static func mountPoint(forPath path: String) -> String? {
        var fs = statfs()
        guard path.withCString({ statfs($0, &fs) == 0 }) else { return nil }
        let cap = MemoryLayout.size(ofValue: fs.f_mntonname)
        return withUnsafePointer(to: &fs.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: cap) { String(cString: $0) }
        }
    }

    private static func volumePrefixKey(forStandardizedPath path: String) -> String {
        guard path.utf8.first == 0x2F, path.utf8.count > 1 else { return "/" }
        let utf8 = path.utf8
        guard let slash1 = utf8[utf8.index(after: utf8.startIndex)...].firstIndex(of: 0x2F) else { return path }
        let first = String(path[..<slash1])
        if first == "/Volumes" || first == "/private" {
            let after = utf8.index(after: slash1)
            if after < utf8.endIndex { return String(path[..<(utf8[after...].firstIndex(of: 0x2F) ?? utf8.endIndex)]) }
        } else if first == "/System", path.hasPrefix("/System/Volumes/") {
            let after = utf8.index(utf8.startIndex, offsetBy: 16)
            if after < utf8.endIndex { return String(path[..<(utf8[after...].firstIndex(of: 0x2F) ?? utf8.endIndex)]) }
        }
        return first
    }

    private static func volumeSupportsCaseSensitiveNames(forStandardizedPath path: String) -> Bool? {
        guard path.utf8.first == 0x2F else { return nil }
        let key = volumePrefixKey(forStandardizedPath: path)
        if let cached: Bool = {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            for mount in nonStandardMountPrefixes where path == mount
                || (path.utf8.count > mount.utf8.count && path.utf8.starts(with: mount.utf8)
                    && path.utf8[path.utf8.index(path.utf8.startIndex, offsetBy: mount.utf8.count)] == 0x2F) {
                if let value = mountCaseSensitivityCache[mount] { return value }
            }
            return prefixCaseSensitivityCache[key]
        }() { return cached }

        var candidate = path
        while true {
            if let mount = mountPoint(forPath: candidate) {
                cacheLock.lock()
                var resolved = mountCaseSensitivityCache[mount]
                cacheLock.unlock()
                if resolved == nil {
                    resolved = try? URL(fileURLWithPath: candidate).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
                }
                guard let value = resolved else { return nil }
                let keyMatchesMount = mountPoint(forPath: key) == mount
                cacheLock.lock()
                mountCaseSensitivityCache[mount] = value
                if keyMatchesMount {
                    prefixCaseSensitivityCache[key] = value
                } else if mount != "/", !nonStandardMountPrefixes.contains(mount) {
                    nonStandardMountPrefixes.append(mount)
                    nonStandardMountPrefixes.sort { $0.utf8.count > $1.utf8.count }
                }
                cacheLock.unlock()
                return value
            }
            if candidate == "/" { return nil }
            guard let lastSlash = candidate.lastIndex(of: "/") else { return nil }
            candidate = lastSlash == candidate.startIndex ? "/" : String(candidate[..<lastSlash])
        }
    }
}
