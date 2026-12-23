import Foundation
import WeiBeiCore

extension WorkspaceStore {
    var canContinueLastWork: Bool {
        guard let point = lastWork else { return false }
        return point.readerTabIDs?.contains(where: { item(withID: $0)?.isCourseMaterial == true }) == true
            || point.materialID.flatMap { item(withID: $0) } != nil || point.noteID.flatMap { item(withID: $0) } != nil
            || point.chatID.map { id in studySessions.contains { $0.id == id } } == true
    }

    var lastWorkSummary: String {
        guard let point = lastWork else { return "" }
        let title = (point.materialID ?? point.noteID).flatMap { item(withID: $0) }.map { displayTitle(for: $0) }
            ?? point.courseID.flatMap { course(withID: $0)?.title }
            ?? point.chatID.flatMap { studySession(withID: $0)?.title }
        let draft = point.draft.isEmpty ? nil : ui("有未发草稿", "Unsent draft")
        return [title, draft].compactMap { $0 }.joined(separator: " · ")
    }

    func captureLastWork() {
        guard showReader || showNotes || showAgent else { return }
        let draft = pendingComposerDraft ?? agentDraft
        let hasChat = activeStudySession?.hasChatHistory == true || !draft.isEmpty
        guard selectedMaterialItem != nil || activeNoteItem != nil || hasChat else { return }
        lastWork = WorkspaceResumePoint(
            materialID: selectedMaterialItem?.id, noteID: activeNoteItem?.id, chatID: hasChat ? activeStudySessionID : nil,
            draft: draft, order: normalizedThreePaneOrder, reader: showReader, notes: showNotes, chat: showAgent,
            readerTabIDs: readerTabIDs, courseID: activeCourseID, focus: focusedPane
        )
    }

    func continueLastWork() {
        guard let point = lastWork, canContinueLastWork else { return }
        requestNoteSelectionTransition(to: point.noteID) { [weak self] in
            guard let self else { return }
            var missing = [String](), seen = Set<String>()
            let tabs = (point.readerTabIDs ?? []) + [point.materialID].compactMap { $0 }
            readerTabIDs = tabs.filter { id in
                guard seen.insert(id).inserted else { return false }
                guard let item = self.item(withID: id), item.isCourseMaterial, self.fileMissingSinceByItemID[id] == nil,
                      item.storage.ownerCourseID.flatMap({ self.courseRootUnavailableReasons[$0] }) == nil else {
                    missing.append(self.item(withID: id)?.title ?? self.ui("已移除的文稿", "Removed document"))
                    return false
                }
                return true
            }
            if let id = point.courseID, course(withID: id) != nil { activeCourseID = id }
            let selected = point.materialID.flatMap { self.readerTabIDs.contains($0) ? $0 : nil }
            if let id = selected ?? readerTabMaterials.first?.id { openContextualItem(id, kind: .material) }
            if let id = point.noteID {
                if item(withID: id)?.isNotebookNote == true, fileMissingSinceByItemID[id] == nil { openContextualItem(id, kind: .note) }
                else { missing.append(item(withID: id)?.title ?? ui("已移除的笔记", "Removed note")) }
            }
            if let id = point.chatID, studySessions.contains(where: { $0.id == id }) {
                activateStudySession(id, expectedCourseID: nil, expectedScopeNeedsReview: false)
                (agentDraft, pendingComposerDraft) = (point.draft, point.draft.isEmpty ? nil : point.draft)
            }
            (threePaneOrder, showReader, showNotes, showAgent) = (point.order, point.reader, point.notes, point.chat)
            restoreCurrentStudyLocation()
            if let pane = point.focus, pane == .library || (pane == .reader && point.reader) ||
                (pane == .notes && point.notes) || (pane == .agent && point.chat) { focus(pane) }
            if !missing.isEmpty {
                showTransientNoteStatus(ui("未能打开「\(missing.joined(separator: "」、「"))」", "Could not open \(missing.joined(separator: ", "))"))
            }
            save()
        }
    }
}
