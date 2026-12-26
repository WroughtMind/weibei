#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import CryptoKit
import Foundation
import WeiBeiCore

enum NoteWriteGateError: LocalizedError {
    case writeRefusedKeepContent, diskChangedAdoptDisk, writeVerificationFailed, backupFailed
    var errorDescription: String? {
        switch self {
        case .writeRefusedKeepContent: "磁盘内容无法确认，写入已暂停以保护正文。"
        case .diskChangedAdoptDisk: "笔记文件已被外部修改，待写内容仍保留在魏碑中。"
        case .writeVerificationFailed: "写入后重读内容不一致，未标记为已保存。"
        case .backupFailed: "磁盘正文又有更新，但无法备份这个新版本。"
        }
    }
}

private enum NoteMarkdownWriteOutcome {
    case written, heldForConflict, unavailable, externalChange, failed(Error, backupFailed: Bool)
}

@MainActor
extension WorkspaceStore {
    private static var lastPersistedAttachmentRefsByPath: [String: Set<String>] = [:]

    func quotedReferenceBlock(text: String, sourceTitle: String, excerptID: UUID? = nil) -> String {
        let quoted = MarkdownSelectionSanitizer.clean(text).split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        let source = ui("来源：\(sourceTitle)", "Source: \(sourceTitle)")
        let footer = excerptID.map { id in
            let label = source.components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\\", with: "&#92;")
                .replacingOccurrences(of: "[", with: "&#91;").replacingOccurrences(of: "]", with: "&#93;")
            return "[\(label)](weibei-source://excerpt/\(id.uuidString))"
        } ?? source
        return ui("> [!quote] 选区摘录", "> [!quote] Selection excerpt") + "\n>\n\(quoted)\n>\n> \(footer)"
    }

