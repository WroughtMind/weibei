import AppKit
import SwiftUI
import WeiBeiCore

struct EmptyWorkspaceLauncherView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @EnvironmentObject private var libraryDrawer: LibraryDrawerState
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    @AppStorage("weibei.libraryPlacementConfirmed") private var libraryPlacementConfirmed = false
    @State private var selectedInspirationID: String?
    @State private var appearanceEpoch = 0

    private var requiresLibraryPlacement: Bool {
        store.needsInitialLibrarySetup || store.launcherLibraryFailure != nil || (!libraryPlacementConfirmed && store.courses.isEmpty && store.importedItems.isEmpty)
    }

    var body: some View {
        let mode = store.appearanceMode
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            GeometryReader { geometry in
                let drawerW = libraryDrawer.isOpen ? WeiBeiMetric.courseDrawerWidth : 0
                let size = CGSize(width: max(1, geometry.size.width - drawerW), height: geometry.size.height)
                let compact = size.height < 680, hPad: CGFloat = compact ? 24 : 52, centerX = drawerW + size.width / 2
                let current = inspiration(at: timeline.date)
                ZStack {
                    if !mode.isGlass {
                        EmptyWorkspacePaperField(mode: mode, compact: compact)
                            .frame(height: geometry.size.height + WeiBeiMetric.topBarHeight * textScale)
                            .offset(y: -WeiBeiMetric.topBarHeight * textScale)
                    }
                    if store.showDailyInspiration && store.inspirationAsWatermark {
                        EmptyWorkspaceInspirationBlock(inspiration: current, mode: mode, compact: compact, watermark: true) { advanceInspiration(from: current.id) }
                            .frame(width: min(720, size.width - hPad * 2))
                            .position(x: centerX, y: geometry.size.height * (requiresLibraryPlacement ? 0.84 : 0.64))
                    }
                    workspaceContent(at: timeline.date, inspiration: current, size: size, compact: compact, hPad: hPad, mode: mode)
                        .frame(width: size.width, height: size.height).position(x: centerX, y: size.height / 2)
                }
                .id("\(mode.rawValue)-\(appearanceEpoch)")
            }
        }
        .background(mode.isGlass ? Color.clear : Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: mode)))
        .onChange(of: store.appearanceMode) { _, _ in appearanceEpoch &+= 1 }
        .accessibilityElement(children: .contain).accessibilityIdentifier("empty-workspace-launcher")
    }

    private func workspaceContent(at date: Date, inspiration: EmptyWorkspaceInspiration, size: CGSize, compact: Bool, hPad: CGFloat, mode: WeiBeiAppearanceMode) -> some View {
        let contentW = max(1, min(820, size.width - hPad * 2)), entryW = min(116, max(76, (size.width - hPad * 2 - 2) / 3))
        let slotH: CGFloat = compact ? 176 : 210, showsBlock = store.showDailyInspiration && !store.inspirationAsWatermark
        let entryH = ((compact ? 84 : 98) + (requiresLibraryPlacement ? (compact ? 188 : 178) : 0)) * textScale
        let clampY: (CGFloat, CGFloat, CGFloat) -> CGFloat = { min(max(size.height * $0, $2 + $1 / 2), size.height - $2 - $1 / 2) }
        let entryY = clampY(showsBlock ? 0.402 : 0.5, entryH, compact ? 14 : 20), edgeInset: CGFloat = compact ? 12 : 18
        let inspY = min(max(clampY(0.66, slotH, edgeInset), entryY + entryH / 2 + (compact ? 12 : 20) + slotH / 2), size.height - edgeInset - slotH / 2)
        let entries: [(title: String, label: String, id: String, action: () -> Void)] = [
            ("READ", store.ui("打开文稿", "Open document"), "empty-workspace-entry-doc", store.toggleReader),
            ("CHAT", store.ui("打开对话", "Open chat"), "empty-workspace-entry-chat", store.toggleAgent),
            ("NOTE", store.ui("打开笔记", "Open notes"), "empty-workspace-entry-notes", store.toggleNotes),
        ]
        return ZStack {
            VStack(spacing: (showsBlock ? (compact ? 18 : 26) : (compact ? 16 : 29)) * textScale) {
                Text(EmptyWorkspaceDayPeriod.current(at: date).greeting(language: store.interfaceLanguage))
                    .weiBeiBrandFont(language: store.interfaceLanguage, size: compact ? 23 : 25.5, weight: .regular)
                    .tracking(store.interfaceLanguage == .chinese ? 1.3 : 0.55)
                    .foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.secondaryInk(for: mode)).opacity(0.92))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("empty-workspace-greeting")
                HStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Rectangle().fill(WeiBeiTheme.hairline.opacity(0.78)).frame(width: 1, height: 18 * textScale).accessibilityHidden(true) }
                        EmptyWorkspaceEntryButton(title: entry.title, label: entry.label, id: entry.id, width: entryW) {
                            if store.courseLibraryRootURL != nil, !store.libraryLocationBusy { libraryPlacementConfirmed = true }
                            entry.action()
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false).accessibilityElement(children: .contain)
                if !requiresLibraryPlacement && store.courses.isEmpty {
                    SampleCourseButton(store: store).buttonStyle(.plain)
                        .weiBeiText(13, weight: .medium).foregroundStyle(WeiBeiTheme.accent)
                }
                if store.canContinueLastWork && !requiresLibraryPlacement {
                    Button { store.continueLastWork() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise")
                            Text(store.ui("继续上次", "Continue where you left off")).fixedSize()
                            Text(store.lastWorkSummary).lineLimit(1).truncationMode(.middle).foregroundStyle(WeiBeiTheme.secondaryInk)
                        }
                    }
                    .buttonStyle(.plain).weiBeiText(12).foregroundStyle(WeiBeiTheme.ink).padding(.top, 8)
                    .accessibilityIdentifier("resume-last-work")
                }
                if requiresLibraryPlacement { LibraryPlacementNoticeCard() }
            }
            .frame(width: contentW).position(x: size.width / 2, y: entryY)
            if showsBlock {
                ZStack {
                    EmptyWorkspaceInspirationBlock(inspiration: inspiration, mode: mode, compact: compact, watermark: false) { advanceInspiration(from: inspiration.id) }
                        .id(inspiration.id)
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.animation(WeiBeiMotion.visibility(true)),
                                                                          removal: .opacity.animation(WeiBeiMotion.visibility(false))))
                }
                .weiBeiFadeWhenReducingMotion(inspiration.id).frame(width: min(660, contentW), height: slotH).position(x: size.width / 2, y: inspY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inspiration(at date: Date) -> EmptyWorkspaceInspiration {
        let base = EmptyWorkspaceInspirationCatalog.item(for: date)
        return selectedInspirationID.flatMap { id in EmptyWorkspaceInspirationCatalog.rotationItems.first { $0.id == id } } ?? base
    }

    private func advanceInspiration(from currentID: String) {
        guard !EmptyWorkspaceInspirationCatalog.rotationItems.isEmpty else { return }
        var gen = SystemRandomNumberGenerator()
        selectedInspirationID = EmptyWorkspaceInspirationCatalog.randomItem(excludingID: currentID, using: &gen).id
    }
}

