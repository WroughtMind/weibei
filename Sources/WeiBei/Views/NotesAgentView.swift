#if targetEnvironment(macCatalyst)
import UIKit
private typealias OrbitRepresentable = UIViewRepresentable
typealias OrbitPlatformView = UIView
#else
import AppKit
private typealias OrbitRepresentable = NSViewRepresentable
typealias OrbitPlatformView = NSView
#endif
import PDFKit
import SwiftUI
import WeiBeiCore

private extension View {
    func weibeiPaneHeaderChrome(appearanceMode: WeiBeiAppearanceMode) -> some View {
        weibeiPaneHeaderChrome(appearanceMode: appearanceMode, compact: false)
    }

    func weibeiPaneHeaderChrome(appearanceMode: WeiBeiAppearanceMode, compact: Bool) -> some View {
        self
            .padding(.horizontal, compact ? 10 : 16)
            .frame(height: compact ? 44 : 54)
            .background(WeiBeiGlassHeaderBackground(paperOpacity: 0.72, materialOpacity: 0.12))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(WeiBeiTheme.glassHighlight.opacity(0.06))
                    .frame(height: 1)
            }
            .overlay(alignment: .bottom) {
                // Keep the full fade geometry string for self-check; scale via offset only when compact.
                WeiBeiHeaderHandoffFade(height: 28, opacity: 0.34)
                    .offset(y: compact ? 18 : 28)
                    .scaleEffect(y: compact ? 0.72 : 1, anchor: .top)
            }
            .shadow(color: WeiBeiTheme.ink.opacity(0.012), radius: 7, y: 2)
            .zIndex(1)

    }

}

struct WeiBeiPaneHeader<Actions: View>: View {
    var title: String
    var latinMark: String? = nil
    var subtitle: String
    var appearanceMode: WeiBeiAppearanceMode
    var reorderRole: WorkspacePaneRole? = nil
    /// When the pane is narrow (multi-column), collapse subtitle / latin mark and shrink type.
    var availableWidth: CGFloat = 960
    @ViewBuilder var actions: () -> Actions

    init(
        title: String,
        latinMark: String? = nil,
        subtitle: String,
        appearanceMode: WeiBeiAppearanceMode,
        reorderRole: WorkspacePaneRole? = nil,
        availableWidth: CGFloat = 960,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.latinMark = latinMark
        self.subtitle = subtitle
        self.appearanceMode = appearanceMode
        self.reorderRole = reorderRole
        // The width only selects a header tier; store the tier so a divider drag
        // does not hand this view a new value on every frame.
        self.availableWidth = availableWidth < 300 ? 299 : (availableWidth < 420 ? 419 : 960)
        self.actions = actions
    }

    private var isCompactHeader: Bool { availableWidth < 420 }
    private var isTightHeader: Bool { availableWidth < 300 }

    var body: some View {
        let content = HStack(spacing: isCompactHeader ? 6 : 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(
                        titleUsesEnglishBrand
                            ? WeiBeiTypography.englishBrandFont(size: isCompactHeader ? 15 : 18, weight: .semibold)
                            : .system(size: isCompactHeader ? 15 : 18, weight: .semibold, design: .serif)
                    )
                    .foregroundStyle(WeiBeiTheme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(2)
                if let latinMark, !isTightHeader {
                    Text(latinMark)
                        .font(WeiBeiTypography.englishBrandFont(size: isCompactHeader ? 8.5 : 9.5, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(WeiBeiTheme.accent.opacity(0.78))
                        .baselineOffset(1)
                        .lineLimit(1)
                        .layoutPriority(0)
                }
                // Always present for accessibility / self-check; hide visually when the strip is narrow.
                Text(subtitle)
                    .weiBeiText(12, weight: .medium)
                    .foregroundStyle(WeiBeiTheme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .opacity(isCompactHeader ? 0 : 1)
                    .frame(maxWidth: isCompactHeader ? 0 : .infinity, alignment: .leading)
                    .clipped()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            actions()
                .layoutPriority(3)
        }

        Group {
            if isCompactHeader {
                content
                    .weibeiPaneHeaderChrome(appearanceMode: appearanceMode, compact: true)
            } else {
                content
                    .weibeiPaneHeaderChrome(appearanceMode: appearanceMode)
            }
        }
        .modifier(PaneHeaderReorderModifier(role: reorderRole))
        .accessibilityLabel(Text("\(title). \(subtitle)"))
    }

    private var titleUsesEnglishBrand: Bool {
        title.unicodeScalars.allSatisfy(\.isASCII)
    }
}

struct PaneHeaderReorderModifier: ViewModifier {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: WorkspaceStore
    @State private var dragActive = false
    @State private var hovering = false
    @State private var cursorPushed = false

    var role: WorkspacePaneRole?
    var liftsContent = true

    func body(content: Content) -> some View {
        if let role {
            content
                .overlay {
                    if dragActive {
                        HStack {
                            Spacer(minLength: 0)
                            Capsule()
                                .fill(WeiBeiTheme.secondaryInk.opacity(0.42))
                                .frame(width: 2, height: 28)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6)
                        .transition(WeiBeiTransition.floating)
                    }
                }
                .weiBeiFadeWhenReducingMotion(dragActive)
                .contentShape(Rectangle())
                .offset(y: liftsContent && !reduceMotion && (hovering || dragActive) ? -1 : 0)
                .scaleEffect(reduceMotion || !liftsContent ? 1 : (dragActive ? 1.01 : hovering ? 1.004 : 1), anchor: .top)
                .textSelection(.disabled)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .onChanged { value in
                            guard abs(value.translation.width) > 2 else { return }
                            // No withAnimation on drag updates — that was thrashing the whole workspace.
                            if !dragActive {
                                store.beginThreePaneReorder(role)
                                dragActive = true
                            }
                            store.updateThreePaneReorder(role, horizontalDelta: value.translation.width)
                        }
                        .onEnded { value in
                            store.finishThreePaneReorder(role, horizontalDelta: value.translation.width, velocity: value.velocity.width)
                            if dragActive {
                                withAnimation(WeiBeiMotion.reorderSettle) { dragActive = false }
                            }
                        }
                )
                .onHover { value in
                    withAnimation(WeiBeiMotion.hover) {
                        hovering = value
                    }
                    updateCursor(isHovering: value)
                }
                .onChange(of: store.normalizedThreePaneOrder) { _, _ in
                    if dragActive {
                        withAnimation(WeiBeiMotion.reorderSettle) {
                            dragActive = false
                        }
                    }
                }
                .onDisappear {
                    if dragActive {
                        store.cancelThreePaneReorder()
                    }
                    popCursorIfNeeded()
                }
                .animation(WeiBeiMotion.hover, value: hovering)
        } else {
            content
        }
    }

    private func updateCursor(isHovering: Bool) {
        if isHovering, !cursorPushed {
#if targetEnvironment(macCatalyst)
            CatalystDesktopWindow.shared.pushCursor("openHand")
#else
            NSCursor.openHand.push()
#endif
            cursorPushed = true
        } else if !isHovering {
            popCursorIfNeeded()
        }
    }

    private func popCursorIfNeeded() {
        if cursorPushed {
#if targetEnvironment(macCatalyst)
            CatalystDesktopWindow.shared.popCursor()
#else
            NSCursor.pop()
#endif
            cursorPushed = false
        }
    }
}

#if !targetEnvironment(macCatalyst)
private struct AccessibilityFrameProbe: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> NSView {
        let probe = NSView()
        probe.wantsLayer = true
        probe.setAccessibilityElement(true)
        probe.setAccessibilityRole(.group)
        probe.setAccessibilityIdentifier(identifier)
        probe.setAccessibilityLabel("weibei pane frame anchor")
        return probe
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.setAccessibilityIdentifier(identifier)
    }

    /// Never ask Auto Layout for an empty probe's fittingSize during pane remasure storms.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NSView,
        context: Context
    ) -> CGSize? {
        CGSize(
            width: max(proposal.width ?? nsView.bounds.width, 1),
            height: max(proposal.height ?? nsView.bounds.height, 1)
        )
    }
}

#endif

struct NotePaneView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @AppStorage("weibei.notes.typewriterMode") private var notesTypewriterMode = false
    @State private var noteTabTitleDraft = ""
    @State private var editingNoteTabTitle = false
    @State private var editorRecoveryGeneration = 0
    @State private var editorRecoveryState = EditorRecoveryState.idle
    @State private var noteOutline: [NoteEditorOutlineItem] = []
    @State private var activeNoteRailID: String?
    @State private var reviewingConflict = false
    var showsPaneHeader = true
    var reorderRole: WorkspacePaneRole? = nil

    var body: some View {
        GeometryReader { geometry in
            let railOnly = ContentRailMetrics.isRailOnly(
                availableWidth: geometry.size.width,
                allowed: true
            )
            let railItems = noteRailItems
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    if showsPaneHeader && hasNoteContent {
                        noteHeader
                    }

                    if let conflict = store.noteEditorRecoveryConflict {
                        HStack(spacing: 12) {
                            Text(conflict.checkpointIsPersisted
                                ? store.ui(
                                    "这份笔记在应用外也发生了修改，未写内容已保存在魏碑中。请选择下一步。",
                                    "This note was also changed outside WeiBei. Unsaved content is stored in WeiBei. Choose what to do next."
                                )
                                : store.ui(
                                    "这份笔记在应用外也发生了修改。内容仍保留在魏碑里，但还没写入磁盘；请先不要退出，然后重试。",
                                    "This note was also changed outside WeiBei. Unsaved content remains in the current editor but is not safely stored yet; do not close it, and retry."
                                ))
                            Spacer(minLength: 8)
                            Button(store.ui("查看两份内容…", "Compare versions…")) {
                                Task {
                                    if !(await store.freshActiveNoteEditorSnapshot()) {
                                        WeiBeiLog.noteRepair.info("code=conflict_comparison_snapshot_unavailable showing_retained_versions")
                                    }
                                    reviewingConflict = true
                                }
                            }
                        }
                        .weiBeiText(10.5)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(WeiBeiTheme.paperRaised)
                    }

                    noteBody
                }
                .opacity(railOnly ? 0 : 1)
                .allowsHitTesting(!railOnly)

                ContentRailView(
                    label: store.ui("文稿目录", "Draft outline"),
                    items: railItems,
                    activeID: activeNoteRailID ?? railItems.first?.id,
                    appearanceMode: store.appearanceMode,
                    isRailOnly: railOnly,
                    availableWidth: geometry.size.width,
                    topInset: railOnly ? 0 : (showsPaneHeader ? 44 : 34),
                    onActivate: { activateNoteRailItem($0, railOnly: railOnly) },
                    motionPreference: store.motionPreference
                )
                .zIndex(4)
            }
            .overlay(alignment: .top) {
                if !showsPaneHeader && hasNoteContent && !railOnly {
                    floatingNoteHeader
                }
            }
        }
        .frame(minHeight: 280)
        .foregroundStyle(WeiBeiTheme.ink)
        .background(WeiBeiTheme.paper)
        .animation(WeiBeiMotion.visibility(store.notebookCreationDraft != nil, size: .medium), value: store.notebookCreationDraft?.id)
        // Note chrome follows opacity. The editor web view is hidden separately.
        .opacity(store.notePickerPresented ? 0 : 1)
        .allowsHitTesting(!store.notePickerPresented)
        .accessibilityHidden(store.notePickerPresented)
        .overlay {
            if store.notePickerPresented {
                ContextualContentPicker(kind: .note)
                    .overlay(alignment: .topTrailing) {
                        Button(store.ui("返回当前笔记", "Back to current note")) {
                            store.notePickerPresented = false
                            store.focus(.notes)
                        }
                        .buttonStyle(.plain)
                        .weiBeiText(11.5)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .keyboardShortcut(.cancelAction)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    }
            }
        }
        .sheet(isPresented: $reviewingConflict) {
            NoteConflictComparisonView()
                .environmentObject(store)
        }
        .onDisappear {
            store.noteEditingSession.requestSnapshot()
        }
        .onChange(of: store.activeNoteItemID) { _, _ in
            store.notePickerPresented = false
            reviewingConflict = false
            editingNoteTabTitle = false
            editorRecoveryState = .idle
            noteOutline = []
            activeNoteRailID = nil
        }
        .onChange(of: paneState.focusedPane) { _, pane in
            if pane != .notes {
                store.noteEditingSession.requestSnapshot()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stable-document-slot-reader")
        .accessibilityLabel(Text("notes reader pane"))
    }

    private var hasNoteContent: Bool {
        store.activeNoteItem != nil || store.blankNoteDraftMaterialID != nil
    }

    @ViewBuilder
    private var noteHeader: some View {
        if let draft = store.notebookCreationDraft {
            notebookCreationPanel(draft: draft)
            .weibeiPaneHeaderChrome(appearanceMode: store.appearanceMode)
            .modifier(PaneHeaderReorderModifier(role: reorderRole))
            .transition(.asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            ))
        } else {
            WeiBeiPaneHeader(
                title: store.ui("笔记", "Notes"),
                latinMark: store.interfaceLanguage == .chinese ? "NOTE" : nil,
                subtitle: noteHeaderSubtitle,
                appearanceMode: store.appearanceMode,
                reorderRole: reorderRole
            ) {
                NoteSaveStatusLabel(session: store.noteEditingSession)
                typewriterButton
                notePDFExportButton
                ContextualContentListButton(kind: .note)
                ExcerptBookButton()
                newNoteControl
            }
            .transition(.asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            ))
        }
    }

    private var floatingNoteHeader: some View {
        ZStack(alignment: .top) {
            ImmersiveHoverTitleView(
                mark: "NOTE",
                title: noteHeaderSubtitle,
                appearanceMode: store.appearanceMode,
                isPinned: store.notebookCreationDraft != nil,
                reorderRole: reorderRole,
                titleRename: noteTabRename
            ) {
                NoteSaveStatusLabel(session: store.noteEditingSession)
                typewriterButton
                notePDFExportButton
                ContextualContentListButton(kind: .note)
                ExcerptBookButton()
                newNoteControl
            }

            if let draft = store.notebookCreationDraft {
                notebookCreationPanel(draft: draft)
                    .padding(.horizontal, 10)
                    .frame(width: 420, height: 34)
                    .padding(.top, 42)
                    .transition(WeiBeiTransition.floating)
            }
        }
    }

    @ViewBuilder
    private var notePDFExportButton: some View {
        if let itemID = store.activeNoteItemID {
            let label = store.ui("导出 PDF…", "Export PDF…")
            Button {
                store.notePDFExportRequest = NotePDFExportRequest(itemID: itemID)
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(WeiBeiIconButtonStyle(size: 24))
            .accessibilityLabel(label)
            .accessibilityIdentifier("note-pdf-open")
            .help(label)
        }
    }

    private var typewriterButton: some View {
        let actionLabel = notesTypewriterMode
            ? store.ui("关闭打字机模式", "Turn Off Typewriter Mode")
            : store.ui("开启打字机模式", "Turn On Typewriter Mode")
        return Button {
            notesTypewriterMode.toggle()
        } label: {
            Image(systemName: "keyboard")
        }
        .buttonStyle(WeiBeiIconButtonStyle(active: notesTypewriterMode, size: 24))
        .accessibilityLabel(Text(actionLabel))
        .accessibilityValue(Text(notesTypewriterMode ? store.ui("开启", "On") : store.ui("关闭", "Off")))
        .accessibilityIdentifier("notes-typewriter-toggle")
        .help(actionLabel)
    }

    private func notebookCreationPanel(draft: NotebookCreationDraft) -> some View {
        NotebookCreationPanel(
            draft: draft,
            title: Binding(
                get: { store.notebookCreationDraft?.title ?? "" },
                set: { store.notebookCreationDraft?.title = $0 }
            ),
            confirm: {
                withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
                    store.confirmNotebookNoteCreation()
                }
            },
            cancel: {
                withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
                    store.cancelNotebookNoteCreation()
                }
            }
        )
    }

    @ViewBuilder
    private var newNoteControl: some View {
        if store.hasSelectedMaterial {
            Menu {
                Button(store.ui("空白课程笔记", "Blank Course Note")) {
                    withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
                        store.promptCreateBlankNotebookNote()
                    }
                }
                Button(store.ui("当前文稿笔记", "Note for this document")) {
                    withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
                        store.promptCreateNotebookNoteFromCurrentMaterial()
                    }
                }
            } label: {
                Image(systemName: "doc.badge.plus")
            }
            .buttonStyle(WeiBeiIconButtonStyle(size: 24))
            .accessibilityLabel(Text(store.ui("新建课程笔记", "New Course Note")))
            .help(store.ui("新建空白笔记或当前文稿笔记", "Create a blank note or a note for this document"))
        } else {
            Button {
                withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
                    store.promptCreateBlankNotebookNote()
                }
            } label: {
                Image(systemName: "doc.badge.plus")
            }
            .buttonStyle(WeiBeiIconButtonStyle(size: 24))
            .accessibilityLabel(Text(store.ui("新建空白课程笔记", "New Blank Course Note")))
            .help(store.ui("新建空白课程笔记", "Create a blank course note"))
        }
    }

    /// 浮动 tab 的笔记名支持行内重命名；自定义名持久化在笔记条目上，清空即恢复自动跟随。
    private var noteTabRename: HoverTitleRename? {
        guard let noteID = store.activeNoteItem?.id else { return nil }
        return HoverTitleRename(
            draft: $noteTabTitleDraft,
            isEditing: editingNoteTabTitle,
            hint: store.ui("点击重命名显示名；清空后恢复自动跟随", "Click to rename the tab title; clear it to resume auto-follow"),
            begin: {
                // 预填解析后的当前显示名（自定义名 / title / 正文回退），从现有名字开始编辑。
                noteTabTitleDraft = store.agentNoteTitle
                withAnimation(WeiBeiMotion.visibility(true)) { editingNoteTabTitle = true }
            },
            commit: {
                // 空白提交 = 清除自定义名，恢复自动跟随 title / 正文。
                store.setNoteCustomDisplayTitle(noteTabTitleDraft, for: noteID)
                withAnimation(WeiBeiMotion.visibility(false)) { editingNoteTabTitle = false }
            },
            cancel: {
                withAnimation(WeiBeiMotion.visibility(false)) { editingNoteTabTitle = false }
            }
        )
    }

    private var noteHeaderSubtitle: String {
        store.agentNoteTitle
    }

    @ViewBuilder
    private var noteBody: some View {
        if store.activeNoteItem == nil
            && store.blankNoteDraftMaterialID == nil {
            ContextualContentPicker(kind: .note)
        } else {
            if store.activeNoteIsLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(Text(store.ui("正在载入笔记", "Loading note")))
            } else {
                // 笔记固定为所见即所得（rich）写作，源码 / 对照模式入口已全部移除。
                if editorRecoveryState == .stopped {
                    editorRecoveryFailure
                } else {
                    richEditor
                }
            }
        }
    }

    private var editorRecoveryFailure: some View {
        VStack(spacing: 12) {
            Text(store.ui(
                "编辑器连续恢复失败，已停止自动重建。恢复草稿仍保留，可手动重试。",
                "The editor repeatedly failed to recover, so automatic rebuilding stopped. The recovery draft is preserved; retry manually."
            ))
                .weiBeiText(13, weight: .medium)
                .foregroundStyle(WeiBeiTheme.ink)
                .multilineTextAlignment(.center)
            Button(store.ui("重试编辑器", "Retry Editor")) {
                editorRecoveryState.retryManually()
                editorRecoveryGeneration &+= 1
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noteRailItems: [ContentRailItem] {
        noteOutline.map { heading in
            return ContentRailItem(
                id: heading.id,
                position: CGFloat(heading.position),
                level: max(heading.level - 1, 0),
                title: heading.title,
                excerpt: "",
                metadata: store.ui(
                    "第 \(heading.index + 1) / \(noteOutline.count) 节 · H\(heading.level)",
                    "Section \(heading.index + 1) / \(noteOutline.count) · H\(heading.level)"
                )
            )
        }
    }

    private func activateNoteRailItem(_ item: ContentRailItem, railOnly: Bool) {
        guard let index = Int(item.id.replacingOccurrences(of: "note-heading-", with: "")) else { return }
        activeNoteRailID = item.id
        let navigate = {
            store.noteEditorCommand = NoteEditorCommand(kind: .scrollToHeading, markdown: String(index))
        }
        if railOnly {
            store.requestPaneExpansion(.notes, onCompleted: navigate)
        } else {
            navigate()
        }
    }

    private var richEditor: some View {
        let recoveryGeneration = editorRecoveryGeneration
        return RichMarkdownEditorView(documentID: store.activeNoteEditorDocumentID, markdown: store.noteText, command: Binding(get: {
            store.noteEditorCommand
        }, set: { value in
            store.noteEditorCommand = value
        }),
        editingSession: store.noteEditingSession,
        isEditable: true,
        isFocused: paneState.focusedPane == .notes,
        focusRequest: paneState.focusRequest,
        markdownBaseURL: store.currentMarkdownBaseURL,
        attachmentDirectory: store.currentAttachmentDirectory,
        searchQuery: store.noteSearch,
        searchRequest: store.noteSearchRequest,
        appearanceMode: store.appearanceMode,
        interfaceLanguage: store.interfaceLanguage,
        hidesHostedDocument: store.notePickerPresented,
        onSelectionChange: { text, anchor in
            store.updateSelection(text, source: .note, anchor: anchor)
        }, onSelectionFormattingChange: { formatting in
            store.interaction.noteSelectionFormatting = formatting
        }, onLinkEditorRequest: {
            store.interaction.noteLinkEditorRequest &+= 1
        }, onAskAgentWithSelection: { text, anchor in
            store.noteEditingSession.requestSnapshot()
            store.updateSelection(text, source: .note, anchor: anchor)
            store.askSelection()
        }, onActiveHeadingChange: { index in
            activeNoteRailID = index.map { "note-heading-\($0)" }
        }, onOutlineChange: { items in
            noteOutline = items
        }, onWikiLink: { title in
            store.openOrCreateWikiNote(title: title)
        }, onSourceReference: { reference in
            store.openSourceReference(reference)
        }, onRenderReady: {
            guard recoveryGeneration == editorRecoveryGeneration else { return }
            editorRecoveryState.renderBecameReady()
        }, onRenderFailure: {
            guard recoveryGeneration == editorRecoveryGeneration else { return }
            store.noteEditingSession.invalidateBridgeGeneration()
            Task { await store.reconcileActiveNoteEditorWithBackingFile() }
            if editorRecoveryState.renderFailed() {
                editorRecoveryGeneration &+= 1
            }
        }, onContentCommandPending: { documentID, command in
            store.noteEditorContentCommandPending(command, documentID: documentID)
        }, onContentCommandApplied: { documentID, command in
            store.noteEditorContentCommandApplied(command, documentID: documentID)
        }, onCommandRejected: { documentID, command in
            store.noteEditorCommandRejected(command, documentID: documentID)
        }, onSearchResult: { query, found in
            if query == store.noteSearch { store.noteSearchFound = found }
        })
#if targetEnvironment(macCatalyst)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
#endif
        .id("\(store.activeNoteEditorDocumentID):\(editorRecoveryGeneration)")
        .background(WeiBeiTheme.paper)
    }

}

struct NoteConflictComparisonView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var resolving = false
    @State private var resolutionTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.ui("选择要保留的正文", "Choose the text to keep")).weiBeiText(18, weight: .semibold)
            Text(store.ui("两份正文都可以选中复制。确认后，另一份会保留在备份中。", "You can select and copy both versions. The other version is backed up before applying your choice."))
                .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
            if let conflict = store.noteEditorRecoveryConflict {
                HStack(alignment: .top, spacing: 16) {
                    version(store.ui("磁盘中的正文", "Text on disk"), markdown: conflict.diskMarkdown, useDisk: true)
                    version(store.ui("魏碑中未写入的正文", "Unsaved text in WeiBei"), markdown: conflict.checkpoint.markdown, useDisk: false)
                }
            }
            if let error = store.importantOperationError {
                Text(error).weiBeiText(12).foregroundStyle(WeiBeiTheme.failure)
            }
            HStack {
                Spacer()
                Button(store.ui("暂不处理", "Decide later")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(resolving)
            }
        }
        .padding(24)
        .frame(minWidth: 620, idealWidth: 820, minHeight: 420, idealHeight: 580)
        .background(WeiBeiTheme.paper)
        .foregroundStyle(WeiBeiTheme.ink)
        .preferredColorScheme(store.appearanceMode.colorScheme)
        .modifier(UserOperationRiskPresenter(choices: store.userOperationRisks, context: .noteConflict))
        .onDisappear { resolutionTask?.cancel() }
    }

    private func version(_ title: String, markdown: String, useDisk: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).weiBeiText(13, weight: .semibold)
            ScrollView {
                Text(markdown.isEmpty ? store.ui("（空白正文）", "(Empty text)") : markdown)
                    .weiBeiText(13)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WeiBeiTheme.paperRaised)
            Button(store.ui("保留这份", "Keep this version")) {
                resolving = true
                resolutionTask = Task {
                    await store.resolveNoteEditorRecoveryConflict(useDisk: useDisk)
                    resolving = false
                    if store.noteEditorRecoveryConflict == nil { dismiss() }
                }
            }.disabled(resolving)
        }.frame(maxWidth: .infinity)
    }
}

enum EditorRecoveryState: Equatable {
    case idle
    case rebuilding
    case stopped

    mutating func renderFailed() -> Bool {
        guard self == .idle else {
            self = .stopped
            return false
        }
        self = .rebuilding
        return true
    }