    func setNoteCustomDisplayTitle(_ rawTitle: String, for itemID: String) {
        guard let index = importedItems.firstIndex(where: { $0.id == itemID && $0.isNotebookNote }) else { return }
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines), next: String? = trimmed.isEmpty ? nil : trimmed
        guard importedItems[index].customDisplayTitle != next else { return }
        importedItems[index].customDisplayTitle = next
        save()
    }

    func setNoteDraft(_ markdown: String?, for itemID: String) {
        notesByItemID[itemID] = markdown
        courseSidebarTags.noteDraftChanged(itemID: itemID, exists: markdown != nil)
    }

    func replaceNoteDrafts(_ drafts: [String: String]) {
        notesByItemID = drafts
        courseSidebarTags.replacedNoteDrafts(keeping: Set(drafts.keys))
    }

    @discardableResult
    func renameNotebookNote(itemID: String, to rawTitle: String) -> Task<Void, Never>? {
        guard !notebookRenameInFlight else { return nil }
        notebookRenameInFlight = true
        return Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.notebookRenameInFlight = false }
            await self.renameNotebookNoteInTransaction(itemID: itemID, to: rawTitle)
        }
    }

    func renameNotebookNoteInTransaction(itemID: String, to rawTitle: String, allowUnbackedReplacement: Bool = false) async {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            showTransientNoteStatus(ui("笔记名不能为空。", "Note name cannot be empty."))
            return
        }
        guard let initialIndex = importedItems.firstIndex(where: { $0.id == itemID && $0.isNotebookNote }) else { return }
        let oldTitle = displayTitle(for: importedItems[initialIndex])
        await flushPendingNotePersistenceAsync(for: itemID)
        await persistCurrentNoteAsync()
        guard let index = importedItems.firstIndex(where: { $0.id == itemID && $0.isNotebookNote }) else { return }
        guard let oldURL = resolveTrackedImportedFile(at: index).url else {
            showImportantOperationError(ui("找不到这份笔记的当前位置，最新编辑已保留，未执行重命名。", "The current note location could not be found. The latest edit was retained and the note was not renamed."))
            save()
            return
        }
        let oldItem = importedItems[index], oldID = oldItem.id, wasActiveNotebook = activeNotebookItemID == oldID
        let newURL = renamedNotebookURL(in: oldURL.deletingLastPathComponent(), title: title, currentURL: oldURL)
        let newTitle = newURL.deletingPathExtension().lastPathComponent, diskMarkdown = try? notebookMarkdownReader(oldURL)
        let sourceMarkdown = diskMarkdown ?? notesByItemID[oldID] ?? (wasActiveNotebook ? noteText : "")
        let retitled = retitledMarkdown(sourceMarkdown, from: oldTitle, to: newTitle)
        let willRewriteMarkdown = diskMarkdown != nil && retitled != sourceMarkdown
        let originalIdentity = oldItem.importedFileIdentity ?? importedFileIdentityResolver(oldURL)
        if willRewriteMarkdown, FileManager.default.fileExists(atPath: oldURL.path) {
            do { _ = try NoteBackupRing.capture(sourceURL: oldURL, itemID: oldID, rootURL: noteBackupRootURL) } catch {
                if notesByItemID[oldID] == nil { setNoteDraft(sourceMarkdown, for: oldID) }
                _ = await persistWorkspaceNow()
                WeiBeiLog.noteRepair.error("code=note_rename_backup_failed path=\(oldURL.path, privacy: .private) reason=\(error.localizedDescription, privacy: .private)")
                if !allowUnbackedReplacement {
                    guard await userOperationRisks.confirm(title: ui("仍然重命名笔记？", "Rename the note anyway?"), actionLabel: ui("重命名笔记", "Rename Note"), message: ui("无法备份“\(oldURL.lastPathComponent)”。继续会重命名文件并更新正文标题，改写前的版本可能无法找回。", "WeiBei could not back up \(oldURL.lastPathComponent). Continuing renames the file and updates its heading; the previous version may be unrecoverable.")) else { return }
                    await renameNotebookNoteInTransaction(itemID: itemID, to: rawTitle, allowUnbackedReplacement: true)
                    return
                }
            }
        }
        var movedFile = false
        do {
            if oldURL.path != newURL.path {
                if FileManager.default.fileExists(atPath: newURL.path), !CourseProjectPathPolicy.isSame(oldURL, newURL) { _ = try NoteBackupRing.capture(sourceURL: newURL, itemID: oldID, rootURL: noteBackupRootURL) }
                try notebookFileMover(oldURL, newURL)
                movedFile = true
                if let originalIdentity, let afterMoveID = importedFileIdentityResolver(newURL), !originalIdentity.matchesAcrossVolumeDrift(afterMoveID) {
                    try? notebookFileMover(newURL, oldURL)
                    setUnlinkedNoteDraft(oldItem: oldItem, sourceMarkdown: sourceMarkdown)
                    courseDocumentSearchIndex.synchronize(allItems)
                    _ = await persistWorkspaceNow()
                    showImportantOperationError(ui("重命名已中止：目标位置的文件身份与原笔记不一致，原正文已保留。", "Rename was aborted because the file identity at the destination did not match the original note. The original content was retained."))
                    return
                }
            }
            let expectedOutputDigest = Self.noteContentDigest(Data(retitled.utf8))
            if willRewriteMarkdown {
                let prior = (noteBackingContentDigestsByItemID[oldID], lastSelfWrittenNoteDigestsByItemID[oldID])
                try writeNotebookMarkdownThroughGate(retitled, itemID: oldID, url: newURL, expectedBaseline: Self.noteContentDigest(Data(sourceMarkdown.utf8)), overwritingAfterUserChoice: allowUnbackedReplacement, allowUnbackedReplacement: allowUnbackedReplacement)
                (noteBackingContentDigestsByItemID[oldID], lastSelfWrittenNoteDigestsByItemID[oldID]) = prior
                guard Self.noteContentDigest(at: newURL) == expectedOutputDigest else {
                    throw NSError(domain: "WeiBei.ImportedFileIdentity", code: 3, userInfo: [NSLocalizedDescriptionKey: ui("写入后文件内容不一致，操作已中止。", "The file contents did not match after writing, so the operation was stopped.")])
                }
            }
            recordRenamedNote(at: index, to: newURL)
            if diskMarkdown != nil, case .courseOwned = oldItem.storage {
                refreshCourseOwnedNoteMetadataAfterWrite(itemID: oldID, markdown: retitled, url: newURL)
            }
            if wasActiveNotebook { noteText = retitledMarkdown(notesByItemID[oldID] ?? sourceMarkdown, from: oldTitle, to: newTitle) }
            if let cached = notesByItemID[oldID] { setNoteDraft(retitledMarkdown(cached, from: oldTitle, to: newTitle), for: oldID) }
            noteBackingContentDigestsByItemID[oldID] = Self.noteContentDigest(at: newURL) ?? expectedOutputDigest
            if movedFile, case .common = oldItem.storage {
                let entries = courseItemMemberships.filter { $0.itemID == oldID }
                await repairSharedLinks(sharedLinkRepairs(entries, from: oldURL, to: newURL))
            }
            courseDocumentSearchIndex.synchronize(allItems)
            _ = await persistWorkspaceNow()
        } catch {
            await rollbackFailedNoteRename(oldItem: oldItem, oldURL: oldURL, newURL: newURL, movedFile: movedFile, sourceMarkdown: sourceMarkdown, wasActiveNotebook: wasActiveNotebook, error: error)
        }
    }

    private func setUnlinkedNoteDraft(oldItem: StudyItem, sourceMarkdown: String) {
        if let idx = importedItems.firstIndex(where: { $0.id == oldItem.id }) {
            var rolled = oldItem
            rolled.urlPath = nil
            importedItems[idx] = rolled
        }
        setNoteDraft(sourceMarkdown, for: oldItem.id)
        pendingNoteWritesByItemID[oldItem.id] = PendingNoteWriteState()
    }

    private func rollbackFailedNoteRename(oldItem: StudyItem, oldURL: URL, newURL: URL, movedFile: Bool, sourceMarkdown: String, wasActiveNotebook: Bool, error: Error) async {
        var restoredOldPath = oldURL.path == newURL.path
        if movedFile {
            do {
                try notebookFileMover(newURL, oldURL)
                restoredOldPath = true
            } catch { restoredOldPath = false }
        } else if FileManager.default.fileExists(atPath: oldURL.path) { restoredOldPath = true }
        if let idx = importedItems.firstIndex(where: { $0.id == oldItem.id }) {
            let diskDigest = restoredOldPath ? Self.noteContentDigest(at: oldURL) : nil
            let diskTrusted = diskDigest == Self.noteContentDigest(Data(sourceMarkdown.utf8))
            if restoredOldPath, diskTrusted {
                var rolled = oldItem
                (rolled.urlPath, rolled.importedFileIdentity, noteBackingContentDigestsByItemID[oldItem.id]) = (oldURL.path, importedFileIdentityResolver(oldURL), diskDigest)
                importedItems[idx] = rolled
            } else { setUnlinkedNoteDraft(oldItem: oldItem, sourceMarkdown: sourceMarkdown) }
            if wasActiveNotebook { noteText = sourceMarkdown }
            if notesByItemID[oldItem.id] == nil, !diskTrusted { setNoteDraft(sourceMarkdown, for: oldItem.id) }
        }
        courseDocumentSearchIndex.synchronize(allItems)
        _ = await persistWorkspaceNow()
        let recovery = restoredOldPath ? ui("文件已恢复到原路径。", "The file was restored to its original path.") : ui("原关系和最新正文已保留，请重新定位文件。", "The original relationships and latest text were retained; relocate the file to continue.")
        WeiBeiLog.noteRepair.error("code=note_rename_failed source=\(oldURL.path, privacy: .private) target=\(newURL.path, privacy: .private) reason=\(error.localizedDescription, privacy: .private)")
        showImportantOperationError(ui("无法重命名“\(oldURL.lastPathComponent)”。\(recovery)请重试。", "Could not rename \(oldURL.lastPathComponent). \(recovery) Please retry."))
    }

    func nextNotebookNoteURL(in directory: URL, title: String) -> URL { uniqueNotebookURL(in: directory, title: title, excludingPath: nil) }
    func renamedNotebookURL(in directory: URL, title: String, currentURL: URL) -> URL { uniqueNotebookURL(in: directory, title: title, excludingPath: currentURL.path) }

    private func uniqueNotebookURL(in directory: URL, title: String, excludingPath: String?) -> URL {
        let stem = safeFileStem(title)
        var index = 1, url = directory.appendingPathComponent("\(stem).md")
        while FileManager.default.fileExists(atPath: url.path) && url.path != excludingPath {
            index += 1
            url = directory.appendingPathComponent("\(stem) \(index).md")
        }
        return url
    }

    private func synchronizeNoteFileNameWithHeading(itemID: String, markdown: String, currentURL: URL) -> URL? {
        guard let index = importedItems.firstIndex(where: { $0.id == itemID }), importedItems[index].isNotebookNote,
              importedItems[index].customDisplayTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return nil }
        let stem = currentURL.deletingPathExtension().lastPathComponent
        guard let heading = NoteTabDisplayTitle.bodyStrictHeading(from: markdown) else { return nil }
        guard heading != stem, headingSyncedNoteStemByItemID[itemID] == stem else {
            headingSyncedNoteStemByItemID[itemID] = stem
            return nil
        }
        let newURL = renamedNotebookURL(in: currentURL.deletingLastPathComponent(), title: heading, currentURL: currentURL)
        guard newURL.path != currentURL.path else { return nil }
        do { try FileManager.default.moveItem(at: currentURL, to: newURL) } catch {
            WeiBeiLog.noteRepair.error("code=note_heading_rename_failed source=\(currentURL.path, privacy: .private) target=\(newURL.path, privacy: .private) reason=\(error.localizedDescription, privacy: .private)")
            showImportantOperationError(ui("无法按正文抬头重命名“\(currentURL.lastPathComponent)”。正文已保留，请重试。", "Could not rename \(currentURL.lastPathComponent) to match its heading. The text was preserved; please retry."))
            return nil
        }
        recordRenamedNote(at: index, to: newURL)
        headingSyncedNoteStemByItemID[itemID] = importedItems[index].title
        courseDocumentSearchIndex.schedule([importedItems[index]])
        return newURL
    }

    private func recordRenamedNote(at index: Int, to url: URL) {
        var note = importedItems[index]
        note.title = url.deletingPathExtension().lastPathComponent
        note.subtitle = url.lastPathComponent
        note.urlPath = url.path
        note.importedFileIdentity = importedFileIdentityResolver(url)
        // 改名只换同目录下的文件名。重开时按相对路径定位，urlPath 不会写入资料库。
        if let previous = note.storage.relativePath {
            let directory = previous.lastIndex(of: "/").map { String(previous[...$0]) } ?? ""
            let path = directory + url.lastPathComponent
            if let courseID = note.storage.ownerCourseID {
                note.storage = .courseOwned(ownerCourseID: courseID, relativePath: path)
                if let membership = uniqueCourseOwnedMembershipIndex(itemID: note.id, courseID: courseID) {
                    courseItemMemberships[membership].courseRelativePath = path
                }
            } else {
                note.storage = .common(relativePath: path)
            }
        }
        importedItems[index] = note
    }

    private func retitledMarkdown(_ markdown: String, from oldTitle: String, to newTitle: String) -> String {
        let prefix = "# \(oldTitle)\n"
        return markdown.hasPrefix(prefix) ? "# \(newTitle)\n" + String(markdown.dropFirst(prefix.count)) : markdown
    }

    func defaultNote(for item: StudyItem?) -> String { defaultNotebookNote() }
    func defaultNotebookNote() -> String { "" }
    nonisolated static func noteContentDigest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func noteContentDigest(at url: URL) -> String? { (try? Data(contentsOf: url)).map(noteContentDigest) }
    nonisolated static func writeNotebookMarkdown(_ markdown: String, to url: URL) throws { try markdown.write(to: url, atomically: true, encoding: .utf8) }
    nonisolated static func moveNotebookFile(from sourceURL: URL, to destinationURL: URL) throws { try FileManager.default.moveItem(at: sourceURL, to: destinationURL) }
    nonisolated static func readNotebookMarkdown(at url: URL) throws -> String {
        guard let markdown = String(data: try Data(contentsOf: url), encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return markdown
    }

    func noteFileUnavailableMessage(for item: StudyItem) -> String {
        let present: Bool
        if let url = resolvedLibraryURL(for: item), case .present = CourseProjectFileWorker.entryPresence(at: url) { present = true } else { present = false }
        return present
            ? ui("笔记文件和魏碑里的记录不一致（可能在外部改过），所以这里只显示空白模板；已暂停写回，以免盖掉磁盘上的内容。", "The note file's content does not match this device's record (it may have been modified externally), so a template is shown instead of the note body. Automatic write-back is paused to protect the on-disk content.")
            : ui("找不到笔记文件，所以这里只显示空白模板；已暂停写回，以免盖掉磁盘上的内容。", "The note file could not be located, so a template is shown instead of the note body. Automatic write-back is paused to protect the on-disk content.")
    }

    func setNoteFileError(_ message: String?, for itemID: String) {
        if let message {
            let alreadyRecorded = noteOperationErrorsByItemID[itemID] == message
            noteOperationErrorsByItemID[itemID] = message
            guard !alreadyRecorded else { return }
            WeiBeiLog.noteRepair.error("note file error raised: \(message, privacy: .public)")
            if activeNoteItemID == itemID, let url = importedItems.first(where: { $0.id == itemID }).flatMap(resolvedLibraryURL(for:)), case .present = CourseProjectFileWorker.entryPresence(at: url) { showImportantOperationError(message) }
        } else if let cleared = noteOperationErrorsByItemID.removeValue(forKey: itemID), importantOperationError == cleared, !noteOperationErrorsByItemID.values.contains(cleared) {
            (importantOperationNotice, importantOperationError) = (nil, nil)
        }
    }

    func retryRestoredPendingNoteWrites() {
        let draftIDs = Set(pendingNoteWritesByItemID.keys).union(importedItems.lazy.filter { $0.editsBackingMarkdownFile && self.notesByItemID[$0.id] != nil }.map(\.id))
        for itemID in draftIDs {
            guard let item = importedItems.first(where: { $0.id == itemID && $0.editsBackingMarkdownFile }), let markdown = notesByItemID[itemID] else {
                pendingNoteWritesByItemID.removeValue(forKey: itemID)
                continue
            }
            persistNote(markdown, for: item)
        }
        if !pendingNoteWritesByItemID.isEmpty {
            pendingNoteWritesByItemID = [:]
            save()
        }
    }

    // MARK: - Unified Sync & Async Note Persistence

    func persistCurrentNote() {
        guard !libraryMigrationInFlight, let item = activeNoteItem else { return }
        if pendingNotePersistenceByItemID[item.id] != nil { flushPendingNotePersistence(for: item.id) }
        else if notesByItemID[item.id] != nil, item.editsBackingMarkdownFile { persistNote(noteText, for: item) }
    }

    func persistCurrentNoteAsync() async {
        guard !libraryMigrationInFlight, let item = activeNoteItem else { return }
        if pendingNotePersistenceByItemID[item.id] != nil { await flushPendingNotePersistenceAsync(for: item.id) }
        else if notesByItemID[item.id] != nil, item.editsBackingMarkdownFile { await persistNoteAsync(noteText, for: item) }
    }

    func retryActiveNoteSaveFromUser() async { if let itemID = activeNoteItemID { _ = await retryNoteSaveFromUser(itemID: itemID) } }

    func retryNoteSaveFromUser(itemID: String) async -> Bool {
        guard let item = item(withID: itemID), item.editsBackingMarkdownFile, let url = resolvedLibraryURL(for: item) else {
            showImportantOperationError(ui("找不到笔记文件的位置，请重新连接文件后重试保存。", "The note's file location is unavailable. Reconnect the file, then retry saving."))
            return false
        }
        let captured = activeNoteItemID == itemID ? await freshActiveNoteEditorSnapshot() : true
        guard let markdown = pendingNotePersistenceByItemID[itemID]?.markdown ?? notesByItemID[itemID] ?? (activeNoteItemID == itemID ? noteText : loadedCourseNoteTextByItemID[itemID]) else { return false }
        let outcome = attemptNoteMarkdownWrite(markdown, itemID: itemID, url: url)
        if case .written = outcome { return true }
        _ = await completeNoteMarkdownWrite(outcome, markdown: markdown, itemID: itemID, url: url)
        if case .failed(_, backupFailed: false) = outcome { return false }
        guard await userOperationRisks.confirm(
            title: ui("仍然保存这份正文？", "Save this text anyway?"), actionLabel: ui("用魏碑正文覆盖文件", "Overwrite File with WeiBei Text"),
            message: ui("继续会用魏碑保留的正文替换“\(url.lastPathComponent)”的文件内容，磁盘上的版本可能无法备份或找回。" + (captured ? "" : "编辑器中的最后一段修改尚未确认收到。"), "Continuing replaces \(url.lastPathComponent) with the text kept in WeiBei. The disk version may not be backed up or recoverable." + (captured ? "" : " The final edits in the editor have not been confirmed received."))
        ) else { return false }
        guard let current = self.item(withID: itemID), resolvedLibraryURL(for: current) == url else {
            showImportantOperationError(ui("笔记的文件位置已经改变，请在当前位置重试保存。", "The note's file location changed. Retry saving at its current location."))
            return false
        }
        let latest = notesByItemID[itemID] ?? markdown
        do {
            do { _ = try NoteBackupRing.capture(sourceURL: url, itemID: itemID, rootURL: noteBackupRootURL) } catch {
                WeiBeiLog.noteRepair.error("code=note_backup_failed user_chose_continue document=\(itemID, privacy: .private) underlying=\(WeiBeiLog.code(error), privacy: .public)")
            }
            try writeNotebookMarkdownThroughGate(latest, itemID: itemID, url: url, expectedBaseline: nil, overwritingAfterUserChoice: true, allowUnbackedReplacement: true)
            cancelPendingNotePersistence(for: itemID)
            pendingNotePersistenceByItemID.removeValue(forKey: itemID)
            noteEditorRecoveryConflictsByItemID.removeValue(forKey: itemID)
            dismissImportantOperationError()
            loadedCourseNoteTextByItemID[itemID] = latest
            clearSavedNoteState(itemID: itemID, markdown: latest, url: url)
            _ = refreshImportedFileTracking(itemID: itemID, url: url)
            courseDocumentSearchIndex.schedule([current])
            _ = await persistWorkspaceNow()
            return true
        } catch {
            _ = await completeNoteMarkdownWrite(.failed(error, backupFailed: false), markdown: latest, itemID: itemID, url: url)
            return false
        }
    }

    func flushPendingNotePersistence() { flushPendingNotePersistence(flushWorkspace: true) }
    func flushPendingNotePersistence(flushWorkspace: Bool) {
        Array(pendingNotePersistenceByItemID.keys).forEach { flushPendingNotePersistence(for: $0) }
        finishFlushSessionState()
        if flushWorkspace { _ = flushPendingWorkspaceSave() }
    }
    func flushPendingNotePersistenceAsync(flushWorkspace: Bool = true) async {
        for itemID in Array(pendingNotePersistenceByItemID.keys) { await flushPendingNotePersistenceAsync(for: itemID) }
        finishFlushSessionState()
        if flushWorkspace { _ = await flushPendingWorkspaceSaveAsync() }
    }
    private func finishFlushSessionState() {
        studyProgressSaveTask?.cancel()
        studyProgressSaveTask = nil
        syncActiveStudySession()
    }

    func scheduleNotePersistence(_ markdown: String, for item: StudyItem) {
        pendingNotePersistenceByItemID[item.id] = PendingNotePersistence(item: item, markdown: markdown)
        pendingNotePersistenceTasks[item.id]?.cancel()
        let (itemID, delay) = (item.id, notePersistenceDebounceDelay)
        pendingNotePersistenceTasks[itemID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            if !Task.isCancelled { await self?.flushPendingNotePersistenceAsync(for: itemID) }
        }
    }

    private func takePendingNotePersistence(for itemID: String) -> PendingNotePersistence? {
        guard !libraryMigrationInFlight else { return nil }
        cancelPendingNotePersistence(for: itemID)
        return pendingNotePersistenceByItemID.removeValue(forKey: itemID)
    }

    func flushPendingNotePersistence(for itemID: String) {
        guard let pending = takePendingNotePersistence(for: itemID) else { return }
        WeiBeiPerf.measure("note.persist.flush", extra: "item=\(itemID)") {
            persistNote(pending.markdown, for: pending.item)
            save()
        }
    }

    func flushPendingNotePersistenceAsync(for itemID: String) async {
        guard let pending = takePendingNotePersistence(for: itemID) else { return }
        await persistNoteAsync(pending.markdown, for: pending.item)
        save()
    }

    func cancelPendingNotePersistence(for itemID: String) {
        pendingNotePersistenceTasks[itemID]?.cancel()
        pendingNotePersistenceTasks[itemID] = nil
    }

    @discardableResult
    func writeNoteMarkdownTriple(_ markdown: String, itemID: String, url: URL) -> Bool {
        let outcome = attemptNoteMarkdownWrite(markdown, itemID: itemID, url: url)
        switch outcome {
        case .written: return true
        case .heldForConflict: return false
        default: return (try? waitForCourseFileOperation { await self.completeNoteMarkdownWrite(outcome, markdown: markdown, itemID: itemID, url: url) }) ?? false
        }
    }

    func writeNoteMarkdownTripleAsync(_ markdown: String, itemID: String, url: URL) async -> Bool {
        await completeNoteMarkdownWrite(attemptNoteMarkdownWrite(markdown, itemID: itemID, url: url), markdown: markdown, itemID: itemID, url: url)
    }

    private func clearSavedNoteState(itemID: String, markdown: String, url: URL) {
        setNoteDraft(nil, for: itemID)
        pendingNoteWritesByItemID.removeValue(forKey: itemID)
        setNoteFileError(nil, for: itemID)
        noteEditorDidPersist(markdown, documentID: itemID)
        scheduleOrphanAttachmentGC(afterPersistingNoteAt: url, markdown: markdown)
    }

    private func attemptNoteMarkdownWrite(_ markdown: String, itemID: String, url: URL) -> NoteMarkdownWriteOutcome {
        if noteEditorRecoveryConflictsByItemID[itemID] != nil {
            setNoteDraft(markdown, for: itemID)
            pendingNoteWritesByItemID.removeValue(forKey: itemID)
            noteEditingSession.markExternallyModified(documentID: itemID)
            return .heldForConflict
        }
        if FileManager.default.fileExists(atPath: url.path), Self.noteContentDigest(at: url) != lastSelfWrittenNoteDigestsByItemID[itemID] {
            do { _ = try NoteBackupRing.capture(sourceURL: url, itemID: itemID, rootURL: noteBackupRootURL) } catch { return .failed(error, backupFailed: true) }
        }
        if noteBackingContentDigestsByItemID[itemID] == nil, let digest = importedItems.first(where: { $0.id == itemID })?.contentDigest { noteBackingContentDigestsByItemID[itemID] = digest }
        do { try writeNotebookMarkdownThroughGate(markdown, itemID: itemID, url: url, expectedBaseline: noteBackingContentDigestsByItemID[itemID]) }
        catch NoteWriteGateError.writeRefusedKeepContent { return .unavailable }
        catch NoteWriteGateError.diskChangedAdoptDisk { return .externalChange }
        catch { return .failed(error, backupFailed: false) }
        clearSavedNoteState(itemID: itemID, markdown: markdown, url: url)
        return .written
    }

    private func completeNoteMarkdownWrite(_ outcome: NoteMarkdownWriteOutcome, markdown: String, itemID: String, url: URL) async -> Bool {
        switch outcome {
        case .written: return true
        case .heldForConflict: return false
        case .unavailable: await retainUnreachableNoteDraftAsync(markdown, itemID: itemID)
        case .externalChange: await retainExternalModificationConflictAsync(markdown, itemID: itemID, url: url)
        case .failed(let error, let backupFailed):
            let (code, zh, en, saved) = backupFailed
                ? ("note_backup_failed", "无法安全备份“\(url.lastPathComponent)”的外部版本，魏碑已停止覆盖。", "Could not safely back up the external version of \(url.lastPathComponent), so WeiBei stopped overwriting it.", "Unsaved content is stored in WeiBei; please retry.")
                : ("note_write_failed", "无法写入“\(url.lastPathComponent)”。", "Could not write \(url.lastPathComponent).", "Unsaved content is kept in WeiBei; please retry.")
            await reportNoteWriteSafetyHold(zh, en, savedInWeiBei: saved, markdown: markdown, itemID: itemID, fileName: url.lastPathComponent, log: (code, url, error))
        }
        return false
    }

    private func reportNoteWriteSafetyHold(_ zhPrefix: String, _ enPrefix: String, savedInWeiBei: String, markdown: String, itemID: String, fileName: String, log: (code: String, url: URL, error: Error)? = nil) async {
        guard let persisted = await persistFailedNoteDraft(markdown, itemID: itemID) else { return }
        if let log { WeiBeiLog.noteRepair.error("code=\(log.code, privacy: .public) path=\(log.url.path, privacy: .private) reason=\(log.error.localizedDescription, privacy: .private)") }
        let message = persisted
            ? ui("\(zhPrefix)待写内容已保存在魏碑中，请重试。", "\(enPrefix) \(savedInWeiBei)")
            : ui("\(zhPrefix)内容仍保留在魏碑里，但还没写入磁盘；请先不要退出，然后重试。", "\(enPrefix) Unsaved content remains in this session but is not safely stored yet; do not close it, and retry.")
        setNoteFileError(message, for: itemID)
        showImportantOperationError(.noteWriteSafetyHold(fileName: fileName), message: message)
    }

    private func persistFailedNoteDraft(_ markdown: String, itemID: String) async -> Bool? {
        setNoteDraft(markdown, for: itemID)
        pendingNoteWritesByItemID.removeValue(forKey: itemID)
        noteEditingSession.markSaveFailed(documentID: itemID)
        let (wasActive, generation, revision) = (noteEditingSession.documentID == itemID, noteEditingSession.documentGeneration, noteEditingSession.currentRevision)
        let persisted = await flushPendingWorkspaceSaveAsync()
        guard notesByItemID[itemID] == markdown else { return nil }
        if wasActive, noteEditingSession.documentID == itemID, noteEditingSession.documentGeneration != generation || noteEditingSession.currentRevision != revision { return nil }
        return persisted
    }

    func scheduleOrphanAttachmentGC(afterPersistingNoteAt noteURL: URL, markdown: String) {
        let justWrittenPath = noteURL.standardizedFileURL.path
        let currentRefs = MarkdownAttachmentGC.referencedRelativePaths(in: markdown)
        if let previousRefs = Self.lastPersistedAttachmentRefsByPath.updateValue(currentRefs, forKey: justWrittenPath), previousRefs.isSubset(of: currentRefs) { return }
        let noteAssets = noteURL.deletingLastPathComponent().appendingPathComponent(MarkdownAttachmentGC.notebookAssetsDirectoryName, isDirectory: true)
        let appOwned = workspaceDirectory.appendingPathComponent("Files/\(MarkdownAttachmentGC.appOwnedAttachmentsDirectoryName)", isDirectory: true)
        let (hasNoteAssets, hasAppOwned) = (FileManager.default.fileExists(atPath: noteAssets.path), FileManager.default.fileExists(atPath: appOwned.path))
        guard hasNoteAssets || hasAppOwned else { return }
        let bodies = [markdown, noteText] + Array(notesByItemID.values) + Array(loadedCourseNoteTextByItemID.values) + pendingNotePersistenceByItemID.values.map(\.markdown)
        let urlsToRead = allItems.compactMap { item -> URL? in
            guard item.isNotebookNote, notesByItemID[item.id] == nil, loadedCourseNoteTextByItemID[item.id] == nil,
                  item.id != activeNoteItem?.id, let url = item.url, url.standardizedFileURL.path != justWrittenPath else { return nil }
            return url
        }
        var roots: [(directory: URL, relativeName: String, skipIfAnyUnread: Bool)] = []
        if hasNoteAssets { roots.append((noteAssets, MarkdownAttachmentGC.notebookAssetsDirectoryName, false)) }
        if hasAppOwned { roots.append((appOwned, MarkdownAttachmentGC.appOwnedAttachmentsDirectoryName, true)) }
        let now = Date()
        Task.detached(priority: .utility) { [contentSourceTrashMover] in
            sweepOrphanMarkdownAttachments(markdownBodies: bodies, notebookURLsToRead: urlsToRead, roots: roots,
                                           now: now, moveToTrash: contentSourceTrashMover)
        }
    }

    func retainExternalModificationConflict(_ markdown: String, itemID: String, url: URL) { _ = try? waitForCourseFileOperation { await self.retainExternalModificationConflictAsync(markdown, itemID: itemID, url: url) } }

    private func retainExternalModificationConflictAsync(_ markdown: String, itemID: String, url: URL) async {
        pendingNoteWritesByItemID.removeValue(forKey: itemID)
        setNoteDraft(markdown, for: itemID)
        let diskMarkdown: String
        do { diskMarkdown = try String(contentsOf: url, encoding: .utf8) } catch {
            await reportNoteWriteSafetyHold("无法重读“\(url.lastPathComponent)”。", "Could not reread \(url.lastPathComponent).", savedInWeiBei: "Unsaved content is kept in WeiBei; please retry.", markdown: markdown, itemID: itemID, fileName: url.lastPathComponent, log: ("note_conflict_reread_failed", url, error))
            return
        }
        let baseDigest = noteBackingContentDigestsByItemID[itemID] ?? Self.noteContentDigest(Data(diskMarkdown.utf8))
        let revision = latestNoteEditorSnapshot.flatMap { $0.documentID == itemID ? $0.revision : nil } ?? (noteEditingSession.documentID == itemID ? noteEditingSession.currentRevision : 0)
        loadedCourseNoteTextByItemID[itemID] = diskMarkdown
        noteEditingSession.markExternallyModified(documentID: itemID)
        let checkpoint = NoteRecoveryCheckpoint(metadata: NoteRecoveryMetadata(documentID: itemID, baseFileDigest: baseDigest, checkpointDigest: Self.noteContentDigest(Data(markdown.utf8)), revision: revision, updatedAt: Date(), dialectVersion: 1), markdown: markdown)
        noteEditorRecoveryConflictsByItemID[itemID] = NoteEditorRecoveryConflict(diskMarkdown: diskMarkdown, checkpoint: checkpoint, checkpointIsPersisted: false)
        do {
            _ = try await noteRecoveryStore.store(documentID: itemID, baseFileDigest: baseDigest, revision: revision, markdown: markdown)
            if let cur = noteEditorRecoveryConflictsByItemID[itemID], cur.checkpoint.metadata.revision == revision, cur.checkpoint.metadata.checkpointDigest == checkpoint.metadata.checkpointDigest {
                noteEditorRecoveryConflictsByItemID[itemID] = NoteEditorRecoveryConflict(diskMarkdown: cur.diskMarkdown, checkpoint: cur.checkpoint, checkpointIsPersisted: true)
            }
        } catch { WeiBeiLog.noteRepair.error("code=note_recovery_store_failed document=\(itemID, privacy: .private) reason=\(error.localizedDescription, privacy: .private)") }
        _ = await flushPendingWorkspaceSaveAsync()
    }

    /// 全仓唯一笔记写盘闸门：禁止绕过本函数直接调用 notebookMarkdownWriter。
    func writeNotebookMarkdownThroughGate(_ markdown: String, itemID: String, url: URL, expectedBaseline: String?, overwritingAfterUserChoice: Bool = false, allowUnbackedReplacement: Bool = false) throws {
        let intendedDigest = Self.noteContentDigest(Data(markdown.utf8))
        var operationError: Error?, coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                guard !overwritingAfterUserChoice || CourseProjectPathPolicy.isSame(coordinatedURL, coordinatedURL.resolvingSymlinksInPath()) else { throw CocoaError(.fileWriteNoPermission) }
                if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                    if overwritingAfterUserChoice {
                        let diskDigest = Self.noteContentDigest(at: coordinatedURL)
                        if diskDigest == nil || diskDigest != expectedBaseline {
                            do { _ = try NoteBackupRing.capture(sourceURL: coordinatedURL, itemID: itemID, rootURL: noteBackupRootURL) } catch {
                                WeiBeiLog.noteRepair.error("code=note_latest_version_backup_failed underlying=\(WeiBeiLog.code(error), privacy: .public)")
                                if !allowUnbackedReplacement { throw NoteWriteGateError.backupFailed }
                            }
                        }
                    } else {
                        guard let expectedBaseline, let diskDigest = Self.noteContentDigest(at: coordinatedURL) else {
                            WeiBeiLog.noteRepair.error("code=note_write_baseline_unavailable path=\(coordinatedURL.path, privacy: .private) expected_digest=\(expectedBaseline ?? "nil", privacy: .private) actual_digest=unreadable")
                            throw NoteWriteGateError.writeRefusedKeepContent
                        }
                        if diskDigest == intendedDigest {
                            (noteBackingContentDigestsByItemID[itemID], lastSelfWrittenNoteDigestsByItemID[itemID]) = (diskDigest, diskDigest)
                            return
                        }
                        if diskDigest != expectedBaseline {
                            WeiBeiLog.noteRepair.error("code=note_write_external_conflict path=\(coordinatedURL.path, privacy: .private) expected_digest=\(expectedBaseline, privacy: .private) actual_digest=\(diskDigest, privacy: .private)")
                            throw NoteWriteGateError.diskChangedAdoptDisk
                        }
                    }
                }
                try notebookMarkdownWriter(markdown, coordinatedURL)
                let verifiedDigest = Self.noteContentDigest(at: coordinatedURL)
                guard verifiedDigest == intendedDigest else {
                    WeiBeiLog.noteRepair.error("code=note_write_verification_failed path=\(coordinatedURL.path, privacy: .private) expected_digest=\(intendedDigest, privacy: .private) actual_digest=\(verifiedDigest ?? "unreadable", privacy: .private)")
                    throw NoteWriteGateError.writeVerificationFailed
                }
                (noteBackingContentDigestsByItemID[itemID], lastSelfWrittenNoteDigestsByItemID[itemID]) = (intendedDigest, intendedDigest)
            } catch { operationError = error }
        }
        if let operationError { throw operationError }
        if let coordinationError {
            WeiBeiLog.noteRepair.error("code=note_write_coordination_failed path=\(url.path, privacy: .private) reason=\(coordinationError.localizedDescription, privacy: .private)")
            throw coordinationError
        }
    }

    func retainUnreachableNoteDraft(_ markdown: String, itemID: String) { _ = try? waitForCourseFileOperation { await self.retainUnreachableNoteDraftAsync(markdown, itemID: itemID) } }

    private func retainUnreachableNoteDraftAsync(_ markdown: String, itemID: String) async {
        let fileName = item(withID: itemID)?.url?.lastPathComponent ?? ui("这份笔记", "this note")
        await reportNoteWriteSafetyHold("无法确认“\(fileName)”的磁盘内容，已暂停写入。", "Could not verify the disk content of \(fileName), so writing was paused.", savedInWeiBei: "Unsaved content is stored in WeiBei; please retry.", markdown: markdown, itemID: itemID, fileName: fileName)
    }

    private func resolveNotePersistenceTarget(for itemID: String) -> (url: URL, isCourseOwned: Bool)? {
        guard let index = importedItems.firstIndex(where: { $0.id == itemID }) else { return nil }
        let item = importedItems[index], (isCourseOwned, resolvedURL): (Bool, URL?)
        if case .courseOwned = item.storage { (isCourseOwned, resolvedURL) = (true, item.isNotebookNote ? item.url : nil) }
        else { (isCourseOwned, resolvedURL) = (false, resolveTrackedImportedFile(at: index).url) }
        guard let url = resolvedURL else { return nil }
        if noteBackingContentDigestsByItemID[itemID] == nil, let digest = importedItems[index].contentDigest { noteBackingContentDigestsByItemID[itemID] = digest }
        return (url, isCourseOwned)
    }

    private func finishSuccessfulNoteWrite(itemID: String, markdown: String, url: URL, isCourseOwned: Bool) -> [CourseProjectFileWorker.SharedLinkRepair] {
        if isCourseOwned {
            refreshCourseOwnedNoteMetadataAfterWrite(itemID: itemID, markdown: markdown, url: url)
            lastCourseNoteWriteRanOnMainThread = true
        } else if let renamed = synchronizeNoteFileNameWithHeading(itemID: itemID, markdown: markdown, currentURL: url) {
            let entries = courseItemMemberships.filter { $0.itemID == itemID }
            return sharedLinkRepairs(entries, from: url, to: renamed)
        } else if let current = refreshImportedFileTracking(itemID: itemID, url: url) ?? item(withID: itemID) {
            courseDocumentSearchIndex.schedule([current])
        }
        return []
    }

    func persistNote(_ markdown: String, for item: StudyItem) {
        guard item.editsBackingMarkdownFile else {
            setNoteDraft(markdown, for: item.id)
            return
        }
        guard let target = resolveNotePersistenceTarget(for: item.id) else {
            retainUnreachableNoteDraft(markdown, itemID: item.id)
            save()
            return
        }
        if writeNoteMarkdownTriple(markdown, itemID: item.id, url: target.url) {
            let repairs = finishSuccessfulNoteWrite(itemID: item.id, markdown: markdown, url: target.url, isCourseOwned: target.isCourseOwned)
            // The synchronous close/flush path must not spin a nested run loop waiting for MainActor.
            for repair in repairs {
                acceptSharedLinkRepair(repair, result: Result { try CourseProjectFileWorker.repairSharedLink(repair) })
            }
        }
        save()
    }

    func persistNoteAsync(_ markdown: String, for item: StudyItem) async {
        guard item.editsBackingMarkdownFile else {
            setNoteDraft(markdown, for: item.id)
            return
        }
        guard let target = resolveNotePersistenceTarget(for: item.id) else {
            await retainUnreachableNoteDraftAsync(markdown, itemID: item.id)
            save()
            return
        }
        if await writeNoteMarkdownTripleAsync(markdown, itemID: item.id, url: target.url) {
            let repairs = finishSuccessfulNoteWrite(itemID: item.id, markdown: markdown, url: target.url, isCourseOwned: target.isCourseOwned)
            if !repairs.isEmpty { await repairSharedLinks(repairs) }
        }
        save()
    }
}

