#if targetEnvironment(macCatalyst)
import UIKit
private typealias OrbitRepresentable = UIViewRepresentable
typealias OrbitPlatformView = UIView
#else
import AppKit
private typealias OrbitRepresentable = NSViewRepresentable
typealias OrbitPlatformView = NSView
#endif
import QuartzCore
import UniformTypeIdentifiers
import SwiftUI
import WeiBeiCore

private struct PaneHoverCursorModifier: ViewModifier {
    let cursor: String
    @State private var pushed = false

    private func sync(_ active: Bool) {
        guard active != pushed else { return }
        pushed = active
#if targetEnvironment(macCatalyst)
        if active { CatalystDesktopWindow.shared.pushCursor(cursor) } else { CatalystDesktopWindow.shared.popCursor() }
#else
        if active { (["openHand": NSCursor.openHand, "resizeUpDown": .resizeUpDown, "resizeLeftRight": .resizeLeftRight, "crosshair": .crosshair][cursor] ?? .arrow).push() }
        else { NSCursor.pop() }
#endif
    }
    func body(content: Content) -> some View { content.onHover { sync($0) }.onDisappear { sync(false) } }
}

private extension View {
    func paneHoverCursor(_ cursor: String) -> some View { modifier(PaneHoverCursorModifier(cursor: cursor)) }

    func weibeiPaneHeaderChrome(compact: Bool = false) -> some View {
        padding(.horizontal, compact ? 10 : 16).frame(height: compact ? 44 : 54)
            .background(WeiBeiGlassHeaderBackground(paperOpacity: 0.72, materialOpacity: 0.12))
            .overlay(alignment: .top) { Rectangle().fill(WeiBeiTheme.glassHighlight.opacity(0.06)).frame(height: 1) }
            .overlay(alignment: .bottom) { WeiBeiHeaderHandoffFade(height: 28, opacity: 0.34).offset(y: compact ? 18 : 28).scaleEffect(y: compact ? 0.72 : 1, anchor: .top) }
            .shadow(color: WeiBeiTheme.ink.opacity(0.012), radius: 7, y: 2).zIndex(1)
    }

    func withoutAnimation(_ action: () -> Void) {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction, action)
    }
}

private func paneIconButton(
    _ icon: String, label: String, help: String? = nil, active: Bool = false,
    size: CGFloat = 24, prominence: WeiBeiIconButtonProminence = .neutral, cornerRadius: CGFloat = 6, action: @escaping () -> Void
) -> some View {
    Button(action: action) { Image(systemName: icon) }
        .buttonStyle(WeiBeiIconButtonStyle(active: active, size: size, prominence: prominence, cornerRadius: cornerRadius))
        .accessibilityLabel(Text(label)).help(help ?? label)
}

@MainActor
private func paneContentRail(
    label: String, items: [ContentRailItem], activeID: String?, store: WorkspaceStore,
    railOnly: Bool, width: CGFloat, topInset: CGFloat, bottomInset: CGFloat = 0, onActivate: @escaping (ContentRailItem) -> Void
) -> some View {
    ContentRailView(
        label: label, items: items, activeID: activeID ?? items.first?.id, appearanceMode: store.appearanceMode,
        isRailOnly: railOnly, availableWidth: width, topInset: railOnly ? 0 : topInset, bottomInset: railOnly ? 0 : bottomInset,
        onActivate: onActivate, motionPreference: store.motionPreference
    ).zIndex(4)
}

struct WeiBeiPaneHeader<Actions: View>: View {
    var title: String, latinMark: String? = nil, subtitle: String, appearanceMode: WeiBeiAppearanceMode
    var reorderRole: WorkspacePaneRole? = nil, availableWidth: CGFloat = 960
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        let (compact, tight, isASCII) = (availableWidth < 420, availableWidth < 300, title.unicodeScalars.allSatisfy(\.isASCII))
        HStack(spacing: compact ? 6 : 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(isASCII ? WeiBeiTypography.englishBrandFont(size: compact ? 15 : 18, weight: .semibold) : .system(size: compact ? 15 : 18, weight: .semibold, design: .serif))
                    .foregroundStyle(WeiBeiTheme.ink).lineLimit(1).minimumScaleFactor(0.78).layoutPriority(2)
                if let latinMark, !tight {
                    Text(latinMark).font(WeiBeiTypography.englishBrandFont(size: compact ? 8.5 : 9.5, weight: .semibold))
                        .tracking(0.8).foregroundStyle(WeiBeiTheme.accent.opacity(0.78)).baselineOffset(1).lineLimit(1).layoutPriority(0)
                }
                Text(subtitle).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(1).opacity(compact ? 0 : 1).frame(maxWidth: compact ? 0 : .infinity, alignment: .leading).clipped()
            }.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
            actions().layoutPriority(3)
        }
        .weibeiPaneHeaderChrome(compact: compact)
        .modifier(PaneHeaderReorderModifier(role: reorderRole)).accessibilityLabel(Text("\(title). \(subtitle)"))
    }
}

struct PaneHeaderReorderModifier: ViewModifier {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: WorkspaceStore
    @State private var ui = (dragActive: false, hovering: false, verticalDrag: false)
    var role: WorkspacePaneRole?, liftsContent = true

    func body(content: Content) -> some View {
        if let role {
            content
                .overlay {
                    if ui.dragActive {
                        Capsule().fill(WeiBeiTheme.secondaryInk.opacity(0.42)).frame(width: 2, height: 28)
                            .frame(maxWidth: .infinity).padding(.horizontal, 6).transition(WeiBeiTransition.floating)
                    }
                }
                .weiBeiFadeWhenReducingMotion(ui.dragActive).contentShape(Rectangle())
                .offset(y: liftsContent && !reduceMotion && (ui.hovering || ui.dragActive) ? -1 : 0)
                .scaleEffect(reduceMotion || !liftsContent ? 1 : (ui.dragActive ? 1.01 : ui.hovering ? 1.004 : 1), anchor: .top)
                .textSelection(.disabled)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .onChanged { value in
                            guard !ui.verticalDrag else { return }
                            if !ui.dragActive {
                                guard abs(value.translation.width) > abs(value.translation.height) else {
                                    ui.verticalDrag = true
                                    return
                                }
                                store.beginThreePaneReorder(role)
                                ui.dragActive = true
                            }
                            store.updateThreePaneReorder(role, horizontalDelta: value.translation.width)
                        }
                        .onEnded { value in
                            ui.verticalDrag = false
                            guard ui.dragActive else { return }
                            store.finishThreePaneReorder(role, horizontalDelta: value.translation.width, velocity: value.velocity.width)
                            if ui.dragActive { withAnimation(WeiBeiMotion.reorderSettle) { ui.dragActive = false } }
                        }
                )
                .onHover { value in withAnimation(WeiBeiMotion.hover) { ui.hovering = value } }.paneHoverCursor("openHand")
                .onChange(of: store.normalizedThreePaneOrder) { _, _ in if ui.dragActive { withAnimation(WeiBeiMotion.reorderSettle) { ui.dragActive = false } } }
                .onDisappear { if ui.dragActive { store.cancelThreePaneReorder() } }.animation(WeiBeiMotion.hover, value: ui.hovering)
        } else { content }
    }
}

#if !targetEnvironment(macCatalyst)
private struct AccessibilityFrameProbe: NSViewRepresentable {
    let identifier: String
    func makeNSView(context: Context) -> NSView {
        let p = NSView()
        p.wantsLayer = true
        p.setAccessibilityElement(true)
        p.setAccessibilityRole(.group)
        p.setAccessibilityIdentifier(identifier)
        p.setAccessibilityLabel("weibei pane frame anchor")
        return p
    }
    func updateNSView(_ nsView: NSView, context: Context) { nsView.setAccessibilityIdentifier(identifier) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: max(proposal.width ?? nsView.bounds.width, 1), height: max(proposal.height ?? nsView.bounds.height, 1))
    }
}
#endif

struct NotePaneView: View {
    @Environment(\.weiBeiTextScale) private var titleScale
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @AppStorage("weibei.notes.typewriterMode") private var notesTypewriterMode = false
    @State private var ui = (
        tabTitleDraft: "", editingTabTitle: false, reviewingConflict: false,
        recoveryGeneration: 0, recoveryState: EditorRecoveryState.idle,
        outline: [NoteEditorOutlineItem](), activeRailID: nil as String?
    )
    var showsPaneHeader = true, reorderRole: WorkspacePaneRole? = nil

    private var hasNoteContent: Bool { store.activeNoteItem != nil || store.blankNoteDraftMaterialID != nil }

    var body: some View {
        GeometryReader { geometry in
            let railOnly = ContentRailMetrics.isRailOnly(availableWidth: geometry.size.width, allowed: true)
            let railItems = ui.outline.map { h in
                ContentRailItem(id: h.id, position: CGFloat(h.position), level: max(h.level - 1, 0), title: h.title, excerpt: "",
                                metadata: store.ui("第 \(h.index + 1) / \(ui.outline.count) 节 · H\(h.level)", "Section \(h.index + 1) / \(ui.outline.count) · H\(h.level)"))
            }
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    if showsPaneHeader && hasNoteContent {
                        if let draft = store.notebookCreationDraft {
                            NotebookCreationPanel(draft: draft).weibeiPaneHeaderChrome()
                                .modifier(PaneHeaderReorderModifier(role: reorderRole)).transition(.move(edge: .leading).combined(with: .opacity))
                        } else {
                            WeiBeiPaneHeader(title: store.ui("笔记", "Notes"), latinMark: store.interfaceLanguage == .chinese ? "NOTE" : nil,
                                             subtitle: store.agentNoteTitle, appearanceMode: store.appearanceMode, reorderRole: reorderRole) { noteHeaderActions }
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    NoteSaveNotice(session: store.noteEditingSession, reviewingConflict: $ui.reviewingConflict)
                        .id(store.activeNoteEditorDocumentID)
                    noteBody
#if targetEnvironment(macCatalyst)
                        .environment(\.documentHoverTitleScale, !showsPaneHeader && !railOnly ? titleScale : nil)
#endif
                }.opacity(railOnly ? 0 : 1).allowsHitTesting(!railOnly)
                paneContentRail(label: store.ui("文稿目录", "Draft outline"), items: railItems, activeID: ui.activeRailID, store: store,
                                railOnly: railOnly, width: geometry.size.width, topInset: showsPaneHeader ? 44 : 34) { item in
                    guard let index = Int(item.id.replacingOccurrences(of: "note-heading-", with: "")) else { return }
                    ui.activeRailID = item.id
                    let nav = { store.noteEditorCommand = NoteEditorCommand(kind: .scrollToHeading, markdown: String(index)) }
                    if railOnly { store.requestPaneExpansion(.notes, onCompleted: nav) } else { nav() }
                }
            }
            .overlay(alignment: .top) {
                if !showsPaneHeader && hasNoteContent && !railOnly {
                    ZStack(alignment: .top) {
                        ImmersiveHoverTitleView(mark: "NOTE", title: store.agentNoteTitle, appearanceMode: store.appearanceMode,
                                                isPinned: store.notebookCreationDraft != nil, reorderRole: reorderRole,
                                                titleRename: noteTabRename) { noteHeaderActions }
                        if let draft = store.notebookCreationDraft {
                            NotebookCreationPanel(draft: draft).padding(.horizontal, 10).frame(maxWidth: 420).padding(.top, PaneTitleMetrics.slipHeight(titleScale) + PaneTitleMetrics.height(titleScale) + 6).transition(WeiBeiTransition.floating)
                        }
                    }
#if targetEnvironment(macCatalyst)
                    .modifier(CatalystPaneToolbarPlacement())
#endif
                }
            }
        }
        .frame(minHeight: 280).foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paper)
        .animation(WeiBeiMotion.visibility(store.notebookCreationDraft != nil, size: .medium), value: store.notebookCreationDraft?.id)
        .opacity(store.notePickerPresented ? 0 : 1).allowsHitTesting(!store.notePickerPresented).accessibilityHidden(store.notePickerPresented)
        .overlay {
            if store.notePickerPresented {
                ContextualContentPicker(kind: .note).overlay(alignment: .topTrailing) {
                    Button(store.ui("返回当前笔记", "Back to current note")) {
                        store.closeContextualBrowser(.note)
                    }
                    .buttonStyle(.plain).weiBeiText(11.5).foregroundStyle(WeiBeiTheme.secondaryInk).padding(.horizontal, 16).padding(.top, 4)
                }
            }
        }
        .sheet(isPresented: $ui.reviewingConflict) { NoteConflictComparisonView().environmentObject(store) }
        .onDisappear { store.noteEditingSession.requestSnapshot() }
        .onChange(of: store.activeNoteItemID) { _, _ in
            (store.notePickerPresented, ui.reviewingConflict, ui.editingTabTitle, ui.recoveryState, ui.outline, ui.activeRailID) = (false, false, false, .idle, [], nil)
        }
        .onChange(of: paneState.focusedPane) { _, pane in if pane != .notes { store.noteEditingSession.requestSnapshot() } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("stable-document-slot-reader").accessibilityLabel(Text("notes reader pane"))
    }

    @ViewBuilder private var noteHeaderActions: some View {
        let twLabel = notesTypewriterMode ? store.ui("关闭打字机模式", "Turn Off Typewriter Mode") : store.ui("开启打字机模式", "Turn On Typewriter Mode")
        let promptCreate = { (fromMaterial: Bool) in
            withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
                if fromMaterial { store.promptCreateNotebookNoteFromCurrentMaterial() } else { store.promptCreateBlankNotebookNote() }
            }
        }
        NoteSaveStatusLabel(session: store.noteEditingSession)
        paneIconButton("keyboard", label: twLabel, active: notesTypewriterMode) { notesTypewriterMode.toggle() }
            .accessibilityValue(Text(notesTypewriterMode ? store.ui("开启", "On") : store.ui("关闭", "Off"))).accessibilityIdentifier("notes-typewriter-toggle")
        if let itemID = store.activeNoteItemID {
            paneIconButton("square.and.arrow.up", label: store.ui("导出 PDF…", "Export PDF…")) { store.notePDFExportRequest = NotePDFExportRequest(itemID: itemID) }
                .accessibilityIdentifier("note-pdf-open")
        }
        ContextualContentListButton(kind: .note)
        ExcerptBookButton()
        if store.hasSelectedMaterial {
            Menu {
                Button(store.ui("空白课程笔记", "Blank Course Note")) { promptCreate(false) }
                Button(store.ui("当前文稿笔记", "Note for this document")) { promptCreate(true) }
            } label: { Image(systemName: "doc.badge.plus") }
                .buttonStyle(WeiBeiIconButtonStyle(size: 24)).accessibilityLabel(Text(store.ui("新建课程笔记", "New Course Note")))
                .help(store.ui("新建空白笔记或当前文稿笔记", "Create a blank note or a note for this document"))
        } else {
            paneIconButton("doc.badge.plus", label: store.ui("新建空白课程笔记", "New Blank Course Note"), help: store.ui("新建空白课程笔记", "Create a blank course note")) { promptCreate(false) }
        }
    }

    private var noteTabRename: HoverTitleRename? {
        guard let noteID = store.activeNoteItem?.id else { return nil }
        let setEditing = { (editing: Bool) in withAnimation(WeiBeiMotion.visibility(editing)) { ui.editingTabTitle = editing } }
        return HoverTitleRename(
            draft: $ui.tabTitleDraft, isEditing: ui.editingTabTitle,
            hint: store.ui("点击重命名显示名；清空后恢复自动跟随", "Click to rename the tab title; clear it to resume auto-follow"),
            begin: {
                ui.tabTitleDraft = store.agentNoteTitle
                setEditing(true)
            },
            commit: {
                store.setNoteCustomDisplayTitle(ui.tabTitleDraft, for: noteID)
                setEditing(false)
            },
            cancel: { setEditing(false) }
        )
    }

    @ViewBuilder private var noteBody: some View {
        if !hasNoteContent {
            ContextualContentPicker(kind: .note)
        } else if store.activeNoteIsLoading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(Text(store.ui("正在载入笔记", "Loading note")))
        } else if ui.recoveryState == .stopped {
            VStack(spacing: 12) {
                Text(store.ui("编辑器连续恢复失败，已停止自动重建。恢复草稿仍保留，可手动重试。", "The editor repeatedly failed to recover, so automatic rebuilding stopped. The recovery draft is preserved; retry manually."))
                    .weiBeiText(13, weight: .medium).foregroundStyle(WeiBeiTheme.ink).multilineTextAlignment(.center)
                Button(store.ui("重试编辑器", "Retry Editor")) {
                    ui.recoveryState.retryManually()
                    ui.recoveryGeneration &+= 1
                }.buttonStyle(.bordered)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let gen = ui.recoveryGeneration
            RichMarkdownEditorView(
                documentID: store.activeNoteEditorDocumentID, markdown: store.noteText,
                command: Binding(get: { store.noteEditorCommand }, set: { store.noteEditorCommand = $0 }),
                editingSession: store.noteEditingSession, isEditable: true,
                isFocused: paneState.focusedPane == .notes, focusRequest: paneState.focusRequest,
                markdownBaseURL: store.currentMarkdownBaseURL, attachmentDirectory: store.currentAttachmentDirectory,
                searchQuery: store.noteSearch, searchRequest: store.noteSearchRequest,
                appearanceMode: store.appearanceMode, interfaceLanguage: store.interfaceLanguage, hidesHostedDocument: store.notePickerPresented,
                onSelectionChange: { store.updateSelection($0, source: .note, anchor: $1) },
                onSelectionFormattingChange: { store.interaction.noteSelectionFormatting = $0 },
                onLinkEditorRequest: { store.interaction.noteLinkEditorRequest &+= 1 },
                onAskAgentWithSelection: { text, anchor in
                    store.noteEditingSession.requestSnapshot()
                    store.updateSelection(text, source: .note, anchor: anchor)
                    store.askSelection()
                },
                onActiveHeadingChange: { ui.activeRailID = $0.map { "note-heading-\($0)" } }, onOutlineChange: { ui.outline = $0 },
                onWikiLink: { store.openOrCreateWikiNote(title: $0) }, onSourceReference: { store.openSourceReference($0) },
                onRenderReady: { if gen == ui.recoveryGeneration { ui.recoveryState.renderBecameReady() } },
                onRenderFailure: {
                    guard gen == ui.recoveryGeneration else { return }
                    store.noteEditingSession.invalidateBridgeGeneration()
                    Task { await store.reconcileActiveNoteEditorWithBackingFile() }
                    if ui.recoveryState.renderFailed() { ui.recoveryGeneration &+= 1 }
                },
                onContentCommandPending: { store.noteEditorContentCommandPending($1, documentID: $0) },
                onContentCommandApplied: { store.noteEditorContentCommandApplied($1, documentID: $0) },
                onCommandRejected: { store.noteEditorCommandRejected($1, documentID: $0) },
                onSearchResult: { if $0 == store.noteSearch { store.noteSearchFound = $1 } }
            )
#if targetEnvironment(macCatalyst)
            .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea(.container, edges: .top)
#endif
            .id("\(store.activeNoteEditorDocumentID):\(ui.recoveryGeneration)").background(WeiBeiTheme.paper)
        }
    }
}

