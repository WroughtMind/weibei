import UIKit
import SwiftUI
import WeiBeiCore

/// The shared pane container owns the transition inside the original toolbar.
@MainActor func configurePaneTopScrollEdges(in view: UIView) {
    if #available(iOS 26.0, *), let scroll = view as? UIScrollView {
        // WebKit tracks its temporary hiding separately from the client's
        // setting. Always register ours, even when the effect is hidden now.
        scroll.topEdgeEffect.isHidden = true
        // The outer viewport owns the window edge. Nested HTML scrollers
        // belong to WebKit and may be created after this view is configured.
        return
    }
    for child in view.subviews { configurePaneTopScrollEdges(in: child) }
}

/// Native toolbar items own their hit regions; drawing controls under a hidden
/// titlebar leaves AppKit's window double-click handling over those controls.
struct CatalystTopBar: UIViewControllerRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let leading: AnyView
    let center: AnyView
    let trailing: AnyView
    let overflowMenus: [UIMenu]
    let isVisible: Bool
    let isFullScreen: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update([leading, center, trailing], menus: overflowMenus,
                          isVisible: isVisible, isFullScreen: isFullScreen, reduceMotion: reduceMotion)
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.tearDown()
    }

    final class Controller: UIViewController, NSToolbarDelegate {
        private let identifiers = ["weibei.navigation", "weibei.panes", "weibei.actions"].map { NSToolbarItem.Identifier($0) }
        private var contents = Array(repeating: AnyView(EmptyView()), count: 3)
        private let hosts = NSHashTable<HostingView>.weakObjects()
        private let toolbar = NSToolbar(identifier: "weibei.workspace")
        private var menus = (0..<3).map { _ in UIMenu(children: []) }
        private weak var scene: UIWindowScene?
        private var showsToolbar = true
        private var isFullScreen = false
        private var reduceMotion = false

        override func loadView() {
            let probe = Probe()
            probe.changed = { [weak self] in self?.attach() }
            view = probe
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            toolbar.centeredItemIdentifiers = [identifiers[1]]
        }

        func update(_ contents: [AnyView], menus: [UIMenu], isVisible: Bool, isFullScreen: Bool, reduceMotion: Bool) {
            loadViewIfNeeded()
            self.menus = menus
            self.contents = contents
            for host in hosts.allObjects { host.update(contents[host.index]) }
            for item in toolbar.items {
                guard let index = identifiers.firstIndex(of: item.itemIdentifier) else { continue }
                item.label = menus[index].title
                item.itemMenuFormRepresentation = menus[index]
            }
            showsToolbar = isVisible
            self.isFullScreen = isFullScreen
            self.reduceMotion = reduceMotion
            attach()
        }

        private func attach() {
            guard let next = view.window?.windowScene else { return }
            if scene !== next { detach(); scene = next }
            next.titlebar?.toolbarStyle = .unifiedCompact
            next.titlebar?.autoHidesToolbarInFullScreen = true
            // Keep the toolbar's identity for file drops and popovers. In full
            // screen AppKit presents the window buttons at the screen edge;
            // the workspace's controls have their own in-content hover area.
            if next.titlebar?.toolbar !== toolbar { next.titlebar?.toolbar = toolbar }
            if isFullScreen {
                for index in toolbar.items.indices.reversed() { toolbar.removeItem(at: index) }
            } else if toolbar.items.isEmpty {
                for (index, identifier) in toolbarDefaultItemIdentifiers(toolbar).enumerated() {
                    toolbar.insertItem(withItemIdentifier: identifier, at: index)
                }
            }
            CatalystDesktopWindow.shared.setWorkspaceToolbarVisible(showsToolbar, toolbar: toolbar,
                                                                   reduceMotion: reduceMotion)
        }

        func detach() {
            CatalystDesktopWindow.shared.unregisterWorkspaceToolbar(toolbar: toolbar)
            if scene?.titlebar?.toolbar === toolbar { scene?.titlebar?.toolbar = nil }
            scene = nil
        }

        func tearDown() {
            (viewIfLoaded as? Probe)?.changed = nil
            detach()
            toolbar.delegate = nil
            hosts.allObjects.forEach { $0.tearDown() }
            hosts.removeAllObjects()
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            identifiers + [.flexibleSpace]
        }
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [identifiers[0], .flexibleSpace, identifiers[1], .flexibleSpace, identifiers[2]]
        }
        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            guard let index = identifiers.firstIndex(of: identifier) else { return nil }
            // AppKit may request another instance of an identifier. Each item
            // needs its own UIView; never move a previous item's host into it.
            let host = HostingView(index: index, content: contents[index])
            hosts.add(host)
            let item = NSUIViewToolbarItem(itemIdentifier: identifier, uiView: host)
            // The hosted SwiftUI buttons own their individual enabled states.
            // This container has no target/action for AppKit to validate.
            item.autovalidates = false
            item.isEnabled = true
            item.isBordered = false
            if index == 2 { item.visibilityPriority = .high }
            item.label = menus[index].title
            item.itemMenuFormRepresentation = menus[index]
            return item
        }

        private final class Probe: UIView {
            var changed: (() -> Void)?
            override func didMoveToWindow() { super.didMoveToWindow(); changed?() }
        }
    }

    /// NSUIViewToolbarItem supplies its own UIKit container controller. Follow
    /// that actual view hierarchy instead of parenting to the zero-height probe.
    final class HostingView: UIView {
        let index: Int
        let controller: UIHostingController<AnyView>
        private var isActive = true

        init(index: Int, content: AnyView) {
            self.index = index
            controller = UIHostingController(rootView: AnyView(content.fixedSize(horizontal: true, vertical: true)))
            super.init(frame: .zero)
            // Match the workspace root's nonzero Catalyst pointer surface in
            // transparent icon gaps, without adding visible toolbar chrome.
            let pointerSurface = UIColor(white: 0, alpha: 1.0 / 255)
            backgroundColor = pointerSurface
            // AppKit already positions this item inside the native toolbar.
            // Inheriting its container's safe area moves the icons outside the hit region.
            controller.safeAreaRegions = []
            controller.sizingOptions = .intrinsicContentSize
            controller.view.backgroundColor = pointerSurface
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
                setContentHuggingPriority(.required, for: axis)
                setContentCompressionResistancePriority(.required, for: axis)
            }
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var intrinsicContentSize: CGSize { controller.view.intrinsicContentSize }
        override func sizeThatFits(_ size: CGSize) -> CGSize { controller.sizeThatFits(in: size) }

        func update(_ content: AnyView) {
            controller.rootView = AnyView(content.fixedSize(horizontal: true, vertical: true))
            controller.view.invalidateIntrinsicContentSize()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }

        override func willMove(toSuperview newSuperview: UIView?) {
            // Remove the old controller's root before UIKit validates the new
            // subtree. Reattach only after the real toolbar parent is available.
            if superview !== newSuperview { detachController() }
            super.willMove(toSuperview: newSuperview)
        }
        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            attachControllerIfReady()
        }
        override func willMove(toWindow newWindow: UIWindow?) {
            // Full screen can move an ancestor without changing this superview.
            if window !== newWindow { detachController() }
            super.willMove(toWindow: newWindow)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detachController() }
            else { attachControllerIfReady() }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            attachControllerIfReady()
            controller.view.frame = bounds
        }

        func tearDown() {
            isActive = false
            detachController()
        }

        private func attachControllerIfReady() {
            guard isActive, window != nil else { return }
            // The wrapper itself can be the native container's root view; its
            // next responder then identifies the owner before its superview does.
            var responder = next
            while let value = responder, !(value is UIViewController) { responder = value.next }
            guard let parent = responder as? UIViewController,
                  controller.parent !== parent else { return }
            detachController()
            parent.addChild(controller)
            controller.view.frame = bounds
            addSubview(controller.view)
            controller.didMove(toParent: parent)
        }

        private func detachController() {
            if controller.parent != nil { controller.willMove(toParent: nil) }
            controller.view.removeFromSuperview()
            if controller.parent != nil { controller.removeFromParent() }
        }
    }
}

