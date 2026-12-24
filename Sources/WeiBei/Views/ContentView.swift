#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import SwiftUI
import UniformTypeIdentifiers
import WeiBeiCore

private extension WorkspacePaneState {
    var hasVisiblePane: Bool { showReader || showNotes || showAgent }
}

@MainActor
private func isFloatingSelectionAgentVisible(_ i: WorkspaceInteractionState) -> Bool {
    SelectionFloatingAgentPlacement.isVisible(surface: i.agentSurface, hasSelection: i.selectionContext != nil || i.keepFloatingSelectionForAnswer,
                                              hasAnchor: i.selectionAnchor != nil, pinned: false, keepOpen: i.keepFloatingSelectionForAnswer)
}

struct ContentView: View {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    /// Intentionally does NOT observe `libraryDrawer` / `paneState` / `interaction` — dedicated child layers observe those.
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    @FocusState private var focusedPane: PaneFocus?
    @FocusState private var topSearchFocused: Bool
    @State private var floatingAgentExpanded = false
    @State private var windowIsFullScreen = false
    @State private var isFileDropTargeted = false
    @State private var documentCanvas = CGSize.zero

    private func topBar(contentInset: CGFloat) -> some View {
        UnifiedTopBarView(isFullScreen: windowIsFullScreen, contentTopInset: contentInset, searchFocused: $topSearchFocused)
    }

    var body: some View {
        GeometryReader { geometry in
            let fitsSidebar = geometry.size.width >= WeiBeiMetric.courseDrawerWidth + WeiBeiMetric.minimumWorkspaceWidth
            let safeTop = geometry.safeAreaInsets.top
            ZStack {
                WorkspaceChromeBackdrop(isFullScreen: windowIsFullScreen)
                if store.appearanceMode.isGlass { WeiBeiGlassForegroundSheet(mode: store.appearanceMode) }
                VStack(spacing: 0) {
#if !targetEnvironment(macCatalyst)
                    topBar(contentInset: safeTop)
#endif
                    if let phase = store.libraryMigrationProgress, !store.settingsPresented {
                        LibraryMigrationStatus(phase: phase).padding(.horizontal, 16).padding(.vertical, 8).padding(.top, catalystSafeTop(safeTop))
                    } else if store.isCourseLibraryRootVolatile {
                        CourseLibraryVolatilityBanner().padding(.top, catalystSafeTop(safeTop))
                    }
                    ZStack(alignment: .top) {
                        LayoutContentView().frame(maxWidth: .infinity, maxHeight: .infinity)
#if targetEnvironment(macCatalyst)
                            .ignoresSafeArea(.container, edges: .top)
#endif
                            .background(store.appearanceMode.isGlass ? Color.clear : Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: store.appearanceMode)))
                            .background {
                                GeometryReader { p in
                                    Color.clear.onAppear { updateCanvas(p.size) }.onChange(of: p.size) { _, s in updateCanvas(s) }
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                GlobalFloatingSelectionLayer(expanded: $floatingAgentExpanded, canvasSize: documentCanvas == .zero ? geometry.size : documentCanvas, fitsSidebar: fitsSidebar)
                            }
                            .modifier(CourseSidebarContentInset(fitsSidebar: fitsSidebar))
                        CourseLibraryDrawerLayer(store: store, dismiss: store.toggleLibrary)
                            .frame(width: fitsSidebar ? WeiBeiMetric.courseDrawerWidth : nil).frame(maxWidth: .infinity, alignment: .leading)
                            .onAppear { store.libraryDrawer.displaysAlongsideWorkspace = fitsSidebar }
                            .onChange(of: fitsSidebar) { _, fits in store.libraryDrawer.displaysAlongsideWorkspace = fits }
                            .zIndex(35)
                        if store.commandPalettePresented { CommandPaletteView().transition(WeiBeiTransition.commandPalette).zIndex(40) }
                    }
                }
#if targetEnvironment(macCatalyst)
                .overlay(alignment: .top) { topBar(contentInset: safeTop) }
#endif
                .weiBeiFadeWhenReducingMotion(store.commandPalettePresented)
                .allowsHitTesting(!store.courseWorkspacePresented).accessibilityHidden(store.courseWorkspacePresented)
                .opacity(store.courseWorkspacePresented && store.appearanceMode.isGlass ? 0 : 1)

                if store.courseWorkspacePresented {
                    ZStack {
                        Color(weiBeiNativeColor: WeiBeiNativePalette.foregroundWorkspaceSurface(for: store.appearanceMode))
                        CourseWorkspaceView()
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height).padding(.top, catalystSafeTop(safeTop))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.995, anchor: .top))).zIndex(100)
                }
                if hasStatusBanner {
                    WorkspaceStatusBanner(workspaceHeight: geometry.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, statusTopPadding(safeTop)).zIndex(120).transition(WeiBeiTransition.floating)
                }
                if let progress = store.courseFileOperationProgress {
                    importProgressPill(progress).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding([.horizontal, .bottom], 16).zIndex(120).transition(WeiBeiTransition.floating)
                }
            }
            .weiBeiChoicePanelHost()
            .contentShape(Rectangle()).disabled(store.settingsPresented)
            .allowsHitTesting(!store.settingsPresented).accessibilityHidden(store.settingsPresented)
#if targetEnvironment(macCatalyst)
            .ignoresSafeArea(.container, edges: .top)
            .background {
                WorkspaceFileDropBridge(isTargeted: $isFileDropTargeted,
                                        receive: { store.receiveTransferredFiles($0, sourceURLs: $1, courseID: dropCourseID) },
                                        receiveNative: { store.receiveTransferredFileResult($0, courseID: dropCourseID) }).allowsHitTesting(false)
            }
#else
            .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { store.receiveDroppedFiles($0, courseID: dropCourseID) }
#endif
            .overlay {
                if isFileDropTargeted {
                    Label(store.ui("松开以导入资料", "Drop to import"), systemImage: "tray.and.arrow.down")
                        .weiBeiText(14, weight: .semibold).foregroundStyle(WeiBeiTheme.accent).padding(.horizontal, 18).padding(.vertical, 12)
                        .weibeiEtchedCapsuleBackground(fill: WeiBeiTheme.paperRaised.opacity(0.94), stroke: WeiBeiTheme.accent.opacity(0.32), contactShadow: true).allowsHitTesting(false)
                }
            }
            .overlay {
                if store.settingsPresented {
                    ZStack {
                        Color.black.opacity(0.22).ignoresSafeArea()
                        SettingsPanel(availableSize: geometry.size)
                    }
                    .transition(.opacity)
                }
            }
            .animation(WeiBeiMotion.visibility(store.settingsPresented, size: .medium), value: store.settingsPresented)
            .weiBeiFadeWhenReducingMotion(store.settingsPresented)
            .animation(WeiBeiMotion.visibility(hasStatusBanner), value: statusBannerKey).weiBeiFadeWhenReducingMotion(statusBannerKey)
            .animation(WeiBeiMotion.feedback, value: store.lastPersistState)
        }
        .sheet(item: $store.notePDFExportRequest) { NotePDFExportView(request: $0, theme: store.appearanceMode, textScale: textScale).environmentObject(store) }
        .sheet(isPresented: $store.excerptBookPresented) { ExcerptBookView(courseID: store.excerptBookCourseID).weiBeiChoicePanelHost().environmentObject(store) }
        .sheet(isPresented: Binding(get: { store.confirmedFileImport != nil }, set: { if !$0 { store.dismissConfirmedFileImport() } })) {
            ConfirmedFileImportView().environmentObject(store)
        }
        .modifier(UserOperationRiskPresenter(choices: store.userOperationRisks))
        .background(WindowFullScreenReader(isFullScreen: $windowIsFullScreen))
        .background { WorkspaceChromeBridges(focusedPane: $focusedPane, topSearchFocused: $topSearchFocused) }
        .onAppear {
            focusedPane = store.focusedPane
            if WeiBeiPerf.isEnabled { DispatchQueue.main.async { WeiBeiPerf.finishLaunch() } }
        }
        .animation(WeiBeiMotion.visibility(store.courseWorkspacePresented, size: .large), value: store.courseWorkspacePresented)
        .weiBeiFadeWhenReducingMotion(store.courseWorkspacePresented)
    }

    private func catalystSafeTop(_ safeTop: CGFloat) -> CGFloat {
#if targetEnvironment(macCatalyst)
        safeTop
#else
        0
#endif
    }
    private func statusTopPadding(_ safeTop: CGFloat) -> CGFloat {
#if targetEnvironment(macCatalyst)
        safeTop + 10
#else
        WeiBeiMetric.topBarHeight * textScale + 10
#endif
    }
    private func updateCanvas(_ size: CGSize) {
        if size.width > 1, size.height > 1, abs(documentCanvas.width - size.width) > 0.5 || abs(documentCanvas.height - size.height) > 0.5 { documentCanvas = size }
    }
    private var statusMessages: [String?] { [store.importantOperationError, store.noteEditorCommandFailureMessage, store.noteSelectionStatusMessage, store.transientNoteStatus] }
    private var hasStatusBanner: Bool {
        if store.importantOperationNotice == .defaultLibraryBootstrapFailed, store.needsInitialLibrarySetup,
           !store.showReader, !store.showAgent, !store.showNotes { return false }
        return statusMessages.contains { $0 != nil }
    }
    private var statusBannerKey: String { statusMessages.map { $0 ?? "" }.joined(separator: "|") }
    private var dropCourseID: UUID? { store.courseWorkspacePresented ? store.courseWorkspaceCourseID : nil }

    private func importProgressPill(_ progress: CourseFileOperationProgress) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(store.ui("正在导入 \(progress.completed)/\(progress.total)：\(progress.currentFileName)", "Importing \(progress.completed)/\(progress.total): \(progress.currentFileName)"))
                .weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.ink).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .weibeiEtchedCapsuleBackground(fill: WeiBeiTheme.paperRaised.opacity(0.97), stroke: WeiBeiTheme.hairline.opacity(0.6), contactShadow: true)
        .clipShape(Capsule()).shadow(color: WeiBeiTheme.ink.opacity(store.appearanceMode.isDark ? 0.3 : 0.1), radius: 12, y: 6)
        .accessibilityElement(children: .combine).accessibilityLabel(Text(store.ui("正在导入文件", "Importing files")))
        .frame(maxWidth: workspaceStatusMaximumWidth, alignment: .leading)
    }
}

