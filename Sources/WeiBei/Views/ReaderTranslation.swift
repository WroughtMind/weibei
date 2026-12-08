import SwiftUI
import WeiBeiCore
#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif

struct ReaderTranslationPreferences: DynamicProperty {
    @AppStorage("weibei.readerTranslation.connection") private var connectionID = ""
    @AppStorage("weibei.readerTranslation.language") private var languageID = ""
    var connection: Binding<String> { $connectionID }
    var language: Binding<String> { $languageID }
    var choices: [String] {
        var seen: Set<String> = []
        return (["zh-Hans", "en", "zh-Hant"] + Locale.preferredLanguages).filter { seen.insert($0).inserted }
    }

    @MainActor
    func service(in store: WorkspaceStore, selectedConnection: String? = nil) -> ReaderTranslationService? {
        let id = selectedConnection ?? connectionID, targetID = languageID.isEmpty ? store.interfaceLanguage.rawValue : languageID
        let target = Locale(identifier: "en").localizedString(forIdentifier: targetID) ?? targetID
        let cfg: (AgentProviderID, String, String, AgentAuthMethod)? = id.isEmpty
            ? (store.agentProviderID, store.modelName, store.agentBaseURL, store.agentAuthMethod)
            : store.agentCredentialProfiles.first(where: { $0.id.uuidString == id }).map { ($0.provider, $0.modelName, $0.baseURL, $0.authMethod) }
        return cfg.map { ReaderTranslationService(provider: $0.0, model: $0.1, baseURL: $0.2, authMethod: $0.3, targetLanguage: target) }
    }
}

struct ReaderTranslationContext: Equatable { let itemID: String, revision: UInt64, attempt: UUID, service: ReaderTranslationService }

enum ReaderTranslationProblem: Error, Equatable {
    case missingConnection, connectionChanged, missingModel, unauthorized, rateLimited, insufficientQuota, offline, incomplete, failed

    init(_ error: Error) {
        switch error {
        case let error as ReaderTranslationService.Failure: self = error == .missingModel ? .missingModel : .incomplete
        case let error as NativeLLMFailure:
            self = ([.unauthorized: .unauthorized, .rateLimited: .rateLimited, .insufficientQuota: .insufficientQuota,
                     .modelUnavailable: .missingModel, .offline: .offline, .timedOut: .offline, .truncated: .incomplete] as [AgentFailureKind: Self])[error.asAgentFailureKind] ?? .failed
        case let error as URLError where error.code == .notConnectedToInternet: self = .offline
        case is AgentProviderEndpointError: self = .missingConnection
        default: self = .failed
        }
    }

    var needsConnection: Bool { self == .missingConnection || self == .missingModel || self == .unauthorized }

    func message(_ language: WeiBeiInterfaceLanguage) -> String {
        let pair: (String, String) = switch self {
        case .missingConnection: ("翻译连接不可用。请在翻译菜单中选择连接。", "The translation connection is unavailable. Choose a connection in the translation menu.")
        case .connectionChanged: ("翻译连接已变更。", "The translation connection has changed.")
        case .missingModel: ("请先为翻译连接选择模型。", "Choose a model for the translation connection.")
        case .unauthorized: ("翻译服务未通过验证，请检查连接凭据。", "The translation service could not authenticate. Check the connection credentials.")
        case .rateLimited: ("翻译服务请求过多，请稍后重试。", "The translation service is receiving too many requests. Try again shortly.")
        case .insufficientQuota: ("翻译服务额度不足，请查看服务商账户。", "The translation service has run out of quota. Check your provider account.")
        case .offline: ("翻译服务暂时无法连接。", "The translation service is unreachable.")
        case .incomplete: ("模型返回的译文不完整。", "The model returned an incomplete translation.")
        case .failed: ("翻译失败，请检查服务或重试。", "Translation failed. Check the service or try again.")
        }
        return language.text(pair.0, pair.1)
    }
}

enum ReaderTranslationStatus: Equatable { case idle, translating, noText, ready, failed(ReaderTranslationProblem) }

struct ReaderTranslationMenu: View {
    @EnvironmentObject private var store: WorkspaceStore
    private var preferences = ReaderTranslationPreferences()
    @Binding var enabled: Bool
    @Binding var presented: Bool
    var status: ReaderTranslationStatus
    var retry: () -> Void
    var onConnectionChange: (ReaderTranslationService?) -> Void
    var showsLabel = false

    init(
        enabled: Binding<Bool>, presented: Binding<Bool>, status: ReaderTranslationStatus,
        retry: @escaping () -> Void, onConnectionChange: @escaping (ReaderTranslationService?) -> Void, showsLabel: Bool = false
    ) {
        (_enabled, _presented, self.status, self.retry, self.onConnectionChange, self.showsLabel) =
            (enabled, presented, status, retry, onConnectionChange, showsLabel)
    }

