import SwiftUI
import WeiBeiCore

struct CourseDocNoteWorkspaceView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var metadata = NoteListMetadata()
    @Binding var lens: CourseRelationLens
    let search: String
    @Binding var selectedNoteID: String?
    @Binding var selectedMaterialID: String?
    var showsGraph = false
    let isCompact: Bool
    var onEditLinks: (() -> Void)? = nil
    var createNote: (() -> Void)? = nil

    private var courseID: UUID? { store.courseWorkspaceCourseID }
    private var documents: [StudyItem] { courseID.map(store.courseMaterials(in:)) ?? [] }
    private var notes: [StudyItem] { courseID.map(store.courseNotes(in:)) ?? [] }
    private var documentIDs: Set<String> { Set(documents.map(\.id)) }
    private var noteIDs: Set<String> { Set(notes.map(\.id)) }
    private var cleanedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedDocument: StudyItem? { selectedMaterialID.flatMap { id in documents.first { $0.id == id } } }
    private var selectedNote: StudyItem? { selectedNoteID.flatMap { id in notes.first { $0.id == id } } }

    var body: some View {
        Group {
            if courseID == nil {
                CourseEmptyState(
                    title: store.ui("先选择一门课程", "Choose a course first"),
                    detail: store.ui("文稿和笔记的关联只在确定的课程里管理。", "Docs and notes are managed inside an explicit course context."),
                    systemImage: "books.vertical"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
            } else if documents.isEmpty && notes.isEmpty {
                emptyCourseState
            } else if showsGraph {
                CourseRelationPaperView(
                    lens: $lens,
                    search: search,
                    selectedNoteID: $selectedNoteID,
                    selectedMaterialID: $selectedMaterialID,
                    isCompact: isCompact,
                    allowsWorkspaceScopes: false
                )
            } else {
                listWorkspace.modifier(NoteListLoader(items: notes, metadata: $metadata))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WeiBeiTheme.paper)
        .onAppear(perform: normalizeSelection)
        .onChange(of: courseID) { _, _ in
            selectedMaterialID = nil
            selectedNoteID = nil
            normalizeSelection()
        }
        .onChange(of: documents.map(\.id)) { _, _ in normalizeSelection() }
        .onChange(of: notes.map(\.id)) { _, _ in normalizeSelection() }
    }

    private var listWorkspace: some View {
        let filteredDocs = filter(documents)
        let filteredNotes = filter(notes)
        return GeometryReader { proxy in
            if isCompact || proxy.size.width < 720 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        itemPanel(title: store.ui("文稿", "Docs"), items: filteredDocs, allCount: documents.count, kind: .materials, compact: true)
                        itemPanel(title: store.ui("笔记", "Notes"), items: filteredNotes, allCount: notes.count, kind: .notes, compact: true)
                    }
                    .padding(18)
                }
            } else {
                HStack(spacing: 0) {
                    itemPanel(title: store.ui("文稿", "Docs"), items: filteredDocs, allCount: documents.count, kind: .materials, compact: false)
                        .frame(minWidth: 250, maxWidth: .infinity)
                    CourseHairline(axis: .vertical)
                    itemPanel(title: store.ui("笔记", "Notes"), items: filteredNotes, allCount: notes.count, kind: .notes, compact: false)
                        .frame(minWidth: 250, maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func itemPanel(title: String, items: [StudyItem], allCount: Int, kind: CourseRelationLens, compact: Bool) -> some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            sectionHeader(title: title, count: allCount, kind: kind)
            CourseHairline()
            if items.isEmpty {
                itemColumnEmptyState(kind: kind, hasItemsBeforeSearch: allCount > 0)
                    .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
                    .padding(compact ? 18 : 20)
            } else if compact {
                itemListRows(items, kind: kind)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) { itemListRows(items, kind: kind) }
                        .padding(.vertical, 6)
                }
            }
        }
        if compact {
            content
                .background(WeiBeiTheme.paperRaised.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(WeiBeiTheme.hairline.opacity(0.62), lineWidth: 1) }
        } else {
            content.background(WeiBeiTheme.paper)
        }
    }

    private func itemListRows(_ items: [StudyItem], kind: CourseRelationLens) -> some View {
        ForEach(items) { item in
            itemRow(item, kind: kind)
            if item.id != items.last?.id { CourseHairline().padding(.leading, 42) }
        }
    }

    private func sectionHeader(title: String, count: Int, kind: CourseRelationLens) -> some View {
        HStack(spacing: 8) {
            Text(title).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.secondaryInk)
            Text("\(count)").weiBeiText(11, weight: .medium, design: .monospaced).foregroundStyle(WeiBeiTheme.tertiaryInk)
            Spacer(minLength: 0)
            if let courseID {
                if kind == .materials {
                    Button { store.importCourseMaterialsFromPanel(courseID: courseID) } label: { Image(systemName: "plus") }
                        .buttonStyle(WeiBeiIconButtonStyle(size: 22))
                        .help(store.ui("导入文稿", "Import docs"))
                        .accessibilityLabel(Text(store.ui("导入文稿", "Import docs")))
                } else {
                    Menu {
                        Button(store.ui("导入笔记", "Import notes")) { store.importCourseNotesFromPanel(courseID: courseID) }
                        if let createNote { Button(store.ui("新建笔记", "New note"), action: createNote) }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .buttonStyle(WeiBeiIconButtonStyle(size: 22))
                    .help(store.ui("导入或新建笔记", "Import or create a note"))
                    .accessibilityLabel(Text(store.ui("添加笔记", "Add note")))
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    private func itemRow(_ item: StudyItem, kind: CourseRelationLens) -> some View {
        let counterpart = kind == .materials ? selectedNote : selectedDocument
        let counterpartKind: CourseRelationLens = kind == .materials ? .notes : .materials
        return HStack(spacing: 0) {
            if let counterpart {
                let linked = isLinked(item: counterpart, kind: counterpartKind, counterpart: item)
                Button { toggleLink(item: counterpart, kind: counterpartKind, counterpart: item) } label: {
                    Image(systemName: linked ? "checkmark.square.fill" : "square")
                        .weiBeiText(14, weight: .medium)
                        .foregroundStyle(linked ? WeiBeiTheme.accent : WeiBeiTheme.tertiaryInk)
                        .frame(width: 28, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(store.ui("切换关联", "Toggle link")))
            }
            CourseWorkspaceRow(
                icon: kind == .notes ? "note.text" : item.kind.systemImage,
                title: store.noteListDisplayTitle(for: item, in: metadata),
                detail: itemDetail(item),
                status: relationCountLabel(for: item, kind: kind),
                selected: kind == .materials ? item.id == selectedMaterialID : item.id == selectedNoteID
            ) {
                lens = kind
                selectedMaterialID = kind == .materials ? item.id : nil
                selectedNoteID = kind == .notes ? item.id : nil
            }
            .contextMenu {
                if kind == .notes { NotePDFExportMenuItem(itemID: item.id) }
            }
        }
        .background(store.recentlyImportedItemIDs.contains(item.id) ? WeiBeiTheme.accentSoft.opacity(0.24) : .clear)
    }

    private func itemColumnEmptyState(kind: CourseRelationLens, hasItemsBeforeSearch: Bool) -> some View {
        if hasItemsBeforeSearch {
            return CourseEmptyState(
                title: store.ui("没有匹配结果", "No matching results"),
                detail: store.ui("换个搜索词；文稿与笔记仍保留在这门课中。", "Try another query. The docs and notes remain in this course."),
                systemImage: "magnifyingglass"
            )
        }
        return kind == .materials
            ? CourseEmptyState(
                title: store.ui("还没有文稿", "No docs yet"),
                detail: store.ui("点这一列顶部的加号导入 Word、PPT、PDF、HTML、Markdown 或文本。", "Use the plus on this column to import Word, PowerPoint, PDF, HTML, Markdown, or text."),
                systemImage: "doc.badge.plus"
            )
            : CourseEmptyState(
                title: store.ui("还没有笔记", "No notes yet"),
                detail: store.ui("新建或导入一篇笔记后，就能把它明确关联到文稿。", "Create or import a note, then explicitly link it to a doc."),
                systemImage: "note.text.badge.plus"
            )
    }

    private var emptyCourseState: some View {
        VStack(spacing: 18) {
            CourseEmptyState(
                title: store.ui("这门课还没有文稿或笔记", "No docs or notes yet"),
                detail: store.ui("先加入真实文稿和笔记。魏碑只会显示明确保存的文稿—笔记关系。", "Add real docs and notes first. WeiBei shows only explicitly saved doc–note links."),
                systemImage: "books.vertical"
            )
            if let courseID {
                HStack(spacing: 10) {
                    Button(store.ui("导入文稿", "Import docs")) { store.importCourseMaterialsFromPanel(courseID: courseID) }
                        .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                    Button(store.ui("导入笔记", "Import notes")) { store.importCourseNotesFromPanel(courseID: courseID) }
                        .buttonStyle(WeiBeiTextActionButtonStyle())
                }
            }
        }
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func filter(_ items: [StudyItem]) -> [StudyItem] {
        guard !cleanedSearch.isEmpty else { return items }
        return items.filter { store.itemMatchesLibrarySearch($0, query: cleanedSearch, in: metadata) || $0.id.localizedCaseInsensitiveContains(cleanedSearch) }
    }

    private func itemDetail(_ item: StudyItem) -> String {
        let subtitle = store.displaySubtitle(for: item).trimmingCharacters(in: .whitespacesAndNewlines)
        if !subtitle.isEmpty { return subtitle }
        return item.isNotebookNote ? store.ui("课程笔记", "Course note") : item.kind.label(language: store.interfaceLanguage)
    }

    private func relationCountLabel(for item: StudyItem, kind: CourseRelationLens) -> String {
        switch kind {
        case .materials:
            let count = store.linkedNoteIDs(for: item.id).filter(noteIDs.contains).count
            return store.ui("\(count) 篇笔记", "\(count) notes")
        case .notes:
            let count = store.linkedCourseSourceIDs(for: item.id).filter(documentIDs.contains).count
            return store.ui("\(count) 份文稿", "\(count) docs")
        }
    }

    private func isLinked(item: StudyItem, kind: CourseRelationLens, counterpart: StudyItem) -> Bool {
        kind == .materials
            ? store.linkedNoteIDs(for: item.id).contains(counterpart.id)
            : store.linkedCourseSourceIDs(for: item.id).contains(counterpart.id)
    }

    private func toggleLink(item: StudyItem, kind: CourseRelationLens, counterpart: StudyItem) {
        if kind == .materials {
            store.setLinkedNoteIDs(toggled(counterpart.id, in: Set(store.linkedNoteIDs(for: item.id))), for: item.id)
            selectedMaterialID = item.id
            selectedNoteID = nil
        } else {
            store.setLinkedCourseSourceIDs(toggled(counterpart.id, in: Set(store.linkedCourseSourceIDs(for: item.id))), for: item.id)
            selectedNoteID = item.id
            selectedMaterialID = nil
        }
    }

    private func normalizeSelection() {
        if let id = selectedMaterialID, !documentIDs.contains(id) { selectedMaterialID = nil }
        if let id = selectedNoteID, !noteIDs.contains(id) { selectedNoteID = nil }
        guard selectedMaterialID == nil, selectedNoteID == nil else { return }
        if lens == .materials, let first = documents.first {
            selectedMaterialID = first.id
        } else if lens == .notes, let first = notes.first {
            selectedNoteID = first.id
        } else if let first = documents.first {
            lens = .materials
            selectedMaterialID = first.id
        } else if let first = notes.first {
            lens = .notes
            selectedNoteID = first.id
        }
    }
}
