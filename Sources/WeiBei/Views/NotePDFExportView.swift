import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct NotePDFExportRequest: Identifiable {
    let itemID: String
    var id: String { itemID }
}

struct NotePDFExportMenuItem: View {
    @EnvironmentObject private var store: WorkspaceStore
    let itemID: String
    var body: some View { Button { store.notePDFExportRequest = NotePDFExportRequest(itemID: itemID) } label: { Label(store.ui("导出 PDF…", "Export PDF…"), systemImage: "square.and.arrow.up") } }
}

struct NotePDFExportView: View {
    private enum Section: CaseIterable { case style, page }
    private struct Rendered {
        let options: NotePDFOptions, file: ExportFile, document: PDFDocument
        let issues: [NotePDFRenderer.Issue]
    }
    private struct RenderRequest: Equatable { let options: NotePDFOptions, retry: Int }
    private struct UIState {
        var source: NotePDFSource?, rendered: Rendered?, section: Section = .style, showsLayoutOptions = false
        var showsFileExporter = false, renderError: String?, saveError = false, retry = 0
        var jump: NotePDFJump?
    }

    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    let request: NotePDFExportRequest
    private let defaultOptions: NotePDFOptions
    @State private var options: NotePDFOptions
    @State private var ui = UIState()

    init(request: NotePDFExportRequest, theme: WeiBeiAppearanceMode, textScale: CGFloat) {
        self.request = request
        let defaults = NotePDFOptions(theme: theme, textScale: textScale)
        (defaultOptions, _options) = (defaults, State(initialValue: defaults))
    }

    private var canSave: Bool { ui.rendered?.options == options && ui.renderError == nil }