struct EmptyWorkspacePaperField: View {
    let mode: WeiBeiAppearanceMode
    let compact: Bool
    var body: some View {
        let paper = Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: mode))
        let raised = Color(weiBeiNativeColor: WeiBeiNativePalette.paperRaised(for: mode))
        let ink = Color(weiBeiNativeColor: WeiBeiNativePalette.ink(for: mode))
        ZStack {
            paper
            RadialGradient(colors: [raised.opacity(mode.isDark ? 0.45 : 0.72), paper.opacity(0)], center: UnitPoint(x: 0.5, y: 0.42), startRadius: 8, endRadius: compact ? 330 : 520)
            LinearGradient(colors: [ink.opacity(mode.isDark ? 0.04 : 0.025), .clear, ink.opacity(mode.isDark ? 0.03 : 0.018)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct EmptyWorkspaceEntryButton: View {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    let title, label, id: String
    let width: CGFloat
    let action: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        let active = focused || hovering
        Button(action: action) {
            VStack(spacing: 2 * textScale) {
                Text(title).weiBeiEnglishBrandFont(size: 22, weight: .semibold).tracking((active ? 3.5 : 2.2) * textScale)
                    .foregroundStyle(active ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk.opacity(0.88))
                    .offset(y: active && !reduceMotion ? -2.5 * textScale : 0)
                ZStack {
                    Rectangle().fill(WeiBeiTheme.hairline.opacity(0.52)).frame(width: (active ? 42 : 14) * textScale, height: 1)
                    Rectangle().fill(WeiBeiTheme.ink.opacity(focused ? 0.64 : hovering ? 0.42 : 0)).frame(width: (active ? 32 : 0) * textScale, height: 1)
                }
                .frame(height: 4 * textScale).opacity(active ? 1 : 0.72)
            }
            .frame(width: width * textScale, height: 52 * textScale).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focused($focused).background { HoverPassThroughRegion { hovering = $0 } }
        .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hovering).animation(reduceMotion ? nil : WeiBeiMotion.hover, value: focused)
        .accessibilityLabel(Text(label)).accessibilityIdentifier(id).help(label)
    }
}

private struct EmptyWorkspaceInspirationBlock: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let inspiration: EmptyWorkspaceInspiration
    let mode: WeiBeiAppearanceMode
    let compact, watermark: Bool
    let onAdvance: () -> Void
    @State private var hovering = false

    private var watermarkInk: Color {
        let base: CGFloat = mode.isDark ? 0.08 : 0.055
        return Color(weiBeiNativeColor: WeiBeiNativePalette.ink(for: mode)).opacity(hovering ? min(base * 1.7, 0.16) : base)
    }

    var body: some View {
        let button = Button(action: onAdvance) {
            content.frame(maxWidth: .infinity, maxHeight: watermark ? (compact ? 180 : 230) : nil).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(watermark ? inspiration.text : "\(inspiration.text)，\(inspiration.credit)"))
        .accessibilityHint(Text(store.ui("随机换一句", "Show another line"))).accessibilityIdentifier("empty-workspace-inspiration-next")
        if watermark {
            button.id(inspiration.id).animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hovering).onHover { hovering = $0 }
        } else {
            VStack { button }.frame(maxWidth: compact ? 560 : 660).accessibilityElement(children: .contain)
                .accessibilityIdentifier("empty-workspace-inspiration-\(inspiration.id)")
        }
    }

    @ViewBuilder
    private var content: some View {
        if case .calligraphy(let assetName) = inspiration.presentation, let image = EmptyWorkspaceCalligraphyResource.image(named: assetName) {
            let rendered = Image(weiBeiNativeImage: image).renderingMode(.template).resizable().scaledToFit()
            if watermark { rendered.foregroundStyle(watermarkInk).padding(.horizontal, compact ? 24 : 40) }
            else {
                rendered.foregroundStyle(WeiBeiTheme.ink.opacity(0.88))
                    .frame(maxWidth: compact ? 390 : 500, maxHeight: compact ? 54 : 72).padding(.vertical, compact ? 1 : 2)
                    .accessibilityLabel(Text(inspiration.text))
            }
        } else if watermark {
            Text(inspiration.text).weiBeiText(compact ? 40 : 50, weight: .regular, design: .serif)
                .foregroundStyle(watermarkInk).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.55)
        } else if case .formula = inspiration.presentation {
            formulaText(size: compact ? 24 : 30).foregroundStyle(WeiBeiTheme.ink.opacity(0.90))
                .multilineTextAlignment(.center).lineLimit(1).minimumScaleFactor(0.78).accessibilityLabel(Text(inspiration.text))
        } else {
            let size: CGFloat = if case .quotation = inspiration.presentation { compact ? 21 : 26 } else { compact ? 24 : 30 }
            Text(inspiration.text).weiBeiText(size, weight: .regular, design: .serif).foregroundStyle(WeiBeiTheme.ink.opacity(0.90))
                .multilineTextAlignment(.center).lineLimit(compact ? 3 : 2).minimumScaleFactor(compact ? 0.72 : 0.78).accessibilityLabel(Text(inspiration.text))
        }
    }

    private func formulaText(size: CGFloat) -> Text {
        let base = Font.system(size: size, weight: .regular, design: .serif), script = Font.system(size: size * 0.58, weight: .regular, design: .serif), sup = size * 0.34
        return switch inspiration.id {
        case "euler-formula": Text("e").font(base) + Text("ix").font(script).baselineOffset(sup) + Text(" = cos x + i sin x").font(base)
        case "einstein-rest-energy": Text("E").font(base) + Text("0").font(script).baselineOffset(-size * 0.16) + Text(" = mc").font(base) + Text("2").font(script).baselineOffset(sup)
        case "cobb-douglas-production": Text("P = bL").font(base) + Text("k").font(script).baselineOffset(sup) + Text("C").font(base) + Text("1 − k").font(script).baselineOffset(sup)
        default: Text(inspiration.text).font(base)
        }
    }
}