    private var problem: ReaderTranslationProblem? { if case let .failed(p) = status { p } else { nil } }

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: "character.bubble")
                if showsLabel { Text(store.ui("双语", "Bilingual")) }
            }
            .weiBeiText(13, weight: .medium).foregroundStyle(enabled ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
            .padding(.horizontal, showsLabel ? 6 : 0).frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(store.ui("双语阅读", "Bilingual reading")))
        .accessibilityValue(enabled ? store.ui("开启", "On") : store.ui("关闭", "Off"))
        .help(problem?.message(store.interfaceLanguage) ?? store.ui("双语阅读", "Bilingual reading"))
        .popover(isPresented: $presented) {
            let lang = preferences.language.wrappedValue, conn = preferences.connection.wrappedValue
            let statusNote: String? = !enabled
                ? store.ui("开启后，当前阅读位置的文字会发给所选服务。", "When on, text at the current reading position is sent to the selected service.")
                : status == .translating ? store.ui("正在翻译…", "Translating…")
                : status == .noText ? store.ui("当前阅读位置没有可翻译的段落。", "There are no translatable paragraphs at the current reading position.") : nil
            VStack(alignment: .leading, spacing: 12) {
                Toggle(store.ui("双语阅读", "Bilingual reading"), isOn: $enabled).toggleStyle(.switch).controlSize(.small)
                Picker(store.ui("译为", "Translate to"), selection: preferences.language) {
                    Text(store.ui("跟随界面语言", "Interface language")).tag("")
                    ForEach(preferences.choices + (!lang.isEmpty && !preferences.choices.contains(lang) ? [lang] : []), id: \.self) { Text(Locale(identifier: $0).localizedString(forIdentifier: $0) ?? $0).tag($0) }
                }
                Picker(store.ui("连接", "Connection"), selection: Binding(get: { conn }, set: { id in
                    preferences.connection.wrappedValue = id
                    onConnectionChange(preferences.service(in: store, selectedConnection: id))
                })) {
                    Text(store.ui("当前模型连接", "Current model connection")).tag("")
                    ForEach(store.agentCredentialProfiles) { Text($0.name).tag($0.id.uuidString) }
                    if !conn.isEmpty, !store.agentCredentialProfiles.contains(where: { $0.id.uuidString == conn }) {
                        Text(store.ui("连接不可用", "Connection unavailable")).tag(conn)
                    }
                }
                Button(store.ui("管理模型连接…", "Manage model connections…")) { (presented, store.settingsPresented) = (false, true) }
                    .buttonStyle(.plain).foregroundStyle(WeiBeiTheme.link)
                if let statusNote { Text(statusNote).foregroundStyle(WeiBeiTheme.secondaryInk) }
                else if enabled, let problem { ReaderTranslationProblemView(problem: problem, retry: retry) }
            }.weiBeiText(12).padding(14).frame(width: 300).environmentObject(store)
        }
    }
}

struct ReaderTranslationProblemView: View {
    @EnvironmentObject private var store: WorkspaceStore
    var problem: ReaderTranslationProblem, offersSettings = false, retry: () -> Void

    var body: some View {
        let action: (String, () -> Void)? = problem.needsConnection
            ? (offersSettings ? (store.ui("打开设置", "Open Settings"), { store.settingsPresented = true }) : nil)
            : (problem == .connectionChanged ? store.ui("用当前连接继续", "Continue with current connection") : store.ui("重试", "Try again"), retry)
        VStack(alignment: .leading, spacing: 6) {
            Text(problem.message(store.interfaceLanguage)).foregroundStyle(WeiBeiTheme.secondaryInk)
            if let action { Button(action.0, action: action.1).buttonStyle(.plain).foregroundStyle(WeiBeiTheme.link) }
        }
    }
}

struct ReaderSelectionTranslationButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    let selection: SelectionContext
    private var preferences = ReaderTranslationPreferences()

    init(selection: SelectionContext) { self.selection = selection }

    var body: some View {
        let label = store.ui("翻译选中文字", "Translate selected text")
        Button {
            guard let item = store.selectedMaterialItem, item.id == selection.itemID, let anchor = store.interaction.selectionAnchor else { return }
            store.interaction.readerSelectionTranslation = ReaderSelectionTranslationRequest(
                revision: item.contentRevision, selection: selection, anchor: anchor, service: preferences.service(in: store))
            store.dismissFloatingSelectionAgent()
        } label: { Text(store.ui("译", "Translate")) }.accessibilityLabel(Text(label)).help(label)
    }
}

