import SwiftUI
import WeiBeiCore
#if targetEnvironment(macCatalyst)
import UIKit
#endif

#if !targetEnvironment(macCatalyst)
private struct ChoiceAnchor: PreferenceKey {
    struct Source {
        let bounds: Anchor<CGRect>
        let width: CGFloat
        let content: AnyView
        let dismiss: () -> Void
    }
    static var defaultValue: Source? { nil }
    static func reduce(value: inout Source?, nextValue: () -> Source?) {
        if let next = nextValue() { value = next }
    }
}
#endif

extension View {
    func weiBeiChoicePanel<Panel: View>(isPresented: Binding<Bool>, width: CGFloat = 300, fixture: String? = nil,
                                        @ViewBuilder content: () -> Panel) -> some View {
#if targetEnvironment(macCatalyst)
        background {
            if isPresented.wrappedValue {
                WindowChoiceAnchor(width: width, dismiss: { isPresented.wrappedValue = false }, panel: AnyView(content()))
                    .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("WeiBeiFixtureOpenMenu"))) { note in
            if let fixture, note.object as? String == fixture { isPresented.wrappedValue = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("WeiBeiFixtureCloseMenu"))) { _ in
            if fixture != nil, isPresented.wrappedValue { isPresented.wrappedValue = false }
        }
#else
        let panel = isPresented.wrappedValue ? AnyView(content()) : nil
        return anchorPreference(key: ChoiceAnchor.self, value: .bounds) { bounds in
            panel.map { ChoiceAnchor.Source(bounds: bounds, width: width, content: $0, dismiss: { isPresented.wrappedValue = false }) }
        }
#endif
    }

    @ViewBuilder func weiBeiChoicePanelHost() -> some View {
#if targetEnvironment(macCatalyst)
        self
#else
        overlayPreferenceValue(ChoiceAnchor.self) { source in
            if let source {
                GeometryReader { geometry in
                    ChoicePanelOverlay(anchor: geometry[source.bounds], viewport: geometry.size, width: source.width,
                                       dismiss: source.dismiss) { source.content }
                }
            }
        }.transformPreference(ChoiceAnchor.self) { $0 = nil }
#endif
    }
}

#if targetEnvironment(macCatalyst)
// Persistent document panes are hosted in separate UIKit controllers. Mount the panel
// in the presenting controller so a citation or card can extend past its own pane.
private struct WindowChoiceAnchor: UIViewRepresentable {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let width: CGFloat
    let dismiss: () -> Void
    let panel: AnyView

    final class Probe: UIView {
        var refresh: (() -> Void)?
        var host: UIHostingController<AnyView>?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { setNeedsLayout() }
        }
        override func layoutSubviews() { super.layoutSubviews(); refresh?() }

        func detach() {
            guard let host else { return }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            self.host = nil
            UIAccessibility.post(notification: .layoutChanged, argument: superview)
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.refresh = { [weak probe] in
            guard let probe, let window = probe.window, var parent = window.rootViewController, !probe.bounds.isEmpty else { return }
            while let next = parent.presentedViewController, !next.isBeingDismissed { parent = next }
            let root = parent.view!
            let anchor = probe.convert(probe.bounds, to: root)
            let overlay = AnyView(GeometryReader { geometry in
                ChoicePanelOverlay(anchor: anchor, viewport: geometry.size, width: width, dismiss: dismiss) { panel }
            }.ignoresSafeArea().environmentObject(store).environment(\.weiBeiTextScale, textScale).preferredColorScheme(store.appearanceMode.colorScheme))
            if let host = probe.host, host.parent === parent {
                host.rootView = overlay
            } else {
                probe.detach()
                let host = UIHostingController(rootView: overlay)
                host.view.backgroundColor = .clear
                host.view.accessibilityViewIsModal = true
                parent.addChild(host)
                host.view.frame = root.bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                root.addSubview(host.view)
                host.didMove(toParent: parent)
                probe.host = host
                UIAccessibility.post(notification: .layoutChanged, argument: host.view)
            }
        }
        probe.setNeedsLayout()
    }

    static func dismantleUIView(_ view: Probe, coordinator: Void) {
        view.refresh = nil
        view.detach()
    }
}
#endif

struct ChoicePanelOverlay<Panel: View>: View {
    @EnvironmentObject private var store: WorkspaceStore
    let anchor: CGRect, viewport: CGSize, width: CGFloat
    let dismiss: () -> Void
    @ViewBuilder var content: () -> Panel
    @State private var measuredHeight: CGFloat = 0