enum EmptyWorkspaceCalligraphyResource {
    static func image(named name: String) -> WeiBeiPlatformImage? {
        guard let url = ["Inspiration/Calligraphy", "Calligraphy", nil].lazy.compactMap({
            WeiBeiResources.bundle.url(forResource: name, withExtension: "png", subdirectory: $0)
        }).first else { return nil }
#if targetEnvironment(macCatalyst)
        return WeiBeiPlatformImage(contentsOfFile: url.path)
#else
        return WeiBeiPlatformImage(contentsOf: url)
#endif
    }
}

private struct LibraryPlacementNoticeCard: View {
    @EnvironmentObject private var store: WorkspaceStore
    @AppStorage("weibei.libraryPlacementConfirmed") private var confirmed = false
    @State private var showingError = false

    var body: some View {
        let hasRoot = store.courseLibraryRootURL != nil, path = store.courseLibraryRootPath ?? CourseLibraryLayout.defaultRootURL().path
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let state: (message: String, title: String, id: String?, action: () -> Void) = hasRoot
            ? (store.ui("课程资料库已安放在这里，之后随时可以更换位置。", "Your library is ready here. You can change its location later."),
               store.ui("就用这里", "Use This Folder"), "library-placement-confirm", { confirmed = true })
            : store.needsInitialLibrarySetup
                ? (store.ui("资料库尚未建立。可以重试，或选择其他位置。", "Your library has not been created. Retry or choose another location."),
                   store.ui("重试建立", "Retry Creation"), "library-placement-retry", { store.retryBootstrapDefaultLibrary() })
                : (store.ui("原资料库暂时无法访问，请重新连接。", "Your existing library is unavailable. Reconnect it to continue."),
                   store.ui("重新连接", "Reconnect"), nil, { _ = store.restoreCourseProjectRoots() })
        VStack(spacing: 9) {
            Text(store.libraryPlacementInFlight ? store.ui("正在确认资料库位置…", "Checking the library location…") : state.message)
                .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                Image(systemName: "folder").weiBeiText(11, weight: .medium).foregroundStyle(WeiBeiTheme.tertiaryInk)
                Text(path).weiBeiText(11, weight: .medium).foregroundStyle(WeiBeiTheme.ink).lineLimit(1).truncationMode(.middle).help(path)
                if !store.libraryPlacementInFlight, let failure = store.launcherLibraryFailure {
                    Button(store.ui("查看原因", "Details")) { showingError = true }
                        .buttonStyle(.plain).weiBeiText(11).foregroundStyle(WeiBeiTheme.accent)
                        .popover(isPresented: $showingError) {
                            ScrollView {
                                Text(failure).weiBeiText(13).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(16).frame(width: 320, height: 152)
                        }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7).frame(maxWidth: .infinity)
            .weibeiEtchedBackground(fill: WeiBeiTheme.paperInset.opacity(0.32), stroke: WeiBeiTheme.hairline.opacity(0.45), cornerRadius: 8).clipShape(shape)
            if store.libraryLocationBusy {
                ProgressView().progressViewStyle(.linear)
            } else {
                HStack(spacing: 10) {
                    if hasRoot || store.needsInitialLibrarySetup {
                        Button(store.ui("换个位置…", "Choose Another Location…")) { Task { if await LibraryPlacementPicker.choose(for: store) { confirmed = true } } }
                            .buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary)).accessibilityIdentifier("library-placement-choose")
                    }
                    Button(state.title, action: state.action).buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary)).accessibilityIdentifier(state.id ?? "")
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13).frame(maxWidth: 470)
        .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.55), stroke: WeiBeiTheme.hairline.opacity(0.5), cornerRadius: 8).clipShape(shape)
        .shadow(color: WeiBeiTheme.ink.opacity(0.06), radius: 2, y: 1).shadow(color: WeiBeiTheme.ink.opacity(0.05), radius: 10, y: 3)
        .padding(.top, 10).accessibilityElement(children: .contain).accessibilityIdentifier("library-placement-notice")
    }
}

