import Combine
import Foundation
import WeiBeiCore

struct CourseSidebarItemRow: Identifiable, Equatable {
    let item: StudyItem
    let tags: [String]
    let resolvedTitle: String?
    let tagRequest: CourseSidebarTagRequest?
    let courseIDs: Set<UUID>
    var id: String { item.id }
}

struct CourseSidebarNoteMeta: Equatable, Sendable {
    let tags: [String]
    let resolvedTitle: String?
}

struct CourseSidebarTagRequest: Hashable, Sendable {
    let itemID, title: String
    let storage: StudyItemStorage
    let customDisplayTitle, urlPath: String?
    let importedFileIdentity: ImportedFileIdentity?
    let contentRevision: UInt64
    let fileByteCount, memoryContentRevision: UInt64?
    let fileModificationTimeNanoseconds: Int64?
    let draftToken: UUID?

    init(item: StudyItem, memoryContentRevision: UInt64?, draftToken: UUID?) {
        (itemID, storage, title, customDisplayTitle, urlPath) = (item.id, item.storage, item.title, item.customDisplayTitle, item.urlPath)
        (importedFileIdentity, contentRevision, fileByteCount, fileModificationTimeNanoseconds) =
            (item.importedFileIdentity, item.contentRevision, item.fileByteCount, item.fileModificationTimeNanoseconds)
        (self.memoryContentRevision, self.draftToken) = (memoryContentRevision, draftToken)
    }
}

struct CourseSidebarCourseRow: Identifiable, Equatable {
    let course: Course
    let materialCount, noteCount: Int
    let materials, notes: [CourseSidebarItemRow]
    var id: UUID { course.id }
}

struct CourseSidebarProjection: Equatable {
    var courses: [CourseSidebarCourseRow] = []
    var unassignedMaterials: [CourseSidebarItemRow] = [], unassignedNotes: [CourseSidebarItemRow] = []
}

@MainActor
final class CourseSidebarModel: ObservableObject {
    private(set) var browsing = CourseSidebarProjection()
    @Published private(set) var projection = CourseSidebarProjection()
    @Published private(set) var selectedItemID: String?
    @Published private(set) var activeNotebookItemID: String?
    @Published private(set) var activeCourseID: UUID?
    @Published private(set) var interfaceLanguage: WeiBeiInterfaceLanguage
    @Published private(set) var appearanceMode: WeiBeiAppearanceMode
    @Published private(set) var query: String

    private var tagInputGeneration = 0
    private weak var store: WorkspaceStore?
    private var subscriptions: Set<AnyCancellable> = []
    private var rebuildTask: Task<Void, Never>?
    private var activeDraftToken = UUID()
    private var activeNoteTitleSignature: String?
    private var transientNoteMeta: [CourseSidebarTagRequest: CourseSidebarNoteMeta] = [:]
    private var itemsByID: [String: StudyItem] = [:]
    private(set) var projectionBuildCountForTesting = 0

    var courses: [CourseSidebarCourseRow] { projection.courses }
    var unassignedMaterials: [CourseSidebarItemRow] { projection.unassignedMaterials }
    var unassignedNotes: [CourseSidebarItemRow] { projection.unassignedNotes }
    var searchTagTaskID: String { "\(tagInputGeneration):\(query)" }
    var recentlyImportedItemIDs: Set<String> { store?.recentlyImportedItemIDs ?? [] }

    init(store: WorkspaceStore) {
        (interfaceLanguage, appearanceMode, query) = (store.interfaceLanguage, store.appearanceMode, store.librarySearch)
        start(store: store)
    }
    deinit { rebuildTask?.cancel() }

    func stop() {
        subscriptions.removeAll()
        rebuildTask?.cancel()
        transientNoteMeta.removeAll()
        itemsByID.removeAll()
        // Previous/next material still uses the library filter after the drawer closes.
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { store?.clearSidebarTagCache() }
        (rebuildTask, store) = (nil, nil)
    }

