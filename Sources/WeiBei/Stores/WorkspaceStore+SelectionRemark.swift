import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    private func ownerCourseID(for itemID: String?) -> UUID? { itemID.flatMap { id in allItems.first { $0.id == id }?.storage.ownerCourseID } }

    @discardableResult
    func saveSelectionRemark(_ remark: String, for selection: SelectionContext, courseID requestedCourseID: UUID?) async -> Bool {
        let itemID = selection.itemID ?? (selection.source == .note ? activeNotebookItemID : selectedItemID)
        let courseID = selectionRemarkRecords.first { $0.id == selection.id }?.courseID ?? ownerCourseID(for: itemID) ?? requestedCourseID
        let note = remark.trimmingCharacters(in: .whitespacesAndNewlines), normalized = SelectionAttachmentMerge.normalized(selection.text)
        if let index = selectionRemarkRecords.firstIndex(where: { record in
            guard record.source == selection.source, record.itemID == itemID else { return false }
            if record.id == selection.id { return true }
            guard record.courseID == courseID, SelectionAttachmentMerge.normalized(record.selectionText) == normalized else { return false }
            return selection.documentAnchor.flatMap { record.documentAnchor != nil ? $0.matches(record.documentAnchor) : nil } ?? !normalized.isEmpty
        }) {
            (selectionRemarkRecords[index].remarkText, selectionRemarkRecords[index].documentAnchor, selectionRemarkRecords[index].createdAt) =
                (note, selection.documentAnchor ?? selectionRemarkRecords[index].documentAnchor, Date())
        } else {
            selectionRemarkRecords.insert(SelectionRemarkRecord(
                selectionText: selection.text, remarkText: note, courseID: courseID, source: selection.source,
                ownerTitle: selection.ownerTitle, itemID: itemID, documentAnchor: selection.documentAnchor
            ), at: 0)
        }
        return await persistWorkspaceNow()
    }

    func excerpts(in courseID: UUID?) -> [SelectionRemarkRecord] { selectionRemarkRecords.filter { excerptCourseID(for: $0) == courseID }.sorted { $0.createdAt < $1.createdAt } }

    func excerptCourseID(for record: SelectionRemarkRecord) -> UUID? { record.courseID ?? ownerCourseID(for: record.itemID) }

    func openExcerptBook(courseID: UUID?, at recordID: UUID? = nil) {
        (excerptBookCourseID, excerptBookTargetRecordID) = (courseID, recordID)
        dismissFloatingSelectionAgent()
        excerptBookPresented = true
    }

    func deleteExcerpt(_ recordID: UUID) {
        guard let index = selectionRemarkRecords.firstIndex(where: { $0.id == recordID }) else { return }
        let record = selectionRemarkRecords.remove(at: index)
        if excerptBookTargetRecordID == recordID { excerptBookTargetRecordID = nil }
        if selectionContext?.id == recordID { dismissFloatingSelectionAgent() }
        save()
        armDeletionUndo(.excerpt(record: record, index: index))
    }

    func insertExcerptIntoCurrentNote(_ record: SelectionRemarkRecord) {
        let note = record.remarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        insertMarkdownSnippet("\n\n\(quotedReferenceBlock(text: record.selectionText, sourceTitle: record.ownerTitle, excerptID: record.id))" + (note.isEmpty ? "" : "\n\n\(note)\n"))
    }

    func updateExcerptRemark(_ recordID: UUID, text: String) async -> Bool {
        guard let index = selectionRemarkRecords.firstIndex(where: { $0.id == recordID }) else { return false }
        selectionRemarkRecords[index].remarkText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return await persistWorkspaceNow()
    }

    func selectionRemarkRecords(forItemID itemID: String?) -> [SelectionRemarkRecord] {
        guard let itemID else { return selectionRemarkRecords }
        let courseID = ownerCourseID(for: itemID) ?? activeCourseID
        return selectionRemarkRecords.filter { $0.itemID == itemID && ($0.courseID == nil || $0.courseID == courseID) }
    }

    func openSelectionRemarkRecord(_ recordID: String, anchor: SelectionPopoverAnchor?) {
        guard let record = selectionRemarkRecords.first(where: { $0.id.uuidString == recordID }) else { return }
        excerptRevealRequest = nil
        selectionContext = SelectionContext(id: record.id, text: record.selectionText, source: record.source, ownerTitle: record.ownerTitle, itemID: record.itemID, documentAnchor: record.documentAnchor)
        (selectionAnchor, interaction.floatingComposerMode, agentSurface, keepFloatingSelectionForAnswer) = (anchor, .remark, .selectionFloat, true)
    }

    func lastAgentAnswerContentForCurrentNote() -> String? { lastUsableAgentAnswer?.text }

    func noteBlockForAgentAnswer(_ answer: String) -> String {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("#") ? text : "## \(ui("整理建议", "Organization suggestion"))\n\(text)"
    }
}
