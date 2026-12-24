import Foundation
import SwiftUI
import WeiBeiCore

enum ConfirmedFileImportStage: Equatable, Sendable { case preparing, reviewing, importing, finished }

enum ConfirmedFileImportDisposition: Equatable, Sendable { case ready, duplicate, conflict(suggestedFileName: String) }

struct ConfirmedFileImportCandidate: Identifiable, Equatable, Sendable {
    let sourceURL: URL
    var disposition: ConfirmedFileImportDisposition
    var existingCopy: URL?
    var id: String { sourceURL.path }
}

struct ConfirmedFileImportFailure: Identifiable, Equatable, Sendable {
    let sourceURL: URL, message: String
    var id: String { sourceURL.path }
}

struct PendingConfirmedFileImport: Sendable {
    var sourceURLs: [URL]
    var courseID: UUID?
    var importsMarkdownAsNotes: Bool
    var securityScopedURLs: [URL]
    var temporaryDirectories: [URL] = []
}

struct ConfirmedFileImportBatch: Identifiable, Equatable, Sendable {
    let id: UUID
    var sourceURLs: [URL], sourceFolderNames: [String]
    var courseID: UUID?
    var importsMarkdownAsNotes: Bool
    var stage: ConfirmedFileImportStage = .preparing
    var candidates: [ConfirmedFileImportCandidate] = [], unsupportedNames: [String] = []
    var importedItems: [StudyItem] = [], successfulCopiesByOriginalName: [String: [URL]] = [:]
    var failures: [ConfirmedFileImportFailure] = []
    var previousDuplicateCount = 0, previousUnsupportedCount = 0, completed = 0, total = 0
    var currentFileName: String? = nil, stopped = false, destinationError: String? = nil, pendingSourceURLs: [URL] = []

    var role: CourseOwnedFileRole { importsMarkdownAsNotes ? .note : .material }
    var additions: Int { candidates.filter { $0.disposition != .duplicate }.count }
    var skippedCount: Int { duplicateCount + unsupportedCount }
    var duplicateCount: Int { previousDuplicateCount + candidates.filter { $0.disposition == .duplicate }.count }
    var unsupportedCount: Int { previousUnsupportedCount + unsupportedNames.count }
}

extension WorkspaceStore {
    @discardableResult
    func receiveTransferredFiles(_ providers: [NSItemProvider], sourceURLs: [URL], courseID: UUID? = nil) -> Bool {
        WeiBeiDroppedFileURLs.loadTransferredFiles(providers, sourceURLs: sourceURLs) { [weak self] result in
            guard let self else { return result.release() }
            self.receiveTransferredFileResult(result, courseID: courseID)
        }
    }

    func receiveTransferredFileResult(_ result: WeiBeiDroppedFileResult, courseID: UUID? = nil) {
        handleDroppedResult(result, courseID: courseID, asNotes: false, verbZh: "读取", includeTempDirs: true)
    }

    @discardableResult
    func receiveDroppedFiles(_ providers: [NSItemProvider], courseID: UUID? = nil, asNotes: Bool = false) -> Bool {
        WeiBeiDroppedFileURLs.load(providers) { [weak self] result in
            guard let self else { return result.release() }
            self.handleDroppedResult(result, courseID: courseID, asNotes: asNotes, verbZh: "接收", includeTempDirs: false)
        }
    }

    private func handleDroppedResult(_ result: WeiBeiDroppedFileResult, courseID: UUID?, asNotes: Bool, verbZh: String, includeTempDirs: Bool) {
        if !result.urls.isEmpty {
            prepareConfirmedFileImport(result.urls, courseID: courseID, asNotes: asNotes,
                                       securityScopedURLs: result.securityScopedURLs, temporaryDirectories: includeTempDirs ? result.temporaryDirectories : [])
        } else if includeTempDirs { result.release() }
        if !result.failures.isEmpty {
            importantOperationError = ui("未能\(verbZh) \(result.failures.count) 个拖入文件，请重试。", "Could not receive \(result.failures.count) dropped file(s). Please try again.")
        }
    }

    private func releaseImportResources(scopes: [URL], tempDirs: [URL]) {
        scopes.forEach(courseSecurityScopeStopper)
        WeiBeiDroppedFileURLs.removeTemporaryDirectories(tempDirs)
    }

    func prepareConfirmedFileImport(
        _ urls: [URL], courseID: UUID? = nil, asNotes: Bool = false,
        securityScopedURLs: [URL] = [], temporaryDirectories: [URL] = []
    ) {
        guard !urls.isEmpty else { return releaseImportResources(scopes: securityScopedURLs, tempDirs: temporaryDirectories) }
        if confirmedFileImport?.stage == .importing {
            return enqueuePendingConfirmedFileImport(urls, courseID: courseID, asNotes: asNotes, securityScopedURLs: securityScopedURLs, temporaryDirectories: temporaryDirectories)
        }
        dismissConfirmedFileImport()
        startConfirmedBatch(urls: urls, courseID: courseID, asNotes: asNotes, scopes: securityScopedURLs, tempDirs: temporaryDirectories)
    }