    private func start(store: WorkspaceStore) {
        self.store = store
        (selectedItemID, activeNotebookItemID, activeCourseID) = (store.selectedItemID, store.activeNotebookItemID, store.activeCourseID)
        activeNoteTitleSignature = NoteTabDisplayTitle.bodyTitleLine(from: store.noteText)
        indexItems(store.importedItems)
        rebuild()
        func observe<P: Publisher>(_ publisher: P, _ body: @escaping (CourseSidebarModel, P.Output) -> Void) where P.Failure == Never {
            publisher.dropFirst().sink { [weak self] value in
                if let self { body(self, value) }
            }.store(in: &subscriptions)
        }
        observe(store.$importedItems) { m, items in
            m.indexItems(items)
            m.store?.pruneSidebarTagCache(keeping: Set(items.map(\.id)))
            m.tagInputGeneration &+= 1
            m.scheduleRebuild()
        }
        observe(store.$courses) { m, _ in m.scheduleRebuild() }
        observe(store.$courseItemMemberships) { m, _ in m.scheduleRebuild() }
        observe(store.$selectedItemID) { $0.selectedItemID = $1 }
        observe(store.$activeNotebookItemID) { m, id in
            m.activeNotebookItemID = id
            m.invalidateDraftMeta()
        }
        observe(store.$activeCourseID) { m, id in
            m.activeCourseID = id
            m.scheduleRebuild()
        }
        observe(store.$recentlyImportedItemIDs) { m, ids in
            if !ids.isEmpty, !m.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { m.updateQuery("") }
            else { m.objectWillChange.send() }
        }
        observe(store.$interfaceLanguage) { m, lang in
            m.interfaceLanguage = lang
            m.scheduleRebuild()
        }
        observe(store.$appearanceMode) { $0.appearanceMode = $1 }
        store.$noteText.dropFirst().debounce(for: .milliseconds(120), scheduler: DispatchQueue.main).sink { [weak self] text in
            guard let self else { return }
            let signature = NoteTabDisplayTitle.bodyTitleLine(from: text)
            guard signature != activeNoteTitleSignature else { return }
            activeNoteTitleSignature = signature
            invalidateDraftMeta()
        }.store(in: &subscriptions)
    }

