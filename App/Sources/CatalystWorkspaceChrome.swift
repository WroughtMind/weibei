import UIKit
import SwiftUI
import WeiBeiCore

private extension UIView {
    var nearestViewController: UIViewController? { sequence(first: self as UIResponder, next: { $0.next }).dropFirst().compactMap { $0 as? UIViewController }.first }
    func ancestor<T: UIView>(of type: T.Type) -> T? { superview.flatMap { sequence(first: $0, next: \.superview).compactMap { $0 as? T }.first } }
    func workspaceToolbarOverlap(fullScreenHeight: CGFloat) -> CGFloat {
        guard let window, let scene = window.windowScene, scene.titlebar?.toolbar != nil else { return 0 }
        let bottom = scene.isFullScreen ? max(window.safeAreaInsets.top, fullScreenHeight) : window.safeAreaInsets.top
        return max(0, bottom - convert(bounds, to: window).minY)
    }
    func attachChild(_ controller: UIViewController, to parent: UIViewController?, addSubview: Bool = false) {
        guard controller.parent !== parent || (addSubview && parent != nil && controller.view.superview !== self) else { return }
        if controller.parent != nil { controller.willMove(toParent: nil) }
        if addSubview { controller.view.removeFromSuperview() }
        controller.removeFromParent()
        guard let parent else { return }
        parent.addChild(controller)
        if addSubview {
            controller.view.frame = bounds
            self.addSubview(controller.view)
        }
        controller.didMove(toParent: parent)
    }
}

extension UIView {
    var enclosingToolbarItem: NSUIViewToolbarItem? { ancestor(of: CatalystTopBar.HostingView.self)?.toolbarItem }
}

extension View {
    func workspaceEnvironment(_ store: WorkspaceStore, includeReorder: Bool = true) -> some View {
        let base = environmentObject(store).environmentObject(store.paneState).environmentObject(store.interaction).environmentObject(store.libraryDrawer)
        return Group { if includeReorder { base.environmentObject(store.threePaneReorder) } else { base } }
    }
}

@MainActor func withoutLayerActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

private final class CallbackView: UIView {
    var onWindow: (() -> Void)?, onLayout: (() -> Void)?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindow?()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

private func centeredRect(_ s: CGSize, in f: CGRect) -> CGRect { CGRect(x: f.midX - s.width / 2, y: f.midY - s.height / 2, width: s.width, height: s.height) }
private func fitProposal(_ p: ProposedViewSize, to v: UIView) -> CGSize { CGSize(width: p.width ?? v.bounds.width, height: p.height ?? v.bounds.height) }

/// The shared pane container owns the transition inside the original toolbar.
@MainActor func configurePaneTopScrollEdges(in view: UIView) {
    if #available(iOS 26.0, *), let scroll = view as? UIScrollView { scroll.topEdgeEffect.isHidden = true }
    else { view.subviews.forEach(configurePaneTopScrollEdges) }
}

/// Native toolbar items own their hit regions; drawing controls under a hidden
/// titlebar leaves AppKit's window double-click handling over those controls.
struct CatalystTopBar: UIViewControllerRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let leading: AnyView, center: AnyView, trailing: AnyView, overflowMenus: [UIMenu], isVisible: Bool, isFullScreen: Bool, revealingUpdate: Bool, modalPresented: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) {
        c.modalPresented = modalPresented
        c.update([leading, center, trailing], menus: overflowMenus, isVisible: isVisible, isFullScreen: isFullScreen,
                 reduceMotion: reduceMotion, revealingUpdate: revealingUpdate && !isFullScreen)
    }
    static func dismantleUIViewController(_ c: Controller, coordinator: ()) { c.tearDown() }

    final class Controller: UIViewController, NSToolbarDelegate {
        private struct State: Equatable { var visible = true, fullScreen = false, reduceMotion = false, revealingUpdate = false }
        private let identifiers = ["weibei.navigation", "weibei.panes", "weibei.actions"].map { NSToolbarItem.Identifier(rawValue: $0) }
        private let hosts = NSHashTable<HostingView>.weakObjects(), toolbar = NSToolbar(identifier: "weibei.workspace")
        private var contents = Array(repeating: AnyView(EmptyView()), count: 3), menus = (0..<3).map { _ in UIMenu(children: []) }
        private weak var scene: UIWindowScene?
        private var state = State(), appliedState: State?
        var modalPresented = false {
            didSet {
                guard modalPresented != oldValue else { return }
                for host in hosts.allObjects { host.accessibilityElementsHidden = modalPresented }
            }
        }

        override func loadView() {
            let probe = CallbackView()
            probe.onWindow = { [weak self] in self?.attach() }
            view = probe
            (toolbar.delegate, toolbar.displayMode, toolbar.allowsUserCustomization, toolbar.centeredItemIdentifiers) =
                (self, .iconOnly, false, [identifiers[1]])
        }

        func update(_ contents: [AnyView], menus: [UIMenu], isVisible: Bool, isFullScreen: Bool, reduceMotion: Bool, revealingUpdate: Bool) {
            loadViewIfNeeded()
            (self.menus, self.contents) = (menus, contents)
            hosts.allObjects.forEach { $0.update(contents[$0.index]) }
            for item in toolbar.items {
                guard let idx = identifiers.firstIndex(of: item.itemIdentifier) else { continue }
                if item.label != menus[idx].title { item.label = menus[idx].title }
                item.itemMenuFormRepresentation = menus[idx]
            }
            let next = State(visible: isVisible, fullScreen: isFullScreen, reduceMotion: reduceMotion, revealingUpdate: revealingUpdate), changed = state != next
            state = next
            if changed || scene !== view.window?.windowScene || appliedState == nil { attach() }
        }

        private func attach() {
            guard let next = view.window?.windowScene else { return }
            let sceneChanged = scene !== next
            if sceneChanged {
                detach()
                scene = next
            }
            if sceneChanged || next.titlebar?.toolbar !== toolbar, let tb = next.titlebar {
                (tb.toolbarStyle, tb.autoHidesToolbarInFullScreen, tb.toolbar) = (.unifiedCompact, true, toolbar)
            }
            if state.fullScreen {
                for idx in toolbar.items.indices.reversed() { toolbar.removeItem(at: idx) }
            } else if toolbar.items.isEmpty {
                for (idx, id) in toolbarDefaultItemIdentifiers(toolbar).enumerated() { toolbar.insertItem(withItemIdentifier: id, at: idx) }
            }
            guard sceneChanged || appliedState != state else { return }
            appliedState = state
            CatalystDesktopWindow.shared.setWorkspaceToolbarVisible(state.visible, toolbar: toolbar, reduceMotion: state.reduceMotion,
                                                                    revealingUpdate: state.revealingUpdate)
        }

        func detach() {
            CatalystDesktopWindow.shared.unregisterWorkspaceToolbar(toolbar: toolbar)
            if scene?.titlebar?.toolbar === toolbar { scene?.titlebar?.toolbar = nil }
            (scene, appliedState) = (nil, nil)
        }

        func tearDown() {
            (viewIfLoaded as? CallbackView)?.onWindow = nil
            detach()
            toolbar.delegate = nil
            hosts.allObjects.forEach { $0.tearDown() }
            hosts.removeAllObjects()
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers + [.flexibleSpace] }
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [identifiers[0], .flexibleSpace, identifiers[1], .flexibleSpace, identifiers[2]]
        }
        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            guard let idx = identifiers.firstIndex(of: id) else { return nil }
            let host = HostingView(index: idx, content: contents[idx])
            hosts.add(host)
            host.accessibilityElementsHidden = modalPresented
            let item = NSUIViewToolbarItem(itemIdentifier: id, uiView: host)
            host.toolbarItem = item
            (item.autovalidates, item.isEnabled, item.isBordered, item.label, item.itemMenuFormRepresentation) =
                (false, true, false, menus[idx].title, menus[idx])
            if idx == 2 { item.visibilityPriority = NSToolbarItem.VisibilityPriority.high }
            return item
        }
    }

    final class HostingView: UIView {
        let index: Int, controller: UIHostingController<AnyView>
        weak var toolbarItem: NSUIViewToolbarItem?
        private var isActive = true

        init(index: Int, content: AnyView) {
            (self.index, controller) = (index, UIHostingController(rootView: AnyView(content.fixedSize(horizontal: true, vertical: true))))
            super.init(frame: .zero)
            let surface = UIColor(white: 0, alpha: 1.0 / 255)
            (backgroundColor, controller.safeAreaRegions, controller.sizingOptions, controller.view.backgroundColor, controller.view.autoresizingMask) =
                (surface, [], .intrinsicContentSize, surface, [.flexibleWidth, .flexibleHeight])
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
            if superview !== newSuperview { attachChild(controller, to: nil, addSubview: true) }
            super.willMove(toSuperview: newSuperview)
        }
        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            syncParent()
        }
        override func willMove(toWindow newWindow: UIWindow?) {
            if window !== newWindow { attachChild(controller, to: nil, addSubview: true) }
            super.willMove(toWindow: newWindow)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncParent()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            syncParent()
            controller.view.frame = bounds
        }
        func tearDown() {
            isActive = false
            attachChild(controller, to: nil, addSubview: true)
        }
        private func syncParent() { attachChild(controller, to: isActive && window != nil ? nearestViewController : nil, addSubview: true) }
    }
}