func sweepOrphanMarkdownAttachments(
    markdownBodies: [String], notebookURLsToRead: [URL],
    roots: [(directory: URL, relativeName: String, skipIfAnyUnread: Bool)], now: Date,
    moveToTrash: (URL) throws -> URL
) {
    var bodies = markdownBodies, unreadParents = Set<String>(), anyUnread = false
    for url in notebookURLsToRead {
        switch CourseProjectFileWorker.entryPresence(at: url) {
        case .absent: continue
        case .present:
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                bodies.append(text)
                continue
            }
        case .presentUnmaterialized, .inaccessible: break
        }
        anyUnread = true
        unreadParents.insert(url.deletingLastPathComponent().standardizedFileURL.path)
    }
    let refs = MarkdownAttachmentGC.referencedRelativePaths(inMarkdownBodies: bodies)
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey]
    let files = roots.flatMap { root -> [MarkdownAttachmentFile] in
        if (root.skipIfAnyUnread && anyUnread) || unreadParents.contains(root.directory.deletingLastPathComponent().standardizedFileURL.path) { return [] }
        guard let dv = try? root.directory.resourceValues(forKeys: keys), dv.isDirectory == true, dv.isSymbolicLink != true,
              let urls = try? FileManager.default.contentsOfDirectory(at: root.directory, includingPropertiesForKeys: Array(keys), options: []) else { return [] }
        return urls.compactMap { url in
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), MarkdownAttachmentStore.isSupportedImageExtension(url.pathExtension),
                  let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
            return MarkdownAttachmentFile(url: url, relativePath: "\(root.relativeName)/\(name)", timestamp: [v.creationDate, v.contentModificationDate].compactMap { $0 }.max() ?? .distantPast)
        }
    }
    var moved = 0
    for url in MarkdownAttachmentGC.urlsEligibleForDeletion(files: files, referencedRelativePaths: refs, now: now) {
        do {
            _ = try moveToTrash(url)
            moved += 1
        } catch {
            WeiBeiLog.workspace.notice("code=attachment_trash_failed underlying=\(WeiBeiLog.code(error), privacy: .public)")
        }
    }
    if moved > 0 { WeiBeiLog.workspace.notice("code=attachment_orphan_collected count=\(moved, privacy: .public)") }
}