    private func indexItems(_ items: [StudyItem]) {
        itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }
    private func invalidateDraftMeta() {
        activeDraftToken = UUID()
        transientNoteMeta.removeAll()
        tagInputGeneration &+= 1
        scheduleRebuild()
    }
    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor [weak self] in
            await Task.yield()
            if !Task.isCancelled { self?.rebuild() }
        }
    }

    private func rebuild() {
        guard let store else { return }
        projectionBuildCountForTesting &+= 1
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var courseIDsByItemID: [String: Set<UUID>] = [:]
        for m in store.courseItemMemberships { courseIDsByItemID[m.itemID, default: []].insert(m.courseID) }
        let rows = store.importedItems.map { item -> CourseSidebarItemRow in
            let request = tagRequest(for: item, store: store)
            let meta = request.flatMap { transientNoteMeta[$0] ?? store.cachedSidebarNoteMeta(for: $0) }
            let resolvedTitle = item.isNotebookNote ? (NoteTabDisplayTitle.normalizedCustomTitle(item.customDisplayTitle) ?? meta?.resolvedTitle) : nil
            return CourseSidebarItemRow(item: item, tags: meta?.tags ?? [], resolvedTitle: resolvedTitle, tagRequest: request, courseIDs: courseIDsByItemID[item.id] ?? [])
        }
        var rowsByCourseID: [UUID: [CourseSidebarItemRow]] = [:]
        for row in rows { for courseID in row.courseIDs { rowsByCourseID[courseID, default: []].append(row) } }
        let filteredRows = normalizedQuery.isEmpty ? rows : rows.filter { itemMatches($0, query: normalizedQuery, language: interfaceLanguage) }
        let filteredIDs = Set(filteredRows.map(\.id))
        let nextCourses = store.courses.compactMap { course -> CourseSidebarCourseRow? in
            let allRows = rowsByCourseID[course.id] ?? []
            let courseMatches = !normalizedQuery.isEmpty && course.title.localizedCaseInsensitiveContains(normalizedQuery)
            let displayed = normalizedQuery.isEmpty || courseMatches ? allRows : allRows.filter { filteredIDs.contains($0.id) }
            guard normalizedQuery.isEmpty || courseMatches || !displayed.isEmpty else { return nil }
            return CourseSidebarCourseRow(
                course: course,
                materialCount: allRows.lazy.filter(\.item.isCourseMaterial).count, noteCount: allRows.lazy.filter(\.item.isNotebookNote).count,
                materials: displayed.filter(\.item.isCourseMaterial), notes: displayed.filter(\.item.isNotebookNote)
            )
        }
        let nextProjection = CourseSidebarProjection(
            courses: nextCourses,
            unassignedMaterials: filteredRows.filter { $0.item.isCourseMaterial && $0.courseIDs.isEmpty },
            unassignedNotes: filteredRows.filter { $0.item.isNotebookNote && $0.courseIDs.isEmpty }
        )
        if normalizedQuery.isEmpty { browsing = nextProjection }
        if projection != nextProjection { projection = nextProjection }
    }

    func updateQuery(_ value: String) {
        guard let store, query != value else { return }
        (query, store.librarySearch) = (value, value)
        scheduleRebuild()
    }
    func firstVisibleItemID(in itemIDs: Set<String>) -> String? {
        guard !itemIDs.isEmpty else { return nil }
        let match: ([CourseSidebarItemRow]) -> String? = { $0.first { itemIDs.contains($0.id) }?.id }
        let active = activeCourseID.flatMap { id in projection.courses.first { $0.id == id } }
        return active.flatMap { match($0.materials) ?? match($0.notes) } ?? match(projection.unassignedMaterials) ?? match(projection.unassignedNotes)
    }
    func handleEscape(dismiss: () -> Void) { if query.isEmpty { dismiss() } else { updateQuery("") } }
    func missingTagRequestsForSearch() -> [CourseSidebarTagRequest] {
        guard let store, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return store.importedItems.compactMap { item in
            guard let request = tagRequest(for: item, store: store),
                  transientNoteMeta[request] == nil, store.cachedSidebarNoteMeta(for: request) == nil else { return nil }
            return request
        }
    }
    func acceptLoadedNoteMeta(_ results: [(request: CourseSidebarTagRequest, meta: CourseSidebarNoteMeta)]) {
        guard let store else { return }
        var changed = false
        for (request, meta) in results {
            guard let item = itemsByID[request.itemID], tagRequest(for: item, store: store) == request else { continue }
            if request.draftToken != nil, transientNoteMeta[request] != meta { (transientNoteMeta[request], changed) = (meta, true) }
            else if request.draftToken == nil, store.cachedSidebarNoteMeta(for: request) != nil { changed = true }
        }
        if changed { scheduleRebuild() }
    }

    private func itemMatches(_ row: CourseSidebarItemRow, query: String, language: WeiBeiInterfaceLanguage) -> Bool {
        let tagQuery = query.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        return row.item.title.localizedCaseInsensitiveContains(query)
            || (row.resolvedTitle?.localizedCaseInsensitiveContains(query) ?? false)
            || row.item.subtitle.localizedCaseInsensitiveContains(query)
            || row.item.kind.label(language: language).localizedCaseInsensitiveContains(query)
            || (!tagQuery.isEmpty && row.tags.contains { $0.localizedCaseInsensitiveContains(tagQuery) })
    }
    private func tagRequest(for item: StudyItem, store: WorkspaceStore) -> CourseSidebarTagRequest? {
        item.isNotebookNote ? store.sidebarTagRequest(for: item, draftToken: item.id == store.activeNoteItemID ? activeDraftToken : nil) : nil
    }
}