struct NoteConflictComparisonView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var ui = (resolving: false, task: nil as Task<Void, Never>?)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.ui("选择要保留的正文", "Choose the text to keep")).weiBeiText(18, weight: .semibold)
            Text(store.ui("两份正文都可以选中复制。确认后，另一份会保留在备份中。", "You can select and copy both versions. The other version is backed up before applying your choice.")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
            if let conflict = store.noteEditorRecoveryConflict {
                HStack(alignment: .top, spacing: 16) {
                    ForEach([(true, store.ui("磁盘中的正文", "Text on disk"), conflict.diskMarkdown),
                             (false, store.ui("魏碑中未写入的正文", "Unsaved text in WeiBei"), conflict.checkpoint.markdown)], id: \.0) { useDisk, title, markdown in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(title).weiBeiText(13, weight: .semibold)
                            ScrollView {
                                Text(markdown.isEmpty ? store.ui("（空白正文）", "(Empty text)") : markdown)
                                    .weiBeiText(13).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(12)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(WeiBeiTheme.paperRaised)
                            Button(useDisk ? store.ui("使用磁盘版本", "Use disk version") : store.ui("保留魏碑版本", "Keep WeiBei version")) {
                                ui.resolving = true
                                ui.task = Task {
                                    await store.resolveNoteEditorRecoveryConflict(useDisk: useDisk)
                                    ui.resolving = false
                                    if store.noteEditorRecoveryConflict == nil { dismiss() }
                                }
                            }.disabled(ui.resolving)
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
            if let error = store.importantOperationError { Text(error).weiBeiText(12).foregroundStyle(WeiBeiTheme.failure) }
            HStack {
                Spacer()
                Button(store.ui("暂不处理", "Decide later")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(ui.resolving)
            }
        }
        .padding(24).frame(minWidth: 620, idealWidth: 820, minHeight: 420, idealHeight: 580)
        .background(WeiBeiTheme.paper).foregroundStyle(WeiBeiTheme.ink).preferredColorScheme(store.appearanceMode.colorScheme)
        .modifier(UserOperationRiskPresenter(choices: store.userOperationRisks, context: .noteConflict)).onDisappear { ui.task?.cancel() }
    }
}

enum EditorRecoveryState: Equatable {
    case idle, rebuilding, stopped
    mutating func renderFailed() -> Bool {
        let canRebuild = self == .idle
        self = canRebuild ? .rebuilding : .stopped
        return canRebuild
    }
    mutating func renderBecameReady() { if self != .stopped { self = .idle } }
    mutating func retryManually() { self = .idle }
}

private struct NoteSaveStatusLabel: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var session: NoteEditingSession
    @State private var detail: String?

    var body: some View {
        let status = store.activeNoteSaveStatus
        if status == .writtenToFile || status == .savedInWeiBei {
            let file = status == .writtenToFile
            let title = file ? store.ui("已写入原文件", "Saved to the file") : store.ui("已保存在魏碑中", "Saved in WeiBei")
            Button {
                detail = file ? store.activeNoteItem.flatMap { store.resolvedLibraryURL(for: $0)?.path } ?? title : title
            } label: {
                Image(systemName: file ? "checkmark.circle" : "internaldrive")
                    .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(title).accessibilityLabel(title)
            .popover(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).weiBeiText(13, weight: .semibold)
                    if let detail, detail != title {
                        Text(detail).weiBeiText(12).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: 340, alignment: .leading).padding(14)
            }
            .onChange(of: store.activeNoteItemID) { _, _ in detail = nil }
        }
    }
}

private struct NoteMarkdownCopy: FileDocument {
    static let type = UTType(filenameExtension: "md") ?? .plainText
    static let readableContentTypes = [type]
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let value = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
        text = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct NoteSaveNotice: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var session: NoteEditingSession
    @Binding var reviewingConflict: Bool
    @State private var copy: NoteMarkdownCopy?
    @State private var exporting = false
    @State private var busy = false
    @State private var detail: String?

    var body: some View {
        let id = store.activeNoteEditorDocumentID
        let conflict = store.noteEditorRecoveryConflict
        let reason = store.noteOperationErrorsByItemID[id]
        Group {
            if !id.isEmpty && (store.activeNoteSaveStatus.showsStatusLabel || reason != nil) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(title(conflict), systemImage: "exclamationmark.triangle")
                        .weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = detail ?? reason {
                        Text(detail).weiBeiText(12).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { actions(id, conflict: conflict) }.fixedSize()
                        VStack(alignment: .leading, spacing: 6) { actions(id, conflict: conflict) }
                    }
                    .buttonStyle(WeiBeiTextActionButtonStyle()).disabled(busy)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading).background(WeiBeiTheme.paperRaised)
                .accessibilityIdentifier("note-save-notice")
            }
        }
        .fileExporter(isPresented: $exporting, document: copy, contentType: NoteMarkdownCopy.type,
                      defaultFilename: store.agentNoteTitle.replacingOccurrences(of: "/", with: "-") + store.ui(" 副本.md", " copy.md")) { result in
            copy = nil
            switch result {
            case .success: store.showTransientNoteStatus(store.ui("已另存正文副本。", "Saved a separate text copy."))
            case .failure(let error): store.showImportantOperationError(error.localizedDescription)
            }
        }
    }

    private func title(_ conflict: NoteEditorRecoveryConflict?) -> String {
        if let conflict {
            return conflict.checkpointIsPersisted
                ? store.ui("原文件有外部修改。魏碑已保留你的版本，尚未覆盖原文件。", "The file changed outside WeiBei. Your version is saved separately.")
                : store.ui("原文件有外部修改。你的版本仍在编辑器里，请先另存正文。", "The file changed outside WeiBei. Save a separate copy before closing the editor.")
        }
        return store.activeNoteItem?.editsBackingMarkdownFile == true
            ? store.ui("未能确认写回原文件，请重试或另存正文。", "Could not confirm the file was updated. Retry or save a copy.")
            : store.ui("笔记尚未保存，请保留窗口并重试或另存正文。", "The note is not saved. Keep this window open and retry or save a copy.")
    }

    @ViewBuilder private func actions(_ id: String, conflict: NoteEditorRecoveryConflict?) -> some View {
        Button(conflict == nil ? store.ui("重试保存", "Retry save") : store.ui("对比版本…", "Compare versions…")) {
            busy = true
            Task {
                defer { busy = false }
                guard await store.freshActiveNoteEditorSnapshot(), id == store.activeNoteEditorDocumentID else {
                    detail = store.ui("尚未取得编辑器的最新正文，请稍后再试。", "The latest edits are not available yet. Try again shortly.")
                    return
                }
                if store.noteEditorRecoveryConflict != nil { reviewingConflict = true }
                else if store.activeNoteItem?.editsBackingMarkdownFile == true { await store.retryActiveNoteSaveFromUser() }
                else { _ = await store.flushPendingWorkspaceSaveAsync() }
            }
        }
        Button(store.ui("另存正文…", "Save text copy…")) {
            busy = true
            Task {
                defer { busy = false }
                do {
                    let text = try await store.activeNoteTextForCopy(documentID: id)
                    copy = NoteMarkdownCopy(text)
                    exporting = true
                } catch {
                    detail = store.ui("未取得完整正文，请留在本页重试。", "Unable to read the full note. Stay on this page and retry.")
                }
            }
        }
        if let item = store.activeNoteItem, item.editsBackingMarkdownFile {
            Button(store.ui("文件位置", "File location")) {
                detail = store.resolvedLibraryURL(for: item)?.path ?? store.ui("找不到文件，请在课程设置里重新连接。", "Reconnect the missing folder in course settings.")
            }
        }
    }
}

private struct NotebookCreationPanel: View {
    @EnvironmentObject private var store: WorkspaceStore
    var draft: NotebookCreationDraft
    @FocusState private var focused: Bool
    private var title: Binding<String> { Binding(get: { store.notebookCreationDraft?.title ?? "" }, set: { store.notebookCreationDraft?.title = $0 }) }
    private func finish(_ confirm: Bool) { withAnimation(WeiBeiMotion.visibility(false, size: .medium)) { if confirm { store.confirmNotebookNoteCreation() } else { store.cancelNotebookNoteCreation() } } }

    var body: some View {
        HStack(spacing: 9) {
            Text(draft.kind == .blank ? store.ui("新建笔记", "New Note") : store.ui("资料笔记", "Material Note"))
                .weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.accent.opacity(0.86)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            TextField("", text: title, prompt: Text(store.ui("笔记名", "Note title")).foregroundStyle(WeiBeiTheme.placeholderInk))
                .textFieldStyle(.plain).weiBeiText(15, weight: .medium).foregroundColor(WeiBeiTheme.ink).focused($focused).onSubmit { finish(true) }.frame(maxWidth: .infinity).frame(height: 24)
            paneIconButton("checkmark", label: store.ui("创建笔记", "Create Note"), size: 26, prominence: .primary, cornerRadius: 8) { finish(true) }
                .disabled(title.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
            paneIconButton("xmark", label: store.ui("取消", "Cancel"), help: store.ui("取消新建笔记", "Cancel note creation"), size: 26, cornerRadius: 8) { finish(false) }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 30)
        .background { RoundedRectangle(cornerRadius: 8).fill(WeiBeiTheme.paperInset.opacity(0.24)) }
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(WeiBeiTheme.hairline.opacity(0.34), lineWidth: 1) }
        .weiBeiOnExitCommand { finish(false) }.onAppear { focused = true }
    }
}

struct MarkdownPreviewView {
    static func resolvedContentHeight(current: CGFloat, proposed: CGFloat, preservesCurrentFloor: Bool) -> CGFloat { preservesCurrentFloor ? max(current, proposed) : proposed }
}

private final class AgentRailMemo {
    struct Turn { var id: UUID, startIndex: Int, question: String, answer: String }
    private struct Key: Equatable { let ids: [UUID], lastTextLength: Int, lastState: AgentReplyCompletionState?, language: WeiBeiInterfaceLanguage }
    struct Snapshot { let turns: [Turn], items: [ContentRailItem], startIDs: Set<UUID> }
    private var cached: (key: Key, snapshot: Snapshot)?

    func snapshot(for messages: [AgentMessage], language: WeiBeiInterfaceLanguage) -> Snapshot {
        let key = Key(ids: messages.map(\.id), lastTextLength: messages.last?.text.utf8.count ?? 0, lastState: messages.last?.completionState, language: language)
        if let cached, cached.key == key { return cached.snapshot }
        var turns: [Turn] = []
        for (i, m) in messages.enumerated() {
            if m.role == .user { turns.append(Turn(id: m.id, startIndex: i, question: m.text, answer: "")) }
            else if turns.isEmpty { turns.append(Turn(id: m.id, startIndex: i, question: language.text("对话回复", "Response"), answer: m.text)) }
            else { turns[turns.count - 1].answer += turns[turns.count - 1].answer.isEmpty ? m.text : "\n\n" + m.text }
        }
        func clean(_ value: String, _ fallback: String) -> String {
            let s = value.replacingOccurrences(of: #"[`*_>#\[\]()]"#, with: "", options: .regularExpression).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return s.isEmpty ? fallback : String(s.prefix(180))
        }
        let items = turns.enumerated().map { i, t in
            ContentRailItem(
                id: "chat-turn-\(t.id.uuidString)", position: turns.count > 1 ? CGFloat(i) / CGFloat(turns.count - 1) : 0,
                title: clean(t.question, language.text("第 \(i + 1) 轮对话", "Conversation \(i + 1)")),
                excerpt: clean(t.answer, language.text("等待回复", "Waiting for response")),
                metadata: language.text("第 \(i + 1) / \(turns.count) 轮", "Turn \(i + 1) / \(turns.count)")
            )
        }
        let snap = Snapshot(turns: turns, items: items, startIDs: Set(turns.map(\.id)))
        cached = (key, snap)
        return snap
    }
}

private final class AgentPaneWidthRelay {
    var pendingWidth: CGFloat?, structureTransitionActive = false, dividerDragActive = false
    var isActive: Bool { structureTransitionActive || dividerDragActive }
}

enum AgentChatLayoutMetrics {
    static let wideTypographyMinContentWidth: CGFloat = 620
    static let wideBodyFontSize: CGFloat = 16
    // Keep the composer and the reply on the same reading measure at every text size.
    static func readingWidth(_ scale: CGFloat) -> CGFloat { (46 * wideBodyFontSize * scale).rounded() }
    static let compactSideGutter: CGFloat = 12, wideSideGutter: CGFloat = 28
    static let composerHeight: CGFloat = 44, composerFontSize: CGFloat = 15, composerPadding: CGFloat = 6

    // Long pastes scroll within the draft. Keep at least half the available
    // reading area for the conversation, and grow in complete lines.
    static func draftLines(availableHeight: CGFloat, scale: CGFloat) -> ClosedRange<Int> {
#if targetEnvironment(macCatalyst)
        let line = UIFont.systemFont(ofSize: composerFontSize * scale).lineHeight
#else
        let font = NSFont.systemFont(ofSize: composerFontSize * scale)
        let line = font.ascender - font.descender + font.leading
#endif
        let budget = availableHeight / 2 - 2 * composerPadding
        return 1...max(1, Int(budget / ceil(line)))
    }
    static let floatingBodyFontSize: CGFloat = 13.5, floatingUserFontSize: CGFloat = 13.5
    static func contentWidth(availableWidth: CGFloat, wide: Bool, scale: CGFloat) -> CGFloat {
        min(max(availableWidth - (wide ? wideSideGutter : compactSideGutter) * 2, 1), readingWidth(scale))
    }
}

struct AgentPaneView: View {
    @Environment(\.weiBeiTextScale) private var textScale
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var showsPaneHeader = true, reorderRole: WorkspacePaneRole? = nil
    @FocusState private var draftFocused: Bool
    @State private var ui = (
        composerFocusTrigger: 0, trayHeight: CGFloat(0), hoverTitleHeight: CGFloat(0), transitionSeq: 0, visibleLimit: AgentHistoryRevealPolicy.pageSize,
        activeRailID: nil as String?, followsLatest: true, widthMotionActive: false,
        showsJumpToLatest: false, revealingHistory: false, historyHovered: false,
        measuredWidth: CGFloat(0), lastReadableWidth: CGFloat(360), heldWidth: nil as CGFloat?,
        turnReadingPositions: AgentTurnReadingPositionModel(), offscreenPlaceholderIDs: Set<UUID>()
    )
    @State private var widthRelay = AgentPaneWidthRelay()
    @State private var railMemo = AgentRailMemo()

    private let bottomAnchorID = "agentConversationBottom"
    private var hiddenHistoryCount: Int { max(store.messages.count - ui.visibleLimit, 0) }
    private var visibleMessages: ArraySlice<AgentMessage> { store.messages.suffix(max(ui.visibleLimit, 0)) }
    private var usesWideChatLayout: Bool { !paneState.showReader && !paneState.showNotes }
    private var agentPaneWidth: CGFloat { ui.measuredWidth > ContentRailMetrics.railOnlyThreshold ? ui.measuredWidth : (usesWideChatLayout ? 1100 : ui.lastReadableWidth) }

    private var currentRailSnapshot: AgentRailMemo.Snapshot { railMemo.snapshot(for: store.messages, language: store.interfaceLanguage) }
    private var shouldFocusDraft: Bool { paneState.focusedPane == .agent && !interaction.keepFloatingSelectionForAnswer }