    private func startConfirmedBatch(urls: [URL], courseID: UUID?, asNotes: Bool, scopes: [URL], tempDirs: [URL], pendingURLs: [URL] = []) {
        (confirmedFileImportSecurityScopes, confirmedFileImportTemporaryDirectories) = (scopes, tempDirs)
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.map(\.lastPathComponent)
        confirmedFileImport = ConfirmedFileImportBatch(
            id: UUID(), sourceURLs: urls, sourceFolderNames: folders,
            courseID: courseID, importsMarkdownAsNotes: asNotes, pendingSourceURLs: pendingURLs
        )
        refreshConfirmedFileImportPlan()
    }

    func receiveExternalFileForConfirmedImport(_ url: URL) {
        if confirmedFileImport?.stage == .importing { return enqueuePendingConfirmedFileImport([url]) }
        if var batch = confirmedFileImport, batch.courseID == nil, !batch.importsMarkdownAsNotes, batch.stage == .preparing || batch.stage == .reviewing {
            if !batch.sourceURLs.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
                batch.sourceURLs.append(url)
                confirmedFileImport = batch
                refreshConfirmedFileImportPlan()
            }
            return
        }
        prepareConfirmedFileImport([url])
    }

    func setConfirmedFileImportDestination(courseID: UUID?) {
        guard var batch = confirmedFileImport, batch.stage == .reviewing || batch.stage == .preparing else { return }
        batch.courseID = courseID
        confirmedFileImport = batch
        refreshConfirmedFileImportPlan()
    }

    func selectNewCourseForConfirmedFileImport(_ courseID: UUID) { setConfirmedFileImportDestination(courseID: courseID) }

    func dismissConfirmedFileImport() {
        confirmedFileImportTask?.cancel()
        releaseImportResources(scopes: confirmedFileImportSecurityScopes, tempDirs: confirmedFileImportTemporaryDirectories)
        pendingConfirmedFileImports.forEach { releaseImportResources(scopes: $0.securityScopedURLs, tempDirs: $0.temporaryDirectories) }
        (confirmedFileImportTask, confirmedFileImportSecurityScopes, confirmedFileImportTemporaryDirectories, pendingConfirmedFileImports, confirmedFileImportStopRequested, confirmedFileImport) =
            (nil, [], [], [], false, nil)
    }

    func stopConfirmedFileImport() {
        if confirmedFileImport?.stage == .importing { confirmedFileImportStopRequested = true }
    }

    func continuePendingConfirmedFileImport(abandoningFailures: Bool = false) {
        guard let batch = confirmedFileImport, batch.stage == .finished,
              !pendingConfirmedFileImports.isEmpty, batch.failures.isEmpty || abandoningFailures else { return }
        let req = pendingConfirmedFileImports.removeFirst()
        releaseImportResources(scopes: confirmedFileImportSecurityScopes, tempDirs: confirmedFileImportTemporaryDirectories)
        startConfirmedBatch(urls: req.sourceURLs, courseID: req.courseID, asNotes: req.importsMarkdownAsNotes,
                            scopes: req.securityScopedURLs, tempDirs: req.temporaryDirectories, pendingURLs: pendingConfirmedFileImports.flatMap(\.sourceURLs))
    }

    private func enqueuePendingConfirmedFileImport(
        _ urls: [URL], courseID: UUID? = nil, asNotes: Bool = false,
        securityScopedURLs: [URL] = [], temporaryDirectories: [URL] = []
    ) {
        guard var batch = confirmedFileImport, batch.stage == .importing else {
            return releaseImportResources(scopes: securityScopedURLs, tempDirs: temporaryDirectories)
        }
        let pathOf: (URL) -> String = { $0.standardizedFileURL.path }, matches: (UUID?, Bool) -> Bool = { $0 == courseID && $1 == asNotes }
        var known = Set((matches(batch.courseID, batch.importsMarkdownAsNotes) ? batch.sourceURLs : []).map(pathOf))
        pendingConfirmedFileImports.filter { matches($0.courseID, $0.importsMarkdownAsNotes) }.forEach { known.formUnion($0.sourceURLs.map(pathOf)) }
        let accepted = urls.filter { known.insert(pathOf($0)).inserted }, acceptedPaths = Set(accepted.map(pathOf))
        let acceptedDirs = temporaryDirectories.filter { dir in accepted.contains { pathOf($0.deletingLastPathComponent()) == pathOf(dir) } }
        releaseImportResources(scopes: securityScopedURLs.filter { !acceptedPaths.contains(pathOf($0)) }, tempDirs: temporaryDirectories.filter { !acceptedDirs.contains($0) })
        guard !accepted.isEmpty else { return }
        pendingConfirmedFileImports.append(PendingConfirmedFileImport(
            sourceURLs: accepted, courseID: courseID, importsMarkdownAsNotes: asNotes,
            securityScopedURLs: securityScopedURLs.filter { acceptedPaths.contains(pathOf($0)) }, temporaryDirectories: acceptedDirs
        ))
        batch.pendingSourceURLs = pendingConfirmedFileImports.flatMap(\.sourceURLs)
        confirmedFileImport = batch
    }

    func prepareInitialCourseImportAfterEntryDismissal(_ urls: [URL], courseID: UUID) {
        guard !urls.isEmpty else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.prepareConfirmedFileImport(urls, courseID: courseID)
        }
    }

    func retryFailedConfirmedFileImport() {
        guard let batch = confirmedFileImport, batch.stage == .finished, !batch.failures.isEmpty else { return }
        confirmedFileImport = ConfirmedFileImportBatch(
            id: batch.id, sourceURLs: batch.failures.map(\.sourceURL), sourceFolderNames: batch.sourceFolderNames,
            courseID: batch.courseID, importsMarkdownAsNotes: batch.importsMarkdownAsNotes,
            importedItems: batch.importedItems, successfulCopiesByOriginalName: batch.successfulCopiesByOriginalName,
            previousDuplicateCount: batch.duplicateCount, previousUnsupportedCount: batch.unsupportedCount, pendingSourceURLs: batch.pendingSourceURLs
        )
        refreshConfirmedFileImportPlan()
    }

    func confirmFileImport() {
        guard var batch = confirmedFileImport, batch.stage == .reviewing, !batch.candidates.isEmpty, batch.destinationError == nil else { return }
        let preflightFailures = batch.failures
        (batch.stage, batch.failures, batch.completed, batch.total, batch.currentFileName, batch.stopped) =
            (.importing, [], 0, batch.candidates.count + batch.unsupportedNames.count, nil, false)
        (confirmedFileImportStopRequested, confirmedFileImport) = (false, batch)
        let initialBatch = batch
        confirmedFileImportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var batch = initialBatch, imported = batch.importedItems, failures = preflightFailures, completed = batch.unsupportedNames.count
            @MainActor func recordSuccess(_ item: StudyItem, originalName: String) {
                if !imported.contains(where: { $0.id == item.id }) { imported.append(item) }
                if let copied = resolvedLibraryURL(for: item) { batch.successfulCopiesByOriginalName[originalName, default: []].append(copied) }
            }
            for (index, planned) in batch.candidates.enumerated() {
                if confirmedFileImportStopRequested {
                    batch.stopped = true
                    break
                }
                var candidate = planned
                let fileName = candidate.sourceURL.lastPathComponent
                (batch.currentFileName, batch.completed) = (fileName, completed)
                publishConfirmedFileImportProgress(batch)
                defer {
                    completed += 1
                    batch.completed = completed
                    publishConfirmedFileImportProgress(batch)
                }
                do {
                    var prior = batch.successfulCopiesByOriginalName[fileName, default: []]
                    if let existing = planned.existingCopy { prior.append(existing) }
                    if candidate.disposition == .duplicate || !prior.isEmpty {
                        candidate.disposition = .ready
                        candidate.disposition = try await revalidatedDuplicateDisposition(candidate.sourceURL, batch: batch, successfulCopies: prior)
                        if candidate.disposition != .duplicate { candidate.existingCopy = nil }
                        batch.candidates[index] = candidate
                        if candidate.disposition == .duplicate { continue }
                    }
                    recordSuccess(try await importConfirmedFile(candidate, batch: batch), originalName: fileName)
                } catch {
                    if let recovered = await recoverConfirmedCourseImport(candidate, batch: batch) {
                        recordSuccess(recovered, originalName: fileName)
                        continue
                    }
                    WeiBeiLog.workspace.error(
                        "code=confirmed_import_failed underlying=\(WeiBeiLog.code(error), privacy: .public) path=\(candidate.sourceURL.path, privacy: .private) detail=\(WeiBeiLog.truncated(error.localizedDescription), privacy: .private)"
                    )
                    failures.append(ConfirmedFileImportFailure(sourceURL: candidate.sourceURL, message: confirmedImportFailureMessage(error)))
                }
            }
            (batch.stage, batch.currentFileName, batch.importedItems, batch.failures, batch.completed) = (.finished, nil, imported, failures, completed)
            batch.stopped = batch.stopped || confirmedFileImportStopRequested
            (confirmedFileImportStopRequested, confirmedFileImportTask) = (false, nil)
            settleConfirmedFileImport(batch)
        }
    }

    private func publishConfirmedFileImportProgress(_ batch: ConfirmedFileImportBatch) {
        var next = batch
        if let current = confirmedFileImport, current.id == batch.id {
            for url in current.pendingSourceURLs where !next.pendingSourceURLs.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
                next.pendingSourceURLs.append(url)
            }
        }
        confirmedFileImport = next
    }

    private func settleConfirmedFileImport(_ batch: ConfirmedFileImportBatch) {
        guard confirmedFileImport?.id == batch.id else { return }
        publishConfirmedFileImportProgress(batch)
        guard let settled = confirmedFileImport, settled.id == batch.id, settled.failures.isEmpty, settled.pendingSourceURLs.isEmpty else { return }
        if settled.stopped {
            let remaining = max(0, settled.total - settled.completed)
            dismissConfirmedFileImport()
            return showTransientNoteStatus(remaining > 0
                ? ui("导入已停止；\(remaining) 份未导入。", "Import stopped; \(remaining) item(s) were not imported.")
                : ui("导入已停止；已完成的导入仍然保留。", "Import stopped. Completed imports were kept."))
        }
        var feedback = confirmedImportCompletionFeedback(settled)
        let renamed = settled.successfulCopiesByOriginalName.flatMap { name, urls in
            urls.compactMap { $0.lastPathComponent == name ? nil : $0.lastPathComponent }
        }.sorted()
        if !renamed.isEmpty {
            let names = renamed.joined(separator: ui("、", ", "))
            let detail = ui("已新增 \(settled.importedItems.count) 份，同名文件保存为 \(names)", "\(settled.importedItems.count) added. Renamed to \(names)")
            feedback = [detail, feedback].compactMap { $0 }.joined(separator: " · ")
        }
        if settled.importedItems.count == 1 { openSingleConfirmedImport() }
        else if !settled.importedItems.isEmpty { showConfirmedImportBatch() }
        else { dismissConfirmedFileImport() }
        if let feedback { showTransientNoteStatus(feedback) }
    }

    private func confirmedImportCompletionFeedback(_ batch: ConfirmedFileImportBatch) -> String? {
        let (d, u) = (batch.duplicateCount, batch.unsupportedCount)
        return switch (batch.importedItems.isEmpty, d > 0, u > 0) {
        case (true, true, true): ui("没有新增内容；\(d) 个已存在，\(u) 个格式不支持。", "Nothing new was imported. \(d) already existed and \(u) had unsupported formats.")
        case (true, true, false): ui("这 \(d) 份\(batch.importsMarkdownAsNotes ? "笔记" : "资料")已存在，未重复导入。", "These \(d) \(batch.importsMarkdownAsNotes ? "notes" : "materials") already exist and were not imported again.")
        case (true, false, true): ui("没有可导入的文件；\(u) 个格式不支持。", "No files could be imported; \(u) had unsupported formats.")
        case (true, false, false): ui("所选内容没有可导入的文件。", "The selected content has no importable files.")
        case (false, true, true): ui("\(d) 个已存在未重复导入，\(u) 个格式不支持。", "\(d) already existed and were not imported again; \(u) had unsupported formats.")
        case (false, true, false): ui("\(d) 个已存在，未重复导入。", "\(d) already existed and were not imported again.")
        case (false, false, true): ui("\(u) 个格式不支持，未导入。", "\(u) had unsupported formats and were not imported.")
        case (false, false, false): nil
        }
    }

    func openSingleConfirmedImport() {
        guard let batch = confirmedFileImport, batch.importedItems.count == 1, let item = batch.importedItems.first else { return }
        if let courseID = batch.courseID {
            _ = batch.importsMarkdownAsNotes ? openCourseNote(item.id, in: courseID) : openCourseMaterial(item.id, in: courseID)
        } else {
            if courseWorkspacePresented { dismissCourseWorkspace() }
            selectMeasured(itemID: item.id, opensNotebook: batch.importsMarkdownAsNotes)
        }
        dismissConfirmedFileImport()
    }

    func showConfirmedImportBatch() {
        guard let batch = confirmedFileImport, !batch.importedItems.isEmpty else { return }
        librarySearch = ""
        if let courseID = batch.courseID { activateCourse(courseID) }
        recentlyImportedItemIDs = Set(batch.importedItems.map(\.id))
        recentlyImportedClearTask?.cancel()
        recentlyImportedClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.recentlyImportedItemIDs = [] }
        }
        if courseWorkspacePresented { dismissCourseWorkspace(restoringFocus: false) }
        revealLibrary()
        dismissConfirmedFileImport()
    }

    private func confirmedImportDestination(for batch: ConfirmedFileImportBatch) -> URL? {
        batch.courseID.map { courseRootURL(for: $0)?.appendingPathComponent(batch.role.directoryName, isDirectory: true) }
            ?? courseLibraryRootURL?.appendingPathComponent(batch.role.commonDirectoryName, isDirectory: true)
    }

    private func refreshConfirmedFileImportPlan() {
        guard var batch = confirmedFileImport else { return }
        confirmedFileImportTask?.cancel()
        (batch.stage, batch.candidates, batch.unsupportedNames, batch.destinationError) = (.preparing, [], [], nil)
        confirmedFileImport = batch
        guard let destination = confirmedImportDestination(for: batch) else {
            (batch.stage, batch.destinationError) = (.reviewing, ui("目标文件夹当前不可用，请先重新连接资料库或课程文件夹。", "The destination folder is unavailable. Reconnect the library or course folder first."))
            return confirmedFileImport = batch
        }
        let (batchID, urls, asNotes, copies) = (batch.id, batch.sourceURLs, batch.importsMarkdownAsNotes, batch.successfulCopiesByOriginalName)
        confirmedFileImportTask = Task { @MainActor [weak self] in
            let plan = await Task.detached(priority: .userInitiated) {
                Self.makeConfirmedFileImportPlan(urls: urls, destination: destination, markdownOnly: asNotes, successfulCopiesByOriginalName: copies)
            }.value
            guard let self, !Task.isCancelled, var current = confirmedFileImport, current.id == batchID else { return }
            let readErr = self.ui("暂时无法读取源文件，请重试。", "The source file cannot be read right now. Please try again.")
            (current.stage, current.candidates, current.unsupportedNames) = (.reviewing, plan.candidates, plan.unsupportedNames)
            current.failures = plan.unavailableSourceURLs.map { ConfirmedFileImportFailure(sourceURL: $0, message: readErr) }
            confirmedFileImportTask = nil
            if current.candidates.isEmpty, current.failures.isEmpty, current.pendingSourceURLs.isEmpty {
                confirmedFileImport = current
                let feedback = confirmedImportCompletionFeedback(current)
                dismissConfirmedFileImport()
                if let feedback { showTransientNoteStatus(feedback) }
            } else {
                if current.candidates.isEmpty { current.stage = .finished }
                confirmedFileImport = current
            }
        }
    }

    nonisolated private static func identicalPriorCopy(_ sourceURL: URL, in resolvedDest: URL, copies: [URL]) -> URL? {
        copies.first { copy in
            guard CourseProjectPathPolicy.isSame(copy.deletingLastPathComponent().resolvingSymlinksInPath(), resolvedDest),
                  let info = try? URL(fileURLWithPath: copy.path).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true else { return false }
            return (try? ImportFileCopy.sourceHasIdenticalImportedContents(sourceURL, at: copy)) == true
        }
    }

    // Only a conflict needs a search for earlier "Name 2.ext" copies. Read the folder once
    // per review, including later copies if the user has removed a lower-numbered one.
    nonisolated private static func numberedCopies(in directory: URL) -> [String: [URL]] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var copies: [String: [URL]] = [:]
        for url in files {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let space = stem.lastIndex(of: " "), space != stem.startIndex else { continue }
            let suffix = stem[stem.index(after: space)...]
            guard let number = Int(suffix), number >= 2, String(number) == suffix else { continue }
            let name = stem[..<space] + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
            copies[String(name), default: []].append(url)
        }
        return copies
    }

    nonisolated static func makeConfirmedFileImportPlan(
        urls: [URL], destination: URL, markdownOnly: Bool, successfulCopiesByOriginalName: [String: [URL]] = [:]
    ) -> (candidates: [ConfirmedFileImportCandidate], unsupportedNames: [String], unavailableSourceURLs: [URL]) {
        let expansion = CourseProjectFileWorker.expandedImportSelection(from: urls, markdownOnly: markdownOnly)
        var candidates: [ConfirmedFileImportCandidate] = [], reservedNames = Set<String>(), reservedByName: [String: [URL]] = [:]
        let resolvedDest = destination.resolvingSymlinksInPath()
        var earlierCopies: [String: [URL]]?
        for url in expansion.supported {
            let name = url.lastPathComponent
            let collision = try? ImportFileCopy.collision(from: url, into: destination)
            var copies = successfulCopiesByOriginalName[name, default: []]
            if case .conflict = collision {
                if earlierCopies == nil { earlierCopies = numberedCopies(in: resolvedDest) }
                copies.append(contentsOf: earlierCopies?[name] ?? [])
            }
            let existing = collision == .duplicate ? nil : identicalPriorCopy(url, in: resolvedDest, copies: copies)
            if collision == .duplicate || existing != nil
                || reservedByName[name, default: []].contains(where: { (try? ImportFileCopy.sourcesHaveIdenticalImportedContents($0, url)) == true }) {
                candidates.append(ConfirmedFileImportCandidate(sourceURL: url, disposition: .duplicate, existingCopy: existing))
                continue
            }
            let target = nextConfirmedImportTargetName(for: url, in: destination, reserved: reservedNames)
            reservedNames.insert(target)
            reservedByName[name, default: []].append(url)
            candidates.append(ConfirmedFileImportCandidate(sourceURL: url, disposition: target == name ? .ready : .conflict(suggestedFileName: target)))
        }
        return (candidates, expansion.unsupportedNames.sorted(), expansion.unavailableSourceURLs)
    }

    nonisolated private static func nextConfirmedImportTargetName(for sourceURL: URL, in directory: URL, reserved: Set<String>) -> String {
        let preferred = sourceURL.lastPathComponent
        let available: (String) -> Bool = { !reserved.contains($0) && !FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
        if available(preferred) { return preferred }
        let stem = sourceURL.deletingPathExtension().lastPathComponent, ext = sourceURL.pathExtension
        let format: (String) -> String = { ext.isEmpty ? "\(stem) \($0)" : "\(stem) \($0).\(ext)" }
        return (2...9_999).lazy.map { format("\($0)") }.first(where: available) ?? format(UUID().uuidString.lowercased())
    }

    private func revalidatedDuplicateDisposition(_ sourceURL: URL, batch: ConfirmedFileImportBatch, successfulCopies: [URL]) async throws -> ConfirmedFileImportDisposition {
        guard let dest = confirmedImportDestination(for: batch) else { throw CocoaError(.fileNoSuchFile) }
        return try await Task.detached(priority: .userInitiated) {
            if Self.identicalPriorCopy(sourceURL, in: dest.resolvingSymlinksInPath(), copies: successfulCopies) != nil { return .duplicate }
            return switch try ImportFileCopy.collision(from: sourceURL, into: dest) {
            case .available: .ready
            case .duplicate: .duplicate
            case .conflict(let suggested): .conflict(suggestedFileName: suggested)
            }
        }.value
    }

    private func importConfirmedFile(_ candidate: ConfirmedFileImportCandidate, batch: ConfirmedFileImportBatch) async throws -> StudyItem {
        if let courseID = batch.courseID {
            let resolution: CourseFileConflictResolution = if case .conflict(let suggested) = candidate.disposition { .keepBoth(preferredFileName: suggested) } else { .cancel }
            return try await importFileIntoCourse(candidate.sourceURL, courseID: courseID, role: batch.role, conflictResolution: resolution).item
        }
        guard let root = courseLibraryRootURL else { throw CocoaError(.fileNoSuchFile) }
        let copiedURL = try await copyExternalFileIntoLibrary(root: root, sourceURL: candidate.sourceURL, isNote: batch.importsMarkdownAsNotes)
        guard let item = applyImportedCommonFiles([(copiedURL, batch.importsMarkdownAsNotes)], selectsFirstImportedItem: false, reclassifiesExistingMarkdown: false).first else {
            throw CocoaError(.fileWriteUnknown)
        }
        return item
    }

    private func confirmedImportFailureMessage(_ error: Error) -> String {
        if error is CancellationError { return ui("已按你的选择保留原文件，未执行替换。", "The original file was kept as you chose; it was not replaced.") }
        return switch (error as? CocoaError)?.code {
        case .fileNoSuchFile, .fileReadNoSuchFile:
            ui("文件已移动、删除或暂时无法访问。请恢复文件后重试。", "The file was moved, deleted, or is temporarily unavailable. Restore it, then retry.")
        case .fileReadNoPermission, .fileWriteNoPermission:
            ui("没有读取来源或写入目标的权限。请重新选择可访问的文件夹后重试。", "WeiBei cannot read the source or write to the destination. Re-select an accessible folder, then retry.")
        default:
            ui("复制或登记没有完成，原文件仍保留。请检查文件与目标文件夹后重试。", "Copying or registration did not finish. The original is still kept. Check the file and destination, then retry.")
        }
    }

    private func recoverConfirmedCourseImport(_ candidate: ConfirmedFileImportCandidate, batch: ConfirmedFileImportBatch) async -> StudyItem? {
        guard case .ready = candidate.disposition, let courseID = batch.courseID, let dest = confirmedImportDestination(for: batch),
              (try? ImportFileCopy.collision(from: candidate.sourceURL, into: dest)) == .duplicate else { return nil }
        _ = await reconcileCourseFilesNow(courseID: courseID)
        return importedItems.first { $0.storage == .courseOwned(ownerCourseID: courseID, relativePath: "\(batch.role.directoryName)/\(candidate.sourceURL.lastPathComponent)") }
    }
}