struct CatalystFullScreenToolbar: View {
    let leading: AnyView
    let center: AnyView
    let trailing: AnyView
    let height: CGFloat

    @State private var visible = false

    var body: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, CGFloat(TopBarLeadingInset.value(isFullScreen: true)))
        .overlay { center }
        .frame(height: height)
        .opacity(visible ? 1 : 0)
        .weiBeiFadeWhenReducingMotion(visible)
        .accessibilityHidden(!visible)
        .modifier(ToolbarHoverRegion(identifier: "fullscreen-toolbar-hover", fullScreenEdgeInset: 4,
                                     controlsInteractive: visible, visible: $visible))
    }
}

private extension UIView {
    func ancestor<T: UIView>(of type: T.Type) -> T? {
        var ancestor = superview
        while let view = ancestor {
            if let match = view as? T { return match }
            ancestor = view.superview
        }
        return nil
    }

    func workspaceToolbarOverlap(fullScreenHeight: CGFloat) -> CGFloat {
        guard let window, let scene = window.windowScene, scene.titlebar?.toolbar != nil else { return 0 }
        let nativeInset = window.safeAreaInsets.top
        let bottom = scene.isFullScreen ? max(nativeInset, fullScreenHeight) : nativeInset
        return max(0, bottom - convert(bounds, to: window).minY)
    }
}

struct CatalystReaderToolbarPlacement: ViewModifier {
    static let minimumGap: CGFloat = 12
    @State private var overlap: CGFloat = 0

    func body(content: Content) -> some View {
        Surface(controls: content)
            .padding(.top, overlap + Self.minimumGap)
            .background { Anchor(overlap: $overlap).allowsHitTesting(false) }
    }

    /// Keep the actual buttons in their own native view above PDFKit and WebKit.
    /// SwiftUI still lays out the papers and runs their hover animation.
    private struct Surface<Controls: View>: UIViewControllerRepresentable {
        let controls: Controls
        @EnvironmentObject private var store: WorkspaceStore

        private func root(_ context: Context) -> AnyView {
            AnyView(controls.environmentObject(store)
                .environment(\.weiBeiTextScale, context.environment.weiBeiTextScale)
                .environment(\.weibeiReduceMotion, context.environment.weibeiReduceMotion)
                .foregroundStyle(WeiBeiTheme.ink))
        }

        func makeUIViewController(context: Context) -> ReaderToolbarController {
            ReaderToolbarController(root(context))
        }
        func updateUIViewController(_ controller: ReaderToolbarController, context: Context) {
            controller.host.rootView = root(context)
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: ReaderToolbarController, context: Context) -> CGSize? {
            uiViewController.host.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: UIView.layoutFittingExpandedSize))
        }
    }

    private struct Anchor: UIViewRepresentable {
        @Binding var overlap: CGFloat

        func makeUIView(context: Context) -> ReaderToolbarAnchorView {
            let view = ReaderToolbarAnchorView()
            view.isUserInteractionEnabled = false
            return view
        }
        func updateUIView(_ view: ReaderToolbarAnchorView, context: Context) {
            view.measured = { if overlap != $0 { overlap = $0 } }
            view.setNeedsLayout()
        }
    }
}