    var body: some View {
        let wide = usesWideChatLayout
        let railSnapshot = !wide ? currentRailSnapshot : nil
        GeometryReader { paneGeo in
            let liveWidth = max(paneGeo.size.width, 1)
            let railOnly = ContentRailMetrics.isRailOnly(availableWidth: liveWidth, allowed: !wide)
            let contentWidth = AgentChatLayoutMetrics.contentWidth(availableWidth: liveWidth, wide: wide, scale: textScale)
            let markdownWidth = AgentChatLayoutMetrics.contentWidth(availableWidth: ui.heldWidth ?? agentPaneWidth, wide: wide, scale: textScale)
#if targetEnvironment(macCatalyst)
            let typographyWidth = ui.widthMotionActive ? markdownWidth : contentWidth
#else
            let typographyWidth = contentWidth
#endif
            let (comfy, composerHeight) = (wide || typographyWidth >= AgentChatLayoutMetrics.wideTypographyMinContentWidth, AgentChatLayoutMetrics.composerHeight)
            let headerHeight: CGFloat = showsPaneHeader ? (liveWidth < 420 ? 44 : 54) : 0
            let trayHeight = max(composerHeight + 16, ui.trayHeight)
            let availableHeight = paneGeo.size.height - headerHeight
            let initialOffset: CGFloat = paneState.centersInitialAgentComposer && store.messages.isEmpty ? -max(availableHeight - trayHeight, 0) * 0.45 : 0
            // The title still owns this area while hidden. Keep return and search buttons below its hit region.
            let estimatedTitleHeight = PaneTitleMetrics.slipHeight(textScale) + PaneTitleMetrics.height(textScale) + paneGeo.safeAreaInsets.top
            let titleRoom = showsPaneHeader || railOnly ? 0 : (ui.hoverTitleHeight > 0 ? ui.hoverTitleHeight : estimatedTitleHeight)
            let draftLines = AgentChatLayoutMetrics.draftLines(availableHeight: availableHeight - titleRoom - 16, scale: textScale)
            let hasContext = store.hasSelectionAttachments || !store.conversationQuotes(in: store.activeStudySessionID).isEmpty

            ScrollViewReader { proxy in
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        if showsPaneHeader {
                            WeiBeiPaneHeader(title: store.ui("对话", "Chat"), latinMark: store.interfaceLanguage == .chinese ? "CHAT" : nil,
                                             subtitle: store.agentConversationSubtitle, appearanceMode: store.appearanceMode,
                                             reorderRole: reorderRole, availableWidth: liveWidth < 300 ? 299 : (liveWidth < 420 ? 419 : 960)) { sessionMenu }
                        }
                        if store.memoryReturnLocation != nil || activeChatMatch != nil {
                            conversationNavigation.padding(.top, titleRoom)
                        }
#if targetEnvironment(macCatalyst)
                        CatalystConversationView(wideTypography: comfy, bodyWidth: railOnly ? markdownWidth : contentWidth,
                                                 hasHoverTitle: !showsPaneHeader && !railOnly, onFocusComposer: { ui.composerFocusTrigger &+= 1 }, onReadingMessage: updateAgentRailPosition)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea(.container, edges: .top)
#else
                        messageFeed(proxy: proxy, wide: wide, comfy: comfy, railOnly: railOnly, liveWidth: liveWidth,
                                    contentWidth: contentWidth, markdownWidth: markdownWidth, railTurnStartIDs: railSnapshot?.startIDs ?? [])
#endif
                        VStack(alignment: .leading, spacing: 8) {
                            if hasContext || !store.messages.isEmpty || !store.agentDraft.isEmpty {
                                AgentUnconfiguredHint(store: store)
                            }
                            ComposerView(
                                prompt: store.agentInputPrompt, focused: $draftFocused, fontSize: AgentChatLayoutMetrics.composerFontSize, lineLimit: draftLines,
                                height: composerHeight, sendButtonSize: 32, trailingPadding: 44, sendTrailing: 6,
                                horizontalPadding: 16, verticalPadding: AgentChatLayoutMetrics.composerPadding, focusTrigger: ui.composerFocusTrigger, sessionID: store.activeStudySessionID,
                                attachedHeader: hasContext ? AnyView(ComposerContextStrip(sessionID: store.activeStudySessionID, includesSelections: true, placement: .insideComposer)) : nil
                            ) { sessionID in
                                if !store.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { paneState.dockInitialAgentComposer() }
                                store.submitAgentDraft(sessionID: sessionID)
                            }
                        }
                        .weiBeiText(AgentChatLayoutMetrics.composerFontSize).frame(maxWidth: AgentChatLayoutMetrics.readingWidth(textScale), alignment: .bottom)
                        .padding(.top, 4).padding(.bottom, 12).frame(maxWidth: .infinity)
                        .accessibilityElement(children: .contain).accessibilityIdentifier(wide ? "agent-input-tray-wide" : "agent-input-tray-compact")
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.trayHeight = $0 }
                        .background(WeiBeiTheme.paper).zIndex(1).offset(y: initialOffset)
                        .animation(reduceMotion ? nil : WeiBeiMotionTokens.easeInOut.animation(WeiBeiMotionTokens.durationLg), value: paneState.centersInitialAgentComposer)
                        .animation(WeiBeiMotion.layout, value: wide)
                    }
                    .overlay(alignment: .bottom) {
                        if ui.showsJumpToLatest {
                            Button {
                                ui.followsLatest = true
                                withAnimation(WeiBeiMotion.layout) { proxy.scrollTo(bottomAnchorID, anchor: .bottom) }
                            } label: {
                                Image(systemName: "arrow.down").weiBeiText(13, weight: .semibold).foregroundStyle(WeiBeiTheme.ink.opacity(0.85))
                                    .frame(width: 34, height: 34).background(Circle().fill(WeiBeiTheme.paperRaised))
                                    .overlay(Circle().stroke(WeiBeiTheme.hairline.opacity(0.6), lineWidth: 1)).shadow(color: WeiBeiTheme.ink.opacity(0.14), radius: 9, y: 2)
                            }
                            .buttonStyle(.plain).accessibilityLabel(store.ui("回到最新消息", "Jump to latest")).padding(.bottom, trayHeight + 18)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .frame(minWidth: railOnly ? ContentRailMetrics.readableWidth : nil, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .opacity(railOnly ? 0 : 1).allowsHitTesting(!railOnly)

                    if let railSnapshot {
                        paneContentRail(label: store.ui("对话轨道", "Conversation rail"), items: railSnapshot.items, activeID: ui.activeRailID, store: store,
                                        railOnly: railOnly, width: liveWidth, topInset: headerHeight, bottomInset: wide ? 120 : 100) {
                            activateAgentRailItem($0, railOnly: railOnly, proxy: proxy)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if !targetEnvironment(macCatalyst)
                .clipped()
#endif
                .overlay(alignment: .top) {
                    if showsPaneHeader {
                        LinearGradient(colors: [WeiBeiTheme.glassHighlight.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom).frame(height: 10).allowsHitTesting(false)
                    } else if !railOnly {
                        ImmersiveHoverTitleView(mark: "CHAT", title: store.agentConversationSubtitle, appearanceMode: store.appearanceMode, reorderRole: reorderRole) { sessionMenu }
#if targetEnvironment(macCatalyst)
                            .modifier(CatalystPaneToolbarPlacement())
#endif
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.hoverTitleHeight = $0 }
                    }
                }
                .onChange(of: store.messages.map(\.id)) { oldIDs, newIDs in
                    if oldIDs.isEmpty, !newIDs.isEmpty { paneState.dockInitialAgentComposer() }
                    if let appended = AgentHistoryRevealPolicy.appendedMessageCount(previousMessageIDs: oldIDs, currentMessageIDs: newIDs) { ui.visibleLimit += appended }
                    else { (ui.visibleLimit, ui.revealingHistory) = (AgentHistoryRevealPolicy.pageSize, false) }
                    if !wide, let lastID = store.messages.last?.id { updateAgentRailPosition(for: lastID) }
#if !targetEnvironment(macCatalyst)
                    scrollAgentToBottom(proxy)
#endif
                }
                .onChange(of: store.activeStudySessionID) { _, _ in
                    (ui.visibleLimit, ui.revealingHistory, ui.activeRailID) = (AgentHistoryRevealPolicy.pageSize, false, nil)
                    ui.turnReadingPositions.passedByMessageID.removeAll()
                }
#if !targetEnvironment(macCatalyst)
                .onChange(of: store.conversationRevealMessageID ?? store.chatSearch?.messageID, initial: true) { _, id in
                    guard let id, let index = store.messages.firstIndex(where: { $0.id == id }) else { return }
                    ui.visibleLimit = max(ui.visibleLimit, store.messages.count - index)
                    DispatchQueue.main.async {
                        proxy.scrollTo(id, anchor: .top)
                        if store.conversationRevealMessageID == id { store.conversationRevealMessageID = nil }
                    }
                }
#endif
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                guard w > 1 else { return }
                if widthRelay.isActive { widthRelay.pendingWidth = w } else { commitMeasuredWidth(w) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiDocumentDividerDragBegan)) { _ in setWidthMotion(dividerDrag: true) }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiDocumentDividerDragEnded)) { _ in setWidthMotion(dividerDrag: false) }
        .onChange(of: Set(store.visibleDocumentPaneOrder)) { _, _ in beginPaneStructureTransition() }
        .frame(minHeight: 260).foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paper)
        .onChange(of: paneState.focusRequest) { _, _ in draftFocused = shouldFocusDraft }
        .onChange(of: interaction.keepFloatingSelectionForAnswer) { _, keep in if keep { draftFocused = false } }
        .onAppear {
            draftFocused = shouldFocusDraft
            if usesWideChatLayout, ui.measuredWidth < 700 { ui.measuredWidth = max(ui.measuredWidth, 1100) }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("stable-document-slot-agent").accessibilityLabel(Text(store.ui("对话窗格", "Chat pane")))
    }

    private var activeChatMatch: ChatSearch? {
        guard let match = store.chatSearch, match.sessionID == store.activeStudySessionID, match.messageID != nil else { return nil }
        return match
    }

    private var conversationNavigation: some View {
        VStack(spacing: 0) {
            if let location = store.memoryReturnLocation {
                HStack {
                    Button { store.showCourseMemory(location) } label: {
                        Label(store.ui("返回学习记忆", "Back to study memory"), systemImage: "chevron.backward")
                    }
                    .buttonStyle(WeiBeiTextActionButtonStyle()).accessibilityIdentifier("chat-memory-return")
                    Spacer()
                    Button { store.memoryReturnLocation = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(WeiBeiIconButtonStyle(active: false, size: 24))
                        .accessibilityLabel(store.ui("关闭返回提示", "Dismiss return link"))
                }.padding(.horizontal, 12)
            }
            if let match = activeChatMatch { chatMatchBar(match) }
        }
    }

    private func chatMatchBar(_ match: ChatSearch) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
            Text(match.query).lineLimit(1).truncationMode(.middle).help(match.query)
            Spacer(minLength: 0)
            Text("\(match.index + 1) / \(match.messageIDs.count)").monospacedDigit()
            Button { store.chatSearch?.move(by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(match.index == 0).accessibilityLabel(store.ui("上一条匹配消息", "Previous matching message"))
            Button { store.chatSearch?.move(by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(match.index + 1 == match.messageIDs.count).accessibilityLabel(store.ui("下一条匹配消息", "Next matching message"))
            Button { store.chatSearch = nil } label: { Image(systemName: "xmark") }
                .accessibilityLabel(store.ui("结束查找", "Close search"))
        }
        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 7).background(WeiBeiTheme.accentSoft.opacity(0.25))
    }

#if !targetEnvironment(macCatalyst)
    private func messageFeed(
        proxy: ScrollViewProxy, wide: Bool, comfy: Bool, railOnly: Bool,
        liveWidth: CGFloat, contentWidth: CGFloat, markdownWidth: CGFloat, railTurnStartIDs: Set<UUID>
    ) -> some View {
        ScrollView(showsIndicators: true) {
            VStack(alignment: .leading, spacing: comfy ? 22 : 12) {
                if hiddenHistoryCount > 0 {
                    let count = min(AgentHistoryRevealPolicy.pageSize, hiddenHistoryCount)
                    Button { revealEarlierHistory(proxy: proxy) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.up").weiBeiText(9.5, weight: .semibold)
                            Text(store.ui("查看更早的 \(count) 条消息", "Show \(count) earlier messages")).weiBeiText(12, weight: .medium)
                        }
                        .foregroundStyle(ui.historyHovered ? WeiBeiTheme.link : WeiBeiTheme.secondaryInk).padding(.vertical, 6).padding(.horizontal, 12)
                        .weibeiEtchedCapsuleBackground(fill: WeiBeiTheme.paperInset.opacity(ui.historyHovered ? 0.42 : 0.24),
                                                       stroke: WeiBeiTheme.hairline.opacity(ui.historyHovered ? 0.72 : 0.44), contactShadow: ui.historyHovered)
                    }
                    .buttonStyle(.plain).scaleEffect(ui.historyHovered ? 1.015 : 1)
                    .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: ui.historyHovered)
                    .onHover { ui.historyHovered = $0 }.frame(maxWidth: .infinity, alignment: .center).transition(WeiBeiTransition.message)
                }
                ForEach(visibleMessages) { message in
                    AgentMessageViewportGatedRow(
                        isPlaceholder: ui.offscreenPlaceholderIDs.contains(message.id),
                        placeholderHeight: AgentMessageViewportWindow.cachedHeight(message: message, layoutWidth: markdownWidth, wideTypography: comfy, textScale: textScale)
                    ) {
                        AgentStreamingRowBridge(message: message, liveStreaming: store.agentStreaming) { isStreaming, liveText, liveActivity in
                            AgentBubble(message: message, liveStreamingText: liveText, liveActivityText: message.completionState == .generating ? liveActivity : nil,
                                        isStreaming: isStreaming, isChatWideTypography: wide || contentWidth >= AgentChatLayoutMetrics.wideTypographyMinContentWidth)
                        }
                        .frame(maxWidth: AgentChatLayoutMetrics.readingWidth(textScale), alignment: message.role == .user ? .trailing : .leading)
                        .frame(maxWidth: .infinity, alignment: .center).id(message.id).transition(WeiBeiTransition.message)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            AgentFinalizedMarkdownHeightCache.store($0, for: AgentFinalizedMarkdownHeightCache.cacheKey(
                                messageID: message.id, text: message.text, widthBucket: AgentFinalizedMarkdownHeightCache.widthBucket(markdownWidth), wideTypography: comfy, textScale: textScale))
                        }
                    }
                    .background {
                        if railTurnStartIDs.contains(message.id) {
                            AgentTurnReadingPositionProbe(messageID: message.id) { msgID, passed in
                                guard ui.turnReadingPositions.passedByMessageID[msgID] != passed else { return }
                                ui.turnReadingPositions.passedByMessageID[msgID] = passed
                                let turns = currentRailSnapshot.turns
                                guard let active = turns.last(where: { ui.turnReadingPositions.passedByMessageID[$0.id] == true }) ?? turns.first else { return }
                                let id = "chat-turn-\(active.id.uuidString)"
                                if ui.activeRailID != id { ui.activeRailID = id }
                            }
                        }
                    }
                }
                if store.isAgentRunningInActiveChat && !store.hasPersistedGeneratingAgentReply {
                    AgentLiveResponse(streaming: store.agentStreaming, isChatWideTypography: comfy)
                        .frame(maxWidth: AgentChatLayoutMetrics.readingWidth(textScale), alignment: .leading).frame(maxWidth: .infinity, alignment: .center).transition(WeiBeiTransition.message)
                }
                Color.clear.frame(height: wide ? 16 : 12).id(bottomAnchorID).background { AgentScrollDistanceProbe { handleScrollMetrics($0, proxy: proxy) } }
            }
            .padding(.horizontal, wide ? 8 : 10).padding(.vertical, wide ? 14 : 10).padding(.top, store.messages.isEmpty ? 22 : 0)
            .frame(width: railOnly ? ContentRailMetrics.readableWidth : liveWidth, alignment: .topLeading)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped().zIndex(0)
    }

    private func handleScrollMetrics(_ m: AgentScrollMetrics, proxy: ScrollViewProxy) {
        let width = AgentChatLayoutMetrics.contentWidth(availableWidth: ui.heldWidth ?? agentPaneWidth, wide: usesWideChatLayout, scale: textScale)
        let next = AgentMessageViewportWindow.placeholderIDs(
            enabled: AgentChatOffscreenUnloadFlag.isEnabled, messages: Array(visibleMessages), layoutWidth: width,
            wideTypography: usesWideChatLayout || width >= AgentChatLayoutMetrics.wideTypographyMinContentWidth,
            textScale: textScale, viewportMinY: m.distanceFromTop, viewportHeight: m.visibleHeight, spacing: usesWideChatLayout ? 22 : 12
        )
        if next != ui.offscreenPlaceholderIDs { ui.offscreenPlaceholderIDs = next }
        let shouldShow = m.distanceFromBottom > 160
        if shouldShow != ui.showsJumpToLatest { withAnimation(WeiBeiMotion.visibility(shouldShow)) { ui.showsJumpToLatest = shouldShow } }
        if m.distanceFromBottom < 40 { ui.followsLatest = true } else if m.distanceFromBottom > 160 { ui.followsLatest = false }
        if ui.revealingHistory {
            if AgentHistoryRevealPolicy.shouldReleaseRevealLock(isUserScrolling: m.isUserScrolling) { ui.revealingHistory = false }
            return
        }
        guard AgentHistoryRevealPolicy.shouldRevealEarlierPage(
            distanceFromTop: m.distanceFromTop, isUserScrolling: m.isUserScrolling, isScrollingTowardTop: m.isScrollingTowardTop,
            hiddenMessageCount: hiddenHistoryCount, revealInFlight: ui.revealingHistory
        ) else { return }
        revealEarlierHistory(proxy: proxy)
    }

    private func revealEarlierHistory(proxy: ScrollViewProxy) {
        guard hiddenHistoryCount > 0, !ui.revealingHistory else { return }
        let anchorID = visibleMessages.first?.id
        (ui.revealingHistory, ui.followsLatest) = (true, false)
        ui.visibleLimit = AgentHistoryRevealPolicy.expandedVisibleLimit(currentLimit: ui.visibleLimit, totalMessageCount: store.messages.count)
        if let anchorID { DispatchQueue.main.async { proxy.scrollTo(anchorID, anchor: .top) } } else { ui.revealingHistory = false }
    }

    private func scrollAgentToBottom(_ proxy: ScrollViewProxy) {
        guard ui.followsLatest else { return }
        let chatID = store.activeStudySessionID
        let scroll = { (animated: Bool) in
            guard ui.followsLatest, store.activeStudySessionID == chatID else { return }
            if animated { withAnimation(WeiBeiMotion.layout) { proxy.scrollTo(bottomAnchorID, anchor: .bottom) } }
            else { proxy.scrollTo(bottomAnchorID, anchor: .bottom) }
        }
        DispatchQueue.main.async { scroll(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { scroll(false) }
    }
#endif

    private func setWidthMotion(dividerDrag: Bool) {
        guard widthRelay.dividerDragActive != dividerDrag else { return }
        widthRelay.dividerDragActive = dividerDrag
        if dividerDrag { if !ui.widthMotionActive { (ui.heldWidth, ui.widthMotionActive) = (agentPaneWidth, true) } } else { settleWidthIfIdle() }
    }

    private func beginPaneStructureTransition() {
        ui.transitionSeq &+= 1
        (widthRelay.structureTransitionActive, widthRelay.pendingWidth) = (true, nil)
        if !ui.widthMotionActive { (ui.heldWidth, ui.widthMotionActive) = (agentPaneWidth, true) }
        let seq = ui.transitionSeq
        let settle = {
            widthRelay.structureTransitionActive = false
            settleWidthIfIdle()
        }
        if reduceMotion { return settle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + WeiBeiMotion.layoutDuration) { DispatchQueue.main.async { if seq == ui.transitionSeq { settle() } } }
    }

    private func settleWidthIfIdle() {
        guard !widthRelay.isActive else { return }
        let finalWidth = widthRelay.pendingWidth
        (widthRelay.pendingWidth, ui.heldWidth, ui.widthMotionActive) = (nil, nil, false)
        if !store.isPaneVisible(.agent) { ui.measuredWidth = ui.lastReadableWidth } else if let finalWidth { commitMeasuredWidth(finalWidth) }
    }

    private func commitMeasuredWidth(_ width: CGFloat) {
        guard !(usesWideChatLayout && width < 520 && ui.measuredWidth >= 700), abs(ui.measuredWidth - width) > 2 else { return }
        ui.measuredWidth = width
        if !usesWideChatLayout, store.isPaneVisible(.agent), width >= ContentRailMetrics.readableWidth { ui.lastReadableWidth = width }
    }

    private func activateAgentRailItem(_ item: ContentRailItem, railOnly: Bool, proxy: ScrollViewProxy) {
        guard let turn = currentRailSnapshot.turns.first(where: { "chat-turn-\($0.id.uuidString)" == item.id }) else { return }
        (ui.activeRailID, ui.followsLatest) = (item.id, false)
        if let index = store.messages.firstIndex(where: { $0.id == turn.id }) { ui.visibleLimit = max(ui.visibleLimit, store.messages.count - index) }
        let nav = {
#if targetEnvironment(macCatalyst)
            NotificationCenter.default.post(name: .weiBeiScrollAgentToMessage, object: turn.id)
#else
            withAnimation(WeiBeiMotion.layout) { proxy.scrollTo(turn.id, anchor: .center) }
#endif
        }
        if railOnly { store.requestPaneExpansion(.agent, onCompleted: nav) } else { nav() }
    }

    private func updateAgentRailPosition(for messageID: UUID?) {
        guard let messageID, let idx = store.messages.firstIndex(where: { $0.id == messageID }) else { return }
        ui.followsLatest = messageID == store.messages.last?.id
        if let turn = currentRailSnapshot.turns.last(where: { $0.startIndex <= idx }) { ui.activeRailID = "chat-turn-\(turn.id.uuidString)" }
    }

    private var sessionMenu: some View {
        Button { store.presentAllConversationsSearch() } label: { Image(systemName: "list.bullet.rectangle") }
            .buttonStyle(WeiBeiIconButtonStyle(size: 24)).accessibilityLabel(store.ui("对话", "Chats")).accessibilityIdentifier("chat-switcher")
            .help(store.ui("新建或切换对话", "Create or switch chats"))
    }

}

enum ComposerReferencePlacement {
    case aboveComposer, insideComposer
    func chipFill(active: Bool) -> Color { self == .aboveComposer ? WeiBeiTheme.paperRaised : WeiBeiTheme.paperInset.opacity(active ? 0.56 : 0.36) }
    func chipStroke(active: Bool) -> Color { self == .aboveComposer ? WeiBeiTheme.hairline.opacity(active ? 0.80 : 0.55) : (active ? WeiBeiTheme.hairline.opacity(0.45) : .clear) }
}

enum ComposerContextItem: Identifiable {
    case selection(SelectionContext), quote(ConversationQuoteAttachment)

    private var meta: (id: String, text: String, icon: String, chipID: String, removeID: String) {
        switch self {
        case .selection(let s): ("selection-\(s.id)", s.text, s.source == .note ? "note.text" : "doc.text", "agent-selection-fragment-\(s.id)", "agent-selection-fragment-remove-\(s.id)")
        case .quote(let q): ("quote-\(q.id)", q.text, "quote.opening", "conversation-quote-\(q.id)", "conversation-quote-remove-\(q.id)")
        }
    }
    var id: String { meta.id }
    var rawText: String { meta.text }
    var iconName: String { meta.icon }
    fileprivate var chipIDs: (chip: String, remove: String) { (meta.chipID, meta.removeID) }
    var collapsedText: String { rawText.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var chipPreviewText: String {
        let text = collapsedText
        var (width, end) = (0.0, text.startIndex)
        for idx in text.indices {
            let w = text[idx].isASCII ? 0.55 : 1.0
            if width + w > 8.5 { return String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + "…" }
            (width, end) = (width + w, text.index(after: idx))
        }
        return text
    }

    @MainActor
    static func remove(_ items: [Self], from store: WorkspaceStore, in sessionID: UUID?) {
        var quoteIDs = Set<UUID>()
        for item in items {
            switch item {
            case .selection(let s): store.removeSelectionAttachment(id: s.id)
            case .quote(let q): quoteIDs.insert(q.id)
            }
        }
        if let sessionID { store.removeConversationQuotes(quoteIDs, in: sessionID) }
    }

    @MainActor
    func sourceTitle(in store: WorkspaceStore) -> String {
        switch self {
        case .selection(let s):
            let t = s.ownerTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? store.ui("已选片段", "Selected excerpt") : t
        case .quote: return store.ui("对话引用", "Conversation quote")
        }
    }
}

struct ComposerContextStrip: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @Environment(\.weiBeiTextScale) private var textScale
    let sessionID: UUID?
    let includesSelections: Bool
    let placement: ComposerReferencePlacement

    static func visibleChipCount(for previews: [String], availableWidth: CGFloat, textScale: CGFloat) -> Int {
        guard !previews.isEmpty else { return 0 }
        guard availableWidth > 1 else { return previews.count }
        let measure: (String, CGFloat, WeiBeiPlatformFont.Weight) -> CGFloat = { text, size, weight in
            ceil((text as NSString).size(withAttributes: [.font: WeiBeiPlatformFont.systemFont(ofSize: size * textScale, weight: weight)]).width)
        }
        let (spacing, chromeWidth): (CGFloat, CGFloat) = (6, 26 + 28 * textScale)
        let widths = previews.map { measure($0, 11.5, .regular) + chromeWidth }
        if widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)) <= availableWidth || previews.count == 1 || (previews.count == 2 && availableWidth >= 200 * textScale) {
            return previews.count
        }
        if previews.count >= 3 {
            for count in stride(from: previews.count - 1, through: 2, by: -1) {
                if widths.prefix(count).reduce(0, +) + spacing * CGFloat(count) + measure("+\(previews.count - count)", 11, .medium) + 18 * textScale <= availableWidth { return count }
            }
            if availableWidth >= 240 * textScale { return 2 }
        }
        return 1
    }

    static func visibleIndices(selectionCount: Int, quoteCount: Int, visibleCount: Int) -> [Int] {
        let total = selectionCount + quoteCount
        guard total > 0, visibleCount > 0 else { return [] }
        guard visibleCount < total else { return Array(0..<total) }
        var chosen = Set<Int>()
        if visibleCount >= 2, selectionCount > 0, quoteCount > 0 { chosen.formUnion([selectionCount - 1, total - 1]) }
        for index in stride(from: total - 1, through: 0, by: -1) where chosen.count < visibleCount { chosen.insert(index) }
        return chosen.sorted()
    }

    var body: some View {
        let selections = includesSelections ? interaction.selectionAttachments.map(ComposerContextItem.selection) : []
        let quotes = sessionID.map { store.conversationQuotes(in: $0).map(ComposerContextItem.quote) } ?? []
        let items = selections + quotes
        if !items.isEmpty {
            let (previews, inside) = (items.map(\.chipPreviewText), placement == .insideComposer)
            GeometryReader { proxy in
                let count = Self.visibleChipCount(for: previews, availableWidth: max(0, proxy.size.width - (inside ? 16 : 4)), textScale: textScale)
                let visible = Self.visibleIndices(selectionCount: selections.count, quoteCount: quotes.count, visibleCount: count).map { items[$0] }
                let hidden = max(0, items.count - visible.count)
                HStack(spacing: 6) {
                    ForEach(visible) { ComposerContextChipView(kind: .single($0), sessionID: sessionID, placement: placement) }
                    if hidden > 0 { ComposerContextChipView(kind: .overflow(hidden, items), sessionID: sessionID, placement: placement) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, inside ? 8 : 2).padding(.top, inside ? 8 : 0).padding(.bottom, inside ? 2 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: (inside ? 34 : 24) * textScale)
        }
    }
}

private struct ComposerContextChipView: View {
    enum Kind { case single(ComposerContextItem), overflow(Int, [ComposerContextItem]) }
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let kind: Kind
    let sessionID: UUID?
    let placement: ComposerReferencePlacement
    @State private var hovering = false
    @State private var presenting = false

    var body: some View {
        let (shape, active) = (RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous), hovering || presenting)
        Group {
            switch kind {
            case .single(let item):
                HStack(spacing: 4) {
                    Button { presenting.toggle() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item.iconName).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.tertiaryInk).accessibilityHidden(true)
                            Text(item.chipPreviewText).weiBeiText(11.5).foregroundStyle(WeiBeiTheme.ink).lineLimit(1).truncationMode(.tail)
                        }.frame(height: 24 * textScale).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier(item.chipIDs.chip).accessibilityLabel(Text(item.collapsedText))
                    .help("\(item.sourceTitle(in: store))\n\(item.collapsedText)")
                    removeButton(item, size: 8.5 * textScale, frame: 16, color: hovering ? WeiBeiTheme.secondaryInk : WeiBeiTheme.tertiaryInk.opacity(0.72), id: item.chipIDs.remove)
                }.padding(.leading, 8).padding(.trailing, 5)
            case .overflow(let hidden, let items):
                let label = store.ui("查看全部 \(items.count) 条引用", "View all \(items.count) references")
                Button { presenting.toggle() } label: {
                    Text("+\(hidden)").weiBeiText(11, weight: .medium).monospacedDigit().foregroundStyle(WeiBeiTheme.secondaryInk).padding(.horizontal, 8)
                }
                .buttonStyle(.plain).accessibilityIdentifier("composer-context-overflow").accessibilityLabel(label).help(label)
            }
        }
        .frame(height: 24 * textScale).background(placement.chipFill(active: active), in: shape)
        .overlay(shape.stroke(placement.chipStroke(active: active), lineWidth: 0.5)).onHover { hovering = $0 }
        .popover(isPresented: $presenting, arrowEdge: .bottom) { popoverBody.frame(width: 320, alignment: .leading).background(WeiBeiTheme.paperRaised).environmentObject(store) }
    }

    @ViewBuilder private var popoverBody: some View {
        switch kind {
        case .single(let item): popoverRow(item, inList: false).padding(12)
        case .overflow(_, let items):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(store.ui("已附 \(items.count) 条引用", "\(items.count) references")).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                    Spacer(minLength: 8)
                    Button(store.ui("清空", "Clear")) {
                        ComposerContextItem.remove(items, from: store, in: sessionID)
                        presenting = false
                    }.buttonStyle(WeiBeiTextActionButtonStyle())
                }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
                Rectangle().fill(WeiBeiTheme.hairline.opacity(0.45)).frame(height: 0.5)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { Rectangle().fill(WeiBeiTheme.hairline.opacity(0.35)).frame(height: 0.5).padding(.horizontal, 12) }
                            popoverRow(item, inList: true).padding(.horizontal, 12).padding(.vertical, 9)
                        }
                    }
                }.frame(maxHeight: 280)
            }
        }
    }

    private func popoverRow(_ item: ComposerContextItem, inList: Bool) -> some View {
        let body = Text(item.rawText).weiBeiText(12).foregroundStyle(WeiBeiTheme.ink).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
        return VStack(alignment: .leading, spacing: inList ? 5 : 10) {
            HStack(spacing: inList ? 6 : 8) {
                if inList { Image(systemName: item.iconName).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.tertiaryInk) }
                Text(item.sourceTitle(in: store)).weiBeiText(inList ? 11 : 12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1)
                Spacer(minLength: inList ? 4 : 8)
                sourceButton(for: item)
                if inList { removeButton(item, size: 9, frame: 18, color: WeiBeiTheme.tertiaryInk, id: nil) }
            }
            if inList { body.lineLimit(4) }
            else {
                let full = body.fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    full
                    ScrollView { full }
                }.frame(maxHeight: 220, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func sourceButton(for item: ComposerContextItem) -> some View {
        let spec: (title: String, id: String, run: () -> Void)? = switch item {
        case .quote(let q):
            if let sessionID, let msgID = q.messageID, store.conversationMessages(in: sessionID).contains(where: { $0.id == msgID }) {
                (store.ui("返回原消息", "Go to original message"), "conversation-quote-source-\(q.id.uuidString)",
                 { NotificationCenter.default.post(name: .weiBeiScrollAgentToMessage, object: msgID, userInfo: ["sessionID": sessionID]) })
            } else { nil }
        case .selection(let s):
            if s.itemID != nil || !s.ownerTitle.isEmpty {
                (store.ui("打开原文", "Open source"), "agent-selection-fragment-source-\(s.id.uuidString)",
                 { store.openSourceReference(s.ownerTitle, itemID: s.itemID) })
            } else { nil }
        }
        if let spec {
            Button(spec.title) {
                presenting = false
                spec.run()
            }.buttonStyle(WeiBeiTextActionButtonStyle()).accessibilityIdentifier(spec.id)
        }
    }

    private func removeButton(_ item: ComposerContextItem, size: CGFloat, frame: CGFloat, color: Color, id: String?) -> some View {
        let button = Button {
            if id != nil { presenting = false }
            ComposerContextItem.remove([item], from: store, in: sessionID)
        } label: {
            Image(systemName: "xmark").font(.system(size: size, weight: .semibold)).foregroundStyle(color).frame(width: frame, height: frame).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(store.ui("移除引用", "Remove reference"))
        return Group { if let id { button.accessibilityIdentifier(id) } else { button } }
    }
}

struct FloatingSelectionAgentView: View {
    private struct PanelState {
        var dragAnchorOrigin: CGPoint?
        var panelWidth = CGFloat(SelectionFloatingAgentPlacement.expandedHalfWidth * 2)
        var measuredPanelSize = CGSize(width: SelectionFloatingAgentPlacement.expandedHalfWidth * 2, height: SelectionFloatingAgentPlacement.initialPlacedPanelHeight)
        var measuredHeaderHeight: CGFloat = 0, measuredComposerHeight: CGFloat = 0, measuredFeedContentHeight: CGFloat = 0
#if targetEnvironment(macCatalyst)
        var measuredProgressHeight: CGFloat = 0
#endif
        var userFloor, userFixed: Double?
        var resizePreviewHeight: CGFloat?
        var resizeSession: (origin: CGPoint, size: CGSize, feedHeight: CGFloat)?
        var linkDraft = ""
        var showsLinkEditor = false, savingRemark = false, remarkSaveFailed = false
        var composerFocusTrigger = 0
    }

    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @Binding var expanded: Bool
    @Binding var placedOrigin: CGPoint?
    var canvasSize: CGSize
    var topInset: CGFloat
    @State private var ui = PanelState()
    @State private var feedMeasure = FloatingFeedHeightMeasurement()
    @FocusState private var draftFocused: Bool
    @State private var showsWritingFonts = false
    @FocusState private var linkFocused: Bool

    private var showsExpandedBody: Bool { expanded || interaction.keepFloatingSelectionForAnswer }
    private var visibleMessages: [AgentMessage] { store.conversationMessages(in: store.activeSelectionAskThreadID) }
    private var floatingStreaming: AgentStreamingState { store.streaming(in: store.activeSelectionAskThreadID) }
    private var showsFloatingFeed: Bool { !visibleMessages.isEmpty || store.isFloatingChatRunning }
    private var canvasContentHeight: CGFloat { max(1, canvasSize.height - topInset) }
    private var panelChromeHeight: CGFloat {
        ui.measuredHeaderHeight > 0 && ui.measuredComposerHeight > 0
            ? ui.measuredHeaderHeight + ui.measuredComposerHeight : CGFloat(SelectionFloatingAgentPlacement.initialPlacedPanelHeight)
    }
    private var maximumParkedY: CGFloat {
        CGFloat(SelectionFloatingAgentPlacement.maximumParkedY(contentHeight: Double(canvasContentHeight), chromeHeight: Double(panelChromeHeight)))
    }
    private var isPreparingReply: Bool {
        interaction.activeSelectionAskThreadID.flatMap { store.agentRuns[$0] }.map { store.isFloatingChatRunning && $0.activeAgentReplyMessageID == nil } ?? false
    }

    @ViewBuilder
    private var floatingSurface: some View {
        if interaction.floatingComposerMode == .remark,
           let record = store.selectionRemarkRecords.first(where: { $0.id == interaction.selectionContext?.id }) {
            ExcerptRemarkPopover(record: record, close: closeFloatingAgent).id(record.id).weibeiFloatingPanel(cornerRadius: WeiBeiMetric.controlRadius)
        } else if showsExpandedBody {
            expandedBody.weibeiFloatingPanel(cornerRadius: WeiBeiMetric.controlRadius)
        } else if store.selectionContext?.isReplaceableNoteSelection == true {
            noteFormattingToolbar.weibeiFloatingPanel(cornerRadius: WeiBeiMetric.controlRadius)
        } else {
            selectionPromptCapsule
        }
    }

    private var selectionPromptCapsule: some View {
        HStack(spacing: 0) {
            Button(store.ui("问", "Ask")) { openFloatingComposer(mode: .ask) }
                .accessibilityLabel(Text(store.ui("就这段提问", "Ask about this passage"))).help(store.ui("就这段提问", "Ask about this passage"))
            if store.canOpenSelectedSourceReference { Button(store.ui("来源", "Source")) { store.openSelectedSourceReference() } }
            if store.selectionContext != nil {
                Button(store.ui("记", "Remark")) { openFloatingComposer(mode: .remark) }
                    .accessibilityLabel(Text(store.ui("记下这段", "Remark on this passage")))
                    .help(store.ui("记下这段（留空只存原文）", "Remark on this passage (empty saves the passage)"))
            }
            if let selection = store.selectionContext, selection.source == .document { ReaderSelectionTranslationButton(selection: selection) }
        }
        .buttonStyle(SelectionPromptSegmentStyle()).fixedSize()
        .background(WeiBeiTheme.paperRaised, in: Capsule()).clipShape(Capsule())
        .overlay { Capsule().strokeBorder(WeiBeiTheme.hairline.opacity(0.85), lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: WeiBeiTheme.ink.opacity(0.10), radius: 5, y: 2)
    }

    var body: some View {
        floatingSurface
#if targetEnvironment(macCatalyst)
        .background { ConversationSelectionPanelProbe(position: placedOrigin).allowsHitTesting(false).accessibilityHidden(true) }
#endif
        .onChange(of: interaction.selectionContext) { prev, next in
            let same = prev?.text == next?.text && prev?.source == next?.source
                && prev?.ownerTitle == next?.ownerTitle && prev?.isEditable == next?.isEditable
                && prev?.itemID == next?.itemID && prev?.documentAnchor == next?.documentAnchor
            guard !same else { return }
            let isReopen = next.map { c in interaction.activeSelectionAskThreadID == c.id || store.selectionRemarkRecords.contains { $0.id == c.id } } ?? false
            if isReopen, interaction.keepFloatingSelectionForAnswer {
                withAnimation(WeiBeiMotion.visibility(true, size: .medium)) { expanded = true }
            } else {
                withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
                    (expanded, interaction.keepFloatingSelectionForAnswer, store.activeSelectionAskThreadID) = (false, false, nil)
                }
            }
        }
        .onChange(of: interaction.keepFloatingSelectionForAnswer) { _, keep in if keep { expandWithoutAnimation() } }
        .onChange(of: interaction.activeSelectionAskThreadID) { _, id in if id != nil, interaction.keepFloatingSelectionForAnswer { expandWithoutAnimation() } }
        .onChange(of: paneState.focusRequest) { _, _ in draftFocused = paneState.focusedPane == .agent }
        .onAppear {
            expanded = interaction.keepFloatingSelectionForAnswer
            if showsExpandedBody { placeIfNeeded() }
            draftFocused = expanded && paneState.focusedPane == .agent
        }
        .weiBeiOnExitCommand {
            if interaction.floatingComposerMode == .remark, store.selectionRemarkRecords.contains(where: { $0.id == interaction.selectionContext?.id }) {
                closeFloatingAgent()
            } else if showsExpandedBody && !store.isFloatingChatRunning {
                withAnimation(WeiBeiMotion.visibility(false, size: .medium)) { (expanded, store.keepFloatingSelectionForAnswer) = (false, false) }
            } else { closeFloatingAgent() }
        }
        .onChange(of: interaction.floatingComposerMode) { _, mode in
            guard mode == .ask, showsExpandedBody else { return }
            if interaction.activeSelectionAskThreadID == nil, interaction.selectionContext != nil, store.selectionChatError == nil { store.askSelection() }
            draftFocused = true
        }
    }

    private func expandWithoutAnimation() {
        placeIfNeeded()
        withoutAnimation { expanded = true }
    }

    private var noteFormattingToolbar: some View {
        let fmt = interaction.noteSelectionFormatting
        let currentFont = WeiBeiWritingFont.allCases.first { isFormattingActive("font:\($0.rawValue)") }
        let sep = Rectangle().fill(WeiBeiTheme.hairline.opacity(0.78)).frame(width: 1, height: 14).padding(.horizontal, 8)
        let buttons: [(String, String, String, Bool, Bool?)] = [
            ("bold", "bold", store.ui("加粗", "Bold"), true, nil),
            ("italic", "italic", store.ui("斜体", "Italic"), true, nil),
            ("strike", "strikethrough", store.ui("删除线", "Strikethrough"), true, nil),
            ("highlight", "highlighter", store.ui("高亮", "Highlight"), true, nil),
            ("link", "link", store.ui("链接", "Link"), true, nil),
            ("inlineCode", "chevron.left.forwardslash.chevron.right", store.ui("行内代码", "Inline code"), true, nil),
            ("inlineMath", "function", isFormattingActive("inlineMath") ? store.ui("转回文字", "Convert to text") : store.ui("转为行内公式", "Convert to formula"), fmt?.canConvertToMath == true, nil),
            ("quote", "text.quote", store.ui("引用", "Quote"), true, fmt?.blockType == "blockquote"),
        ]
        let openLink = {
            (ui.linkDraft, ui.showsLinkEditor) = (fmt?.linkTarget ?? "", true)
            DispatchQueue.main.async { linkFocused = true }
        }
        return HStack(spacing: 2) {
            ForEach(buttons, id: \.0) { action, icon, label, enabled, active in
                let button = paneIconButton(icon, label: label, active: active ?? isFormattingActive(action), size: 30, cornerRadius: 4) {
                    if action == "link" { openLink() } else { runSelectionCommand(action) }
                }.disabled(!enabled)
                if action == "link" {
                    button.weiBeiChoicePanel(isPresented: $ui.showsLinkEditor, width: 288) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(store.ui("链接地址", "Link address")).weiBeiText(12, weight: .semibold)
                            TextField("https://", text: $ui.linkDraft).textFieldStyle(.roundedBorder).focused($linkFocused).onAppear { linkFocused = true }.onSubmit(commitLink)
                            HStack {
                                if isFormattingActive("link") {
                                    Button(store.ui("移除链接", "Remove link")) {
                                        ui.linkDraft = ""
                                        commitLink()
                                    }
                                }
                                Spacer()
                                Button(store.ui("取消", "Cancel")) { ui.showsLinkEditor = false }
                                Button(store.ui("完成", "Done"), action: commitLink).keyboardShortcut(.defaultAction)
                            }
                        }.padding(12).weiBeiOnExitCommand { ui.showsLinkEditor = false }
                    }.onChange(of: interaction.noteLinkEditorRequest) { _, _ in if fmt != nil { openLink() } }
                } else { button }
            }
            sep
            Button { showsWritingFonts.toggle() } label: { Image(systemName: "textformat") }
                .buttonStyle(WeiBeiIconButtonStyle(size: 30, cornerRadius: 4)).accessibilityIdentifier("selection-writing-font")
                .weiBeiChoicePanel(isPresented: $showsWritingFonts, width: 250) {
                    WeiBeiChoiceList(choices: WeiBeiWritingFont.allCases.map { font in
                        WeiBeiChoice(id: font.rawValue, title: font.displayName, detail: store.ui("山间手记 · Abc", "Field notes · 山"),
                                     sampleFont: font == .system ? .system(size: 14) : .custom(font == .serif ? "Songti SC" : "WeiBeiStele", size: 15))
                    }, selected: currentFont?.rawValue) {
                        showsWritingFonts = false
                        runSelectionCommand("font", value: $0)
                    }
                }
                .help(currentFont.map { store.ui("选中文字字体：\($0.displayName)", "Selected font: \($0.displayName)") } ?? store.ui("更改选中文字字体", "Change selected font"))
                .accessibilityLabel(Text(store.ui("更改选中文字字体", "Change selected font")))
            sep
            Button(store.ui("问", "Ask")) { openFloatingComposer(mode: .ask) }.buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                .accessibilityLabel(Text(store.ui("就这段提问", "Ask about this passage"))).help(store.ui("就这段提问", "Ask about this passage"))
        }.weiBeiText(12, weight: .semibold).buttonStyle(.plain).padding(.horizontal, 8).frame(height: 34).fixedSize()
    }

    private func isFormattingActive(_ action: String) -> Bool {
        interaction.noteSelectionFormatting?.activeMarks.contains(["bold": "strong", "italic": "emphasis", "strike": "strike_through"][action] ?? action) == true
    }
    private func runSelectionCommand(_ action: String, value: String? = nil) { store.noteEditorCommand = NoteEditorCommand(kind: .selectionCommand, markdown: action, value: value) }
    private func commitLink() {
        runSelectionCommand("link", value: ui.linkDraft)
        ui.showsLinkEditor = false
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    FloatingAgentModeSwitch()
                    HStack(spacing: 0) {
                        if let text = store.selectionContext?.text, !text.isEmpty {
                            Text(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "))
                                .weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel(Text(text))
                        }
                        Spacer(minLength: 4)
                    }.frame(maxWidth: .infinity, minHeight: 28)
                    Button(action: closeFloatingAgent) {
                        Image(systemName: "xmark").weiBeiText(10.5, weight: .bold).foregroundStyle(WeiBeiTheme.secondaryInk).frame(width: 28, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(store.ui("关闭", "Close")).accessibilityLabel(Text(store.ui("关闭", "Close")))
                }
                .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 7).contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8, coordinateSpace: .global)
                        .onChanged { value in
                            let base = ui.dragAnchorOrigin ?? placedOrigin ?? initialOriginPoint
                            if ui.dragAnchorOrigin == nil { ui.dragAnchorOrigin = base }
                            setPlacedOrigin(CGPoint(x: base.x + value.translation.width, y: base.y + value.translation.height))
                        }
                        .onEnded { _ in ui.dragAnchorOrigin = nil }
                )
                Rectangle().fill(WeiBeiTheme.hairline.opacity(0.35)).frame(height: 1).padding(.horizontal, 12)
            }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.measuredHeaderHeight = $0 }
            if showsFloatingFeed { floatingAnswerFeed }
            VStack(alignment: .leading, spacing: 0) { composerField }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.measuredComposerHeight = $0 }
        }
        .frame(width: ui.panelWidth, alignment: .leading)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { if $0.width > 1, $0.height > 1 { ui.measuredPanelSize = $0 } }
        .onChange(of: maximumParkedY, initial: true) { _, limit in
            if ui.dragAnchorOrigin == nil, ui.resizeSession == nil, let origin = placedOrigin, origin.y > limit { setPlacedOrigin(origin) }
        }
        .onChange(of: showsFloatingFeed) { _, shown in if !shown { (ui.measuredFeedContentHeight, feedMeasure.height) = (0, nil) } }
        .overlay { floatingResizeBorder }.onAppear { draftFocused = true }
    }

    @ViewBuilder
    private var floatingAnswerFeed: some View {
#if targetEnvironment(macCatalyst)
        if let threadID = interaction.activeSelectionAskThreadID {
            VStack(alignment: .leading, spacing: 0) {
                CatalystConversationView(
                    bodyWidth: ui.panelWidth - 28, displayedMessages: visibleMessages, floatingThreadID: threadID,
                    onContentHeight: adoptMeasuredFeedHeight,
                    onFocusComposer: {
                        draftFocused = true
                        ui.composerFocusTrigger &+= 1
                    },
                    onReadingMessage: { _ in }
                ).frame(height: resolvedFloatingFeedHeight)
                if isPreparingReply {
                    AgentLiveResponse(streaming: floatingStreaming, compact: true).padding(.horizontal, 14).padding(.vertical, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.measuredProgressHeight = $0 }
                }
            }
        }
#else
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(visibleMessages) { message in
                        AgentStreamingRowBridge(message: message, liveStreaming: floatingStreaming) { isStreaming, liveText, liveActivity in
                            let text = liveText ?? store.agentDisplayText(for: message)
                            FloatingSelectionMessageBubble(
                                message: message, text: text, isError: WorkspaceStore.isAgentFailureMessage(message.text),
                                isStreaming: isStreaming, activityText: liveActivity
                            ).contextMenu {
                                Button {
                                    guard let threadID = interaction.activeSelectionAskThreadID else { return }
                                    let existing = store.composerDraft(for: threadID)
                                    let sep = existing.isEmpty || existing.hasSuffix("\n\n") ? "" : existing.hasSuffix("\n") ? "\n" : "\n\n"
                                    store.replaceComposerDraft(existing + sep + "> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n", for: threadID)
                                    (store.focusedPane, draftFocused) = (.agent, true)
                                    ui.composerFocusTrigger &+= 1
                                } label: { Label(store.ui("引用到输入框", "Quote into the input"), systemImage: "text.quote") }
                            }
                        }.id(message.id)
                    }
                    if isPreparingReply { AgentLiveResponse(streaming: floatingStreaming, compact: true) }
                    Color.clear.frame(height: 1).id("floating-feed-end")
                }
                .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { adoptMeasuredFeedHeight($0) }
            }
            .frame(height: resolvedFloatingFeedHeight)
            .scrollDisabled(!(ui.resizePreviewHeight != nil || ui.userFixed != nil || ui.userFloor != nil || ui.measuredFeedContentHeight > resolvedFloatingFeedHeight + 1))
            .onAppear {
                if store.selectionChatRevealMessageID != nil { revealFloatingMessage(using: proxy) }
                else { proxy.scrollTo("floating-feed-end", anchor: .bottom) }
            }
            .onChange(of: store.selectionChatRevealMessageID) { _, _ in revealFloatingMessage(using: proxy) }
            .onChange(of: floatingStreaming.text) { _, _ in proxy.scrollTo("floating-feed-end", anchor: .bottom) }
            .onChange(of: visibleMessages.count) { _, _ in proxy.scrollTo("floating-feed-end", anchor: .bottom) }
        }