@MainActor
enum LibraryPlacementPicker {
    static func selectLocation(for store: WorkspaceStore) async -> URL? {
        guard !store.libraryLocationBusy else { return nil }
        store.libraryLocationPickerPresented = true
        defer { store.libraryLocationPickerPresented = false }
#if targetEnvironment(macCatalyst)
        return await WorkspaceFileDialog.pick(title: store.ui("选择资料库位置", "Choose Library Location"), types: [.folder], multiple: false).first
#else
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories, panel.allowsMultipleSelection) = (false, true, true, false)
        panel.prompt = store.ui("选择", "Choose")
        return panel.runModal() == .OK ? panel.url : nil
#endif
    }

    static func choose(for store: WorkspaceStore) async -> Bool {
        guard let url = await selectLocation(for: store) else { return false }
        do {
            try await store.placeLibrary(at: url.standardizedFileURL)
            UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
            return true
        } catch {
            store.recordCourseLibraryUIFailure(error, operation: "place_library", path: url)
            if store.needsInitialLibrarySetup {
                store.showImportantOperationError(.defaultLibraryBootstrapFailed, message: store.librarySetupFailureMessage(error))
            } else {
                let reason = (error as? CourseProjectRootError)?.userFacingDescription(language: store.interfaceLanguage) ?? error.localizedDescription
                store.showImportantOperationError(store.ui("资料库位置未能确认。原因：\(reason)", "The library location could not be confirmed. Reason: \(reason)"))
            }
            return false
        }
    }
}

struct SampleCourseButton: View {
    let store: WorkspaceStore
    @State private var opening = false
    @AppStorage("weibei.libraryPlacementConfirmed") private var placementConfirmed = false

    var body: some View {
        Button(store.registeredSampleCourse == nil ? store.ui("体验 3 分钟示例课", "Try a 3-minute sample course") : store.ui("继续示例课", "Open sample course")) {
            opening = true
            Task {
                defer { opening = false }
                do {
                    try await store.openSampleCourse()
                    placementConfirmed = true
                } catch is CancellationError {} catch { store.showImportantOperationError(error.localizedDescription) }
            }
        }
        .disabled(opening || store.libraryLocationBusy)
        .accessibilityIdentifier("open-sample-course")
    }
}
