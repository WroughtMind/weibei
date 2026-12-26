import UIKit
import MarkdownView
import MarkdownParser
import Litext
import WeiBeiCore

extension MarkdownTheme {
    static func weiBei(fontSize: CGFloat, appearance: WeiBeiAppearanceMode) -> Self {
        var t = Self()
        t.align(to: fontSize)
        let p = WeiBeiNativePalette.self, ink = p.ink(for: appearance)
        (t.colors.body, t.colors.code, t.colors.emphasis) = (ink, ink, ink)
        (t.colors.codeBackground, t.colors.highlight, t.colors.selectionBackground) =
            (p.codePaper(for: appearance), p.accent(for: appearance), p.selectionFill(for: appearance))
        (t.spacings.paragraph, t.spacings.headingBefore) = ((fontSize * 0.72).rounded(), (fontSize * 0.66).rounded())
        (t.table.headerBackgroundColor, t.table.cellBackgroundColor, t.table.stripeCellBackgroundColor, t.table.borderColor, t.table.cornerRadius) =
            (p.paperInset(for: appearance), .clear, p.paperRaised(for: appearance).withAlphaComponent(0.35), p.hairline(for: appearance), 6)
        return t
    }
}

@MainActor
enum SourceCitationPresentation {
    static func url(from value: Any?) -> URL? {
        let u = value as? URL ?? (value as? String).flatMap(URL.init(string:))
        return u?.scheme == "weibei-source" || u?.scheme == "weibei-source-group" ? u : nil
    }
    static func apply(to view: UIView, fontSize: CGFloat) {
        let font = UIFont.systemFont(ofSize: fontSize * 0.85, weight: .medium), offset = fontSize * 0.16, color = WeiBeiNativePalette.secondaryInk()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .baselineOffset: offset, .foregroundColor: color]
        view.walk { v in
            guard let label = v as? TextLabelView, label.attributedText.length > 0 else { return }
            let orig = label.attributedText
            var text: NSMutableAttributedString?
            orig.enumerateAttribute(.link, in: NSRange(location: 0, length: orig.length)) { value, range, _ in
                guard url(from: value) != nil else { return }
                let cur = orig.attributes(at: range.location, effectiveRange: nil)
                guard (cur[.font] as? UIFont)?.isEqual(font) != true || (cur[.foregroundColor] as? UIColor)?.isEqual(color) != true || cur[.baselineOffset] as? CGFloat != offset else { return }
                text = text ?? NSMutableAttributedString(attributedString: orig)
                text?.addAttributes(attrs, range: range)
            }
            if let text { label.attributedText = text }
        }
    }
}

@MainActor
final class SourceCitationTooltips: NSObject, UIToolTipInteractionDelegate {
    private let container: () -> UIView?, titles: () -> [String: String]
    init(view: UIView, container: @escaping () -> UIView?, titles: @escaping () -> [String: String]) {
        (self.container, self.titles) = (container, titles)
        super.init()
        let interaction = UIToolTipInteraction()
        interaction.delegate = self
        view.addInteraction(interaction)
    }
    func toolTipInteraction(_ interaction: UIToolTipInteraction, configurationAt point: CGPoint) -> UIToolTipConfiguration? {
        let map = titles()
        guard !map.isEmpty, let root = container(), let owner = interaction.view else { return nil }
        return root.firstViewResult(skippingHidden: true) { view in
            if let label = view as? TextLabelView {
                for run in label.layoutRuns(matching: .link) {
                    guard let u = SourceCitationPresentation.url(from: run.attributes[.link]), let title = map[u.absoluteString] else { continue }
                    let rect = label.convert(CGRect(x: run.rect.minX, y: label.bounds.height - run.rect.maxY, width: run.rect.width, height: run.rect.height), to: owner)
                    if rect.contains(point) { return UIToolTipConfiguration(toolTip: title, in: rect) }
                }
            }
            return nil
        }
    }
}

@MainActor
final class PreparedBlock {
    enum Kind { case markdown, card(String), diagram(String), workspaceAttachment(String) }
    let id: String, messageID: String, node: MarkdownBlockNode, content: MarkdownContent, kind: Kind
    var width: CGFloat = 0, height: CGFloat = 32, draft = "", collapsed = false, containsMath = false
    var horizontalOffsets: [CGFloat] = [], attachmentSelections: [NSRange?] = []
    weak var renderedView: BlockView?
    var preparedText: NSAttributedString?, preparedLayout: TextLabel.Layout?
    var citationTitles: [String: String] = [:], imageSources: Set<String> = []