    var body: some View {
        GeometryReader { geo in
            let header = VStack(alignment: .leading, spacing: 4) {
                Text(store.ui("导出 PDF", "Export PDF")).weiBeiText(18, weight: .semibold).accessibilityAddTraits(.isHeader)
                if let source = ui.source { Text(source.title).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1) }
            }
            let actions = HStack(spacing: 8) {
                Button(store.ui("取消", "Cancel")) { dismiss() }
                    .buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary)).keyboardShortcut(.cancelAction).accessibilityIdentifier("note-pdf-cancel")
                Button(store.ui("导出…", "Export…")) { ui.showsFileExporter = true }
                    .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary)).keyboardShortcut(.defaultAction).disabled(!canSave).accessibilityIdentifier("note-pdf-save")
            }.frame(maxWidth: .infinity, alignment: .trailing)
            if geo.size.width >= 600 {
                HStack(alignment: .top, spacing: 24) {
                    previewColumn
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        inspector.frame(maxHeight: .infinity, alignment: .top)
                        actions
                    }.frame(width: 248)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    previewColumn
                    inspector.frame(height: ui.showsLayoutOptions ? geo.size.height * 0.44 : nil)
                    actions
                }
            }
        }
        .padding(24).frame(minWidth: 440, idealWidth: 780, minHeight: 490, idealHeight: 640).foregroundStyle(WeiBeiTheme.ink)
        .background { if store.appearanceMode.isGlass { Rectangle().fill(.regularMaterial) } }
        .preferredColorScheme(store.appearanceMode.colorScheme).weiBeiFittedSheet()
        .task(id: RenderRequest(options: options, retry: ui.retry)) { await updatePreview(for: options) }
        .fileExporter(isPresented: $ui.showsFileExporter, document: ui.rendered?.file, contentType: .pdf,
                      defaultFilename: ui.source.map { store.safeFileStem($0.title) }) { result in
            if case .success = result { dismiss() }
            else if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError { ui.saveError = true }
        }
        .alert(store.ui("PDF 未能保存", "PDF Could Not Be Saved"), isPresented: $ui.saveError) {
            Button(store.ui("好", "OK"), role: .cancel) {}
        } message: { Text(store.ui("请重试，或选择其他保存位置。", "Try again or choose another save location.")) }
    }

    private var previewColumn: some View {
        VStack(spacing: 0) {
            ZStack {
                if let rendered = ui.rendered { NotePDFPreview(document: rendered.document, jump: ui.jump) }
                if let renderError = ui.renderError {
                    VStack(spacing: 10) {
                        Text(renderError).weiBeiText(13).multilineTextAlignment(.center).accessibilityIdentifier("note-pdf-render-error")
                        Button(store.ui("重试", "Try Again"), action: refreshPreview).buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary))
                    }.padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(12)
                } else if ui.rendered == nil { ProgressView(store.ui("正在排版…", "Preparing PDF…")).controlSize(.small) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Group {
                if let rendered = ui.rendered, ui.renderError == nil, canSave {
                    let count = rendered.document.pageCount
                    HStack(spacing: 12) {
                        Text(store.ui("\(count) 页", count == 1 ? "1 page" : "\(count) pages"))
                            .weiBeiText(12).monospacedDigit().foregroundStyle(WeiBeiTheme.secondaryInk).accessibilityIdentifier("note-pdf-page-count")
                        if !rendered.issues.isEmpty {
                            issueMenu(rendered.issues)
                            Button(action: refreshPreview) { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(WeiBeiIconButtonStyle(active: false, size: 24))
                                .accessibilityLabel(store.ui("重新读取笔记并更新预览", "Reload note and refresh preview"))
                                .help(store.ui("重新读取笔记并更新预览", "Reload note and refresh preview"))
                        }
                    }.padding(.horizontal, 8)
                } else if ui.rendered != nil, ui.renderError == nil {
                    ProgressView(store.ui("正在更新预览…", "Updating Preview…")).controlSize(.small).labelsHidden().accessibilityLabel(store.ui("正在更新预览", "Updating Preview"))
                } else { Color.clear.accessibilityHidden(true) }
            }.frame(height: 28)
        }.background(WeiBeiTheme.paperInset.opacity(0.48)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func refreshPreview() {
        ui.source = nil
        ui.rendered = nil
        ui.jump = nil
        ui.retry += 1
    }

    private func issueMenu(_ issues: [NotePDFRenderer.Issue]) -> some View {
        let grouped = Dictionary(grouping: issues, by: { $0 })
        return Menu {
            ForEach(grouped.keys.sorted { ($0.page, $0.kind.rawValue) < ($1.page, $1.kind.rawValue) }, id: \.self) { issue in
                let count = grouped[issue]?.count ?? 1
                let page = issue.page + 1
                let label = switch issue.kind {
                case .image: store.ui("图片未找到", "Missing image")
                case .diagram: store.ui("图示渲染失败", "Diagram failed to render")
                case .math: store.ui("公式渲染失败", "Formula failed to render")
                case .tallRow: store.ui("表格行高超过一页，请检查分页", "Tall table row. Check the page break")
                case .table: store.ui("宽表格，建议横向或更大纸张", "Wide table. Try landscape or larger paper")
                }
                let detail = label + (count > 1 ? " × \(count)" : "")
                Button(store.ui("第 \(page) 页 · \(detail)", "Page \(page) · \(detail)")) {
                    ui.jump = NotePDFJump(page: issue.page)
                }
            }
        } label: {
            let missing = issues.filter { $0.kind == .image }.count
            let title = missing == issues.count
                ? store.ui("缺少 \(missing) 张图片", "\(missing) missing image\(missing == 1 ? "" : "s")")
                : store.ui("\(issues.count) 处需核对", "\(issues.count) items to review")
            Label(title, systemImage: "exclamationmark.triangle").weiBeiText(12).foregroundStyle(WeiBeiTheme.accent)
        }
        .fixedSize().accessibilityIdentifier("note-pdf-issues")
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(options == defaultOptions ? store.ui("沿用笔记样式", "From Note") : store.ui("版式已调整", "Custom Layout")).weiBeiText(13, weight: .medium)
                Spacer(minLength: 0)
                Button { ui.showsLayoutOptions.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(store.ui("调整版式", "Customize"))
                        Image(systemName: ui.showsLayoutOptions ? "chevron.up" : "chevron.down").weiBeiText(9, weight: .semibold).accessibilityHidden(true)
                    }
                }
                .buttonStyle(WeiBeiTextActionButtonStyle(fontSize: 12, height: 28, neutralHoverWhenInactive: true))
                .accessibilityValue(ui.showsLayoutOptions ? store.ui("已展开", "Expanded") : store.ui("已收起", "Collapsed"))
                .accessibilityIdentifier("note-pdf-adjust-layout")
            }
            if ui.showsLayoutOptions {
                VStack(alignment: .leading, spacing: 14) {
                    segments(store.ui("导出设置", "Export Settings"), selection: $ui.section, choices: Section.allCases) { $0 == .style ? store.ui("样式", "Style") : store.ui("页面", "Page") }
                    ScrollView { if ui.section == .style { styleOptions } else { pageOptions } }.scrollBounceBehavior(.basedOnSize)
                }
            } else {
                let numbers = options.folio == .hidden ? store.ui("无页码", "No Page Numbers") : store.ui("含页码", "Page Numbers")
                Text("\(options.paper.rawValue) \(orientationLabel(options.landscape)) · \(numbers)")
                    .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).accessibilityIdentifier("note-pdf-layout-summary")
            }
        }
    }

    private var styleOptions: some View {
        let themes = (defaultOptions.theme.isGlass ? [defaultOptions.theme] : []) + [.paper, .xuan, .inkstone, .stele]
        return VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.ui("主题", "Theme")).weiBeiText(12, weight: .semibold)
                    HStack(spacing: 5) {
                        ForEach(themes, id: \.self) { theme in
                            let name = themeSwatchTitle(theme)
                            let fullName = theme.label(language: store.interfaceLanguage) + " · " + name
                            let selected = options.theme == theme
                            Button { options.theme = theme } label: {
                                VStack(spacing: 3) {
                                    Text(store.ui("山", "Aa")).font(.system(size: 16, design: .serif))
                                        .foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.ink(for: theme)))
                                        .frame(maxWidth: .infinity).frame(height: 28)
                                        .background(Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: theme)), in: RoundedRectangle(cornerRadius: 5))
                                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? WeiBeiTheme.accent : WeiBeiTheme.hairline, lineWidth: selected ? 2 : 0.6) }
                                    Text(name).weiBeiText(10).lineLimit(1).minimumScaleFactor(0.7)
                                }
                            }.buttonStyle(.plain).help(fullName).accessibilityIdentifier("note-pdf-theme-" + theme.rawValue).accessibilityLabel(fullName).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                choiceRow(store.ui("字体", "Font"), selection: $options.font, choices: NotePDFOptions.Font.allCases) { $0 == .note ? store.ui("沿用", "Note") : $0 == .sans ? store.ui("苹方", "Sans") : store.ui("宋体", "Songti") }
            }
            VStack(spacing: 12) {
                sliderRow(store.ui("字号", "Size"), value: $options.size, in: 7...32, step: 0.5, unit: " pt").accessibilityIdentifier("note-pdf-size")
                sliderRow(store.ui("行距", "Line Spacing"), value: $options.lineSpacing, in: 1...3, step: 0.05)
                sliderRow(store.ui("段距", "Paragraph Spacing"), value: $options.paragraphSpacing, in: 0...2, step: 0.05)
            }
        }
    }

    private func themeSwatchTitle(_ theme: WeiBeiAppearanceMode) -> String {
        switch theme {
        case .paper: store.ui("暖纸", "Warm paper")
        case .xuan: store.ui("宣纸", "Xuan paper")
        case .inkstone: store.ui("墨石", "Inkstone")
        case .stele: store.ui("碑面", "Stele")
        case .glassLight, .glassMist: store.ui("浅色玻璃", "Light glass")
        case .glassDark, .glassSlate: store.ui("深色玻璃", "Dark glass")
        }
    }

    private var pageOptions: some View {
        VStack(alignment: .leading, spacing: 17) {
            VStack(spacing: 5) {
                menuRow(store.ui("纸张", "Paper"), selection: $options.paper, choices: NotePDFOptions.Paper.allCases, label: \.rawValue)
                choiceRow(store.ui("方向", "Orientation"), selection: $options.landscape, choices: [false, true], label: orientationLabel)
                choiceRow(store.ui("页边距", "Margins"), selection: $options.margin, choices: [14, 20, 27]) { $0 == 14 ? store.ui("窄", "Narrow") : $0 == 27 ? store.ui("宽", "Wide") : store.ui("标准", "Standard") }
                choiceRow(store.ui("页码", "Page Numbers"), selection: $options.folio, choices: NotePDFOptions.Folio.allCases) { $0 == .right ? store.ui("右下", "Right") : $0 == .center ? store.ui("居中", "Center") : store.ui("隐藏", "Off") }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(store.ui("首页装饰", "First Page")).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.secondaryInk).accessibilityAddTraits(.isHeader)
                toggleRow(store.ui("魏碑标志", "WeiBei Mark"), isOn: $options.logo).accessibilityIdentifier("note-pdf-logo")
                toggleRow(store.ui("兰亭题图", "Orchid Pavilion Artwork"), isOn: $options.illustration)
            }
        }
    }

    private func orientationLabel(_ landscape: Bool) -> String { landscape ? store.ui("横向", "Landscape") : store.ui("纵向", "Portrait") }
    private func choiceRow<S: Hashable>(_ title: String, selection: Binding<S>, choices: [S], label: @escaping (S) -> String) -> some View {
        settingRow(title) { segments(title, selection: selection, choices: choices, height: 26, label: label).frame(width: 146) }
    }
    private func segments<S: Hashable>(_ title: String, selection: Binding<S>, choices: [S], height: CGFloat = 28, label: @escaping (S) -> String) -> some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { choice in
                let isSelected = selection.wrappedValue == choice
                Button { selection.wrappedValue = choice } label: { Text(label(choice)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                    .buttonStyle(WeiBeiTextActionButtonStyle(active: isSelected, fontSize: 12, height: height, horizontalPadding: 4,
                                                             neutralHoverWhenInactive: true, idleOpacity: 0, cornerRadius: height / 2))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                        guard let i = choices.firstIndex(of: selection.wrappedValue) else { return .ignored }
                        let next = i + (press.key == .leftArrow ? -1 : 1)
                        if choices.indices.contains(next) { selection.wrappedValue = choices[next] }
                        return .handled
                    }
            }
        }.padding(2).background { WeiBeiToolbarGroupBackground() }.accessibilityElement(children: .contain).accessibilityLabel(Text(title))
    }
    private func menuRow<S: Hashable>(_ title: String, selection: Binding<S>, choices: [S], label: @escaping (S) -> String) -> some View {
        let current = label(selection.wrappedValue)
        return settingRow(title) {
            WeiBeiCompactMenu(title: current) { Picker(title, selection: selection) { ForEach(choices, id: \.self) { Text(label($0)).tag($0) } }.pickerStyle(.inline) }
                .accessibilityLabel(title).accessibilityValue(current)
        }
    }
    private func sliderRow(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, unit: String = "") -> some View {
        let display = value.wrappedValue.formatted(.number.precision(.fractionLength(0...2))) + unit
        return VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).weiBeiText(13)
                Spacer(minLength: 8)
                Text(display).weiBeiText(12).monospacedDigit().foregroundStyle(WeiBeiTheme.secondaryInk)
            }.accessibilityHidden(true)
            NotePDFSlider(value: value, range: range, step: step, label: title, display: display)
        }
    }
    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        settingRow(title) { Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(WeiBeiTheme.accent) }
    }
    private func settingRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(title).weiBeiText(13).accessibilityHidden(true)
            Spacer(minLength: 8)
            control()
        }.frame(minHeight: WeiBeiMetric.inputHeight)
    }

    private func updatePreview(for current: NotePDFOptions) async {
        ui.renderError = nil
        do {
            let note: NotePDFSource
            if let source = ui.source {
                note = source
                try await Task.sleep(for: .milliseconds(160))
            } else {
                note = try await store.notePDFSource(itemID: request.itemID)
                try Task.checkCancellation()
                ui.source = note
            }
            let result = try await NotePDFRenderer().render(note, options: current, language: store.interfaceLanguage)
            try Task.checkCancellation()
            guard let doc = PDFDocument(data: result.data), doc.pageCount > 0 else { throw NotePDFRenderer.Failure.page }
            ui.jump = nil
            ui.rendered = Rendered(options: current, file: ExportFile(data: result.data), document: doc, issues: result.issues)
        } catch {
            guard !Task.isCancelled else { return }
            ui.renderError = ui.source == nil
                ? store.ui("读取笔记失败。请确认笔记文件可用。", "Could not read the note. Check that its file is available.")
                : store.ui("无法生成 PDF 预览。", "Could not prepare the PDF preview.")
        }
    }
}