struct CatalystFullScreenToolbar: View {
    let leading: AnyView, center: AnyView, trailing: AnyView, height: CGFloat, revealingUpdate: Bool
    @State private var hovered = false
    private var visible: Bool { hovered || revealingUpdate }

    var body: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, CGFloat(TopBarLeadingInset.value(isFullScreen: true)))
        .overlay { center }.frame(height: height)
        .opacity(visible ? 1 : 0).weiBeiFadeWhenReducingMotion(visible).accessibilityHidden(!visible)
        .modifier(ToolbarHoverRegion(identifier: "fullscreen-toolbar-hover", fullScreenEdgeInset: 4, controlsInteractive: visible, visible: $hovered))
    }
}

extension EnvironmentValues {
    @Entry var documentHoverTitleScale: CGFloat? = nil
}

struct CatalystPaneToolbarPlacement: ViewModifier {
    static let minimumGap: CGFloat = 12

    // Hide-on-leave titles still own this strip while the pointer is over them.
    // Pin a new question or a search hit below it, without shrinking the scroll view.
    static func contentInset(in view: UIView, titleScale: CGFloat?) -> CGFloat {
        guard let scale = titleScale, let pane = view.ancestor(of: PersistentPaneHost.Container.self) else { return view.safeAreaInsets.top }
        let toolbar = pane.workspaceToolbarOverlap(fullScreenHeight: pane.fullScreenToolbarHeight)
        let titleBottom = toolbar + minimumGap + PaneTitleMetrics.slipHeight(scale) + PaneTitleMetrics.height(scale)
        return max(view.safeAreaInsets.top, titleBottom - view.convert(view.bounds, to: pane).minY)
    }

    // Reserve space before the first line only. Never resize or scroll a
    // document in response to the pointer revealing or hiding its controls.
    static func documentTop(in view: UIView, titleScale: CGFloat?) -> CGFloat {
        guard let titleScale, view.window != nil else { return 0 }
        return contentInset(in: view, titleScale: titleScale) + minimumGap
    }

