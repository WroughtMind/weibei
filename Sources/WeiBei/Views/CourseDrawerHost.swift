#if !targetEnvironment(macCatalyst)
import AppKit
import SwiftUI
import WeiBeiCore

struct CourseDrawerHost: NSViewRepresentable {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @ObservedObject var drawer: LibraryDrawerState
    let store: WorkspaceStore
    var onDismiss: () -> Void

    func makeNSView(context: Context) -> CourseDrawerContainerView {
        let view = CourseDrawerContainerView()
        view.onDismiss = onDismiss
        view.apply(isOpen: drawer.isOpen, store: store, animated: false)
        return view
    }
    func updateNSView(_ nsView: CourseDrawerContainerView, context: Context) {
        nsView.onDismiss = onDismiss
        nsView.apply(isOpen: drawer.isOpen, store: store, animated: true, reduceMotion: reduceMotion)
    }
}

final class CourseDrawerContainerView: NSView {
    static let panelWidth: CGFloat = WeiBeiMetric.courseDrawerWidth
    var onDismiss: (() -> Void)?

    private let scrim = NSView(), panel = NSView(), panelMaterial = NSVisualEffectView()
    private var hostingView: NSHostingView<AnyView>?
    private var sidebarModel: CourseSidebarModel?
    private var isOpen = false
    private var transitionGeneration = 0

    var sidebarModelForTesting: CourseSidebarModel? { sidebarModel }
    var activeSidebarHostCountForTesting: Int { hostingView == nil ? 0 : 1 }
    var glassMaterialVisibleForTesting: Bool { !panelMaterial.isHidden }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        (wantsLayer, scrim.wantsLayer, panel.wantsLayer, scrim.alphaValue, scrim.isHidden) = (true, true, true, 0, true)
        panel.frame = CGRect(x: -Self.panelWidth, y: 0, width: Self.panelWidth, height: 100)
        (panelMaterial.blendingMode, panelMaterial.state, panelMaterial.alphaValue) = (.withinWindow, .active, 0.55)
        applyPaperChrome(for: .paper)
        panel.addSubview(panelMaterial)
        [scrim, panel].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        (scrim.frame, panel.frame) = (bounds, CGRect(x: panel.frame.minX, y: 0, width: Self.panelWidth, height: max(bounds.height, 1)))
        panelMaterial.frame = panel.bounds
        hostingView?.frame = panel.bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen else { return nil }
        let p = panel.convert(convert(point, from: nil), from: self)
        return panel.bounds.contains(p) ? (panel.hitTest(p) ?? panel) : nil
    }

    func apply(isOpen open: Bool, store: WorkspaceStore, animated: Bool, reduceMotion: Bool = false) {
        applyPaperChrome(for: store.appearanceMode)
        if open {
            if store.appearanceMode.isGlass { panelMaterial.isHidden = false }
            installHostingIfNeeded(store: store)
        }
        startSlide(open: open, animated: animated, reduceMotion: reduceMotion)
    }

    private func applyPaperChrome(for mode: WeiBeiAppearanceMode) {
        let paper = WeiBeiNativePalette.drawerSurface(for: mode)
        panel.layer?.backgroundColor = paper.cgColor
        panel.layer?.borderWidth = 0
        panel.layer?.borderColor = NSColor.clear.cgColor
        panelMaterial.material = mode.isDark ? .hudWindow : .sidebar
        if !mode.isGlass { panelMaterial.isHidden = true }
        scrim.layer?.backgroundColor = Self.scrimColor(for: mode).cgColor
        hostingView?.layer?.backgroundColor = mode.isGlass ? NSColor.clear.cgColor : paper.cgColor
    }

    private static func scrimColor(for mode: WeiBeiAppearanceMode) -> NSColor {
        switch mode {
        case .paper, .xuan: WeiBeiNativePalette.ink(for: mode).withAlphaComponent(mode == .xuan ? 0.030 : 0.035)
        case .glassLight, .glassMist: NSColor(calibratedWhite: 0, alpha: 0.10)
        case .stele: NSColor(calibratedWhite: 0, alpha: 0.22)
        case .inkstone, .glassDark, .glassSlate: NSColor(calibratedWhite: 0, alpha: 0.18)
        }
    }

    private func startSlide(open: Bool, animated: Bool, reduceMotion: Bool) {
        guard isOpen != open else { return }
        isOpen = open
        transitionGeneration &+= 1
        let generation = transitionGeneration
        let targetPanel = CGRect(x: open ? 0 : -Self.panelWidth, y: 0, width: Self.panelWidth, height: max(bounds.height, 1))
        let targetScrimAlpha: CGFloat = open ? 1 : 0
        scrim.isHidden = false
        guard animated else {
            (panel.frame, scrim.alphaValue, scrim.isHidden) = (targetPanel, targetScrimAlpha, !open)
            if !open { finishClose() }
            return
        }
        if reduceMotion { panel.frame = targetPanel }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? WeiBeiMotionTokens.durationSmExit : WeiBeiMotion.visibilityDuration(open, size: .medium)
            context.timingFunction = (open || reduceMotion ? WeiBeiMotionTokens.easeOut : WeiBeiMotionTokens.easeIn).mediaTiming
            context.allowsImplicitAnimation = true
            if !reduceMotion { panel.animator().frame = targetPanel }
            scrim.animator().alphaValue = targetScrimAlpha
        }, completionHandler: { [weak self] in
            if let self, transitionGeneration == generation, isOpen == open, !open { finishClose() }
        })
    }

    private func installHostingIfNeeded(store: WorkspaceStore) {
        guard hostingView == nil else { return }
        let paper = WeiBeiNativePalette.drawerSurface(for: store.appearanceMode)
        let model = CourseSidebarModel(store: store)
        let host = NSHostingView(rootView: AnyView(
            CourseImmersiveDrawerView(store: store, model: model) { [weak self] in self?.onDismiss?() }
                .weiBeiMotionScoped(preference: store.motionPreference)
        ))
        (host.wantsLayer, host.frame, host.autoresizingMask) = (true, panel.bounds, [.width, .height])
        host.layer?.backgroundColor = store.appearanceMode.isGlass ? NSColor.clear.cgColor : paper.cgColor
        panel.addSubview(host)
        (sidebarModel, hostingView) = (model, host)
    }

    private func finishClose() {
        (panelMaterial.isHidden, scrim.isHidden) = (true, true)
        sidebarModel?.stop()
        hostingView?.rootView = AnyView(EmptyView())
        hostingView?.removeFromSuperview()
        (hostingView, sidebarModel) = (nil, nil)
    }
}
#endif