struct ReaderSelectionTranslationAnnotation: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let request: ReaderSelectionTranslationRequest, dismiss: () -> Void
    @State private var ui = (result: nil as Result<String, ReaderTranslationProblem>?, readerBounds: nil as CGRect?, scrollableResultBounds: CGRect.null)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        let (content, isSuccess): (String, Bool) = switch ui.result {
        case let .success(text): (text, true)
        case let .failure(problem): (problem.message(store.interfaceLanguage), false)
        case nil: (store.ui("翻译中…", "Translating…"), false)
        }
        let label = Text(verbatim: content).foregroundStyle(isSuccess ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk)
        GeometryReader { geo in
            if let readerBounds = ui.readerBounds, geo.size.width > 16, geo.size.height > 16 {
                ReaderSelectionAnnotationLayout(
                    point: CGPoint(x: request.anchor.x - readerBounds.minX, y: request.anchor.y - readerBounds.minY),
                    prefersAbove: request.anchor.prefersAbove, selectionHeight: request.anchor.selectionHeight ?? 18 * textScale, readableWidth: 320 * textScale
                ) {
                    ViewThatFits(in: .vertical) {
                        label.fixedSize(horizontal: false, vertical: true).allowsHitTesting(false)
                        ScrollView { label.textSelection(.enabled) }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(request.id)) } action: { ui.scrollableResultBounds = $0 }
                            .onDisappear { ui.scrollableResultBounds = .null }
                    }
                    .weiBeiText(13).padding(.horizontal, 7).padding(.vertical, 3)
                    .background { shape.fill(WeiBeiTheme.paperRaised).allowsHitTesting(false) }
                    .overlay { shape.strokeBorder(WeiBeiTheme.hairline.opacity(0.6), lineWidth: 1).allowsHitTesting(false) }
                }
            }
        }
        .coordinateSpace(name: request.id)
        .background {
            ReaderSelectionAnnotationProbe(
                anchor: request.anchor,
                onBoundsChange: { if let bounds = ui.readerBounds, bounds != $0 { dismiss() } else { ui.readerBounds = $0 } },
                onInteraction: { if !ui.scrollableResultBounds.contains($0) { dismiss() } }, onDocumentScroll: dismiss
            ).accessibilityHidden(true)
        }
        .task {
            guard let service = request.service else { return ui.result = .failure(.missingConnection) }
            do {
                guard let text = try await service.translate([request.selection.text]).first else { throw ReaderTranslationService.Failure.invalidTranslation }
                try Task.checkCancellation()
                ui.result = .success(text)
            } catch { if !Task.isCancelled { ui.result = .failure(ReaderTranslationProblem(error)) } }
        }
    }
}

private struct ReaderSelectionAnnotationLayout: Layout {
    let point: CGPoint, prefersAbove: Bool, selectionHeight: CGFloat, readableWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let annotation = subviews.first, bounds.width > 16, bounds.height > 16 else { return }
        let area = bounds.insetBy(dx: 8, dy: 8), anchor = CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y)
        let aboveEdge = min(area.maxY, anchor.y - (prefersAbove ? 0 : selectionHeight) - 4), belowEdge = max(area.minY, anchor.y + (prefersAbove ? selectionHeight : 0) + 4)
        let aboveRoom = max(0, aboveEdge - area.minY), belowRoom = max(0, area.maxY - belowEdge)
        let width = min(readableWidth, area.width), ideal = annotation.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let useAbove = ideal.height <= (prefersAbove ? aboveRoom : belowRoom) ? prefersAbove : aboveRoom > belowRoom
        let room = useAbove ? aboveRoom : belowRoom
        let posProposal = ProposedViewSize(width: min(width, ideal.width), height: min(ideal.height, room >= min(20, ideal.height) ? room : area.height, area.height / 3))
        let size = annotation.sizeThatFits(posProposal)
        annotation.place(at: CGPoint(x: min(max(anchor.x - size.width / 2, area.minX), max(area.minX, area.maxX - size.width)),
                                     y: min(max(useAbove ? aboveEdge - size.height : belowEdge, area.minY), area.maxY - size.height)),
                         anchor: .topLeading, proposal: posProposal)
    }
}

private struct ReaderSelectionAnnotationProbe: ReaderPlatformRepresentable {
    typealias Coordinator = Void
    let anchor: SelectionPopoverAnchor
    var onBoundsChange: (CGRect) -> Void, onInteraction: (CGPoint) -> Void, onDocumentScroll: () -> Void

