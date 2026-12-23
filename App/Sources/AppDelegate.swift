import UIKit
import SwiftUI
import WeiBeiCore

final class AppDelegate: UIResponder, UIApplicationDelegate {
#if WEIBEI_ACCEPTANCE_CHECKS
    static let checksConversation = CommandLine.arguments.contains("--self-check")
        || Bundle.main.bundleIdentifier?.hasSuffix(".conversationcheck") == true
    static let usesFixture = checksConversation || CommandLine.arguments.contains("--fixtures")
    static var businessCheckEndpoint: String? {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".businesscheck") == true,
              let value = Bundle.main.object(forInfoDictionaryKey: "LabBusinessCheckEndpoint") as? String,
              value.hasPrefix("http://127.0.0.1:") else { return nil }
        return value
    }
#else
    static let checksConversation = false, usesFixture = false
#endif

    static let workspace: WorkspaceStore = {
        WeiBeiPerf.beginLaunch()
        WorkspaceStore.loadPersistedGlassIntensity()
        WorkspaceStore.loadPersistedAccentPreference()
        if Bundle.main.bundleIdentifier == "com.changfenhuang.weibei" { return WorkspaceStore() }
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier!, isDirectory: true)
            .appendingPathComponent("Workspace", isDirectory: true)
        setenv("WEIBEI_WORKSPACE_DIR", root.path, 1)
        return WorkspaceStore(workspaceDirectory: root, noteBackupRootURL: root.appendingPathComponent(NoteBackupRing.subdirectoryName), startsAtBlankEntries: true)
    }()

    static let updates: WeiBeiUpdateService = {
        let s = WeiBeiUpdateService()
        s.prepareForInstallation = { await AppDelegate.workspace.prepareForUserRequestedRelaunch() }
        return s
    }()

    private static let specialKeyInputs = [
        "return": "\r", "up": UIKeyCommand.inputUpArrow, "down": UIKeyCommand.inputDownArrow,
        "left": UIKeyCommand.inputLeftArrow, "right": UIKeyCommand.inputRightArrow
    ]
    private static let helpURLs = ["help-feedback": WeiBeiHelpLinks.feedback, "help-website": WeiBeiHelpLinks.website, "help-privacy": WeiBeiHelpLinks.privacy]
    private static let shortcutActions: [AppShortcutID: (WorkspaceStore) -> Void] = [
        .commandPalette: { $0.commandPalettePresented.toggle() }, .newConversation: { _ = $0.createStudySession(courseID: nil) },
        .navigateBack: { $0.navigateBackInWorkspace() }, .navigateForward: { $0.navigateForwardInWorkspace() },
        .courseIndex: { $0.toggleLibrary() }, .searchInMaterial: { $0.revealDocumentSearch() },
        .focusLibrary: { $0.focus(.library) }, .focusReader: { $0.focus(.reader) },
        .focusNotes: { $0.focus(.notes) }, .focusChat: { $0.focus(.agent) },
        .previousMaterial: { $0.selectAdjacentItem(step: -1) }, .nextMaterial: { $0.selectAdjacentItem(step: 1) },
        .selectionPrompt: { $0.setAgentSurface(.selectionFloat) }, .hideChatOverlay: { $0.dismissFloatingSelectionAgent() },
        .applyAgentAnswerToNote: { $0.applyLastAgentAnswerToNote() }, .replaceNoteSelection: { $0.replaceSelectionWithLastAgentAnswer() },
        .applyAgentPatchToEditor: { $0.applyAgentPatchToEditor() }, .copyCurrentReference: { $0.copyCurrentReference() },
        .submitAgentDraft: { _ in focusedComposer()?.submitAgentDraft?() }
    ]
    private static let shortcutEnabled: [AppShortcutID: (WorkspaceStore) -> Bool] = [
        .commandPalette: { _ in !anyFirstResponder { sequence(first: $0, next: \.superview).contains { String(describing: type(of: $0)) == "MarkdownWebView" } } },
        .submitAgentDraft: { _ in focusedComposer() != nil },
        .navigateBack: { $0.canNavigateBack }, .navigateForward: { $0.canNavigateForward },
        .searchInMaterial: { $0.canSearchCurrentDocument },
        .applyAgentAnswerToNote: { $0.canApplyAgentAnswer }, .applyAgentPatchToEditor: { $0.canApplyAgentAnswer },
        .replaceNoteSelection: { $0.canReplaceNoteSelection }, .copyCurrentReference: { $0.canCopyReference },
        .selectionPrompt: { $0.canUseSelectionAgentSurface }, .hideChatOverlay: { $0.agentSurface != .hidden }
    ]
    private static var canExportNotePDF: Bool {
        workspace.activeNoteItemID != nil && workspace.notePDFExportRequest == nil && !workspace.courseWorkspacePresented && !workspace.notePickerPresented
    }

    private var lifecycleObservers: [NSObjectProtocol] = []
    private var saveTask: Task<Void, Never>?, backgroundTask: UIBackgroundTaskIdentifier = .invalid, saveAttemptID: UUID?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        WeiBeiTypography.registerBundledFonts()
        guard !Self.usesFixture else { return true }
        _ = Self.workspace
        let defaults = UserDefaults.standard, keys = [WeiBeiUpdateService.pendingInstallationBuildKey, WeiBeiUpdateService.pendingInstallationVersionKey]
        if defaults.string(forKey: keys[0]) == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           let version = defaults.string(forKey: keys[1]) {
            Self.workspace.showTransientNoteStatus(Self.workspace.ui("已更新到 \(version)", "Updated to \(version)"))
            keys.forEach(defaults.removeObject)
        }
        lifecycleObservers = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveWorkspace() }
            }
        }
        return true
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        guard !Self.usesFixture, builder.system == .main else { return }
        let s = Self.workspace, action = #selector(CatalystWorkspaceCommandController.performWorkspaceCommand(_:))
        func keyCmd(_ title: String, _ key: String, _ id: String, mod: UIKeyModifierFlags = .command, hidden: Bool = false) -> UIKeyCommand {
            let cmd = UIKeyCommand(title: title, action: action, input: key, modifierFlags: mod, propertyList: id)
            cmd.wantsPriorityOverSystemBehavior = id == AppShortcutID.searchInMaterial.rawValue || id == AppShortcutID.submitAgentDraft.rawValue
            if hidden { cmd.attributes = .hidden }
            return cmd
        }
        func item(_ zh: String, _ en: String, _ id: String, key: String? = nil, mod: UIKeyModifierFlags = .command, hidden: Bool = false) -> UICommand {
            key.map { keyCmd(s.ui(zh, en), $0, id, mod: mod, hidden: hidden) } ?? UICommand(title: s.ui(zh, en), action: action, propertyList: id)
        }
        func shortcut(_ id: AppShortcutID) -> UIKeyCommand? {
            s.executableChord(for: id).map { keyCmd(id.title(language: s.interfaceLanguage), Self.specialKeyInputs[$0.key] ?? $0.key, id.rawValue, mod: $0.modifiers) }
        }
        func inline(_ title: String = "", _ children: [UIMenuElement]) -> UIMenu { UIMenu(title: title, options: .displayInline, children: children) }

        ([.textSize, .open, .find, .textColor, .newScene] as [UIMenu.Identifier]).forEach(builder.remove)
        builder.replaceChildren(ofMenu: .preferences) { _ in [item("设置…", "Settings…", "settings", key: ",")] }
        let fileItems: [UIMenuElement] = [item("新建空白笔记", "New Blank Note", "new-note", key: "n")]
            + [shortcut(.newConversation)].compactMap { $0 }
            + [item("打开文稿", "Open Document", "open", key: "o"), item("打开课程空间", "Open Course Space", "courses", key: "0"),
               item("导出笔记为 PDF…", "Export Note as PDF…", "export-note-pdf")]
        builder.insertChild(inline("", fileItems), atStartOfMenu: .file)
        let movedOut: Set<AppShortcutID> = [.applyAgentAnswerToNote, .copyCurrentReference, .newConversation]
        let groups = AppShortcutGroup.allCases.map { g in
            inline(g.title(language: s.interfaceLanguage), g.shortcuts.compactMap { movedOut.contains($0) ? nil : shortcut($0) })
        }
        builder.insertChild(UIMenu(title: s.ui("工作台", "Workspace"), children: groups), atEndOfMenu: .view)
        builder.insertChild(UIMenu(title: s.ui("文字大小", "Text Size"), children: [
            item("放大文字", "Zoom In", "zoom-in", key: "+"), item("放大文字", "Zoom In", "zoom-in-equals", key: "=", hidden: true),
            item("缩小文字", "Zoom Out", "zoom-out", key: "-"),
            item("重置文字大小", "Reset Text Size", "zoom-reset", key: "0", mod: [.command, .alternate])
        ]), atEndOfMenu: .view)
        let editItems = [AppShortcutID.applyAgentAnswerToNote, .copyCurrentReference].compactMap(shortcut)
        if !editItems.isEmpty { builder.insertChild(inline("", editItems), atEndOfMenu: .edit) }
        builder.insertChild(inline("", [item("检查更新…", "Check for Updates…", "check-updates")]), atEndOfMenu: .application)
        builder.replaceChildren(ofMenu: .help) { _ in
            [("反馈问题…", "Report an Issue…", "help-feedback"), ("魏碑官网", "WeiBei Website", "help-website"),
             ("隐私说明", "Privacy", "help-privacy")].map { item($0.0, $0.1, $0.2) }
        }
    }

    func validateWorkspaceCommand(_ command: UICommand) {
        guard let v = command.propertyList as? String else { return }
        let enabled = v == "settings" || (!Self.workspace.settingsPresented && (v == "export-note-pdf"
            ? Self.canExportNotePDF : AppShortcutID(rawValue: v).flatMap { Self.shortcutEnabled[$0] }?(Self.workspace) ?? true))
        if enabled { command.attributes.remove(.disabled) } else { command.attributes.insert(.disabled) }
    }

    func performWorkspaceCommand(_ command: UICommand) {
        guard let value = command.propertyList as? String else { return }
        let s = Self.workspace
        guard !s.settingsPresented || value == "settings" else { return }
        if let url = Self.helpURLs[value] { return UIApplication.shared.open(url, options: [:], completionHandler: nil) }
        switch value {
        case "settings": s.settingsPresented = true
        case "check-updates": Self.updates.checkForUpdates()
        case "new-note": Self.revealWorkspaceThen { s.promptCreateBlankNotebookNote() }
        case "open": Self.revealWorkspaceThen { s.importFilesFromPanel() }
        case "courses": s.presentCourseWorkspace(.hub)
        case "export-note-pdf": if Self.canExportNotePDF, let id = s.activeNoteItemID { s.notePDFExportRequest = NotePDFExportRequest(itemID: id) }
        case "zoom-in", "zoom-in-equals", "zoom-out", "zoom-reset":
            let next: WeiBeiTypography.TextScale? = value == "zoom-reset" ? .standard
                : (value == "zoom-out" ? s.interfaceTextScale.nextSmaller : s.interfaceTextScale.nextLarger)
            if let next { s.setInterfaceTextScale(next) }
        default:
            guard let id = AppShortcutID(rawValue: value) else { return }
            Self.revealWorkspaceThen {
                guard id != .toggleAppearance else { return s.toggleLightDarkAppearance() }
                withAnimation(WeiBeiMotion.layout) { Self.shortcutActions[id]?(s) }
            }
        }
    }

    private static func revealWorkspaceThen(_ action: () -> Void) {
        if workspace.courseWorkspacePresented { workspace.dismissCourseWorkspace() }
        action()
    }

    private static func anyFirstResponder(matching predicate: (UIView) -> Bool) -> Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).compactMap(firstResponder).contains(where: predicate)
    }
    private static func focusedComposer() -> AgentComposerTextEditor.ComposerTextView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow),
              let editor = firstResponder(in: window) as? AgentComposerTextEditor.ComposerTextView,
              editor.markedTextRange == nil, editor.submitAgentDraft != nil else { return nil }
        return editor
    }
    fileprivate static func firstResponder(in view: UIView) -> UIView? {
        view.isFirstResponder ? view : view.subviews.lazy.compactMap(firstResponder).first
    }

    func saveWorkspace() {
        guard !Self.usesFixture, saveTask == nil else { return }
        finishBackgroundSave()
        let attemptID = UUID()
        saveAttemptID = attemptID
        Self.workspace.commitCurrentReaderLocation()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "保存魏碑工作台") { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.saveAttemptID == attemptID else { return }
                self.saveTask?.cancel()
                self.finishBackgroundSave(attemptID: attemptID)
                Task { @MainActor in _ = await Self.workspace.flushPendingWorkspaceSaveAsync() }
            }
        }
        saveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func stillCurrent() -> Bool { !Task.isCancelled && saveAttemptID == attemptID }
            let s = Self.workspace, captured = await s.freshActiveNoteEditorSnapshot()
            guard stillCurrent() else { return }
            await s.flushPendingNotePersistenceAsync(flushWorkspace: false)
            guard stillCurrent() else { return }
            let saved = await s.flushPendingWorkspaceSaveAsync()
            guard stillCurrent() else { return }
            let sess = s.noteEditingSession, snap = s.latestNoteEditorSnapshot
            let missing = (sess.dirty && (!captured || snap?.documentID != sess.documentID || snap?.revision != sess.currentRevision))
                || (!captured && s.blankNoteDraftMaterialID != nil)
            if UIApplication.shared.applicationState == .background, (missing || !saved),
               !(Self.updates.status == .installing && s.allowsUnsavedRelaunch) {
                if missing {
                    s.showImportantOperationError(s.ui("笔记最新内容尚未安全保存，请保持窗口打开并重试。",
                                                       "The latest note is not safely saved. Keep the window open and retry."))
                }
                saveTask = nil
                UIApplication.shared.requestSceneSessionActivation(UIApplication.shared.openSessions.first, userActivity: nil, options: nil) { error in
                    WeiBeiLog.noteRepair.error("code=catalyst_save_reopen_failed reason=\(error.localizedDescription, privacy: .private)")
                }
                return
            }
            finishBackgroundSave(attemptID: attemptID)
        }
    }

    func sceneBecameActive() {
        if saveTask == nil { finishBackgroundSave() }
        Task { await Self.workspace.reconcileActiveNoteEditorWithBackingFile() }
    }

    private func finishBackgroundSave(attemptID: UUID? = nil) {
        if let attemptID, saveAttemptID != attemptID { return }
        (saveTask, saveAttemptID) = (nil, nil)
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func applicationWillTerminate(_ application: UIApplication) {
        guard !Self.usesFixture else { return }
        Self.workspace.cancelAllAgentRequests()
        Self.workspace.commitCurrentReaderLocation()
        _ = Self.workspace.flushPendingWorkspaceSave()
        Self.workspace.shutdownAgentRuntime()
    }
}