final class ReaderToolbarAnchorView: UIView {
    var measured: ((CGFloat) -> Void)?
    override func didMoveToWindow() { super.didMoveToWindow(); setNeedsLayout() }
    override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); setNeedsLayout() }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let pane = ancestor(of: PersistentPaneHost.Container.self) else { return }
        pane.readerToolbarAnchor = self
        measure(in: pane)
    }
    func measure(in pane: PersistentPaneHost.Container) {
        DispatchQueue.main.async { [weak self, weak pane] in
            guard let self, let pane, window != nil, isDescendant(of: pane) else { return }
            measured?(workspaceToolbarOverlap(fullScreenHeight: pane.fullScreenToolbarHeight))
        }
    }
}

/// Keeps each original SwiftUI pane and its editor/controller alive when moving between layouts.
final class CatalystHostingView: UIView {
    let controller: UIHostingController<AnyView>
#if WEIBEI_ACCEPTANCE_CHECKS
    /// Acceptance harness only: main-thread time of each layout pass of this host.
    var layoutTiming: ((TimeInterval) -> Void)?
#endif
    init<Content: View>(_ root: Content) {
        controller = UIHostingController(rootView: AnyView(root))
        super.init(frame: .zero)
        controller.view.backgroundColor = .clear
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(controller.view)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layoutSubviews() {
#if WEIBEI_ACCEPTANCE_CHECKS
        let started = layoutTiming == nil ? 0 : CACurrentMediaTime()
        super.layoutSubviews()
        controller.view.frame = bounds
        if let layoutTiming {
            controller.view.layoutIfNeeded()
            layoutTiming(CACurrentMediaTime() - started)
        }
#else
        super.layoutSubviews()
        controller.view.frame = bounds
#endif
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        var responder = next
        while let value = responder, !(value is UIViewController) { responder = value.next }
        let parent = window == nil ? nil : responder as? UIViewController
        guard controller.parent !== parent else { return }
        controller.willMove(toParent: nil)
        controller.removeFromParent()
        if let parent {
            parent.addChild(controller)
            controller.didMove(toParent: parent)
        }
    }
}

private final class ReaderToolbarController: UIViewController {
    let host: UIHostingController<AnyView>