#if !targetEnvironment(macCatalyst)
private struct WindowFullScreenReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    final class ObserverView: NSView {
        var isFullScreen: Binding<Bool>?
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sync()
        }

        func sync() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.isFullScreen?.wrappedValue = window.styleMask.contains(.fullScreen)
                guard self.observedWindow !== window else { return }
                self.stop()
                self.observedWindow = window
                self.observers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map {
                    NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self, weak window] _ in
                        self?.isFullScreen?.wrappedValue = window?.styleMask.contains(.fullScreen) == true
                    }
                }
            }
        }
        func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            (observers, observedWindow) = ([], nil)
        }
    }

    func makeNSView(context: Context) -> ObserverView { ObserverView() }
    func updateNSView(_ view: ObserverView, context: Context) {
        view.isFullScreen = $isFullScreen
        view.sync()
    }
    static func dismantleNSView(_ view: ObserverView, coordinator: Void) { view.stop() }
}
#endif

private struct CourseSidebarContentInset: ViewModifier {
    @EnvironmentObject private var drawer: LibraryDrawerState
    @EnvironmentObject private var panes: WorkspacePaneState
    let fitsSidebar: Bool
    func body(content: Content) -> some View {
        content.padding(.leading, fitsSidebar && drawer.isOpen && panes.hasVisiblePane ? WeiBeiMetric.courseDrawerWidth : 0)
    }
}

private struct CourseLibraryDrawerLayer: View {
    @EnvironmentObject private var libraryDrawer: LibraryDrawerState
    let store: WorkspaceStore
    let dismiss: () -> Void
    var body: some View {
        CourseDrawerHost(drawer: libraryDrawer, store: store, onDismiss: dismiss)
            .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(libraryDrawer.isOpen).accessibilityHidden(!libraryDrawer.isOpen)
    }
}

private struct WorkspaceChromeBridges: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var libraryDrawer: LibraryDrawerState
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    var focusedPane: FocusState<PaneFocus?>.Binding
    var topSearchFocused: FocusState<Bool>.Binding

    var body: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                .onChange(of: paneState.focusedPane) { _, v in focusedPane.wrappedValue = v }
                .onChange(of: paneState.showDocumentSearch) { _, v in topSearchFocused.wrappedValue = v }
                .onChange(of: paneState.searchFocusRequest) { _, _ in topSearchFocused.wrappedValue = true }
                .onAppear {
                    focusedPane.wrappedValue = paneState.focusedPane
                    topSearchFocused.wrappedValue = paneState.showDocumentSearch
                }
            if let action = escapeAction { EscapeKeyBridge(onEscape: action) }
        }
    }

    private var escapeAction: (() -> Void)? {
        guard !store.courseWorkspacePresented, !store.commandPalettePresented else { return nil }
        if store.notePickerPresented && (!store.materialPickerPresented || paneState.focusedPane == .notes) {
            return { store.closeContextualBrowser(.note) }
        }
        if store.materialPickerPresented { return { store.closeContextualBrowser(.material) } }
        guard !libraryDrawer.isOpen else { return nil }
        if isFloatingSelectionAgentVisible(interaction) { return store.dismissFloatingSelectionAgent }
        if interaction.readerSelectionTranslation != nil { return { interaction.readerSelectionTranslation = nil } }
        if paneState.showDocumentSearch {
            return {
                store.hideDocumentSearch()
                topSearchFocused.wrappedValue = false
            }
        }
        return store.readerSourceHighlight.isEmpty ? nil : { store.clearReaderSourceHighlight() }
    }
}

private struct GlobalFloatingSelectionLayer: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @EnvironmentObject private var libraryDrawer: LibraryDrawerState
    @EnvironmentObject private var paneState: WorkspacePaneState
    @Environment(\.weiBeiTextScale) private var textScale
    @Binding var expanded: Bool
    let canvasSize: CGSize
    let fitsSidebar: Bool
    @State private var placedOrigin: CGPoint?

    var body: some View {
        let visible = !store.courseWorkspacePresented && isFloatingSelectionAgentVisible(interaction)
        let usesPlaced = expanded || interaction.keepFloatingSelectionForAnswer
        Group {
            if visible {
                FloatingSelectionAgentView(expanded: $expanded, placedOrigin: $placedOrigin, canvasSize: canvasSize, topInset: CGFloat(topInset))
                    .modifier(FloatingSelectionPositionEffect { size in
                        if usesPlaced { return placedOrigin ?? initialOrigin }
                        let c = SelectionFloatingAgentPlacement.position(
                            anchor: canvasAnchor, canvas: canvasCoord, topInset: topInset, surfaceHalfWidth: Double(size.width / 2),
                            measuredHalfHeight: Double(size.height / 2), prefersAbove: interaction.selectionAnchor?.prefersAbove == true,
                            prefersAnchorCenter: true, selectionHeight: Double(interaction.selectionAnchor?.selectionHeight ?? 18 * textScale)
                        )
                        return CGPoint(x: c.x - Double(size.width / 2), y: c.y - Double(size.height / 2))
                    })
                    .transition(.opacity)
            }
        }
        .animation(WeiBeiMotion.visibility(visible), value: visible).weiBeiFadeWhenReducingMotion(visible)
        .transaction { $0.animation = nil }
        .onChange(of: usesPlaced) { _, placed in if placed, placedOrigin == nil { placedOrigin = initialOrigin } }
        .onChange(of: visible) { _, shown in if !shown { placedOrigin = nil } }
    }

    private var canvasCoord: FloatingAgentCoordinate { FloatingAgentCoordinate(x: Double(canvasSize.width), y: Double(canvasSize.height)) }
    private var canvasAnchor: FloatingAgentCoordinate? {
        interaction.selectionAnchor.map {
            FloatingAgentCoordinate(x: Double($0.x - (fitsSidebar && libraryDrawer.isOpen && paneState.hasVisiblePane ? WeiBeiMetric.courseDrawerWidth : 0)), y: Double($0.y))
        }
    }
    private var initialOrigin: CGPoint {
        let p = SelectionFloatingAgentPlacement.initialTopLeft(anchor: canvasAnchor, canvas: canvasCoord, topInset: topInset, prefersAbove: interaction.selectionAnchor?.prefersAbove == true)
        return CGPoint(x: p.x, y: p.y)
    }
    private var topInset: Double {
#if targetEnvironment(macCatalyst)
        0
#else
        Double(WeiBeiMetric.topBarHeight * textScale)
#endif
    }
}

private struct FloatingSelectionPositionEffect: GeometryEffect {
    let topLeft: (CGSize) -> CGPoint
    func effectValue(size: CGSize) -> ProjectionTransform {
        let p = topLeft(size)
        return ProjectionTransform(CGAffineTransform(translationX: p.x, y: p.y))
    }
}

private let workspaceStatusMaximumWidth: CGFloat = 440

private struct WorkspaceStatusBanner: View {
    @EnvironmentObject private var store: WorkspaceStore
    let workspaceHeight: CGFloat