    @State private var overlap: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.top, overlap + Self.minimumGap)
            .background { Anchor(overlap: $overlap).allowsHitTesting(false) }
    }

    private struct Anchor: UIViewRepresentable {
        @Binding var overlap: CGFloat
        func makeUIView(context: Context) -> PaneToolbarAnchorView {
            let v = PaneToolbarAnchorView()
            v.isUserInteractionEnabled = false
            return v
        }
        func updateUIView(_ view: PaneToolbarAnchorView, context: Context) {
            view.measured = { if overlap != $0 { overlap = $0 } }
            view.setNeedsLayout()
        }
    }
}

struct CatalystReaderToolbarSurface: ViewModifier {
    func body(content: Content) -> some View { Surface(controls: content) }

    private struct Surface<Controls: View>: UIViewControllerRepresentable {
        let controls: Controls
        @EnvironmentObject private var store: WorkspaceStore
        private func root(_ context: Context) -> AnyView {
            AnyView(controls.environmentObject(store).environment(\.weiBeiTextScale, context.environment.weiBeiTextScale)
                .environment(\.weibeiReduceMotion, context.environment.weibeiReduceMotion).foregroundStyle(WeiBeiTheme.ink))
        }
        func makeUIViewController(context: Context) -> ReaderToolbarController { ReaderToolbarController(root(context)) }
        func updateUIViewController(_ c: ReaderToolbarController, context: Context) { c.host.rootView = root(context) }
        func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: ReaderToolbarController, context: Context) -> CGSize? {
            uiViewController.host.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: UIView.layoutFittingExpandedSize))
        }
    }
}

final class PaneToolbarAnchorView: UIView {
    var measured: ((CGFloat) -> Void)?
    override func didMoveToWindow() { super.didMoveToWindow(); setNeedsLayout() }
    override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); setNeedsLayout() }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let pane = ancestor(of: PersistentPaneHost.Container.self) else { return }
        pane.paneToolbarAnchor = self
        measure(in: pane)
    }
    func measure(in pane: PersistentPaneHost.Container) {
        DispatchQueue.main.async { [weak self, weak pane] in
            guard let self, let pane, window != nil, isDescendant(of: pane) else { return }
            measured?(workspaceToolbarOverlap(fullScreenHeight: pane.fullScreenToolbarHeight))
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
        (host.view.backgroundColor, host.view.frame, host.view.autoresizingMask) = (.clear, view.bounds, [.flexibleWidth, .flexibleHeight])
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
            if let control = button.hitTest(button.convert(point, from: self), with: event) { return control }
        }
        return hit
    }
}

struct CatalystReaderIconButton: View {
    let symbol, title, identifier: String
    var active = false
    let size: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var pressed = false

    var body: some View {
        WeiBeiIconButtonBody(label: Image(systemName: symbol).accessibilityHidden(true), isPressed: pressed,
                             isEnabled: enabled, active: active, size: size, prominence: .neutral, cornerRadius: 6) {
            Target(title: title, identifier: identifier, enabled: enabled, pressed: $pressed, action: action)
        }.help(title)
    }