    init(_ controls: AnyView) {
        host = UIHostingController(rootView: controls)
        super.init(nibName: nil, bundle: nil)
        host.safeAreaRegions = []
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func loadView() {
        view = ReaderToolbarSurfaceView()
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private final class ReaderToolbarSurfaceView: UIView {
    weak var region: HoverPassThroughRegion.Probe?
    let buttons = NSHashTable<UIButton>.weakObjects()

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let region, region.toolbarVisible == true else { return false }
        return region.bounds.contains(region.convert(point, from: self))
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        for button in buttons.allObjects where button.window === window && !button.isHidden {
            let local = button.convert(point, from: self)
            if let control = button.hitTest(local, with: event) { return control }
        }
        return hit
    }
}

/// Use the shared icon appearance with a native target for mouse, keyboard and accessibility.
struct CatalystReaderIconButton: View {
    let symbol: String
    let title: String
    let identifier: String
    var active = false
    let size: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var pressed = false

    var body: some View {
        WeiBeiIconButtonBody(label: Image(systemName: symbol).accessibilityHidden(true), isPressed: pressed,
            isEnabled: enabled, active: active, size: size, prominence: .neutral, cornerRadius: 6) {
            Target(title: title, identifier: identifier, enabled: enabled, pressed: $pressed, action: action)
        }
        .help(title)
    }

    private struct Target: UIViewRepresentable {
        let title: String
        let identifier: String
        let enabled: Bool
        @Binding var pressed: Bool
        let action: () -> Void

        func makeUIView(context: Context) -> Control {
            let button = Control(type: .custom)
            button.backgroundColor = UIColor(white: 0, alpha: 1.0 / 255)
            button.addTarget(button, action: #selector(Control.performAction), for: .primaryActionTriggered)
            return button
        }
        func updateUIView(_ button: Control, context: Context) {
            button.accessibilityIdentifier = identifier
            button.accessibilityLabel = title
            button.isEnabled = enabled
            button.action = action
            button.highlightChanged = { if pressed != $0 { pressed = $0 } }
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: Control, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions()
        }
        final class Control: UIButton {
            var action: (() -> Void)?
            var highlightChanged: ((Bool) -> Void)?
            private weak var surface: ReaderToolbarSurfaceView?
            override var isHighlighted: Bool {
                didSet { if oldValue != isHighlighted { highlightChanged?(isHighlighted) } }
            }
            override func didMoveToWindow() {
                super.didMoveToWindow()
                surface?.buttons.remove(self)
                surface = window == nil ? nil : ancestor(of: ReaderToolbarSurfaceView.self)
                surface?.buttons.add(self)
            }
            @objc func performAction() { action?() }
        }
    }
}

final class PersistentPaneHostRegistry: ObservableObject {
    private var hosts: [WorkspacePaneRole: CatalystHostingView] = [:]
    private var owners: [WorkspacePaneRole: OwnerToken] = [:]
    private var sequence = 0
    @MainActor func attach(_ role: WorkspacePaneRole, to container: UIView, store: WorkspaceStore) -> OwnerToken {
        sequence += 1
        let owner = OwnerToken(role: role, generation: sequence)
        owners[role] = owner
        let host: CatalystHostingView
        if let resident = hosts[role] { host = resident }
        else {
            host = CatalystHostingView(PersistentPaneRoot(role: role)
                .environmentObject(store).environmentObject(store.paneState)
                .environmentObject(store.interaction).environmentObject(store.threePaneReorder)
                .environmentObject(store.libraryDrawer))
            host.accessibilityIdentifier = "persistent-pane-\(role.rawValue)"
            hosts[role] = host
        }
        if host.superview !== container {
            host.removeFromSuperview()
            host.frame = container.bounds
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(host)
        }
        return owner
    }
    func detach(_ owner: OwnerToken, from container: UIView) {
        guard owners[owner.role] == owner, let host = hosts[owner.role], host.superview === container else { return }
        host.removeFromSuperview()
        owners[owner.role] = nil
    }
}

struct PersistentPaneHost: UIViewRepresentable {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let role: WorkspacePaneRole
    let registry: PersistentPaneHostRegistry
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Container {
        let view = Container()
        view.onAttachment = { [weak view, weak coordinator = context.coordinator] in
            guard let view, let coordinator else { return }
            if view.window != nil { coordinator.attach(role, registry: registry, store: store, view: view) }
            else { coordinator.detach(view) }
        }
        return view
    }
    func updateUIView(_ view: Container, context: Context) {
        view.isHidden = store.courseWorkspacePresented
        view.fullScreenToolbarHeight = WeiBeiMetric.topBarHeight * textScale
        if view.window != nil { context.coordinator.attach(role, registry: registry, store: store, view: view) }
    }
    static func dismantleUIView(_ view: Container, coordinator: Coordinator) {
        view.onAttachment = nil
        coordinator.detach(view)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Container, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.bounds.width, height: proposal.height ?? uiView.bounds.height)
    }
    final class Container: UIView {
        var onAttachment: (() -> Void)?
        weak var readerToolbarAnchor: ReaderToolbarAnchorView?
        fileprivate weak var readerToolbarSurface: ReaderToolbarSurfaceView?
        var fullScreenToolbarHeight: CGFloat = 0 {
            didSet { if fullScreenToolbarHeight != oldValue { setNeedsLayout() } }
        }
        private let toolbarFade = CAGradientLayer()
        override func didMoveToWindow() { super.didMoveToWindow(); onAttachment?() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); setNeedsLayout() }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let hit = super.hitTest(point, with: event) else { return nil }
            guard let surface = readerToolbarSurface, !hit.isDescendant(of: surface) else { return hit }
            return surface.hitTest(surface.convert(point, from: self), with: event) ?? hit
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            // Changing Spaces can move the whole pane without resizing its header.
            // Measure at the header's own origin so an existing inset is counted once.
            readerToolbarAnchor?.measure(in: self)
            guard let window, window.windowScene?.titlebar?.toolbar != nil, bounds.height > 0 else {
                layer.mask = nil
                return
            }
            // Preserve the reading surface's gradient independently of toolbar
            // control visibility. Neither hover state changes content geometry.
            let top = workspaceToolbarOverlap(fullScreenHeight: fullScreenToolbarHeight)
            guard top > 0 else { layer.mask = nil; return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            toolbarFade.frame = bounds
            toolbarFade.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
            toolbarFade.locations = [0, NSNumber(value: Double(top * 0.25 / bounds.height)),
                                    NSNumber(value: Double(min(top / bounds.height, 1))), 1]
            layer.mask = toolbarFade
            CATransaction.commit()
        }
    }
    final class Coordinator {
        var owner: OwnerToken?
        var registry: PersistentPaneHostRegistry?
        @MainActor func attach(_ role: WorkspacePaneRole, registry: PersistentPaneHostRegistry, store: WorkspaceStore, view: UIView) {
            guard owner?.role != role || self.registry !== registry else { return }
            detach(view)
            self.registry = registry
            owner = registry.attach(role, to: view, store: store)
        }
        func detach(_ view: UIView) {
            if let owner { registry?.detach(owner, from: view) }
            owner = nil
        }
    }
}

struct StableDocumentWorkspace: UIViewRepresentable {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Binding var firstSplit: CGFloat
    @Binding var secondSplit: CGFloat
    @Binding var halfSplit: CGFloat
    let registry: PersistentPaneHostRegistry
    let normalizedOrder: [WorkspacePaneRole]
    let visibleOrder: [WorkspacePaneRole]
    let draggedRole: WorkspacePaneRole?
    let reorderReleaseVelocity: CGFloat?
    let expansionRequest: PaneExpansionRequest?
    let appearanceMode: WeiBeiAppearanceMode
    let onFramesChange: ([WorkspacePaneRole], [CGRect]) -> Void
    let onExpansionRequestHandled: (UUID) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent
    func makeCoordinator() -> StableDocumentSplitCoordinator {
        StableDocumentSplitCoordinator(firstSplit: $firstSplit, secondSplit: $secondSplit, halfSplit: $halfSplit)
    }
    func makeUIView(context: Context) -> StableDocumentSplitView {
        let view = StableDocumentSplitView()
        view.onContentClick = { [weak store] role in
            guard role == .reader || role == .notes else { return }
            store?.focusedPane = role.focus
        }
        for role in WorkspacePaneRole.allCases {
            let host = CatalystHostingView(PersistentPaneHost(role: role, registry: registry)
                .ignoresSafeArea(.container, edges: .top)
                .environmentObject(store).environmentObject(store.paneState)
                .environmentObject(store.interaction).environmentObject(store.threePaneReorder)
                .environmentObject(store.libraryDrawer).weiBeiMotionScoped())
            view.observeClicks(in: host)
            host.isHidden = true
            view.roleHosts[role] = host
            view.addSubview(host)
        }
        let empty = CatalystHostingView(EmptyWorkspaceLauncherView()
            .environmentObject(store).environmentObject(store.paneState)
            .environmentObject(store.interaction).environmentObject(store.libraryDrawer).weiBeiMotionScoped())
        view.emptyHost = empty
        view.insertSubview(empty, at: 0)
        view.dividerViews.forEach(view.addSubview)
        context.coordinator.install(in: view)
        updateUIView(view, context: context)
        return view
    }
    func updateUIView(_ view: StableDocumentSplitView, context: Context) {
        view.backgroundColor = WeiBeiNativePalette.paper(for: appearanceMode)
        let coordinator = context.coordinator
        coordinator.firstSplit = $firstSplit; coordinator.secondSplit = $secondSplit; coordinator.halfSplit = $halfSplit
        coordinator.onFramesChange = onFramesChange
        coordinator.onExpansionRequestHandled = onExpansionRequestHandled
        coordinator.reduceMotion = reduceMotion
        for divider in view.dividerViews {
            divider.appearanceMode = appearanceMode
            divider.setAccentColor(customAccent?.platformColor ?? WeiBeiNativePalette.defaultAccent(for: appearanceMode))
            divider.interfaceLanguage = store.interfaceLanguage
        }
        coordinator.update(state: StableDocumentLayoutState(normalizedOrder: WorkspacePaneRole.normalized(normalizedOrder),
            visibleOrder: visibleOrder, firstSplit: firstSplit, secondSplit: secondSplit, halfSplit: halfSplit),
            draggedRole: draggedRole, reorderReleaseVelocity: reorderReleaseVelocity,
            expansionRequest: expansionRequest, in: view)
    }
    static func dismantleUIView(_ view: StableDocumentSplitView, coordinator: StableDocumentSplitCoordinator) { coordinator.stop(in: view) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StableDocumentSplitView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.bounds.width, height: proposal.height ?? uiView.bounds.height)
    }
}

final class StableDocumentSplitView: UIView, UIGestureRecognizerDelegate {
    var roleHosts: [WorkspacePaneRole: CatalystHostingView] = [:]
    var emptyHost: CatalystHostingView?
    let dividerViews = [CatalystDividerView(), CatalystDividerView()]
    weak var coordinator: StableDocumentSplitCoordinator?
    var onContentClick: ((WorkspacePaneRole) -> Void)?