    init(id: String, messageID: String, node: MarkdownBlockNode, content: MarkdownContent, fixtureCard: Bool) {
        (self.id, self.messageID, self.node, self.content) = (id, messageID, node, content)
        if case let .paragraph(inlines) = node, inlines.count == 1, case let .image(s, _) = inlines[0], s.hasPrefix("weibei-visualization:") {
            kind = .workspaceAttachment(String(s.dropFirst("weibei-visualization:".count)).removingPercentEncoding ?? s)
        } else if case let .codeBlock(lang, src) = node, lang == "genui", fixtureCard { kind = .card(src) }
        else if case let .codeBlock(lang, src) = node, lang == "mermaid" { kind = .diagram(src) }
        else { kind = .markdown }
    }
}

@MainActor
final class ContentStore {
    var theme: MarkdownTheme = .weiBei(fontSize: 16, appearance: .paper), images = LabImages.shared, peakViewCount = 0
    private var views: [String: BlockView] = [:], recent: [String] = [], mathCache: [String: RenderedTextContent] = [:], generation = 0
    var changed: ((PreparedBlock) -> Void)?, interaction: ((BlockView) -> Void)?, openLink: ((URL, String) -> Void)?, saveNote: ((String) -> Void)?
    var workspaceAttachment: ((PreparedBlock, String, @escaping (CGFloat) -> Void) -> UIView)?
    private(set) var themeRevision = 0, parseCount = 0, renderedCount = 0, measureCount = 0, preparationMS: [String: Double] = [:]
    var retainedViewCount: Int { views.count }

    func setTheme(_ value: MarkdownTheme) -> Bool {
        guard theme != value else { return false }
        (theme, themeRevision, generation) = (value, themeRevision + 1, generation + 1)
        mathCache.removeAll()
        return true
    }

    private func renderedMath(for context: [Int: String]) -> RenderedTextContent.Map {
        let fontSize = theme.fonts.body.pointSize, textColor = theme.colors.body
        return Dictionary(uniqueKeysWithValues: context.map { key, latex in
            let entry = mathCache[latex] ?? RenderedTextContent(
                image: MathRenderer.renderToImage(latex: latex, fontSize: fontSize, textColor: textColor)?.withRenderingMode(.alwaysTemplate), text: latex)
            mathCache[latex] = entry
            return (MarkdownParser.replacementText(for: .math, identifier: String(key)), entry)
        })
    }