    mutating func renderBecameReady() {
        guard self != .stopped else { return }
        self = .idle
    }

    mutating func retryManually() {
        self = .idle
    }
}

private struct NoteSaveStatusLabel: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var session: NoteEditingSession

    var body: some View {
        if let title {
            Text(title)
                .weiBeiText(10.5, weight: .medium)
                .foregroundStyle(WeiBeiTheme.failure)
                .lineLimit(1)
                .accessibilityLabel(Text(title))
        }
    }

    private var title: String? {
        let status = store.activeNoteSaveStatus
        guard status.showsStatusLabel else { return nil }
        return status == .failed
            ? store.ui("保存失败", "Save Failed")
            : store.ui("外部修改", "Modified Externally")
    }
}

private struct NotebookCreationPanel: View {
    @EnvironmentObject private var store: WorkspaceStore
    var draft: NotebookCreationDraft
    @Binding var title: String
    var confirm: () -> Void
    var cancel: () -> Void
    @FocusState private var focused: Bool
    @State private var hoveredConfirm = false
    @State private var hoveredCancel = false

    private var canCreate: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 9) {
            Text(draft.kind == .blank ? store.ui("新建笔记", "New Note") : store.ui("资料笔记", "Material Note"))
                .weiBeiText(12, weight: .semibold)
                .foregroundStyle(WeiBeiTheme.accent.opacity(0.86))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            TextField(
                "",
                text: $title,
                prompt: Text(store.ui("笔记名", "Note title"))
                    .foregroundStyle(WeiBeiTheme.placeholderInk)
            )
            .textFieldStyle(.plain)
            .weiBeiText(15, weight: .medium)
            .foregroundColor(WeiBeiTheme.ink)
            .focused($focused)
            .onSubmit(confirm)
            .frame(maxWidth: .infinity)
            .frame(height: 24)

            Button(action: confirm) {
                Image(systemName: "checkmark")
            }
            .buttonStyle(.plain)
            .weiBeiText(15, weight: .semibold)
            .foregroundStyle(confirmColor)
            .frame(width: 28, height: 26)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(confirmBackground)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(confirmBorder, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .scaleEffect(hoveredConfirm && canCreate ? 1.04 : 1)
            .opacity(canCreate ? 1 : 0.42)
            .disabled(!canCreate)
            .keyboardShortcut(.defaultAction)
            .onHover { hovering in
                withAnimation(WeiBeiMotion.hover) {
                    hoveredConfirm = hovering
                }
            }
            .accessibilityLabel(Text(store.ui("创建笔记", "Create Note")))
            .help(store.ui("创建笔记", "Create Note"))

            Button(action: cancel) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .weiBeiText(15, weight: .semibold)
            .foregroundStyle(cancelColor)
            .frame(width: 28, height: 26)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(cancelBackground)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(cancelBorder, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .scaleEffect(hoveredCancel ? 1.04 : 1)
            .onHover { hovering in
                withAnimation(WeiBeiMotion.hover) {
                    hoveredCancel = hovering
                }
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(Text(store.ui("取消", "Cancel")))
            .help(store.ui("取消新建笔记", "Cancel note creation"))
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(WeiBeiTheme.paperInset.opacity(0.24))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(WeiBeiTheme.hairline.opacity(0.34), lineWidth: 1)
        }
        .weiBeiOnExitCommand(perform: cancel)
        .onAppear {
            focused = true
        }
    }

    private var confirmColor: Color {
        guard canCreate else { return WeiBeiTheme.tertiaryInk }
        return hoveredConfirm ? WeiBeiTheme.onAccent : WeiBeiTheme.secondaryInk
    }

    private var confirmBackground: Color {
        guard canCreate, hoveredConfirm else { return Color.clear }
        return WeiBeiTheme.accent.opacity(0.88)
    }

    private var confirmBorder: Color {
        guard canCreate, hoveredConfirm else { return Color.clear }
        return WeiBeiTheme.accent.opacity(0.48)
    }

    private var cancelColor: Color {
        hoveredCancel ? WeiBeiTheme.accent.opacity(0.72) : WeiBeiTheme.secondaryInk
    }

    private var cancelBackground: Color {
        hoveredCancel ? WeiBeiTheme.accentSoft.opacity(0.68) : Color.clear
    }

    private var cancelBorder: Color {
        hoveredCancel ? WeiBeiTheme.accent.opacity(0.22) : Color.clear
    }
}

struct MarkdownPreviewView: View {
    var markdown: String
    var markdownBaseURL: URL?
    var appearanceMode: WeiBeiAppearanceMode = .paper
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese
    var compact = false
    var fitsContentHeight = true
    /// When true, lock height after the first stable measure so chat LazyVStack
    /// does not thrash on ResizeObserver jitter (hang-proof for agent turns).
    var freezeHeightAfterMeasure = false
    /// A finalized streaming snapshot remains live through its delayed font,
    /// formula and image measurements before offscreen height freezing resumes.
    var allowsHeightFreeze = true
    /// Seed from a session cache so recycled rows do not collapse then grow.
    var seedContentHeight: CGFloat? = nil
    /// Exact point-rounded layout width kept for diagnostics only. Unfreeze uses
    /// the 24pt bucket — 1pt key changes caused scrollbar/layout jitter to
    /// unfreeze every KaTeX row and spin sizeThatFits at 100% CPU (sample 662).
    var layoutWidthKey: Int = 0
    var isChatWideTypography = false
    /// Streaming prefix mode: markdown grows append-only, so keep the current
    /// frame height until the next real measurement instead of collapsing to
    /// the 44pt loading height on every append (which strobed the chat).
    var preservesHeightAcrossMarkdownChanges = false
    /// Pass-through to Milkdown's cumulative document-diff streaming session.
    var streamsMarkdownUpdates = false
    var onWikiLink: (String) -> Void = { _ in }
    var onSourceReference: (String) -> Void = { _ in }
    var onRenderReady: () -> Void = {}
    var onFinalizedSnapshotReady: (CGFloat) -> Void = { _ in }
    var onRenderFailure: () -> Void = {}
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var onContentHeightChange: () -> Void = {}
    private static let compactPreviewLoadingHeight: CGFloat = 44
    private static let compactPreviewMaximumHeight: CGFloat = 20_000

    static func resolvedContentHeight(
        current: CGFloat,
        proposed: CGFloat,
        preservesCurrentFloor: Bool
    ) -> CGFloat {
        preservesCurrentFloor ? max(current, proposed) : proposed
    }

    var onMeasuredHeight: (CGFloat) -> Void = { _ in }
    @State private var command: NoteEditorCommand?
    @State private var contentHeight: CGFloat = Self.compactPreviewLoadingHeight
    @State private var heightFrozen = false
    @State private var acceptedMeasureCount = 0
    @State private var maxObservedMeasuredHeight: CGFloat = 0
    @State private var hasAcceptedStreamingHeight = false
    /// Post-completion height floor: once this row has shown streamed text, a
    /// later shrink (caret row unwrap, tail blank settling after finalize)
    /// never re-anchors the reader. Width-bucket and typography resets clear it.
    @State private var everStreamedHeight = false
    @State private var preservesFinalizedHeightFloor = false
    @State private var finalizedStreamingMarkdown: String?
    @State private var lastLayoutWidthKey = 0
    @State private var lastChatWideTypography = false

    var body: some View {
        RichMarkdownEditorView(
            markdown: markdown,
            command: $command,
            isEditable: false,
            markdownBaseURL: markdownBaseURL,
            appearanceMode: appearanceMode,
            interfaceLanguage: interfaceLanguage,
            isCompactPreview: compact,
            isChatWideTypography: isChatWideTypography,
            streamsMarkdownUpdates: streamsMarkdownUpdates,
            onSelectionChange: onSelectionChange,
            onAskAgentWithSelection: onSelectionChange,
            onContentHeightChange: { height in
                guard compact && fitsContentHeight else {
                    WeiBeiPerf.event(
                        "webview.markdown_height_ignored",
                        extra: "reason=surface"
                    )
                    return
                }
                guard height.isFinite,
                      height > 0,
                      height <= Self.compactPreviewMaximumHeight else {
                    WeiBeiPerf.event(
                        "webview.markdown_height_ignored",
                        extra: "reason=invalid"
                    )
                    return
                }
                let measuredHeight = ceil(height)
                let nextFrameHeight = max(measuredHeight, Self.compactPreviewLoadingHeight)
                if streamsMarkdownUpdates {
                    hasAcceptedStreamingHeight = true
                    everStreamedHeight = true
                }
                // Mid-stream markdown converges downward too: loose paragraphs
                // become tight lists once markers arrive, trailing blanks collapse,
                // withheld formulas land as blocks. Accepting the shrink yanks a
                // bottom-anchored reader upward mid-stream; real convergence is
                // settled by the finalized receipt and the width-bucket resets.
                // everStreamedHeight extends the floor past completion: the caret
                // decoration row unwraps and tail blanks settle up to ~600ms
                // AFTER the finalized receipt, when the floor flags above have
                // already been cleared by markdown-changed bookkeeping.
                if preservesFinalizedHeightFloor || streamsMarkdownUpdates || everStreamedHeight,
                   nextFrameHeight < contentHeight {
                    WeiBeiPerf.event(
                        "webview.markdown_height_ignored",
                        extra: preservesFinalizedHeightFloor
                            ? "reason=finalized-floor"
                            : (streamsMarkdownUpdates ? "reason=streaming-floor" : "reason=poststream-floor")
                    )
                    onMeasuredHeight(contentHeight)
                    return
                }
                if freezeHeightAfterMeasure, heightFrozen {
                    // Keep rejecting recycled-row shrink and jitter, but accept
                    // real late growth from Mermaid, formulas, fonts or images.
                    if allowsHeightFreeze || nextFrameHeight < contentHeight + 2 {
                        // Report the height the row actually keeps, not a measurement
                        // produced while its pane is being clipped toward zero width.
                        // Caching the ignored narrow-width height created giant blank
                        // regions when the conversation pane was opened again.
                        onMeasuredHeight(contentHeight)
                        WeiBeiPerf.event(
                            "webview.markdown_height_ignored",
                            extra: "reason=frozen"
                        )
                        return
                    }
                }
                // Ignored measurements can come from the pane's clipped animation
                // width. Never let them poison the later stability backstop.
                maxObservedMeasuredHeight = max(maxObservedMeasuredHeight, nextFrameHeight)
                // This callback only receives a real JS measurement. Keep its
                // success separate from the 44pt minimum SwiftUI frame so a
                // legitimate short quote/list can reveal and freeze too.
                onMeasuredHeight(measuredHeight)
                // Ignore sub-pixel ResizeObserver jitter once we have a real measure.
                if contentHeight >= Self.compactPreviewLoadingHeight,
                   abs(contentHeight - nextFrameHeight) < 2 {
                    if freezeHeightAfterMeasure, allowsHeightFreeze {
                        heightFrozen = true
                    }
                    WeiBeiPerf.event(
                        "webview.markdown_height_ignored",
                        extra: "reason=jitter"
                    )
                    return
                }
                // Instant apply: an eased frame lags the WebView content for the
                // animation's duration and .clipped() cuts the last wrapped
                // line mid-flight. Growth now arrives in streaming-sized steps
                // (the web side types the completion tail out), so there is no
                // large snap left to smooth.
                contentHeight = nextFrameHeight
                // Do NOT freeze on a fresh accept: KaTeX displayMode re-layout
                // and font loading can still grow the content. Freeze happens
                // in the jitter branch above once two consecutive measures
                // agree (<2pt). The storm backstop below is deliberately loose
                // AND freezes at the MAX height ever observed — freezing at a
                // partial-layout height clipped long answers mid-line
                // (user report 2026-08-01 23:46).
                acceptedMeasureCount += 1
                if freezeHeightAfterMeasure,
                   allowsHeightFreeze,
                   acceptedMeasureCount >= 12 {
                    contentHeight = max(nextFrameHeight, maxObservedMeasuredHeight)
                    heightFrozen = true
                }
                WeiBeiPerf.event(
                    "webview.markdown_height_accepted"
                )
                onContentHeightChange()
            },
            onWikiLink: onWikiLink,
            onSourceReference: onSourceReference,
            onRenderReady: onRenderReady,
            onFinalizedRenderReady: { height in
                guard compact && fitsContentHeight,
                      height.isFinite,
                      height > 0,
                      height <= Self.compactPreviewMaximumHeight else { return }
                let measuredHeight = ceil(height)
                let nextFrameHeight = max(
                    measuredHeight,
                    Self.compactPreviewLoadingHeight
                )
                preservesFinalizedHeightFloor = preservesHeightAcrossMarkdownChanges
                    && hasAcceptedStreamingHeight
                let settledHeight = Self.resolvedContentHeight(
                    current: contentHeight,
                    proposed: nextFrameHeight,
                    preservesCurrentFloor: preservesFinalizedHeightFloor
                )
                let didChangeHeight = settledHeight != contentHeight
                heightFrozen = false
                acceptedMeasureCount = 0
                contentHeight = settledHeight
                maxObservedMeasuredHeight = settledHeight
                onMeasuredHeight(measuredHeight)
                if didChangeHeight {
                    onContentHeightChange()
                }
                onFinalizedSnapshotReady(settledHeight)
            },
            onRenderFailure: onRenderFailure
        )
        .background(compact ? Color.clear : WeiBeiTheme.paper)
        .frame(height: compact && fitsContentHeight ? max(contentHeight, Self.compactPreviewLoadingHeight) : nil)
        .onAppear {
            lastLayoutWidthKey = layoutWidthKey
            lastChatWideTypography = isChatWideTypography
            if let seed = seedContentHeight, seed.isFinite, seed > 0 {
                contentHeight = max(ceil(seed), Self.compactPreviewLoadingHeight)
                // Keep frozen across LazyVStack recycle. Unfreezing here forced
                // every chat KaTeX row to remasure while scrolling (build 663).
                if freezeHeightAfterMeasure {
                    heightFrozen = true
                    return
                }
            }
            heightFrozen = false
        }
        .onChange(of: layoutWidthKey) { _, widthKey in
            guard widthKey != lastLayoutWidthKey else { return }
            // Only unfreeze across coarse width buckets. Sub-bucket jitter from
            // scrollbar / split remasure must not restart every chat WKWebView.
            let previousBucket = AgentFinalizedMarkdownHeightCache.widthBucket(
                CGFloat(lastLayoutWidthKey)
            )
            let nextBucket = AgentFinalizedMarkdownHeightCache.widthBucket(
                CGFloat(widthKey)
            )
            lastLayoutWidthKey = widthKey
            guard previousBucket != nextBucket else { return }
            hasAcceptedStreamingHeight = false
            everStreamedHeight = false
            preservesFinalizedHeightFloor = false
            finalizedStreamingMarkdown = nil
            heightFrozen = false
            acceptedMeasureCount = 0
            maxObservedMeasuredHeight = 0
        }
        .onChange(of: isChatWideTypography) { _, wideTypography in
            guard wideTypography != lastChatWideTypography else { return }
            lastChatWideTypography = wideTypography
            hasAcceptedStreamingHeight = false
            everStreamedHeight = false
            preservesFinalizedHeightFloor = false
            finalizedStreamingMarkdown = nil
            heightFrozen = false
            acceptedMeasureCount = 0
            maxObservedMeasuredHeight = 0
        }
        .onChange(of: markdown) { _, nextMarkdown in
            guard compact && fitsContentHeight else { return }
            if !streamsMarkdownUpdates {
                if hasAcceptedStreamingHeight,
                   finalizedStreamingMarkdown == nil {
                    finalizedStreamingMarkdown = nextMarkdown
                    preservesFinalizedHeightFloor = preservesHeightAcrossMarkdownChanges
                } else if finalizedStreamingMarkdown != nextMarkdown {
                    hasAcceptedStreamingHeight = false
                    preservesFinalizedHeightFloor = false
                    finalizedStreamingMarkdown = nil
                }
            }
            heightFrozen = false
            acceptedMeasureCount = 0
            maxObservedMeasuredHeight = 0
            if preservesHeightAcrossMarkdownChanges { return }
            contentHeight = Self.compactPreviewLoadingHeight
            onContentHeightChange()
        }
        .onChange(of: streamsMarkdownUpdates) { wasStreaming, isStreaming in
            if isStreaming {
                hasAcceptedStreamingHeight = false
                preservesFinalizedHeightFloor = false
                finalizedStreamingMarkdown = nil
            } else if wasStreaming, hasAcceptedStreamingHeight {
                finalizedStreamingMarkdown = markdown
                preservesFinalizedHeightFloor = preservesHeightAcrossMarkdownChanges
            }
        }
    }
}

private struct AgentRailTurn {
    var id: UUID
    var startMessageID: UUID
    var startIndex: Int
    var question: String
    var answer: String
}

/// Caches rail derivations keyed on what they read: message identities, the
/// newest message's text and state (streaming appends), and the language.
private final class AgentRailMemo {
    private struct Key: Equatable {
        let ids: [UUID]
        let lastTextLength: Int
        let lastState: AgentReplyCompletionState?
        let language: WeiBeiInterfaceLanguage
    }
    private var key: Key?
    private var cachedTurns: [AgentRailTurn]?
    private var cachedItems: [ContentRailItem]?
    private var cachedStartIDs: Set<UUID>?

    private func refresh(_ messages: [AgentMessage], language: WeiBeiInterfaceLanguage) {
        let next = Key(ids: messages.map(\.id), lastTextLength: messages.last?.text.utf8.count ?? 0,
                       lastState: messages.last?.completionState, language: language)
        guard next != key else { return }
        key = next; cachedTurns = nil; cachedItems = nil; cachedStartIDs = nil
    }
    func turns(for messages: [AgentMessage], language: WeiBeiInterfaceLanguage, compute: () -> [AgentRailTurn]) -> [AgentRailTurn] {
        refresh(messages, language: language)
        if let cachedTurns { return cachedTurns }
        let value = compute(); cachedTurns = value; return value
    }
    func items(for messages: [AgentMessage], language: WeiBeiInterfaceLanguage, compute: () -> [ContentRailItem]) -> [ContentRailItem] {
        refresh(messages, language: language)
        if let cachedItems { return cachedItems }
        let value = compute(); cachedItems = value; return value
    }
    func startIDs(for messages: [AgentMessage], language: WeiBeiInterfaceLanguage, compute: () -> Set<UUID>) -> Set<UUID> {
        refresh(messages, language: language)
        if let cachedStartIDs { return cachedStartIDs }
        let value = compute(); cachedStartIDs = value; return value
    }
}

/// Keeps the last frame-level probe value without publishing it through SwiftUI state.
/// The real parent proposal lays out visible content; sampled width settles render caches.
private final class AgentPaneWidthRelay {
    var pendingWidth: CGFloat?
    var structureTransitionActive = false
    var dividerDragActive = false

    var isActive: Bool {
        structureTransitionActive || dividerDragActive
    }
}

/// Standard chat column metrics — one centered axis shared by messages and composer.
/// A conversation that fills the workspace uses the wide column.
///
/// Critical: content width must always fit the measured pane. Never invent a floor larger
/// than `availableWidth`, or multi-pane text centers as if the strip were full-window wide.
enum AgentChatLayoutMetrics {
    /// ChatGPT-like fixed comfortable column in every layout: narrow panes fill
    /// outright, wide windows cap at ChatGPT's measured column (~960pt, 65% of a
    /// 1470pt window) — user-calibrated against side-by-side screenshots.
    static let wideMaxWidth: CGFloat = 960
    /// Content columns at least this wide use the wide typography tier.
    static let wideTypographyMinContentWidth: CGFloat = 620
    static let compactSideGutter: CGFloat = 12
    /// Codex-style: modest side margin; column grows/shrinks with the window.
    static let wideSideGutter: CGFloat = 28
    static let composerHeight: CGFloat = 44
    static let composerFontSize: CGFloat = 15
    static let floatingBodyFontSize: CGFloat = 11
    static let floatingUserFontSize: CGFloat = 12

    static func contentWidth(availableWidth: CGFloat, wide: Bool) -> CGFloat {
        let gutter = (wide ? wideSideGutter : compactSideGutter) * 2
        let usable = max(availableWidth - gutter, 1)
        // Fill narrow panes and cap the column in wide windows.
        return min(usable, wideMaxWidth)
    }
}

struct AgentPaneView: View {
    @Environment(\.weiBeiTextScale) private var textScale
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var showsPaneHeader = true
    var reorderRole: WorkspacePaneRole? = nil
    @FocusState private var draftFocused: Bool
    @State private var composerFocusTrigger = 0
    @State private var activeAgentRailID: String?
    @State private var agentFollowsLatest = true
    @State private var sessionPendingDeletion: StudySession?
    @State private var sessionRenameDraft = ""
    @State private var isRenamingSession = false
    /// Settled pane width for renderer caches. 0 until first real measurement.
    @State private var measuredPaneWidth: CGFloat = 0
    @State private var paneWidthRelay = AgentPaneWidthRelay()
    /// Structural pane show/hide animates the AppKit slot every frame. Visible
    /// finalized Markdown follows the live column; offscreen web views hold one
    /// width and settle once at the destination instead of all reflowing per frame.
    @State private var heldPaneLayoutWidth: CGFloat?
    @State private var isPaneWidthMotionActive = false
    @State private var lastReadablePaneWidth: CGFloat = 360
    @State private var paneStructureTransitionSequence = 0
    /// Driven by the AppKit scroll probe — true when the viewport sits well
    /// above the newest message, revealing the jump-to-latest pill.
    @State private var showsJumpToLatest = false
    /// History grows one page at a time; measured distant rows may release their views.
    @State private var agentVisibleMessageLimit = AgentPaneView.agentHistoryPageSize
    @State private var isRevealingEarlierAgentHistory = false
    @State private var isAgentHistoryRevealButtonHovered = false
    /// Turn-start rows report reading-line crossings here at scroll rate. A
    /// reference type on purpose: per-event dictionary writes must not publish
    /// SwiftUI state; only the derived activeAgentRailID write renders.
    @State private var turnReadingPositions = AgentTurnReadingPositionModel()
    /// Rail turns derive from every message with a regex per turn. The pane body
    /// runs on every divider frame; the derivation runs only when messages change.
    @State private var railMemo = AgentRailMemo()
    /// Far-row IDs represented by their measured row heights. Empty unless the
    /// unload flag is on; published only when the set changes, not per scroll pixel.
    @State private var offscreenPlaceholderIDs: Set<UUID> = []

    private static let agentHistoryPageSize = AgentHistoryRevealPolicy.pageSize
    private static let paneStructureTransitionDuration = WeiBeiMotion.layoutDuration

    private let agentBottomAnchorID = "agentConversationBottom"

    private var hiddenAgentHistoryCount: Int {
        max(store.messages.count - agentVisibleMessageLimit, 0)
    }

    private var visibleAgentMessages: ArraySlice<AgentMessage> {
        store.messages.suffix(max(agentVisibleMessageLimit, 0))
    }

    private var usesWideChatLayout: Bool {
        !paneState.showReader && !paneState.showNotes
    }

    /// Semantic renderer width; the GeometryReader proposal owns visible layout.
    /// Hidden resident hosts retain their last readable width for the next open.
    private var agentPaneWidth: CGFloat {
        if measuredPaneWidth > ContentRailMetrics.railOnlyThreshold {
            return measuredPaneWidth
        }
        return usesWideChatLayout ? 1100 : lastReadablePaneWidth
    }

    var body: some View {
        let wide = usesWideChatLayout
        let showsContentRail = !wide
        let railItems = showsContentRail ? agentRailItems : []
        // One O(n) set per render — row backgrounds only do Set.contains.
        let railTurnStartMessageIDs = showsContentRail ? agentRailTurnStartMessageIDs : []
        // The native split host changes this proposal on every divider frame.
        // Read it locally so visible content and the rail follow continuously;
        // never publish those frame-level values into the eager message tree.
        GeometryReader { paneGeometry in
            let liveAvailableWidth = max(paneGeometry.size.width, 1)
            let railOnly = ContentRailMetrics.isRailOnly(
                availableWidth: liveAvailableWidth,
                allowed: !wide
            )
            let contentWidth = AgentChatLayoutMetrics.contentWidth(
                availableWidth: liveAvailableWidth,
                wide: wide
            )
            let markdownContentWidth = AgentChatLayoutMetrics.contentWidth(
                availableWidth: heldPaneLayoutWidth ?? agentPaneWidth,
                wide: wide
            )
#if targetEnvironment(macCatalyst)
            // Crossing the tier threshold restyles every message. During a divider
            // drag the tier follows the held width and settles once with it.
            let typographyWidth = isPaneWidthMotionActive ? markdownContentWidth : contentWidth
#else
            let typographyWidth = contentWidth
#endif
            let comfy = wide
                || typographyWidth >= AgentChatLayoutMetrics.wideTypographyMinContentWidth
            let composerHeight = AgentChatLayoutMetrics.composerHeight
            let headerHeight: CGFloat = showsPaneHeader
                ? (liveAvailableWidth < 420 ? 44 : 54)
                : 0

            ScrollViewReader { proxy in
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        if showsPaneHeader {
                            WeiBeiPaneHeader(
                                title: store.ui("对话", "Chat"),
                                latinMark: store.interfaceLanguage == .chinese ? "CHAT" : nil,
                                subtitle: store.agentConversationSubtitle,
                                appearanceMode: store.appearanceMode,
                                reorderRole: reorderRole,
                                availableWidth: liveAvailableWidth
                            ) {
                                sessionMenu
                            }
                        }

#if targetEnvironment(macCatalyst)
                        CatalystConversationView(wideTypography: comfy,
                            bodyWidth: railOnly ? markdownContentWidth : contentWidth,
                            onFocusComposer: { composerFocusTrigger &+= 1 },
                            onReadingMessage: updateAgentRailPosition)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .ignoresSafeArea(.container, edges: .top)
#else
                        ScrollView(showsIndicators: true) {
                            // No scrollTargetLayout / scrollPosition / viewport minHeight
                            // feedback — those all thrash sizeThatFits on the chat stack.
                            // Stable native rows; history expands on demand. Only measured
                            // rows well beyond the viewport release their rendering views.
                            VStack(alignment: .leading, spacing: comfy ? 22 : 12) {
                                if hiddenAgentHistoryCount > 0 {
                                    agentHistoryRevealButton(proxy: proxy)
                                        .transition(WeiBeiTransition.message)
                                }
                                ForEach(visibleAgentMessages) { message in
                                    AgentMessageViewportGatedRow(
                                        isPlaceholder: offscreenPlaceholderIDs.contains(message.id),
                                        placeholderHeight: AgentMessageViewportWindow.cachedHeight(
                                            message: message,
                                            layoutWidth: markdownContentWidth,
                                            wideTypography: comfy,
                                            textScale: textScale
                                        )
                                    ) {
                                        agentMessageRow(
                                            message: message,
                                            contentWidth: contentWidth,
                                            wide: wide
                                        )
                                        .background {
                                            GeometryReader { geometry in
                                                Color.clear
                                                    .onAppear { cacheMessageHeight(geometry.size.height, message: message, width: markdownContentWidth, wide: comfy) }
                                                    .onChange(of: geometry.size.height) { _, height in
                                                        cacheMessageHeight(height, message: message, width: markdownContentWidth, wide: comfy)
                                                    }
                                            }
                                        }
                                    }
                                    .background {
                                        if railTurnStartMessageIDs.contains(message.id) {
                                            AgentTurnReadingPositionProbe(messageID: message.id) {
                                                handleTurnReadingPosition(messageID: $0, passed: $1)
                                            }
                                        }
                                    }
                                }
                                if store.isAgentRunningInActiveChat
                                    && !store.hasPersistedGeneratingAgentReply
                                {
                                    agentReadingColumn(
                                        alignment: .leading
                                    ) {
                                        AgentLiveResponse(
                                            streaming: store.agentStreaming,
                                            isChatWideTypography: comfy
                                        )
                                    }
                                    .transition(WeiBeiTransition.message)
                                }
                                Color.clear
                                    .frame(height: agentScrollBottomInset)
                                    .id(agentBottomAnchorID)
                                    .background {
                                        AgentScrollDistanceProbe { metrics in
                                            handleScrollMetrics(metrics, proxy: proxy)
                                        }
                                    }
                            }
                            .padding(.horizontal, wide ? 8 : 10)
                            .padding(.vertical, wide ? 14 : 10)
                            .environment(\.agentChatLayoutWidth, markdownContentWidth)
                            .padding(.top, store.messages.isEmpty ? 22 : 0)
                            // A held offscreen renderer may be wider than the pane,
                            // but it must never establish the scroll document width.
                            .frame(
                                width: railOnly ? ContentRailMetrics.readableWidth : liveAvailableWidth,
                                alignment: .topLeading
                            )
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .zIndex(0)

#endif

                        agentInputTray(wide: wide)
                            .zIndex(1)
                            .offset(y: initialComposerOffset(
                                paneHeight: paneGeometry.size.height,
                                headerHeight: headerHeight,
                                composerHeight: composerHeight
                            ))
                            .animation(
                                reduceMotion ? nil : WeiBeiMotionTokens.easeInOut.animation(WeiBeiMotionTokens.durationLg),
                                value: paneState.centersInitialAgentComposer
                            )
                            .animation(WeiBeiMotion.layout, value: wide)
                    }
                    .overlay(alignment: .bottom) {
                        if showsJumpToLatest {
                            jumpToLatestButton(proxy: proxy)
                                .padding(.bottom, composerHeight + 34)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    // Once the rail owns the pane, keep the invisible resident chat
                    // at one readable proposal instead of laying WebKit out at 1–38pt.
                    .frame(
                        minWidth: railOnly ? ContentRailMetrics.readableWidth : nil,
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .topLeading
                    )
                    .opacity(railOnly ? 0 : 1)
                    .allowsHitTesting(!railOnly)

                    if showsContentRail {
                        ContentRailView(
                            label: store.ui("对话轨道", "Conversation rail"),
                            items: railItems,
                            activeID: activeAgentRailID ?? railItems.first?.id,
                            appearanceMode: store.appearanceMode,
                            isRailOnly: railOnly,
                            availableWidth: liveAvailableWidth,
                            topInset: railOnly ? 0 : headerHeight,
                            bottomInset: railOnly ? 0 : agentRailBottomInset,
                            onActivate: { activateAgentRailItem($0, railOnly: railOnly, proxy: proxy) },
                            motionPreference: store.motionPreference
                        )
                        .zIndex(4)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if !targetEnvironment(macCatalyst)
                // Catalyst clips at the outer pane's window edge. Clipping here
                // uses the safe-area rectangle and removes the whole toolbar band.
                .clipped()
#endif
                .overlay(alignment: .top) {
                    if showsPaneHeader {
                        LinearGradient(
                            colors: [
                                WeiBeiTheme.glassHighlight.opacity(0.18),
                                .clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 10)
                        .allowsHitTesting(false)
                    } else if !railOnly {
                        // Match notes: floating slip overlay only — no extra clear ZStack.
                        ImmersiveHoverTitleView(
                            mark: "CHAT",
                            title: store.agentConversationSubtitle,
                            appearanceMode: store.appearanceMode,
                            reorderRole: reorderRole
                        ) {
                            sessionMenu
                        }
                    }
                }
                .onChange(of: store.messages.map(\.id)) { oldIDs, newIDs in
                    if oldIDs.isEmpty, !newIDs.isEmpty {
                        paneState.dockInitialAgentComposer()
                    }
                    // Only a true append to this conversation widens the mounted window.
                    // Initial restore used to look like a 0 -> N append and mounted the
                    // entire rich history, defeating paging and stalling pane toggles.
                    if let appendedCount = AgentHistoryRevealPolicy.appendedMessageCount(
                        previousMessageIDs: oldIDs,
                        currentMessageIDs: newIDs
                    ) {
                        agentVisibleMessageLimit += appendedCount
                    } else {
                        agentVisibleMessageLimit = Self.agentHistoryPageSize
                        isRevealingEarlierAgentHistory = false
                    }
                    if showsContentRail, let lastID = store.messages.last?.id {
                        updateAgentRailPosition(for: lastID)
                    }
#if !targetEnvironment(macCatalyst)
                    scrollAgentToBottom(proxy)
#endif
                }
                .onChange(of: store.activeStudySessionID) { _, _ in
                    agentVisibleMessageLimit = Self.agentHistoryPageSize
                    isRevealingEarlierAgentHistory = false
                    turnReadingPositions.passedByMessageID.removeAll()
                    activeAgentRailID = nil
                }
            }
            .preference(
                key: AgentPaneWidthKey.self,
                value: liveAvailableWidth
            )
        }
        .onPreferenceChange(AgentPaneWidthKey.self) { width in
            applyMeasuredPaneWidth(width)
        }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiDocumentDividerDragBegan)) { _ in
            beginPaneDividerDrag()
        }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiDocumentDividerDragEnded)) { _ in
            endPaneDividerDrag()
        }
        .onChange(of: Set(store.visibleDocumentPaneOrder)) { _, _ in
            beginPaneStructureTransition()
        }
        .frame(minHeight: 260)
        .foregroundStyle(WeiBeiTheme.ink)
        // Same opaque paper as notes/reader — clear background lets
        // isMovableByWindowBackground steal header drags as window moves.
        .background(WeiBeiTheme.paper)
        .onChange(of: paneState.focusRequest) { _, _ in
            draftFocused = paneState.focusedPane == .agent && !interaction.keepFloatingSelectionForAnswer
        }
        .onChange(of: interaction.keepFloatingSelectionForAnswer) { _, keep in
            if keep { draftFocused = false }
        }
        .onAppear {
            draftFocused = paneState.focusedPane == .agent && !interaction.keepFloatingSelectionForAnswer
            if usesWideChatLayout, measuredPaneWidth < 700 {
                measuredPaneWidth = max(measuredPaneWidth, 1100)
            }
        }
        .alert(
            store.ui("重命名对话", "Rename chat"),
            isPresented: $isRenamingSession
        ) {
            TextField(store.ui("对话名称", "Chat name"), text: $sessionRenameDraft)
            Button(store.ui("取消", "Cancel"), role: .cancel) {}
            Button(store.ui("保存", "Save")) {
                if let sessionID = store.activeStudySessionID {
                    store.renameStudySession(sessionID, title: sessionRenameDraft)
                }
            }
            .disabled(sessionRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            store.ui("删除这条对话？", "Delete this Chat?"),
            isPresented: Binding(
                get: { sessionPendingDeletion != nil },
                set: { if !$0 { sessionPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: sessionPendingDeletion
        ) { session in
            Button(store.ui("删除对话", "Delete Chat"), role: .destructive) {
                store.deleteStudySession(session.id)
                sessionPendingDeletion = nil
            }
            Button(store.ui("取消", "Cancel"), role: .cancel) {
                sessionPendingDeletion = nil
            }
        } message: { session in
            Text(sessionDeletionMessage(session))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stable-document-slot-agent")
        .accessibilityLabel(Text(store.ui("对话窗格", "Chat pane")))
    }

    /// AppKit owns live frames. SwiftUI state receives only the final semantic width so
    /// the eager message tree is not invalidated for every divider pixel.
    private func applyMeasuredPaneWidth(_ width: CGFloat) {
        guard width > 1 else { return }
        if paneWidthRelay.isActive {
            paneWidthRelay.pendingWidth = width
            return
        }
        commitMeasuredPaneWidth(width)
    }

    private func beginPaneDividerDrag() {
        guard !paneWidthRelay.dividerDragActive else { return }
        paneWidthRelay.dividerDragActive = true
        if !isPaneWidthMotionActive {
            heldPaneLayoutWidth = agentPaneWidth
            isPaneWidthMotionActive = true
        }
    }

    private func endPaneDividerDrag() {
        guard paneWidthRelay.dividerDragActive else { return }
        paneWidthRelay.dividerDragActive = false
        guard !paneWidthRelay.structureTransitionActive else { return }
        finishPaneWidthMotion()
    }

    private func commitMeasuredPaneWidth(_ width: CGFloat) {
        if usesWideChatLayout {
            // PersistentPaneHost re-attach can briefly report the old strip width — do not keep it.
            if width < 520, measuredPaneWidth >= 700 {
                return
            }
        }
        guard abs(measuredPaneWidth - width) > 2 else { return }
        measuredPaneWidth = width
        if !usesWideChatLayout,
           store.isPaneVisible(.agent),
           width >= ContentRailMetrics.readableWidth {
            lastReadablePaneWidth = width
        }
    }

    private func beginPaneStructureTransition() {
        paneStructureTransitionSequence &+= 1
        paneWidthRelay.structureTransitionActive = true
        paneWidthRelay.pendingWidth = nil
        if !isPaneWidthMotionActive {
            heldPaneLayoutWidth = agentPaneWidth
            isPaneWidthMotionActive = true
        }
        if reduceMotion {
            paneWidthRelay.structureTransitionActive = false
            if !paneWidthRelay.dividerDragActive {
                finishPaneWidthMotion()
            }
            return
        }
        let sequence = paneStructureTransitionSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.paneStructureTransitionDuration) {
            // AppKit's completion handler shares the same 0.24s deadline. One
            // additional main turn lets it land before the single final reflow.
            DispatchQueue.main.async {
                guard sequence == paneStructureTransitionSequence else { return }
                paneWidthRelay.structureTransitionActive = false
                if !paneWidthRelay.dividerDragActive {
                    finishPaneWidthMotion()
                }
            }
        }
    }

    private func finishPaneWidthMotion() {
        let finalWidth = paneWidthRelay.pendingWidth
        paneWidthRelay.pendingWidth = nil
        heldPaneLayoutWidth = nil
        isPaneWidthMotionActive = false
        // Closing ends at a collapsed resident host. Restore its last readable
        // seed after it is hidden so the next opening has no 2pt layout flash.
        if !store.isPaneVisible(.agent) {
            measuredPaneWidth = lastReadablePaneWidth
        } else if let finalWidth {
            commitMeasuredPaneWidth(finalWidth)
        }
    }

    private func agentMessageRow(
        message: AgentMessage,
        contentWidth: CGFloat,
        wide: Bool
    ) -> some View {
        let isUser = message.role == .user

        // Native text rows: no per-message WKWebView height callbacks that thrash scroll.
        return agentReadingColumn(
            alignment: isUser ? .trailing : .leading
        ) {
            // One view type owns the row across the generating → completed flip,
            // so the markdown surface is never torn down at completion. Only the
            // generating row observes the live streaming state; completed rows
            // observe a state that never publishes.
            AgentMessageBubble(
                message: message,
                streaming: message.completionState == .generating
                    || store.agentStreaming.isDisplaying(message.id)
                    ? store.agentStreaming
                    : inertAgentStreamingState,
                isChatWideTypography: wide
                    || contentWidth >= AgentChatLayoutMetrics.wideTypographyMinContentWidth
            )
        }
        .id(message.id)
        .transition(WeiBeiTransition.message)
    }

    /// One centered reading column for messages, streaming, and loading.
    /// The parent proposal is the source of truth: it shrinks this flexible cap
    /// with the real pane instead of applying an offset derived from sampled width.
    private func agentReadingColumn<Content: View>(
        alignment: HorizontalAlignment,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let readingWidth = AgentChatLayoutMetrics.wideMaxWidth
        return content()
            .frame(maxWidth: readingWidth, alignment: Alignment(horizontal: alignment, vertical: .center))
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private var agentRailTurns: [AgentRailTurn] {
        railMemo.turns(for: store.messages, language: store.interfaceLanguage) { computeAgentRailTurns() }
    }

    private func computeAgentRailTurns() -> [AgentRailTurn] {
        var turns: [AgentRailTurn] = []
        for (index, message) in store.messages.enumerated() {
            switch message.role {
            case .user:
                turns.append(AgentRailTurn(
                    id: message.id,
                    startMessageID: message.id,
                    startIndex: index,
                    question: message.text,
                    answer: ""
                ))
            case .assistant:
                if turns.isEmpty {
                    turns.append(AgentRailTurn(
                        id: message.id,
                        startMessageID: message.id,
                        startIndex: index,
                        question: store.ui("对话回复", "Response"),
                        answer: message.text
                    ))
                } else if turns[turns.count - 1].answer.isEmpty {
                    turns[turns.count - 1].answer = message.text
                } else {
                    turns[turns.count - 1].answer += "\n\n" + message.text
                }
            }
        }
        return turns
    }

    private var agentRailItems: [ContentRailItem] {
        railMemo.items(for: store.messages, language: store.interfaceLanguage) { computeAgentRailItems() }
    }

    private func computeAgentRailItems() -> [ContentRailItem] {
        let turns = agentRailTurns
        return turns.enumerated().map { index, turn in
            ContentRailItem(
                id: "chat-turn-\(turn.id.uuidString)",
                position: turns.count > 1 ? CGFloat(index) / CGFloat(turns.count - 1) : 0,
                title: railText(turn.question, fallback: store.ui("第 \(index + 1) 轮对话", "Conversation \(index + 1)")),
                excerpt: railText(turn.answer, fallback: store.ui("等待回复", "Waiting for response")),
                metadata: store.ui("第 \(index + 1) / \(turns.count) 轮", "Turn \(index + 1) / \(turns.count)")
            )
        }
    }

    /// Rows whose message starts a rail turn — the only rows that need a
    /// reading-position probe. Rail ticks are turns, not messages.
    private var agentRailTurnStartMessageIDs: Set<UUID> {
        railMemo.startIDs(for: store.messages, language: store.interfaceLanguage) { Set(agentRailTurns.map(\.startMessageID)) }
    }

    private func activateAgentRailItem(_ item: ContentRailItem, railOnly: Bool, proxy: ScrollViewProxy) {
        guard let turn = agentRailTurns.first(where: { "chat-turn-\($0.id.uuidString)" == item.id }) else { return }
        activeAgentRailID = item.id
        agentFollowsLatest = false
        // Folded turns must mount before scrollTo can find their row.
        revealAgentHistory(throughMessageID: turn.startMessageID)
        let navigate = {
#if targetEnvironment(macCatalyst)
            NotificationCenter.default.post(name: .weiBeiScrollAgentToMessage, object: turn.startMessageID)
#else
            withAnimation(WeiBeiMotion.layout) {
                proxy.scrollTo(turn.startMessageID, anchor: .center)
            }
#endif
        }
        if railOnly {
            store.requestPaneExpansion(.agent, onCompleted: navigate)
        } else {
            navigate()
        }
    }

    private func updateAgentRailPosition(for messageID: UUID?) {
        guard let messageID,
              let visibleIndex = store.messages.firstIndex(where: { $0.id == messageID }) else { return }
        agentFollowsLatest = messageID == store.messages.last?.id
        if let turn = agentRailTurns.last(where: { $0.startIndex <= visibleIndex }) {
            activeAgentRailID = "chat-turn-\(turn.id.uuidString)"
        }
    }

    /// Mirrors the web editors' reading-line rule: the rail marks the last
    /// turn whose question row top has crossed the upper third of the viewport.
    private func handleTurnReadingPosition(messageID: UUID, passed: Bool) {
        guard turnReadingPositions.passedByMessageID[messageID] != passed else { return }
        turnReadingPositions.passedByMessageID[messageID] = passed
        let turns = agentRailTurns
        guard let activeTurn = turns.last(where: {
            turnReadingPositions.passedByMessageID[$0.startMessageID] == true
        }) ?? turns.first else { return }
        let id = "chat-turn-\(activeTurn.id.uuidString)"
        if activeAgentRailID != id {
            activeAgentRailID = id
        }
    }

    private func handleScrollMetrics(_ metrics: AgentScrollMetrics, proxy: ScrollViewProxy) {
        refreshOffscreenPlaceholders(
            viewportMinY: metrics.distanceFromTop,
            viewportHeight: metrics.visibleHeight
        )
        // Hysteresis: reveal well above the bottom, hide near it — a boolean
        // flip at 8pt deadband keeps SwiftUI updates off the scroll hot path.
        let shouldShow = metrics.distanceFromBottom > 160
        if shouldShow != showsJumpToLatest {
            withAnimation(WeiBeiMotion.visibility(shouldShow)) {
                showsJumpToLatest = shouldShow
            }
        }
        if metrics.distanceFromBottom < 40 {
            agentFollowsLatest = true
        } else if metrics.distanceFromBottom > 160 {
            agentFollowsLatest = false
        }

        if isRevealingEarlierAgentHistory {
            if AgentHistoryRevealPolicy.shouldReleaseRevealLock(
                isUserScrolling: metrics.isUserScrolling
            ) {
                isRevealingEarlierAgentHistory = false
            }
            return
        }
        guard AgentHistoryRevealPolicy.shouldRevealEarlierPage(
            distanceFromTop: metrics.distanceFromTop,
            isUserScrolling: metrics.isUserScrolling,
            isScrollingTowardTop: metrics.isScrollingTowardTop,
            hiddenMessageCount: hiddenAgentHistoryCount,
            revealInFlight: isRevealingEarlierAgentHistory
        ) else { return }
        revealEarlierAgentHistory(proxy: proxy)
    }

    private func jumpToLatestButton(proxy: ScrollViewProxy) -> some View {
        Button {
            agentFollowsLatest = true
            withAnimation(WeiBeiMotion.layout) {
                proxy.scrollTo(agentBottomAnchorID, anchor: .bottom)
            }
        } label: {
            Image(systemName: "arrow.down")
                .weiBeiText(13, weight: .semibold)
                .foregroundStyle(WeiBeiTheme.ink.opacity(0.85))
                .frame(width: 34, height: 34)
                .background(Circle().fill(WeiBeiTheme.paperRaised))
                .overlay(Circle().stroke(WeiBeiTheme.hairline.opacity(0.6), lineWidth: 1))
                .shadow(color: WeiBeiTheme.ink.opacity(0.14), radius: 9, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(store.ui("回到最新消息", "Jump to latest"))
    }

    private func cacheMessageHeight(_ height: CGFloat, message: AgentMessage, width: CGFloat, wide: Bool) {
        AgentFinalizedMarkdownHeightCache.store(height, for: AgentFinalizedMarkdownHeightCache.cacheKey(
            messageID: message.id, text: message.text,
            widthBucket: AgentFinalizedMarkdownHeightCache.widthBucket(width),
            wideTypography: wide, textScale: textScale
        ))
    }

    private func refreshOffscreenPlaceholders(viewportMinY: CGFloat, viewportHeight: CGFloat) {
        let width = AgentChatLayoutMetrics.contentWidth(availableWidth: heldPaneLayoutWidth ?? agentPaneWidth, wide: usesWideChatLayout)
        let next = AgentMessageViewportWindow.placeholderIDs(
            enabled: AgentChatOffscreenUnloadFlag.isEnabled,
            messages: Array(visibleAgentMessages),
            layoutWidth: width,
            wideTypography: usesWideChatLayout
                || width >= AgentChatLayoutMetrics.wideTypographyMinContentWidth,
            textScale: textScale,
            viewportMinY: viewportMinY,
            viewportHeight: viewportHeight,
            spacing: usesWideChatLayout ? 22 : 12
        )
        if next != offscreenPlaceholderIDs {
            offscreenPlaceholderIDs = next
        }
    }

    private func revealAgentHistory(throughMessageID messageID: UUID) {
        guard let index = store.messages.firstIndex(where: { $0.id == messageID }) else { return }
        let needed = store.messages.count - index
        if needed > agentVisibleMessageLimit {
            agentVisibleMessageLimit = needed
        }
    }

    private func revealEarlierAgentHistory(proxy: ScrollViewProxy) {
        guard hiddenAgentHistoryCount > 0, !isRevealingEarlierAgentHistory else { return }
        let anchorID = visibleAgentMessages.first?.id
        isRevealingEarlierAgentHistory = true
        agentFollowsLatest = false
        agentVisibleMessageLimit = AgentHistoryRevealPolicy.expandedVisibleLimit(
            currentLimit: agentVisibleMessageLimit,
            totalMessageCount: store.messages.count
        )
        // Newly mounted rows land above; re-anchor the reader's previous top row.
        if let anchorID {
            DispatchQueue.main.async {
                proxy.scrollTo(anchorID, anchor: .top)
            }
        } else {
            isRevealingEarlierAgentHistory = false
        }
    }

    private func agentHistoryRevealButton(proxy: ScrollViewProxy) -> some View {
        let revealCount = min(Self.agentHistoryPageSize, hiddenAgentHistoryCount)
        return Button {
            revealEarlierAgentHistory(proxy: proxy)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up")
                    .weiBeiText(9.5, weight: .semibold)
                Text(store.ui("查看更早的 \(revealCount) 条消息", "Show \(revealCount) earlier messages"))
                    .weiBeiText(12, weight: .medium)
            }
                .foregroundStyle(isAgentHistoryRevealButtonHovered ? WeiBeiTheme.link : WeiBeiTheme.secondaryInk)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .weibeiEtchedCapsuleBackground(
                    fill: WeiBeiTheme.paperInset.opacity(isAgentHistoryRevealButtonHovered ? 0.42 : 0.24),
                    stroke: WeiBeiTheme.hairline.opacity(isAgentHistoryRevealButtonHovered ? 0.72 : 0.44),
                    contactShadow: isAgentHistoryRevealButtonHovered
                )
        }
        .buttonStyle(.plain)
        .scaleEffect(isAgentHistoryRevealButtonHovered ? 1.015 : 1)
        .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: isAgentHistoryRevealButtonHovered)
        .onHover { isAgentHistoryRevealButtonHovered = $0 }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func railText(_ value: String, fallback: String) -> String {
        let collapsed = value
            .replacingOccurrences(of: #"[`*_>#\[\]()]"#, with: "", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.isEmpty ? fallback : String(collapsed.prefix(180))
    }

    private var agentPrompt: String {
        store.agentInputPrompt
    }

    private func agentInputTray(wide: Bool) -> some View {
        let minHeight = AgentChatLayoutMetrics.composerHeight
        let fontSize = AgentChatLayoutMetrics.composerFontSize
        let hasContextItems = store.hasSelectionAttachments
            || !store.conversationQuotes(in: store.activeStudySessionID).isEmpty
        // ChatGPT-like: the tray shares the exact conversation paper — no
        // gradient strip, no glass seam, no divider. The rounded field alone
        // separates input from messages.
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                AgentUnconfiguredHint(store: store)

                ComposerView(
                    prompt: agentPrompt,
                    focused: $draftFocused,
                    fontSize: fontSize,
                    lineLimit: nil,
                    height: minHeight,
                    sendButtonSize: 32,
                    trailingPadding: 44,
                    sendTrailing: 6,
                    horizontalPadding: 16,
                    verticalPadding: 6,
                    focusTrigger: composerFocusTrigger,
                    showsReasoningEffort: true,
                    hasAttachedHeader: hasContextItems,
                    header: {
                        ComposerContextStrip(
                            sessionID: store.activeStudySessionID,
                            includesSelections: true,
                            placement: .insideComposer
                        )
                    }
                ) {
                    submitAgentDraft()
                }
            }
            .weiBeiText(fontSize)
            .frame(maxWidth: AgentChatLayoutMetrics.wideMaxWidth, alignment: .bottom)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(wide ? "agent-input-tray-wide" : "agent-input-tray-compact")
        }
        .background(WeiBeiTheme.paper)
    }

    private func initialComposerOffset(
        paneHeight: CGFloat,
        headerHeight: CGFloat,
        composerHeight: CGFloat
    ) -> CGFloat {
        guard paneState.centersInitialAgentComposer, store.messages.isEmpty else { return 0 }
        let trayHeight = composerHeight + 16
        let availableHeight = max(paneHeight - headerHeight, trayHeight)
        return -(availableHeight - trayHeight) * 0.45
    }

    private func submitAgentDraft() {
        let hasPrompt = !store.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasPrompt {
            paneState.dockInitialAgentComposer()
        }
        store.submitAgentDraft()
    }

    private var agentInputMaxWidth: CGFloat? {
        AgentChatLayoutMetrics.contentWidth(
            availableWidth: max(agentPaneWidth, 1),
            wide: usesWideChatLayout
        )
    }

    private var agentScrollBottomInset: CGFloat {
        // Fixed inset only — tray GeometryReader preference → LazyVStack height feedback
        // re-entered sizeThatFits every scroll frame and froze the app.
        // Tray already sits outside the ScrollView (VStack), so keep this small;
        // large fixed insets stole message viewport height and made immersive feel tiny.
        usesWideChatLayout ? 16 : 12
    }

    private var agentRailBottomInset: CGFloat {
        usesWideChatLayout ? 120 : 100
    }

    private var sessionMenu: some View {
        Menu {
            sessionCatalogContent
        } label: {
            Image(systemName: "list.bullet.rectangle")
        }
        .buttonStyle(WeiBeiIconButtonStyle(size: 24))
        .accessibilityLabel(Text(store.ui("对话", "Chats")))
        .help(store.ui("新建或切换对话", "Create or switch Chats"))
    }

    @ViewBuilder
    private var sessionCatalogContent: some View {
        Button {
            store.createStudySession(courseID: nil)
        } label: {
            Label(store.ui("新建对话", "New Chat"), systemImage: "plus.bubble")
        }

        Divider()

        if let courseID = store.activeCourseID,
           let course = store.course(withID: courseID),
           !store.studySessions(in: courseID).isEmpty {
            Menu(store.ui("当前课程 · \(course.title)", "Current Course · \(course.title)")) {
                let courseSessions = store.studySessions(in: courseID)
                ForEach(courseSessions.prefix(30)) { session in
                    sessionMenuButton(session)
                }
                if courseSessions.count > 30 {
                    Button(store.ui(
                        "查看全部 \(courseSessions.count) 个对话",
                        "View all \(courseSessions.count) chats"
                    )) {
                        store.presentAllConversationsSearch()
                    }
                }
            }
        }

        if !store.historicalStudySessions.isEmpty {
            Section(store.ui("全部对话", "All Chats")) {
                ForEach(store.historicalStudySessions.prefix(30)) { session in
                    sessionMenuButton(session)
                }
            }
        }

        Divider()
        Button(store.ui("查看全部对话…", "View all chats…")) {
            store.presentAllConversationsSearch()
        }

        if let active = store.activeStudySession,
           !active.messages.isEmpty {
            Divider()
            Button {
                sessionRenameDraft = active.title
                isRenamingSession = true
            } label: {
                Label(store.ui("重命名当前对话", "Rename current chat"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                sessionPendingDeletion = active
            } label: {
                Label(store.ui("删除当前对话", "Delete current chat"), systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func sessionMenuButton(_ session: StudySession) -> some View {
        Button {
            store.activateStudySession(
                session.id,
                expectedCourseID: nil,
                expectedScopeNeedsReview: false
            )
        } label: {
            if store.isAgentRunning(in: session.id) {
                Label(session.title + store.ui(" · 处理中", " · Working"), systemImage: "ellipsis.circle")
            } else if session.id == store.activeStudySessionID {
                Label(session.title, systemImage: "checkmark")
            } else if !session.relatedCourseIDs.isEmpty {
                Label(session.title, systemImage: "folder")
            } else {
                Text(session.title)
            }
        }
    }

    private func sessionDeletionMessage(_ session: StudySession) -> String {
        let courseNames = session.relatedCourseIDs.compactMap {
            store.course(withID: $0)?.title
        }
        guard !courseNames.isEmpty else {
            return store.ui(
                "消息和助手的运行记录都会删除。",
                "Messages and the local Agent run will be deleted."
            )
        }
        return store.ui(
            "这条对话也会从这些课程中消失：\(courseNames.joined(separator: "、"))。",
            "This Chat will also disappear from: \(courseNames.joined(separator: ", "))."
        )
    }

    private func scrollAgentToBottom(_ proxy: ScrollViewProxy) {
        guard agentFollowsLatest else { return }
        let chatID = store.activeStudySessionID
        DispatchQueue.main.async {
            guard agentFollowsLatest, store.activeStudySessionID == chatID else { return }
            withAnimation(WeiBeiMotion.layout) {
                proxy.scrollTo(agentBottomAnchorID, anchor: .bottom)
            }
        }
        // WebView rows publish height on a ~100ms cadence, so the animated
        // pass targets a bottom anchor that is already stale once the next
        // measurement lands — the viewport then gets shoved again. A silent
        // re-anchor after the reporting window keeps the follow settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard agentFollowsLatest, store.activeStudySessionID == chatID else { return }
            proxy.scrollTo(agentBottomAnchorID, anchor: .bottom)
        }
    }

}

private struct AgentPaneWidthKey: PreferenceKey {
    /// 0 = unmeasured. Must NOT default to 960: reduce used to max with 960 and
    /// multi-pane strips (e.g. 360pt) were forever treated as full-window wide,
    /// so messages/input centered off-canvas and "didn't adapt".
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 1 {
            value = next
        }
    }
}

enum ComposerReferencePlacement {
    case aboveComposer
    case insideComposer
}

private enum ComposerContextItem: Identifiable {
    case selection(SelectionContext)
    case quote(ConversationQuoteAttachment)

    var id: String {
        switch self {
        case .selection(let selection): return "selection-\(selection.id.uuidString)"
        case .quote(let quote): return "quote-\(quote.id.uuidString)"
        }
    }

    var rawText: String {
        switch self {
        case .selection(let selection): return selection.text
        case .quote(let quote): return quote.text
        }
    }

    var collapsedText: String {
        rawText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var chipPreviewText: String {
        Self.chipPreview(for: collapsedText)
    }

    static func chipPreview(for collapsedText: String) -> String {
        let budget = 8.5
        var width = 0.0
        var endIndex = collapsedText.startIndex
        for idx in collapsedText.indices {
            let scalarWidth = collapsedText[idx].isASCII ? 0.55 : 1.0
            if width + scalarWidth > budget {
                let prefix = String(collapsedText[..<endIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                return prefix + "…"
            }
            width += scalarWidth
            endIndex = collapsedText.index(after: idx)
        }
        return collapsedText
    }

    var iconName: String {
        switch self {
        case .selection(let selection):
            return selection.source == .note ? "note.text" : "doc.text"
        case .quote:
            return "quote.opening"
        }
    }

    @MainActor
    func sourceTitle(in store: WorkspaceStore) -> String {
        switch self {
        case .selection(let selection):
            let title = selection.ownerTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? store.ui("已选片段", "Selected excerpt") : title
        case .quote:
            return store.ui("对话引用", "Conversation quote")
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

    static func visibleChipCount(
        for previews: [String],
        availableWidth: CGFloat,
        textScale: CGFloat
    ) -> Int {
        guard !previews.isEmpty else { return 0 }
        guard availableWidth > 1 else { return previews.count }

        let font = WeiBeiPlatformFont.systemFont(ofSize: 11.5 * textScale, weight: .regular)
        let overflowFont = WeiBeiPlatformFont.systemFont(ofSize: 11 * textScale, weight: .medium)
        let spacing: CGFloat = 6
        let chromeWidth = 26 + 28 * textScale

        let chipWidths = previews.map { preview in
            let textWidth = ceil((preview as NSString).size(withAttributes: [.font: font]).width)
            return textWidth + chromeWidth
        }

        let totalAll = chipWidths.reduce(0, +) + spacing * CGFloat(max(0, chipWidths.count - 1))
        if totalAll <= availableWidth || previews.count == 1 || (previews.count == 2 && availableWidth >= 200 * textScale) {
            return previews.count
        }

        if previews.count >= 3 {
            for count in stride(from: previews.count - 1, through: 2, by: -1) {
                let hiddenCount = previews.count - count
                let overflowLabel = "+\(hiddenCount)"
                let overflowWidth = ceil((overflowLabel as NSString).size(withAttributes: [.font: overflowFont]).width) + 18 * textScale
                let prefixWidth = chipWidths.prefix(count).reduce(0, +) + spacing * CGFloat(max(0, count - 1))
                if prefixWidth + spacing + overflowWidth <= availableWidth {
                    return count
                }
            }
            if availableWidth >= 240 * textScale {
                return 2
            }
        }
        return 1
    }

    static func visibleIndices(
        selectionCount: Int,
        quoteCount: Int,
        visibleCount: Int
    ) -> [Int] {
        let total = selectionCount + quoteCount
        guard total > 0, visibleCount > 0 else { return [] }
        guard visibleCount < total else { return Array(0..<total) }

        var chosen = Set<Int>()
        if visibleCount >= 2, selectionCount > 0, quoteCount > 0 {
            chosen.insert(selectionCount - 1)
            chosen.insert(total - 1)
        }
        for index in stride(from: total - 1, through: 0, by: -1) {
            if chosen.count >= visibleCount { break }
            chosen.insert(index)
        }
        return chosen.sorted()
    }

    var body: some View {
        let selections: [ComposerContextItem] = includesSelections
            ? interaction.selectionAttachments.map { .selection($0) }
            : []
        let quotes: [ComposerContextItem] = sessionID
            .map { store.conversationQuotes(in: $0).map { .quote($0) } } ?? []
        let currentItems = selections + quotes
        if !currentItems.isEmpty {
            let previews = currentItems.map(\.chipPreviewText)
            GeometryReader { proxy in
                let horizontalInset: CGFloat = placement == .insideComposer ? 16 : 4
                let visibleCount = Self.visibleChipCount(
                    for: previews,
                    availableWidth: max(0, proxy.size.width - horizontalInset),
                    textScale: textScale
                )
                let visibleIndexes = Self.visibleIndices(
                    selectionCount: selections.count,
                    quoteCount: quotes.count,
                    visibleCount: visibleCount
                )
                let visibleItems = visibleIndexes.map { currentItems[$0] }
                let hiddenCount = max(0, currentItems.count - visibleItems.count)

                HStack(spacing: 6) {
                    ForEach(visibleItems) { item in
                        ComposerContextChip(item: item, sessionID: sessionID, placement: placement)
                    }
                    if hiddenCount > 0 {
                        ComposerContextOverflowChip(
                            hiddenCount: hiddenCount,
                            items: currentItems,
                            sessionID: sessionID,
                            placement: placement
                        )
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, placement == .insideComposer ? 8 : 2)
                .padding(.top, placement == .insideComposer ? 8 : 0)
                .padding(.bottom, placement == .insideComposer ? 2 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: (placement == .insideComposer ? 34 : 24) * textScale)
        }
    }
}

private struct ComposerContextChip: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let item: ComposerContextItem
    let sessionID: UUID?
    let placement: ComposerReferencePlacement
    @State private var hovering = false
    @State private var previewing = false

    private var fillColor: Color {
        switch placement {
        case .aboveComposer:
            return WeiBeiTheme.paperRaised
        case .insideComposer:
            return WeiBeiTheme.paperInset.opacity(hovering || previewing ? 0.56 : 0.36)
        }
    }

    private var strokeColor: Color {
        switch placement {
        case .aboveComposer:
            return WeiBeiTheme.hairline.opacity(hovering || previewing ? 0.80 : 0.55)
        case .insideComposer:
            return hovering || previewing
                ? WeiBeiTheme.hairline.opacity(0.45)
                : .clear
        }
    }

    private var chipIdentifier: String {
        switch item {
        case .selection(let selection):
            return "agent-selection-fragment-\(selection.id.uuidString)"
        case .quote(let quote):
            return "conversation-quote-\(quote.id.uuidString)"
        }
    }

    private var removeIdentifier: String {
        switch item {
        case .selection(let selection):
            return "agent-selection-fragment-remove-\(selection.id.uuidString)"
        case .quote(let quote):
            return "conversation-quote-remove-\(quote.id.uuidString)"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous)
        HStack(spacing: 4) {
            Button { previewing.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: item.iconName)
                        .weiBeiText(10.5)
                        .foregroundStyle(WeiBeiTheme.tertiaryInk)
                        .accessibilityHidden(true)
                    Text(item.chipPreviewText)
                        .weiBeiText(11.5)
                        .foregroundStyle(WeiBeiTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(height: 24 * textScale)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(chipIdentifier)
            .accessibilityLabel(Text(item.collapsedText))
            .help("\(item.sourceTitle(in: store))\n\(item.collapsedText)")
            .popover(isPresented: $previewing, arrowEdge: .bottom) {
                popoverBody
            }

            Button(action: removeItem) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5 * textScale, weight: .semibold))
                    .foregroundStyle(hovering ? WeiBeiTheme.secondaryInk : WeiBeiTheme.tertiaryInk.opacity(0.72))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(removeIdentifier)
            .accessibilityLabel(store.ui("移除引用", "Remove reference"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: 24 * textScale)
        .background(fillColor, in: shape)
        .overlay(shape.stroke(strokeColor, lineWidth: 0.5))
        .onHover { hovering = $0 }
    }

    private func removeItem() {
        previewing = false
        switch item {
        case .selection(let selection):
            store.removeSelectionAttachment(id: selection.id)
        case .quote(let quote):
            if let sessionID {
                store.removeConversationQuotes([quote.id], in: sessionID)
            }
        }
    }

    private var popoverBody: some View {
        let excerpt = Text(item.rawText)
            .weiBeiText(12)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(item.sourceTitle(in: store))
                    .weiBeiText(12, weight: .medium)
                    .foregroundStyle(WeiBeiTheme.secondaryInk)
                    .lineLimit(1)
                Spacer(minLength: 8)
                ComposerContextSourceButton(item: item, sessionID: sessionID) {
                    previewing = false
                }
            }
            ViewThatFits(in: .vertical) {
                excerpt
                ScrollView { excerpt }
            }
            .frame(maxHeight: 220, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .background(WeiBeiTheme.paperRaised)
    }
}

private struct ComposerContextOverflowChip: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let hiddenCount: Int
    let items: [ComposerContextItem]
    let sessionID: UUID?
    let placement: ComposerReferencePlacement
    @State private var hovering = false
    @State private var showsAll = false

    private var fillColor: Color {
        switch placement {
        case .aboveComposer:
            return WeiBeiTheme.paperRaised
        case .insideComposer:
            return WeiBeiTheme.paperInset.opacity(hovering || showsAll ? 0.56 : 0.36)
        }
    }

    private var strokeColor: Color {
        switch placement {
        case .aboveComposer:
            return WeiBeiTheme.hairline.opacity(hovering || showsAll ? 0.80 : 0.55)
        case .insideComposer:
            return hovering || showsAll
                ? WeiBeiTheme.hairline.opacity(0.45)
                : .clear
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous)
        Button { showsAll.toggle() } label: {
            Text("+\(hiddenCount)")
                .weiBeiText(11, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(WeiBeiTheme.secondaryInk)
                .padding(.horizontal, 8)
                .frame(height: 24 * textScale)
                .background(fillColor, in: shape)
                .overlay(shape.stroke(strokeColor, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("composer-context-overflow")
        .accessibilityLabel(store.ui("查看全部 \(items.count) 条引用", "View all \(items.count) references"))
        .help(store.ui("查看全部 \(items.count) 条引用", "View all \(items.count) references"))
        .popover(isPresented: $showsAll, arrowEdge: .bottom) {
            ComposerContextAllPopover(
                items: items,
                sessionID: sessionID,
                dismiss: { showsAll = false }
            )
            .environmentObject(store)
        }
    }
}

private struct ComposerContextAllPopover: View {
    @EnvironmentObject private var store: WorkspaceStore
    fileprivate let items: [ComposerContextItem]
    let sessionID: UUID?
    let dismiss: () -> Void

    fileprivate init(items: [ComposerContextItem], sessionID: UUID?, dismiss: @escaping () -> Void) {
        self.items = items
        self.sessionID = sessionID
        self.dismiss = dismiss
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(store.ui("已附 \(items.count) 条引用", "\(items.count) references"))
                    .weiBeiText(12, weight: .medium)
                    .foregroundStyle(WeiBeiTheme.secondaryInk)
                Spacer(minLength: 8)
                Button(store.ui("清空", "Clear")) {
                    store.clearSelectionAttachments()
                    if let sessionID {
                        let quoteIDs = Set(store.conversationQuotes(in: sessionID).map(\.id))
                        if !quoteIDs.isEmpty {
                            store.removeConversationQuotes(quoteIDs, in: sessionID)
                        }
                    }
                    dismiss()
                }
                .buttonStyle(WeiBeiTextActionButtonStyle())
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle()
                .fill(WeiBeiTheme.hairline.opacity(0.45))
                .frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle()
                                .fill(WeiBeiTheme.hairline.opacity(0.35))
                                .frame(height: 0.5)
                                .padding(.horizontal, 12)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: item.iconName)
                                    .weiBeiText(10.5)
                                    .foregroundStyle(WeiBeiTheme.tertiaryInk)
                                Text(item.sourceTitle(in: store))
                                    .weiBeiText(11, weight: .medium)
                                    .foregroundStyle(WeiBeiTheme.secondaryInk)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                ComposerContextSourceButton(item: item, sessionID: sessionID, onNavigate: dismiss)
                                Button {
                                    remove(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(WeiBeiTheme.tertiaryInk)
                                        .frame(width: 18, height: 18)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(store.ui("移除引用", "Remove reference"))
                            }
                            Text(item.rawText)
                                .weiBeiText(12)
                                .foregroundStyle(WeiBeiTheme.ink)
                                .lineSpacing(3)
                                .lineLimit(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .frame(width: 320, alignment: .leading)
        .background(WeiBeiTheme.paperRaised)
    }

    private func remove(_ item: ComposerContextItem) {
        switch item {
        case .selection(let selection):
            store.removeSelectionAttachment(id: selection.id)
        case .quote(let quote):
            if let sessionID {
                store.removeConversationQuotes([quote.id], in: sessionID)
            }
        }
    }
}

private struct ComposerContextSourceButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    let item: ComposerContextItem
    let sessionID: UUID?
    let onNavigate: () -> Void

    var body: some View {
        switch item {
        case .quote(let quote):
            if let sessionID,
               let messageID = quote.messageID,
               store.conversationMessages(in: sessionID).contains(where: { $0.id == messageID }) {
                Button(store.ui("返回原消息", "Go to original message")) {
                    onNavigate()
                    NotificationCenter.default.post(
                        name: .weiBeiScrollAgentToMessage,
                        object: messageID,
                        userInfo: ["sessionID": sessionID]
                    )
                }
                .buttonStyle(WeiBeiTextActionButtonStyle())
                .accessibilityIdentifier("conversation-quote-source-\(quote.id.uuidString)")
            }
        case .selection(let selection):
            if selection.itemID != nil || !selection.ownerTitle.isEmpty {
                Button(store.ui("打开原文", "Open source")) {
                    onNavigate()
                    if !store.openSourceReference(selection.ownerTitle), let itemID = selection.itemID {
                        store.openContextualItem(itemID, kind: selection.source == .note ? .note : .material)
                    }
                }
                .buttonStyle(WeiBeiTextActionButtonStyle())
                .accessibilityIdentifier("agent-selection-fragment-source-\(selection.id.uuidString)")
            }
        }
    }
}

private struct FloatingSelectionPreview: View {
    let text: String

    var body: some View {
        Text(cleanedText)
            .weiBeiText(12, weight: .medium)
            .foregroundStyle(WeiBeiTheme.secondaryInk)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Text(text))
    }

    private var cleanedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
    }
}

struct FloatingSelectionAgentView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @Binding var expanded: Bool
    @Binding var placedOrigin: CGPoint?
    var canvasSize: CGSize
    var topInset: CGFloat
    @State private var dragAnchorOrigin: CGPoint?
    @State private var panelWidth = CGFloat(SelectionFloatingAgentPlacement.expandedHalfWidth * 2)
    @State private var measuredPanelSize = CGSize(
        width: SelectionFloatingAgentPlacement.expandedHalfWidth * 2,
        height: SelectionFloatingAgentPlacement.initialPlacedPanelHeight
    )
    @State private var measuredHeaderHeight: CGFloat = 0
    @State private var measuredComposerHeight: CGFloat = 0
#if targetEnvironment(macCatalyst)
    @State private var measuredProgressHeight: CGFloat = 0
#endif
    @State private var measuredFeedContentHeight: CGFloat = 0
    @State private var feedHeightMeasurement = FloatingFeedHeightMeasurement()
    /// Set when the user enlarges the answer area. The reply can still grow up to the cap.
    @State private var userFloor: Double?
    /// Set when the user shrinks the answer area below its text.
    @State private var userFixed: Double?
    @State private var resizePreviewHeight: CGFloat?
    @State private var resizeSession: FloatingResizeSession?
    @State private var linkDraft = ""
    @State private var showsLinkEditor = false
    @State private var savingRemark = false
    @State private var remarkSaveFailed = false
    @FocusState private var draftFocused: Bool
    @State private var composerFocusTrigger = 0
    @FocusState private var linkFocused: Bool

    var body: some View {
        Group {
            if interaction.floatingComposerMode == .remark,
               let record = store.selectionRemarkRecords.first(where: { $0.id == interaction.selectionContext?.id }) {
                ExcerptRemarkPopover(record: record, close: closeFloatingAgent)
                    .id(record.id)
                    .weibeiFloatingPanel(cornerRadius: WeiBeiMetric.controlRadius)
            } else if showsExpandedBody {
                expandedBody
                    .weibeiFloatingPanel(cornerRadius: WeiBeiMetric.controlRadius)
            } else {
                promptBody
            }
        }
#if targetEnvironment(macCatalyst)
        .background {
            ConversationSelectionPanelProbe(position: placedOrigin)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
#endif
        .onChange(of: interaction.selectionContext) { previous, next in
            let sameContent = previous?.text == next?.text
                && previous?.source == next?.source
                && previous?.ownerTitle == next?.ownerTitle
                && previous?.isEditable == next?.isEditable
                && previous?.itemID == next?.itemID
                && previous?.documentAnchor == next?.documentAnchor
            guard !sameContent else { return }
            let isReopen = next.map { context in
                interaction.activeSelectionAskThreadID == context.id
                    || store.selectionRemarkRecords.contains { $0.id == context.id }
            } ?? false
            if isReopen, interaction.keepFloatingSelectionForAnswer {
                withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
                    expanded = true
                }
                return
            }
            // Live reselection → capsule only. Keep the parked origin so the next 「问」 does not jump.
            withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
                expanded = false
                interaction.keepFloatingSelectionForAnswer = false
                store.activeSelectionAskThreadID = nil
            }
        }
        .onChange(of: interaction.keepFloatingSelectionForAnswer) { _, keep in
            if keep {
                placeIfNeeded()
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) { expanded = true }
            }
        }
        .onChange(of: interaction.activeSelectionAskThreadID) { _, id in
            if id != nil, interaction.keepFloatingSelectionForAnswer {
                placeIfNeeded()
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) { expanded = true }
            }
        }
        .onChange(of: paneState.focusRequest) { _, _ in
            draftFocused = paneState.focusedPane == .agent
        }
        .onAppear {
            expanded = interaction.keepFloatingSelectionForAnswer
            if expanded || interaction.keepFloatingSelectionForAnswer {
                placeIfNeeded()
            }
            draftFocused = expanded && paneState.focusedPane == .agent
        }
        .weiBeiOnExitCommand {
            // 两段式 Esc:先收成胶囊,再按才整体关闭;流式/固定状态下保持直接关闭。
            if interaction.floatingComposerMode == .remark,
               store.selectionRemarkRecords.contains(where: { $0.id == interaction.selectionContext?.id }) {
                closeFloatingAgent()
            } else if showsExpandedBody && !store.isFloatingChatRunning {
                withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
                    expanded = false
                    store.keepFloatingSelectionForAnswer = false
                }
            } else {
                closeFloatingAgent()
            }
        }
        .onChange(of: interaction.floatingComposerMode) { _, mode in
            guard mode == .ask else { return }
            if showsExpandedBody, interaction.activeSelectionAskThreadID == nil,
               interaction.selectionContext != nil, store.selectionChatError == nil {
                store.askSelection()
            }
            focusAskComposer()
        }
    }

    private var showsExpandedBody: Bool {
        expanded || interaction.keepFloatingSelectionForAnswer
    }

    private var promptBody: some View {
        Group {
            if showsNoteFormattingToolbar {
                noteFormattingToolbar
                    .weibeiFloatingPanel(cornerRadius: WeiBeiMetric.controlRadius)
            } else {
                defaultPromptBody
            }
        }
    }

    private var defaultPromptBody: some View {
        HStack(spacing: 0) {
            Button {
                openExpandedComposer()
            } label: {
                Text(store.ui("问", "Ask"))
            }
            .accessibilityLabel(Text(store.ui("就这段提问", "Ask about this passage")))
            .help(store.ui("就这段提问", "Ask about this passage"))

            if store.canOpenSelectedSourceReference {
                Button(store.ui("来源", "Source")) {
                    openSourceReference()
                }
            }

            if store.selectionContext != nil {
                Button {
                    openRemarkComposer()
                } label: {
                    Text(store.ui("记", "Remark"))
                }
                .accessibilityLabel(Text(store.ui("记下这段", "Remark on this passage")))
                .help(store.ui("记下这段（留空只存原文）", "Remark on this passage (empty saves the passage)"))
            }

            if let selection = store.selectionContext, selection.source == .document {
                ReaderSelectionTranslationButton(selection: selection)
            }
        }
        .buttonStyle(SelectionPromptSegmentStyle())
        .fixedSize()
        .background(WeiBeiTheme.paperRaised, in: Capsule())
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(WeiBeiTheme.hairline.opacity(0.85), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: WeiBeiTheme.ink.opacity(0.10), radius: 5, y: 2)
    }

    private var showsNoteFormattingToolbar: Bool {
        store.selectionContext?.isReplaceableNoteSelection == true
    }

    private var noteFormattingToolbar: some View {
        HStack(spacing: 2) {
            formattingButton("bold", icon: "bold", label: store.ui("加粗", "Bold"))
            formattingButton("italic", icon: "italic", label: store.ui("斜体", "Italic"))
            formattingButton("strike", icon: "strikethrough", label: store.ui("删除线", "Strikethrough"))
            formattingButton("highlight", icon: "highlighter", label: store.ui("高亮", "Highlight"))
            Button {
                linkDraft = interaction.noteSelectionFormatting?.linkTarget ?? ""
                showsLinkEditor = true
                DispatchQueue.main.async { linkFocused = true }
            } label: {
                Image(systemName: "link")
            }
            .buttonStyle(WeiBeiIconButtonStyle(active: isFormattingActive("link"), size: 30, cornerRadius: 4))
            .help(store.ui("链接", "Link"))
            .accessibilityLabel(Text(store.ui("链接", "Link")))
            .popover(isPresented: $showsLinkEditor, arrowEdge: .bottom) {
                linkEditor
            }
            .onChange(of: interaction.noteLinkEditorRequest) { _, _ in
                guard interaction.noteSelectionFormatting != nil else { return }
                linkDraft = interaction.noteSelectionFormatting?.linkTarget ?? ""
                showsLinkEditor = true
                DispatchQueue.main.async { linkFocused = true }
            }

            formattingButton("inlineCode", icon: "chevron.left.forwardslash.chevron.right", label: store.ui("行内代码", "Inline code"))
            formattingButton(
                "inlineMath",
                icon: "function",
                label: isFormattingActive("inlineMath") ? store.ui("转回文字", "Convert to text") : store.ui("转为行内公式", "Convert to formula"),
                enabled: interaction.noteSelectionFormatting?.canConvertToMath == true
            )
            formattingButton("quote", icon: "text.quote", label: store.ui("引用", "Quote"), active: interaction.noteSelectionFormatting?.blockType == "blockquote")

            promptSeparator
            writingFontMenu
            promptSeparator
            Button(store.ui("问", "Ask")) { openExpandedComposer() }
                .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                .accessibilityLabel(Text(store.ui("就这段提问", "Ask about this passage")))
                .help(store.ui("就这段提问", "Ask about this passage"))
        }
        .weiBeiText(12, weight: .semibold)
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .frame(height: 34)
        .fixedSize()
    }

    private var writingFontMenu: some View {
        let current = WeiBeiWritingFont.allCases.first { isFormattingActive("font:\($0.rawValue)") }
        return Menu {
            ForEach(WeiBeiWritingFont.allCases) { font in
                Button {
                    runSelectionCommand("font", value: font.rawValue)
                } label: {
                    HStack {
                        Text(font.displayName)
                        if font == current {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "textformat")
        }
        .buttonStyle(WeiBeiIconButtonStyle(size: 30, cornerRadius: 4))
        .help(current.map { store.ui("选中文字字体：\($0.displayName)", "Selected font: \($0.displayName)") }
            ?? store.ui("更改选中文字字体", "Change selected font"))
        .accessibilityLabel(Text(store.ui("更改选中文字字体", "Change selected font")))
    }

    private func formattingButton(
        _ action: String,
        icon: String,
        label: String,
        enabled: Bool = true,
        active: Bool? = nil
    ) -> some View {
        Button { runSelectionCommand(action) } label: {
            Image(systemName: icon)
        }
        .buttonStyle(WeiBeiIconButtonStyle(active: active ?? isFormattingActive(action), size: 30, cornerRadius: 4))
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(Text(label))
    }

    private var linkEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(store.ui("链接地址", "Link address"))
                .weiBeiText(12, weight: .semibold)
            TextField("https://", text: $linkDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .focused($linkFocused)
                .onSubmit { commitLink() }
            HStack {
                if isFormattingActive("link") {
                    Button(store.ui("移除链接", "Remove link")) {
                        linkDraft = ""
                        commitLink()
                    }
                }
                Spacer()
                Button(store.ui("取消", "Cancel")) { showsLinkEditor = false }
                Button(store.ui("完成", "Done")) { commitLink() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .weiBeiOnExitCommand { showsLinkEditor = false }
    }

    private func isFormattingActive(_ action: String) -> Bool {
        let mark = action == "bold" ? "strong"
            : action == "italic" ? "emphasis"
            : action == "strike" ? "strike_through"
            : action
        return interaction.noteSelectionFormatting?.activeMarks.contains(mark) == true
    }

    private func runSelectionCommand(_ action: String, value: String? = nil) {
        store.noteEditorCommand = NoteEditorCommand(kind: .selectionCommand, markdown: action, value: value)
    }

    private func commitLink() {
        runSelectionCommand("link", value: linkDraft)
        showsLinkEditor = false
    }

    private var promptSeparator: some View {
        Rectangle()
            .fill(WeiBeiTheme.hairline.opacity(0.78))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 8)
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            expandedHeader
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeaderHeight = $0 }

            if showsFloatingFeed {
                floatingAnswerFeed
            }

            VStack(alignment: .leading, spacing: 0) {
                composerField
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredComposerHeight = $0 }
        }
        .frame(width: panelWidth, alignment: .leading)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width > 1, size.height > 1 { measuredPanelSize = size }
        }
        .onChange(of: maximumParkedY, initial: true) { _, limit in
            guard dragAnchorOrigin == nil, resizeSession == nil,
                  let origin = placedOrigin, origin.y > limit else { return }
            setPlacedOrigin(origin)
        }
        .onChange(of: showsFloatingFeed) { _, shown in
            if !shown {
                measuredFeedContentHeight = 0
                feedHeightMeasurement.height = nil
            }
        }
        .overlay {
            floatingResizeBorder
        }
        .onAppear {
            draftFocused = true
        }
    }

    private var expandedHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                FloatingAgentModeSwitch()
                HStack(spacing: 0) {
                    if let selection = store.selectionContext?.text, !selection.isEmpty {
                        FloatingSelectionPreview(text: selection)
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, minHeight: 28)
                Button {
                    closeFloatingAgent()
                } label: {
                    Image(systemName: "xmark")
                        .weiBeiText(10.5, weight: .bold)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.ui("关闭", "Close"))
                .accessibilityLabel(Text(store.ui("关闭", "Close")))
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 7)
            .contentShape(Rectangle())
            .simultaneousGesture(moveFloatingAgentGesture)

            Rectangle()
                .fill(WeiBeiTheme.hairline.opacity(0.35))
                .frame(height: 1)
                .padding(.horizontal, 12)
        }
    }

    /// The desktop float shares the paragraph list used by the main conversation.
    @ViewBuilder
    private var floatingAnswerFeed: some View {
#if targetEnvironment(macCatalyst)
        if let threadID = interaction.activeSelectionAskThreadID {
            VStack(alignment: .leading, spacing: 0) {
                CatalystConversationView(
                    bodyWidth: panelWidth - 28,
                    displayedMessages: visibleFloatingMessages,
                    floatingThreadID: threadID,
                    onContentHeight: adoptMeasuredFeedHeight,
                    onFocusComposer: {
                        draftFocused = true
                        composerFocusTrigger &+= 1
                    },
                    onReadingMessage: { _ in }
                )
                .frame(height: resolvedFloatingFeedHeight)

                if isPreparingFloatingReply {
                    AgentLiveResponse(streaming: floatingStreaming, compact: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredProgressHeight = $0 }
                }
            }
        }
#else
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                floatingAnswerStack
            }
            .frame(height: resolvedFloatingFeedHeight)
            .scrollDisabled(!locksFloatingFeedHeight)
            .onAppear {
                if store.selectionChatRevealMessageID != nil {
                    revealFloatingMessage(using: proxy)
                } else {
                    scrollFloatingFeedToEnd(using: proxy)
                }
            }
            .onChange(of: store.selectionChatRevealMessageID) { _, _ in
                revealFloatingMessage(using: proxy)
            }
            .onChange(of: floatingStreaming.text) { _, _ in
                scrollFloatingFeedToEnd(using: proxy)
            }
            .onChange(of: visibleFloatingMessages.count) { _, _ in
                scrollFloatingFeedToEnd(using: proxy)
            }
        }
#endif
    }

#if !targetEnvironment(macCatalyst)
    private var floatingAnswerStack: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(visibleFloatingMessages) { message in
                FloatingSelectionMessageRow(
                    message: message,
                    streaming: message.completionState == .generating
                        || floatingStreaming.isDisplaying(message.id)
                        ? floatingStreaming
                        : inertAgentStreamingState,
                    onQuote: appendFloatingQuote
                )
                .id(message.id)
            }

            if isPreparingFloatingReply {
                AgentLiveResponse(
                    streaming: floatingStreaming,
                    compact: true
                )
            }
            Color.clear.frame(height: 1).id("floating-feed-end")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.agentChatLayoutWidth, max(panelWidth - 28, 1))
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: FloatingSelectionFeedHeightKey.self,
                    value: proxy.size.height
                )
            }
        }
        .onPreferenceChange(FloatingSelectionFeedHeightKey.self) { height in
            adoptMeasuredFeedHeight(height)
        }
    }

    private func appendFloatingQuote(_ text: String) {
        guard let threadID = interaction.activeSelectionAskThreadID else { return }
        let quote = "> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
        let existing = store.composerDraft(for: threadID)
        let separator = existing.isEmpty || existing.hasSuffix("\n\n") ? ""
            : existing.hasSuffix("\n") ? "\n" : "\n\n"
        store.replaceComposerDraft(existing + separator + quote, for: threadID)
        store.focusedPane = .agent
        draftFocused = true
        composerFocusTrigger &+= 1
    }

    private var locksFloatingFeedHeight: Bool {
        resizePreviewHeight != nil || userFixed != nil || userFloor != nil
            || measuredFeedContentHeight > resolvedFloatingFeedHeight + 1
    }

    private func scrollFloatingFeedToEnd(using proxy: ScrollViewProxy) {
        proxy.scrollTo("floating-feed-end", anchor: .bottom)
    }

    private func revealFloatingMessage(using proxy: ScrollViewProxy) {
        guard let id = store.selectionChatRevealMessageID,
              visibleFloatingMessages.contains(where: { $0.id == id }) else { return }
        proxy.scrollTo(id, anchor: .center)
        store.selectionChatRevealMessageID = nil
    }
#endif

    /// 问/记共用同一浮层,底部输入框按模式切换;两种草稿互不覆盖。
    @ViewBuilder private var composerField: some View {
        if interaction.floatingComposerMode == .remark {
            SelectionRemarkField(text: $interaction.selectionNoteDraft) {
                submitRemark()
            }
            .disabled(savingRemark)
            .padding(.horizontal, 14)
            .padding(.bottom, 5)
            if remarkSaveFailed {
                Text(store.ui("摘抄尚未保存，内容仍在这里，请重试。", "The excerpt is not saved. Your draft is kept here; retry."))
                    .weiBeiText(11).foregroundStyle(WeiBeiTheme.failure)
                    .padding(.horizontal, 14)
            }
        } else if let error = store.selectionChatError {
            Text(error).weiBeiText(12).foregroundStyle(WeiBeiTheme.failure)
                .padding(.horizontal, 14)
            Button(store.ui("重试", "Retry")) { store.askSelection() }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                AgentUnconfiguredHint(store: store)
                ComposerContextStrip(
                    sessionID: interaction.activeSelectionAskThreadID,
                    includesSelections: false,
                    placement: .aboveComposer
                )
                ComposerView(
                    prompt: showsFloatingFeed
                        ? store.ui("再问一点…", "Ask a follow-up…")
                        : store.ui("问点什么…", "Ask anything…"),
                    focused: $draftFocused,
                    fontSize: AgentChatLayoutMetrics.floatingBodyFontSize,
                    lineLimit: 1...5,
                    height: SelectionFloatingAgentPlacement.expandedComposerCollapsedHeight,
                    compactMaxHeight: SelectionFloatingAgentPlacement.expandedComposerMaxHeight,
                    sendButtonSize: 24,
                    trailingPadding: 30,
                    sendTrailing: 5,
                    horizontalPadding: 8,
                    verticalPadding: 4,
                    isFloating: true,
                    focusesOnAppear: true,
                    focusTrigger: composerFocusTrigger,
                    sessionID: interaction.activeSelectionAskThreadID
                ) {
                    sendDraft()
                }
                .id(interaction.activeSelectionAskThreadID)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private func adoptMeasuredFeedHeight(_ height: CGFloat) {
        guard height.isFinite, height > 1 else { return }
        // The gesture owns the viewport until release. Keep the latest content
        // measurement without adding an asynchronous frame update for each width.
        let measurement = feedHeightMeasurement
        measurement.height = height
        guard resizeSession == nil, !measurement.scheduled,
              abs(height - measuredFeedContentHeight) > 1 else { return }
        measurement.scheduled = true
        DispatchQueue.main.async {
            measurement.scheduled = false
            guard resizeSession == nil, let height = measurement.height else { return }
            applyMeasuredFeedHeight(height)
        }
    }

    private func applyMeasuredFeedHeight(_ height: CGFloat) {
        guard height > 1, abs(height - measuredFeedContentHeight) > 1 else { return }
        measuredFeedContentHeight = height
    }

    private var canvasContentHeight: CGFloat { max(1, canvasSize.height - topInset) }

    private var panelChromeHeight: CGFloat {
        guard measuredHeaderHeight > 0, measuredComposerHeight > 0 else {
            return CGFloat(SelectionFloatingAgentPlacement.initialPlacedPanelHeight)
        }
        return measuredHeaderHeight + measuredComposerHeight
    }

    private var maximumParkedY: CGFloat {
        CGFloat(SelectionFloatingAgentPlacement.maximumParkedY(
            contentHeight: Double(canvasContentHeight),
            chromeHeight: Double(panelChromeHeight)
        ))
    }

    private var visibleFloatingMessages: [AgentMessage] {
        store.conversationMessages(in: store.activeSelectionAskThreadID)
    }

    private var floatingStreaming: AgentStreamingState {
        store.streaming(in: store.activeSelectionAskThreadID)
    }

    private var showsFloatingFeed: Bool {
        !visibleFloatingMessages.isEmpty || store.isFloatingChatRunning
    }

    private var isPreparingFloatingReply: Bool {
        guard let id = interaction.activeSelectionAskThreadID, let run = store.agentRuns[id] else { return false }
        return store.isFloatingChatRunning && run.activeAgentReplyMessageID == nil
    }

    private var resolvedFloatingFeedHeight: CGFloat {
        if let resizePreviewHeight { return resizePreviewHeight }
        // Final reply layout can grow after streaming ends. The viewport uses
        // only the space below the parked origin, so the whole panel stays put.
        let origin = placedOrigin ?? initialOriginPoint
        var availableHeight = canvasContentHeight - origin.y - panelChromeHeight - 8
#if targetEnvironment(macCatalyst)
        if isPreparingFloatingReply { availableHeight -= measuredProgressHeight }
#endif
        let resolved = CGFloat(SelectionFloatingAgentPlacement.resolvedFeedHeight(
            measuredContentHeight: Double(measuredFeedContentHeight),
            userFloor: userFloor,
            userFixed: userFixed,
            availableHeight: Double(availableHeight)
        ))
        // A zero frame never lays out, so the first answer line has nothing to measure.
        if resolved < 1, showsFloatingFeed { return 1 }
        return resolved
    }

    private var moveFloatingAgentGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                let base = dragAnchorOrigin ?? placedOrigin ?? initialOriginPoint
                if dragAnchorOrigin == nil { dragAnchorOrigin = base }
                setPlacedOrigin(CGPoint(
                    x: base.x + value.translation.width,
                    y: base.y + value.translation.height
                ))
            }
            .onEnded { _ in
                dragAnchorOrigin = nil
            }
    }

    private var floatingResizeBorder: some View {
        let thickness: CGFloat = 6
        let headerClearance: CGFloat = 46
        // The base passes through the panel interior. Each overlay has only
        // its actual edge bounds, so it cannot claim the conversation's AX hit.
        return Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .top) {
                FloatingSelectionResizeHitRegion(edge: .top, cursor: .resizeUpDown, onChanged: resizeFloatingAgent)
                    .frame(height: thickness).padding(.horizontal, 10)
            }
            .overlay(alignment: .bottom) {
                FloatingSelectionResizeHitRegion(edge: .bottom, cursor: .resizeUpDown, onChanged: resizeFloatingAgent)
                    .frame(height: thickness).padding(.horizontal, 10)
            }
            .overlay(alignment: .leading) {
                FloatingSelectionResizeHitRegion(edge: .leading, cursor: .resizeLeftRight, onChanged: resizeFloatingAgent)
                    .frame(width: thickness).padding(.top, headerClearance).padding(.bottom, thickness)
            }
            .overlay(alignment: .trailing) {
                FloatingSelectionResizeHitRegion(edge: .trailing, cursor: .resizeLeftRight, onChanged: resizeFloatingAgent)
                    .frame(width: thickness).padding(.top, headerClearance).padding(.bottom, thickness)
            }
            .overlay(alignment: .topLeading) {
                FloatingSelectionResizeHitRegion(edge: .topLeading, cursor: .crosshair, onChanged: resizeFloatingAgent)
                    .frame(width: 10, height: 10)
            }
            .overlay(alignment: .topTrailing) {
                FloatingSelectionResizeHitRegion(edge: .topTrailing, cursor: .crosshair, onChanged: resizeFloatingAgent)
                    .frame(width: 10, height: 10)
            }
            .overlay(alignment: .bottomLeading) {
                FloatingSelectionResizeHitRegion(edge: .bottomLeading, cursor: .crosshair, onChanged: resizeFloatingAgent)
                    .frame(width: 10, height: 10)
            }
            .overlay(alignment: .bottomTrailing) {
                FloatingSelectionResizeHitRegion(edge: .bottomTrailing, cursor: .crosshair, onChanged: resizeFloatingAgent)
                    .frame(width: 10, height: 10)
            }
    }

    private func resizeFloatingAgent(edge: FloatingAgentResizeEdge, value: CGSize?) {
        guard let value else {
            commitResize()
            return
        }

        let session = resizeSession ?? FloatingResizeSession(
            origin: placedOrigin ?? initialOriginPoint,
            // Geometry preferences can still describe an intermediate width
            // from the previous drag. The frame's state already has its final width.
            size: CGSize(width: panelWidth, height: measuredPanelSize.height),
            feedHeight: resolvedFloatingFeedHeight
        )
        if resizeSession == nil { resizeSession = session }

        let chrome = max(80, session.size.height - session.feedHeight)
        let resized = SelectionFloatingAgentPlacement.edgeAnchoredResize(
            origin: FloatingAgentCoordinate(x: Double(session.origin.x), y: Double(session.origin.y)),
            size: FloatingAgentSize(width: Double(session.size.width), height: Double(session.size.height)),
            translation: FloatingAgentSize(
                width: Double(value.width),
                height: Double(value.height)
            ),
            canvas: FloatingAgentSize(
                width: Double(canvasSize.width),
                height: Double(canvasContentHeight)
            ),
            edge: edge,
            minimumHeight: Double(chrome) + SelectionFloatingAgentPlacement.minimumResizableContentHeight,
            maximumHeight: Double(chrome) + SelectionFloatingAgentPlacement.maximumResizableContentHeight
        )
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            let width = CGFloat(resized.size.width)
            let height = CGFloat(resized.size.height) - chrome
            let origin = CGPoint(x: resized.origin.x, y: resized.origin.y)
            if panelWidth != width { panelWidth = width }
            if resizePreviewHeight != height { resizePreviewHeight = height }
            if placedOrigin != origin { placedOrigin = origin }
        }
    }

    private func commitResize() {
        let preview = resizePreviewHeight
        let session = resizeSession
        if let height = feedHeightMeasurement.height {
            applyMeasuredFeedHeight(height)
        }
        resizeSession = nil
        resizePreviewHeight = nil
        guard let preview, let session, abs(preview - session.feedHeight) > 1 else { return }
        // No answer yet: leave the viewport on the automatic height.
        guard showsFloatingFeed else { return }
        if Double(preview) + 1 < Double(measuredFeedContentHeight) {
            userFixed = Double(preview)
            userFloor = nil
        } else {
            userFloor = Double(preview)
            userFixed = nil
        }
    }

    private func openExpandedComposer() {
        placeIfNeeded()
        withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
            interaction.floatingComposerMode = .ask
            expanded = true
            store.keepFloatingSelectionForAnswer = true
            // Do not invent a prompt or auto-send — only open a normal composer.
            store.askSelection()
            draftFocused = true
        }
        focusAskComposer()
    }

    private func focusAskComposer() {
        guard showsExpandedBody, interaction.floatingComposerMode == .ask else { return }
        draftFocused = true
    }

    /// 胶囊"记":展开共用浮层进入札记模式,不建提问线程、不带附件。
    private func openRemarkComposer() {
        placeIfNeeded()
        withAnimation(WeiBeiMotion.visibility(true, size: .medium)) {
            interaction.floatingComposerMode = .remark
            expanded = true
            store.keepFloatingSelectionForAnswer = true
        }
    }

    /// 提交札记:空输入=纯摘录;保存后收浮层,草稿清空。
    private func submitRemark() {
        guard !savingRemark, let selection = interaction.selectionContext else { return }
        savingRemark = true
        remarkSaveFailed = false
        let draft = interaction.selectionNoteDraft
        let courseID = store.activeCourseID
        Task { @MainActor in
            let saved = await store.saveSelectionRemark(draft, for: selection, courseID: courseID)
            savingRemark = false
            guard saved else { remarkSaveFailed = true; return }
            if interaction.selectionContext?.id == selection.id, interaction.selectionNoteDraft == draft {
                interaction.selectionNoteDraft = ""
                closeFloatingAgent()
            }
        }
    }

    private func openSourceReference() {
        store.openSelectedSourceReference()
    }

    private func sendDraft() {
        guard let threadID = store.activeSelectionAskThreadID else { return }
        store.submitAgentDraft(sessionID: threadID)
    }

    private func closeFloatingAgent() {
        withAnimation(WeiBeiMotion.visibility(false, size: .medium)) {
            expanded = false
            store.dismissFloatingSelectionAgent()
        }
    }

    private var initialOriginPoint: CGPoint {
        let point = SelectionFloatingAgentPlacement.initialTopLeft(
            anchor: interaction.selectionAnchor.map { FloatingAgentCoordinate(x: Double($0.x), y: Double($0.y)) },
            canvas: FloatingAgentCoordinate(x: Double(canvasSize.width), y: Double(canvasSize.height)),
            topInset: Double(topInset),
            prefersAbove: interaction.selectionAnchor?.prefersAbove == true
        )
        return CGPoint(x: point.x, y: point.y)
    }

    private func placeIfNeeded() {
        guard placedOrigin == nil else { return }
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            placedOrigin = initialOriginPoint
        }
    }

    private func setPlacedOrigin(_ origin: CGPoint) {
        // Origin is in the content area below the top bar, same space as initialTopLeft.
        let maxX = max(8, canvasSize.width - 48)
        let parked = CGPoint(
            x: min(max(8, origin.x), maxX),
            y: min(max(8, origin.y), maximumParkedY)
        )
        guard placedOrigin != parked else { return }
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            placedOrigin = parked
        }
    }
}