    private var isImportant: Bool { store.importantOperationError != nil }
    private var isEditorFailure: Bool { !isImportant && store.noteEditorCommandFailureMessage != nil }
    private var isNoteFailure: Bool { !isImportant && !isEditorFailure && store.canRetryPendingNoteSelection }
    private var isAlert: Bool { isImportant || isEditorFailure || isNoteFailure }
    private var showsUndo: Bool { !isAlert && store.noteSelectionStatusMessage == nil && !store.pendingDeletions.isEmpty }
    private var showsBackupReveal: Bool { !isAlert && store.noteSelectionStatusMessage == nil && store.transientNoteStatusRevealURL != nil }
    private var message: String { store.importantOperationError ?? store.noteEditorCommandFailureMessage ?? store.noteSelectionStatusMessage ?? store.transientNoteStatus ?? "" }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isAlert ? "exclamationmark.triangle.fill" : "info.circle")
                .weiBeiText(12, weight: .medium).foregroundStyle(isAlert ? WeiBeiTheme.failure : WeiBeiTheme.secondaryInk).padding(.top, 1)
#if targetEnvironment(macCatalyst) && WEIBEI_ACCEPTANCE_CHECKS
                .background(AccessibilityFrameProbe(identifier: "workspace-status-icon-layout"))
#endif
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    statusMessage
                    statusActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    statusMessage
                    statusActions.layoutPriority(1)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background { WeiBeiEtchedBackdrop(shape: shape, fill: WeiBeiTheme.paperRaised.opacity(0.97), stroke: isAlert ? WeiBeiTheme.failure.opacity(0.55) : WeiBeiTheme.hairline.opacity(0.6), showsContactShadow: true) }
        .clipShape(shape).shadow(color: WeiBeiTheme.ink.opacity(store.appearanceMode.isDark ? 0.3 : 0.1), radius: 12, y: 6)
#if targetEnvironment(macCatalyst) && WEIBEI_ACCEPTANCE_CHECKS
        .background(AccessibilityFrameProbe(identifier: "workspace-status-surface-layout"))
#endif
        .allowsHitTesting(isAlert || showsBackupReveal || showsUndo)
        .accessibilityElement(children: .contain).accessibilityLabel(Text(store.ui("工作台状态提示", "Workspace status")))
        .frame(maxWidth: workspaceStatusMaximumWidth, maxHeight: workspaceHeight / 2, alignment: .top).padding(.horizontal, 12)
    }

    private var statusMessage: some View {
        let text = Text(message).weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.ink)
            .accessibilityIdentifier("workspace-status-message").lineLimit(isAlert || showsBackupReveal ? nil : 3)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
#if targetEnvironment(macCatalyst) && WEIBEI_ACCEPTANCE_CHECKS
            .background(AccessibilityFrameProbe(identifier: "workspace-status-layout-" + message))
#endif
        return ViewThatFits(in: .vertical) {
            text
            ScrollView { text }
        }
    }

    @ViewBuilder private var statusActions: some View {
        if isEditorFailure && store.canRetryRejectedNoteEditorCommand {
            actionButton(store.ui("重试", "Retry"), label: store.ui("重试应用编辑内容", "Retry applying editor content"), action: store.retryRejectedNoteEditorCommand)
        } else if isNoteFailure {
            actionButton(store.ui("重试", "Retry"), label: store.ui("重试保存并切换笔记", "Retry saving and switching notes"), action: store.retryPendingNoteSelection)
        } else if isImportant {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if case .noteWriteSafetyHold = store.importantOperationNotice, let id = store.activeNoteItemID, store.noteOperationErrorsByItemID[id] != nil {
                    actionButton(store.ui("重试保存", "Retry Save")) { Task { await store.retryActiveNoteSaveFromUser() } }
                }
                if case .defaultLibraryBootstrapFailed = store.importantOperationNotice {
                    actionButton(store.ui("重试", "Retry"), label: store.ui("重试建立默认资料库", "Retry creating the default library"), action: store.retryBootstrapDefaultLibrary).disabled(store.libraryLocationBusy)
                    actionButton(store.ui("选择位置…", "Choose Location…")) { Task { await LibraryPlacementPicker.choose(for: store) } }
                        .accessibilityIdentifier("library-bootstrap-choose-location").disabled(store.libraryLocationBusy)
                }
                dismissButton(store.ui("关闭错误提示", "Dismiss error"), action: store.dismissImportantOperationError)
            }
        } else if showsUndo {
            let latest = store.pendingDeletions.count > 1
            actionButton(latest ? store.ui("撤销最近一项", "Undo latest") : store.ui("撤销", "Undo"),
                         label: latest ? store.ui("撤销最近一次删除", "Undo latest deletion") : store.ui("撤销删除", "Undo delete"),
                         action: store.undoPendingDeletion)
        } else if showsBackupReveal {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                actionButton(store.ui("在访达中显示", "Show in Finder"), label: store.ui("在访达中显示备份", "Show backup in Finder")) {
                    if let url = store.transientNoteStatusRevealURL { store.revealMaterialFileInFinder(url) }
                }
                dismissButton(store.ui("关闭提示", "Dismiss notice"), action: store.dismissTransientNoteStatus)
            }
        }
    }

    private func actionButton(_ title: String, label: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.accent).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(Text(label ?? title))
    }
    private func dismissButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").weiBeiText(10.5, weight: .semibold).foregroundStyle(WeiBeiTheme.secondaryInk).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(Text(label))
    }
}

private struct WorkspaceChromeBackdrop: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    let isFullScreen: Bool
    var body: some View {
        ZStack {
            WeiBeiThemeBackdrop(mode: store.appearanceMode, isFullScreen: isFullScreen)
            if !paneState.hasVisiblePane && !store.appearanceMode.isGlass { EmptyWorkspacePaperField(mode: store.appearanceMode, compact: false) }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if targetEnvironment(macCatalyst)
private struct CatalystSearchFieldBridge: UIViewRepresentable {
    let spec: WeiBeiSearchField

    func makeCoordinator() -> Coordinator { Coordinator(spec) }
    func makeUIView(context: Context) -> WeiBeiSearchTextField {
        let field = WeiBeiSearchTextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: WeiBeiSearchTextField, context: Context) {
        context.coordinator.spec = spec
        if field.text != spec.text { field.text = spec.text }
        let font = Self.font(size: spec.fontSize, brandLanguage: spec.brandLanguage)
        (field.font, field.textColor, field.tintColor) = (font, WeiBeiNativePalette.ink(), WeiBeiNativePalette.accent())
        field.attributedPlaceholder = NSAttributedString(string: spec.prompt, attributes: [.foregroundColor: spec.prominentPlaceholder ? WeiBeiNativePalette.ink().withAlphaComponent(0.82) : WeiBeiNativePalette.placeholderInk(), .font: font])
        (field.accessibilityLabel, field.onEscape, field.onMove) = (spec.prompt, spec.onEscape, spec.onMove)
        field.stripSystemChrome()
        let focused = spec.isFocused.wrappedValue
        if field.appliedFocusRequest != spec.focusRequest {
            let shouldFocus = field.appliedFocusRequest != -1 || spec.focusesOnAppear || focused
            field.appliedFocusRequest = spec.focusRequest
            if shouldFocus { field.scheduleFocus() }
        } else if focused, !field.wasFocusedBinding { field.scheduleFocus() }
        field.wasFocusedBinding = focused
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WeiBeiSearchTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: max(spec.chromeHeight, ceil(Self.font(size: spec.fontSize, brandLanguage: spec.brandLanguage).lineHeight)))
    }

    private static func font(size: CGFloat, brandLanguage: WeiBeiInterfaceLanguage?) -> UIFont {
        guard let brandLanguage else { return .systemFont(ofSize: size) }
        if brandLanguage == .english {
            WeiBeiTypography.registerBundledFonts()
            if let named = UIFont(name: WeiBeiTypography.englishDisplayFontName, size: size) { return named }
        }
        let base = UIFont.systemFont(ofSize: size, weight: .semibold)
        return base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var spec: WeiBeiSearchField
        init(_ spec: WeiBeiSearchField) { self.spec = spec }
        @objc func changed(_ field: UITextField) { if spec.text != (field.text ?? "") { spec.text = field.text ?? "" } }
        func textFieldDidBeginEditing(_ textField: UITextField) { if !spec.isFocused.wrappedValue { spec.isFocused.wrappedValue = true } }
        func textFieldDidEndEditing(_ textField: UITextField) { if spec.isFocused.wrappedValue { spec.isFocused.wrappedValue = false } }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard textField.markedTextRange == nil, let onSubmit = spec.onSubmit else { return true }
            onSubmit()
            return false
        }
    }
}