#endif
    }

#if !targetEnvironment(macCatalyst)
    private func revealFloatingMessage(using proxy: ScrollViewProxy) {
        guard let id = store.selectionChatRevealMessageID, visibleMessages.contains(where: { $0.id == id }) else { return }
        proxy.scrollTo(id, anchor: .center)
        store.selectionChatRevealMessageID = nil
    }
#endif

    @ViewBuilder private var composerField: some View {
        if interaction.floatingComposerMode == .remark {
            SelectionRemarkField(text: $interaction.selectionNoteDraft, submit: submitRemark)
                .disabled(ui.savingRemark).padding(.horizontal, 14).padding(.bottom, 5)
            if ui.remarkSaveFailed {
                Text(store.ui("摘抄尚未保存，内容仍在这里，请重试。", "The excerpt is not saved. Your draft is kept here; retry."))
                    .weiBeiText(11).foregroundStyle(WeiBeiTheme.failure).padding(.horizontal, 14)
            }
        } else if let error = store.selectionChatError {
            Text(error).weiBeiText(12).foregroundStyle(WeiBeiTheme.failure).padding(.horizontal, 14)
            Button(store.ui("重试", "Retry")) { store.askSelection() }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                AgentUnconfiguredHint(store: store)
                ComposerContextStrip(sessionID: interaction.activeSelectionAskThreadID, includesSelections: false, placement: .aboveComposer)
                ComposerView(
                    prompt: showsFloatingFeed ? store.ui("再问一点…", "Ask a follow-up…") : store.ui("问点什么…", "Ask anything…"),
                    focused: $draftFocused, fontSize: AgentChatLayoutMetrics.floatingBodyFontSize, lineLimit: 1...5,
                    height: SelectionFloatingAgentPlacement.expandedComposerCollapsedHeight,
                    compactMaxHeight: SelectionFloatingAgentPlacement.expandedComposerMaxHeight,
                    sendButtonSize: 24, trailingPadding: 30, sendTrailing: 5, horizontalPadding: 8, verticalPadding: 4,
                    isFloating: true, focusesOnAppear: true, focusTrigger: ui.composerFocusTrigger,
                    sessionID: interaction.activeSelectionAskThreadID
                ) { store.submitAgentDraft(sessionID: $0) }
                    .id(interaction.activeSelectionAskThreadID)
            }.padding(.horizontal, 14).padding(.vertical, 6)
        }
    }

    private func adoptMeasuredFeedHeight(_ height: CGFloat) {
        guard height.isFinite, height > 1 else { return }
        feedMeasure.height = height
        guard ui.resizeSession == nil, !feedMeasure.scheduled, abs(height - ui.measuredFeedContentHeight) > 1 else { return }
        feedMeasure.scheduled = true
        DispatchQueue.main.async {
            feedMeasure.scheduled = false
            guard ui.resizeSession == nil, let h = feedMeasure.height, h > 1, abs(h - ui.measuredFeedContentHeight) > 1 else { return }
            ui.measuredFeedContentHeight = h
        }
    }

    private var resolvedFloatingFeedHeight: CGFloat {
        if let preview = ui.resizePreviewHeight { return preview }
        var available = canvasContentHeight - (placedOrigin ?? initialOriginPoint).y - panelChromeHeight - 8
#if targetEnvironment(macCatalyst)
        if isPreparingReply { available -= ui.measuredProgressHeight }
#endif
        let resolved = CGFloat(SelectionFloatingAgentPlacement.resolvedFeedHeight(
            measuredContentHeight: Double(ui.measuredFeedContentHeight), userFloor: ui.userFloor, userFixed: ui.userFixed, availableHeight: Double(available)
        ))
        return resolved < 1 && showsFloatingFeed ? 1 : resolved
    }

    private var floatingResizeBorder: some View {
        let (t, clearance): (CGFloat, CGFloat) = (6, 46)
        return Color.clear.allowsHitTesting(false)
            .overlay(alignment: .top) { resizeHandle(.top, "resizeUpDown").frame(height: t).padding(.horizontal, 10) }
            .overlay(alignment: .bottom) { resizeHandle(.bottom, "resizeUpDown").frame(height: t).padding(.horizontal, 10) }
            .overlay(alignment: .leading) { resizeHandle(.leading, "resizeLeftRight").frame(width: t).padding(.top, clearance).padding(.bottom, t) }
            .overlay(alignment: .trailing) { resizeHandle(.trailing, "resizeLeftRight").frame(width: t).padding(.top, clearance).padding(.bottom, t) }
            .overlay(alignment: .topLeading) { resizeHandle(.topLeading, "crosshair").frame(width: 10, height: 10) }
            .overlay(alignment: .topTrailing) { resizeHandle(.topTrailing, "crosshair").frame(width: 10, height: 10) }
            .overlay(alignment: .bottomLeading) { resizeHandle(.bottomLeading, "crosshair").frame(width: 10, height: 10) }
            .overlay(alignment: .bottomTrailing) { resizeHandle(.bottomTrailing, "crosshair").frame(width: 10, height: 10) }
    }

    private func resizeHandle(_ edge: FloatingAgentResizeEdge, _ cursor: String) -> some View {
        Group {
#if targetEnvironment(macCatalyst)
            FloatingSelectionResizePointerRegion { resizeFloatingAgent(edge: edge, value: $0) }
#else
            Color.clear.contentShape(Rectangle()).highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { resizeFloatingAgent(edge: edge, value: $0.translation) }
                    .onEnded { _ in resizeFloatingAgent(edge: edge, value: nil) }
            )
#endif
        }.paneHoverCursor(cursor).accessibilityHidden(true)
    }

    private func coord(_ p: CGPoint) -> FloatingAgentCoordinate { FloatingAgentCoordinate(x: Double(p.x), y: Double(p.y)) }
    private func fsize(_ s: CGSize) -> FloatingAgentSize { FloatingAgentSize(width: Double(s.width), height: Double(s.height)) }

    private func resizeFloatingAgent(edge: FloatingAgentResizeEdge, value: CGSize?) {
        guard let value else {
            let (preview, session) = (ui.resizePreviewHeight, ui.resizeSession)
            if let h = feedMeasure.height, h > 1, abs(h - ui.measuredFeedContentHeight) > 1 { ui.measuredFeedContentHeight = h }
            (ui.resizeSession, ui.resizePreviewHeight) = (nil, nil)
            guard let preview, let session, abs(preview - session.feedHeight) > 1, showsFloatingFeed else { return }
            (ui.userFixed, ui.userFloor) = Double(preview) + 1 < Double(ui.measuredFeedContentHeight) ? (Double(preview), nil) : (nil, Double(preview))
            return
        }
        let session = ui.resizeSession ?? (placedOrigin ?? initialOriginPoint, CGSize(width: ui.panelWidth, height: ui.measuredPanelSize.height), resolvedFloatingFeedHeight)
        if ui.resizeSession == nil { ui.resizeSession = session }
        let chrome = max(80, session.size.height - session.feedHeight)
        let resized = SelectionFloatingAgentPlacement.edgeAnchoredResize(
            origin: coord(session.origin), size: fsize(session.size), translation: fsize(value),
            canvas: fsize(CGSize(width: canvasSize.width, height: canvasContentHeight)), edge: edge,
            minimumHeight: Double(chrome) + SelectionFloatingAgentPlacement.minimumResizableContentHeight,
            maximumHeight: Double(chrome) + SelectionFloatingAgentPlacement.maximumResizableContentHeight
        )
        withoutAnimation {
            let (w, h, o) = (CGFloat(resized.size.width), CGFloat(resized.size.height) - chrome, CGPoint(x: resized.origin.x, y: resized.origin.y))
            if ui.panelWidth != w { ui.panelWidth = w }
            if ui.resizePreviewHeight != h { ui.resizePreviewHeight = h }
            if placedOrigin != o { placedOrigin = o }
        }
    }

    private func openFloatingComposer(mode: FloatingSelectionComposerMode) {
        placeIfNeeded()
        withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
            (interaction.floatingComposerMode, expanded, store.keepFloatingSelectionForAnswer) = (mode, true, true)
            if mode == .ask {
                store.askSelection()
                draftFocused = true
            }
        }
    }

    private func submitRemark() {
        guard !ui.savingRemark, let selection = interaction.selectionContext else { return }
        (ui.savingRemark, ui.remarkSaveFailed) = (true, false)
        let (draft, courseID) = (interaction.selectionNoteDraft, store.activeCourseID)
        Task { @MainActor in
            let saved = await store.saveSelectionRemark(draft, for: selection, courseID: courseID)
            ui.savingRemark = false
            guard saved else {
                ui.remarkSaveFailed = true
                return
            }
            if interaction.selectionContext?.id == selection.id, interaction.selectionNoteDraft == draft {
                interaction.selectionNoteDraft = ""
                closeFloatingAgent()
            }
        }
    }

    private func closeFloatingAgent() {
        withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
            expanded = false
            store.dismissFloatingSelectionAgent()
        }
    }

    private var initialOriginPoint: CGPoint {
        let p = SelectionFloatingAgentPlacement.initialTopLeft(
            anchor: interaction.selectionAnchor.map { FloatingAgentCoordinate(x: Double($0.x), y: Double($0.y)) },
            canvas: coord(CGPoint(x: canvasSize.width, y: canvasSize.height)),
            topInset: Double(topInset), prefersAbove: interaction.selectionAnchor?.prefersAbove == true
        )
        return CGPoint(x: p.x, y: p.y)
    }

    private func placeIfNeeded() { if placedOrigin == nil { withoutAnimation { placedOrigin = initialOriginPoint } } }
    private func setPlacedOrigin(_ origin: CGPoint) {
        let parked = CGPoint(x: min(max(8, origin.x), max(8, canvasSize.width - 48)), y: min(max(8, origin.y), maximumParkedY))
        if placedOrigin != parked { withoutAnimation { placedOrigin = parked } }
    }
}

