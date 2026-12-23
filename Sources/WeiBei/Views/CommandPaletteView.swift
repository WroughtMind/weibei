import AppKit
import SwiftUI
import WeiBeiCore

struct CommandPaletteView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var query = ""
    @State private var hits: [GlobalSearchHit] = []
    @State private var searching = false
    @State private var availability: CourseDocumentIndexAvailability = .ready
    @State private var retry = 0
    private var searchID: String { "\(store.activeCourseID?.uuidString ?? "")/\(currentCourseOnly)/\(store.commandPaletteChatsOnly)/\(retry)/\(query)" }
    @State private var selectedID: String?
    @State private var pointer: CGPoint?
    @State private var searchFocused = true
    @State private var currentCourseOnly = false
    @State private var renaming: StudySession?
    @State private var renameDraft = ""
    @State private var pendingDeletion: StudySession?

    private func buildCommands() -> [PaletteCommand] {
        let layout = WeiBeiMotion.layout
        func cmd(
            _ title: String, key: AppShortcutID? = nil, shortcut: String = "",
            anim: Animation = WeiBeiMotion.visibility(true, size: .medium), _ action: @escaping () -> Void
        ) -> PaletteCommand {
            PaletteCommand(title: title, shortcut: key.map { store.chord(for: $0).display } ?? shortcut, animation: anim, action: action)
        }
        var items = [
            cmd(store.ui("打开课程空间", "Open Course Space"), shortcut: "⌘0", anim: WeiBeiMotion.visibility(true, size: .large)) { store.presentCourseWorkspace(.hub) },
            cmd(store.ui("打开文稿", "Open Document"), shortcut: "⌘O") { store.importFilesFromPanel() },
            cmd(store.ui("新建空白笔记", "New Blank Note"), shortcut: "⌘N") { store.promptCreateBlankNotebookNote() },
            cmd(store.ui("新建对话", "New Chat"), key: .newConversation) {
                if store.courseWorkspacePresented { store.dismissCourseWorkspace() }
                _ = store.createStudySession(courseID: nil)
            },
            cmd(store.ui("聚焦课程栏", "Focus course sidebar"), key: .focusLibrary, anim: layout) { store.focus(.library) },
            cmd(store.ui("聚焦阅读", "Focus Reader"), key: .focusReader, anim: layout) { store.focus(.reader) },
            cmd(store.ui("聚焦笔记", "Focus Notes"), key: .focusNotes, anim: layout) { store.focus(.notes) },
            cmd(store.ui("聚焦对话", "Focus Chat"), key: .focusChat, anim: layout) { store.focus(.agent) },
            cmd(store.ui("上一份资料", "Previous Material"), key: .previousMaterial, anim: layout) { store.selectAdjacentItem(step: -1) },
            cmd(store.ui("下一份资料", "Next Material"), key: .nextMaterial, anim: layout) { store.selectAdjacentItem(step: 1) },
            cmd(store.showLibrary ? store.ui("收起课程栏", "Hide course sidebar") : store.ui("打开课程栏", "Show course sidebar"), key: .courseIndex) { store.toggleLibrary() },
        ] + [
            (store.ui("插入行内公式", "Insert inline formula"), "${{WEIBEI_SELECT_START}}x_i = \\frac{a}{b}{{WEIBEI_SELECT_END}}$"),
            (store.ui("插入块级公式", "Insert block formula"), "\n$$\n{{WEIBEI_SELECT_START}}E = mc^2{{WEIBEI_SELECT_END}}\n$$\n"),
            (store.ui("插入矩阵公式", "Insert matrix formula"), "\n$$\n\\begin{bmatrix}\n{{WEIBEI_SELECT_START}}a{{WEIBEI_SELECT_END}} & b \\\\\nc & d\n\\end{bmatrix}\n$$\n"),
            (store.ui("插入 Callout", "Insert callout"), store.ui("\n> [!note] 标题\n>\n> {{WEIBEI_SELECT_START}}内容{{WEIBEI_SELECT_END}}\n", "\n> [!note] Title\n>\n> {{WEIBEI_SELECT_START}}Content{{WEIBEI_SELECT_END}}\n")),
            (store.ui("插入表格", "Insert table"), store.ui("\n| A | B |\n| --- | --- |\n| {{WEIBEI_SELECT_START}}内容{{WEIBEI_SELECT_END}} |  |\n", "\n| A | B |\n| --- | --- |\n| {{WEIBEI_SELECT_START}}Content{{WEIBEI_SELECT_END}} |  |\n")),
            (store.ui("插入 Mermaid", "Insert Mermaid"), store.ui("\n```mermaid\ngraph TD\n  {{WEIBEI_SELECT_START}}A[开始] --> B[整理]{{WEIBEI_SELECT_END}}\n```\n", "\n```mermaid\ngraph TD\n  {{WEIBEI_SELECT_START}}A[Start] --> B[Organize]{{WEIBEI_SELECT_END}}\n```\n")),
        ].map { title, snippet in cmd(title, anim: layout) { store.insertMarkdownSnippet(snippet) } }
        if store.hasSelectedMaterial { items.insert(cmd(store.ui("从当前文稿开笔记", "Note from this document"), anim: layout) { store.promptCreateNotebookNoteFromCurrentMaterial() }, at: 2) }
        if store.canUseSelectedMarkdownAsNotebookNote { items.insert(cmd(store.ui("作为笔记编辑当前 Markdown", "Edit current Markdown as note")) { store.useSelectedMarkdownAsNotebookNote() }, at: 2) }
        func appendIf(_ condition: Bool, _ title: String, key: AppShortcutID? = nil, _ action: @escaping () -> Void) { if condition { items.append(cmd(title, key: key, action)) } }
        appendIf(store.canUseSelectionAgentSurface, AgentSurface.selectionFloat.actionLabel(language: store.interfaceLanguage), key: .selectionPrompt) { store.setAgentSurface(.selectionFloat) }
        appendIf(store.canCopyReference, store.copyReferenceActionTitle, key: .copyCurrentReference) { store.copyCurrentReference() }
        appendIf(store.canSearchCurrentDocument, store.ui("在文稿中查找", "Find in document"), key: .searchInMaterial) { store.revealDocumentSearch() }
        appendIf(store.selectionContext != nil, store.ui("问当前选区", "Ask Current Selection")) { store.askSelection() }
        appendIf(store.canOpenSelectedSourceReference, store.ui("打开选区来源", "Open Selection Source")) { store.openSelectedSourceReference() }
        appendIf(store.agentSurface == .selectionFloat, store.ui("关闭选区浮层", "Close Selection Panel"), key: .hideChatOverlay, store.dismissFloatingSelectionAgent)
        appendIf(store.canApplyAgentAnswer, store.ui("插入回答到笔记", "Insert Answer into Note"), key: .applyAgentAnswerToNote) { store.applyLastAgentAnswerToNote() }
        appendIf(store.canApplyAgentAnswer, store.ui("追加回答到笔记末尾", "Append Answer to End of Note"), key: .applyAgentPatchToEditor) { store.applyAgentPatchToEditor() }
        appendIf(store.canReplaceNoteSelection, store.ui("替换笔记选区", "Replace Note Selection"), key: .replaceNoteSelection) { store.replaceSelectionWithLastAgentAnswer() }
        if let id = store.paletteComposerID {
            if store.isAgentRunning(in: id) {
                items.append(cmd(store.ui("停止回答", "Stop response")) { store.cancelAgentRequest(in: id) })
            } else if !store.composerDraft(for: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(cmd(store.ui("发送问题", "Send question"), key: .submitAgentDraft) { store.submitAgentDraft(sessionID: id) })
            }
        }
        return items
    }

    private func hitCommand(_ hit: GlobalSearchHit, query: String) -> PaletteCommand {
        let kind = switch hit.result.kind {
        case .material: store.ui("资料", "Material")
        case .note: store.ui("笔记", "Note")
        case .chat: store.ui("对话", "Chat")
        }
        return PaletteCommand(title: hit.result.title, detail: "\(kind) · \(hit.courseTitle)", snippet: hit.result.matchedText, resultID: hit.id,
                              session: hit.result.sessionID.flatMap { store.studySession(withID: $0) }) { store.openGlobalSearchHit(hit, query: query) }
    }

    private func computeFiltered() -> [PaletteCommand] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let choices = store.sourceChoices, trimmed == store.commandPaletteQuery {
            return choices.ids.compactMap { id in
                guard let item = store.item(withID: id) else { return nil }
                let course = store.courseIDs(for: id).compactMap { store.course(withID: $0)?.title }.joined(separator: " · ")
                let path = item.url.map { $0.deletingLastPathComponent().lastPathComponent } ?? item.subtitle
                let detail = [item.isNotebookNote ? store.ui("笔记", "Note") : store.ui("文稿", "Document"), course, path]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                return PaletteCommand(title: store.displayTitle(for: item), detail: detail, resultID: id) {
                    store.openSourceReference(choices.reference, itemID: id)
                }
            }
        }
        if store.commandPaletteChatsOnly {
            if !trimmed.isEmpty && !searching { return hits.map { hitCommand($0, query: trimmed) } }
            let sessions = currentCourseOnly ? store.activeCourseID.map(store.studySessions(in:)) ?? [] : store.switchableStudySessions
            let chats = sessions.map { session in
                var context = session.relatedCourseIDs.compactMap { store.course(withID: $0)?.title }
                if !session.hasChatHistory {
                    context.insert(store.ui("未发送", "Unsent"), at: 0)
                    context.append(session.updatedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if store.isAgentRunning(in: session.id) { context.insert(store.ui("处理中", "Working"), at: 0) }
                if store.activeStudySessionID == session.id { context.insert(store.ui("当前对话", "Current chat"), at: 0) }
                return PaletteCommand(title: session.title, detail: context.joined(separator: " · "), resultID: session.id.uuidString, session: session) {
                    store.activateStudySession(session.id, expectedCourseID: nil, expectedScopeNeedsReview: false)
                }
            }
            return trimmed.isEmpty ? chats : chats.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
        }
        let commands = buildCommands()
        return trimmed.isEmpty ? commands : commands.filter { $0.title.localizedCaseInsensitiveContains(trimmed) } + hits.map { hitCommand($0, query: trimmed) }
    }

    var body: some View {
        let items = computeFiltered()
        let index = items.firstIndex { $0.id == selectedID } ?? 0
        let activeID = items.isEmpty ? nil : items[index].id
        func move(_ delta: Int) {
            guard !items.isEmpty else { return }
            let next = (index + delta + items.count) % items.count
            withAnimation(WeiBeiMotion.feedback) { selectedID = items[next].id }
        }
        return ZStack {
            WeiBeiTheme.chrome.opacity(0.18).overlay(Rectangle().fill(.thinMaterial).opacity(0.08))
                .ignoresSafeArea().onTapGesture { store.commandPalettePresented = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "command").foregroundStyle(searchFocused ? WeiBeiTheme.accent : WeiBeiTheme.tertiaryInk)
                    WeiBeiSearchField(
                        text: $query,
                        prompt: store.commandPaletteChatsOnly ? store.ui("搜索对话", "Search chats") : store.ui("搜索文稿、笔记、对话或命令", "Search documents, notes, or chats"),
                        isFocused: $searchFocused, fontSize: 18, drawsChrome: false, chromeHeight: 36, brandLanguage: store.interfaceLanguage
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .weibeiInputSurface(active: searchFocused, height: 36).padding(.horizontal, 12).padding(.vertical, 8)
                Rectangle().fill(WeiBeiTheme.hairline.opacity(0.72)).frame(height: 1)
                if store.commandPaletteChatsOnly {
                    HStack(spacing: 4) {
                        if store.activeCourseID != nil {
                            ForEach([false, true], id: \.self) { scoped in
                                Button(scoped ? store.ui("当前课程", "This course") : store.ui("全部对话", "All chats")) {
                                    currentCourseOnly = scoped
                                    selectedID = nil
                                }.buttonStyle(WeiBeiTextActionButtonStyle(active: currentCourseOnly == scoped))
                                    .accessibilityAddTraits(currentCourseOnly == scoped ? .isSelected : [])
                            }
                        }
                        Spacer()
                        Button {
                            store.commandPalettePresented = false
                            _ = store.createStudySession(courseID: nil)
                        } label: { Label(store.ui("新建对话", "New Chat"), systemImage: "plus") }
                            .buttonStyle(WeiBeiTextActionButtonStyle())
                    }.padding(.horizontal, 12).padding(.top, 5)
                }
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 3) {
                            if store.sourceChoices != nil, query == store.commandPaletteQuery {
                                Text(store.ui("有多个同名来源，请选择要打开的文件。", "Several sources match. Choose the file to open."))
                                    .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).padding(10)
                            }
                            if availability != .ready {
                                HStack {
                                    Text(availability == .indexing
                                         ? store.ui("正在索引，结果会陆续补齐", "Indexing. More results will appear here.")
                                         : store.ui("部分资料或对话暂时无法搜索", "Some files or chats could not be searched."))
                                        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                                    Spacer()
                                    if availability == .unavailable {
                                        Button(store.ui("重试", "Retry")) { retry += 1 }.buttonStyle(WeiBeiTextActionButtonStyle())
                                    }
                                }.padding(10)
                            }
                            if items.isEmpty && availability == .ready {
                                Text(searching ? store.ui("正在搜索…", "Searching…") : store.ui("没有匹配内容或命令", "No matching content or commands"))
                                    .weiBeiText(13).foregroundStyle(WeiBeiTheme.tertiaryInk)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 18)
                            } else {
                                ForEach(items) { commandRow($0, selected: $0.id == activeID) }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 408)
                    .onChange(of: index) { _, index in
                        if items.indices.contains(index) { withAnimation(WeiBeiMotion.layout) { proxy.scrollTo(items[index].id, anchor: .center) } }
                    }
                }
            }
            .frame(maxWidth: 500).weibeiFloatingPanel(cornerRadius: 8, shadowOpacity: 0.16).padding(.horizontal, 12)
            .background {
                PaletteKeyboardBridge { keyCode in
                    guard renaming == nil, pendingDeletion == nil else { return false }
                    switch keyCode {
                    case 126: move(-1)
                    case 125: move(1)
                    case 36: if items.indices.contains(index) { run(items[index]) }
                    case 53: store.commandPalettePresented = false
                    default: return false
                    }
                    return true
                }
            }
        }
        .alert(store.ui("重命名对话", "Rename chat"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { session in
            TextField(store.ui("对话名称", "Chat name"), text: $renameDraft)
            Button(store.ui("取消", "Cancel"), role: .cancel) {}
            Button(store.ui("保存", "Save")) { store.renameStudySession(session.id, title: renameDraft) }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            store.ui("删除这条对话？", "Delete this Chat?"),
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible, presenting: pendingDeletion
        ) { session in
            Button(store.ui("删除对话", "Delete Chat"), role: .destructive) {
                store.deleteStudySession(session.id)
                pendingDeletion = nil
            }
            Button(store.ui("取消", "Cancel"), role: .cancel) { pendingDeletion = nil }
        } message: { session in
            let names = session.relatedCourseIDs.compactMap { store.course(withID: $0)?.title }
            Text(names.isEmpty ? store.ui("消息和助手的运行记录都会删除。", "Messages and the local Agent run will be deleted.")
                 : store.ui("这条对话也会从这些课程中消失：\(names.joined(separator: "、"))。", "This Chat will also disappear from: \(names.joined(separator: ", "))."))
        }
        .onAppear { (query, searchFocused) = (store.commandPaletteQuery, true) }
        .onChange(of: searchID) { _, _ in
            availability = .ready
            (hits, searching) = ([], !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            selectedID = nil
        }
        .task(id: searchID) {
            let request = searchID
            let submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !submitted.isEmpty, store.sourceChoices == nil || submitted != store.commandPaletteQuery else {
                searching = false
                return
            }
            @MainActor func display(_ outcome: GlobalSearchOutcome) {
                guard !Task.isCancelled, request == searchID else { return }
                // A later result may be inserted above the row under the Return key.
                let keep = selectedID ?? computeFiltered().first?.id
                (hits, availability, searching) = (outcome.hits, outcome.availability, false)
                let refreshed = computeFiltered()
                selectedID = refreshed.first { $0.id == keep }?.id ?? refreshed.first?.id
            }
            let outcome = await store.searchAllCourses(currentCourseID: store.activeCourseID, query: submitted,
                                                       currentOnly: currentCourseOnly, chatsOnly: store.commandPaletteChatsOnly, onProgress: display)
            display(outcome)
        }
    }

    private func commandRow(_ command: PaletteCommand, selected: Bool) -> some View {
        return HStack(spacing: 1) {
            Button { run(command) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(command.title).weiBeiText(13, weight: .medium).lineLimit(1)
                        if let detail = command.detail, !detail.isEmpty { Text(detail).weiBeiText(11).foregroundStyle(WeiBeiTheme.secondaryInk) }
                        if let snippet = command.snippet { Text(snippet).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer()
                    if !command.shortcut.isEmpty { Text(command.shortcut).foregroundStyle(WeiBeiTheme.tertiaryInk).font(.caption.monospaced()) }
                }
                .padding(.horizontal, 13).padding(.vertical, 9).contentShape(Rectangle())
                .background(selected ? WeiBeiTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
                .scaleEffect(selected ? 1.006 : 1, anchor: .center)
            }
            .buttonStyle(.plain)
            if let session = command.session {
                Button { renameDraft = session.title; renaming = session } label: { Image(systemName: "pencil") }
                    .buttonStyle(WeiBeiIconButtonStyle(size: 26)).accessibilityLabel(store.ui("重命名", "Rename") + " " + session.title)
                Button { pendingDeletion = session } label: { Image(systemName: "trash") }
                    .buttonStyle(WeiBeiIconButtonStyle(size: 26)).accessibilityLabel(store.ui("删除", "Delete") + " " + session.title)
            }
        }
        .id(command.id)
        .onContinuousHover(coordinateSpace: .global) { phase in
            guard case .active(let point) = phase, point != pointer else { return }
            pointer = point
            if selectedID != command.id { withAnimation(WeiBeiMotion.hover) { selectedID = command.id } }
        }
    }
    private func run(_ command: PaletteCommand) {
        store.commandPalettePresented = false
        withAnimation(command.animation) { command.action() }
    }
}

private struct PaletteCommand: Identifiable {
    var title: String
    var shortcut = ""
    var animation = WeiBeiMotion.visibility(true, size: .medium)
    var detail: String? = nil, snippet: String? = nil, resultID: String? = nil
    var session: StudySession? = nil
    var action: () -> Void
    var id: String { session?.id.uuidString ?? resultID ?? title }
}

#if !targetEnvironment(macCatalyst)
private struct PaletteKeyboardBridge: NSViewRepresentable {
    var onKey: (UInt16) -> Bool
    func makeCoordinator() -> Coordinator { Coordinator(onKey: onKey) }
    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView()
    }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.onKey = onKey }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.remove() }

    final class Coordinator {
        var onKey: (UInt16) -> Bool
        private var monitor: Any?
        init(onKey: @escaping (UInt16) -> Bool) { self.onKey = onKey }
        func install() {
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.onKey(e.keyCode) == true ? nil : e }
            }
        }
        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        deinit { remove() }
    }
}
#endif
