import SwiftUI
#if targetEnvironment(macCatalyst)
import UIKit
#endif

struct WeiBeiUpdateControl: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var updates: WeiBeiUpdateService
    @Environment(\.weiBeiTextScale) private var textScale
    @State private var showingNotes = false
    @State private var isHoveringButton = false
    @State private var isHoveringNotes = false
    @State private var suppressNotesUntilExit = false
    @State private var hoverTask: Task<Void, Never>?

    private var isExpanded: Bool { [.downloading, .ready, .failed, .extracting, .saving, .installing].contains(updates.status) }
    private var badgeColor: Color {
        switch updates.status {
        case .ready: Color(red: 0.16, green: 0.74, blue: 0.46)
        case .failed: Color(red: 0.90, green: 0.28, blue: 0.24)
        default: WeiBeiThemeRuntime.customAccent.map { Color(weiBeiNativeColor: $0.platformColor) } ?? Color(red: 0.92, green: 0.35, blue: 0.24)
        }
    }
    private var badgeInk: Color {
        updates.status != .ready && updates.status != .failed ? WeiBeiThemeRuntime.customAccent.map { Color(weiBeiNativeColor: $0.contrastingForeground) } ?? .white : .white
    }

    var body: some View {
        if updates.showsToolbarControl, let update = updates.availableUpdate {
            let english = store.interfaceLanguage == .english
            Button {
                hoverTask?.cancel()
                (suppressNotesUntilExit, showingNotes) = (isHoveringButton, false)
                updates.installAvailableUpdate()
                if updates.status == .failed {
                    (suppressNotesUntilExit, showingNotes) = (false, true)
                }
            } label: {
                HStack(spacing: 6) {
                    statusBadge
                    if isExpanded {
                        Group {
                            if updates.status == .downloading, let progress = updates.downloadProgress {
                                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit().weiBeiText(11.5, weight: .semibold)
                            } else {
                                Text(updates.actionLabel(english: english)).weiBeiText(11.5, weight: .medium)
                            }
                        }
                        .foregroundStyle(WeiBeiTheme.ink).transition(.opacity)
                    }
                }
                .padding(.horizontal, isExpanded ? 5 : 3).padding(.trailing, isExpanded ? 5 : 0)
                .frame(height: 30).contentShape(Capsule()).animation(WeiBeiMotion.visibility(isExpanded), value: isExpanded)
            }
            .buttonStyle(WeiBeiUpdateButtonStyle(expanded: isExpanded, highlighted: isHoveringButton || showingNotes, accent: badgeColor))
            .disabled(updates.isBusy)
            .accessibilityIdentifier("workspace-update")
            .accessibilityLabel(updates.actionLabel(english: english))
            .accessibilityValue(updates.downloadProgress.map { "\(Int($0 * 100))%" } ?? "")
#if targetEnvironment(macCatalyst)
            .background {
                HoverPassThroughRegion(tracksToolbarItem: true, onHoverChange: buttonHoverChanged)
                UpdateNotesPopover(isPresented: $showingNotes, content: notesPanel(update))
            }
#else
            .onHover(perform: buttonHoverChanged)
            .popover(isPresented: $showingNotes, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { notesPanel(update).presentationBackground(.clear) }
#endif
            .onDisappear {
                hoverTask?.cancel()
                (showingNotes, isHoveringButton, isHoveringNotes, suppressNotesUntilExit) = (false, false, false, false)
            }
        }
    }

    private func buttonHoverChanged(_ inside: Bool) {
        isHoveringButton = inside && !store.settingsPresented
        if !isHoveringButton { suppressNotesUntilExit = false }
        updateNotesVisibility()
    }

    private func notesPanel(_ update: WeiBeiAvailableUpdate) -> some View {
        WeiBeiUpdateNotesPanel(update: update, error: updates.errorDescription, english: store.interfaceLanguage == .english)
            .environment(\.weiBeiTextScale, textScale)
            .preferredColorScheme(WeiBeiThemeRuntime.mode.isDark ? .dark : .light)
            .onHover {
                isHoveringNotes = $0
                updateNotesVisibility()
            }
            .onDisappear { isHoveringNotes = false }
    }

    private var statusBadge: some View {
        let size: CGFloat = isExpanded ? 20 : 24
        return ZStack {
            Circle().fill(badgeColor)
            if updates.status == .downloading, let progress = updates.downloadProgress {
                Circle().stroke(badgeInk.opacity(0.35), lineWidth: 1.6)
                    .overlay(Circle().trim(from: 0, to: CGFloat(min(max(progress, 0), 1)))
                        .stroke(badgeInk, style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).rotationEffect(.degrees(-90)))
                    .frame(width: 12, height: 12)
            } else if updates.isBusy {
                ProgressView().controlSize(.mini).tint(badgeInk).frame(width: 12, height: 12)
            } else {
                Image(systemName: updates.status == .ready ? "arrow.clockwise" : updates.status == .failed ? "arrow.trianglehead.clockwise" : "arrow.down.to.line")
                    .font(.system(size: isExpanded ? 10 : 11, weight: .semibold)).foregroundStyle(badgeInk)
            }
        }
        .frame(width: size, height: size)
    }

    private func updateNotesVisibility() {
        hoverTask?.cancel()
        let show = isHoveringButton || isHoveringNotes
        guard !show || (!suppressNotesUntilExit && !showingNotes) else { return }
        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(show ? 250 : 220))
            if !Task.isCancelled { showingNotes = show }
        }
    }
}

