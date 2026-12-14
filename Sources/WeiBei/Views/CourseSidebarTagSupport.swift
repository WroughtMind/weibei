import SwiftUI
import WeiBeiCore

private actor CourseSidebarTagParser {
    func metadata(in markdown: String, request: CourseSidebarTagRequest) -> CourseSidebarNoteMeta? {
        guard let tags = try? MarkdownTagSearch.cancellableTags(in: markdown) else { return nil }
        let title = NoteTabDisplayTitle.resolve(customTitle: request.customDisplayTitle, noteTitle: request.title, body: markdown)
        return CourseSidebarNoteMeta(tags: tags, resolvedTitle: title.isEmpty || title == request.title ? nil : title)
    }
}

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
    func metadata(in markdown: String, request: CourseSidebarTagRequest) async -> CourseSidebarNoteMeta? {
        await parser.metadata(in: markdown, request: request)
    }
}

extension WorkspaceStore {
    func cachedSidebarNoteMeta(for request: CourseSidebarTagRequest) -> CourseSidebarNoteMeta? { courseSidebarTags.cachedMeta(for: request) }
    func sidebarTagRequest(for item: StudyItem, draftToken: UUID?) -> CourseSidebarTagRequest { courseSidebarTags.request(for: item, activeNoteItemID: activeNoteItemID, draftToken: draftToken) }
    func pruneSidebarTagCache(keeping itemIDs: Set<String>) { courseSidebarTags.pruneCache(keeping: itemIDs) }
    func clearSidebarTagCache() { courseSidebarTags.clearCache() }

    func loadSidebarNoteMeta(for request: CourseSidebarTagRequest) async -> CourseSidebarNoteMeta? {
        if let cached = cachedSidebarNoteMeta(for: request) { return cached }
        func matches() -> Bool {
            guard (request.draftToken != nil) == (request.itemID == activeNoteItemID),
                  let item = item(withID: request.itemID), item.isNotebookNote else { return false }
            return sidebarTagRequest(for: item, draftToken: request.draftToken) == request
        }
        guard matches(), let markdown = await sidebarTagMarkdown(itemID: request.itemID), !Task.isCancelled,
              let meta = await courseSidebarTags.metadata(in: markdown, request: request), !Task.isCancelled, matches() else { return nil }
        courseSidebarTags.cache(meta, for: request)
        return meta
    }
}

// A list owns its failures. Redrawing or filtering it must never start an editor load.
struct NoteListMetadata: Equatable {
    var loaded: [CourseSidebarTagRequest: CourseSidebarNoteMeta] = [:]
    var failed: Set<CourseSidebarTagRequest> = []

    @MainActor
    func loading(_ requests: [CourseSidebarTagRequest], from store: WorkspaceStore) async -> Self? {
        var next = Self()
        for request in requests {
            guard !Task.isCancelled else { return nil }
            if let meta = loaded[request] ?? store.cachedSidebarNoteMeta(for: request) {
                next.loaded[request] = meta
            } else if failed.contains(request) {
                next.failed.insert(request)
            } else if let meta = await store.loadSidebarNoteMeta(for: request) {
                next.loaded[request] = meta
            } else {
                next.failed.insert(request)
            }
        }
        return Task.isCancelled ? nil : next
    }
}

struct NoteListLoader: ViewModifier {
    @EnvironmentObject private var store: WorkspaceStore
    let items: [StudyItem]
    @Binding var metadata: NoteListMetadata
    @State private var retry = 0

    private struct Load: Equatable {
        let requests: [CourseSidebarTagRequest]
        let retry: Int
    }

    func body(content: Content) -> some View {
        let requests = items.compactMap(store.noteListRequest)
        content
            .task(id: Load(requests: requests, retry: retry)) {
                if let next = await metadata.loading(requests, from: store), next != metadata { metadata = next }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let first = metadata.failed.first {
                    let count = metadata.failed.count
                    let name = count == 1 ? "「\(first.title)」" : store.ui("\(count) 份笔记", "\(count) notes")
                    HStack(spacing: 8) {
                        Text(store.ui("暂时无法读取\(name)的标题和标签", "Could not read the title or tags for \(name)."))
                            .lineLimit(2).foregroundStyle(WeiBeiTheme.secondaryInk)
                        Button(store.ui("重试", "Retry")) {
                            metadata.failed.removeAll()
                            retry &+= 1
                        }
                        .buttonStyle(.plain).foregroundStyle(WeiBeiTheme.accent)
                        .accessibilityIdentifier("note-list-retry").background(DemoPoint(name: "demo-retry").allowsHitTesting(false))
                    }
                    .weiBeiText(12).padding(10).frame(maxWidth: .infinity).background(WeiBeiTheme.paper)
                }
            }
    }
}