@main
struct CatalystWeiBeiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup("魏碑") {
#if WEIBEI_ACCEPTANCE_CHECKS
            if AppDelegate.usesFixture { CatalystFixtureHost() } else { workspaceContent }
#else
            workspaceContent
#endif
        }
    }
    private var workspaceContent: some View {
        CatalystWorkspaceCommandHost(appDelegate: appDelegate)
            .ignoresSafeArea(.container, edges: .top)
            .onOpenURL { AppDelegate.workspace.receiveExternalFileForConfirmedImport($0) }
            .onChange(of: scenePhase) { _, phase in if phase == .active { appDelegate.sceneBecameActive() } }
#if WEIBEI_ACCEPTANCE_CHECKS
            .task {
                if CommandLine.arguments.contains("--drag-profile"), Bundle.main.bundleIdentifier?.hasSuffix(".dragprofile") == true {
                    await CatalystBusinessCheck.runDragProfile(store: AppDelegate.workspace)
                } else if let endpoint = AppDelegate.businessCheckEndpoint {
                    if CommandLine.arguments.contains("--quit-save-check") || CommandLine.arguments.contains("--verify-quit-save") {
                        await CatalystBusinessCheck.runQuitSaveCheck(store: AppDelegate.workspace)
                    } else { await CatalystBusinessCheck.run(store: AppDelegate.workspace, endpoint: endpoint) }
                }
            }
#endif
    }
}