    private struct Target: UIViewRepresentable {
        let title, identifier: String
        let enabled: Bool
        @Binding var pressed: Bool
        let action: () -> Void
        func makeUIView(context: Context) -> Control {
            let b = Control(type: .custom)
            b.backgroundColor = UIColor(white: 0, alpha: 1.0 / 255)
            b.addTarget(b, action: #selector(Control.performAction), for: .primaryActionTriggered)
            return b
        }
        func updateUIView(_ b: Control, context: Context) {
            (b.accessibilityIdentifier, b.accessibilityLabel, b.isEnabled, b.action) = (identifier, title, enabled, action)
            b.highlightChanged = { if pressed != $0 { pressed = $0 } }
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: Control, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
        final class Control: UIButton {
            var action: (() -> Void)?, highlightChanged: ((Bool) -> Void)?
            private weak var surface: ReaderToolbarSurfaceView?
            override var isHighlighted: Bool { didSet { if oldValue != isHighlighted { highlightChanged?(isHighlighted) } } }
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

/// Keeps each original SwiftUI pane and its editor/controller alive when moving between layouts.
final class CatalystHostingView: UIView {
    let controller: UIHostingController<AnyView>
#if WEIBEI_ACCEPTANCE_CHECKS
    var layoutTiming: ((TimeInterval) -> Void)?
#endif
    init<Content: View>(_ root: Content) {
        controller = UIHostingController(rootView: AnyView(root))
        super.init(frame: .zero)
        (controller.view.backgroundColor, controller.view.autoresizingMask, clipsToBounds) = (.clear, [.flexibleWidth, .flexibleHeight], true)
        addSubview(controller.view)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
#if WEIBEI_ACCEPTANCE_CHECKS
        let started = layoutTiming == nil ? 0 : CACurrentMediaTime()
#endif
        super.layoutSubviews()
        controller.view.frame = bounds
#if WEIBEI_ACCEPTANCE_CHECKS
        if let layoutTiming {
            controller.view.layoutIfNeeded()
            layoutTiming(CACurrentMediaTime() - started)
        }
#endif
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachChild(controller, to: window == nil ? nil : nearestViewController)
    }
}

final class PersistentPaneHostRegistry: ObservableObject {
    private var hosts: [WorkspacePaneRole: CatalystHostingView] = [:], owners: [WorkspacePaneRole: OwnerToken] = [:], sequence = 0

    @MainActor func attach(_ role: WorkspacePaneRole, to container: UIView, store: WorkspaceStore) -> OwnerToken {
        sequence += 1
        let owner = OwnerToken(role: role, generation: sequence)
        owners[role] = owner
        let host = hosts[role] ?? {
            let h = CatalystHostingView(PersistentPaneRoot(role: role).workspaceEnvironment(store))
            h.accessibilityIdentifier = "persistent-pane-\(role.rawValue)"
            hosts[role] = h
            return h
        }()
        if host.superview !== container {
            host.removeFromSuperview()
            (host.frame, host.autoresizingMask) = (container.bounds, [.flexibleWidth, .flexibleHeight])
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
    let role: WorkspacePaneRole, registry: PersistentPaneHostRegistry

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Container {
        let view = Container()
        view.onAttachment = { [weak view, weak c = context.coordinator] in
            guard let view, let c else { return }
            if view.window != nil { c.attach(role, registry: registry, store: store, view: view) } else { c.detach(view) }
        }
        return view
    }
    func updateUIView(_ view: Container, context: Context) {
        if view.isHidden != store.courseWorkspacePresented { view.isHidden = store.courseWorkspacePresented }
        view.accessibilityElementsHidden = store.settingsPresented || store.courseWorkspacePresented
        view.fullScreenToolbarHeight = WeiBeiMetric.topBarHeight * textScale
        if view.window != nil { context.coordinator.attach(role, registry: registry, store: store, view: view) }
    }
    static func dismantleUIView(_ view: Container, coordinator: Coordinator) {
        view.onAttachment = nil
        coordinator.detach(view)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Container, context: Context) -> CGSize? { fitProposal(proposal, to: uiView) }

    final class Container: UIView {
        var onAttachment: (() -> Void)?
        weak var paneToolbarAnchor: PaneToolbarAnchorView?
        fileprivate weak var readerToolbarSurface: ReaderToolbarSurfaceView?
        var fullScreenToolbarHeight: CGFloat = 0 { didSet { if fullScreenToolbarHeight != oldValue { setNeedsLayout() } } }
        private let toolbarFade: CAGradientLayer = {
            let l = CAGradientLayer()
            l.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
            return l
        }()
        private var lastFadeBounds = CGRect.zero, lastFadeTop: CGFloat = -1

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onAttachment?()
        }
        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let hit = super.hitTest(point, with: event) else { return nil }
            guard let surface = readerToolbarSurface, !hit.isDescendant(of: surface) else { return hit }
            return surface.hitTest(surface.convert(point, from: self), with: event) ?? hit
        }
        private func clearMask() { if layer.mask != nil { (layer.mask, lastFadeTop) = (nil, -1) } }
        override func layoutSubviews() {
            super.layoutSubviews()
            paneToolbarAnchor?.measure(in: self)
            guard let window, window.windowScene?.titlebar?.toolbar != nil, bounds.height > 0 else { return clearMask() }
            let top = workspaceToolbarOverlap(fullScreenHeight: fullScreenToolbarHeight)
            guard top > 0 else { return clearMask() }
            guard layer.mask !== toolbarFade || lastFadeBounds != bounds || lastFadeTop != top else { return }
            (lastFadeBounds, lastFadeTop) = (bounds, top)
            withoutLayerActions {
                (toolbarFade.frame, toolbarFade.locations, layer.mask) =
                    (bounds, [0, NSNumber(value: Double(top * 0.25 / bounds.height)), NSNumber(value: Double(min(top / bounds.height, 1))), 1], toolbarFade)
            }
        }
    }

    final class Coordinator {
        var owner: OwnerToken?, registry: PersistentPaneHostRegistry?
        @MainActor func attach(_ role: WorkspacePaneRole, registry: PersistentPaneHostRegistry, store: WorkspaceStore, view: UIView) {
            guard owner?.role != role || self.registry !== registry else { return }
            detach(view)
            (self.registry, owner) = (registry, registry.attach(role, to: view, store: store))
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
    let registry: PersistentPaneHostRegistry, normalizedOrder: [WorkspacePaneRole], visibleOrder: [WorkspacePaneRole]
    let draggedRole: WorkspacePaneRole?, reorderReleaseVelocity: CGFloat?, expansionRequest: PaneExpansionRequest?
    let appearanceMode: WeiBeiAppearanceMode
    let onFramesChange: ([WorkspacePaneRole], [CGRect]) -> Void, onExpansionRequestHandled: (UUID) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent

    func makeCoordinator() -> StableDocumentSplitCoordinator {
        StableDocumentSplitCoordinator(firstSplit: $firstSplit, secondSplit: $secondSplit, halfSplit: $halfSplit)
    }

    func makeUIView(context: Context) -> StableDocumentSplitView {
        let view = StableDocumentSplitView()
        view.onContentClick = { [weak store] role in if role == .reader || role == .notes { store?.focusedPane = role.focus } }
        for role in WorkspacePaneRole.allCases {
            let host = CatalystHostingView(PersistentPaneHost(role: role, registry: registry)
                .ignoresSafeArea(.container, edges: .top).workspaceEnvironment(store).weiBeiMotionScoped())
            view.observeClicks(in: host)
            (host.isHidden, view.roleHosts[role]) = (true, host)
            view.addSubview(host)
        }
        let empty = CatalystHostingView(EmptyWorkspaceLauncherView().workspaceEnvironment(store, includeReorder: false).weiBeiMotionScoped())
        view.emptyHost = empty
        view.insertSubview(empty, at: 0)
        view.dividerViews.forEach(view.addSubview)
        context.coordinator.install(in: view)
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: StableDocumentSplitView, context: Context) {
        // These UIHostingControllers are independent accessibility roots.
        view.accessibilityElementsHidden = store.settingsPresented || store.courseWorkspacePresented
        if view.appliedAppearance != appearanceMode {
            (view.appliedAppearance, view.backgroundColor) = (appearanceMode, WeiBeiNativePalette.paper(for: appearanceMode))
        }
        let c = context.coordinator
        (c.firstSplit, c.secondSplit, c.halfSplit, c.onFramesChange, c.onExpansionRequestHandled, c.reduceMotion) =
            ($firstSplit, $secondSplit, $halfSplit, onFramesChange, onExpansionRequestHandled, reduceMotion)
        let accentColor = customAccent?.platformColor ?? WeiBeiNativePalette.defaultAccent(for: appearanceMode)
        for divider in view.dividerViews {
            (divider.appearanceMode, divider.interfaceLanguage) = (appearanceMode, store.interfaceLanguage)
            divider.setAccentColor(accentColor)
        }
        c.update(state: StableDocumentLayoutState(
            normalizedOrder: WorkspacePaneRole.normalized(normalizedOrder), visibleOrder: visibleOrder,
            firstSplit: firstSplit, secondSplit: secondSplit, halfSplit: halfSplit),
            draggedRole: draggedRole, reorderReleaseVelocity: reorderReleaseVelocity, expansionRequest: expansionRequest, in: view)
    }

    static func dismantleUIView(_ view: StableDocumentSplitView, coordinator: StableDocumentSplitCoordinator) { coordinator.stop(in: view) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StableDocumentSplitView, context: Context) -> CGSize? { fitProposal(proposal, to: uiView) }
}

final class StableDocumentSplitView: UIView, UIGestureRecognizerDelegate {
    var roleHosts: [WorkspacePaneRole: CatalystHostingView] = [:], emptyHost: CatalystHostingView?
    let dividerViews = [CatalystDividerView(), CatalystDividerView()]
    weak var coordinator: StableDocumentSplitCoordinator?
    var onContentClick: ((WorkspacePaneRole) -> Void)?
    fileprivate var appliedAppearance: WeiBeiAppearanceMode?

    func observeClicks(in host: UIView) {
        let tap = UITapGestureRecognizer(target: self, action: #selector(contentClicked(_:)))
        (tap.cancelsTouchesInView, tap.delaysTouchesEnded, tap.delegate) = (false, false, self)
        host.addGestureRecognizer(tap)
    }
    @objc private func contentClicked(_ tap: UITapGestureRecognizer) {
        if let role = roleHosts.first(where: { $0.value === tap.view })?.key { onContentClick?(role) }
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    override func layoutSubviews() {
        super.layoutSubviews()
        coordinator?.containerDidLayout(self)
    }
    func assertStableOwnership() {
        assert(emptyHost?.superview === self && roleHosts.values.allSatisfy { $0.superview === self } && dividerViews.allSatisfy { $0.superview === self })
    }
}

final class CatalystDividerView: UIView {
    var onDragStart: (() -> Void)?, onDragChange: ((CGFloat) -> Void)?, onDragEnd: ((CGFloat) -> Void)?, onEqualize: (() -> Void)?
    var skipSnap = false
    var appearanceMode: WeiBeiAppearanceMode = .paper { didSet { if appearanceMode != oldValue { setNeedsDisplay() } } }
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese { didSet { if interfaceLanguage != oldValue { refreshCopy() } } }
    private var hovering = false, pressed = false, lastLayoutBounds = CGRect.zero
    private let accent = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        (isOpaque, isAccessibilityElement, accessibilityTraits) = (false, true, .adjustable)
        refreshCopy()
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(equalize))
        doubleTap.numberOfTapsRequired = 2
        [doubleTap, UIPanGestureRecognizer(target: self, action: #selector(drag(_:))),
         UIHoverGestureRecognizer(target: self, action: #selector(hover(_:)))].forEach(addGestureRecognizer)
        accent.opacity = 0
        layer.addSublayer(accent)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func refreshCopy() {
        (accessibilityLabel, accessibilityHint, accessibilityCustomActions) = (
            interfaceLanguage.text("调整分栏宽度", "Resize panes"),
            interfaceLanguage.text("双击均分相邻两栏；按住 Option 松手可跳过吸附。",
                                   "Double-click to split the adjacent panes evenly. Hold Option while releasing to skip snapping."),
            [UIAccessibilityCustomAction(name: interfaceLanguage.text("均分相邻两栏", "Split adjacent panes evenly"), target: self, selector: #selector(equalize))])
    }
    @objc private func drag(_ g: UIPanGestureRecognizer) {
        skipSnap = g.modifierFlags.contains(.alternate) || g.state == .cancelled
        switch g.state {
        case .began:
            pressed = true
            updateAccent()
            onDragStart?()
        case .changed: onDragChange?(g.translation(in: superview).x)
        case .ended, .cancelled:
            if g.state == .ended { onDragChange?(g.translation(in: superview).x) }
            pressed = false
            updateAccent()
            onDragEnd?(g.state == .ended ? g.velocity(in: superview).x : 0)
            skipSnap = false
        default: break
        }
    }
    @objc private func equalize() -> Bool {
        onEqualize?()
        return true
    }
    private func stepDrag(_ d: CGFloat) {
        onDragStart?()
        onDragChange?(d)
        onDragEnd?(0)
    }
    override func accessibilityIncrement() { stepDrag(40) }
    override func accessibilityDecrement() { stepDrag(-40) }
    private var lineRect: CGRect { CGRect(x: bounds.midX - 0.5, y: 14, width: 1, height: max(0, bounds.height - 28)) }
    override func draw(_ rect: CGRect) {
        WeiBeiNativePalette.dividerFill(for: appearanceMode).setFill()
        UIRectFill(bounds)
        WeiBeiNativePalette.dividerLine(for: appearanceMode).setFill()
        UIRectFill(lineRect)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard lastLayoutBounds != bounds else { return }
        (lastLayoutBounds, accent.frame) = (bounds, lineRect)
    }
    func setAccentColor(_ color: UIColor) { if accent.backgroundColor != color.cgColor { accent.backgroundColor = color.cgColor } }
    private func setHovering(_ inside: Bool) {
        guard inside != hovering else { return }
        if inside { CatalystDesktopWindow.shared.pushCursor("resizeLeftRight") } else { CatalystDesktopWindow.shared.popCursor() }
        hovering = inside
    }
    @objc private func hover(_ r: UIHoverGestureRecognizer) {
        setHovering(r.state == .began || r.state == .changed)
        updateAccent()
    }
    private func updateAccent() {
        let opacity: Float = pressed ? 1 : (hovering ? 0.55 : 0)
        guard opacity != accent.opacity else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        (anim.fromValue, anim.toValue, anim.duration, anim.timingFunction) =
            (accent.presentation()?.opacity ?? accent.opacity, opacity, WeiBeiMotionTokens.durationControl, WeiBeiMotionTokens.easeOut.mediaTiming)
        withoutLayerActions { accent.opacity = opacity }
        accent.add(anim, forKey: "weiBeiAccentOpacity")
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { setHovering(false) }
    }
}

struct WindowFullScreenReader: UIViewRepresentable {
    @Binding var isFullScreen: Bool
    func makeUIView(context: Context) -> UIView { CallbackView() }
    func updateUIView(_ view: UIView, context: Context) {
        (view as? CallbackView)?.onLayout = { [weak view] in
            guard let value = view?.window?.windowScene?.isFullScreen else { return }
            DispatchQueue.main.async { if isFullScreen != value { isFullScreen = value } }
        }
    }
}

struct CourseDrawerHost: UIViewRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @ObservedObject var drawer: LibraryDrawerState
    let store: WorkspaceStore
    var onDismiss: () -> Void
    func makeUIView(context: Context) -> Drawer { Drawer() }
    func updateUIView(_ view: Drawer, context: Context) { view.apply(open: drawer.isOpen, store: store, reduceMotion: reduceMotion, dismiss: onDismiss) }

    final class Drawer: UIView {
        private let scrim = UIView(), panel = UIView(), material = UIVisualEffectView(), panelWidth = WeiBeiMetric.courseDrawerWidth
        var host: CatalystHostingView?, model: CourseSidebarModel?, open = false, onDismiss: (() -> Void)?
        private var transitionGeneration = 0, appliedAppearance: WeiBeiAppearanceMode?

        override init(frame: CGRect) {
            super.init(frame: frame)
            (panel.transform, scrim.alpha, scrim.isUserInteractionEnabled, material.isUserInteractionEnabled) =
                (CGAffineTransform(translationX: -panelWidth, y: 0), 0, true, false)
            scrim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeFromScrim)))
            [scrim, panel].forEach(addSubview)
            panel.addSubview(material)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { open && bounds.contains(point) }
        @objc private func closeFromScrim() { onDismiss?() }
        override func layoutSubviews() {
            super.layoutSubviews()
            let pb = CGRect(x: 0, y: 0, width: panelWidth, height: bounds.height)
            (scrim.frame, panel.bounds, panel.center, material.frame) = (bounds, pb, CGPoint(x: panelWidth / 2, y: bounds.midY), pb)
            host?.frame = pb
        }

        func apply(open: Bool, store: WorkspaceStore, reduceMotion: Bool, dismiss: @escaping () -> Void) {
            onDismiss = dismiss
            if open, host == nil {
                let model = CourseSidebarModel(store: store)
                let host = CatalystHostingView(CourseImmersiveDrawerView(store: store, model: model, dismiss: dismiss)
                    .weiBeiMotionScoped(preference: store.motionPreference))
                (self.model, self.host, host.backgroundColor, host.frame) = (model, host, .clear, panel.bounds)
                panel.addSubview(host)
            }
            let mode = store.appearanceMode
            if appliedAppearance != mode {
                appliedAppearance = mode
                (panel.backgroundColor, material.effect, material.alpha) = (
                    WeiBeiNativePalette.drawerSurface(for: mode),
                    mode.isGlass ? UIBlurEffect(style: mode.isDark ? .systemMaterialDark : .systemMaterialLight) : nil, 0.55)
                scrim.backgroundColor = switch mode {
                case .paper, .xuan: WeiBeiNativePalette.ink(for: mode).withAlphaComponent(mode == .xuan ? 0.030 : 0.035)
                case .glassLight, .glassMist: UIColor.black.withAlphaComponent(0.10)
                case .stele: UIColor.black.withAlphaComponent(0.22)
                default: UIColor.black.withAlphaComponent(0.18)
                }
            }
            guard self.open != open else { return }
            self.open = open
            transitionGeneration &+= 1
            let generation = transitionGeneration, target = CGAffineTransform(translationX: open ? 0 : -panelWidth, y: 0)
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
                guard let self, transitionGeneration == generation, !self.open else { return }
                model?.stop()
                host?.removeFromSuperview()
                (model, host) = (nil, nil)
            }
        }
    }
}

struct HoverPassThroughRegion: UIViewRepresentable {
    var fullScreenEdgeInset: CGFloat? = nil
    var identifier: String? = nil
    var toolbarVisible: Bool? = nil
    var slipHeight: CGFloat = 0
    var tracksToolbarItem = false
    var onHoverChange: (Bool) -> Void
    func makeUIView(context: Context) -> Probe {
        let p = Probe()
        (p.fullScreenEdgeInset, p.toolbarVisible, p.tracksToolbarItem) = (fullScreenEdgeInset, toolbarVisible, tracksToolbarItem)
        return p
    }
    func updateUIView(_ view: Probe, context: Context) {
        (view.fullScreenEdgeInset, view.toolbarVisible, view.changed) = (fullScreenEdgeInset, toolbarVisible, onHoverChange)
        view.slipHeight = slipHeight
        if view.accessibilityIdentifier != identifier { view.accessibilityIdentifier = identifier }
        if toolbarVisible != nil { view.setNeedsLayout() }
    }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var changed: ((Bool) -> Void)?, fullScreenEdgeInset: CGFloat?, toolbarVisible: Bool?
        var tracksToolbarItem = false
        private weak var observedView: UIView?, observedAnchor: NSObject?, readerSurface: ReaderToolbarSurfaceView?
        private var windowObserver: NSObject?
        private(set) var inside = false
        var slipHeight: CGFloat = 0
        private var pendingEntry: Task<Void, Never>?, restingPoint: CGPoint?
        private var held = false, dragged = false
        private(set) var visits = 0, openings = 0
        var armedForCheck: Bool { pendingEntry != nil || inside }
        private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(moved(_:)))
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            if toolbarVisible != nil || tracksToolbarItem {
                if toolbarVisible != nil { attachReaderSurface() }
                setNeedsLayout()
                return
            }
            (observedView, hover.cancelsTouchesInView, hover.delegate) = (nearestViewController?.view, false, self)
            observedView?.addGestureRecognizer(hover)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            if toolbarVisible != nil, fullScreenEdgeInset == nil, readerSurface == nil { attachReaderSurface() }
            guard toolbarVisible != nil || tracksToolbarItem, let window, !bounds.isEmpty else { return }
            let item = tracksToolbarItem ? enclosingToolbarItem : nil
            guard let anchor = (item as NSObject?) ?? window.windowScene?.titlebar?.toolbar,
                  windowObserver == nil || observedAnchor !== anchor else { return }
            if let windowObserver { CatalystDesktopWindow.shared.removeToolbarPointerObserver(windowObserver) }
            observedAnchor = anchor
            windowObserver = CatalystDesktopWindow.shared.observeToolbarPointer(anchor: anchor) { [weak self, weak item] point, active, phase in
                guard let self, let source = item?.uiView ?? self.window else { return }
                let local = convert(point, from: source)
                if fullScreenEdgeInset == nil && toolbarVisible != nil && !tracksToolbarItem {
                    trackPanePointer(local, active: active, phase: phase)
                } else if phase != .scroll {
                    let trigger = bounds.inset(by: UIEdgeInsets(top: fullScreenEdgeInset ?? 0, left: 0, bottom: 0, right: 0))
                    setInside(active && trigger.contains(local))
                }
            }
        }
        private func cancelEntry() {
            pendingEntry?.cancel()
            (pendingEntry, restingPoint) = (nil, nil)
        }

        // A hidden slip is still document space. Only a path through its title
        // can continue into the slip, and dragging from the page never arms it.
        private func trackPanePointer(_ point: CGPoint, active: Bool, phase: WorkspacePointerPhase) {
            guard active else {
                cancelEntry()
                (held, dragged) = (false, false)
                setInside(false)
                return
            }
            let onTitle = bounds.contains(point)
            if onTitle { visits += 1 }
            let toSlips = (restingPoint != nil || inside) && toolbarVisible == false
                && bounds.inset(by: UIEdgeInsets(top: -slipHeight, left: 0, bottom: 0, right: 0)).contains(point)
            switch phase {
            case .press:
                cancelEntry()
                (held, dragged) = (onTitle && toolbarVisible == true, false)
                setInside(held)
                return
            case .drag:
                cancelEntry()
                dragged = true
                if !held { setInside(false) }
                return
            case .release:
                defer { (held, dragged) = (false, false) }
                setInside(onTitle && (held || !dragged))
                return
            case .scroll:
                cancelEntry()
                if !held { setInside(false) }
                return
            case .move:
                // Recover when a release was delivered outside the window.
                (held, dragged) = (false, false)
            }
            guard onTitle || toSlips else {
                cancelEntry()
                setInside(false)
                return
            }
            if toolbarVisible == true || inside {
                cancelEntry()
                setInside(true)
                return
            }
            if let restingPoint, hypot(point.x - restingPoint.x, point.y - restingPoint.y) < PaneTitleMetrics.controlSize / 4 { return }
            cancelEntry()
            restingPoint = point
            pendingEntry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(WeiBeiMotionTokens.durationControl / 2)) } catch { return }
                guard let self, window != nil else { return }
                pendingEntry = nil
                setInside(true)
            }
        }

        private func attachReaderSurface() {
            guard let surface = ancestor(of: ReaderToolbarSurfaceView.self),
                  let pane = surface.ancestor(of: PersistentPaneHost.Container.self) else { return }
            (readerSurface, surface.region, pane.readerToolbarSurface) = (surface, self, surface)
        }
        func detach() {
            cancelEntry()
            (held, dragged) = (false, false)
            if readerSurface?.region === self { readerSurface?.region = nil }
            if let windowObserver { CatalystDesktopWindow.shared.removeToolbarPointerObserver(windowObserver) }
            observedView?.removeGestureRecognizer(hover)
            (readerSurface, windowObserver, observedAnchor, observedView) = (nil, nil, nil, nil)
            setInside(false)
        }
        private func setInside(_ next: Bool) {
            guard next != inside else { return }
            inside = next
            if next { openings += 1 }
            changed?(next)
        }
        @objc private func moved(_ r: UIHoverGestureRecognizer) {
            setInside(r.state != .ended && r.state != .cancelled && window != nil && bounds.contains(r.location(in: self)))
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

struct CatalystWindowChrome: UIViewRepresentable {
    let appearanceMode: WeiBeiAppearanceMode
    var initialSize = CGSize(width: 1240, height: 792), minimumSize = CGSize(width: WeiBeiMetric.minimumWorkspaceWidth, height: 560)

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        (view.initialSize, view.minimumSize, view.isUserInteractionEnabled) = (initialSize, minimumSize, false)
        return view
    }
    func updateUIView(_ view: Probe, context: Context) {
        let intensity = WeiBeiThemeRuntime.appliedGlassIntensity
        guard view.mode != appearanceMode || view.minimumSize != minimumSize
                || view.appliedGlassIntensity != intensity || view.appliedWindow !== view.window else { return }
        (view.mode, view.minimumSize) = (appearanceMode, minimumSize)
        view.configure()
    }

    final class Probe: UIView {
        var mode: WeiBeiAppearanceMode = .paper, initialSize = CGSize.zero
        var minimumSize = CGSize(width: WeiBeiMetric.minimumWorkspaceWidth, height: 560)
        fileprivate var appliedGlassIntensity: Double?
        fileprivate weak var appliedWindow: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            configure()
        }
        func configure() {
            (appliedGlassIntensity, appliedWindow) = (WeiBeiThemeRuntime.appliedGlassIntensity, window)
            CatalystDesktopWindow.configure(mode: mode)
            guard let window, let scene = window.windowScene else { return }
            if let tb = scene.titlebar { (tb.titleVisibility, tb.separatorStyle) = (.hidden, .none) }
            if let sr = scene.sizeRestrictions { (sr.minimumSize, sr.allowsFullScreen) = (minimumSize, true) }
            let key = "weibeiInitialWindowSizeApplied"
            if scene.session.userInfo?[key] as? Bool != true {
                scene.session.userInfo = (scene.session.userInfo ?? [:]).merging([key: true]) { _, n in n }
                let src = scene.effectiveGeometry.systemFrame
                let frame = centeredRect(CGSize(width: min(initialSize.width, scene.screen.bounds.width),
                                                height: min(initialSize.height, scene.screen.bounds.height)),
                                         in: src.isNull || src.isEmpty ? scene.screen.bounds : src)
                scene.requestGeometryUpdate(.Mac(systemFrame: frame)) { error in
                    WeiBeiLog.workspace.error("Initial window geometry request failed: \(WeiBeiLog.code(error), privacy: .public)")
                }
            }
            (window.isOpaque, window.backgroundColor, window.overrideUserInterfaceStyle) =
                (!mode.isGlass, WeiBeiNativePalette.paper(for: mode), mode.isDark ? .dark : .light)
            window.rootViewController?.view.backgroundColor = UIColor(white: 0, alpha: 1.0 / 255)
        }
    }
}

struct CatalystIndependentSheetFitting: ViewModifier {
    let color: UIColor
    @State private var contentSize = CGSize.zero
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
            .background(CatalystIndependentSheetSizingProbe(color: color, contentSize: contentSize))
    }
}

struct CatalystIndependentSheetSizingProbe: UIViewRepresentable {
    let color: UIColor
    var contentSize: CGSize? = nil
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
#if WEIBEI_ACCEPTANCE_CHECKS
        Probe.checkInstances.add(view)
#endif
        return view
    }
    func updateUIView(_ view: Probe, context: Context) {
        (view.color, view.contentSize) = (color, contentSize)
        view.configure()
    }

    final class Probe: UIView {
#if WEIBEI_ACCEPTANCE_CHECKS
        @MainActor static let checkInstances = NSHashTable<Probe>.weakObjects()
#endif
        var color = UIColor.clear, contentSize: CGSize?
        private var lastSignature: String?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            configure()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            configure()
        }
        private static func same(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1 }
        private static func matches(_ target: CGSize, window: UIWindow, scene: UIWindowScene) -> Bool {
            same(window.bounds.size, target) && same(scene.effectiveGeometry.systemFrame.size, target)
        }
        private func clearSignature(_ sig: String) { if lastSignature == sig { lastSignature = nil } }
        func configure() {
            guard let window else { return }
            window.backgroundColor = color
            sequence(first: self as UIResponder, next: \.next).compactMap { $0 as? UIViewController }.forEach { $0.view.backgroundColor = color }
            guard let target = contentSize, target.width.isFinite, target.height.isFinite, target.width > 0, target.height > 0,
                  let scene = window.windowScene else { return }
            let src = scene.effectiveGeometry.systemFrame
            if Self.matches(target, window: window, scene: scene) {
                lastSignature = nil
                return
            }
            let sig = "\(src)|\(centeredRect(target, in: src))"
            guard sig != lastSignature else { return }
            lastSignature = sig
            DispatchQueue.main.async { [weak self, weak window, weak scene] in
                guard let self else { return }
                guard let window, let scene, self.applyPreferredSize(window: window, scene: scene, target: target),
                      !Self.matches(target, window: window, scene: scene) else { return self.clearSignature(sig) }
                scene.requestGeometryUpdate(.Mac(systemFrame: centeredRect(target, in: scene.effectiveGeometry.systemFrame))) { [weak self] _ in
                    self?.clearSignature(sig)
                }
                DispatchQueue.main.async { [weak self, weak window, weak scene] in
                    if let self, let window, let scene { _ = self.applyPreferredSize(window: window, scene: scene, target: target) }
                }
            }
        }

        private func applyPreferredSize(window: UIWindow, scene: UIWindowScene, target: CGSize) -> Bool {
            guard self.window === window, window.windowScene === scene, contentSize.map({ Self.same($0, target) }) == true,
                  let root = window.rootViewController, let rootView = root.viewIfLoaded, rootView.window === window,
                  isDescendant(of: rootView), root.presentedViewController == nil,
                  let pres = root.presentationController, pres.presentedViewController === root,
                  let container = pres.containerView else { return false }
            root.preferredContentSize = target
            pres.preferredContentSizeDidChange(forChildContentContainer: root)
            container.setNeedsLayout()
            container.layoutIfNeeded()
            DispatchQueue.main.async { [weak self, weak window, weak scene] in
                if let self, let window, let scene, self.window === window, window.windowScene === scene,
                   let latest = self.contentSize, !Self.same(latest, target) { self.configure() }
            }
            return true
        }
    }
}