private final class WeiBeiSearchTextField: UITextField {
    var onEscape: (() -> Void)?
    var onMove: ((Int) -> Void)?
    var appliedFocusRequest = -1, wasFocusedBinding = false
    private var pendingFocus = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        (autocorrectionType, spellCheckingType, clearButtonMode, returnKeyType, tintColor) = (.no, .no, .never, .search, WeiBeiNativePalette.accent())
        stripSystemChrome()
    }
    required init?(coder: NSCoder) { nil }
    override var focusEffect: UIFocusEffect? { get { nil } set {} }
    override func layoutSubviews() {
        super.layoutSubviews()
        stripSystemChrome()
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        stripSystemChrome()
        return accepted
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, pendingFocus { scheduleFocus() }
    }
    func scheduleFocus() {
        pendingFocus = true
        DispatchQueue.main.async { [weak self] in if let self, self.window != nil { self.pendingFocus = !self.becomeFirstResponder() } }
    }
    func stripSystemChrome() {
        (borderStyle, backgroundColor, layer.borderWidth, layer.borderColor, layer.shadowOpacity) = (.none, .clear, 0, UIColor.clear.cgColor, 0)
        for v in subviews where ["Background", "Rounded", "Focus", "Halo"].contains(where: NSStringFromClass(type(of: v)).contains) {
            (v.isHidden, v.alpha, v.backgroundColor, v.layer.borderWidth) = (true, 0, .clear, 0)
        }
    }
    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 1, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { textRect(forBounds: bounds) }
    override func placeholderRect(forBounds bounds: CGRect) -> CGRect { textRect(forBounds: bounds) }
    override var keyCommands: [UIKeyCommand]? {
        // Let the input method handle candidate selection and dismissal.
        guard markedTextRange == nil else { return super.keyCommands }
        let pairs: [(String, Selector)] = (onMove == nil ? [] : [(UIKeyCommand.inputUpArrow, #selector(moveUp)), (UIKeyCommand.inputDownArrow, #selector(moveDown))])
            + (onEscape == nil ? [] : [(UIKeyCommand.inputEscape, #selector(escape))])
        return pairs.isEmpty ? nil : pairs.map {
            let cmd = UIKeyCommand(input: $0, modifierFlags: [], action: $1)
            cmd.wantsPriorityOverSystemBehavior = true
            return cmd
        }
    }
    @objc private func moveUp() { onMove?(-1) }
    @objc private func moveDown() { onMove?(1) }
    @objc private func escape() { onEscape?() }
}

private struct ReaderSearchPlate: UIViewRepresentable {
    var mode: WeiBeiAppearanceMode
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView()
        (view.isUserInteractionEnabled, view.clipsToBounds) = (false, true)
        return view
    }
    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        view.effect = mode.isGlass ? UIBlurEffect(style: mode.isDark ? .systemThinMaterialDark : .systemThinMaterialLight) : nil
        view.contentView.backgroundColor = mode.isGlass ? WeiBeiNativePalette.glassTint(for: mode).withAlphaComponent(mode.isDark ? 0.78 : 0.70) : WeiBeiNativePalette.paperRaised(for: mode)
    }
}

private struct SearchClusterIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration) }
    private struct Content: View {
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false
        let configuration: ButtonStyle.Configuration
        var body: some View {
            configuration.label.foregroundStyle(!isEnabled ? WeiBeiTheme.tertiaryInk.opacity(0.45) : (hovering || configuration.isPressed ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk))
                .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering && isEnabled ? WeiBeiTheme.ink.opacity(0.08) : Color.clear) }
                .contentShape(Rectangle()).onHover { hovering = isEnabled && $0 }
        }
    }
}

private struct SearchClusterHoverRow<Label: View>: View {
    var selected = false, cornerRadius: CGFloat = 0, horizontalPad: CGFloat = 0
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var hovering = false
    var body: some View {
        Button(action: action) { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).padding(.horizontal, horizontalPad).padding(.vertical, cornerRadius > 0 ? 1 : 0)
            .background { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(selected ? WeiBeiTheme.accentSoft : (hovering ? WeiBeiTheme.ink.opacity(0.06) : .clear)) }
            .onHover { hovering = $0 }
    }
}
#else
private struct MacSearchField: View {
    let spec: WeiBeiSearchField
    @FocusState private var focused: Bool
    var body: some View {
        let promptBase = Text(spec.prompt).foregroundStyle(spec.prominentPlaceholder ? WeiBeiTheme.ink.opacity(0.82) : WeiBeiTheme.placeholderInk)
        let promptText = spec.brandLanguage.map { promptBase.font(WeiBeiTypography.brandFont(language: $0, size: spec.fontSize, weight: .semibold)) } ?? promptBase
        let raw = TextField("", text: spec.$text, prompt: promptText).textFieldStyle(.plain).focusEffectDisabled().focused($focused)
            .foregroundStyle(WeiBeiTheme.ink).tint(WeiBeiTheme.accent)
            .onChange(of: focused) { _, v in if spec.isFocused.wrappedValue != v { spec.isFocused.wrappedValue = v } }
            .onChange(of: spec.isFocused.wrappedValue) { _, v in if focused != v { focused = v } }
            .onAppear { focused = spec.focusesOnAppear || spec.isFocused.wrappedValue }
            .onChange(of: spec.focusRequest) { _, _ in focused = true }
            .onSubmit { spec.onSubmit?() }
            .onKeyPress(.upArrow) { move(-1) }.onKeyPress(.downArrow) { move(1) }
        let styled = Group {
            if let lang = spec.brandLanguage { raw.weiBeiBrandFont(language: lang, size: spec.fontSize, weight: .semibold) } else { raw.weiBeiText(spec.fontSize) }
        }
        if let onEscape = spec.onEscape { styled.weiBeiOnExitCommand(perform: onEscape) } else { styled }
    }
    private func move(_ step: Int) -> KeyPress.Result {
        guard let onMove = spec.onMove else { return .ignored }
        onMove(step)
        return .handled
    }
}
#endif

struct WeiBeiSearchField: View {
    @Binding var text: String
    var prompt: String
    var isFocused: Binding<Bool>
    var fontSize: CGFloat = 12
    var focusRequest: Int = 0
    var focusesOnAppear: Bool = false
    var drawsChrome: Bool = true
    var chromeHeight: CGFloat = 28
    var prominentPlaceholder = false
    var horizontalPadding: CGFloat = 10
    var brandLanguage: WeiBeiInterfaceLanguage? = nil
    var onSubmit: (() -> Void)? = nil
    var onEscape: (() -> Void)? = nil
    var onMove: ((Int) -> Void)? = nil

    var body: some View {
#if targetEnvironment(macCatalyst)
        let field = CatalystSearchFieldBridge(spec: self)
#else
        let field = MacSearchField(spec: self)
#endif
        if drawsChrome { field.weibeiInputSurface(active: isFocused.wrappedValue, height: chromeHeight, horizontalPadding: horizontalPadding) }
        else { field.padding(.horizontal, 2).frame(minHeight: chromeHeight) }
    }
}

func readerSearchLocationLabel(_ result: ReaderSearchResult, language: WeiBeiInterfaceLanguage) -> String {
    let raw = result.location.isEmpty ? "第 \(result.pageIndex + 1) 页" : result.location
    let location = raw.hasPrefix("第 ") ? raw.replacingOccurrences(of: "第 ", with: "").replacingOccurrences(of: " ", with: "") : raw
    guard language == .english else { return location }
    if location.hasSuffix("页备注"), let page = Int(location.dropLast(3)) { return "Page \(page) notes" }
    if location.hasSuffix("页"), let page = Int(location.dropLast()) { return "Page \(page)" }
    if location.hasSuffix("行"), let line = Int(location.dropLast()) { return "Line \(line)" }
    if location.hasPrefix("段 "), let paragraph = Int(location.dropFirst(2)) { return "Paragraph \(paragraph)" }
    return location
}

private struct UnifiedTopBarView: View {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var updateService: WeiBeiUpdateService
    @EnvironmentObject private var libraryDrawer: LibraryDrawerState
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @Environment(\.weiBeiTextScale) private var textScale
    let isFullScreen: Bool
    let contentTopInset: CGFloat
    var searchFocused: FocusState<Bool>.Binding
    @State private var appeared = false
    @State private var readerSearchKeyboardFocusRequest = 0
    @State private var searchFieldFocused = false