private struct SelectionPromptSegmentStyle: ButtonStyle {
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.weiBeiText(13, weight: .medium).foregroundStyle(WeiBeiTheme.ink)
            .padding(.horizontal, 12).frame(minWidth: 42).frame(height: 28 * max(1, textScale))
            .background(WeiBeiTheme.ink.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0))
            .contentShape(Rectangle()).onHover { hovering = $0 }
    }
}

private final class FloatingFeedHeightMeasurement {
    var height: CGFloat?
    var scheduled = false
}

#if targetEnvironment(macCatalyst)
private struct FloatingSelectionResizePointerRegion: UIViewRepresentable {
    let onChanged: (CGSize?) -> Void
    func makeUIView(context: Context) -> PointerView { PointerView() }
    func updateUIView(_ view: PointerView, context: Context) {
        view.onChanged = onChanged
        view.sync()
    }
    static func dismantleUIView(_ view: PointerView, coordinator: ()) { view.disconnect() }

    final class PointerView: UIView {
        var onChanged: ((CGSize?) -> Void)?
        private let registrationID = UUID().uuidString
        private weak var registeredWindow: UIWindow?
        private weak var registeredToolbar: NSObject?

        override init(frame: CGRect) {
            super.init(frame: frame)
            (isOpaque, isUserInteractionEnabled, accessibilityElementsHidden) = (false, true, true)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            sync()
        }