private struct SelectionPromptSegmentStyle: ButtonStyle {
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let highlight = configuration.isPressed ? 0.16 : hovering ? 0.08 : 0
        configuration.label
            .weiBeiText(13, weight: .medium)
            .foregroundStyle(WeiBeiTheme.ink)
            .padding(.horizontal, 12)
            .frame(minWidth: 42)
            .frame(height: 28 * max(1, textScale))
            .background(WeiBeiTheme.ink.opacity(highlight))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct FloatingResizeSession {
    var origin: CGPoint
    var size: CGSize
    var feedHeight: CGFloat
}

/// UIKit can report several layouts in a turn. Buffer their latest height without
/// publishing SwiftUI state from inside layout, then apply it once outside that pass.
private final class FloatingFeedHeightMeasurement {
    var height: CGFloat?
    var scheduled = false
}

private struct FloatingSelectionFeedHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 1 {
            value = next
        }
    }
}

private struct FloatingSelectionResizeHitRegion: View {
    let edge: FloatingAgentResizeEdge
#if targetEnvironment(macCatalyst)
    let cursor: CatalystResizeCursor
#else
    let cursor: NSCursor
#endif
    let onChanged: (FloatingAgentResizeEdge, CGSize?) -> Void
    @State private var cursorPushed = false