    private var barHeight: CGFloat { WeiBeiMetric.topBarHeight * textScale }
    private var searchPrompt: String { store.searchesNotes ? store.ui("在笔记中查找", "Find in note") : store.ui("在文稿中查找", "Find in document") }
    private var showsReaderSearchResults: Bool { !store.searchesNotes && store.selectedMaterialItem != nil && !ReaderSearch.cleaned(store.readerSearch).isEmpty }
    private var readerSearchResultsReady: Bool {
        paneState.readerSearchResultQuery == ReaderSearch.cleaned(store.readerSearch) && paneState.readerSearchResultMaterialID == store.selectedMaterialItem?.id
    }
#if targetEnvironment(macCatalyst)
    @Environment(\.scenePhase) private var scenePhase
    @State private var revealingUpdate = false
    @State private var lastRevealedRequest: Int?
    private var updateRevealRequest: Int? {
        guard scenePhase == .active, !store.settingsPresented, !store.courseWorkspacePresented, updateService.showsToolbarControl else { return nil }
        return updateService.toolbarFocusRequest
    }
    private var searchClusterExpanded: Bool { showsReaderSearchResults || paneState.canReturnToReaderSearchOrigin(for: store.selectedMaterialItem?.id) }
#endif

    var body: some View {
#if targetEnvironment(macCatalyst)
        let leading = toolbarContent(leftPrimaryControls), center = toolbarContent(paneToggleCluster), trailing = toolbarContent(trailingControls)
        CatalystTopBar(leading: leading, center: center, trailing: trailing, overflowMenus: toolbarOverflowMenus,
                       isVisible: !store.courseWorkspacePresented, isFullScreen: isFullScreen, revealingUpdate: revealingUpdate, modalPresented: store.settingsPresented)
            .allowsHitTesting(false)
            .frame(height: isFullScreen && !store.courseWorkspacePresented ? barHeight : 0)
            .overlay(alignment: .top) {
                if isFullScreen && !store.courseWorkspacePresented {
                    CatalystFullScreenToolbar(leading: leading, center: center, trailing: trailing, height: barHeight, revealingUpdate: revealingUpdate)
                }
            }
            .task(id: updateRevealRequest) {
                // Match the workspace's transient feedback. Pointer and keyboard focus
                // keep their own lifetime, including when the user enters during reveal.
                guard let request = updateRevealRequest else {
                    revealingUpdate = false
                    if !updateService.showsToolbarControl { lastRevealedRequest = nil }
                    return
                }
                guard request != lastRevealedRequest else { return }
                lastRevealedRequest = request
                revealingUpdate = true
                try? await Task.sleep(for: .seconds(2.4))
                if !Task.isCancelled { revealingUpdate = false }
            }
            .overlay(alignment: .topTrailing) {
                if paneState.showDocumentSearch && store.canSearchCurrentDocument { catalystSearchPopover }
            }
            .zIndex(10)
            .onChange(of: store.readerSearch) { _, _ in readerSearchKeyboardFocusRequest = 0 }
            .onChange(of: paneState.showDocumentSearch) { _, visible in
                if !visible {
                    readerSearchKeyboardFocusRequest = 0
                    searchFieldFocused = false
                }
            }
#else
        HStack(spacing: 0) {
            Spacer().frame(width: CGFloat(TopBarLeadingInset.value(isFullScreen: isFullScreen)))
            leftPrimaryControls
            Spacer(minLength: 0)
            trailingControls
            Spacer().frame(width: 8)
        }
        .foregroundStyle(WeiBeiTheme.secondaryInk).offset(y: isFullScreen ? 0 : -2).frame(height: barHeight)
        .background(!paneState.hasVisiblePane || store.appearanceMode.isGlass ? Color.clear : Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: store.appearanceMode)))
        .overlay { paneToggleCluster.offset(y: isFullScreen ? 0 : -2) }
        .opacity(appeared ? 1 : 0).offset(y: appeared || reduceMotion ? 0 : -5).weiBeiFadeWhenReducingMotion(appeared)
        .onAppear { withAnimation(WeiBeiMotion.visibility(true)) { appeared = true } }
        .animation(WeiBeiMotion.feedback, value: paneState.showReader).animation(WeiBeiMotion.feedback, value: paneState.showAgent)
        .animation(WeiBeiMotion.feedback, value: paneState.showNotes)
#endif
    }

#if targetEnvironment(macCatalyst)
    private var searchClusterHairline: some View {
        Rectangle().fill(WeiBeiTheme.hairline.opacity(store.appearanceMode.isDark ? 0.55 : 0.42)).frame(height: 1)
    }

    private var catalystSearchPopover: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 2) {
                Image(systemName: "magnifyingglass").weiBeiText(11, weight: .medium)
                    .foregroundStyle(searchFieldFocused ? WeiBeiTheme.accent : WeiBeiTheme.tertiaryInk).frame(width: 18)
                searchControls
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 4)
            if showsReaderSearchResults {
                searchClusterHairline
                readerSearchResultsList
            }
            if paneState.canReturnToReaderSearchOrigin(for: store.selectedMaterialItem?.id) {
                searchClusterHairline
                SearchClusterHoverRow(action: paneState.returnToReaderSearchOrigin) {
                    Label(store.ui("回到查找前", "Back to reading position"), systemImage: "arrow.uturn.backward")
                        .weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 34)
                }
                .accessibilityLabel(Text(store.ui("回到查找前的阅读位置", "Return to reading position before search")))
            }
        }
        .frame(width: searchClusterExpanded ? 348 : nil, alignment: .leading).fixedSize(horizontal: !searchClusterExpanded, vertical: true)
        .background { ReaderSearchPlate(mode: store.appearanceMode) }.clipShape(shape)
        .overlay { shape.stroke(WeiBeiTheme.hairline.opacity(store.appearanceMode.isDark ? 0.58 : 0.42), lineWidth: 1) }
        .shadow(color: WeiBeiTheme.ink.opacity(store.appearanceMode.isDark ? 0.36 : 0.16), radius: 16, y: 8)
        .padding(.trailing, 12).padding(.top, (isFullScreen ? max(contentTopInset, barHeight) : contentTopInset) + 5)
    }

    @ViewBuilder
    private var readerSearchResultsList: some View {
        if !readerSearchResultsReady || paneState.readerSearchResults.isEmpty {
            Text(readerSearchResultsReady ? store.ui("没有找到匹配", "No matches") : store.ui("查找中", "Finding…"))
                .weiBeiText(12).foregroundStyle(WeiBeiTheme.tertiaryInk).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
        } else {
            let results = paneState.readerSearchResults
            let locCount = results.indices.filter { $0 == 0 || results[$0].location != results[$0 - 1].location }.count
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results.indices, id: \.self) { index in
                            let result = results[index]
                            if index == 0 || result.location != results[index - 1].location {
                                HStack(spacing: 8) {
                                    Text(readerSearchLocationLabel(result, language: store.interfaceLanguage)).weiBeiText(10, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk).fixedSize()
                                    searchClusterHairline
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, index == 0 ? 8 : 10).padding(.bottom, 2)
                            }
                            SearchClusterHoverRow(selected: result.id == paneState.readerSearchResultIndex, cornerRadius: 8, horizontalPad: 6) {
                                paneState.selectReaderSearchResult(result.id)
                                readerSearchKeyboardFocusRequest &+= 1
                            } label: {
                                highlightedPreview(result).weiBeiText(12).lineLimit(2).multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 7)
                            }
                            .id(result.id)
                        }
                    }
                    .padding(.bottom, 6)
                }
                .scrollContentBackground(.hidden).frame(height: min(CGFloat(results.count * 40 + locCount * 26 + 8), 360))
                .background { CatalystSearchResultsKeyboardBridge(focusRequest: readerSearchKeyboardFocusRequest) { moveReaderSearchResult($0, focusResults: true) }.frame(width: 1, height: 1) }
                .onChange(of: paneState.readerSearchResultIndex) { _, idx in proxy.scrollTo(idx, anchor: .center) }
            }
        }
    }

    private func highlightedPreview(_ result: ReaderSearchResult) -> Text {
        let source = result.preview as NSString, range = result.matchRange
        guard range.location != NSNotFound, NSMaxRange(range) <= source.length else { return Text(result.preview).foregroundColor(WeiBeiTheme.ink) }
        return Text(source.substring(to: range.location)).foregroundColor(WeiBeiTheme.ink)
            + Text(source.substring(with: range)).foregroundColor(WeiBeiTheme.accent).bold()
            + Text(source.substring(from: NSMaxRange(range))).foregroundColor(WeiBeiTheme.ink)
    }

    private var toolbarOverflowMenus: [UIMenu] {
        let actions: [UIAction] = [
            updateService.showsToolbarControl ? toolbarAction(updateService.actionLabel(english: store.interfaceLanguage == .english), id: "update", enabled: !updateService.isBusy, action: updateService.installAvailableUpdate) : nil,
            store.canSearchCurrentDocument ? toolbarAction(searchPrompt, id: "search", selected: paneState.showDocumentSearch, action: toggleReaderSearch) : nil,
            toolbarAction(store.ui("切换深浅外观", "Toggle Light / Dark"), id: "appearance") { store.appearancePreference = store.appearanceMode.isDark ? .light : .dark },
            store.lastPersistState == .failed ? toolbarAction(store.ui("重试保存", "Retry save"), id: "retry-save") { Task { await store.retryWorkspaceSave() } } : nil,
            toolbarAction(store.ui("打开设置", "Open Settings"), id: "settings") { store.settingsPresented = true },
        ].compactMap { $0 }
        return [
            UIMenu(title: store.ui("导航", "Navigation"), children: [
                toolbarAction(store.ui("课程栏", "Course sidebar"), id: "library", selected: libraryDrawer.isOpen, action: store.toggleLibrary),
                toolbarAction(store.ui("后退", "Back"), id: "back", enabled: store.canNavigateBack) { navigate(forward: false) },
                toolbarAction(store.ui("前进", "Forward"), id: "forward", enabled: store.canNavigateForward) { navigate(forward: true) },
            ]),
            UIMenu(title: store.ui("面板", "Panes"), children: paneDescriptors.map { toolbarAction($0.label, id: $0.id, selected: $0.visible, action: $0.toggle) }),
            UIMenu(title: store.ui("操作", "Actions"), children: actions),
        ]
    }

    private func toolbarAction(_ title: String, id: String, enabled: Bool = true, selected: Bool = false, action: @escaping () -> Void) -> UIAction {
        UIAction(title: title, attributes: enabled && !store.settingsPresented ? [] : [.disabled], state: selected ? .on : .off) { _ in
            WeiBeiLog.workspace.notice("code=toolbar_action control=\(id, privacy: .public) source=overflow")
            action()
        }
    }

    private func toolbarContent<Content: View>(_ content: Content) -> AnyView {
        AnyView(content.disabled(store.settingsPresented).accessibilityHidden(store.settingsPresented).foregroundStyle(WeiBeiTheme.secondaryInk)
            .environmentObject(store).environmentObject(updateService).environmentObject(libraryDrawer)
            .environmentObject(paneState).environmentObject(interaction).environment(\.weiBeiTextScale, textScale))
    }
