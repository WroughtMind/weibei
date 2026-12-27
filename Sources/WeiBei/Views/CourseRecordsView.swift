import Foundation
import SwiftUI
import WeiBeiCore

private func centeredCourseEmpty(_ title: String, detail: String, icon: String, padding: CGFloat = 30) -> some View {
    CourseEmptyState(title: title, detail: detail, systemImage: icon, alignment: .center)
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(padding)
}

struct CourseRecordsView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let search: String
    @Binding var selectedSessionID: UUID?
    let isCompact: Bool

    private var cleanedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var courseSessions: [StudySession] {
        guard let courseID = store.courseWorkspaceCourseID else { return [] }
        return store.sessionsTouchingCourse(courseID).sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString
        }
    }
    private var filteredSessions: [StudySession] {
        cleanedSearch.isEmpty ? courseSessions : courseSessions.filter {
            $0.title.localizedCaseInsensitiveContains(cleanedSearch) || $0.summary.localizedCaseInsensitiveContains(cleanedSearch)
                || $0.messages.contains { $0.text.localizedCaseInsensitiveContains(cleanedSearch) }
        }
    }

    var body: some View {
        let icon = "bubble.left.and.text.bubble.right"
        Group {
            if store.courseWorkspaceCourseID == nil {
                centeredCourseEmpty(store.ui("先选择一门课程", "Choose a course first"),
                                    detail: store.ui("选择课程后，这里会显示与它有关的全局对话。", "Choose a course to see the global Chats associated with it."), icon: icon)
            } else if filteredSessions.isEmpty {
                centeredCourseEmpty(
                    cleanedSearch.isEmpty ? store.ui("这门课还没有关联对话", "No Chats associated with this course") : store.ui("没有匹配的对话", "No matching Chats"),
                    detail: cleanedSearch.isEmpty
                        ? store.ui("在文稿里选中文字后点「问」，或在对话窗格开始新对话。对话本身仍保存在全局。", "Select text and choose Ask, or start a new conversation in the chat pane. The conversation itself stays global.")
                        : store.ui("换一个搜索词再试。", "Try another search term."),
                    icon: icon
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredSessions) { session in
                            let selected = session.id == selectedSessionID
                            CourseWorkspaceRow(
                                icon: icon, title: session.title, detail: sessionDetail(session),
                                status: store.isAgentRunning(in: session.id) ? store.ui("处理中", "Working") : courseRelativeDate(session.updatedAt, language: store.interfaceLanguage),
                                selected: selected
                            ) {
                                selectedSessionID = session.id
                                store.continueCourseSession(session.id, expectedCourseID: store.courseWorkspaceCourseID, expectedScopeNeedsReview: false)
                            }
                            .background(WeiBeiTheme.paperInset.opacity(selected ? 0.42 : 0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 18)
                    .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .background(WeiBeiTheme.paper)
        .onAppear {
            loadVisibleSessionMessages()
            normalizeSelectedSession()
        }
        .onChange(of: store.courseWorkspaceCourseID) { _, _ in
            selectedSessionID = nil
            loadVisibleSessionMessages()
        }
        .onChange(of: search) { _, _ in loadVisibleSessionMessages() }
        .onChange(of: courseSessions.map(\.id)) { _, _ in normalizeSelectedSession() }
    }

    private func sessionDetail(_ session: StudySession) -> String {
        let summary = session.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = summary.isEmpty ? (session.messages.last?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : summary
        let phase = coursePhaseLabel(session.flow.phase, store: store)
        let metadata = store.ui("\(session.displayedMessageCount) 条消息 · \(phase)", "\(session.displayedMessageCount) messages · \(phase)")
        return preview.isEmpty ? metadata : "\(preview.replacingOccurrences(of: "\n", with: " ")) · \(metadata)"
    }
    private func normalizeSelectedSession() {
        if let id = selectedSessionID, courseSessions.contains(where: { $0.id == id }) { return }
        selectedSessionID = courseSessions.first?.id
    }
    private func loadVisibleSessionMessages() {
        if let courseID = store.courseWorkspaceCourseID { store.ensureStudySessionMessagesLoaded(touchingCourse: courseID) }
    }
}

struct CourseMemoryWorkspaceView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let search: String
    private let location: CourseMemoryLocation?
    @State private var showProfile: Bool

    init(search: String, location: CourseMemoryLocation?) {
        self.search = search
        self.location = location
        _showProfile = State(initialValue: location?.showsProfile ?? false)
    }

    var body: some View {
        Group {
            if let courseID = store.courseWorkspaceCourseID {
                VStack(spacing: 0) {
                    Picker(store.ui("学习记忆", "Study memory"), selection: $showProfile) {
                        Text(store.ui("学习记忆", "Study memory")).tag(false)
                        Text(store.ui("知识点与目标", "Concepts & goals")).tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 360).padding(14)
                    ScrollViewReader { proxy in
                        Group {
                            if showProfile {
                                CourseProgressView(courseID: courseID, search: search).id(courseID)
                            } else {
                                ScrollView {
                                    LearningMemoryListSection(scope: .course(courseID), title: store.ui("学习记忆", "Study memory"), search: search, centerEmptyState: true)
                                        .frame(maxWidth: 660).frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .onAppear {
                            if let location, location.courseID == courseID, let id = location.entryID {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            } else {
                centeredCourseEmpty(store.ui("先选择一门课程", "Choose a course first"),
                                    detail: store.ui("学习记忆按当前课程单独保存。", "Study memory is stored separately for each course."), icon: "brain.head.profile")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(WeiBeiTheme.paper)
    }
}

struct LearningMemoryListSection: View {
    @EnvironmentObject private var store: WorkspaceStore
    let scope: LearningMemoryScope
    let title: String
    var search = ""
    var centerEmptyState = false
    var kindFilter: LearningMemoryKind? = nil
    @State private var editingMemory: LearningMemoryEntry?
    @State private var memoryPendingDeletion: LearningMemoryEntry?
    @State private var deletingMemory = false

    private var cleanedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let sessionTitles = Dictionary(uniqueKeysWithValues: store.studySessions.map { ($0.id, $0.title) })
        let all = store.orderedLearningMemoryEntries(in: scope).filter { kindFilter == nil || kindFilter == $0.kind }
        let memories = cleanedSearch.isEmpty ? all : all.filter { memory in
            store.learningMemoryKindLabel(memory.kind).localizedCaseInsensitiveContains(cleanedSearch)
                || memory.text.localizedCaseInsensitiveContains(cleanedSearch) || memory.evidence.localizedCaseInsensitiveContains(cleanedSearch)
                || memorySource(memory, sessionTitles: sessionTitles).localizedCaseInsensitiveContains(cleanedSearch)
        }
        let centeredEmpty = memories.isEmpty && centerEmptyState
        VStack(alignment: centeredEmpty ? .center : .leading, spacing: 0) {
            if !centeredEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "brain.head.profile").foregroundStyle(WeiBeiTheme.accent)
                    Text(title).weiBeiBrandFont(language: store.interfaceLanguage, size: 15, weight: .semibold)
                    Spacer()
                    Text(store.ui("\(memories.count) 条", "\(memories.count)")).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
            }
            if memories.isEmpty, !centerEmptyState {
                Text(cleanedSearch.isEmpty ? store.ui("还没有形成学习记忆。", "No learning memory yet.") : store.ui("没有匹配的学习记忆。", "No matching learning memory."))
                    .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).padding(.horizontal, 16).padding(.bottom, 14)
            } else if memories.isEmpty {
                centeredCourseEmpty(
                    cleanedSearch.isEmpty ? store.ui("还没有学习记忆", "No study memory yet") : store.ui("没有匹配的学习记忆", "No matching study memory"),
                    detail: cleanedSearch.isEmpty ? store.ui("学习过程中留下的要点会出现在这里。", "Highlights from study will appear here.") : store.ui("换一个搜索词再试。", "Try another search term."),
                    icon: "brain.head.profile", padding: 32
                )
            } else {
                ForEach(memories) { memory in
                    CourseHairline()
                    memoryRow(memory, source: memorySource(memory, sessionTitles: sessionTitles), sessions: sessionTitles).id(memory.id)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: centerEmptyState ? .infinity : nil)
        .disabled(deletingMemory)
        .sheet(item: $editingMemory) { LearningMemoryEditSheet(scope: scope, memory: $0).environmentObject(store) }
        .confirmationDialog(
            store.ui("删除这条学习记忆？", "Delete this learning memory?"),
            isPresented: Binding(get: { memoryPendingDeletion != nil }, set: { if !$0 { memoryPendingDeletion = nil } }),
            titleVisibility: .visible, presenting: memoryPendingDeletion
        ) { memory in
            Button(store.ui("删除记忆", "Delete Memory"), role: .destructive) {
                deletingMemory = true
                Task { @MainActor in
                    defer { deletingMemory = false }
                    if !(await store.deleteLearningMemory(memory.id, in: scope)) {
                        store.showImportantOperationError(store.workspaceSaveError ?? store.ui("未能删除这条记忆，请重试。", "Couldn’t delete this memory. Please try again."))
                    }
                }
            }
            Button(store.ui("取消", "Cancel"), role: .cancel) { memoryPendingDeletion = nil }
        } message: { _ in
            Text(store.ui("只删除这一条记忆，其他学习记录不受影响。", "Only this memory will be deleted. Other learning records are unchanged."))
        }
    }

    private func memoryRow(_ memory: LearningMemoryEntry, source: String, sessions: [UUID: String]) -> some View {
        let resolved = memory.status == .resolved
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Button { editingMemory = memory } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 7) {
                            Text(store.learningMemoryKindLabel(memory.kind)).weiBeiText(10.5, weight: .semibold).foregroundStyle(WeiBeiTheme.accent)
                            if resolved { Text(store.ui("已解决", "Resolved")).weiBeiText(10.5, weight: .medium).foregroundStyle(WeiBeiTheme.tertiaryInk) }
                        }
                        Text(memory.text).weiBeiText(13).foregroundStyle(WeiBeiTheme.ink).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let origin = memory.sourceDiscussion, sessions[origin.sessionID] != nil {
                    Button {
                        guard store.openDiscussionSource(origin.sessionID, messageID: origin.messageID) else { return }
                        if let courseID = scope.courseID {
                            store.memoryReturnLocation = .init(courseID: courseID, entryID: memory.id,
                                                               showsProfile: kindFilter == .goal, search: search)
                        }
                        store.dismissCourseWorkspace(restoringFocus: false)
                    } label: {
                        Label(source, systemImage: "arrow.up.backward").weiBeiText(11.5)
                            .foregroundStyle(WeiBeiTheme.accent).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("learning-memory-open-source")
                } else {
                    Text(source).weiBeiText(11).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
            }
            Button {
                if resolved { store.restoreLearningMemory(memory.id, in: scope) } else { store.resolveLearningMemory(memory.id, in: scope) }
            } label: { Image(systemName: resolved ? "arrow.uturn.backward" : "checkmark.circle") }
                .buttonStyle(WeiBeiIconButtonStyle(active: resolved, size: 24))
                .help(store.ui(resolved ? "恢复" : "标为已解决", resolved ? "Restore" : "Resolve"))
            Button(role: .destructive) { memoryPendingDeletion = memory } label: { Image(systemName: "trash") }
                .buttonStyle(WeiBeiIconButtonStyle(size: 24))
                .help(store.ui("删除记忆", "Delete Memory")).accessibilityLabel(store.ui("删除记忆", "Delete Memory"))
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private func memorySource(_ memory: LearningMemoryEntry, sessionTitles: [UUID: String]) -> String {
        let revisions = memory.revisions?.count ?? 0
        let label: String
        if let origin = memory.sourceDiscussion {
            if let title = sessionTitles[origin.sessionID] {
                label = memory.sessionID == nil
                    ? store.ui("手动修改 · 原始对话“\(title)”", "Edited manually · Originally from “\(title)”")
                    : store.ui("来自“\(title)”", "From “\(title)”")
            } else {
                label = store.ui("原对话不可用", "Original conversation unavailable")
            }
        } else if memory.origin == .userStatement || memory.revisions?.last?.actor == .user {
            label = store.ui("用户维护", "User maintained")
        } else {
            label = store.ui("自动记录 · 无来源对话", "Recorded automatically · No source conversation")
        }
        return label + store.ui(" · 修订 \(revisions) 次", " · \(revisions) revisions")
    }
}

extension LearningMemoryEntry {
    var sourceDiscussion: (sessionID: UUID, messageID: UUID?)? {
        if let sessionID { return (sessionID, messageID) }
        guard let previous = revisions?.last(where: { $0.sessionID != nil }),
              let id = previous.sessionID else { return nil }
        return (id, previous.messageID)
    }
}

private struct LearningMemoryEditSheet: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    let scope: LearningMemoryScope
    let memory: LearningMemoryEntry
    @State private var kind: LearningMemoryKind
    @State private var text: String
    @State private var saving = false
    @State private var error: String?

    init(scope: LearningMemoryScope, memory: LearningMemoryEntry) {
        (self.scope, self.memory, _kind, _text) = (scope, memory, State(initialValue: memory.kind), State(initialValue: memory.text))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(store.ui("修改学习记忆", "Edit Learning Memory")).weiBeiBrandFont(language: store.interfaceLanguage, size: 18, weight: .semibold)
            Picker(store.ui("类型", "Kind"), selection: $kind) {
                ForEach(LearningMemoryKind.allCases, id: \.self) { Text(store.learningMemoryKindLabel($0)).tag($0) }
            }
            TextEditor(text: $text)
                .weiBeiText(13).foregroundColor(WeiBeiTheme.ink).scrollContentBackground(.hidden)
                .frame(minHeight: 110).padding(8).background(WeiBeiTheme.paperInset.opacity(0.45))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(WeiBeiTheme.hairline, lineWidth: 1) }
            if let error {
                Text(error).weiBeiText(12).foregroundStyle(WeiBeiTheme.failure).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(store.ui("取消", "Cancel")) { dismiss() }.buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary))
                Button(saving ? store.ui("保存中…", "Saving…") : store.ui("保存修改", "Save")) {
                    (saving, error) = (true, nil)
                    Task { @MainActor in
                        defer { saving = false }
                        if await store.updateLearningMemory(memory.id, in: scope, kind: kind, text: text) { dismiss() }
                        else { error = store.workspaceSaveError ?? store.ui("未能保存这条记忆，请重试。", "Couldn’t save this memory. Please try again.") }
                    }
                }
                .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary))
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .disabled(saving).interactiveDismissDisabled(saving)
        .padding(22).frame(width: 460).foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paper).weiBeiFittedSheet()
    }
}

private struct CourseProgressView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let courseID: UUID
    let search: String
    @State private var goal = ""
    @State private var saving = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(store.ui("知识点掌握状态", "Concept mastery"), systemImage: "graduationcap")
                    .weiBeiText(15, weight: .semibold).padding(.horizontal, 16)
                ConceptEditor(courseID: courseID, entry: nil)
                let entries = store.courseKnowledgeProfiles.first { $0.courseID == courseID }?.entries ?? []
                ForEach(entries.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }, id: \.id) { entry in
                    CourseHairline()
                    ConceptEditor(courseID: courseID, entry: entry).id(entry.id)
                }
                Divider().padding(.vertical, 4)
                HStack {
                    TextField(store.ui("新的学习目标", "New learning goal"), text: $goal)
                        .textFieldStyle(.roundedBorder).onSubmit(addGoal)
                    Button(store.ui("添加目标", "Add goal"), action: addGoal)
                        .disabled(saving || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.horizontal, 16)
                LearningMemoryListSection(scope: .course(courseID), title: store.ui("学习目标", "Learning goals"), search: search, kindFilter: .goal)
            }.padding(.vertical, 16).frame(maxWidth: 660, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func addGoal() {
        guard !saving else { return }
        let original = goal
        saving = true
        Task {
            if await store.addLearningGoal(original, in: courseID), goal == original { goal = "" }
            saving = false
        }
    }
}

private struct ConceptEditor: View {
    @EnvironmentObject private var store: WorkspaceStore
    let courseID: UUID
    let entry: CourseKnowledgeProfileEntry?
    @State private var draft = ""
    @State private var status = ""
    @State private var saving = false
    @State private var confirmRemoval = false
    private let states = [("已掌握", "Mastered"), ("练习中", "Practicing"), ("需巩固", "Needs review")]

    var body: some View {
        HStack(spacing: 10) {
            TextField(store.ui("知识点与备注", "Concept and notes"), text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
            Menu {
                ForEach(states, id: \.0) { item in Button(store.ui(item.0, item.1)) { status = item.0 } }
            } label: {
                Text(states.first { $0.0 == status }.map { store.ui($0.0, $0.1) } ?? store.ui("掌握状态", "Mastery"))
            }.fixedSize()
            Button(entry == nil ? store.ui("添加", "Add") : store.ui("保存", "Save")) {
                save(text)
            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == entry?.text)
            if entry != nil {
                Button { confirmRemoval = true } label: { Image(systemName: "trash") }
                    .buttonStyle(WeiBeiIconButtonStyle(size: 24))
                    .accessibilityLabel(store.ui("删除知识点", "Delete concept"))
                    .confirmationDialog(store.ui("删除这个知识点？", "Delete this concept?"), isPresented: $confirmRemoval) {
                        Button(store.ui("删除", "Delete"), role: .destructive) { save(nil) }
                    }
            }
        }
        .disabled(saving).padding(.horizontal, 16)
        .onChange(of: entry?.text, initial: true) { _, value in
            var raw = value ?? ""
            if raw.hasPrefix("用户自述：") { raw.removeFirst("用户自述：".count) }
            status = states.first { raw.hasPrefix($0.0 + "：") }?.0 ?? ""
            draft = status.isEmpty ? raw : String(raw.dropFirst(status.count + 1))
        }
    }

    private var text: String {
        "用户自述：" + (status.isEmpty ? "" : status + "：") + draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save(_ value: String?) {
        let original = text
        saving = true
        Task {
            if await store.saveCourseConcept(entry, text: value, in: courseID), entry == nil, text == original { draft = ""; status = "" }
            saving = false
        }
    }
}