    var body: some View {
        Group {
#if targetEnvironment(macCatalyst)
            FloatingSelectionResizePointerRegion { onChanged(edge, $0) }
#else
            Color.clear
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            onChanged(edge, value.translation)
                        }
                        .onEnded { _ in
                            onChanged(edge, nil)
                        }
                )
#endif
        }
        .onHover { hovering in
            if hovering, !cursorPushed {
                cursor.push()
                cursorPushed = true
            } else if !hovering {
                popCursorIfNeeded()
            }
        }
        .onDisappear(perform: popCursorIfNeeded)
        .accessibilityHidden(true)
    }

    private func popCursorIfNeeded() {
        if cursorPushed {
#if targetEnvironment(macCatalyst)
            CatalystDesktopWindow.shared.popCursor()
#else
            NSCursor.pop()
#endif
            cursorPushed = false
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Native capture precedes WebKit's mouse handling. UIKit keeps the live,
/// narrow hit region; only an accepted edge owns the complete native sequence.
private struct FloatingSelectionResizePointerRegion: UIViewRepresentable {
    let onChanged: (CGSize?) -> Void

    func makeUIView(context: Context) -> PointerView { PointerView() }
    func updateUIView(_ view: PointerView, context: Context) {
        view.onChanged = onChanged
        view.synchronizeRegistration()
    }
    static func dismantleUIView(_ view: PointerView, coordinator: ()) { view.disconnect() }

    final class PointerView: UIView {
        var onChanged: ((CGSize?) -> Void)?
        private let registrationID = UUID().uuidString
        private var registered = false
        private weak var registeredWindow: UIWindow?
        private weak var registeredToolbar: NSObject?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            isUserInteractionEnabled = true
            accessibilityElementsHidden = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            synchronizeRegistration()
        }

        func synchronizeRegistration() {
            guard let window, let toolbar = window.windowScene?.titlebar?.toolbar else {
                disconnect()
                return
            }
            guard !registered || window !== registeredWindow || toolbar !== registeredToolbar else { return }
            disconnect()
            registered = true
            registeredWindow = window
            registeredToolbar = toolbar
            CatalystDesktopWindow.shared.registerFloatingResize(id: registrationID, toolbar: toolbar,
                accepts: { [weak self, weak window] point in
                    guard let self, let window, self.window === window,
                          self.registeredToolbar === window.windowScene?.titlebar?.toolbar,
                          self.point(inside: self.convert(point, from: window), with: nil) else { return false }
                    let hit = window.hitTest(point, with: nil)
                    return hit === self || hit?.isDescendant(of: self) == true
                }, changed: { [weak self] translation, finished in
                    self?.onChanged?(finished ? nil : translation)
                })
        }

        func disconnect() {
            guard registered else { return }
            registered = false
            registeredWindow = nil
            registeredToolbar = nil
            CatalystDesktopWindow.shared.unregisterFloatingResize(id: registrationID)
        }
    }
}
#endif

struct FloatingSelectionMessageBubble: View {
    @EnvironmentObject private var store: WorkspaceStore
    var message: AgentMessage
    var text: String
    var isError = false
    var isStreaming = false
    var showsThinking = false
    var activityText: String?

    private var isUser: Bool {
        message.role == .user
    }

    var body: some View {
        HStack(spacing: 0) {
            if isUser { Spacer(minLength: 32) }
            ZStack(alignment: .topLeading) {
                if isError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(text)
                            .weiBeiText(AgentChatLayoutMetrics.floatingBodyFontSize)
                            .foregroundStyle(WeiBeiTheme.failure)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .allowsHitTesting(false)
                        if AgentConnectionRecoveryView.isRelevant(message.failureKind)
                            || !AgentProviderReadiness.isReadyToChat(for: store) {
                            AgentConnectionRecoveryView(failureKind: message.failureKind)
                        }
                    }
                } else {
                    finalizedMessage
                }
                if showsThinking {
                    AgentThinkingIndicator(activityText: activityText, compact: true)
                        .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, isUser ? 10 : 0)
            .padding(.vertical, isUser ? 8 : 0)
            .background {
                if isUser {
                    RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius)
                        .fill(WeiBeiTheme.paperInset.opacity(0.38))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .padding(.vertical, 3)
    }

    private var finalizedMessage: some View {
        VStack(alignment: .leading, spacing: 8) {
            AgentMessageMarkdownText(
                text: isUser ? text : AgentNativeMessageContent.markdown(text: text, blocks: message.contentBlocks, activities: message.toolActivities),
                rendersRichMarkdown: !isUser,
                compact: true,
                isChatWideTypography: false,
                messageID: message.id,
                sources: message.sources,
                onActivateSource: { _ = store.openAgentReplySource($0) },
                isStreaming: isStreaming,
                contentBlocks: message.contentBlocks
            )
            if !isUser, AgentConnectionRecoveryView.isRelevant(message.failureKind) {
                AgentConnectionRecoveryView(failureKind: message.failureKind)
            }
        }
    }
}

/// Floating-panel message row. A single type across the generating →
/// completed flip keeps the markdown surface mounted at completion. The
/// caller passes the live streaming state only for the generating row;
/// completed rows receive `inertAgentStreamingState`, which never publishes.
#if !targetEnvironment(macCatalyst)
private struct FloatingSelectionMessageRow: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var message: AgentMessage
    @ObservedObject var streaming: AgentStreamingState
    var onQuote: (String) -> Void

    @ViewBuilder
    var body: some View {
        let isStreaming = streaming.isDisplaying(message.id)
        let text = (isStreaming && !streaming.text.isEmpty) ? streaming.text : store.agentDisplayText(for: message)
        let quoteAction: () -> Void = { onQuote(text) }
        // Keep the native body mounted while the first-token indicator is visible.
        FloatingSelectionMessageBubble(
            message: message,
            text: text,
            isError: WorkspaceStore.isAgentFailureMessage(message.text),
            isStreaming: isStreaming,
            showsThinking: message.completionState == .generating
                && !message.toolActivities.contains(where: { $0.state == .running })
                && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            activityText: streaming.activityText
        )
        .contextMenu {
            Button(action: quoteAction) {
                Label(store.ui("引用到输入框", "Quote into the input"), systemImage: "text.quote")
            }
        }
        .onAppear { store.setAgentStreamingReduceMotion(reduceMotion, in: message.origin?.chatID) }
        .onDisappear {
            if streaming.isDisplaying(message.id) {
                store.landAgentStreamingDisplayImmediately(in: message.origin?.chatID)
            }
        }
        .onChange(of: reduceMotion) { _, enabled in
            store.setAgentStreamingReduceMotion(enabled, in: message.origin?.chatID)
        }
    }
}
#endif

/// Never publishes. Completed rows observe this instead of the live
/// AgentStreamingState: @ObservedObject subscribes regardless of whether the
/// body reads the object, so pointing finished rows at the shared live state
/// would re-broadcast every token to every mounted bubble (what e058c61
/// removed). Only the generating row observes the real streaming state.
@MainActor let inertAgentStreamingState = AgentStreamingState()

/// Bubble row for one assistant/user message. A single type across the
/// generating → completed flip keeps the native body alive at completion.
private struct AgentMessageBubble: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var message: AgentMessage
    @ObservedObject var streaming: AgentStreamingState
    var isChatWideTypography = false

    var body: some View {
        let isStreaming = streaming.isDisplaying(message.id)
        AgentBubble(
            message: message,
            liveStreamingText: (isStreaming && !streaming.text.isEmpty) ? streaming.text : nil,
            liveActivityText: message.completionState == .generating ? streaming.activityText : nil,
            isStreaming: isStreaming,
            isChatWideTypography: isChatWideTypography
        )
        .onAppear { store.setAgentStreamingReduceMotion(reduceMotion, in: message.origin?.chatID) }
        .onDisappear {
            if streaming.isDisplaying(message.id) {
                store.landAgentStreamingDisplayImmediately(in: message.origin?.chatID)
            }
        }
        .onChange(of: reduceMotion) { _, enabled in
            store.setAgentStreamingReduceMotion(enabled, in: message.origin?.chatID)
        }
    }
}

