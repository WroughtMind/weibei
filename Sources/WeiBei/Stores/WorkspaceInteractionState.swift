import Combine
import CoreGraphics
import Foundation
import WeiBeiCore

struct NoteSelectionFormatting: Equatable { var activeMarks: Set<String>, blockType: String, canConvertToMath: Bool, linkTarget: String }
enum FloatingSelectionComposerMode { case ask, remark }
struct ExcerptRevealRequest: Equatable {
    let id = UUID()
    let recordID: UUID
}
struct ReaderSelectionTranslationRequest: Identifiable {
    let id = UUID()
    let revision: UInt64, selection: SelectionContext, anchor: SelectionPopoverAnchor, service: ReaderTranslationService?
}

@MainActor
final class WorkspaceInteractionState: ObservableObject {
#if targetEnvironment(macCatalyst)
    var agentActionDrafts: [UUID: (title: String, body: String)] = [:]
#endif
    @Published var agentSurface: AgentSurface = .hidden
    @Published var floatingSelectionPrompt = ""
    @Published var pinnedFloatingAgent = false
    @Published var selectionContext: SelectionContext?
    @Published var readerSelectionTranslation: ReaderSelectionTranslationRequest?
    @Published var selectionAttachments: [SelectionContext] = []
    @Published var activeSelectionAskThreadID: UUID?
    @Published var keepFloatingSelectionForAnswer = false
    @Published var noteSelectionFormatting: NoteSelectionFormatting?
    @Published var noteLinkEditorRequest = 0
    @Published var floatingComposerMode: FloatingSelectionComposerMode = .ask
    @Published var selectionNoteDraft = ""

    private struct SelectionNoteDraftKey: Hashable {
        let source: SelectionSource, itemID: String?, normalizedText: String, documentAnchor: SelectionDocumentAnchor?
        init(_ c: SelectionContext) { (source, itemID, normalizedText, documentAnchor) = (c.source, c.itemID, SelectionAttachmentMerge.normalized(c.text), c.documentAnchor) }
    }
    private var selectionNoteDraftsByAnchor: [SelectionNoteDraftKey: String] = [:]
    private var selectionAnchorValue: SelectionPopoverAnchor?, lastSelectionAnchorPublishAt: CFAbsoluteTime = 0
    var isSuppressingSelectionAnchorPublish = false

    func rebaseSelectionNoteDraft(from previous: SelectionContext?, to next: SelectionContext?) {
        let (previousKey, nextKey) = (previous.map(SelectionNoteDraftKey.init), next.map(SelectionNoteDraftKey.init))
        guard previousKey != nextKey else { return }
        if let previousKey { selectionNoteDraftsByAnchor[previousKey] = selectionNoteDraft.isEmpty ? nil : selectionNoteDraft }
        selectionNoteDraft = nextKey.flatMap { selectionNoteDraftsByAnchor[$0] } ?? ""
    }

    var selectionAnchor: SelectionPopoverAnchor? {
        get { selectionAnchorValue }
        set {
            guard !Self.anchorsApproximatelyEqual(selectionAnchorValue, newValue) else { return }
            if !isSuppressingSelectionAnchorPublish { objectWillChange.send() }
            selectionAnchorValue = newValue
        }
    }
    func setSelectionAnchorSilently(_ anchor: SelectionPopoverAnchor?) {
        if !Self.anchorsApproximatelyEqual(selectionAnchorValue, anchor) { selectionAnchorValue = anchor }
    }
    @discardableResult
    func publishSelectionAnchorIfDue(minInterval: CFTimeInterval = 0.05) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastSelectionAnchorPublishAt >= minInterval else { return false }
        lastSelectionAnchorPublishAt = now
        objectWillChange.send()
        return true
    }

    static func anchorsApproximatelyEqual(_ lhs: SelectionPopoverAnchor?, _ rhs: SelectionPopoverAnchor?, epsilon: CGFloat = 0.5) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left?, right?):
            left.prefersAbove == right.prefersAbove && left.textAnchor == right.textAnchor
                && abs(left.x - right.x) < epsilon && abs(left.y - right.y) < epsilon
                && abs((left.selectionHeight ?? 0) - (right.selectionHeight ?? 0)) < epsilon
        default: false
        }
    }
}

extension Notification.Name { static let weiBeiScrollAgentToMessage = Notification.Name("WeiBeiScrollAgentToMessage") }