struct ConfirmedFileImportView: View {
    @State private var showsDestinations = false
#if targetEnvironment(macCatalyst)
    @FocusState private var reviewFocused: Bool
#endif
    @EnvironmentObject private var store: WorkspaceStore
    @State private var creatingCourse = false
    @State private var measuredBodyHeight: CGFloat = 0

    private static let bodyWidth: CGFloat = 396, maximumBodyHeight: CGFloat = 300

    private struct SummaryRow: Identifiable {
        let id, icon, title: String, detail: String?, tint: Color?
        var detailColor: Color = WeiBeiTheme.secondaryInk
        var sourcePath: String?
    }

    var body: some View {
        let batch = store.confirmedFileImport
        VStack(alignment: .leading, spacing: 0) {
            if let batch, batch.stage == .reviewing, showsDestinations {
                destinationChoices(batch)
            } else if let batch {
                ScrollView {
                    stageContent(batch).frame(width: Self.bodyWidth, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredBodyHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: Self.bodyWidth, height: measuredBodyHeight > 0 ? min(Self.maximumBodyHeight, max(1, ceil(measuredBodyHeight))) : nil)
                .frame(maxHeight: Self.maximumBodyHeight).clipped().padding(.horizontal, 22).padding(.top, 22)
                footer(batch).padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 22)
            }
        }
        .frame(width: 440, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
#if targetEnvironment(macCatalyst)
        .modifier(CatalystIndependentSheetFitting(color: WeiBeiNativePalette.paper()))
#endif
        .background(WeiBeiGlassForegroundSheet(mode: store.appearanceMode))
        .background(WeiBeiThemeBackdrop(mode: store.appearanceMode))
        .foregroundStyle(WeiBeiTheme.ink).preferredColorScheme(store.appearanceMode.colorScheme)
        .modifier(WeiBeiFittedSheetPresentation()).interactiveDismissDisabled(batch?.stage == .importing)
        .modifier(UserOperationRiskPresenter(choices: store.userOperationRisks, context: .fileImport))
        .sheet(isPresented: $creatingCourse) {
            CourseProjectEntrySheet(cancel: { creatingCourse = false }, openCourse: {
                creatingCourse = false
                store.selectNewCourseForConfirmedFileImport($0)
            }, allowsInitialImport: false).environmentObject(store)
        }
    }

    @ViewBuilder
    private func stageContent(_ batch: ConfirmedFileImportBatch) -> some View {
        switch batch.stage {
        case .preparing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(store.ui("正在核对文件与目标…", "Checking files and destination…")).weiBeiText(13).foregroundStyle(WeiBeiTheme.secondaryInk)
            }.frame(maxWidth: .infinity, alignment: .leading)
        case .reviewing:
            VStack(alignment: .leading, spacing: 14) {
                fileSummary(batch)
                destinationPicker(batch)
                if let error = batch.destinationError {
                    Label(error, systemImage: "exclamationmark.triangle").weiBeiText(12).foregroundStyle(WeiBeiTheme.failure).fixedSize(horizontal: false, vertical: true)
                }
            }
        case .importing:
            VStack(alignment: .leading, spacing: 12) {
                if let current = batch.currentFileName { Text(current).weiBeiText(13).lineLimit(2) }
                ProgressView(value: Double(batch.completed), total: Double(max(1, batch.total))).tint(WeiBeiTheme.accent)
                Text("\(batch.completed) / \(batch.total)").weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
            }
        case .finished: result(batch)
        }
    }