    func observeClicks(in host: UIView) {
        let tap = UITapGestureRecognizer(target: self, action: #selector(contentClicked(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        host.addGestureRecognizer(tap)
    }

    @objc private func contentClicked(_ tap: UITapGestureRecognizer) {
        if let role = roleHosts.first(where: { $0.value === tap.view })?.key {
            onContentClick?(role)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    override func layoutSubviews() { super.layoutSubviews(); coordinator?.containerDidLayout(self) }
    func assertStableOwnership() {
        assert(emptyHost?.superview === self)
        assert(roleHosts.values.allSatisfy { $0.superview === self })
        assert(dividerViews.allSatisfy { $0.superview === self })
    }
}

final class CatalystDividerView: UIView {
    var onDragStart: (() -> Void)?
    var onDragChange: ((CGFloat) -> Void)?
    var onDragEnd: ((CGFloat) -> Void)?
    var onEqualize: (() -> Void)?
    var skipSnap = false
    var appearanceMode: WeiBeiAppearanceMode = .paper { didSet { setNeedsDisplay() } }
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese {
        didSet {
            guard interfaceLanguage != oldValue else { return }
            refreshCopy()
        }
    }
    private var hovering = false
    private var pressed = false
    private let accent = CALayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        refreshCopy()
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(equalize))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        accent.opacity = 0; layer.addSublayer(accent)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    private func refreshCopy() {
        accessibilityLabel = interfaceLanguage.text("调整分栏宽度", "Resize panes")
        accessibilityHint = interfaceLanguage.text("双击均分相邻两栏；按住 Option 松手可跳过吸附。", "Double-click to split the adjacent panes evenly. Hold Option while releasing to skip snapping.")
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: interfaceLanguage.text("均分相邻两栏", "Split adjacent panes evenly"), target: self, selector: #selector(equalize))]
    }
    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        skipSnap = gesture.modifierFlags.contains(.alternate) || gesture.state == .cancelled
        switch gesture.state {
        case .began: pressed = true; updateAccent(); onDragStart?()
        case .changed: onDragChange?(gesture.translation(in: superview).x)
        case .ended, .cancelled:
            if gesture.state == .ended { onDragChange?(gesture.translation(in: superview).x) }
            pressed = false; updateAccent()
            onDragEnd?(gesture.state == .ended ? gesture.velocity(in: superview).x : 0)
            skipSnap = false
        default: break
        }
    }
    @objc private func equalize() -> Bool { onEqualize?(); return true }
    override func accessibilityIncrement() { onDragStart?(); onDragChange?(40); onDragEnd?(0) }
    override func accessibilityDecrement() { onDragStart?(); onDragChange?(-40); onDragEnd?(0) }
    override func draw(_ rect: CGRect) {
        WeiBeiNativePalette.dividerFill(for: appearanceMode).setFill()
        UIRectFill(bounds)
        WeiBeiNativePalette.dividerLine(for: appearanceMode).setFill()
        UIRectFill(CGRect(x: bounds.midX - 0.5, y: 14, width: 1, height: max(0, bounds.height - 28)))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        refreshCopy()
        accent.frame = CGRect(x: bounds.midX - 0.5, y: 14, width: 1, height: max(0, bounds.height - 28))
    }
    func setAccentColor(_ color: UIColor) { accent.backgroundColor = color.cgColor }
    @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        let inside = recognizer.state == .began || recognizer.state == .changed
        if inside != hovering {
            if inside { CatalystDesktopWindow.shared.pushCursor("resizeLeftRight") }
            else { CatalystDesktopWindow.shared.popCursor() }
        }
        hovering = inside
        updateAccent()
    }
    private func updateAccent() {
        let opacity: Float = pressed ? 1 : (hovering ? 0.55 : 0)
        guard opacity != accent.opacity else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = accent.presentation()?.opacity ?? accent.opacity
        animation.toValue = opacity
        animation.duration = WeiBeiMotionTokens.durationControl
        animation.timingFunction = WeiBeiMotionTokens.easeOut.mediaTiming
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        accent.opacity = opacity
        CATransaction.commit()
        accent.add(animation, forKey: "weiBeiAccentOpacity")
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, hovering { CatalystDesktopWindow.shared.popCursor(); hovering = false }
    }
}

struct WindowFullScreenReader: UIViewRepresentable {
    @Binding var isFullScreen: Bool
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {
        view.changed = { value in if isFullScreen != value { isFullScreen = value } }
    }
    final class Probe: UIView {
        var changed: ((Bool) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let scene = window?.windowScene else { return }
            let value = scene.isFullScreen
            DispatchQueue.main.async { [weak self] in self?.changed?(value) }
        }
    }
}


struct CourseDrawerHost: UIViewRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @ObservedObject var drawer: LibraryDrawerState
    let store: WorkspaceStore
    var onDismiss: () -> Void
    func makeUIView(context: Context) -> Drawer { Drawer() }
    func updateUIView(_ view: Drawer, context: Context) {
        view.apply(open: drawer.isOpen, store: store, reduceMotion: reduceMotion, dismiss: onDismiss)
    }
    final class Drawer: UIView {
        private let scrim = UIView()
        private let panel = UIView()
        private let material = UIVisualEffectView()
        var host: CatalystHostingView?
        var model: CourseSidebarModel?
        var open = false
        private var transitionGeneration = 0
        var onDismiss: (() -> Void)?
        private let panelWidth = WeiBeiMetric.courseDrawerWidth
        override init(frame: CGRect) {
            super.init(frame: frame)
            panel.transform = CGAffineTransform(translationX: -panelWidth, y: 0)
            scrim.alpha = 0
            scrim.isUserInteractionEnabled = true
            scrim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeFromScrim)))
            material.isUserInteractionEnabled = false
            addSubview(scrim); addSubview(panel); panel.addSubview(material)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { open && bounds.contains(point) }
        @objc private func closeFromScrim() { onDismiss?() }
        override func layoutSubviews() {
            super.layoutSubviews()
            scrim.frame = bounds
            panel.bounds = CGRect(x: 0, y: 0, width: panelWidth, height: bounds.height)
            panel.center = CGPoint(x: panelWidth / 2, y: bounds.midY)
            material.frame = panel.bounds; host?.frame = panel.bounds
        }
        func apply(open: Bool, store: WorkspaceStore, reduceMotion: Bool, dismiss: @escaping () -> Void) {
            onDismiss = dismiss
            if open, host == nil {
                let model = CourseSidebarModel(store: store)
                self.model = model
                let host = CatalystHostingView(CourseImmersiveDrawerView(store: store, model: model, dismiss: dismiss)
                    .weiBeiMotionScoped(preference: store.motionPreference))
                host.backgroundColor = WeiBeiNativePalette.drawerSurface(for: store.appearanceMode)
                host.frame = panel.bounds
                self.host = host
                panel.addSubview(host)
            }
            let mode = store.appearanceMode
            panel.backgroundColor = WeiBeiNativePalette.drawerSurface(for: mode)
            host?.backgroundColor = .clear
            material.effect = mode.isGlass ? UIBlurEffect(style: mode.isDark ? .systemMaterialDark : .systemMaterialLight) : nil
            material.alpha = 0.55
            switch mode {
            case .paper, .xuan: scrim.backgroundColor = WeiBeiNativePalette.ink(for: mode).withAlphaComponent(mode == .xuan ? 0.030 : 0.035)
            case .glassLight, .glassMist: scrim.backgroundColor = UIColor.black.withAlphaComponent(0.10)
            case .stele: scrim.backgroundColor = UIColor.black.withAlphaComponent(0.22)
            default: scrim.backgroundColor = UIColor.black.withAlphaComponent(0.18)
            }
            guard self.open != open else { return }
            self.open = open
            transitionGeneration &+= 1
            let generation = transitionGeneration
            let target = CGAffineTransform(translationX: open ? 0 : -panelWidth, y: 0)
            if reduceMotion {
                panel.layer.removeAnimation(forKey: "transform")
                panel.transform = target
            }
            let duration = reduceMotion ? WeiBeiMotionTokens.durationSmExit : WeiBeiMotion.visibilityDuration(open, size: .medium)
            let curve: UIView.AnimationOptions = open || reduceMotion ? .curveEaseOut : .curveEaseIn
            UIView.animate(withDuration: duration, delay: 0, options: [curve, .beginFromCurrentState, .allowUserInteraction]) {
                if !reduceMotion { self.panel.transform = target }
                self.scrim.alpha = open ? 1 : 0
            } completion: { [weak self] _ in
                guard let self, self.transitionGeneration == generation, !self.open else { return }
                self.model?.stop(); self.model = nil
                self.host?.removeFromSuperview(); self.host = nil
            }
        }
    }
}