#endif

    private var paneDescriptors: [(id: String, role: WorkspacePaneRole, label: String, help: String, visible: Bool, toggle: () -> Void)] {
        let r = store.isPaneVisible(.reader), a = store.isPaneVisible(.agent), n = store.isPaneVisible(.notes)
        let aHelp = a ? store.ui("隐藏对话", "Hide chat") : (interaction.selectionContext != nil ? store.ui("用当前选区打开对话", "Open chat with current selection") : store.ui("显示对话", "Show chat"))
        return [
            ("reader", .reader, store.ui("文稿", "Document"), r ? store.ui("隐藏文稿", "Hide document") : store.ui("显示文稿", "Show document"), r, store.toggleReader),
            ("agent", .agent, store.ui("对话", "Chat"), aHelp, a, store.toggleAgent),
            ("notes", .notes, store.ui("笔记", "Notes"), n ? store.ui("隐藏笔记", "Hide notes") : store.ui("显示笔记", "Show notes"), n, store.toggleNotes),
        ]
    }

    @ViewBuilder
    private var searchControls: some View {
#if targetEnvironment(macCatalyst)
        let (width, drawsChrome, height): (CGFloat?, Bool, CGFloat) = (searchClusterExpanded ? nil : 170, false, 24 * textScale)
#else
        let (width, drawsChrome, height): (CGFloat?, Bool, CGFloat) = (220, true, 28 * textScale)
#endif
        WeiBeiSearchField(
            text: store.searchesNotes ? $store.noteSearch : $store.readerSearch,
            prompt: searchPrompt, isFocused: $searchFieldFocused, fontSize: 12,
            focusRequest: paneState.searchFocusRequest, focusesOnAppear: true,
            drawsChrome: drawsChrome, chromeHeight: height, horizontalPadding: drawsChrome ? 8 : 2,
            onSubmit: {
                if store.searchesNotes { store.noteSearchRequest &+= 1 } else if showsReaderSearchResults { moveReaderSearchResult(1, focusResults: true) }
            },
            onEscape: closeSearch,
            onMove: { step in
                if store.searchesNotes { store.noteSearchRequest &+= step } else if showsReaderSearchResults { moveReaderSearchResult(step) }
            }
        )
        .frame(width: width).frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)

        if showsReaderSearchResults {
            let noMatch = readerSearchResultsReady && paneState.readerSearchResults.isEmpty
            Text(readerSearchResultStatus).weiBeiText(11, weight: .medium).monospacedDigit()
                .foregroundStyle(noMatch ? WeiBeiTheme.tertiaryInk : WeiBeiTheme.secondaryInk).fixedSize()
                .accessibilityLabel(Text(store.ui("搜索结果：", "Search results: ") + readerSearchResultStatus))
            searchNavButtons(disabled: !readerSearchResultsReady || paneState.readerSearchResults.isEmpty,
                             onPrev: { moveReaderSearchResult(-1, focusResults: true) }, onNext: { moveReaderSearchResult(1, focusResults: true) })
        }
        if store.searchesNotes && !store.noteSearch.isEmpty {
            if store.noteSearchFound == false { Text(store.ui("无匹配", "No matches")).weiBeiText(11, weight: .medium).foregroundStyle(WeiBeiTheme.tertiaryInk).fixedSize() }
            searchNavButtons(disabled: false, onPrev: { store.noteSearchRequest &-= 1 }, onNext: { store.noteSearchRequest &+= 1 })
        }
        searchStepButton("xmark", help: store.ui("关闭查找", "Close search"), action: closeSearch)
    }

    @ViewBuilder
    private func searchNavButtons(disabled: Bool, onPrev: @escaping () -> Void, onNext: @escaping () -> Void) -> some View {
        searchStepButton("chevron.up", help: store.ui("上一个匹配（⇧⌘G）", "Previous match (⇧⌘G)"), action: onPrev).keyboardShortcut("g", modifiers: [.command, .shift]).disabled(disabled)
        searchStepButton("chevron.down", help: store.ui("下一个匹配（⌘G）", "Next match (⌘G)"), action: onNext).keyboardShortcut("g", modifiers: .command).disabled(disabled)
    }

    private func searchStepButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
#if targetEnvironment(macCatalyst)
        Button(action: action) {
            Image(systemName: systemName).weiBeiText(11, weight: .semibold).frame(width: 22 * textScale, height: 22 * textScale).contentShape(Rectangle())
        }
        .buttonStyle(SearchClusterIconStyle()).accessibilityLabel(Text(help)).help(help)
#else
        topIconButton(systemName, help: help, action: action)