    var body: some View {
        let inset: CGFloat = 8
        let w = min(width, max(1, viewport.width - 2 * inset))
        let height = min(measuredHeight, max(1, viewport.height - 2 * inset))
        let x = max(inset, min(anchor.midX - w / 2, viewport.width - w - inset))
        let below = anchor.maxY + 6
        let y = below + height <= viewport.height - inset ? below : max(inset, min(anchor.minY - height - 6, viewport.height - height - inset))
        ZStack(alignment: .topLeading) {
            Button(action: dismiss) { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .accessibilityLabel(store.ui("收起面板", "Close panel")).accessibilitySortPriority(-1)
            ViewThatFits(in: .vertical) {
                content().fixedSize(horizontal: false, vertical: true)
                ScrollView { content() }
            }
            .frame(width: w).frame(maxHeight: max(1, viewport.height - inset * 2), alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(WeiBeiTheme.ink)
            .weibeiFloatingPanel(cornerRadius: 14, shadowOpacity: 0.16)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measuredHeight = $0 }
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityIdentifier("workspace-choice-panel")
            .offset(x: x, y: y)
        }
        .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
    }
}

struct WeiBeiChoice: Identifiable {
    let id: String, title: String
    var detail: String = ""
    var icon: String? = nil
    var color: Color? = nil
    var provider: AgentProviderID? = nil
    var sampleFont: Font? = nil
}

struct WeiBeiChoiceList: View {
    @EnvironmentObject private var store: WorkspaceStore
    let choices: [WeiBeiChoice]
    var selected: String? = nil
    var search: String? = nil
    var delete: ((String) -> Void)? = nil
    let select: (String) -> Void
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var query = ""
    @State private var highlighted: String?
    @FocusState private var focused: Bool
    @FocusState private var listFocused: Bool

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = choices.filter { term.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(term) }
        VStack(alignment: .leading, spacing: 4) {
            if let search {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(WeiBeiTheme.tertiaryInk)
                    TextField(search, text: $query).textFieldStyle(.plain).focused($focused)
                        .onSubmit { activate(in: visible) }
                }
                .weiBeiText(13).padding(.horizontal, 8).frame(height: 34)
                Divider().overlay(WeiBeiTheme.hairline.opacity(0.4))
            }
            if visible.isEmpty {
                Text(store.ui("没有匹配项", "No matches")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).padding(8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visible) { item in row(item) }
                        }
                    }
                    .frame(height: min(CGFloat(visible.count) * rowHeight, max(216, 5 * rowHeight)))
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
        }
        .padding(7)
        .focusable(search == nil).focused($listFocused)
        .onAppear {
            highlighted = selected
            if search != nil { focused = true } else { listFocused = true }
        }
        .onKeyPress(.return) {
            guard listFocused else { return .ignored }
            activate(in: visible)
            return .handled
        }
        .onChange(of: query) { _, _ in highlighted = visible.first?.id }
        .onKeyPress(.upArrow) { move(-1, in: visible); return .handled }
        .onKeyPress(.downArrow) { move(1, in: visible); return .handled }
    }

    private var rowHeight: CGFloat { ((choices.contains { !$0.detail.isEmpty } ? 48 : 34) * textScale).rounded(.up) }

    private func row(_ item: WeiBeiChoice) -> some View {
        HStack(spacing: 2) {
            Button { select(item.id) } label: {
                HStack(spacing: 9) {
                    if let color = item.color {
                        Circle().fill(color).frame(width: 10, height: 10)
                    } else if let provider = item.provider {
                        ProviderLogo(provider: provider, dimmed: true).scaleEffect(0.68).frame(width: 24, height: 24)
                    } else if let icon = item.icon {
                        Image(systemName: icon).foregroundStyle(WeiBeiTheme.secondaryInk).frame(width: 18)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(item.sampleFont ?? .system(size: 13 * textScale, weight: .medium)).lineLimit(1)
                        if !item.detail.isEmpty { Text(item.detail).font(item.sampleFont ?? .system(size: 11 * textScale)).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1) }
                    }
                    Spacer(minLength: 6)
                    if item.id == selected { Image(systemName: "checkmark").weiBeiText(11, weight: .semibold).foregroundStyle(WeiBeiTheme.accent) }
                }.padding(.horizontal, 8).frame(height: rowHeight).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(item.id == selected ? .isSelected : []).accessibilityIdentifier("capture-provider-" + item.id)
            if let delete {
                Button { delete(item.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(WeiBeiIconButtonStyle(size: 26)).accessibilityLabel(store.ui("删除", "Delete") + " " + item.title)
            }
        }
        .background(highlighted == item.id ? WeiBeiTheme.accentSoft.opacity(0.65) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .onHover { if $0 { highlighted = item.id } }.id(item.id)
    }

    private func move(_ delta: Int, in rows: [WeiBeiChoice]) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == highlighted } ?? (delta > 0 ? -1 : rows.count)
        highlighted = rows[max(0, min(rows.count - 1, index + delta))].id
    }

    private func activate(in rows: [WeiBeiChoice]) {
        if let id = rows.first(where: { $0.id == highlighted })?.id ?? rows.first?.id { select(id) }
    }
}

struct CourseChoiceList: View {
    @EnvironmentObject private var store: WorkspaceStore
    let selected: UUID?
    var common: String? = nil
    let select: (UUID?) -> Void

    var body: some View {
        let shared = common.map { [WeiBeiChoice(id: "", title: $0, icon: "tray")] } ?? []
        let courses = store.courses.map { WeiBeiChoice(id: $0.id.uuidString, title: $0.title, color: courseWorkspaceAccent(colorIndex: $0.colorIndex)) }
        WeiBeiChoiceList(choices: shared + courses, selected: selected?.uuidString ?? "", search: store.ui("搜索课程", "Search courses")) {
            select(UUID(uuidString: $0))
        }
    }
}