struct HoverPassThroughRegion: UIViewRepresentable {
    var fullScreenEdgeInset: CGFloat? = nil
    var identifier: String? = nil
    var toolbarVisible: Bool? = nil
    var onHoverChange: (Bool) -> Void
    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.fullScreenEdgeInset = fullScreenEdgeInset
        probe.toolbarVisible = toolbarVisible
        return probe
    }
    func updateUIView(_ view: Probe, context: Context) {
        view.fullScreenEdgeInset = fullScreenEdgeInset
        view.toolbarVisible = toolbarVisible
        view.accessibilityIdentifier = identifier
        view.changed = onHoverChange
        if toolbarVisible != nil { view.setNeedsLayout() }
    }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }
    final class Probe: UIView, UIGestureRecognizerDelegate {
        var changed: ((Bool) -> Void)?
        private weak var observedView: UIView?
        var fullScreenEdgeInset: CGFloat?
        private var windowObserver: NSObject?
        private weak var observedToolbar: NSToolbar?
        private weak var readerSurface: ReaderToolbarSurfaceView?
        var toolbarVisible: Bool?
        private(set) var inside = false
        private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(moved(_:)))
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            if toolbarVisible != nil {
                attachReaderSurface()
                setNeedsLayout()
                return
            }
            var responder = next
            while let value = responder, !(value is UIViewController) { responder = value.next }
            observedView = (responder as? UIViewController)?.view
            hover.cancelsTouchesInView = false
            hover.delegate = self
            observedView?.addGestureRecognizer(hover)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            if toolbarVisible != nil, fullScreenEdgeInset == nil, readerSurface == nil {
                attachReaderSurface()
            }
            guard toolbarVisible != nil, let window,
                  let toolbar = window.windowScene?.titlebar?.toolbar, !bounds.isEmpty else { return }
            guard windowObserver == nil || observedToolbar !== toolbar else { return }
            if let windowObserver { CatalystDesktopWindow.shared.removeToolbarPointerObserver(windowObserver) }
            observedToolbar = toolbar
            windowObserver = CatalystDesktopWindow.shared.observeToolbarPointer(toolbar: toolbar) { [weak self] point, active in
                guard let self, let window = self.window else { return }
                let trigger = bounds.inset(by: UIEdgeInsets(top: fullScreenEdgeInset ?? 0, left: 0, bottom: 0, right: 0))
                setInside(active && trigger.contains(convert(point, from: window)))
            }
        }
        private func attachReaderSurface() {
            guard let surface = ancestor(of: ReaderToolbarSurfaceView.self),
                  let pane = surface.ancestor(of: PersistentPaneHost.Container.self) else { return }
            readerSurface = surface
            surface.region = self
            pane.readerToolbarSurface = surface
        }
        func detach() {
            if readerSurface?.region === self { readerSurface?.region = nil }
            readerSurface = nil
            if let windowObserver { CatalystDesktopWindow.shared.removeToolbarPointerObserver(windowObserver) }
            windowObserver = nil
            observedToolbar = nil
            observedView?.removeGestureRecognizer(hover); observedView = nil
            setInside(false)
        }
        @objc private func moved(_ recognizer: UIHoverGestureRecognizer) {
            setInside(recognizer.state != .ended && recognizer.state != .cancelled
                && window != nil && bounds.contains(recognizer.location(in: self)))
        }
        private func setInside(_ next: Bool) {
            guard next != inside else { return }
            inside = next; changed?(next)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}