        func sync() {
            guard let window, let toolbar = window.windowScene?.titlebar?.toolbar else { return disconnect() }
            guard window !== registeredWindow || toolbar !== registeredToolbar else { return }
            disconnect()
            (registeredWindow, registeredToolbar) = (window, toolbar)
            CatalystDesktopWindow.shared.registerFloatingResize(
                id: registrationID, toolbar: toolbar,
                accepts: { [weak self, weak window] point in
                    guard let self, let window, self.window === window,
                          self.registeredToolbar === window.windowScene?.titlebar?.toolbar,
                          self.point(inside: self.convert(point, from: window), with: nil) else { return false }
                    let hit = window.hitTest(point, with: nil)
                    return hit === self || hit?.isDescendant(of: self) == true
                },
                changed: { [weak self] translation, finished in self?.onChanged?(finished ? nil : translation) }
            )
        }

        func disconnect() {
            guard registeredWindow != nil else { return }
            (registeredWindow, registeredToolbar) = (nil, nil)
            CatalystDesktopWindow.shared.unregisterFloatingResize(id: registrationID)
        }
    }
}
#endif

private extension AgentMessage {
    func isAwaitingFirstToken(displayedText: String) -> Bool {
        completionState == .generating && !toolActivities.contains { $0.state == .running } && displayedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    func needsConnectionRecovery(isError: Bool, in store: WorkspaceStore) -> Bool {
        isError ? (AgentConnectionRecoveryView.isRelevant(failureKind) || !AgentProviderReadiness.isReadyToChat(for: store))
            : (role != .user && AgentConnectionRecoveryView.isRelevant(failureKind))
    }
}

private struct ChatCopyButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    let label: String
    var icon = "doc.on.doc"
    let value: () -> String
    @State private var copied = false
    @State private var hovering = false
    @State private var generation = 0

    var body: some View {
        let hint = copied ? store.ui("已复制", "Copied") : label
        Button {
            let text = value()
            guard !text.isEmpty else { return }
#if targetEnvironment(macCatalyst)
            UIPasteboard.general.string = text
#else
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(text, forType: .string) else { return }
#endif
            copied = true
            generation += 1
        } label: {
            Image(systemName: copied ? "checkmark" : icon)
                .weiBeiText(12.5, weight: .medium)
                .foregroundStyle(copied || hovering ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
                .frame(width: 26, height: 26)
                .background(WeiBeiTheme.accent.opacity(hovering ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(hint).accessibilityLabel(hint)
        .onHover { hovering = $0 }
        .task(id: generation) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            copied = false
        }
    }
}

#if targetEnvironment(macCatalyst)
/// A read-only text view keeps arbitrary selections and Cmd-C native. Its intrinsic
/// height must come from the same text container that actually wraps the question.
private struct QuestionText: UIViewRepresentable {
    @Environment(\.weiBeiTextScale) private var scale
    let text: String, size: CGFloat
    let appearance: WeiBeiAppearanceMode

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        (view.isEditable, view.isSelectable, view.isScrollEnabled) = (false, true, false)
        (view.backgroundColor, view.textContainerInset, view.textContainer.lineFragmentPadding) = (.clear, .zero, 0)
        view.accessibilityIdentifier = "chat-question-text"
        view.adjustsFontForContentSizeCategory = false
        view.textContainer.lineBreakMode = .byCharWrapping
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let font = UIFont.systemFont(ofSize: size * scale), color = WeiBeiNativePalette.ink(for: appearance)
        let storage = view.textStorage
        // Read the actual run. UITextView's typing color can change before the displayed text.
        if storage.length > 0, storage.string == text, storage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont == font {
            if storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor != color {
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: storage.length))
            }
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = font.pointSize * 0.34
        paragraph.lineBreakMode = .byWordWrapping
        view.attributedText = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let natural = view.attributedText.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let fit = min(width, ceil(natural.width) + 1)
        return CGSize(width: fit, height: ceil(view.sizeThatFits(CGSize(width: fit, height: .greatestFiniteMagnitude)).height))
    }
}
#endif

private struct QuestionBubble: View {
    @EnvironmentObject private var store: WorkspaceStore
    let text: String, compact: Bool
    var onQuote: ((String) -> Void)?

    var body: some View {
        let size = compact ? AgentChatLayoutMetrics.floatingUserFontSize : 15
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 15, style: .continuous)
        HStack(alignment: .bottom, spacing: 6) {
            ChatCopyButton(label: store.ui("复制提问原文", "Copy question")) { text }
                .accessibilityIdentifier("chat-copy-question").fixedSize()
            Group {
#if targetEnvironment(macCatalyst)
                QuestionText(text: text, size: size, appearance: store.appearanceMode)
                    .transaction { $0.animation = nil }
#else
                Text(verbatim: text).weiBeiText(size).lineSpacing(size * 0.34)
                    .foregroundStyle(WeiBeiTheme.ink).textSelection(.enabled)
#endif
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, compact ? 12 : 15).padding(.vertical, compact ? 9 : 11)
            .background {
                shape.fill(WeiBeiTheme.paperInset.opacity(store.appearanceMode.isDark ? 0.74 : 0.64))
                    .overlay { shape.strokeBorder(WeiBeiTheme.hairline.opacity(0.34), lineWidth: 0.7) }
            }
#if targetEnvironment(macCatalyst)
            // The quote menu belongs to the message, not to its adjacent copy button.
            .contextMenu {
                if let onQuote {
                    Button { onQuote(text) } label: { Label(store.ui("引用到输入框", "Quote into the input"), systemImage: "text.quote") }
                }
            }
#endif
        }
        .frame(maxWidth: 552, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.vertical, compact ? 4 : 7)
    }
}

struct FloatingSelectionMessageBubble: View {
    @EnvironmentObject private var store: WorkspaceStore
    var message: AgentMessage
    var text: String
    var isError = false, isStreaming = false
    var activityText: String?

    var body: some View {
        if message.role == .user {
            QuestionBubble(text: text, compact: true)
        } else if isError {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: text).weiBeiText(AgentChatLayoutMetrics.floatingBodyFontSize).foregroundStyle(WeiBeiTheme.failure)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if message.needsConnectionRecovery(isError: true, in: store) { AgentConnectionRecoveryView(failureKind: message.failureKind) }
                ChatCopyButton(label: store.ui("复制错误信息", "Copy error details")) { text }
            }
        } else {
            AgentBubble(message: message, liveStreamingText: text, liveActivityText: activityText, isStreaming: isStreaming, compact: true)
        }
    }
}

/// Never publishes. Completed rows observe this instead of live streaming state.
@MainActor let inertAgentStreamingState = AgentStreamingState()

#if !targetEnvironment(macCatalyst)
private struct AgentStreamingRowBridge<Content: View>: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let messageID: UUID
    let chatID: UUID?
    @ObservedObject var streaming: AgentStreamingState
    @ViewBuilder var content: (Bool, String?, String?) -> Content

    @MainActor
    init(message: AgentMessage, liveStreaming: AgentStreamingState, @ViewBuilder content: @escaping (Bool, String?, String?) -> Content) {
        (self.messageID, self.chatID, self.content) = (message.id, message.origin?.chatID, content)
        let active = message.completionState == .generating || liveStreaming.isDisplaying(message.id)
        _streaming = ObservedObject(wrappedValue: active ? liveStreaming : inertAgentStreamingState)
    }

    var body: some View {
        let isStreaming = streaming.isDisplaying(messageID)
        content(isStreaming, (isStreaming && !streaming.text.isEmpty) ? streaming.text : nil, streaming.activityText)
            .onAppear { store.setAgentStreamingReduceMotion(reduceMotion, in: chatID) }
            .onDisappear { if streaming.isDisplaying(messageID) { store.landAgentStreamingDisplayImmediately(in: chatID) } }
            .onChange(of: reduceMotion) { _, enabled in store.setAgentStreamingReduceMotion(enabled, in: chatID) }
    }
}
#endif

struct AgentBubble: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var message: AgentMessage
    var liveStreamingText: String? = nil, liveActivityText: String? = nil
    var isStreaming = false, isChatWideTypography = false, showsBody = true, compact = false
    var plainText: (() -> String)?, markdown: (() -> String)?, onQuote: ((String) -> Void)?
    private var isFailureMessage: Bool { message.role == .assistant && WorkspaceStore.isAgentFailureMessage(message.text) }
    private var visibleText: String { AgentCitationMarkup.visibleText(liveStreamingText ?? message.text, streaming: message.completionState == .generating) }

    var body: some View {
        if message.role == .user {
            QuestionBubble(text: message.text, compact: compact, onQuote: onQuote)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                regularMessageContent
                if !visibleText.isEmpty {
                    HStack(spacing: 5) {
                        let partial = message.completionState == .generating
                        let hint = partial ? store.ui("复制已显示的文字", "Copy visible text") : store.ui("复制整条回答", "Copy the whole answer")
                        ChatCopyButton(label: hint) { plainText?() ?? visibleText }
                            .accessibilityIdentifier("chat-copy-answer")
                        ChatCopyButton(label: store.ui("复制 Markdown", "Copy Markdown"), icon: "chevron.left.forwardslash.chevron.right") {
                            markdown?() ?? visibleText
                        }.accessibilityIdentifier("chat-copy-markdown")
                        if let onQuote {
                            let label = store.ui("引用到输入框", "Quote into the input")
                            Button { onQuote(plainText?() ?? visibleText) } label: {
                                Image(systemName: "text.quote").frame(width: 26, height: 26).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(label).accessibilityLabel(label)
                        }
                        if partial {
                            Text(store.ui("复制已显示部分", "Copy visible part")).weiBeiText(11)
                        } else if !compact && message.id == store.lastRegeneratableAgentReplyID {
                            let label = store.ui("重新生成最后一条回答", "Regenerate last response")
                            Button { store.regenerateLastAssistantReply() } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 26, height: 26).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(label).accessibilityLabel(label)
                        }
                    }.weiBeiText(12.5, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, compact ? 4 : 10)
        }
    }

    private var regularMessageContent: some View {
        let answerText = showsBody ? (liveStreamingText ?? store.agentDisplayText(for: message)) : ""
        let legacyCitations: [AgentCitation] = showsBody
            ? AgentCitationParser.parse(answerText).citations.filter { $0.kind == .session || $0.kind == .discussion || message.origin?.courseID != nil }
            : []
        return VStack(alignment: .leading, spacing: 8) {
            if showsBody {
                ZStack(alignment: .topLeading) {
                    AgentMessageMarkdownText(
                        text: AgentNativeMessageContent.markdown(text: answerText, blocks: message.contentBlocks),
                        compact: compact, isChatWideTypography: isChatWideTypography, isStreaming: isStreaming, messageID: message.id,
                        sources: message.sources, onActivateSource: activateSource, contentBlocks: message.contentBlocks
                    )
                    if message.isAwaitingFirstToken(displayedText: answerText) {
                        AgentThinkingIndicator(activityText: liveActivityText, chatWideTypography: isChatWideTypography)
                    }
                }
            }
            if !message.toolActivities.isEmpty {
                AgentToolActivityGroup(message: message, autoOpen: false)
            } else if !message.sources.isEmpty {
                AgentReplySourceTags(sources: message.sources)
            }
            if !legacyCitations.isEmpty { citationTagRow(legacyCitations) }
            ForEach(message.actions) { AgentReplyActionCard(messageID: message.id, action: $0) }
            if message.origin?.courseID != nil, let update = message.memoryUpdate, !update.memoryIDs.isEmpty {
                AgentReplyMemoryUpdateTag(message: message, update: update).transition(WeiBeiTransition.floating)
            }
            if let courseID = message.origin?.courseID, let update = message.profileUpdate, !update.entryIDs.isEmpty {
                AgentReplyProfileUpdateTag(courseID: courseID, update: update).transition(WeiBeiTransition.floating)
            }
            footerStatusRow
            if message.needsConnectionRecovery(isError: isFailureMessage, in: store) { AgentConnectionRecoveryView(failureKind: message.failureKind) }
        }
        .animation(reduceMotion ? nil : WeiBeiMotion.visibility(message.memoryUpdate != nil), value: message.memoryUpdate)
        .animation(reduceMotion ? nil : WeiBeiMotion.visibility(message.profileUpdate != nil), value: message.profileUpdate)
    }

    private func citationTagRow(_ citations: [AgentCitation]) -> some View {
        var (rows, current, budget): ([[AgentCitation]], [AgentCitation], CGFloat) = ([], [], 0)
        for c in citations {
            let cost = CGFloat(min(c.title.count + 6, 28))
            if !current.isEmpty, budget + cost > 52 {
                rows.append(current)
                (current, budget) = ([], 0)
            }
            current.append(c)
            budget += cost
        }
        if !current.isEmpty { rows.append(current) }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row) { c in
                        let meta = c.kind.meta
                        AgentTagChip(icon: meta.icon, label: "\(store.ui(meta.zh, meta.en)) · \(c.title)",
                                     help: store.ui(meta.helpZH, meta.helpEN), style: { c.kind.style(hovering: $0) }) {
                            if c.kind == .learningRecord { withAnimation(WeiBeiMotion.layout) { store.resumePreviousStudy() } }
                            else if c.kind == .learningMemory, let courseID = message.origin?.courseID {
                                withAnimation(WeiBeiMotion.visibility(true, size: .large)) { store.presentCourseWorkspace(.memory, courseID: courseID) }
                            }
                        }
                    }
                }
            }
        }.padding(.top, 2)
    }

    @ViewBuilder private var footerStatusRow: some View {
        let interrupted = message.completionState == .interrupted && !isFailureMessage
        let usable = !interrupted && !isFailureMessage && message.id == store.lastUsableAgentAnswerID && (store.selectionContext != nil || store.canReplaceNoteSelection)
        if interrupted || isFailureMessage || usable {
            HStack(spacing: 6) {
                if interrupted, let notice = Self.interruptedNoticeTitle(for: message, language: store.interfaceLanguage) {
                    Text(notice).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
                if (interrupted || isFailureMessage),
                   store.canRetryAgentRequest(question: message.retryQuestion, failureKind: message.failureKind, sessionID: message.origin?.chatID),
                   let question = message.retryQuestion {
                    Button(store.ui("重试", "Retry")) { store.retryAgentRequest(question, targetCourseID: message.origin?.courseID, sessionID: message.origin?.chatID) }
                        .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                }
                if isFailureMessage, let q = message.retryQuestion, !q.isEmpty {
                    Button(store.ui("回填问题", "Restore question")) {
                        if let id = message.origin?.chatID ?? store.activeStudySessionID { store.replaceComposerDraft(q, for: id) }
                    }.buttonStyle(WeiBeiTextActionButtonStyle())
                }
                if usable {
                    if store.selectionContext != nil { Button(store.ui("放入笔记", "Add to note")) { store.appendSelectionToNote() }.buttonStyle(WeiBeiTextActionButtonStyle()) }
                    if store.canReplaceNoteSelection { Button(store.ui("替换", "Replace")) { store.replaceSelectionWithLastAgentAnswer() }.buttonStyle(WeiBeiTextActionButtonStyle()) }
                }
            }.padding(.top, 2)
        }
    }

    private func activateSource(_ source: AgentReplySource) { withAnimation(WeiBeiMotion.layout) { _ = store.openAgentReplySource(source) } }

    static func interruptedNoticeTitle(for message: AgentMessage, language: WeiBeiInterfaceLanguage) -> String? {
        let (kind, body) = (message.failureKind ?? .cancelled, message.text.trimmingCharacters(in: .whitespacesAndNewlines))
        if kind == .emptyReply, WeiBeiInterfaceLanguage.allCases.contains(where: { body == kind.title(language: $0) }) { return nil }
        return kind.partialFailureNotice(language: language, receivedText: !body.isEmpty)
    }
}