#endif
    }

    private var readerSearchResultStatus: String {
        guard readerSearchResultsReady else { return store.ui("查找中", "Finding…") }
        let count = paneState.readerSearchResults.count
        if count == 0 { return store.ui("无匹配", "No matches") }
        return paneState.readerSearchResultIndex < 0 ? store.ui("\(count) 处", "\(count) \(count == 1 ? "match" : "matches")") : "\(paneState.readerSearchResultIndex + 1) / \(count)"
    }

    private func moveReaderSearchResult(_ step: Int, focusResults: Bool = false) {
        guard readerSearchResultsReady else { return }
        paneState.selectReaderSearchResult(ReaderSearch.matchIndex(current: paneState.readerSearchResultIndex, step: step, count: paneState.readerSearchResults.count))
        if focusResults { readerSearchKeyboardFocusRequest &+= 1 }
    }

    private var trailingControls: some View {
        HStack(spacing: 0) {
#if !targetEnvironment(macCatalyst)
            if paneState.showDocumentSearch && store.canSearchCurrentDocument { searchControls }
#endif
            if showsSearchTrigger {
                topIconButton("magnifyingglass", help: searchPrompt, active: paneState.showDocumentSearch, actionID: "search", action: toggleReaderSearch)
            }
            topIconButton(store.appearanceMode.isDark ? "sun.max" : "moon", help: store.ui("切换深浅外观", "Toggle Light / Dark"), actionID: "appearance") {
                store.appearancePreference = store.appearanceMode.isDark ? .light : .dark
            }
            .animation(WeiBeiMotion.feedback, value: store.appearanceMode.isDark)
            WorkspacePersistStatusDot()
            SettingsTrigger { open in
                topIconButton("gearshape", help: store.ui("打开设置", "Open Settings"), actionID: "settings", action: open)
            }
        }
        .background { WeiBeiToolbarGroupBackground() }
    }

    private var showsSearchTrigger: Bool {
#if targetEnvironment(macCatalyst)
        store.canSearchCurrentDocument
#else
        store.canSearchCurrentDocument && !paneState.showDocumentSearch
#endif
    }

    private var leftPrimaryControls: some View {
        HStack(spacing: 0) {
            topIconButton("sidebar.left", help: libraryDrawer.isOpen ? store.ui("收起课程栏", "Hide course sidebar") : store.ui("打开课程栏", "Show course sidebar"),
                          active: libraryDrawer.isOpen, actionID: "library", action: store.toggleLibrary)
            topIconButton("chevron.left", help: store.ui("后退", "Back"), actionID: "back") { navigate(forward: false) }
                .weiBeiKeyboardShortcut(store.executableChord(for: .navigateBack)).disabled(!store.canNavigateBack)
            topIconButton("chevron.right", help: store.ui("前进", "Forward"), actionID: "forward") { navigate(forward: true) }
                .weiBeiKeyboardShortcut(store.executableChord(for: .navigateForward)).disabled(!store.canNavigateForward)
            if updateService.showsToolbarControl {
                WeiBeiUpdateControl().environmentObject(updateService).environmentObject(store).transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .background { WeiBeiToolbarGroupBackground() }
    }

    private var paneToggleCluster: some View {
        WeiBeiSegmentedControl(segments: paneDescriptors.map { .init(id: $0.id, systemImage: $0.role.systemImage, help: $0.help, isSelected: $0.visible, action: $0.toggle) })
    }
    private func navigate(forward: Bool) { withAnimation(WeiBeiMotion.layout) { forward ? store.navigateForwardInWorkspace() : store.navigateBackInWorkspace() } }
    private func closeSearch() {
        store.hideDocumentSearch()
        searchFocused.wrappedValue = false
    }
    private func toggleReaderSearch() {
        if paneState.showDocumentSearch { closeSearch() }
        else {
            store.revealDocumentSearch()
            searchFocused.wrappedValue = true
        }
    }
    private func topIconButton(_ systemName: String, help: String, active: Bool = false, actionID: String? = nil, action: @escaping () -> Void) -> some View {
        WeiBeiTopBarButton(id: actionID ?? systemName, systemImage: systemName, help: help, isSelected: active, action: action)
    }
}

private struct LayoutContentView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    @EnvironmentObject private var interaction: WorkspaceInteractionState
    @EnvironmentObject private var paneReorder: ThreePaneReorderState
    @StateObject private var paneHostRegistry = PersistentPaneHostRegistry()
    @AppStorage("documentThreePaneFirstSplit") private var firstSplitStorage: Double = 0.34
    @AppStorage("documentThreePaneSecondSplit") private var secondSplitStorage: Double = 0.67
    @AppStorage("documentNotesHalfSplit") private var halfSplitStorage: Double = 0.50

    var body: some View {
        let visibleOrder = store.visibleDocumentPaneOrder, normalizedOrder = store.normalizedThreePaneOrder
        GeometryReader { geometry in
            let frames = store.threePaneReorderFrameList(order: visibleOrder, fallback: estimatedFrames(count: visibleOrder.count, size: geometry.size))
            ZStack {
                StableDocumentWorkspace(
                    firstSplit: cgFloat($firstSplitStorage), secondSplit: cgFloat($secondSplitStorage), halfSplit: cgFloat($halfSplitStorage),
                    registry: paneHostRegistry, normalizedOrder: normalizedOrder, visibleOrder: visibleOrder,
                    draggedRole: paneReorder.drag?.role, reorderReleaseVelocity: paneReorder.releaseVelocity,
                    expansionRequest: store.paneExpansionRequest, appearanceMode: store.appearanceMode,
                    onFramesChange: { store.updateThreePaneReorderFrames(order: $0, frames: $1) },
                    onExpansionRequestHandled: { id in DispatchQueue.main.async { store.completePaneExpansionRequest(id) } }
                )
                if let drag = paneReorder.drag, let srcIdx = visibleOrder.firstIndex(of: drag.role), frames.indices.contains(srcIdx) {
                    let src = frames[srcIdx]
                    if let targetIdx = drag.targetIndex,
                       let visIdx = ThreePaneReorderTargeting.visibleHighlightIndex(completeOrderIndex: targetIdx, completeOrder: normalizedOrder, visibleOrder: visibleOrder),
                       frames.indices.contains(visIdx) {
                        let dst = frames[visIdx]
                        RoundedRectangle(cornerRadius: 12).fill(WeiBeiTheme.accentSoft.opacity(store.appearanceMode.isDark ? 0.16 : 0.12))
                            .overlay { RoundedRectangle(cornerRadius: 12).stroke(WeiBeiTheme.accent.opacity(0.30), lineWidth: 1).padding(8) }
                            .overlay(alignment: .topLeading) {
                                paneBadge(visibleOrder[visIdx], color: WeiBeiTheme.accent).padding(.horizontal, 10).padding(.vertical, 6)
                                    .weibeiEtchedCapsuleBackground(fill: WeiBeiTheme.paperRaised.opacity(0.72), stroke: WeiBeiTheme.hairline.opacity(0.4), contactShadow: true)
                                    .clipShape(Capsule()).padding(14)
                            }
                            .allowsHitTesting(false).frame(width: dst.width, height: dst.height).position(x: dst.midX, y: dst.midY)
                    }
                    ZStack(alignment: .topLeading) {
                        WeiBeiTheme.paper
                        paneBadge(drag.role, color: WeiBeiTheme.secondaryInk).padding(.horizontal, 12).frame(height: 34)
                    }
                    .frame(width: src.width, height: src.height).clipped().allowsHitTesting(false).opacity(0.11)
                    .overlay { Rectangle().stroke(WeiBeiTheme.accent.opacity(0.22), lineWidth: 1) }
                    .position(x: src.midX + min(max(drag.translation, -geometry.size.width), geometry.size.width), y: src.midY)
                    .shadow(color: WeiBeiTheme.ink.opacity(store.appearanceMode.isDark ? 0.38 : 0.14), radius: 22, y: 12).zIndex(8)
                }
            }
        }
        .transition(WeiBeiTransition.layout)
        .animation(nil, value: interaction.agentSurface).animation(nil, value: paneState.showReader)
        .animation(nil, value: paneState.showAgent).animation(nil, value: paneState.showNotes)
    }

    private func paneBadge(_ role: WorkspacePaneRole, color: Color) -> some View {
        Label(role.label(language: store.interfaceLanguage), systemImage: role.systemImage).weiBeiText(12, weight: .semibold).foregroundStyle(color)
    }

    private func estimatedFrames(count: Int, size: CGSize) -> [CGRect] {
        let d: CGFloat = 10, minW = ContentRailMetrics.railOnlyWidth, h = max(size.height, 1)
        let clamp: (CGFloat, CGFloat, CGFloat) -> CGFloat = { min(max($0, $1), max($1, $2)) }
        switch count {
        case 0: return []
        case 1: return [CGRect(origin: .zero, size: size)]
        case 2:
            let usable = max(size.width - d, 1), w0 = clamp(CGFloat(halfSplitStorage) * usable, minW, usable - minW)
            return [CGRect(x: 0, y: 0, width: w0, height: h), CGRect(x: w0 + d, y: 0, width: max(minW, usable - w0), height: h)]
        default:
            let usable = max(size.width - 2 * d, 1)
            let w0 = clamp(CGFloat(firstSplitStorage) * usable, minW, usable - 2 * minW)
            let w1 = clamp(CGFloat(secondSplitStorage - firstSplitStorage) * usable, minW, usable - w0 - minW)
            return [CGRect(x: 0, y: 0, width: w0, height: h), CGRect(x: w0 + d, y: 0, width: w1, height: h), CGRect(x: w0 + w1 + 2 * d, y: 0, width: max(minW, usable - w0 - w1), height: h)]
        }
    }

    private func cgFloat(_ storage: Binding<Double>) -> Binding<CGFloat> {
        Binding(get: { CGFloat(storage.wrappedValue) }, set: { storage.wrappedValue = Double($0) })
    }
}

struct OwnerToken: Equatable {
    let role: WorkspacePaneRole
    let generation: Int
}

#if !targetEnvironment(macCatalyst)
final class PersistentPaneHostRegistry: ObservableObject {
    private var hosts: [WorkspacePaneRole: NSHostingView<AnyView>] = [:]
    private var owners: [WorkspacePaneRole: OwnerToken] = [:]
    private var sequence = 0