struct AgentBubble: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var message: AgentMessage
    var liveStreamingText: String? = nil
    var liveActivityText: String? = nil
    var isStreaming = false
    var isChatWideTypography = false
    var showsBody = true
    @State private var hovering = false
    @State private var copiedMessage = false
    /// Copy feedback identity: a second copy within the 1.2s window re-arms the
    /// full display instead of being swallowed by the still-running first task.
    @State private var copyFeedbackGeneration = 0

    var body: some View {
        Group {
            if !showsBody {
                regularMessageContent.padding(.bottom, 28)
            } else if isUser {
                userTurn
            } else {
                assistantTurn
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !isUser && message.completionState != .generating {
                messageActionBar
                    // Keep actions close to the last rendered line.
                    .offset(x: 16, y: 2)
            }
        }
        .onHover { hovering in
            guard !isUser else { return }
            withAnimation(WeiBeiMotion.hover) {
                self.hovering = hovering
            }
        }
        .task(id: copyFeedbackGeneration) {
            guard copiedMessage else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            copiedMessage = false
        }
    }

    private var messageActionBar: some View {
        HStack(spacing: 5) {
            Button {
                copyMessage()
            } label: {
                Image(systemName: copiedMessage ? "checkmark" : "doc.on.doc")
                    .weiBeiText(12, weight: .medium)
                    .foregroundStyle(copiedMessage ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(store.ui(copiedMessage ? "已复制" : "复制消息", copiedMessage ? "Copied" : "Copy message"))
            .accessibilityLabel(store.ui(copiedMessage ? "已复制" : "复制消息", copiedMessage ? "Copied" : "Copy message"))

            if message.id == store.lastRegeneratableAgentReplyID {
                Button {
                    store.regenerateLastAssistantReply()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .weiBeiText(12, weight: .medium)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.ui("重新生成最后一条回答", "Regenerate last response"))
                .accessibilityLabel(store.ui("重新生成最后一条回答", "Regenerate last response"))
            }
        }
        .opacity(hovering || !showsBody ? 1 : 0)
        .offset(y: hovering ? 0 : -1)
        .allowsHitTesting(hovering || !showsBody)
        .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hovering)
    }

    private func copyMessage() {
        let markdown = isUser
            ? message.text
            : AgentCitationParser.parse(store.agentDisplayText(for: message)).displayText
        guard !markdown.isEmpty else { return }
#if targetEnvironment(macCatalyst)
        UIPasteboard.general.string = markdown
        copiedMessage = true
        copyFeedbackGeneration += 1
#else
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(markdown, forType: .string) {
            copiedMessage = true
            copyFeedbackGeneration += 1
        }
#endif
    }

    @ViewBuilder
    private var userTurn: some View {
        // Quiet paper chip on the right edge: role is encoded by position + surface,
        // so no "你" label, no accent rail, no messenger chrome.
        // Long material/section source strings are intentionally not shown — they clutter
        // the turn without helping the learner (navigation lives in tags / reader).
        VStack(alignment: .trailing, spacing: 4) {
            AgentMessageMarkdownText(
                text: message.text,
                rendersRichMarkdown: false
            )
            .padding(.horizontal, 15)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(userBubbleFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(userBubbleStroke, lineWidth: 1)
                    }
                    .shadow(
                        color: WeiBeiTheme.ink.opacity(store.appearanceMode.isDark ? 0.0 : (hovering ? 0.06 : 0.04)),
                        radius: hovering ? 6 : 4,
                        y: hovering ? 2 : 1.2
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .topLeading) {
                if hovering {
                    Button {
                        copyMessage()
                    } label: {
                        Image(systemName: copiedMessage ? "checkmark" : "doc.on.doc")
                            .weiBeiText(12, weight: .medium)
                            .foregroundStyle(copiedMessage ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(store.ui(copiedMessage ? "已复制" : "复制消息", copiedMessage ? "Copied" : "Copy message"))
                    .accessibilityLabel(store.ui(copiedMessage ? "已复制" : "复制消息", copiedMessage ? "Copied" : "Copy message"))
                    .offset(x: -4, y: -4)
                }
            }
            .accessibilityLabel(message.text)
            .accessibilityAction(named: Text(store.ui("复制消息", "Copy message"))) {
                copyMessage()
            }
            .weibeiHoverLift(active: hovering || copiedMessage, amount: 0.6)
            .onHover { value in
                withAnimation(WeiBeiMotion.hover) {
                    hovering = value
                }
            }
            .frame(maxWidth: 520, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var userBubbleFill: Color {
        // Same paper family as chips/panels: a slightly raised slip of paper, not a tinted chat blob.
        store.appearanceMode.isDark
            ? WeiBeiTheme.paperRaised.opacity(hovering ? 0.58 : 0.46)
            : WeiBeiTheme.paperRaised.opacity(hovering ? 1.0 : 0.96)
    }

    private var userBubbleStroke: Color {
        if copiedMessage {
            return WeiBeiTheme.accent.opacity(0.52)
        }
        return store.appearanceMode.isDark
            ? WeiBeiTheme.hairline.opacity(hovering ? 0.58 : 0.42)
            : WeiBeiTheme.hairline.opacity(hovering ? 0.52 : 0.38)
    }

    @ViewBuilder
    private var assistantTurn: some View {
        regularMessageContent
            .padding(.vertical, 10)
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var regularMessageContent: some View {
        let answerText = liveStreamingText ?? store.agentDisplayText(for: message)
        let citationParse = AgentCitationParser.parse(answerText)
        // 来源标签只承载资料编号+定位信息;点击时走正常打开逻辑,打不开有提示,无需预验证。
        let availableSources = message.sources
        let legacyCitations = citationParse.citations.filter { citation in
            switch citation.kind {
            case .material, .note, .selection:
                return false
            case .learningRecord, .learningMemory:
                return message.origin?.courseID != nil
            case .session, .discussion:
                return true
            }
        }
        let isAwaitingFirstToken = message.completionState == .generating && !message.toolActivities.contains(where: { $0.state == .running })
            && answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            if showsBody {
              ZStack(alignment: .topLeading) {
                AgentMessageMarkdownText(
                    text: AgentNativeMessageContent.markdown(text: answerText, blocks: message.contentBlocks, activities: message.toolActivities),
                    rendersRichMarkdown: true,
                    isChatWideTypography: isChatWideTypography,
                    messageID: message.id,
                    sources: availableSources,
                    onActivateSource: activateSource,
                    isStreaming: isStreaming,
                    contentBlocks: message.contentBlocks
                )
                if isAwaitingFirstToken {
                    AgentThinkingIndicator(
                        activityText: liveActivityText,
                        chatWideTypography: isChatWideTypography
                    )
                }
            }
            }
            if !availableSources.isEmpty {
                AgentReplySourceTagRow(sources: availableSources) { source in
                    activateSource(source)
                }
            }

            if !legacyCitations.isEmpty {
                AgentCitationTagRow(citations: legacyCitations) { citation in
                    activateCitation(citation)
                }
            }

            if !message.actions.isEmpty {
                ForEach(message.actions) { action in
                    AgentReplyActionCard(
                        messageID: message.id,
                        action: action
                    )
                }
            }

            if message.origin?.courseID != nil,
               let memoryUpdate = message.memoryUpdate,
               !memoryUpdate.memoryIDs.isEmpty {
                AgentReplyMemoryUpdateTag(
                    message: message,
                    update: memoryUpdate
                )
                .transition(WeiBeiTransition.floating)
            }

            if message.origin?.courseID != nil,
               let profileUpdate = message.profileUpdate,
               !profileUpdate.entryIDs.isEmpty {
                AgentReplyProfileUpdateTag(update: profileUpdate)
                    .transition(WeiBeiTransition.floating)
            }

            if message.completionState == .interrupted && !isFailureMessage {
                HStack(spacing: 6) {
                    // A3: 中断标注给出失败原因；正文已经是失败原因时不重复。
                    if let interruptedNoticeTitle {
                        Text(interruptedNoticeTitle)
                            .weiBeiText(10.5)
                            .foregroundStyle(WeiBeiTheme.secondaryInk)
                    }
                    if store.canRetryAgentRequest(
                        question: message.retryQuestion,
                        failureKind: message.failureKind,
                        sessionID: message.origin?.chatID
                    ), let question = message.retryQuestion {
                        Button(store.ui("重试", "Retry")) {
                            store.retryAgentRequest(
                                question,
                                targetCourseID: message.origin?.courseID,
                                sessionID: message.origin?.chatID
                            )
                        }
                        .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                    }
                }
                .padding(.top, 2)
            } else if isFailureMessage {
                HStack(spacing: 6) {
                    if store.canRetryAgentRequest(
                        question: message.retryQuestion,
                        failureKind: message.failureKind,
                        sessionID: message.origin?.chatID
                    ), let question = message.retryQuestion {
                        Button(store.ui("重试", "Retry")) {
                            store.retryAgentRequest(
                                question,
                                targetCourseID: message.origin?.courseID,
                                sessionID: message.origin?.chatID
                            )
                        }
                        .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
                    }
                    if let question = message.retryQuestion, !question.isEmpty {
                        Button(store.ui("回填问题", "Restore question")) {
                            if let id = message.origin?.chatID ?? store.activeStudySessionID {
                                store.replaceComposerDraft(question, for: id)
                            }
                        }
                        .buttonStyle(WeiBeiTextActionButtonStyle())
                    }
                }
                .padding(.top, 2)
            } else if message.id == store.lastUsableAgentAnswerID,
                      store.selectionContext != nil || store.canReplaceNoteSelection {
                HStack(spacing: 6) {
                    if store.selectionContext != nil {
                        Button(store.ui("放入笔记", "Add to note")) {
                            store.appendSelectionToNote()
                        }
                        .buttonStyle(WeiBeiTextActionButtonStyle())
                    }
                    if store.canReplaceNoteSelection {
                        Button(store.ui("替换", "Replace")) {
                            store.replaceSelectionWithLastAgentAnswer()
                        }
                        .buttonStyle(WeiBeiTextActionButtonStyle())
                    }
                }
                .padding(.top, 2)
            }
            if AgentConnectionRecoveryView.isRelevant(message.failureKind)
                || (isFailureMessage && !AgentProviderReadiness.isReadyToChat(for: store)) {
                AgentConnectionRecoveryView(failureKind: message.failureKind)
            }
        }
        .animation(reduceMotion ? nil : WeiBeiMotion.visibility(message.memoryUpdate != nil), value: message.memoryUpdate)
        .animation(reduceMotion ? nil : WeiBeiMotion.visibility(message.profileUpdate != nil), value: message.profileUpdate)
    }

    private func activateSource(_ source: AgentReplySource) {
        withAnimation(WeiBeiMotion.layout) {
            _ = store.openAgentReplySource(source)
        }
    }

    private func activateCitation(_ citation: AgentCitation) {
        switch citation.kind {
        case .material:
            withAnimation(WeiBeiMotion.layout) {
                _ = store.openAgentCitation(kind: "material", value: citation.value)
            }
        case .note:
            withAnimation(WeiBeiMotion.layout) {
                _ = store.openAgentCitation(kind: "note", value: citation.value)
            }
        case .selection:
            withAnimation(WeiBeiMotion.layout) {
                _ = store.openAgentCitation(kind: "selection", value: citation.value)
            }
        case .learningRecord:
            withAnimation(WeiBeiMotion.layout) {
                store.resumePreviousStudy()
            }
        case .learningMemory:
            if let courseID = message.origin?.courseID {
                withAnimation(WeiBeiMotion.visibility(true, size: .large)) {
                    store.presentCourseWorkspace(.memory, courseID: courseID)
                }
            }
        case .session, .discussion:
            break
        }
    }


    private var isUser: Bool { message.role == .user }
    private var isFailureMessage: Bool {
        message.role == .assistant && WorkspaceStore.isAgentFailureMessage(message.text)
    }

    /// A5: 停止写「已停止」；其他失败写原因。没有收到正文时不说已保留内容。
    private var interruptedNoticeTitle: String? {
        Self.interruptedNoticeTitle(for: message, language: store.interfaceLanguage)
    }

    /// 首次空回复的正文已经是错误原因；重新生成恢复旧回答时仍需另行显示原因。
    static func interruptedNoticeTitle(
        for message: AgentMessage,
        language: WeiBeiInterfaceLanguage
    ) -> String? {
        let kind = message.failureKind ?? .cancelled
        let body = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .emptyReply,
           WeiBeiInterfaceLanguage.allCases.contains(where: { body == kind.title(language: $0) }) {
            return nil
        }
        let received = !body.isEmpty
        return kind.partialFailureNotice(language: language, receivedText: received)
    }

}

// MARK: - Agent citation tags (materials / learning / selection)

/// Bracket citations Agent emits in answers, e.g. `[材料：…]`, `[学习记录：上次位置]`.
private enum AgentCitationKind: String, Equatable {
    case material
    case note
    case selection
    case learningRecord
    case learningMemory
    case session
    case discussion

    var systemImage: String {
        switch self {
        case .material: return "doc.text"
        case .note: return "note.text"
        case .selection: return "text.quote"
        case .learningRecord: return "bookmark"
        case .learningMemory: return "brain.head.profile"
        case .session, .discussion: return "bubble.left.and.bubble.right"
        }
    }

    func shortLabel(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .material: return language.text("文稿", "Document")
        case .note: return language.text("笔记", "Note")
        case .selection: return language.text("选区", "Selection")
        case .learningRecord: return language.text("学习记录", "Study record")
        case .learningMemory: return language.text("学习记忆", "Memory")
        case .session: return language.text("对话", "Chat")
        case .discussion: return language.text("问答", "Discussion")
        }
    }
}

private struct AgentCitation: Identifiable, Equatable {
    let id: String
    let kind: AgentCitationKind
    let raw: String
    let value: String

    var displayTitle: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.rawValue : trimmed
    }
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
        self.messageID = messageID
        self.action = action
        let draft = Self.noteDraft(from: action.proposedMarkdown ?? "")
        headingPrefix = draft.headingPrefix
        _title = State(initialValue: draft.title)
        _bodyText = State(initialValue: draft.body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch action.state {
            case .pending, .failed:
                editableContent
            case .executed:
                completedContent
            case .cancelled:
                cancelledContent
            }
        }
#if targetEnvironment(macCatalyst)
        .onAppear {
            if let draft = store.interaction.agentActionDrafts[action.id] {
                title = draft.title; bodyText = draft.body
            }
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                title = store.ui("整理建议", "Organization suggestion")
            }
        }
        .onChange(of: title) { _, _ in retainDraft() }
        .onChange(of: bodyText) { _, _ in retainDraft() }
#else
        .onAppear {
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                title = store.ui("整理建议", "Organization suggestion")
            }
        }
#endif
        .padding(12)
        .frame(
            maxWidth: action.state == .pending || action.state == .failed ? 600 : nil,
            alignment: .leading
        )
        .background {
            WeiBeiEtchedBackdrop(
                shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                fill: WeiBeiTheme.paperRaised.opacity(0.82),
                stroke: WeiBeiTheme.hairline.opacity(0.58),
                showsContactShadow: true
            )
        }
    }

#if targetEnvironment(macCatalyst)
    private func retainDraft() {
        store.interaction.agentActionDrafts[action.id] = (title, bodyText)
    }
#endif

    @ViewBuilder
    private var editableContent: some View {
        if action.kind == .writeNote {
            Text(store.ui("建议写入内容：", "Suggested note content:"))
                .weiBeiText(12, weight: .semibold)
                .foregroundStyle(WeiBeiTheme.ink)

            if let target = store.agentReplyActionTargetTitle(action) {
                Label(target, systemImage: "note.text")
                    .weiBeiText(10.5)
                    .foregroundStyle(WeiBeiTheme.secondaryInk)
            }

            TextField(store.ui("笔记小标题", "Note heading"), text: $title)
                .textFieldStyle(.plain)
                .weibeiInputSurface(height: 32)

            TextEditor(text: $bodyText)
                .weiBeiText(12)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .weibeiInputSurface(height: 104, horizontalPadding: 6)
        } else {
            Text(store.ui("建议建立关系：", "Suggested relation:"))
                .weiBeiText(12, weight: .semibold)
                .foregroundStyle(WeiBeiTheme.ink)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    relationNoteLabel
                    Image(systemName: "arrow.left.and.right")
                        .weiBeiText(10.5)
                        .foregroundStyle(WeiBeiTheme.tertiaryInk)
                    relationSourceLabel
                }
                VStack(alignment: .leading, spacing: 6) {
                    relationNoteLabel
                    Image(systemName: "arrow.up.and.down")
                        .weiBeiText(10.5)
                        .foregroundStyle(WeiBeiTheme.tertiaryInk)
                    relationSourceLabel
                }
            }
        }

        if let failure = action.failureMessage, !failure.isEmpty {
            Label(failure, systemImage: "exclamationmark.triangle")
                .weiBeiText(10.5)
                .foregroundStyle(WeiBeiTheme.failure)
                .fixedSize(horizontal: false, vertical: true)
        }

        if !action.evidence.isEmpty {
            Text(action.evidence.joined(separator: " · "))
                .weiBeiText(9.5)
                .foregroundStyle(WeiBeiTheme.tertiaryInk)
                .lineLimit(2)
        }

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { actionButtons }
            VStack(alignment: .leading, spacing: 6) { actionButtons }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button(action.state == .failed
            ? store.ui("重试", "Retry")
            : action.kind == .writeNote
                ? store.ui("写入笔记", "Write Note")
                : store.ui("建立关系", "Create Relation")) {
            performConfirmation()
        }
        .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
        .disabled(isWorking)

        if action.state == .failed,
           action.resultContentDigest != nil || action.createdRelationID != nil {
            Button(store.ui("撤销", "Undo")) {
                performUndo()
            }
            .buttonStyle(WeiBeiTextActionButtonStyle())
            .disabled(isWorking)
        } else {
            Button(store.ui("取消", "Cancel")) {
                isWorking = true
                Task {
                    await store.cancelAgentReplyAction(
                        messageID: messageID,
                        actionID: action.id
                    )
                    isWorking = false
                }
            }
            .buttonStyle(WeiBeiTextActionButtonStyle())
            .disabled(isWorking)
        }
    }

    private var completedContent: some View {
        HStack(spacing: 8) {
            Label(
                action.kind == .writeNote
                    ? store.ui(
                        "已写入 · \(actionIdentityTitle)",
                        "Written · \(actionIdentityTitle)"
                    )
                    : store.ui(
                        "已建立关系 · \(actionIdentityTitle)",
                        "Relation created · \(actionIdentityTitle)"
                    ),
                systemImage: "checkmark.circle"
            )
            .weiBeiText(10.5)
            .foregroundStyle(WeiBeiTheme.secondaryInk)
            .lineLimit(1)

            Spacer(minLength: 8)

            if action.kind == .writeNote || action.createdRelationID != nil {
                Button(store.ui("撤销", "Undo")) {
                    performUndo()
                }
                .buttonStyle(WeiBeiTextActionButtonStyle())
                .disabled(isWorking)
            }
        }
    }

    private var cancelledContent: some View {
        Label(
            action.resultContentDigest != nil || action.createdRelationID != nil
                ? store.ui(
                    "已撤销\(action.kind == .writeNote ? "写入" : "关系") · \(actionIdentityTitle)",
                    "Undone \(action.kind == .writeNote ? "write" : "relation") · \(actionIdentityTitle)"
                )
                : store.ui(
                    "已取消\(action.kind == .writeNote ? "写入" : "关系") · \(actionIdentityTitle)",
                    "Cancelled \(action.kind == .writeNote ? "write" : "relation") · \(actionIdentityTitle)"
                ),
            systemImage: "minus.circle"
        )
        .weiBeiText(10.5)
        .foregroundStyle(WeiBeiTheme.tertiaryInk)
        .lineLimit(1)
    }

    private var relationNoteLabel: some View {
        actionItemLabel(
            store.agentReplyActionTargetTitle(action)
                ?? store.ui("笔记已不存在", "Missing note"),
            systemImage: "note.text"
        )
    }

    private var relationSourceLabel: some View {
        actionItemLabel(
            store.agentReplyActionSourceTitle(action)
                ?? store.ui("文稿已不存在", "Missing material"),
            systemImage: "doc.text"
        )
    }

    private var actionIdentityTitle: String {
        if action.kind == .writeNote {
            return store.agentReplyActionTargetTitle(action)
                ?? store.ui("新建笔记", "New note")
        }
        let note = store.agentReplyActionTargetTitle(action)
            ?? store.ui("笔记", "note")
        let source = store.agentReplyActionSourceTitle(action)
            ?? store.ui("文稿", "material")
        return "\(note) ↔ \(source)"
    }

    private func actionItemLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .weiBeiText(10.5)
            .foregroundStyle(WeiBeiTheme.secondaryInk)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .weibeiEtchedBackground(
                fill: WeiBeiTheme.paperInset.opacity(0.34),
                stroke: WeiBeiTheme.hairline.opacity(0.3),
                cornerRadius: 8
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func performConfirmation() {
        isWorking = true
        Task {
            await store.confirmAgentReplyAction(
                messageID: messageID,
                actionID: action.id,
                proposedMarkdown: action.kind == .writeNote ? composedMarkdown : nil
            )
            isWorking = false
        }
    }

    private func performUndo() {
        isWorking = true
        Task {
            await store.undoAgentReplyAction(
                messageID: messageID,
                actionID: action.id
            )
            isWorking = false
        }
    }

    private var composedMarkdown: String {
        let body = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return body }
        guard !body.isEmpty else { return "\(headingPrefix) \(title)" }
        return "\(headingPrefix) \(title)\n\n\(body)"
    }

    private static func noteDraft(
        from markdown: String
    ) -> (headingPrefix: String, title: String, body: String) {
        var lines = markdown.components(separatedBy: .newlines)
        if let index = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("#")
        }) {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            let prefix = String(line.prefix(while: { $0 == "#" }))
            let title = line.dropFirst(prefix.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                lines.remove(at: index)
                return (
                    prefix.isEmpty ? "##" : prefix,
                    title,
                    lines.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }
        return (
            "##",
            "",
            markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

/// Memoizes display-only source and formula normalization for one message row.
/// A reference type in @State so recomputation never invalidates the view.
final class AgentMessageMarkdownMemo {
    private var key: String?
    private var display = ""
    private var finalized = ""

    func outputs(
        text: String,
        sources: [AgentReplySource],
        language: WeiBeiInterfaceLanguage
    ) -> (display: String, finalized: String) {
        let nextKey = "\(language.rawValue)|\(sources.map(\.id.uuidString).joined(separator: ","))|\(text)"
        if nextKey != key {
            let presentation = AgentReplySourceInlinePresentation(
                text: text,
                sources: sources,
                language: language
            )
            display = AgentCitationParser.parse(presentation.markdown).displayText
            finalized = AgentChatKaTeXMarkdown.protectInlineMath(
                AgentChatKaTeXMarkdown.prepare(display)
            )
            key = nextKey
        }
        return (display, finalized)
    }
}

private enum AgentCitationParser {
    /// Matches `[材料：…]` / `[学习记录：上次位置]` style Agent citation labels.
    private static let pattern = #"\[(材料|笔记|选区|学习记录|学习记忆|会话|问答)[：:]\s*([^\]\n]{1,300})\]"#
    private static let regex = try? NSRegularExpression(pattern: pattern)
    /// Tail of an unterminated citation label (`[材料：书法笔` mid-stream). The
    /// kind tokens are listed with every proper prefix so the tail is withheld
    /// from the very first character that can only belong to a citation. The
    /// whole group is optional so a lone trailing `[` is withheld too — it is
    /// either the start of a citation (kept hidden) or an ordinary bracket
    /// (reappears with the next character, one pump tick later). Ordinary
    /// brackets with non-citation content (`[x`, `[1`) never match.
    private static let trailingOpenCitation = try? NSRegularExpression(
        pattern: #"\[(?:(?:材|材料|笔|笔记|选|选区|学|学习|学习记|学习记录|学习记忆|会|会话|问|问答)[：:]?[^\]\n]*)?$"#
    )

    static func parse(_ text: String) -> (displayText: String, citations: [AgentCitation]) {
        guard let regex, text.contains("[") else {
            return (text, [])
        }
        let literals = MarkdownLiteralRanges.ranges(in: text)
        // Hide an incomplete citation while it arrives. Whitespace belongs to
        // the answer: collapsing it changes code indentation and blank lines.
        var working = text
        if let trailingOpenCitation,
           let match = trailingOpenCitation.firstMatch(in: working, range: fullNSRange(working)),
           !literals.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
           let range = Range(match.range, in: working) {
            working = String(working[..<range.lowerBound])
        }
        let nsRange = fullNSRange(working)
        var citations: [AgentCitation] = []
        var seen = Set<String>()
        let matches = regex.matches(in: working, range: nsRange).filter { match in
            !literals.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
        }
        for match in matches {
            guard let fullRange = Range(match.range, in: working),
                  let kindRange = Range(match.range(at: 1), in: working),
                  let valueRange = Range(match.range(at: 2), in: working) else { continue }
            let kindToken = String(working[kindRange])
            let value = String(working[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = String(working[fullRange])
            guard let kind = kind(from: kindToken) else { continue }
            let key = "\(kind.rawValue)|\(value)"
            guard seen.insert(key).inserted else { continue }
            citations.append(
                AgentCitation(
                    id: key,
                    kind: kind,
                    raw: raw,
                    value: value
                )
            )
        }
        var cleaned = working
        for match in matches.reversed() {
            if let range = Range(match.range, in: cleaned) { cleaned.removeSubrange(range) }
        }
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? working : cleaned, citations)
    }

    private static func fullNSRange(_ text: String) -> NSRange {
        NSRange(text.startIndex..<text.endIndex, in: text)
    }

    private static func kind(from token: String) -> AgentCitationKind? {
        switch token {
        case "材料": return .material
        case "笔记": return .note
        case "选区": return .selection
        case "学习记录": return .learningRecord
        case "学习记忆": return .learningMemory
        case "会话": return .session
        case "问答": return .discussion
        default: return nil
        }
    }
}

private struct AgentReplySourceTagRow: View {
    @EnvironmentObject private var store: WorkspaceStore
    let sources: [AgentReplySource]
    var onActivate: (AgentReplySource) -> Void
    @State private var showsMore = false

    var body: some View {
        HStack(spacing: 6) {
            if let first = sources.first {
                AgentReplySourceTag(source: first) {
                    onActivate(first)
                }
            }
            if sources.count > 1 {
                Button("+\(sources.count - 1)") {
                    showsMore.toggle()
                }
                .weiBeiText(10.5, weight: .semibold)
                .foregroundStyle(WeiBeiTheme.secondaryInk)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    WeiBeiTheme.paperInset.opacity(0.48),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(WeiBeiTheme.hairline.opacity(0.42), lineWidth: 1)
                }
                .buttonStyle(.plain)
                .help(store.ui("查看另外 \(sources.count - 1) 个来源", "View \(sources.count - 1) more sources"))
                .popover(isPresented: $showsMore, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(sources.dropFirst())) { source in
                                Button {
                                    showsMore = false
                                    onActivate(source)
                                } label: {
                                    AgentReplySourceDetail(source: source)
                                }
                                .buttonStyle(.plain)
                                if source.id != sources.last?.id {
                                    Rectangle()
                                        .fill(WeiBeiTheme.hairline.opacity(0.35))
                                        .frame(height: 0.5)
                                }
                            }
                        }
                    }
                    .frame(width: 276, height: min(CGFloat(sources.count - 1) * 58, 320))
                    .padding(.vertical, 4)
                }
                .accessibilityLabel(
                    Text(store.ui("展开另外 \(sources.count - 1) 个来源", "Expand \(sources.count - 1) more sources"))
                )
            }
        }
        .padding(.top, 2)
    }
}