private struct WeiBeiUpdateButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var expanded, highlighted: Bool
    var accent: Color

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled, shape = Capsule()
        return configuration.label
            .background {
                shape.fill(pressed ? WeiBeiTheme.paperInset : highlighted || expanded ? WeiBeiTheme.paperRaised : .clear)
                if highlighted || pressed { shape.fill(accent.opacity(pressed ? 0.20 : 0.10)) }
            }
            .overlay { shape.strokeBorder(highlighted || pressed ? accent.opacity(pressed ? 0.75 : 0.55) : expanded ? WeiBeiTheme.hairline : .clear, lineWidth: 1) }
            .shadow(color: accent.opacity(highlighted && isEnabled ? 0.22 : 0), radius: 4, y: 2)
            .scaleEffect(pressed ? 0.92 : highlighted && isEnabled ? 1.04 : 1)
            .animation(WeiBeiMotion.press, value: pressed).animation(WeiBeiMotion.hover, value: highlighted)
    }
}

struct WeiBeiUpdateNotesPanel: View {
    let update: WeiBeiAvailableUpdate
    var error: String?
    var english = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("魏碑 \(update.version)").weiBeiText(15, weight: .semibold).foregroundStyle(WeiBeiTheme.ink)
                Spacer(minLength: 0)
                if let date = update.publishedDate {
                    Text(date, format: .dateTime.year().month().day()).weiBeiText(11).foregroundStyle(WeiBeiTheme.tertiaryInk)
                }
            }
            Rectangle().fill(WeiBeiTheme.hairline).frame(height: 0.5)
            if let error {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
                    Text(error).weiBeiText(12).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(WeiBeiTheme.accent).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(WeiBeiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 7))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if update.releaseNotesLines.isEmpty {
                        Text(english ? "Fetching release notes…" : "正在获取更新说明…").weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                    }
                    ForEach(Array(update.releaseNotesLines.enumerated()), id: \.offset) { index, line in
                        if WeiBeiAvailableUpdate.isHeading(line) {
                            Text(LocalizedStringKey(WeiBeiAvailableUpdate.displayText(line)))
                                .weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).padding(.top, index == 0 ? 0 : 9)
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("•").foregroundStyle(WeiBeiTheme.tertiaryInk)
                                Text(LocalizedStringKey(line)).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                            }
                            .weiBeiText(12).lineSpacing(4)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize).frame(height: min(contentHeight, 310))
        }
        .padding(18).frame(width: 360).weibeiFloatingPanel(cornerRadius: 12, shadowOpacity: 0.16)
        .environment(\.locale, Locale(identifier: english ? "en" : "zh_CN"))
    }
}

#if targetEnvironment(macCatalyst)
struct UpdateNotesPopover<Content: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let content: Content

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(content: AnyView(content), presented: isPresented) { isPresented = false }
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.stop() }

    final class Controller: UIViewController {
        private var content = AnyView(EmptyView())
        private var wantsPresentation = false, active = true
        private var onDismiss: (() -> Void)?
        private var host: CatalystTopBar.HostingView?
        private var contentItem: NSUIViewToolbarItem?
        private var presentation: NSObject?

        override func loadView() {
            view = UIView()
            (view.backgroundColor, view.isUserInteractionEnabled) = (.clear, false)
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            synchronize()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            synchronize()
        }
        func update(content: AnyView, presented: Bool, onDismiss: @escaping () -> Void) {
            (self.content, wantsPresentation, self.onDismiss) = (content, presented, onDismiss)
            host?.update(measuredContent(content))
            scheduleLayout()
        }
        func stop() {
            active = false
            dismissPresentation()
        }
        private func scheduleLayout() { DispatchQueue.main.async { [weak self] in self?.synchronize() } }

        private func synchronize() {
            guard active else { return }
            guard wantsPresentation else {
                dismissPresentation()
                return
            }
            guard let window = view.window else { return }
            let anchor: NSObject, rect: CGRect
            if let sourceItem = view.enclosingToolbarItem {
                (anchor, rect) = (sourceItem, view.convert(view.bounds, to: sourceItem.uiView))
            } else if let toolbar = window.windowScene?.titlebar?.toolbar {
                (anchor, rect) = (toolbar, view.convert(view.bounds, to: window))
            } else { return }
            if host == nil {
                let created = CatalystTopBar.HostingView(index: 0, content: measuredContent(content))
                (host, contentItem) = (created, NSUIViewToolbarItem(itemIdentifier: .init("weibei.update.notes"), uiView: created))
            }
            guard let host, let contentItem else { return }
            let size = host.sizeThatFits(UIView.layoutFittingExpandedSize), dark = WeiBeiThemeRuntime.mode.isDark
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
            if let presentation {
                CatalystDesktopWindow.shared.updateUpdateNotes(presentation, sourceRect: rect, size: size, dark: dark)
            } else {
                presentation = CatalystDesktopWindow.shared.presentUpdateNotes(
                    contentItem: contentItem, anchor: anchor, sourceRect: rect, size: size, dark: dark
                ) { [weak self] in
                    guard let self else { return }
                    (presentation, wantsPresentation) = (nil, false)
                    onDismiss?()
                }
            }
        }

        private func dismissPresentation() {
            if let previous = presentation {
                presentation = nil
                CatalystDesktopWindow.shared.dismissUpdateNotes(previous)
            }
            host?.tearDown()
            (contentItem, host) = (nil, nil)
        }
        private func measuredContent(_ content: AnyView) -> AnyView {
            AnyView(content.onGeometryChange(for: CGSize.self, of: \.size) { [weak self] _ in self?.scheduleLayout() })
        }
    }
}
#endif
