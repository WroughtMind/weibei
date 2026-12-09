import Foundation
import WeiBeiCore

private actor CourseSidebarTagParser { func tags(in markdown: String) -> [String]? { try? MarkdownTagSearch.cancellableTags(in: markdown) } }

@MainActor
final class CourseSidebarTagState {
    private var draftRevisionsByItemID: [String: UInt64] = [:], draftRevision: UInt64 = 0
    private var metaByItemID: [String: (request: CourseSidebarTagRequest, meta: CourseSidebarNoteMeta)] = [:]
    private let parser = CourseSidebarTagParser()

    func request(for item: StudyItem, activeNoteItemID: String?, draftToken: UUID?) -> CourseSidebarTagRequest { CourseSidebarTagRequest(item: item, memoryContentRevision: item.id == activeNoteItemID ? nil : draftRevisionsByItemID[item.id], draftToken: draftToken) }

    func noteDraftChanged(itemID: String, exists: Bool) {
        metaByItemID.removeValue(forKey: itemID)
        draftRevision &+= 1
        draftRevisionsByItemID[itemID] = exists ? draftRevision : nil
    }

    func replacedNoteDrafts(keeping itemIDs: Set<String>) {
        metaByItemID.removeAll()
        draftRevision &+= 1
        draftRevisionsByItemID = Dictionary(uniqueKeysWithValues: itemIDs.map { ($0, draftRevision) })
    }

    func cachedMeta(for request: CourseSidebarTagRequest) -> CourseSidebarNoteMeta? { request.draftToken == nil ? metaByItemID[request.itemID].flatMap { $0.request == request ? $0.meta : nil } : nil }
    func cache(_ meta: CourseSidebarNoteMeta, for request: CourseSidebarTagRequest) { if request.draftToken == nil { metaByItemID[request.itemID] = (request, meta) } }

    func pruneCache(keeping itemIDs: Set<String>) { metaByItemID = metaByItemID.filter { itemIDs.contains($0.key) } }
    func clearCache() { metaByItemID.removeAll() }
    func tags(in markdown: String) async -> [String]? { await parser.tags(in: markdown) }
}

extension WorkspaceStore {
    func cachedSidebarNoteMeta(for request: CourseSidebarTagRequest) -> CourseSidebarNoteMeta? { courseSidebarTags.cachedMeta(for: request) }
    func sidebarTagRequest(for item: StudyItem, draftToken: UUID?) -> CourseSidebarTagRequest { courseSidebarTags.request(for: item, activeNoteItemID: activeNoteItemID, draftToken: draftToken) }
    func pruneSidebarTagCache(keeping itemIDs: Set<String>) { courseSidebarTags.pruneCache(keeping: itemIDs) }
    func clearSidebarTagCache() { courseSidebarTags.clearCache() }

    func loadSidebarNoteMeta(for request: CourseSidebarTagRequest) async -> CourseSidebarNoteMeta? {
        if let cached = cachedSidebarNoteMeta(for: request) { return cached }
        func matchingItem() -> StudyItem? {
            guard (request.draftToken != nil) == (request.itemID == activeNoteItemID),
                  let item = importedItems.first(where: { $0.id == request.itemID }),
                  sidebarTagRequest(for: item, draftToken: request.draftToken) == request else { return nil }
            return item
        }
        guard matchingItem() != nil,
              let markdown = await sidebarTagMarkdown(itemID: request.itemID), !Task.isCancelled,
              let tags = await courseSidebarTags.tags(in: markdown), !Task.isCancelled,
              let current = matchingItem() else { return nil }
        let resolved = NoteTabDisplayTitle.resolve(customTitle: current.customDisplayTitle, noteTitle: current.title, body: markdown)
        let meta = CourseSidebarNoteMeta(tags: tags, resolvedTitle: (resolved.isEmpty || resolved == current.title) ? nil : resolved)
        courseSidebarTags.cache(meta, for: request)
        return meta
    }
}