private enum AgentCitationKind: String, Equatable {
    case learningRecord, learningMemory, session, discussion

    var meta: (icon: String, zh: String, en: String, helpZH: String, helpEN: String) {
        switch self {
        case .learningRecord: ("bookmark", "学习记录", "Study record", "回到上次学习位置", "Resume last study location")
        case .learningMemory: ("brain.head.profile", "学习记忆", "Memory", "查看学习记忆", "Open study memory")
        case .session: ("bubble.left.and.bubble.right", "对话", "Chat", "当前对话", "Current chat")
        case .discussion: ("bubble.left.and.bubble.right", "问答", "Discussion", "问答引用", "Discussion citation")
        }
    }

    func style(hovering h: Bool) -> (fg: Color, bg: Color, border: Color) {
        let border = WeiBeiTheme.hairline.opacity(h ? 0.55 : 0.36)
        switch self {
        case .learningRecord: return (h ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk, WeiBeiTheme.paperInset.opacity(h ? 0.55 : 0.38), border)
        case .learningMemory: return (h ? WeiBeiTheme.secondaryInk : WeiBeiTheme.tertiaryInk, WeiBeiTheme.paperInset.opacity(h ? 0.42 : 0.28), border)
        case .session, .discussion: return (WeiBeiTheme.tertiaryInk, WeiBeiTheme.paperInset.opacity(0.22), border)
        }
    }
}

private struct AgentCitation: Identifiable, Equatable {
    let id, title: String
    let kind: AgentCitationKind
}

private struct AgentReplyActionCard: View {
    @EnvironmentObject private var store: WorkspaceStore
    let messageID: UUID
    let action: AgentReplyAction
    private let headingPrefix: String
    @State private var title: String
    @State private var bodyText: String
    @State private var isWorking = false

    init(messageID: UUID, action: AgentReplyAction) {
        let draft = Self.noteDraft(from: action.proposedMarkdown ?? "")
        (self.messageID, self.action, headingPrefix) = (messageID, action, draft.headingPrefix)
        (_title, _bodyText) = (State(initialValue: draft.title), State(initialValue: draft.body))
    }

    private var isWrite: Bool { action.kind == .writeNote }
    private var hasExecutedArtifact: Bool { action.resultContentDigest != nil || action.createdRelationID != nil }
    private var actionIdentityTitle: String {
        isWrite ? (store.agentReplyActionTargetTitle(action) ?? store.ui("新建笔记", "New note"))
            : "\(store.agentReplyActionTargetTitle(action) ?? store.ui("笔记", "note")) ↔ \(store.agentReplyActionSourceTitle(action) ?? store.ui("文稿", "material"))"
    }

    var body: some View {
        let editable = action.state == .pending || action.state == .failed
        VStack(alignment: .leading, spacing: 10) {
            if editable {
                editableContent
            } else {
                let executed = action.state == .executed, noun = isWrite ? ("写入", "write") : ("关系", "relation")
                let statusText = executed
                    ? (isWrite ? store.ui("已写入 · \(actionIdentityTitle)", "Written · \(actionIdentityTitle)") : store.ui("已建立关系 · \(actionIdentityTitle)", "Relation created · \(actionIdentityTitle)"))
                    : (hasExecutedArtifact ? store.ui("已撤销\(noun.0) · \(actionIdentityTitle)", "Undone \(noun.1) · \(actionIdentityTitle)") : store.ui("已取消\(noun.0) · \(actionIdentityTitle)", "Cancelled \(noun.1) · \(actionIdentityTitle)"))
                HStack(spacing: 8) {
                    Label(statusText, systemImage: executed ? "checkmark.circle" : "minus.circle")
                        .weiBeiText(10.5).foregroundStyle(executed ? WeiBeiTheme.secondaryInk : WeiBeiTheme.tertiaryInk).lineLimit(1)
                    if executed, isWrite || action.createdRelationID != nil {
                        Spacer(minLength: 8)
                        Button(store.ui("撤销", "Undo")) { runAction { await store.undoAgentReplyAction(messageID: messageID, actionID: action.id) } }
                            .buttonStyle(WeiBeiTextActionButtonStyle()).disabled(isWorking)
                    }
                }
            }
        }
        .onAppear {
#if targetEnvironment(macCatalyst)
            if let draft = store.interaction.agentActionDrafts[action.id] { (title, bodyText) = (draft.title, draft.body) }
#endif
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = store.ui("整理建议", "Organization suggestion") }
        }
#if targetEnvironment(macCatalyst)
        .onChange(of: [title, bodyText]) { _, _ in store.interaction.agentActionDrafts[action.id] = (title, bodyText) }
#endif
        .padding(12).frame(maxWidth: editable ? 600 : nil, alignment: .leading)
        .background {
            WeiBeiEtchedBackdrop(shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                 fill: WeiBeiTheme.paperRaised.opacity(0.82), stroke: WeiBeiTheme.hairline.opacity(0.58), showsContactShadow: true)
        }
    }

    @ViewBuilder private var editableContent: some View {
        Text(isWrite ? store.ui("建议写入内容：", "Suggested note content:") : store.ui("建议建立关系：", "Suggested relation:"))
            .weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.ink)
        if isWrite {
            if let target = store.agentReplyActionTargetTitle(action) { Label(target, systemImage: "note.text").weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk) }
            TextField(store.ui("笔记小标题", "Note heading"), text: $title).textFieldStyle(.plain).weibeiInputSurface(height: 32)
            TextEditor(text: $bodyText).weiBeiText(12).scrollContentBackground(.hidden).scrollDisabled(true).weibeiInputSurface(height: 104, horizontalPadding: 6)
        } else {
            let chip = { (label: String, icon: String) in
                Label(label, systemImage: icon).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1).padding(.horizontal, 8).frame(height: 28)
                    .weibeiEtchedBackground(fill: WeiBeiTheme.paperInset.opacity(0.34), stroke: WeiBeiTheme.hairline.opacity(0.3), cornerRadius: 8).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            let (noteChip, sourceChip) = (chip(store.agentReplyActionTargetTitle(action) ?? store.ui("笔记已不存在", "Missing note"), "note.text"),
                                          chip(store.agentReplyActionSourceTitle(action) ?? store.ui("文稿已不存在", "Missing material"), "doc.text"))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    noteChip
                    Image(systemName: "arrow.left.and.right").weiBeiText(10.5).foregroundStyle(WeiBeiTheme.tertiaryInk)
                    sourceChip
                }
                VStack(alignment: .leading, spacing: 6) {
                    noteChip
                    Image(systemName: "arrow.up.and.down").weiBeiText(10.5).foregroundStyle(WeiBeiTheme.tertiaryInk)
                    sourceChip
                }
            }
        }
        if let failure = action.failureMessage, !failure.isEmpty {
            Label(failure, systemImage: "exclamationmark.triangle").weiBeiText(10.5).foregroundStyle(WeiBeiTheme.failure).fixedSize(horizontal: false, vertical: true)
        }
        if !action.evidence.isEmpty { Text(action.evidence.joined(separator: " · ")).weiBeiText(9.5).foregroundStyle(WeiBeiTheme.tertiaryInk).lineLimit(2) }
        let undo = action.state == .failed && hasExecutedArtifact
        let buttons = Group {
            Button(action.state == .failed ? store.ui("重试", "Retry") : isWrite ? store.ui("写入笔记", "Write Note") : store.ui("建立关系", "Create Relation")) {
                let (body, heading) = (bodyText.trimmingCharacters(in: .whitespacesAndNewlines), title.trimmingCharacters(in: .whitespacesAndNewlines))
                let markdown = heading.isEmpty ? body : (body.isEmpty ? "\(headingPrefix) \(heading)" : "\(headingPrefix) \(heading)\n\n\(body)")
                runAction { await store.confirmAgentReplyAction(messageID: messageID, actionID: action.id, proposedMarkdown: isWrite ? markdown : nil) }
            }.buttonStyle(WeiBeiTextActionButtonStyle(active: true)).disabled(isWorking)
            Button(undo ? store.ui("撤销", "Undo") : store.ui("取消", "Cancel")) {
                runAction {
                    if undo { await store.undoAgentReplyAction(messageID: messageID, actionID: action.id) }
                    else { await store.cancelAgentReplyAction(messageID: messageID, actionID: action.id) }
                }
            }.buttonStyle(WeiBeiTextActionButtonStyle()).disabled(isWorking)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { buttons }
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }

    private func runAction(_ op: @escaping () async -> Void) {
        isWorking = true
        Task {
            await op()
            isWorking = false
        }
    }

    private static func noteDraft(from markdown: String) -> (headingPrefix: String, title: String, body: String) {
        var lines = markdown.components(separatedBy: .newlines)
        if let index = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) {
            let line = lines[index].trimmingCharacters(in: .whitespaces), prefix = String(line.prefix { $0 == "#" })
            let heading = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !heading.isEmpty {
                lines.remove(at: index)
                return (prefix.isEmpty ? "##" : prefix, heading, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return ("##", "", markdown.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

final class AgentMessageMarkdownMemo {
    private struct Input: Equatable {
        let text: String
        let sources: [AgentReplySource]
        let language: WeiBeiInterfaceLanguage
        let streaming: Bool
    }

    private var key: Input?
    private var display = "", finalized = ""

    func outputs(text: String, sources: [AgentReplySource], language: WeiBeiInterfaceLanguage, streaming: Bool = false) -> (display: String, finalized: String) {
        // A source can gain a title or page while its identifier stays the same.
        let nextKey = Input(text: text, sources: sources, language: language, streaming: streaming)
        if nextKey != key {
            let visible = AgentCitationMarkup.visibleText(text, streaming: streaming)
            display = AgentReplySourceInlinePresentation(text: visible, sources: sources, language: language).markdown
            finalized = AgentChatKaTeXMarkdown.formatted(display)
            key = nextKey
        }
        return (display, finalized)
    }
}

private enum AgentCitationParser {
    private static let regex = try? NSRegularExpression(pattern: #"\[(材料|笔记|选区|学习记录|学习记忆|会话|问答)[：:]\s*([^\]\n]{1,300})\]"#)
    private static let kindByToken: [String: AgentCitationKind] = [
        "学习记录": .learningRecord, "学习记忆": .learningMemory, "会话": .session, "问答": .discussion,
    ]

    static func parse(_ text: String) -> (displayText: String, citations: [AgentCitation]) {
        guard let regex, text.contains("[") else { return (text, []) }
        let literals = MarkdownLiteralRanges.ranges(in: text)
        let working = text
        let matches = regex.matches(in: working, range: NSRange(working.startIndex..., in: working)).filter { m in
            !literals.contains { NSIntersectionRange($0, m.range).length > 0 }
        }
        var (citations, seen) = ([AgentCitation](), Set<String>())
        for m in matches {
            if let kindR = Range(m.range(at: 1), in: working), let valR = Range(m.range(at: 2), in: working),
               let kind = kindByToken[String(working[kindR])] {
                let value = String(working[valR]).trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "\(kind.rawValue)|\(value)"
                if seen.insert(key).inserted { citations.append(AgentCitation(id: key, title: value.isEmpty ? kind.rawValue : value, kind: kind)) }
            }
        }
        var cleaned = working
        for m in matches.reversed() { if let range = Range(m.range, in: cleaned) { cleaned.removeSubrange(range) } }
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? working : cleaned, citations)
    }
}

struct AgentReplySourceTags: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var moreSources = false
    let sources: [AgentReplySource]

    var body: some View {
        HStack(spacing: 6) {
            if let first = sources.first {
                let pos = first.positionLabel(language: store.interfaceLanguage)
                let label = pos.map { "\(first.title) · \($0)" } ?? first.title
                let detail = [first.title, pos, first.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                let icon = first.kind == .discussion ? "bubble.left.and.bubble.right" : first.kind == .material ? "doc.text" : first.kind == .note ? "note.text" : "text.quote"
                AgentTagChip(
                    icon: icon, label: label, help: detail, accessibilityLabel: store.ui("打开原文：\(label)", "Open source: \(label)"),
                    style: { h in (h ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk, WeiBeiTheme.paperInset.opacity(h ? 0.58 : 0.40), h ? WeiBeiTheme.accent.opacity(0.28) : WeiBeiTheme.hairline.opacity(0.40)) }
                ) { activateSource(first) }
                    .accessibilityIdentifier("chat-first-source")
            }
            if sources.count > 1 {
                let extra = sources.count - 1
                AgentTagChip(
                    label: "+\(extra)", help: store.ui("查看另外 \(extra) 个来源", "View \(extra) more sources"),
                    accessibilityLabel: store.ui("展开另外 \(extra) 个来源", "Expand \(extra) more sources"),
                    style: { _ in (WeiBeiTheme.secondaryInk, WeiBeiTheme.paperInset.opacity(0.48), WeiBeiTheme.hairline.opacity(0.42)) }
                ) { moreSources.toggle() }
                    .fixedSize()
                    .weiBeiChoicePanel(isPresented: $moreSources, width: 286) {
                        ScrollView {
                            AgentReplySourceList(sources: Array(sources.dropFirst())) {
                                moreSources = false
                                activateSource($0)
                            }
                        }.frame(height: min(CGFloat(extra) * 58, 320)).padding(.vertical, 4)
                    }
            }
        }
    }

    private func activateSource(_ source: AgentReplySource) {
        withAnimation(WeiBeiMotion.layout) { _ = store.openAgentReplySource(source) }
    }
}

private struct AgentTagChip: View {
    var icon: String? = nil
    let label, help: String
    var accessibilityLabel: String? = nil
    let style: (Bool) -> (fg: Color, bg: Color, border: Color)
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let (colors, shape) = (style(hovering), RoundedRectangle(cornerRadius: 8, style: .continuous))
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).weiBeiText(9.5, weight: .semibold) }
                Text(label).weiBeiText(10.5, weight: .semibold).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(colors.fg).padding(.horizontal, 8).padding(.vertical, 2).frame(minHeight: 22)
            .background(colors.bg, in: shape).overlay { shape.strokeBorder(colors.border, lineWidth: 1) }
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(Text(accessibilityLabel ?? help))
        .onHover { value in withAnimation(WeiBeiMotion.hover) { hovering = value } }
    }
}

struct AgentReplySourceList: View {
    @EnvironmentObject private var store: WorkspaceStore
    let sources: [AgentReplySource]
    let onActivate: (AgentReplySource) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sources) { source in
                Button { onActivate(source) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(source.title).weiBeiText(11.5, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                            if let pos = source.positionLabel(language: store.interfaceLanguage) {
                                Text("·").weiBeiText(10, weight: .bold).foregroundStyle(WeiBeiTheme.tertiaryInk)
                                Text(pos).weiBeiText(10.5, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Image(systemName: "arrow.up.right").weiBeiText(9.5, weight: .semibold).foregroundStyle(WeiBeiTheme.accent.opacity(0.85))
                        }
                        let excerpt = source.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !excerpt.isEmpty {
                            Text(excerpt).weiBeiText(11).lineSpacing(2).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(.horizontal, 11).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if source.id != sources.last?.id { Rectangle().fill(WeiBeiTheme.hairline.opacity(0.35)).frame(height: 0.5) }
            }
        }
    }
}

private struct AgentScrollMetrics: Equatable {
    let distanceFromTop, distanceFromBottom, visibleHeight: CGFloat
    let isUserScrolling, isScrollingTowardTop: Bool
}

#if !targetEnvironment(macCatalyst)
private struct AgentScrollDistanceProbe: NSViewRepresentable {
    var onChange: (AgentScrollMetrics) -> Void
    func makeNSView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.onChange = onChange
        return v
    }
    func updateNSView(_ nsView: ProbeView, context: Context) { nsView.onChange = onChange }

    final class ProbeView: NSView {
        var onChange: ((AgentScrollMetrics) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var lastReported: AgentScrollMetrics?
        private var isUserScrolling = false, isScrollingTowardTop = false
        private var previousTop: CGFloat?

        deinit { removeObservers() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installObservers()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            installObservers()
        }

        private func installObservers() {
            removeObservers()
            guard window != nil, let sv = enclosingScrollView else { return }
            sv.contentView.postsBoundsChangedNotifications = true
            let add: (Notification.Name, Any?, @escaping (ProbeView) -> Void) -> NSObjectProtocol = { [weak self] name, obj, fn in
                NotificationCenter.default.addObserver(forName: name, object: obj, queue: .main) { [weak self] _ in if let self { fn(self) } }
            }
            observers = [
                add(NSView.boundsDidChangeNotification, sv.contentView) { $0.report() },
                add(NSScrollView.willStartLiveScrollNotification, sv) {
                    ($0.isUserScrolling, $0.isScrollingTowardTop) = (true, false)
                    $0.report()
                },
                add(NSScrollView.didEndLiveScrollNotification, sv) {
                    $0.report(force: true)
                    ($0.isUserScrolling, $0.isScrollingTowardTop) = (false, false)
                    $0.report(force: true)
                },
            ]
            report()
        }

        private func report(force: Bool = false) {
            guard let sv = enclosingScrollView, let doc = sv.documentView else { return }
            let v = sv.documentVisibleRect
            let (top, bottom) = doc.isFlipped ? (max(v.minY - doc.bounds.minY, 0), max(doc.bounds.maxY - v.maxY, 0)) : (max(doc.bounds.maxY - v.maxY, 0), max(v.minY - doc.bounds.minY, 0))
            if isUserScrolling, let prev = previousTop, abs(top - prev) > 0.5 { isScrollingTowardTop = top < prev }
            previousTop = top
            let m = AgentScrollMetrics(distanceFromTop: top, distanceFromBottom: bottom, visibleHeight: v.height, isUserScrolling: isUserScrolling, isScrollingTowardTop: isScrollingTowardTop)
            if !force, let last = lastReported, abs(m.distanceFromTop - last.distanceFromTop) <= 8, abs(m.distanceFromBottom - last.distanceFromBottom) <= 8,
               abs(m.visibleHeight - last.visibleHeight) <= 8, (m.isUserScrolling, m.isScrollingTowardTop) == (last.isUserScrolling, last.isScrollingTowardTop) { return }
            lastReported = m
            onChange?(m)
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            (isUserScrolling, isScrollingTowardTop, previousTop, lastReported) = (false, false, nil, nil)
        }
    }
}
#endif

private struct AgentMessageMarkdownText: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    var text: String
    var compact = false, isChatWideTypography = false, isStreaming = false
    var messageID: UUID? = nil
    var sources: [AgentReplySource] = []
    var onActivateSource: (AgentReplySource) -> Void = { _ in }
    var contentBlocks: [AgentMessageContentBlock] = []
#if targetEnvironment(macCatalyst)
    @State private var expandedSourceURL: String?
    @State private var markdownMemo = AgentMessageMarkdownMemo()
    private var sourcePresentation: AgentReplySourceInlinePresentation { AgentReplySourceInlinePresentation(text: text, sources: sources, language: store.interfaceLanguage) }
#endif

    var body: some View {
#if targetEnvironment(macCatalyst)
        let fontSize = (compact ? AgentChatLayoutMetrics.floatingBodyFontSize : (isChatWideTypography ? 16 : 15)) * textScale
        CatalystRichAnswer(
            markdown: markdownMemo.outputs(text: text, sources: sources, language: store.interfaceLanguage, streaming: isStreaming).finalized,
            fontSize: fontSize, appearanceMode: store.appearanceMode, messageID: messageID, contentBlocks: contentBlocks, openLink: openLink
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .weiBeiChoicePanel(isPresented: Binding(get: { expandedSourceURL != nil }, set: { if !$0 { expandedSourceURL = nil } }), width: 286) {
            AgentReplySourceList(sources: expandedSourceURL.flatMap(sourcePresentation.additionalSources(for:)) ?? []) {
                expandedSourceURL = nil
                onActivateSource($0)
            }.padding(.vertical, 4)
        }
#else
        Text(verbatim: text).weiBeiText(compact ? AgentChatLayoutMetrics.floatingBodyFontSize : 15)
            .lineSpacing(5).foregroundStyle(WeiBeiTheme.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
#endif
    }

#if targetEnvironment(macCatalyst)
    private func openLink(_ url: URL) {
        if let source = sourcePresentation.source(for: url) { onActivateSource(source) }
        else if !sourcePresentation.additionalSources(for: url).isEmpty { expandedSourceURL = url.absoluteString }
        else if url.scheme == "weibei-note" { store.openOrCreateWikiNote(title: String(url.absoluteString.dropFirst("weibei-note:".count)).removingPercentEncoding ?? url.path) }
        else if url.scheme == "weibei-source" || url.scheme == "weibei-source-group" { store.openSourceReference(url) }
        else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url, options: [:], completionHandler: nil) }
        else {
            let handler = MarkdownImageSchemeHandler()
            handler.update(markdownBaseURLString: store.currentMarkdownBaseURL?.absoluteString ?? "", attachmentDirectory: store.currentAttachmentDirectory,
                           appearanceMode: store.appearanceMode, interfaceLanguage: store.interfaceLanguage)
            Task { @MainActor in
                if let imageURL = await handler.validatedLocalImageURL(source: url.absoluteString) {
                    _ = CatalystDesktopWindow.shared.open(imageURL)
                } else {
                    store.showTransientNoteStatus(store.ui("图片无法读取，请检查文件位置。", "The image could not be read. Check its location."))
                }
            }
        }
    }
#endif
}

private struct AgentLiveResponse: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var streaming: AgentStreamingState
    var isChatWideTypography = false, compact = false

    @ViewBuilder var body: some View {
        if streaming.text.isEmpty {
            AgentThinkingIndicator(activityText: streaming.activityText, chatWideTypography: isChatWideTypography, compact: compact)
                .id(compact ? "selection-float-thinking" : "agent-thinking").padding(.vertical, compact ? 4 : 0)
        } else {
            AgentMessageMarkdownText(text: streaming.text, compact: compact, isChatWideTypography: isChatWideTypography, isStreaming: true)
                .padding(.vertical, compact ? 0 : 10).padding(.leading, compact ? 0 : 20).padding(.trailing, compact ? 0 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onAppear { WeiBeiPerf.event("agent.mdrow", extra: "where=liveRow textlen=\(streaming.text.count) compact=\(compact ? 1 : 0)") }
                .accessibilityLabel(Text(store.ui("魏碑正在回答", "WeiBei is responding")))
                .id(compact ? "selection-float-streaming" : "agent-streaming-response")
        }
    }
}

struct AgentThinkingIndicator: View {
    @EnvironmentObject private var store: WorkspaceStore
    var activityText: String?
    var chatWideTypography = false, compact = false
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var ui = (text: "", width: CGFloat(1), epoch: Date(), lastSwitch: Date.distantPast, task: nil as Task<Void, Never>?)

    private static let orbitPadding: CGFloat = 6.5, lineWidth: CGFloat = 1.25, inset: CGFloat = 7.125
    private var baseFontSize: CGFloat { compact ? AgentChatLayoutMetrics.floatingBodyFontSize : (chatWideTypography ? 16 : 14) }
    private var scaledFontSize: CGFloat { baseFontSize * max(0.1, textScale) }
    private var statusText: String { activityText ?? store.ui("正在思考", "Thinking") }

    var body: some View {
        let font = WeiBeiPlatformFont.systemFont(ofSize: scaledFontSize, weight: .medium)
        let lineH = max(1, ceil(font.ascender - font.descender))
        let (text, textW, pathH) = (ui.text.isEmpty ? statusText : ui.text, max(1, ui.width), lineH + Self.inset * 2)
        let orbitW = textW + Self.inset * 2
        let spec = AgentThinkingOrbitSpec(
            text: text, textWidth: textW, orbitWidth: orbitW, pathHeight: pathH, orbitPadding: Self.orbitPadding,
            textLineHeight: lineH, lineWidth: Self.lineWidth, fontSize: scaledFontSize, motionEpoch: ui.epoch, appearanceMode: store.appearanceMode
        )
        Group {
            if reduceMotion {
                Text(text).weiBeiText(baseFontSize, weight: .medium).foregroundStyle(WeiBeiTheme.ink.opacity(0.93))
                    .lineLimit(1).frame(width: textW, height: lineH, alignment: .leading).padding(Self.inset)
            } else {
                AgentThinkingOrbitHost(spec: spec).frame(width: orbitW, height: pathH, alignment: .leading).allowsHitTesting(false)
            }
        }
        .frame(width: orbitW, height: pathH, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true).offset(x: -Self.inset)
#if WEIBEI_ACCEPTANCE_CHECKS
        .background(AccessibilityFrameProbe(identifier: "agent-thinking-status-layout").allowsHitTesting(false).accessibilityHidden(true))
#endif
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
        .onAppear { commit(statusText, resetEpoch: true) }.onDisappear { ui.task?.cancel() }
        .onChange(of: statusText) { _, newText in
            ui.task?.cancel()
            let remaining = 0.6 - Date().timeIntervalSince(ui.lastSwitch)
            if remaining <= 0 { return commit(newText, resetEpoch: true) }
            ui.task = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                if !Task.isCancelled { commit(statusText, resetEpoch: true) }
            }
        }
        .onChange(of: textScale) { _, _ in commit(statusText, resetEpoch: false) }
    }

    private func commit(_ text: String, resetEpoch: Bool) {
        if resetEpoch { (ui.lastSwitch, ui.epoch) = (Date(), Date()) }
        let font = WeiBeiPlatformFont.systemFont(ofSize: scaledFontSize, weight: .medium)
        (ui.text, ui.width) = (text, max(1, ceil((text as NSString).size(withAttributes: [.font: font]).width)))
    }
}