    private func secondaryNote(_ text: String) -> some View {
        Text(text).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }

    private func dialogButton(_ title: String, primary: Bool = false, shortcut: KeyboardShortcut? = nil, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        let base = Button(title, action: action).buttonStyle(WeiBeiDialogButtonStyle(prominence: primary ? .primary : .secondary)).disabled(disabled)
        return Group { if let shortcut { base.keyboardShortcut(shortcut) } else { base } }
    }

    private func footer(_ batch: ConfirmedFileImportBatch) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            switch batch.stage {
            case .preparing, .reviewing:
                dialogButton(store.ui("取消", "Cancel"), shortcut: .cancelAction) { store.dismissConfirmedFileImport() }
                if batch.stage == .reviewing {
                    dialogButton(store.ui("导入", "Import"), primary: true, shortcut: .defaultAction,
                                 disabled: batch.candidates.isEmpty || batch.destinationError != nil) { store.confirmFileImport() }
                        .accessibilityIdentifier("import-confirm")
#if targetEnvironment(macCatalyst)
                        // The destination picker replaces the footer. Restore a local
                        // Return target when the review controls are mounted again.
                        .focusable().focused($reviewFocused)
                        .onAppear { reviewFocused = true }
                        .onKeyPress(keys: [.return], phases: .down) { key in
                            guard key.modifiers.isEmpty, !batch.candidates.isEmpty, batch.destinationError == nil else { return .ignored }
                            store.confirmFileImport()
                            return .handled
                        }
#endif
                }
            case .importing: dialogButton(store.ui("停止剩余导入", "Stop Remaining")) { store.stopConfirmedFileImport() }
            case .finished:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { resultButtons(batch) }
                    VStack(alignment: .trailing, spacing: 8) { resultButtons(batch) }
                }
            }
        }
    }

    private func fileSummary(_ batch: ConfirmedFileImportBatch) -> some View {
        let unsupportedDetail = batch.importsMarkdownAsNotes ? store.ui("仅支持 Markdown", "Markdown only") : store.ui("格式不支持", "Unsupported format")
        let grouped = Dictionary(grouping: batch.candidates.map(\.sourceURL) + batch.failures.map(\.sourceURL)) { $0.lastPathComponent.lowercased() }
        func sourceTitle(_ url: URL) -> String {
            let name = url.lastPathComponent
            guard let peers = grouped[name.lowercased()], peers.count > 1 else { return name }
            var depth = 2
            while depth < url.pathComponents.count && peers.contains(where: {
                $0 != url && $0.pathComponents.suffix(depth).elementsEqual(url.pathComponents.suffix(depth))
            }) { depth += 1 }
            return url.pathComponents.suffix(depth).joined(separator: "/")
        }
        let rows: [SummaryRow] = batch.candidates.map { c in
            let detail: (String, Color)? = switch c.disposition {
            case .ready: nil
            case .duplicate:
                if let existing = c.existingCopy?.lastPathComponent, existing != c.sourceURL.lastPathComponent {
                    (store.ui("已保存为 \(existing)", "Already saved as \(existing)"), WeiBeiTheme.tertiaryInk)
                } else { (store.ui("已存在", "Already exists"), WeiBeiTheme.tertiaryInk) }
            case .conflict(let name): (store.ui("同名，另存为 \(name)", "Name conflict, save as \(name)"), WeiBeiTheme.failure)
            }
            return SummaryRow(id: "c:\(c.id)", icon: StudyItemKind.detect(from: c.sourceURL).systemImage, title: sourceTitle(c.sourceURL),
                              detail: detail?.0, tint: nil, detailColor: detail?.1 ?? WeiBeiTheme.secondaryInk, sourcePath: c.sourceURL.path)
        } + batch.unsupportedNames.enumerated().map {
            SummaryRow(id: "u:\($0):\($1)", icon: "nosign", title: $1, detail: unsupportedDetail, tint: WeiBeiTheme.accent)
        } + batch.failures.map {
            SummaryRow(id: "f:\($0.id)", icon: "exclamationmark.triangle", title: sourceTitle($0.sourceURL), detail: $0.message, tint: WeiBeiTheme.failure, sourcePath: $0.sourceURL.path)
        }
        return VStack(alignment: .leading, spacing: 8) {
            let duplicates = batch.candidates.count - batch.additions
            Text(store.ui("将新增 \(batch.additions) · 已存在 \(duplicates) · 不支持 \(batch.unsupportedNames.count) · 需处理 \(batch.failures.count)",
                          "\(batch.additions) new · \(duplicates) existing · \(batch.unsupportedNames.count) unsupported · \(batch.failures.count) need attention"))
                .weiBeiText(12, weight: .semibold).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider().overlay(WeiBeiTheme.hairline.opacity(0.30)) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: row.icon).weiBeiText(12).foregroundStyle(row.tint ?? WeiBeiTheme.secondaryInk).frame(width: 16).padding(.top, row.tint == nil ? 2 : 0)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title).weiBeiText(13).foregroundStyle(row.tint ?? WeiBeiTheme.ink).lineLimit(2).truncationMode(.middle)
                            if let detail = row.detail {
                                Text(detail).weiBeiText(12, weight: .medium).foregroundStyle(row.tint ?? row.detailColor).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.padding(.vertical, 6).help(row.sourcePath ?? row.title)
                }
            }
        }
    }

    private func commonDestination(_ batch: ConfirmedFileImportBatch) -> String {
        batch.importsMarkdownAsNotes ? store.ui("通用笔记", "Common Notes") : store.ui("通用资料", "Common Materials")
    }

    private func destinationPicker(_ batch: ConfirmedFileImportBatch) -> some View {
        let destTitle = batch.courseID.map { id in store.courses.first(where: { $0.id == id })?.title ?? store.ui("选择课程", "Choose Course") } ?? commonDestination(batch)
        return HStack(spacing: 12) {
            Text(store.ui("导入到", "Import to")).weiBeiText(12, weight: .semibold)
            Spacer(minLength: 0)
            Button { showsDestinations = true } label: {
                HStack(spacing: 6) {
                    Text(destTitle).weiBeiText(13).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.forward").weiBeiText(12, weight: .semibold)
                }
                .foregroundStyle(WeiBeiTheme.ink).padding(.horizontal, 10).frame(height: 30)
                .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.52), stroke: WeiBeiTheme.hairline.opacity(0.3), cornerRadius: 8)
            }.buttonStyle(.plain).accessibilityIdentifier("import-destination")
        }
    }

    private func destinationChoices(_ batch: ConfirmedFileImportBatch) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.ui("导入到", "Import to")).weiBeiText(15, weight: .semibold)
            CourseChoiceList(selected: batch.courseID, common: commonDestination(batch)) { id in
                showsDestinations = false
                store.setConfirmedFileImportDestination(courseID: id)
            }
            Divider()
            HStack {
                Button { showsDestinations = false; creatingCourse = true } label: {
                    Label(store.ui("新建课程…", "Create Course…"), systemImage: "plus")
                }
                .buttonStyle(WeiBeiTextActionButtonStyle())
                .accessibilityIdentifier("import-create-course")
                Spacer()
                dialogButton(store.ui("返回", "Back"), shortcut: .cancelAction) { showsDestinations = false }
                    .accessibilityIdentifier("import-destination-back")
            }
        }
        .padding(22)
    }

    private func result(_ batch: ConfirmedFileImportBatch) -> some View {
        let commonFailure: String? = batch.failures.first.flatMap { first in batch.failures.allSatisfy { $0.message == first.message } ? first.message : nil }
        let p = batch.pendingSourceURLs.count
        let statusNote: String? = switch (batch.stopped, p > 0) {
        case (true, true): store.ui("已停止；\(p) 个文件未处理。已完成的导入已保留，原文件未变。", "Stopped with \(p) file(s) unprocessed. Completed imports were kept and originals are unchanged.")
        case (true, false): store.ui("已停止；已完成的导入仍然保留。", "Stopped. Completed imports were kept.")
        case (false, true): store.ui("另有 \(p) 个文件尚未处理，原文件仍保留。", "\(p) file(s) are still waiting; their originals are unchanged.")
        case (false, false): nil
        }
        let parts: [(Int, String, String)] = [
            (batch.importedItems.count, "个已导入", " imported"), (batch.duplicateCount, "个已存在", " already existed"),
            (batch.unsupportedCount, "个格式不支持", " unsupported"), (batch.failures.count, "个失败", " failed"),
        ].filter { $0.0 > 0 }
        let summary = parts.isEmpty ? store.ui("没有导入文件", "No files imported")
            : store.ui(parts.map { "\($0.0)\($0.1)" }.joined(separator: " · "), parts.map { "\($0.0)\($0.2)" }.joined(separator: " · "))
        return VStack(alignment: .leading, spacing: 14) {
            Text(summary).weiBeiText(13, weight: .semibold)
            if let statusNote { secondaryNote(statusNote) }
            ForEach(batch.importedItems) { item in
                Text(item.url?.lastPathComponent ?? item.title).weiBeiText(12).textSelection(.enabled)
            }
            if !batch.failures.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if let commonFailure { secondaryNote(commonFailure) }
                    ForEach(batch.failures) { f in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.sourceURL.lastPathComponent).weiBeiText(13, weight: .semibold).lineLimit(2).truncationMode(.middle)
                            if commonFailure == nil { secondaryNote(f.message) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func resultButtons(_ batch: ConfirmedFileImportBatch) -> some View {
        let p = batch.pendingSourceURLs.count, hasFailures = !batch.failures.isEmpty
        if p > 0 || hasFailures {
            dialogButton(p > 0 ? store.ui("结束", "End") : store.ui("关闭", "Close")) { store.dismissConfirmedFileImport() }
            if p > 0 && hasFailures {
                dialogButton(store.ui("放弃失败项，继续（\(p)）", "Leave Failures, Continue (\(p))")) { store.continuePendingConfirmedFileImport(abandoningFailures: true) }
            }
            dialogButton(hasFailures ? store.ui("重试失败项", "Retry Failed") : store.ui("继续处理（\(p)）", "Continue (\(p))"), primary: true, shortcut: .defaultAction) {
                if hasFailures { store.retryFailedConfirmedFileImport() } else { store.continuePendingConfirmedFileImport() }
            }
        } else {
            dialogButton(store.ui("关闭", "Close"), primary: true, shortcut: .defaultAction) { store.dismissConfirmedFileImport() }
        }
    }
}