    func prepare(_ message: LabMessage, width: CGFloat) async -> Bool {
        let started = CACurrentMediaTime(), generation = self.generation, revision = message.revision, text = message.markdown
        if text.isEmpty && message.blocks.isEmpty {
            (message.preparedTheme, message.displayedRevision) = (themeRevision, revision)
            return true
        }
        let state = message.state, previousMath = message.parsed?.mathContext ?? [:]
        let parsed: MarkdownParser.ParseResult
        if message.parsedRevision == revision, let cached = message.parsed { parsed = cached } else {
            parsed = await Task.detached(priority: .userInitiated) {
                let display: String = switch state {
                case .streaming: MarkdownStreamingDisplay.source(text)
                case .stopped: MarkdownStreamingDisplay.interruptedSource(text)
                case .complete: text
                }
                return MarkdownParser().parse(display)
            }.value
            guard generation == self.generation, revision == message.revision else { return false }
            (message.parsed, message.parsedRevision, parseCount) = (parsed, revision, parseCount + 1)
        }
        let parsedAt = CACurrentMediaTime()
        preparationMS["parse_elapsed", default: 0] += (parsedAt - started) * 1000
        let preservesRendering = message.preparedTheme == themeRevision && previousMath.allSatisfy { parsed.mathContext[$0.key] == $0.value }
        let citationTitles = AgentReplySourceInlinePresentation.linkTitles(in: text), oldBlocks = message.blocks
        var lazyRendered: RenderedTextContent.Map?

        message.blocks = parsed.document.enumerated().map { index, node in
            if index < oldBlocks.count, oldBlocks[index].node == node {
                let existing = oldBlocks[index]
                if case .workspaceAttachment = existing.kind { return existing }
                if preservesRendering {
                    if existing.citationTitles != citationTitles { existing.citationTitles = citationTitles }
                    return existing
                }
            }
            let rendered = lazyRendered ?? renderedMath(for: parsed.mathContext)
            lazyRendered = rendered
            var containsMath = false, imageSources: Set<String> = [], highlights: [Int: CodeHighlighter.HighlightMap] = [:]
            let transformed = [node].rewrite { (inline: MarkdownInlineNode) -> [MarkdownInlineNode] in
                if case .math = inline { containsMath = true }
                if case let .image(source, _) = inline {
                    imageSources.insert(source)
                    return [.text("\u{E000}IMAGE:\(source)\u{E001}")]
                }
                if case .blockquote = node, case let .text(value) = inline, value.hasPrefix("[!NOTE]") {
                    return [.strong(children: [.text("提示")]), .text(String(value.dropFirst(7)))]
                }
                return [inline]
            }
            @MainActor func prepareCode(_ n: MarkdownBlockNode) {
                if case let .codeBlock(lang, src) = n, lang != "genui", lang != "mermaid" {
                    let key = CodeHighlighter.current.key(for: src, language: lang)
                    highlights[key] = CodeHighlighter.current.highlight(key: key, content: src, language: lang, theme: theme)
                }
                n.children.forEach(prepareCode)
            }
            prepareCode(node)
            let block = PreparedBlock(id: "\(message.id)/\(index)", messageID: message.id, node: node,
                                      content: MarkdownContent(blocks: transformed, rendered: rendered, highlightMaps: highlights), fixtureCard: message.original == nil)
            (block.imageSources, block.citationTitles, block.containsMath) = (imageSources, citationTitles, containsMath)
            if index < oldBlocks.count {
                let prior = oldBlocks[index]
                views[prior.id]?.saveInteractionState()
                (block.draft, block.collapsed, block.horizontalOffsets, block.attachmentSelections) = (prior.draft, prior.collapsed, prior.horizontalOffsets, prior.attachmentSelections)
            }
            return block
        }
        let renderedAt = CACurrentMediaTime()
        preparationMS["render_and_highlight", default: 0] += (renderedAt - parsedAt) * 1000
        for block in message.blocks where block.width != width { _ = measure(block, width: width) }
        preparationMS["measure", default: 0] += (CACurrentMediaTime() - renderedAt) * 1000
        (message.preparedTheme, message.displayedRevision) = (themeRevision, revision)
        return true
    }

    func view(for block: PreparedBlock, width: CGFloat) -> BlockView {
        let body = views[block.id] ?? BlockView(), changed = body.record !== block
        (views[block.id], block.renderedView, body.markdown.images, body.makeWorkspaceAttachment) = (body, body, images, workspaceAttachment)
        if changed {
            body.configure(block, theme: theme)
            renderedCount += 1
        }
        (body.onChange, body.onSaveNote) = ({ [weak self, weak block] in if let block { self?.changed?(block) } }, { [weak self] in self?.saveNote?($0) })
        body.onLink = { [weak self] url in if url.absoluteString != MarkdownStreamingDisplay.pendingLink { self?.openLink?(url, block.messageID) } }
        if block.width != width { (block.height, block.width, measureCount) = (body.measure(width: width), width, measureCount + 1) }
        else if changed { body.installSize(width: width, height: block.height) }
        recent.removeAll { $0 == block.id }
        recent.append(block.id)
        while recent.count > 36, let idx = recent.firstIndex(where: { $0 != block.id && views[$0]?.superview == nil }) {
            let id = recent.remove(at: idx)
            views[id]?.saveInteractionState()
            views[id] = nil
        }
        peakViewCount = max(peakViewCount, views.count)
        if case .markdown = block.kind { interaction?(body) }
        return body
    }

    @discardableResult
    func measure(_ block: PreparedBlock, width: CGFloat) -> CGFloat {
        guard block.width != width else { return block.height }
        if let view = block.renderedView, view.record === block, view.superview != nil {
            (block.height, block.width, measureCount) = (view.measure(width: width), width, measureCount + 1)
        } else if let layout = block.preparedLayout {
            (block.height, block.width, measureCount) = (max(24, ceil(layout.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)), width, measureCount + 1)
        } else { _ = view(for: block, width: width) }
        return block.height
    }

    func reset() {
        generation += 1
        views.values.forEach {
            $0.saveInteractionState()
            if $0.record?.renderedView === $0 { $0.record?.renderedView = nil }
        }
        (views, recent) = ([:], [])
    }
}