    @MainActor func attach(_ role: WorkspacePaneRole, to container: NSView, store: WorkspaceStore, reusing existing: OwnerToken? = nil) -> OwnerToken {
        let owner: OwnerToken
        if let existing, existing.role == role, owners[role] == existing {
            owner = existing
        } else {
            sequence += 1
            owner = OwnerToken(role: role, generation: sequence)
            owners[role] = owner
        }
        let host = hosts[role] ?? {
            let root = PersistentPaneRoot(role: role)
                .environmentObject(store).environmentObject(store.paneState).environmentObject(store.interaction)
                .environmentObject(store.threePaneReorder).environmentObject(store.libraryDrawer)
            let created = PaneContentHostingView(rootView: AnyView(root))
            (created.identifier, created.autoresizingMask) = (NSUserInterfaceItemIdentifier("persistent-pane-\(role.rawValue)"), [.width, .height])
            hosts[role] = created
            return created
        }()
        if host.superview !== container {
            host.removeFromSuperview()
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
        }
        host.frame = container.bounds
        return owner
    }

    func detach(_ owner: OwnerToken, from container: NSView) {
        guard owners[owner.role] == owner, let host = hosts[owner.role], host.superview === container else { return }
        host.removeFromSuperview()
        owners[owner.role] = nil
    }
}

private final class PaneContentHostingView: NSHostingView<AnyView> { override var mouseDownCanMoveWindow: Bool { false } }

struct PersistentPaneHost: NSViewRepresentable {
    @EnvironmentObject private var store: WorkspaceStore
    let role: WorkspacePaneRole
    let registry: PersistentPaneHostRegistry

    final class Container: NSView {
        private var role: WorkspacePaneRole?, registry: PersistentPaneHostRegistry?, owner: OwnerToken?
        private weak var store: WorkspaceStore?
        override var mouseDownCanMoveWindow: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return detach() }
            owner = nil
            attachIfVisible()
        }
        func update(role: WorkspacePaneRole, registry: PersistentPaneHostRegistry, store: WorkspaceStore) {
            if self.role != role || self.registry !== registry { detach() }
            (self.role, self.registry, self.store) = (role, registry, store)
            attachIfVisible()
        }
        private func attachIfVisible() {
            guard window != nil, let role, let registry, let store else { return }
            owner = registry.attach(role, to: self, store: store, reusing: owner)
        }
        func detach() {
            if let owner { registry?.detach(owner, from: self) }
            self.owner = nil
        }
    }

    func makeNSView(context: Context) -> Container {
        let view = Container()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ container: Container, context: Context) {
        container.isHidden = store.courseWorkspacePresented
        container.update(role: role, registry: registry, store: store)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite, w >= 0, h >= 0 else { return nil }
        return CGSize(width: w, height: h)
    }
    static func dismantleNSView(_ container: Container, coordinator: Void) { container.detach() }
}
#endif

struct PersistentPaneRoot: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var paneState: WorkspacePaneState
    let role: WorkspacePaneRole

    var body: some View {
        Group {
#if targetEnvironment(macCatalyst)
            if #available(iOS 26.0, *) { pane.scrollEdgeEffectHidden(true, for: .top) } else { pane }
#else
            pane.weiBeiChoicePanelHost()
#endif
        }
#if targetEnvironment(macCatalyst)
        .environment(\.weiBeiTextScale, store.interfaceTextScale.multiplier).weiBeiMotionScoped().preferredColorScheme(store.appearanceMode.colorScheme)
#endif
    }

    @ViewBuilder
    private var pane: some View {
        let reorderRole: WorkspacePaneRole? = [paneState.showReader, paneState.showAgent, paneState.showNotes].filter(\.self).count > 1 ? role : nil
        switch role {
        case .reader: ReaderView(showsFloatingTitle: true, floatingTitleReorderRole: reorderRole).frame(minHeight: 280).foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paper)
        case .agent: AgentPaneView(showsPaneHeader: false, reorderRole: reorderRole)
        case .notes: NotePaneView(showsPaneHeader: false, reorderRole: reorderRole)
        }
    }
}

struct WeiBeiDroppedFileResult {
    var urls: [URL] = [], securityScopedURLs: [URL] = [], temporaryDirectories: [URL] = [], failures: [String] = []
    func release() {
        securityScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        WeiBeiDroppedFileURLs.removeTemporaryDirectories(temporaryDirectories)
    }
}

enum WeiBeiDroppedFileURLs {
    private static func collect(
        _ providers: [NSItemProvider], work: (Int, NSItemProvider, @escaping (WeiBeiDroppedFileResult) -> Void) -> Void, completion: @escaping (WeiBeiDroppedFileResult) -> Void
    ) -> Bool {
        guard !providers.isEmpty else { return false }
        let lock = NSLock(), group = DispatchGroup()
        var results = Array(repeating: WeiBeiDroppedFileResult(), count: providers.count)
        for (i, p) in providers.enumerated() {
            group.enter()
            work(i, p) { res in
                lock.withLock { results[i] = res }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            completion(WeiBeiDroppedFileResult(urls: results.flatMap(\.urls), securityScopedURLs: results.flatMap(\.securityScopedURLs),
                                               temporaryDirectories: results.flatMap(\.temporaryDirectories), failures: results.flatMap(\.failures)))
        }
        return true
    }

    static func loadTransferredFiles(_ providers: [NSItemProvider], sourceURLs: [URL], completion: @escaping (WeiBeiDroppedFileResult) -> Void) -> Bool {
        collect(providers, work: { i, p, finish in
            let meta = sourceURLs.count == providers.count ? sourceURLs[i] : nil
            if let type = preferredContentType(for: p, metadata: meta) {
                p.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, _, err in finish(stage(url: url, error: err, metadata: meta, provider: p)) }
            } else if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, err in finish(stage(url: fileURL(from: item), error: err, metadata: meta, provider: p)) }
            } else {
                finish(WeiBeiDroppedFileResult(failures: [p.suggestedName ?? "file representation unavailable"]))
            }
        }, completion: completion)
    }

    static func removeTemporaryDirectories(_ directories: [URL]) {
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        for dir in directories where dir.lastPathComponent.hasPrefix("WeiBeiDroppedFiles-") && dir.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == parent {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    static func load(_ providers: [NSItemProvider], completion: @escaping (WeiBeiDroppedFileResult) -> Void) -> Bool {
        collect(providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }, work: { _, p, finish in
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, err in
                if let url = fileURL(from: item) {
                    finish(WeiBeiDroppedFileResult(urls: [url], securityScopedURLs: url.startAccessingSecurityScopedResource() ? [url] : []))
                } else {
                    finish(WeiBeiDroppedFileResult(failures: [err?.localizedDescription ?? p.suggestedName ?? "public.file-url"]))
                }
            }
        }, completion: completion)
    }

    private static func preferredContentType(for p: NSItemProvider, metadata: URL?) -> String? {
        if let pref = metadata.flatMap({ UTType(filenameExtension: $0.pathExtension) }), p.hasItemConformingToTypeIdentifier(pref.identifier) { return pref.identifier }
        return p.registeredTypeIdentifiers.first {
            guard let t = UTType($0), !t.conforms(to: .url) else { return false }
            return t == .folder || t.conforms(to: .content) || t.conforms(to: .data)
        }
    }

    private static func stage(url: URL?, error: Error?, metadata: URL?, provider: NSItemProvider) -> WeiBeiDroppedFileResult {
        var dir: URL?
        do {
            if let error { throw error }
            guard let url, url.isFileURL else { throw CocoaError(.fileReadUnknown) }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let owned = FileManager.default.temporaryDirectory.appendingPathComponent("WeiBeiDroppedFiles-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            dir = owned
            let name = metadata?.lastPathComponent ?? provider.suggestedName.map { URL(fileURLWithPath: $0).lastPathComponent } ?? url.lastPathComponent
            guard !name.isEmpty, name != ".", name != ".." else { throw CocoaError(.fileReadInvalidFileName) }
            let target = owned.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
            var coordErr: NSError?, copyErr: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { readable in
                do {
                    if let html = try HTMLResourceImport.dataIfHTML(at: readable) { try html.write(to: target, options: .withoutOverwriting) }
                    else { try FileManager.default.copyItem(at: readable, to: target) }
                } catch { copyErr = error }
            }
            if let err = coordErr ?? copyErr { throw err }
            guard FileManager.default.fileExists(atPath: target.path) else { throw CocoaError(.fileReadUnknown) }
            return WeiBeiDroppedFileResult(urls: [target], temporaryDirectories: [owned])
        } catch {
            if let dir { removeTemporaryDirectories([dir]) }
            return WeiBeiDroppedFileResult(failures: [error.localizedDescription])
        }
    }

    private static func fileURL(from item: NSSecureCoding?) -> URL? {
        let url: URL? = switch item {
        case let v as URL: v
        case let v as Data: URL(dataRepresentation: v, relativeTo: nil)
        case let v as String: URL(string: v)
        default: nil
        }
        return (url?.isFileURL == true && url?.path.isEmpty == false) ? url : nil
    }
}