private struct AgentReplySourceTag: View {
    @EnvironmentObject private var store: WorkspaceStore
    let source: AgentReplySource
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: source.kind.sourceSystemImage)
                    .weiBeiText(9.5, weight: .semibold)
                Text(label)
                    .weiBeiText(10.5, weight: .semibold)
                    .lineLimit(1)
            }
            .foregroundStyle(hovering ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                WeiBeiTheme.paperInset.opacity(hovering ? 0.58 : 0.40),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        hovering
                            ? WeiBeiTheme.accent.opacity(0.28)
                            : WeiBeiTheme.hairline.opacity(0.40),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .help(detailText)
        .onHover { hovering in
            withAnimation(WeiBeiMotion.hover) {
                self.hovering = hovering
            }
        }
        .accessibilityLabel(Text(store.ui("打开原文：\(label)", "Open source: \(label)")))
    }

    private var label: String {
        let title = source.title.count > 18
            ? String(source.title.prefix(16)) + "…"
            : source.title
        guard let position = source.positionLabel(language: store.interfaceLanguage) else {
            return title
        }
        return "\(title) · \(position)"
    }

    private var detailText: String {
        [
            source.title,
            source.positionLabel(language: store.interfaceLanguage),
            source.excerpt.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        .compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        .joined(separator: "\n")
    }
}