private struct AgentThinkingOrbitSpec {
    var text = ""
    var textWidth: CGFloat = 1, orbitWidth: CGFloat = 1, pathHeight: CGFloat = 26
    var orbitPadding: CGFloat = 5.5, textLineHeight: CGFloat = 15, lineWidth: CGFloat = 1.25, fontSize: CGFloat = 16
    var motionEpoch = Date()
    var appearanceMode: WeiBeiAppearanceMode = .paper
}

private struct AgentThinkingOrbitHost: OrbitRepresentable {
    let spec: AgentThinkingOrbitSpec
    private var fittedSize: CGSize { CGSize(width: max(spec.orbitWidth, 1), height: max(spec.pathHeight, 1)) }
    private func makeOrbit() -> AgentThinkingOrbitNSView {
        let view = AgentThinkingOrbitNSView()
        view.apply(spec)
        return view
    }
#if targetEnvironment(macCatalyst)
    func makeUIView(context: Context) -> AgentThinkingOrbitNSView { makeOrbit() }
    func updateUIView(_ view: AgentThinkingOrbitNSView, context: Context) { view.apply(spec) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AgentThinkingOrbitNSView, context: Context) -> CGSize? { fittedSize }
#else
    func makeNSView(context: Context) -> AgentThinkingOrbitNSView { makeOrbit() }
    func updateNSView(_ view: AgentThinkingOrbitNSView, context: Context) { view.apply(spec) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AgentThinkingOrbitNSView, context: Context) -> CGSize? { fittedSize }
#endif
}

/// GPU-composited loading orbit: CAShapeLayer lineDashPhase animation with zero CPU timers.
final class AgentThinkingOrbitNSView: OrbitPlatformView {
    private static let segmentLength: CGFloat = 10, orbitDuration: CFTimeInterval = 2.25
    private let textLayer = CATextLayer(), orbitLayer = CAShapeLayer()
    private var spec = AgentThinkingOrbitSpec()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureLayers()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

#if !targetEnvironment(macCatalyst)
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { syncLayers() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation()
    }
#else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }
#endif

    override var intrinsicContentSize: CGSize { CGSize(width: spec.orbitWidth, height: spec.pathHeight) }

    private func configureLayers() {
#if targetEnvironment(macCatalyst)
        (isOpaque, backgroundColor) = (false, .clear)
        let hostLayer = layer
#else
        wantsLayer = true
        let hostLayer = layer ?? CALayer()
        if layer == nil { layer = hostLayer }
#endif
        (textLayer.alignmentMode, textLayer.isWrapped, textLayer.contentsScale) = (.left, false, 2)
        (orbitLayer.fillColor, orbitLayer.lineCap, orbitLayer.lineJoin, orbitLayer.contentsScale) = (nil, .round, .round, 2)
        hostLayer.addSublayer(textLayer)
        hostLayer.addSublayer(orbitLayer)
    }

    func apply(
        text: String, textWidth: CGFloat, orbitWidth: CGFloat, pathHeight: CGFloat,
        orbitPadding: CGFloat, textLineHeight: CGFloat, lineWidth: CGFloat,
        fontSize: CGFloat, motionEpoch: Date, appearanceMode: WeiBeiAppearanceMode
    ) {
        apply(AgentThinkingOrbitSpec(
            text: text, textWidth: max(1, textWidth), orbitWidth: max(1, orbitWidth), pathHeight: max(1, pathHeight),
            orbitPadding: max(1, orbitPadding), textLineHeight: max(1, textLineHeight), lineWidth: max(0.5, lineWidth),
            fontSize: max(1, fontSize), motionEpoch: motionEpoch, appearanceMode: appearanceMode
        ))
    }

    fileprivate func apply(_ next: AgentThinkingOrbitSpec) {
        let sizeChanged = abs(spec.orbitWidth - next.orbitWidth) > 0.5 || abs(spec.pathHeight - next.pathHeight) > 0.5
        spec = next
        if sizeChanged { invalidateIntrinsicContentSize() }
        syncLayers()
        updateAnimation(restart: sizeChanged)
    }

    private var textFrame: CGRect { CGRect(x: spec.orbitPadding + spec.lineWidth / 2, y: spec.orbitPadding + spec.lineWidth / 2, width: spec.textWidth, height: spec.textLineHeight) }
    private var textFont: WeiBeiPlatformFont { WeiBeiPlatformFont.systemFont(ofSize: spec.fontSize, weight: .medium) }
    private var inkColor: WeiBeiPlatformColor { WeiBeiNativePalette.ink(for: spec.appearanceMode).withAlphaComponent(0.93) }
    private var accentCGColor: CGColor { WeiBeiNativePalette.accent(for: spec.appearanceMode).withAlphaComponent(0.82).cgColor }

    private var orbitGeometry: (path: CGPath, perimeter: CGFloat) {
        let r = CGRect(x: spec.lineWidth / 2, y: spec.lineWidth / 2, width: max(1, spec.orbitWidth - spec.lineWidth), height: max(1, spec.pathHeight - spec.lineWidth))
        let cr = min(3, r.width / 2, r.height / 2)
        return (CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil), max(1, 2 * (r.width + r.height) - 8 * cr + 2 * .pi * cr))
    }

    private func syncLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (textLayer.frame, textLayer.font, textLayer.fontSize, textLayer.foregroundColor, textLayer.string) = (textFrame, textFont, spec.fontSize, inkColor.cgColor, spec.text)
        let geo = orbitGeometry
        (orbitLayer.frame, orbitLayer.path, orbitLayer.strokeColor, orbitLayer.lineWidth) = (CGRect(x: 0, y: 0, width: spec.orbitWidth, height: spec.pathHeight), geo.path, accentCGColor, spec.lineWidth)
        orbitLayer.lineDashPattern = [NSNumber(value: Double(Self.segmentLength)), NSNumber(value: Double(max(1, geo.perimeter - Self.segmentLength)))]
        CATransaction.commit()
    }

    private func updateAnimation(restart: Bool = false) {
        guard window != nil else { return orbitLayer.removeAnimation(forKey: "orbit") }
        guard restart || orbitLayer.animation(forKey: "orbit") == nil else { return }
        let anim = CABasicAnimation(keyPath: "lineDashPhase")
        (anim.fromValue, anim.toValue, anim.duration, anim.repeatCount, anim.isRemovedOnCompletion) = (0, -orbitGeometry.perimeter, Self.orbitDuration, .infinity, false)
        orbitLayer.add(anim, forKey: "orbit")
    }

#if !targetEnvironment(macCatalyst)
    override func draw(_ dirtyRect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(CGRect(x: 0, y: 0, width: spec.orbitWidth, height: spec.pathHeight))
        let para = NSMutableParagraphStyle()
        (para.alignment, para.lineBreakMode) = (.left, .byClipping)
        (spec.text as NSString).draw(in: textFrame, withAttributes: [.font: textFont, .foregroundColor: inkColor, .paragraphStyle: para])
        let (phase, geo) = (CGFloat((max(0, Date().timeIntervalSince(spec.motionEpoch)) / Self.orbitDuration).truncatingRemainder(dividingBy: 1)), orbitGeometry)
        context.setStrokeColor(accentCGColor)
        context.setLineWidth(spec.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineDash(phase: -phase * geo.perimeter, lengths: [Self.segmentLength, max(1, geo.perimeter - Self.segmentLength)])
        context.addPath(geo.path)
        context.strokePath()
    }
#endif
}