struct CatalystWindowChrome: UIViewRepresentable {
    let appearanceMode: WeiBeiAppearanceMode
    var initialSize = CGSize(width: 1240, height: 792)
    var minimumSize = CGSize(width: WeiBeiMetric.minimumWorkspaceWidth, height: 560)
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.initialSize = initialSize
        view.minimumSize = minimumSize
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Probe, context: Context) {
        view.mode = appearanceMode
        view.minimumSize = minimumSize
        view.configure()
    }
    final class Probe: UIView {
        var mode: WeiBeiAppearanceMode = .paper
        var initialSize = CGSize.zero
        var minimumSize = CGSize(width: WeiBeiMetric.minimumWorkspaceWidth, height: 560)
        override func didMoveToWindow() { super.didMoveToWindow(); configure() }
        func configure() {
            CatalystDesktopWindow.configure(mode: mode)
            guard let window, let scene = window.windowScene else { return }
            scene.titlebar?.titleVisibility = .hidden
            scene.titlebar?.separatorStyle = .none
            scene.sizeRestrictions?.minimumSize = minimumSize
            scene.sizeRestrictions?.allowsFullScreen = true
            let initialSizeKey = "weibeiInitialWindowSizeApplied"
            if scene.session.userInfo?[initialSizeKey] as? Bool != true {
                var info = scene.session.userInfo ?? [:]
                info[initialSizeKey] = true
                scene.session.userInfo = info
                var frame = scene.effectiveGeometry.systemFrame
                if frame.isNull || frame.isEmpty { frame = scene.screen.bounds }
                let size = CGSize(width: min(initialSize.width, scene.screen.bounds.width),
                                  height: min(initialSize.height, scene.screen.bounds.height))
                frame = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                               width: size.width, height: size.height)
                // A geometry request sets the opening frame, not permanent min/max constraints.
                scene.requestGeometryUpdate(.Mac(systemFrame: frame)) { error in
                    WeiBeiLog.workspace.error("Initial window geometry request failed: \(WeiBeiLog.code(error), privacy: .public)")
                }
            }
            window.isOpaque = !mode.isGlass
            window.backgroundColor = WeiBeiNativePalette.paper(for: mode)
            // A nonzero root surface keeps Catalyst pointer events in transparent gaps.
            window.rootViewController?.view.backgroundColor = UIColor(white: 0, alpha: 1.0 / 255)
            window.overrideUserInterfaceStyle = mode.isDark ? .dark : .light
        }
    }
}

// SwiftUI's Mac Catalyst sheet is hosted in a separate UIKit window.
struct CatalystIndependentSheetFitting: ViewModifier {
    let color: UIColor
    @State private var contentSize = CGSize.zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                contentSize = size
            }
            .background(CatalystIndependentSheetSizingProbe(
                color: color,
                contentSize: contentSize
            ))
    }
}