private struct AgentReplySourceDetail: View {
    @EnvironmentObject private var store: WorkspaceStore
    let source: AgentReplySource

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(source.title)
                    .weiBeiText(11.5, weight: .semibold)
                    .foregroundStyle(WeiBeiTheme.ink)
                    .lineLimit(1)
                if let position = source.positionLabel(language: store.interfaceLanguage) {
                    Text("·")
                        .weiBeiText(10, weight: .bold)
                        .foregroundStyle(WeiBeiTheme.tertiaryInk)
                    Text(position)
                        .weiBeiText(10.5, weight: .medium)
                        .foregroundStyle(WeiBeiTheme.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right")
                    .weiBeiText(9.5, weight: .semibold)
                    .foregroundStyle(WeiBeiTheme.accent.opacity(0.85))
            }
            let cleanExcerpt = source.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanExcerpt.isEmpty {
                Text(cleanExcerpt)
                    .weiBeiText(11)
                    .lineSpacing(2)
                    .foregroundStyle(WeiBeiTheme.secondaryInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private extension AgentReplySourceKind {
    var sourceSystemImage: String {
        switch self {
        case .discussion: return "bubble.left.and.bubble.right"
        case .material: return "doc.text"
        case .note: return "note.text"
        case .selection: return "text.quote"
        }
    }
}

private struct AgentCitationTagRow: View {
    @EnvironmentObject private var store: WorkspaceStore
    let citations: [AgentCitation]
    var onActivate: (AgentCitation) -> Void

    var body: some View {
        // Wrapping HStack via LazyVGrid-like flow using flexible chips.
        FlexibleCitationWrap(citations: citations, onActivate: onActivate)
    }
}

/// Simple left-to-right wrap without GeometryReader thrash on the chat LazyVStack.
private struct FlexibleCitationWrap: View {
    @EnvironmentObject private var store: WorkspaceStore
    let citations: [AgentCitation]
    var onActivate: (AgentCitation) -> Void

    var body: some View {
        // Single horizontal wrap via ViewThatFits-style chunking is heavy; use a
        // multi-line HStack of lines built greedily at layout time via Preference-free
        // fixed wrapping: put chips in a wrapping layout using `HStack` + multiple rows
        // computed by character budget.
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(chunkedRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row) { citation in
                        AgentCitationTag(citation: citation) {
                            onActivate(citation)
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private var chunkedRows: [[AgentCitation]] {
        var rows: [[AgentCitation]] = []
        var current: [AgentCitation] = []
        var budget: CGFloat = 0
        let rowBudget: CGFloat = 52 // approx character units per row
        for citation in citations {
            let cost = CGFloat(min(citation.displayTitle.count + 6, 28))
            if !current.isEmpty, budget + cost > rowBudget {
                rows.append(current)
                current = []
                budget = 0
            }
            current.append(citation)
            budget += cost
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }
}

private struct AgentCitationTag: View {
    @EnvironmentObject private var store: WorkspaceStore
    let citation: AgentCitation
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: citation.kind.systemImage)
                    .weiBeiText(9.5, weight: .semibold)
                Text(chipLabel)
                    .weiBeiText(10.5, weight: .semibold)
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            withAnimation(WeiBeiMotion.hover) { self.hovering = hovering }
        }
        .accessibilityLabel(Text(helpText))
    }

    private var chipLabel: String {
        let kindLabel = citation.kind.shortLabel(language: store.interfaceLanguage)
        switch citation.kind {
        case .learningRecord, .learningMemory, .session, .discussion:
            // Value is already a short kind phrase ("上次位置").
            return "\(kindLabel) · \(citation.displayTitle)"
        case .material, .note, .selection:
            let short = citation.displayTitle.count > 18
                ? String(citation.displayTitle.prefix(16)) + "…"
                : citation.displayTitle
            return "\(kindLabel) · \(short)"
        }
    }

    private var helpText: String {
        switch citation.kind {
        case .material:
            return store.ui("打开文稿：\(citation.displayTitle)", "Open document: \(citation.displayTitle)")
        case .note:
            return store.ui("打开笔记：\(citation.displayTitle)", "Open note: \(citation.displayTitle)")
        case .selection:
            return store.ui("查看选区：\(citation.displayTitle)", "Open selection: \(citation.displayTitle)")
        case .learningRecord:
            return store.ui("回到上次学习位置", "Resume last study location")
        case .learningMemory:
            return store.ui("查看学习记忆", "Open study memory")
        case .session:
            return store.ui("当前对话", "Current chat")
        case .discussion:
            return store.ui("问答引用", "Discussion citation")
        }
    }

    private var foreground: Color {
        switch citation.kind {
        case .material:
            return hovering ? WeiBeiTheme.moss : WeiBeiTheme.moss.opacity(0.92)
        case .note:
            return hovering ? WeiBeiTheme.link : WeiBeiTheme.link.opacity(0.90)
        case .selection:
            return hovering ? WeiBeiTheme.accent : WeiBeiTheme.accent.opacity(0.88)
        case .learningRecord:
            return hovering ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk
        case .learningMemory:
            return hovering ? WeiBeiTheme.secondaryInk : WeiBeiTheme.tertiaryInk
        case .session, .discussion:
            return WeiBeiTheme.tertiaryInk
        }
    }

    private var background: Color {
        switch citation.kind {
        case .material:
            return WeiBeiTheme.moss.opacity(hovering ? 0.14 : 0.09)
        case .note:
            return WeiBeiTheme.link.opacity(hovering ? 0.12 : 0.07)
        case .selection:
            return WeiBeiTheme.accentSoft.opacity(hovering ? 0.55 : 0.38)
        case .learningRecord:
            return WeiBeiTheme.paperInset.opacity(hovering ? 0.55 : 0.38)
        case .learningMemory:
            return WeiBeiTheme.paperInset.opacity(hovering ? 0.42 : 0.28)
        case .session, .discussion:
            return WeiBeiTheme.paperInset.opacity(0.22)
        }
    }

    private var border: Color {
        switch citation.kind {
        case .material:
            return WeiBeiTheme.moss.opacity(hovering ? 0.34 : 0.20)
        case .note:
            return WeiBeiTheme.link.opacity(hovering ? 0.32 : 0.18)
        case .selection:
            return WeiBeiTheme.accent.opacity(hovering ? 0.36 : 0.22)
        case .learningRecord, .learningMemory, .session, .discussion:
            return WeiBeiTheme.hairline.opacity(hovering ? 0.55 : 0.36)
        }
    }
}

private struct AgentChatLayoutWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private extension EnvironmentValues {
    var agentChatLayoutWidth: CGFloat {
        get { self[AgentChatLayoutWidthKey.self] }
        set { self[AgentChatLayoutWidthKey.self] = newValue }
    }
}

private struct AgentScrollMetrics: Equatable {
    let distanceFromTop: CGFloat
    let distanceFromBottom: CGFloat
    let visibleHeight: CGFloat
    let isUserScrolling: Bool
    let isScrollingTowardTop: Bool
}

/// Reads the enclosing scroll view's position and user scroll direction.
#if !targetEnvironment(macCatalyst)
private struct AgentScrollDistanceProbe: NSViewRepresentable {
    var onChange: (AgentScrollMetrics) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onChange = onChange
    }

    final class ProbeView: NSView {
        var onChange: ((AgentScrollMetrics) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var lastReported: AgentScrollMetrics?
        private var isUserScrolling = false
        private var isScrollingTowardTop = false
        private var previousDistanceFromTop: CGFloat?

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
            guard window != nil, let scrollView = enclosingScrollView else { return }
            let clipView = scrollView.contentView
            clipView.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                self?.report()
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                self?.isUserScrolling = true
                self?.isScrollingTowardTop = false
                self?.report()
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                // The clip view may stop sending bounds changes exactly at its
                // top edge. Flush that final user-directed position first.
                self?.report(force: true)
                self?.isUserScrolling = false
                self?.isScrollingTowardTop = false
                self?.report(force: true)
            })
            report()
        }

        private func report(force: Bool = false) {
            guard let scrollView = enclosingScrollView,
                  let documentView = scrollView.documentView else { return }
            let visible = scrollView.documentVisibleRect
            let distanceFromTop: CGFloat = documentView.isFlipped
                ? max(visible.minY - documentView.bounds.minY, 0)
                : max(documentView.bounds.maxY - visible.maxY, 0)
            let distanceFromBottom: CGFloat = documentView.isFlipped
                ? max(documentView.bounds.maxY - visible.maxY, 0)
                : max(visible.minY - documentView.bounds.minY, 0)
            if isUserScrolling, let previousDistanceFromTop,
               abs(distanceFromTop - previousDistanceFromTop) > 0.5 {
                isScrollingTowardTop = distanceFromTop < previousDistanceFromTop
            }
            previousDistanceFromTop = distanceFromTop
            let metrics = AgentScrollMetrics(
                distanceFromTop: distanceFromTop,
                distanceFromBottom: distanceFromBottom,
                visibleHeight: visible.height,
                isUserScrolling: isUserScrolling,
                isScrollingTowardTop: isScrollingTowardTop
            )
            if !force, let lastReported,
               abs(metrics.distanceFromTop - lastReported.distanceFromTop) <= 8,
               abs(metrics.distanceFromBottom - lastReported.distanceFromBottom) <= 8,
               abs(metrics.visibleHeight - lastReported.visibleHeight) <= 8,
               metrics.isUserScrolling == lastReported.isUserScrolling,
               metrics.isScrollingTowardTop == lastReported.isScrollingTowardTop {
                return
            }
            lastReported = metrics
            onChange?(metrics)
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            isUserScrolling = false
            isScrollingTowardTop = false
            previousDistanceFromTop = nil
            lastReported = nil
        }

        deinit {
            removeObservers()
        }
    }
}

#endif

/// Assistant text shares one native document across live, saved and floating conversations.
private struct AgentMessageMarkdownText: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.agentChatLayoutWidth) private var layoutWidth
    @Environment(\.weiBeiTextScale) private var textScale
    var text: String
    var rendersRichMarkdown: Bool
    var compact = false
    var isChatWideTypography = false
    var messageID: UUID? = nil
    var sources: [AgentReplySource] = []
    var onActivateSource: (AgentReplySource) -> Void = { _ in }
    var isStreaming = false
    var contentBlocks: [AgentMessageContentBlock] = []
    @State private var expandedSourceURL: String?
    @State private var imageHandler = MarkdownImageSchemeHandler()
    @State private var markdownMemo = AgentMessageMarkdownMemo()

    private var sourcePresentation: AgentReplySourceInlinePresentation {
        AgentReplySourceInlinePresentation(text: text, sources: sources, language: store.interfaceLanguage)
    }

    private var preparedMarkdown: String {
        markdownMemo.outputs(text: text, sources: sources, language: store.interfaceLanguage).finalized
    }

    var body: some View {
        Group {
            if rendersRichMarkdown {
#if targetEnvironment(macCatalyst)
                CatalystRichAnswer(
                    markdown: preparedMarkdown,
                    fontSize: bodyFontSize,
                    appearanceMode: store.appearanceMode,
                    messageID: messageID,
                    contentBlocks: contentBlocks,
                    openLink: openLink
                )
#else
                plainText
#endif
            } else {
                plainText
            }
        }
        .modifier(AgentMessageTextWidthModifier(fillsReadingColumn: rendersRichMarkdown))
        .popover(isPresented: Binding(
            get: { expandedSourceURL != nil },
            set: { if !$0 { expandedSourceURL = nil } }
        ), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(expandedSources) { source in
                    Button {
                        expandedSourceURL = nil
                        onActivateSource(source)
                    } label: { AgentReplySourceDetail(source: source) }
                    .buttonStyle(.plain)
                    if source.id != expandedSources.last?.id {
                        Rectangle()
                            .fill(WeiBeiTheme.hairline.opacity(0.35))
                            .frame(height: 0.5)
                    }
                }
            }
            .frame(width: 276)
            .padding(.vertical, 4)
        }
    }

    private var bodyFontSize: CGFloat {
        (compact ? AgentChatLayoutMetrics.floatingBodyFontSize : (isChatWideTypography ? 16 : 14)) * textScale
    }

    private var expandedSources: [AgentReplySource] {
        expandedSourceURL.flatMap(sourcePresentation.additionalSources(for:)) ?? []
    }

    private func openLink(_ url: URL) {
        if let source = sourcePresentation.source(for: url) {
            onActivateSource(source)
        } else if !sourcePresentation.additionalSources(for: url).isEmpty {
            expandedSourceURL = url.absoluteString
        } else if url.scheme == "weibei-note" {
            store.openOrCreateWikiNote(title: String(url.absoluteString.dropFirst("weibei-note:".count)).removingPercentEncoding ?? url.path)
        } else if url.scheme == "weibei-source" {
            store.openSourceReference(String(url.absoluteString.dropFirst("weibei-source:".count)).removingPercentEncoding ?? url.path)
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
#if targetEnvironment(macCatalyst)
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
#else
            NSWorkspace.shared.open(url)
#endif
        } else {
            imageHandler.update(markdownBaseURLString: store.currentMarkdownBaseURL?.absoluteString ?? "",
                attachmentDirectory: store.currentAttachmentDirectory,
                appearanceMode: store.appearanceMode, interfaceLanguage: store.interfaceLanguage)
            if let imageURL = imageHandler.validatedLocalImageURL(source: url.absoluteString) {
    #if targetEnvironment(macCatalyst)
            _ = CatalystDesktopWindow.shared.open(imageURL)
#else
            NSWorkspace.shared.open(imageURL)
#endif
            }
        }
    }

    private var plainText: some View {
        Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
            .weiBeiText(compact ? AgentChatLayoutMetrics.floatingUserFontSize : 14.5)
            .lineSpacing(compact ? 4.2 : 4.5)
            .foregroundStyle(WeiBeiTheme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.disabled)
    }
}