    func makePlatformView(context: Context) -> ReaderSelectionAnnotationProbeView {
        let view = ReaderSelectionAnnotationProbeView()
#if targetEnvironment(macCatalyst)
        view.isUserInteractionEnabled = false
#endif
        updatePlatformView(view, context: context)
        return view
    }
    func updatePlatformView(_ view: ReaderSelectionAnnotationProbeView, context: Context) {
        (view.anchor, view.onBoundsChange, view.onInteraction, view.onDocumentScroll) = (anchor, onBoundsChange, onInteraction, onDocumentScroll)
    }
    static func dismantlePlatformView(_ view: ReaderSelectionAnnotationProbeView, coordinator: Void) { view.detach() }
}

private final class ReaderSelectionAnnotationProbeView: ReaderOverlayView {
    var anchor: SelectionPopoverAnchor?, onBoundsChange: (CGRect) -> Void = { _ in }
    var onInteraction: (CGPoint) -> Void = { _ in }, onDocumentScroll: () -> Void = {}
    private var reportedBounds: CGRect?

    private func reportBounds() {
        guard !bounds.isEmpty, let origin = SelectionAnchorContentPoint.fromLocalPoint(bounds.origin, in: self) else { return }
        let rect = CGRect(origin: CGPoint(x: origin.x, y: origin.y), size: bounds.size)
        guard rect != reportedBounds else { return }
        reportedBounds = rect
        DispatchQueue.main.async { [weak self] in
            guard let self, self.reportedBounds == rect else { return }
#if targetEnvironment(macCatalyst)
            self.observeScrollViews(at: rect)
#endif
            self.onBoundsChange(rect)
        }
    }

#if targetEnvironment(macCatalyst)
    private weak var observationWindow: UIWindow?
    private var scrollObservations: [NSKeyValueObservation] = []
    private lazy var observers: [UIGestureRecognizer] = {
        let secondary = UITapGestureRecognizer(target: self, action: #selector(interacted(_:))), pan = UIPanGestureRecognizer(target: self, action: #selector(interacted(_:)))
        (secondary.buttonMaskRequired, pan.allowedScrollTypesMask) = (.secondary, .all)
        return [UITapGestureRecognizer(target: self, action: #selector(interacted(_:))), secondary, pan].map { g in
            (g.cancelsTouchesInView, g.delaysTouchesBegan, g.delaysTouchesEnded, g.delegate) = (false, false, false, self)
            return g
        }
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        observationWindow = window
        observers.forEach { window?.addGestureRecognizer($0) }
        reportBounds()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        reportBounds()
    }
    func detach() {
        scrollObservations.removeAll()
        if let observationWindow { observers.forEach(observationWindow.removeGestureRecognizer) }
        (reportedBounds, observationWindow) = (nil, nil)
    }
    private func observeScrollViews(at rect: CGRect) {
        scrollObservations.removeAll()
        guard let anchor, let window else { return }
        let point = CGPoint(x: min(max(1, anchor.x - rect.minX), max(1, rect.width - 1)),
                            y: min(max(1, anchor.y - rect.minY + (anchor.prefersAbove ? 1 : -1)), max(1, rect.height - 1)))
        guard let hit = window.hitTest(convert(point, to: window), with: nil) else { return }
        scrollObservations = sequence(first: hit, next: { $0.superview })
            .compactMap { $0 as? UIScrollView }.map { $0.observe(\.contentOffset, options: [.old, .new]) { [weak self] _, change in
                if change.oldValue != change.newValue { DispatchQueue.main.async { [weak self] in self?.onDocumentScroll() } }
            } }
    }
    @objc private func interacted(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began || gesture.state == .ended { onInteraction(gesture.location(in: self)) }
    }
#else
    override var isFlipped: Bool { true }
    private var eventMonitor: Any?, scrollMonitor: NSObjectProtocol?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        reportBounds()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        if window != nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
                if let self, event.window === window { onInteraction(convert(event.locationInWindow, from: nil)) }
                return event
            }
            scrollMonitor = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: .main) { [weak self] note in
                guard let self, let clip = note.object as? NSClipView, clip.window === window, let anchor, let rb = reportedBounds,
                      clip.bounds.contains(convert(CGPoint(x: anchor.x - rb.minX, y: anchor.y - rb.minY), to: clip)) else { return }
                DispatchQueue.main.async { [weak self] in self?.onDocumentScroll() }
            }
        }
        reportBounds()
    }
    func detach() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        if let scrollMonitor { NotificationCenter.default.removeObserver(scrollMonitor) }
        (reportedBounds, eventMonitor, scrollMonitor) = (nil, nil, nil)
    }
#endif
}

#if targetEnvironment(macCatalyst)
extension ReaderSelectionAnnotationProbeView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