struct CatalystIndependentSheetSizingProbe: UIViewRepresentable {
    let color: UIColor
    var contentSize: CGSize?

    init(color: UIColor, contentSize: CGSize? = nil) {
        self.color = color
        self.contentSize = contentSize
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
#if WEIBEI_ACCEPTANCE_CHECKS
        Probe.checkInstances.add(view)
#endif
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.color = color
        view.contentSize = contentSize
        view.configure()
    }

    final class Probe: UIView {
#if WEIBEI_ACCEPTANCE_CHECKS
        @MainActor static let checkInstances = NSHashTable<Probe>.weakObjects()
        var checkGeometryError: String?
        var checkGeometryRequest: String? { lastGeometryRequestSignature }
#endif
        var color = UIColor.clear
        var contentSize: CGSize?
        private var lastGeometryRequestSignature: String?

        override func didMoveToWindow() { super.didMoveToWindow(); configure() }
        override func layoutSubviews() { super.layoutSubviews(); configure() }

        func configure() {
            guard let window else { return }
            window.backgroundColor = color
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController {
                    controller.view.backgroundColor = color
                }
                responder = current.next
            }
            guard let contentSize else { return }
            resizeSheetIfNeeded(window: window, targetSize: contentSize)
        }

        private func resizeSheetIfNeeded(window: UIWindow, targetSize: CGSize) {
            guard targetSize.width.isFinite, targetSize.height.isFinite,
                  targetSize.width > 0, targetSize.height > 0,
                  let scene = window.windowScene else { return }
            let sourceFrame = scene.effectiveGeometry.systemFrame
            if Self.sameSize(window.bounds.size, targetSize),
               Self.sameSize(sourceFrame.size, targetSize) {
                lastGeometryRequestSignature = nil
                return
            }
            let targetFrame = Self.centeredFrame(size: targetSize, in: sourceFrame)
            let signature = "\(sourceFrame)|\(targetFrame)"
            guard signature != lastGeometryRequestSignature else { return }
            lastGeometryRequestSignature = signature
            DispatchQueue.main.async { [weak self, weak window, weak scene] in
                guard let self else { return }
                guard let window, let scene, window.windowScene === scene else {
                    self.clearGeometryRequest(signature)
                    return
                }
                self.requestGeometryUpdate(
                    window: window,
                    scene: scene,
                    targetSize: targetSize,
                    signature: signature
                )
            }
        }

        private func requestGeometryUpdate(
            window: UIWindow,
            scene: UIWindowScene,
            targetSize: CGSize,
            signature: String
        ) {
            guard self.window === window,
                  let contentSize,
                  Self.sameSize(contentSize, targetSize) else {
                clearGeometryRequest(signature)
                return
            }
            // Publish the new content size before asking the host to resize.
            // Otherwise its preparing-stage size can constrain the review sheet.
            guard updatePresentationContentSize(window: window, scene: scene, targetSize: targetSize) else {
                clearGeometryRequest(signature)
                return
            }
            let sourceFrame = scene.effectiveGeometry.systemFrame
            guard !Self.sameSize(window.bounds.size, targetSize)
                    || !Self.sameSize(sourceFrame.size, targetSize) else {
                clearGeometryRequest(signature)
                return
            }
            let targetFrame = Self.centeredFrame(size: targetSize, in: sourceFrame)
#if WEIBEI_ACCEPTANCE_CHECKS
            checkGeometryError = nil
#endif
            scene.requestGeometryUpdate(.Mac(systemFrame: targetFrame)) { [weak self] error in
#if WEIBEI_ACCEPTANCE_CHECKS
                self?.checkGeometryError = error.localizedDescription
#endif
                self?.clearGeometryRequest(signature)
            }
            DispatchQueue.main.async { [weak self, weak window, weak scene] in
                guard let self, let window, let scene else { return }
                _ = self.updatePresentationContentSize(
                    window: window,
                    scene: scene,
                    targetSize: targetSize
                )
            }
        }

        private func updatePresentationContentSize(
            window: UIWindow,
            scene: UIWindowScene,
            targetSize: CGSize
        ) -> Bool {
            // Catalyst keeps retired sheet windows in the scene. Validate the
            // actual presentation owning this probe instead of counting them.
            guard self.window === window,
                  window.windowScene === scene,
                  let contentSize, Self.sameSize(contentSize, targetSize),
                  let rootViewController = window.rootViewController,
                  let rootView = rootViewController.viewIfLoaded,
                  rootView.window === window, isDescendant(of: rootView),
                  rootViewController.presentedViewController == nil,
                  let presentationController = rootViewController.presentationController,
                  presentationController.presentedViewController === rootViewController,
                  let containerView = presentationController.containerView else { return false }
            rootViewController.preferredContentSize = targetSize
            presentationController.preferredContentSizeDidChange(
                forChildContentContainer: rootViewController
            )
            containerView.setNeedsLayout()
            containerView.layoutIfNeeded()
            DispatchQueue.main.async { [weak self, weak window, weak scene] in
                guard let self, let window, let scene,
                      self.window === window,
                      window.windowScene === scene else { return }
                guard let contentSize = self.contentSize,
                      !Self.sameSize(contentSize, targetSize) else { return }
                self.configure()
            }
            return true
        }

        private func clearGeometryRequest(_ signature: String) {
            if lastGeometryRequestSignature == signature {
                lastGeometryRequestSignature = nil
            }
        }

        private static func sameSize(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
            abs(lhs.width - rhs.width) < 1 && abs(lhs.height - rhs.height) < 1
        }

        private static func centeredFrame(size: CGSize, in frame: CGRect) -> CGRect {
            CGRect(
                x: frame.midX - size.width / 2,
                y: frame.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }

    }
}