private struct AgentMessageTextWidthModifier: ViewModifier {
    let fillsReadingColumn: Bool

    func body(content: Content) -> some View {
        if fillsReadingColumn {
            content.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Hug text width (wraps within the bubble's maxWidth: 520), not a full-width bar.
            content
        }
    }
}

private struct AgentLiveResponse: View {
    @ObservedObject var streaming: AgentStreamingState
    var isChatWideTypography = false
    var compact = false

    @ViewBuilder
    var body: some View {
        if streaming.text.isEmpty {
            AgentThinkingIndicator(
                activityText: streaming.activityText,
                chatWideTypography: isChatWideTypography,
                compact: compact
            )
                .id(compact ? "selection-float-thinking" : "agent-thinking")
                .padding(.vertical, compact ? 4 : 0)
        } else {
            AgentStreamingResponse(
                text: streaming.text,
                isChatWideTypography: isChatWideTypography,
                compact: compact
            )
            .id(compact ? "selection-float-streaming" : "agent-streaming-response")
        }
    }
}

/// Product loading motion — 「行文进行中 V3」.
/// Driven solely by `AgentStreamingState.activityText` (no demo status carousel).
///
/// Hang-proof: motion runs in a fixed-size `NSView` + `CADisplayLink` that only
/// `setNeedsDisplay()`. It never enters SwiftUI `TimelineView`, so parent
/// `ScrollView` / `LazyVStack` do not re-run `sizeThatFits` every frame
/// (that thrash was freezing the app after a couple of scrolls).
///
/// Geometry: accent orbit keeps equal padding on all four sides of the status text.
///
/// Model (view coords, flipped):
/// ```
/// ┌──────── path (stroke centerline) ────────┐
/// │  pad                                     │
/// │     ┌──── glyph / line box ────┐         │
/// │ pad │  加载词                  │ pad     │
/// │     └──────────────────────────┘         │
/// │  pad                                     │
/// └──────────────────────────────────────────┘
/// ```
/// `orbitPadding` is the clear gap from the line-box edge to the stroke *centerline*
/// on every side. Half the stroke width sits outside that centerline, so the view
/// grows by `lineWidth` total to avoid clipping.
struct AgentThinkingIndicator: View {
    @EnvironmentObject private var store: WorkspaceStore
    var activityText: String?
    /// Match the native answer text in wide and compact conversation surfaces.
    var chatWideTypography = false
    var compact = false
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var cachedText = ""
    @State private var cachedTextWidth: CGFloat = 1
    @State private var motionEpoch = Date()
    @State private var lastStatusSwitch = Date.distantPast
    @State private var statusSwitchTask: Task<Void, Never>?

    private static let minimumStatusHold: TimeInterval = 0.6

    /// Same font bases and user text scale as the answer body.
    private static let chatWideFontSize: CGFloat = 16
    private var baseFontSize: CGFloat {
        compact ? AgentChatLayoutMetrics.floatingBodyFontSize : (chatWideTypography ? Self.chatWideFontSize : 14)
    }
    /// Single source for measure + line box + AppKit painting. Drawing at a
    /// different size than the measured width is what made the orbit sit far
    /// from the text on the right and close on the left.
    private var scaledFontSize: CGFloat { baseFontSize * max(0.1, textScale) }
    /// Clear gap from line-box edge → stroke centerline (all four sides).
    private static let orbitPadding: CGFloat = 6.5
    private static let lineWidth: CGFloat = 1.25
    /// Line box height matches the font’s typographic bounds so top/bottom pad stay equal.
    private var textLineHeight: CGFloat {
        let font = WeiBeiPlatformFont.systemFont(ofSize: scaledFontSize, weight: .medium)
        return max(1, ceil(font.ascender - font.descender))
    }
    /// Outer view size = line box + equal pad on both sides + half stroke outside the path.
    private static var pathOuterInset: CGFloat { orbitPadding + lineWidth / 2 }
    private var pathHeight: CGFloat { textLineHeight + Self.pathOuterInset * 2 }

    private var statusText: String {
        activityText ?? store.ui("正在思考", "Thinking")
    }

    var body: some View {
        let text = cachedText.isEmpty ? statusText : cachedText
        let textWidth = max(1, cachedTextWidth)
        let orbitWidth = textWidth + Self.pathOuterInset * 2

        Group {
            if reduceMotion {
                Text(text)
                    .weiBeiText(baseFontSize, weight: .medium)
                    .foregroundStyle(WeiBeiTheme.ink.opacity(0.93))
                    .lineLimit(1)
                    .frame(width: textWidth, height: textLineHeight, alignment: .leading)
                    .padding(Self.pathOuterInset)
            } else {
                // AppKit host: fixed intrinsic size; ticks only repaint the NSView.
                AgentThinkingOrbitHost(
                    text: text,
                    textWidth: textWidth,
                    orbitWidth: orbitWidth,
                    pathHeight: pathHeight,
                    orbitPadding: Self.orbitPadding,
                    textLineHeight: textLineHeight,
                    lineWidth: Self.lineWidth,
                    fontSize: scaledFontSize,
                    motionEpoch: motionEpoch,
                    appearanceMode: store.appearanceMode
                )
                .frame(width: orbitWidth, height: pathHeight, alignment: .leading)
                .allowsHitTesting(false)
            }
        }
        .frame(width: orbitWidth, height: pathHeight, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .offset(x: -Self.pathOuterInset)
#if WEIBEI_ACCEPTANCE_CHECKS
        .background(AccessibilityFrameProbe(identifier: "agent-thinking-status-layout")
            .allowsHitTesting(false).accessibilityHidden(true))
#endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .onAppear {
            refreshCache(for: statusText)
            motionEpoch = Date()
            // The 600ms hold starts with the first status: without this the second
            // status (elapsed = ∞ vs distantPast) would immediately stomp the first.
            lastStatusSwitch = Date()
        }
        .onDisappear {
            statusSwitchTask?.cancel()
        }
        .onChange(of: statusText) { _, newText in
            // Hold each status >=600ms — rapid tool churn restarted the orbit
            // every few frames and read as flicker instead of progress.
            statusSwitchTask?.cancel()
            let now = Date()
            let elapsed = now.timeIntervalSince(lastStatusSwitch)
            if elapsed >= Self.minimumStatusHold {
                lastStatusSwitch = now
                refreshCache(for: newText)
                motionEpoch = Date()
                return
            }
            let delay = Self.minimumStatusHold - elapsed
            statusSwitchTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                lastStatusSwitch = Date()
                refreshCache(for: statusText)
                motionEpoch = Date()
            }
        }
        .onChange(of: textScale) { _, _ in
            // ⌘± tier change: re-measure the box at the new size so the orbit
            // keeps equal padding; the motion phase itself is untouched.
            refreshCache(for: statusText)
        }
    }

    private func refreshCache(for text: String) {
        cachedText = text
        cachedTextWidth = Self.measuredWidth(for: text, fontSize: scaledFontSize)
    }

    private static func measuredWidth(for text: String, fontSize: CGFloat) -> CGFloat {
        let font = WeiBeiPlatformFont.systemFont(ofSize: fontSize, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: font])
        return max(1, ceil(size.width))
    }
}

/// Bridges V3 orbit motion into AppKit so SwiftUI layout never sees per-frame updates.
private struct AgentThinkingOrbitHost: OrbitRepresentable {
    let text: String
    let textWidth: CGFloat
    let orbitWidth: CGFloat
    let pathHeight: CGFloat
    let orbitPadding: CGFloat
    let textLineHeight: CGFloat
    let lineWidth: CGFloat
    /// Already scaled by the ⌘± tier — the same size used to measure `textWidth`.
    let fontSize: CGFloat
    let motionEpoch: Date
    let appearanceMode: WeiBeiAppearanceMode

#if targetEnvironment(macCatalyst)
    func makeUIView(context: Context) -> AgentThinkingOrbitNSView { makeOrbit(context: context) }
    func updateUIView(_ view: AgentThinkingOrbitNSView, context: Context) { updateOrbit(view, context: context) }
#else
    func makeNSView(context: Context) -> AgentThinkingOrbitNSView { makeOrbit(context: context) }
    func updateNSView(_ view: AgentThinkingOrbitNSView, context: Context) { updateOrbit(view, context: context) }
#endif
    private func makeOrbit(context: Context) -> AgentThinkingOrbitNSView {
        let view = AgentThinkingOrbitNSView()
#if targetEnvironment(macCatalyst)
        view.isOpaque = false
#else
        view.wantsLayer = true
#endif
        view.apply(
            text: text,
            textWidth: textWidth,
            orbitWidth: orbitWidth,
            pathHeight: pathHeight,
            orbitPadding: orbitPadding,
            textLineHeight: textLineHeight,
            lineWidth: lineWidth,
            fontSize: fontSize,
            motionEpoch: motionEpoch,
            appearanceMode: appearanceMode
        )
        return view
    }

    /// Fixed orbit size — never ask AppKit for fittingSize during agent-send layout storms.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: AgentThinkingOrbitNSView,
        context: Context
    ) -> CGSize? {
        CGSize(width: max(orbitWidth, 1), height: max(pathHeight, 1))
    }

    private func updateOrbit(_ nsView: AgentThinkingOrbitNSView, context: Context) {
        nsView.apply(
            text: text,
            textWidth: textWidth,
            orbitWidth: orbitWidth,
            pathHeight: pathHeight,
            orbitPadding: orbitPadding,
            textLineHeight: textLineHeight,
            lineWidth: lineWidth,
            fontSize: fontSize,
            motionEpoch: motionEpoch,
            appearanceMode: appearanceMode
        )
    }
}

/// Fixed-size AppKit painter for 「行文进行中 V3」: reveal + first-pass underline + TextOrbitSegment.
/// Text sits in a line box; orbit stroke centerline keeps equal `orbitPadding` on all four sides.
final class AgentThinkingOrbitNSView: OrbitPlatformView {
    private static let segmentLength: CGFloat = 10
    private static let firstPassDuration = TextOrbitSegment.firstPassDuration

    private var statusText = ""
    private var textWidth: CGFloat = 1
    private var orbitWidth: CGFloat = 1
    private var pathHeight: CGFloat = 26
    private var orbitPadding: CGFloat = 5.5
    private var textLineHeight: CGFloat = 15
    private var lineWidth: CGFloat = 1.25
    /// Painted at the caller-measured size — a divergent local constant here is
    /// what made the right gap ~10pt wider than the left.
    private var fontSize: CGFloat = 16
    private var motionEpoch = Date()
    private var appearanceMode: WeiBeiAppearanceMode = .paper
    private var displayLink: CADisplayLink?

#if !targetEnvironment(macCatalyst)
    override var isFlipped: Bool { true }
#endif
    override var intrinsicContentSize: CGSize {
        CGSize(width: orbitWidth, height: pathHeight)
    }

    deinit {
        stopDisplayLink()
    }

#if targetEnvironment(macCatalyst)
    override func didMoveToWindow() { super.didMoveToWindow(); updateWindow() }
#else
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateWindow() }
#endif
    private func updateWindow() {
        if window != nil {
            startDisplayLink()
        } else {
            stopDisplayLink()
        }
    }

    func apply(
        text: String,
        textWidth: CGFloat,
        orbitWidth: CGFloat,
        pathHeight: CGFloat,
        orbitPadding: CGFloat,
        textLineHeight: CGFloat,
        lineWidth: CGFloat,
        fontSize: CGFloat,
        motionEpoch: Date,
        appearanceMode: WeiBeiAppearanceMode
    ) {
        let sizeChanged = abs(self.orbitWidth - orbitWidth) > 0.5
            || abs(self.pathHeight - pathHeight) > 0.5
        statusText = text
        self.textWidth = max(1, textWidth)
        self.orbitWidth = max(1, orbitWidth)
        self.pathHeight = max(1, pathHeight)
        self.orbitPadding = max(1, orbitPadding)
        self.textLineHeight = max(1, textLineHeight)
        self.lineWidth = max(0.5, lineWidth)
        self.fontSize = max(1, fontSize)
        self.motionEpoch = motionEpoch
        self.appearanceMode = appearanceMode
        if sizeChanged {
            invalidateIntrinsicContentSize()
        }
        // Paint only — do not call setNeedsLayout / invalidate parent SwiftUI layout.
#if targetEnvironment(macCatalyst)
        setNeedsDisplay()
#else
        needsDisplay = true
#endif
        if window != nil {
            startDisplayLink()
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
#if targetEnvironment(macCatalyst)
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayTick))
#else
        let link = displayLink(target: self, selector: #selector(handleDisplayTick))
#endif
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayTick() {
        // Local repaint only. Never touch SwiftUI state from here.
#if targetEnvironment(macCatalyst)
        setNeedsDisplay()
#else
        needsDisplay = true
#endif
    }

    override func draw(_ dirtyRect: CGRect) {
#if targetEnvironment(macCatalyst)
        guard let context = UIGraphicsGetCurrentContext() else { return }
#else
        guard let context = NSGraphicsContext.current?.cgContext else { return }
#endif
        let bounds = CGRect(x: 0, y: 0, width: orbitWidth, height: pathHeight)
        context.clear(bounds)

        let elapsed = max(0, Date().timeIntervalSince(motionEpoch))
        let reveal = TextOrbitSegment.revealProgress(at: elapsed)
        let firstPass = elapsed < Self.firstPassDuration
        let cursorProgress = firstPass ? reveal : 1
        let overlap = elapsed - Self.firstPassDuration * (0.82 / 0.88)
        let cursorOpacity = WeiBeiMotionTokens.easeOut.progress(reveal / 0.14)
            * (1 - WeiBeiMotionTokens.easeIn.progress(overlap / WeiBeiMotionTokens.durationSmExit))
        let orbitOpacity = WeiBeiMotionTokens.easeOut.progress(overlap / WeiBeiMotionTokens.durationSm)
        let orbitProgress = TextOrbitSegment.orbitProgress(at: elapsed)

        let ink = WeiBeiNativePalette.ink(for: appearanceMode).withAlphaComponent(0.93)
        let dim = WeiBeiNativePalette.tertiaryInk(for: appearanceMode).withAlphaComponent(0.70)
        let accent = WeiBeiNativePalette.accent(for: appearanceMode).withAlphaComponent(0.82)

        let font = WeiBeiPlatformFont.systemFont(ofSize: fontSize, weight: .medium)
        // Line box inset so every side has the same gap to the stroke centerline.
        // view edge → stroke center = lineWidth/2
        // stroke center → line box edge = orbitPadding
        let contentOrigin = orbitPadding + lineWidth / 2
        let textRect = CGRect(
            x: contentOrigin,
            y: contentOrigin,
            width: textWidth,
            height: textLineHeight
        )
        // draw(in:) top-aligns in the flipped line box. Line-box height == ascender−descender,
        // so ink fills the box and all four sides keep the same gap to the stroke centerline.
        // Do not add capHeight/descender fudge — that broke equal top/bottom padding.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byClipping
        let dimAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: dim,
            .paragraphStyle: paragraph
        ]
        (statusText as NSString).draw(in: textRect, withAttributes: dimAttributes)

        if reveal > 0.001 {
            context.saveGState()
            context.clip(
                to: CGRect(
                    x: textRect.minX,
                    y: 0,
                    width: textWidth * CGFloat(reveal),
                    height: pathHeight
                )
            )
            let inkAttributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: ink,
                .paragraphStyle: paragraph
            ]
            (statusText as NSString).draw(in: textRect, withAttributes: inkAttributes)
            context.restoreGState()
        }

        // First-pass proofread line: center of the bottom equal-padding band.
        if cursorOpacity > 0.01 {
            let bottomBandCenterY = textRect.maxY + orbitPadding / 2
            let x = textRect.minX + max(0, (textWidth - Self.segmentLength) * CGFloat(cursorProgress))
            let y = bottomBandCenterY - lineWidth / 2
            let segment = CGRect(x: x, y: y, width: Self.segmentLength, height: lineWidth)
            context.saveGState()
            context.setAlpha(CGFloat(cursorOpacity))
            context.setFillColor(accent.cgColor)
            let path = CGPath(
                roundedRect: segment,
                cornerWidth: lineWidth / 2,
                cornerHeight: lineWidth / 2,
                transform: nil
            )
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }

        // Orbit stroke centerline: equal orbitPadding from the line box on all four sides.
        if orbitOpacity > 0.01 {
            context.saveGState()
            context.setAlpha(CGFloat(orbitOpacity))
            TextOrbitSegment.stroke(
                progress: orbitProgress,
                width: orbitWidth,
                height: pathHeight,
                segmentLength: Self.segmentLength,
                lineWidth: lineWidth,
                color: accent,
                in: context
            )
            context.restoreGState()
        }
    }
}

/// Short accent segment orbiting a measured text box (V3 path geometry).
/// Pure geometry/paint helper — not a SwiftUI View — so it cannot thrash ScrollView layout.
enum TextOrbitSegment {
    private static let firstPassDelay: TimeInterval = 0.10
    static let firstPassDuration = firstPassDelay + WeiBeiMotionTokens.durationLg
    static let orbitDuration: TimeInterval = 2.25

    static func revealProgress(at elapsed: TimeInterval) -> Double {
        WeiBeiMotionTokens.easeOut.progress((elapsed - firstPassDelay) / WeiBeiMotionTokens.durationLg)
    }

    static func orbitProgress(at elapsed: TimeInterval) -> Double {
        guard elapsed >= firstPassDuration else { return 0 }
        let t = (elapsed - firstPassDuration) / orbitDuration
        let remainder = t.truncatingRemainder(dividingBy: 1)
        return remainder >= 0 ? remainder : remainder + 1
    }

    static func stroke(
        progress: Double,
        width: CGFloat,
        height: CGFloat,
        segmentLength: CGFloat,
        lineWidth: CGFloat,
        color: WeiBeiPlatformColor,
        in context: CGContext
    ) {
        let normalized = CGFloat(((progress.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1))
        let perimeter = TextOrbitPath.estimatedPerimeter(width: width, height: height, lineWidth: lineWidth)
        let fraction = min(0.08, segmentLength / max(1, perimeter))
        let end = normalized + fraction
        let fullPath = TextOrbitPath.cgPath(width: width, height: height, lineWidth: lineWidth)

        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        if end <= 1 {
            strokeTrimmed(fullPath, from: normalized, to: end, in: context)
        } else {
            strokeTrimmed(fullPath, from: normalized, to: 1, in: context)
            strokeTrimmed(fullPath, from: 0, to: end - 1, in: context)
        }
    }

    private static func strokeTrimmed(_ path: CGPath, from start: CGFloat, to end: CGFloat, in context: CGContext) {
        guard end > start else { return }
        let trimmed = path.trimmedPath(from: start, to: end)
        context.addPath(trimmed)
        context.strokePath()
    }
}

/// V3 orbit geometry: rounded rectangle starting bottom-right, clockwise.
/// Path centerline sits `lineWidth/2` inside the view so the stroke is fully visible
/// and the clear gap to the text line box is equal on all four sides.
enum TextOrbitPath {
    /// Matches AgentThinkingOrbitNSView lineWidth default; stroke() passes the live width via inset.
    static let defaultLineWidth: CGFloat = 1.25

    static func estimatedPerimeter(width: CGFloat, height: CGFloat, lineWidth: CGFloat = defaultLineWidth) -> CGFloat {
        let inset = lineWidth / 2
        let radius: CGFloat = 3
        let w = max(1, width - inset * 2)
        let h = max(1, height - inset * 2)
        return max(1, 2 * (w + h) - 8 * radius + 2 * .pi * radius)
    }

    static func cgPath(width: CGFloat, height: CGFloat, lineWidth: CGFloat = defaultLineWidth) -> CGPath {
        // Stroke centerline inset = half line width → equal visual margins when text box
        // is placed at (pad + lineWidth/2) with the same pad on every side.
        let inset = lineWidth / 2
        let radius: CGFloat = 3
        let minX = inset
        let maxX = width - inset
        let minY = inset
        let maxY = height - inset

        let path = CGMutablePath()
        path.move(to: CGPoint(x: maxX - radius, y: maxY))
        path.addQuadCurve(to: CGPoint(x: maxX, y: maxY - radius), control: CGPoint(x: maxX, y: maxY))
        path.addLine(to: CGPoint(x: maxX, y: minY + radius))
        path.addQuadCurve(to: CGPoint(x: maxX - radius, y: minY), control: CGPoint(x: maxX, y: minY))
        path.addLine(to: CGPoint(x: minX + radius, y: minY))
        path.addQuadCurve(to: CGPoint(x: minX, y: minY + radius), control: CGPoint(x: minX, y: minY))
        path.addLine(to: CGPoint(x: minX, y: maxY - radius))
        path.addQuadCurve(to: CGPoint(x: minX + radius, y: maxY), control: CGPoint(x: minX, y: maxY))
        path.addLine(to: CGPoint(x: maxX - radius, y: maxY))
        path.closeSubpath()
        return path
    }
}

private extension CGPath {
    /// Approximate trim for a closed path by walking the flattened polyline.
    func trimmedPath(from start: CGFloat, to end: CGFloat) -> CGPath {
        let points = flattenedPoints()
        guard points.count >= 2 else { return self }

        var lengths: [CGFloat] = [0]
        var total: CGFloat = 0
        for index in 1..<points.count {
            total += hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y)
            lengths.append(total)
        }
        guard total > 0 else { return self }

        let startDistance = max(0, min(1, start)) * total
        let endDistance = max(0, min(1, end)) * total
        guard endDistance > startDistance else { return CGMutablePath() }

        let result = CGMutablePath()
        var started = false
        for index in 1..<points.count {
            let segmentStart = lengths[index - 1]
            let segmentEnd = lengths[index]
            if segmentEnd < startDistance { continue }
            if segmentStart > endDistance { break }

            let fromT = segmentEnd == segmentStart
                ? 0
                : max(0, (startDistance - segmentStart) / (segmentEnd - segmentStart))
            let toT = segmentEnd == segmentStart
                ? 1
                : min(1, (endDistance - segmentStart) / (segmentEnd - segmentStart))
            let p0 = points[index - 1]
            let p1 = points[index]
            let fromPoint = CGPoint(
                x: p0.x + (p1.x - p0.x) * fromT,
                y: p0.y + (p1.y - p0.y) * fromT
            )
            let toPoint = CGPoint(
                x: p0.x + (p1.x - p0.x) * toT,
                y: p0.y + (p1.y - p0.y) * toT
            )
            if !started {
                result.move(to: fromPoint)
                started = true
            }
            result.addLine(to: toPoint)
        }
        return result
    }

    func flattenedPoints() -> [CGPoint] {
        var points: [CGPoint] = []
        applyWithBlock { elementPointer in
            Self.appendFlattened(element: elementPointer.pointee, into: &points)
        }
        return points
    }

    private static func appendFlattened(element: CGPathElement, into points: inout [CGPoint]) {
        switch element.type {
        case .moveToPoint:
            points.append(element.points[0])
        case .addLineToPoint:
            points.append(element.points[0])
        case .addQuadCurveToPoint:
            appendQuad(
                from: points.last ?? element.points[1],
                control: element.points[0],
                to: element.points[1],
                into: &points
            )
        case .addCurveToPoint:
            appendCubic(
                from: points.last ?? element.points[2],
                c1: element.points[0],
                c2: element.points[1],
                to: element.points[2],
                into: &points
            )
        case .closeSubpath:
            if let first = points.first {
                points.append(first)
            }
        @unknown default:
            break
        }
    }

    private static func appendQuad(
        from start: CGPoint,
        control: CGPoint,
        to end: CGPoint,
        into points: inout [CGPoint]
    ) {
        for step in 1...8 {
            let t = CGFloat(step) / 8
            let mt = 1 - t
            let x = mt * mt * start.x + 2 * mt * t * control.x + t * t * end.x
            let y = mt * mt * start.y + 2 * mt * t * control.y + t * t * end.y
            points.append(CGPoint(x: x, y: y))
        }
    }

    private static func appendCubic(
        from start: CGPoint,
        c1: CGPoint,
        c2: CGPoint,
        to end: CGPoint,
        into points: inout [CGPoint]
    ) {
        for step in 1...8 {
            let t = CGFloat(step) / 8
            let mt = 1 - t
            let x = mt * mt * mt * start.x
                + 3 * mt * mt * t * c1.x
                + 3 * mt * t * t * c2.x
                + t * t * t * end.x
            let y = mt * mt * mt * start.y
                + 3 * mt * mt * t * c1.y
                + 3 * mt * t * t * c2.y
                + t * t * t * end.y
            points.append(CGPoint(x: x, y: y))
        }
    }
}

private struct AgentStreamingResponse: View {
    @EnvironmentObject private var store: WorkspaceStore
    var text: String
    var isChatWideTypography = false
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            AgentMessageMarkdownText(
                text: text,
                rendersRichMarkdown: true,
                compact: compact,
                isChatWideTypography: isChatWideTypography,
                isStreaming: true
            )
        }
        .padding(.vertical, compact ? 0 : 10)
        .padding(.leading, compact ? 0 : 20)
        .padding(.trailing, compact ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { WeiBeiPerf.event("agent.mdrow", extra: "where=liveRow textlen=\(text.count) compact=\(compact ? 1 : 0)") }
        .accessibilityLabel(Text(store.ui("魏碑正在回答", "WeiBei is responding")))
    }
}


/// Execution records come from the tool runner, never from streamed name fragments.