private struct NotePDFSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>, step: Double, label: String, display: String
    @FocusState private var focused: Bool
    private let thumbSize: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound, travel = max(1, geo.size.width - thumbSize), offset = travel * (value - range.lowerBound) / span
            ZStack(alignment: .leading) {
                Capsule().fill(WeiBeiTheme.ink.opacity(0.14)).frame(height: 4).padding(.horizontal, thumbSize / 2)
                Capsule().fill(WeiBeiTheme.secondaryInk.opacity(0.72)).frame(width: offset, height: 4).padding(.leading, thumbSize / 2)
                Circle().fill(.background).overlay(Circle().fill(WeiBeiTheme.paperRaised)).overlay(Circle().strokeBorder(WeiBeiTheme.ink.opacity(0.22), lineWidth: 1))
                    .shadow(color: .black.opacity(0.10), radius: 2, y: 1).frame(width: thumbSize, height: thumbSize).offset(x: offset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                focused = true
                setValue(range.lowerBound + (drag.location.x - thumbSize / 2) / travel * span)
            })
        }
        .frame(height: 24).focusable().focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            setValue(value + (press.key == .rightArrow ? step : -step))
            return .handled
        }
        .accessibilityRepresentation { Slider(value: $value, in: range, step: step) { Text(label) }.accessibilityValue(Text(display)) }
    }

    private func setValue(_ target: Double) { value = min(range.upperBound, max(range.lowerBound, range.lowerBound + ((target - range.lowerBound) / step).rounded() * step)) }
}