private struct CatalystWorkspaceCommandHost: UIViewControllerRepresentable {
    let appDelegate: AppDelegate
    func makeUIViewController(context: Context) -> CatalystWorkspaceCommandController { CatalystWorkspaceCommandController(appDelegate: appDelegate) }
    func updateUIViewController(_ controller: CatalystWorkspaceCommandController, context: Context) {}
}

private final class CatalystWorkspaceCommandController: UIHostingController<CatalystWorkspaceRoot> {
    private let appDelegate: AppDelegate
    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        super.init(rootView: CatalystWorkspaceRoot(store: AppDelegate.workspace))
        view.backgroundColor = .clear
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if AppDelegate.firstResponder(in: view) == nil { becomeFirstResponder() }
    }
    override func validate(_ command: UICommand) {
        if command.action == #selector(performWorkspaceCommand(_:)) { appDelegate.validateWorkspaceCommand(command) }
        else { super.validate(command) }
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(performWorkspaceCommand(_:)) || super.canPerformAction(action, withSender: sender)
    }
    @objc func performWorkspaceCommand(_ command: UICommand) { appDelegate.performWorkspaceCommand(command) }
}

enum WeiBeiHelpLinks {
    static let feedback = WeiBeiFeedbackLink.newIssue
    static let website = URL(string: "https://wroughtmind.github.io/weibei/")!
    static let privacy = URL(string: "https://github.com/WroughtMind/weibei/blob/main/PRIVACY.md")!
}

#if WEIBEI_ACCEPTANCE_CHECKS
private struct CatalystFixtureHost: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WorkspaceController { WorkspaceController() }
    func updateUIViewController(_ controller: WorkspaceController, context: Context) {}
}
#endif

private struct CatalystWorkspaceRoot: View {
    @ObservedObject var store: WorkspaceStore
    @Environment(\.colorScheme) private var systemAppearance
    var body: some View {
        ContentView()
            .workspaceEnvironment(store).environmentObject(AppDelegate.updates)
            .preferredColorScheme(store.appearanceMode.colorScheme)
            .environment(\.weiBeiTextScale, store.interfaceTextScale.multiplier)
            .modifier(WeiBeiAppearanceTransition(mode: store.appearanceMode))
            .background(CatalystWindowChrome(appearanceMode: store.appearanceMode))
            .onChange(of: store.customShortcutOverrides) { _, _ in UIMenuSystem.main.setNeedsRebuild() }
            .onChange(of: store.interfaceLanguage) { _, _ in UIMenuSystem.main.setNeedsRebuild() }
            .onChange(of: systemAppearance, initial: true) { _, _ in store.refreshAppearanceForSystemChange() }
    }
}