private struct ExportFile: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct NotePDFJump { let id = UUID(), page: Int }

private struct NotePDFPreview: ReaderPlatformRepresentable {
    typealias Coordinator = Void
    let document: PDFDocument
    let jump: NotePDFJump?
    func makePlatformView(context: Context) -> NotePDFPageView {
        let view = NotePDFPageView()
        (view.displayMode, view.displaysPageBreaks, view.backgroundColor) = (.singlePageContinuous, true, .clear)
        return view
    }
    func updatePlatformView(_ view: NotePDFPageView, context: Context) {
        if view.document !== document {
            let index = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
            view.document = document
            view.fitPage(reset: true)
            if index > 0, let page = document.page(at: min(index, document.pageCount - 1)) { view.go(to: page) }
        }
        if let jump, view.lastJump != jump.id, let page = document.page(at: jump.page) {
            view.lastJump = jump.id
            view.go(to: page)
        }
    }
}

private final class NotePDFPageView: PDFView {
    var lastJump: UUID?
    private var lastFit: CGFloat?
#if targetEnvironment(macCatalyst)
    override func layoutSubviews() {
        super.layoutSubviews()
        fitPage()
    }
#else
    override func layout() {
        super.layout()
        fitPage()
    }
#endif
    func fitPage(reset: Bool = false) {
        guard let size = document?.page(at: 0)?.bounds(for: .cropBox).size else { return }
        let gutter = min(10, min(bounds.width, bounds.height) / 10)
        let fit = min((bounds.width - 2 * gutter) / size.width, (bounds.height - 2 * gutter) / size.height)
        guard fit.isFinite, fit > 0, reset || fit != lastFit else { return }
        (lastFit, minScaleFactor, maxScaleFactor, scaleFactor) = (fit, min(minScaleFactor, fit), max(maxScaleFactor, fit), fit)
    }
}
