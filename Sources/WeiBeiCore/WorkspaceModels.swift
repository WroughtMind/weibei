import CoreGraphics
import Foundation

public enum WeiBeiInterfaceLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case chinese = "zh-Hans", english = "en"
    public var id: String { rawValue }
    public var label: String { self == .chinese ? "中文" : "English" }
    public var nativeName: String { label }
    public var settingsLabel: String { label }
    public static var preferred: WeiBeiInterfaceLanguage { matchingPreferredLanguages(Locale.preferredLanguages) }

    public static func matchingPreferredLanguages(_ languages: [String]) -> WeiBeiInterfaceLanguage {
        for code in languages.map({ $0.lowercased() }) {
            if code.hasPrefix("zh") { return .chinese }
            if code.hasPrefix("en") { return .english }
        }
        return .english
    }
    public func text(_ chinese: String, _ english: String) -> String { self == .chinese ? chinese : english }
}

public enum StudyItemKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case html, pdf, markdown, text, docx, pptx
    public var id: String { rawValue }
    public var isOffice: Bool { self == .docx || self == .pptx }
    public var isWebDocument: Bool { self == .html || isOffice }
    public static let materialExtensions = Set(["pdf", "html", "htm", "md", "markdown", "txt", "text", "docx", "pptx"])
    private var meta: (zh: String, en: String, icon: String) {
        switch self {
        case .html: ("HTML", "HTML", "globe")
        case .pdf: ("PDF", "PDF", "doc.richtext")
        case .markdown: ("Markdown", "Markdown", "note.text")
        case .text: ("文本", "Text", "doc.text")
        case .docx: ("Word", "Word", "doc.richtext")
        case .pptx: ("PPT", "PPT", "rectangle.on.rectangle")
        }
    }
    public func label(language: WeiBeiInterfaceLanguage) -> String { language.text(meta.zh, meta.en) }
    public var systemImage: String { meta.icon }
    public static func detect(from url: URL) -> StudyItemKind {
        switch url.pathExtension.lowercased() {
        case "html", "htm": .html
        case "pdf": .pdf
        case "md", "markdown": .markdown
        case "docx": .docx
        case "pptx": .pptx
        default: .text
        }
    }
}

public enum PaneFocus: String, Codable, Hashable, Sendable { case library, reader, notes, agent }

public enum WorkspacePaneRole: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case reader, agent, notes
    public var id: String { rawValue }
    public static var defaultThreePaneOrder: [WorkspacePaneRole] { [.reader, .agent, .notes] }
    private var info: (zh: String, en: String, sZh: String, sEn: String, focus: PaneFocus, icon: String) {
        switch self {
        case .reader: ("文稿", "Document", "文", "Doc", .reader, "doc.text")
        case .agent: ("对话", "Chat", "对", "Chat", .agent, "text.bubble")
        case .notes: ("笔记", "Notes", "笔", "Notes", .notes, "note.text")
        }
    }
    public func label(language: WeiBeiInterfaceLanguage) -> String { language.text(info.zh, info.en) }
    public func shortLabel(language: WeiBeiInterfaceLanguage) -> String { language.text(info.sZh, info.sEn) }
    public var focus: PaneFocus { info.focus }
    public var systemImage: String { info.icon }
    public static func normalized(_ roles: [WorkspacePaneRole]) -> [WorkspacePaneRole] {
        var ordered: [WorkspacePaneRole] = []
        for role in roles + defaultThreePaneOrder where !ordered.contains(role) { ordered.append(role) }
        return Array(ordered.prefix(3))
    }
}

public enum ThreePaneReorderTargeting {
    public static func visibleHighlightIndex(
        completeOrderIndex: Int, completeOrder: [WorkspacePaneRole], visibleOrder: [WorkspacePaneRole]
    ) -> Int? {
        completeOrder.indices.contains(completeOrderIndex) ? visibleOrder.firstIndex(of: completeOrder[completeOrderIndex]) : nil
    }
    public static func targetIndex(
        order rawOrder: [WorkspacePaneRole], frames: [WorkspacePaneRole: CGRect],
        role: WorkspacePaneRole, horizontalDelta: CGFloat
    ) -> Int? {
        let order = WorkspacePaneRole.normalized(rawOrder)
        guard let currentIndex = order.firstIndex(of: role), let sourceFrame = frames[role] else { return nil }
        let dragged = sourceFrame.offsetBy(dx: horizontalDelta, dy: 0)
        let candidates = order.enumerated().compactMap { offset, pane -> (offset: Int, overlap: CGFloat, distance: CGFloat)? in
            guard let frame = frames[pane] else { return nil }
            return (offset, Swift.max(0, Swift.min(dragged.maxX, frame.maxX) - Swift.max(dragged.minX, frame.minX)), abs(frame.midX - dragged.midX))
        }
        let target = candidates.filter { $0.overlap > 0.5 }
            .max { abs($0.overlap - $1.overlap) > 0.5 ? $0.overlap < $1.overlap : $0.distance > $1.distance }?.offset
            ?? candidates.min { $0.distance < $1.distance }?.offset
        return target == currentIndex ? nil : target
    }
}

public enum WikiLink {
    public static func targetTitle(from rawTitle: String) -> String {
        var field = ""
        var i = rawTitle.startIndex
        while i < rawTitle.endIndex {
            let next = rawTitle.index(after: i)
            if rawTitle[i] == "|" || (rawTitle[i] == "\\" && next < rawTitle.endIndex && rawTitle[next] == "|") { break }
            field.append(rawTitle[i])
            i = next
        }
        let target = field.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteTitle = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return noteTitle.isEmpty ? target : noteTitle
    }
    public static func enclosingTitle(in text: String, cursor utf16Offset: Int) -> String? {
        let ns = text as NSString
        let cursor = max(0, min(utf16Offset, ns.length))
        let start = ns.range(of: "[[", options: .backwards, range: NSRange(location: 0, length: cursor))
        let end = ns.range(of: "]]", range: NSRange(location: cursor, length: ns.length - cursor))
        guard start.location != NSNotFound, end.location != NSNotFound, start.location + 2 <= end.location else { return nil }
        let title = targetTitle(from: ns.substring(with: NSRange(location: start.location + 2, length: end.location - start.location - 2)))
        return title.isEmpty ? nil : title
    }
}

public enum SourceReferenceTitle {
    private static let backtickSet = CharacterSet(charactersIn: "`")
    private static let englishSectionRegex = try! NSRegularExpression(pattern: #",\s*section:\s*"#, options: .caseInsensitive)
    private static let sectionOrdinalRegex = try! NSRegularExpression(pattern: #"(?:，章节序号：\s*\d+|,\s*section\s*(?:ordinal|number):?\s*\d+)$"#, options: .caseInsensitive)
    private static let sectionLocationRegex = try! NSRegularExpression(pattern: #"(?:，章节标识：\s*[A-Za-z0-9._/#%+-]+|,\s*section\s*(?:id|identifier):?\s*[A-Za-z0-9._/#%+-]+)$"#, options: .caseInsensitive)
    private static let pageRegex = try! NSRegularExpression(pattern: #"(?:，第\s*\d+\s*页|,\s*page\s*\d+)$"#, options: .caseInsensitive)
    private static let courseItemOrdinalRegex = try! NSRegularExpression(pattern: #"(?:，条目：\s*\d+|,\s*(?:item|entry):?\s*\d+)$"#, options: .caseInsensitive)

    public static func parse(_ raw: String) -> (
        title: String, pageIndex: Int?, sectionTitle: String?,
        sectionLocationID: String?, sectionOrdinal: Int?, courseItemOrdinal: Int?
    ) {
        var text = cleanedLine(
            raw.components(separatedBy: .newlines).reversed().compactMap(sourceFragment).first
                ?? sourceFragment(in: raw) ?? cleanedLine(raw)
        )
        if text.hasPrefix("来源：") { text = String(text.dropFirst(3)) }
        else if text.lowercased().hasPrefix("source:") { text = String(text.dropFirst(7)) }
        text = trimBackticks(text)

        var sectionTitle: String?
        if let r = text.range(of: "，章节：", options: .backwards) ?? firstMatch(englishSectionRegex, in: text) {
            let section = text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            sectionTitle = section.isEmpty ? nil : unwrappedInlineMarkup(String(section))
            text = text[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func strip(_ regex: NSRegularExpression) -> Substring? {
            guard let range = firstMatch(regex, in: text) else { return nil }
            let matched = text[range]
            text = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return matched
        }
        func stripInt(_ regex: NSRegularExpression) -> Int? { strip(regex).flatMap { Int($0.filter(\.isNumber)) } }

        let sectionOrdinal = stripInt(sectionOrdinalRegex)
        let sectionLocationID: String? = strip(sectionLocationRegex).flatMap { suffix in
            guard let sep = suffix.lastIndex(where: { $0 == "：" || $0 == ":" }) else { return nil }
            let v = suffix[suffix.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : v
        }
        let pageIndex = stripInt(pageRegex).map { max($0 - 1, 0) }
        let courseItemOrdinal = stripInt(courseItemOrdinalRegex)
        return (unwrappedInlineMarkup(text), pageIndex, sectionTitle, sectionLocationID, sectionOrdinal, courseItemOrdinal)
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> Range<String.Index>? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)).flatMap { Range($0.range, in: text) }
    }
    private static func trimBackticks(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: backtickSet).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func unwrappedInlineMarkup(_ raw: String) -> String {
        var text = trimBackticks(raw)
        for m in ["**", "__", "`", "*"] where text.hasPrefix(m) && text.hasSuffix(m) && text.count > m.count * 2 {
            text = String(text.dropFirst(m.count).dropLast(m.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
    private static func sourceFragment(in raw: String) -> String? {
        let line = cleanedLine(raw)
        let markers = [line.range(of: "来源：", options: .backwards), line.range(of: "source:", options: [.backwards, .caseInsensitive])]
        guard let marker = markers.compactMap({ $0 }).max(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let fragment = String(line[marker.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimBackticks(String(fragment.dropFirst(fragment.hasPrefix("来源：") ? 3 : 7))).isEmpty ? nil : fragment
    }
    private static func cleanedLine(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix(">") ? String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
}

public enum WeiBeiMotionPreference: String, CaseIterable, Identifiable, Sendable {
    case system, reduce, full
    public var id: String { rawValue }
    public static let persistedDefaultsKey = "weibei.motion.preference"
    public func label(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .system: language.text("跟随系统", "Follow System")
        case .reduce: language.text("减少动态效果", "Reduce Motion")
        case .full: language.text("完整动态效果", "Full Motion")
        }
    }
    public func resolvesReduceMotion(systemReduceMotion: Bool) -> Bool {
        self == .system ? systemReduceMotion : (self == .reduce)
    }
}

public enum AgentProviderKind: String, Codable, CaseIterable, Sendable {
    case subscription, apiKey, localOrCustom
    public func label(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .subscription: language.text("订阅 OAuth", "Subscription OAuth")
        case .apiKey: language.text("API 密钥", "API Key")
        case .localOrCustom: language.text("本地 / 自定义", "Local / Custom")
        }
    }
}

public enum AgentProviderID: String, Codable, CaseIterable, Identifiable, Sendable {
    case openaiCodex = "openai-codex", anthropic, githubCopilot = "github-copilot"
    case openai, antLing = "ant-ling", azureOpenAI = "azure-openai-responses"
    case deepseek, nvidia, google, googleVertex = "google-vertex", amazonBedrock = "amazon-bedrock"
    case xai, mistral, groq, cerebras
    case cloudflareAIGateway = "cloudflare-ai-gateway", cloudflareWorkersAI = "cloudflare-workers-ai"
    case openrouter, qwenTokenPlan = "qwen-token-plan", qwenTokenPlanCN = "qwen-token-plan-cn"
    case radius, vercelAIGateway = "vercel-ai-gateway", zai, zaiCodingCN = "zai-coding-cn"
    case opencode, opencodeGo = "opencode-go", huggingface, fireworks, together
    case kimiCoding = "kimi-coding", moonshotai, moonshotaiCN = "moonshotai-cn"
    case minimax, minimaxCN = "minimax-cn", xiaomi
    case xiaomiTokenPlanCN = "xiaomi-token-plan-cn", xiaomiTokenPlanAMS = "xiaomi-token-plan-ams", xiaomiTokenPlanSGP = "xiaomi-token-plan-sgp"
    case llamaCpp = "llama.cpp", custom

    public var id: String { rawValue }
    public var credentialProviderID: String { rawValue == "custom" ? "weibei-custom" : rawValue }
    public var kind: AgentProviderKind { self == .openaiCodex ? .subscription : ((self == .llamaCpp || self == .custom) ? .localOrCustom : .apiKey) }
    private static let baseURLRequiredSet: Set<AgentProviderID> = [.custom, .llamaCpp, .azureOpenAI, .cloudflareAIGateway, .cloudflareWorkersAI, .googleVertex]
    public var showsBaseURLField: Bool { self == .amazonBedrock || Self.baseURLRequiredSet.contains(self) }
    public var requiresUserBaseURL: Bool { Self.baseURLRequiredSet.contains(self) }

    private static let names: [AgentProviderID: String] = [
        .openaiCodex: "OpenAI Codex（ChatGPT 订阅）", .anthropic: "Anthropic / Claude", .githubCopilot: "GitHub Copilot",
        .openai: "OpenAI API", .antLing: "Ant Ling", .azureOpenAI: "Azure OpenAI", .deepseek: "DeepSeek",
        .nvidia: "NVIDIA NIM", .google: "Google Gemini", .googleVertex: "Google Vertex AI", .amazonBedrock: "Amazon Bedrock",
        .xai: "xAI (Grok)", .mistral: "Mistral", .groq: "Groq", .cerebras: "Cerebras",
        .cloudflareAIGateway: "Cloudflare AI Gateway", .cloudflareWorkersAI: "Cloudflare Workers AI",
        .openrouter: "OpenRouter", .qwenTokenPlan: "Qwen Token Plan", .qwenTokenPlanCN: "Qwen Token Plan（中国）",
        .radius: "Radius", .vercelAIGateway: "Vercel AI Gateway", .zai: "ZAI Coding Plan（全球）",
        .zaiCodingCN: "ZAI Coding Plan（中国）", .opencode: "OpenCode Zen", .opencodeGo: "OpenCode Go",
        .huggingface: "Hugging Face", .fireworks: "Fireworks", .together: "Together AI",
        .kimiCoding: "Kimi For Coding", .moonshotai: "Moonshot AI", .moonshotaiCN: "Moonshot AI（中国）",
        .minimax: "MiniMax", .minimaxCN: "MiniMax（中国）", .xiaomi: "Xiaomi MiMo",
        .xiaomiTokenPlanCN: "Xiaomi Token Plan（中国）", .xiaomiTokenPlanAMS: "Xiaomi Token Plan（阿姆斯特丹）",
        .xiaomiTokenPlanSGP: "Xiaomi Token Plan（新加坡）", .llamaCpp: "llama.cpp", .custom: "自定义 OpenAI 兼容",
    ]
    private static let enNames: [AgentProviderID: String] = [
        .openaiCodex: "OpenAI Codex (ChatGPT sub)", .qwenTokenPlanCN: "Qwen Token Plan (China)",
        .zai: "ZAI Coding Plan (Global)", .zaiCodingCN: "ZAI Coding Plan (China)",
        .moonshotaiCN: "Moonshot AI (China)", .minimaxCN: "MiniMax (China)",
        .xiaomiTokenPlanCN: "Xiaomi Token Plan (China)", .xiaomiTokenPlanAMS: "Xiaomi Token Plan (Amsterdam)",
        .xiaomiTokenPlanSGP: "Xiaomi Token Plan (Singapore)", .custom: "Custom OpenAI-compatible",
    ]
    public func label(language: WeiBeiInterfaceLanguage) -> String {
        (language == .english ? Self.enNames[self] : nil) ?? Self.names[self] ?? rawValue
    }
    public static var subscriptionProviders: [AgentProviderID] { allCases.filter { $0.kind == .subscription } }
    public static var apiKeyProviders: [AgentProviderID] { allCases.filter { $0.kind == .apiKey } }
    public static var localOrCustomProviders: [AgentProviderID] { allCases.filter { $0.kind == .localOrCustom } }
}

public enum AgentSurface: String, Sendable {
    case selectionFloat, hidden
    public func label(language: WeiBeiInterfaceLanguage) -> String {
        self == .selectionFloat ? language.text("选区轻提示", "Selection Prompt") : language.text("关闭选区浮层", "Close Selection Panel")
    }
    public func actionLabel(language: WeiBeiInterfaceLanguage) -> String {
        let base = label(language: language)
        return self == .hidden ? base : language.text("使用\(base)", "Use \(base)")
    }
}

public struct NoteEditorCommand: Identifiable, Hashable {
    public enum Kind: String, Hashable {
        case replaceSelection, selectionCommand, applyAgentPatch, insertMarkdown, scrollToHeading, reloadDocument
        public var isContentCommand: Bool { self != .scrollToHeading && self != .reloadDocument }
    }
    public var id: UUID
    public var kind: Kind
    public var markdown: String
    public var value: String?
    public init(id: UUID = UUID(), kind: Kind, markdown: String, value: String? = nil) { (self.id, self.kind, self.markdown, self.value) = (id, kind, markdown, value) }
}

public enum SelectionSource: String, Codable, Hashable, Sendable { case document, note }

public struct SelectionContext: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var text, ownerTitle: String
    public var source: SelectionSource
    public var itemID: String?
    public var isEditable: Bool
    public var documentAnchor: SelectionDocumentAnchor?
    public init(id: UUID = UUID(), text: String, source: SelectionSource, ownerTitle: String, itemID: String? = nil, isEditable: Bool = true, documentAnchor: SelectionDocumentAnchor? = nil) {
        (self.id, self.text, self.source, self.ownerTitle, self.itemID, self.isEditable, self.documentAnchor) = (id, text, source, ownerTitle, itemID, isEditable, documentAnchor)
    }
    public func label(language: WeiBeiInterfaceLanguage) -> String {
        source == .document ? language.text("文稿选区：\(ownerTitle)", "Document selection: \(ownerTitle)") : language.text("笔记选区：\(ownerTitle)", "Note selection: \(ownerTitle)")
    }
    public var isNoteSelection: Bool { source == .note }
    public var isReplaceableNoteSelection: Bool { source == .note && isEditable }
}

public struct SelectionAskThread: Identifiable, Codable, Hashable, Sendable {
    public var parentSessionID: UUID?
    public var id: UUID
    public var selectionText, ownerTitle: String
    public var source: SelectionSource
    public var itemID: String?
    public var messageIDs: [UUID]
    public var createdAt, updatedAt: Date
    public var documentAnchor: SelectionDocumentAnchor?
    public init(id: UUID = UUID(), selectionText: String, source: SelectionSource, ownerTitle: String, itemID: String? = nil, messageIDs: [UUID] = [], createdAt: Date = Date(), updatedAt: Date = Date(), documentAnchor: SelectionDocumentAnchor? = nil) {
        (self.id, self.selectionText, self.source, self.ownerTitle, self.itemID) = (id, selectionText, source, ownerTitle, itemID)
        (self.messageIDs, self.createdAt, self.updatedAt, self.documentAnchor) = (messageIDs, createdAt, updatedAt, documentAnchor)
    }
    public var normalizedText: String { SelectionAttachmentMerge.normalized(selectionText) }
}

public enum SelectionAttachmentMerge {
    private static let blockedPrefixes = ["#", ">", "-", "*", "|", "```", "$$", "!["]
    private static let terminalPunctuation = CharacterSet(charactersIn: "。！？!?；;：:")
    public static func mergedText(existing: String, incoming: String, withinSelectionGesture: Bool) -> String? {
        let (e, i) = (existing.trimmingCharacters(in: .whitespacesAndNewlines), incoming.trimmingCharacters(in: .whitespacesAndNewlines))
        let (ne, ni) = (normalized(e), normalized(i))
        guard !ne.isEmpty, !ni.isEmpty else { return nil }
        if ne.contains(ni) { return e }
        if ni.contains(ne) { return i }
        guard withinSelectionGesture else { return nil }
        if let merged = overlappedText(e, i) { return merged }
        guard !blockedPrefixes.contains(where: i.hasPrefix), !e.hasSuffix("\n"), !i.hasPrefix("\n"),
              let last = e.unicodeScalars.last, !terminalPunctuation.contains(last) || i.count <= 12 else { return nil }
        return e + i
    }
    public static func normalized(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined() }
    public static func containsSelection(_ container: String, fragment: String) -> Bool {
        let (c, f) = (normalized(container), normalized(fragment))
        return !c.isEmpty && !f.isEmpty && c.contains(f)
    }
    private static func overlappedText(_ existing: String, _ incoming: String) -> String? {
        let (a, b) = (Array(existing), Array(incoming))
        let (fwd, bwd) = (maxOverlap(a, b), maxOverlap(b, a))
        guard max(fwd, bwd) > 0 else { return nil }
        return fwd >= bwd ? existing + String(b.dropFirst(fwd)) : incoming + String(a.dropFirst(bwd))
    }
    /// O(N) KMP prefix-function scan for the longest suffix of `left` equal to a prefix of `right`.
    private static func maxOverlap(_ left: [Character], _ right: [Character]) -> Int {
        let limit = min(left.count, right.count)
        guard limit > 0 else { return 0 }
        var (lps, k, matched) = ([Int](repeating: 0, count: limit), 0, 0)
        for i in 1..<limit {
            while k > 0 && right[k] != right[i] { k = lps[k - 1] }
            if right[k] == right[i] { k += 1 }
            lps[i] = k
        }
        for ch in left.suffix(limit) {
            while matched > 0 && right[matched] != ch { matched = lps[matched - 1] }
            if right[matched] == ch { matched += 1 }
        }
        return matched
    }
}

public struct FloatingAgentCoordinate: Equatable {
    public var x, y: Double
    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
}

public struct FloatingAgentSize: Equatable {
    public var width, height: Double
    public init(width: Double, height: Double) { (self.width, self.height) = (width, height) }
}

public struct FloatingAgentTopLeftFrame: Equatable {
    public var origin: FloatingAgentCoordinate
    public var size: FloatingAgentSize
}

public enum FloatingAgentResizeEdge {
    case top, bottom, leading, trailing, topLeading, topTrailing, bottomLeading, bottomTrailing
}

public enum SelectionAnchorCoordinate {
    public static func y(_ contentY: Double, contentHeight: Double, contentViewIsFlipped: Bool) -> Double {
        contentViewIsFlipped ? contentY : contentHeight - contentY
    }
}

public enum SelectionFloatingAgentPlacement {
    public static let minimumResizableWidth = 320.0, maximumResizableWidth = 720.0
    public static let minimumResizableContentHeight = 96.0, maximumResizableContentHeight = 560.0
    public static let minimumAutomaticContentHeight = 112.0, maximumAutomaticContentHeight = 420.0
    public static let expandedHalfWidth = 190.0, expandedHalfHeight = 230.0, compactHalfHeight = 28.0
    public static let expandedComposerMaxHeight = 96.0, expandedComposerCollapsedHeight = 34.0, initialPlacedPanelHeight = 96.0

    public static func resolvedFeedHeight(
        measuredContentHeight: Double, userFloor: Double? = nil, userFixed: Double? = nil,
        availableHeight: Double = .greatestFiniteMagnitude
    ) -> Double {
        let available = max(0, availableHeight)
        if let userFixed { return min(available, clamp(userFixed, min: minimumResizableContentHeight, max: maximumResizableContentHeight)) }
        let (measured, floor) = (max(0, measuredContentHeight), userFloor ?? 0)
        if measured <= 1, floor <= 1 { return 0 }
        let cap = floor > maximumAutomaticContentHeight ? maximumResizableContentHeight : maximumAutomaticContentHeight
        return min(available, clamp(max(measured, floor), min: floor > 1 ? minimumResizableContentHeight : 0, max: cap))
    }

    public static func maximumParkedY(contentHeight: Double, chromeHeight: Double) -> Double {
        max(8, contentHeight - chromeHeight - minimumResizableContentHeight - 8)
    }
    public static func initialTopLeft(
        anchor: FloatingAgentCoordinate?, canvas: FloatingAgentCoordinate, topInset: Double = 0, prefersAbove: Bool = false
    ) -> FloatingAgentCoordinate {
        let c = position(
            anchor: anchor, canvas: canvas, topInset: topInset, surfaceHalfWidth: expandedHalfWidth,
            measuredHalfHeight: initialPlacedPanelHeight / 2, prefersAbove: prefersAbove, prefersAnchorCenter: false
        )
        return .init(x: c.x - expandedHalfWidth, y: min(c.y - initialPlacedPanelHeight / 2, maximumParkedY(contentHeight: canvas.y - topInset, chromeHeight: initialPlacedPanelHeight)))
    }
    public static func edgeAnchoredResize(
        origin: FloatingAgentCoordinate, size: FloatingAgentSize, translation: FloatingAgentSize,
        canvas: FloatingAgentSize, edge: FloatingAgentResizeEdge,
        minimumWidth: Double = minimumResizableWidth, maximumWidth: Double = maximumResizableWidth,
        minimumHeight: Double = minimumResizableContentHeight, maximumHeight: Double = maximumResizableContentHeight,
        edgePadding: Double = 8
    ) -> FloatingAgentTopLeftFrame {
        let (x, w) = resizeAxis(
            origin.x, size.width, translation.width, canvas.width, minimumWidth, maximumWidth, edgePadding,
            start: [.leading, .topLeading, .bottomLeading].contains(edge), end: [.trailing, .topTrailing, .bottomTrailing].contains(edge)
        )
        let (y, h) = resizeAxis(
            origin.y, size.height, translation.height, canvas.height, minimumHeight, maximumHeight, edgePadding,
            start: [.top, .topLeading, .topTrailing].contains(edge), end: [.bottom, .bottomLeading, .bottomTrailing].contains(edge)
        )
        return FloatingAgentTopLeftFrame(origin: .init(x: x, y: y), size: .init(width: w, height: h))
    }
    private static func resizeAxis(
        _ origin: Double, _ length: Double, _ delta: Double, _ canvas: Double,
        _ minLen: Double, _ maxLen: Double, _ pad: Double, start: Bool, end: Bool
    ) -> (Double, Double) {
        var (pos, side) = (origin, length)
        if start {
            side = clamp(length - delta, min: minLen, max: maxLen)
            pos = origin + length - side
        } else if end { side = clamp(length + delta, min: minLen, max: maxLen) }
        let maxBound = max(pad + minLen, canvas - pad)
        if pos < pad {
            let keptEnd = pos + side
            pos = pad
            if start { side = clamp(keptEnd - pos, min: minLen, max: maxLen) }
        }
        if pos + side > maxBound {
            if start { pos = min(pos, maxBound - side) } else { side = clamp(maxBound - pos, min: minLen, max: side) }
        }
        return (pos, side)
    }
    public static func isVisible(surface: AgentSurface, hasSelection: Bool, hasAnchor: Bool, pinned: Bool, keepOpen: Bool = false) -> Bool {
        surface == .selectionFloat && (pinned || keepOpen || (hasSelection && hasAnchor))
    }
    public static func position(
        anchor: FloatingAgentCoordinate?, canvas: FloatingAgentCoordinate, topInset: Double = 0,
        surfaceHalfWidth: Double = expandedHalfWidth, measuredHalfHeight: Double? = nil,
        prefersAbove: Bool = false, prefersAnchorCenter: Bool = false, selectionHeight: Double = 0
    ) -> FloatingAgentCoordinate {
        let (pad, contentH) = (18.0, max(1, canvas.y - topInset))
        let halfH = measuredHalfHeight ?? (surfaceHalfWidth >= expandedHalfWidth - 0.5 ? expandedHalfHeight : compactHalfHeight)
        let pt = anchor.map { FloatingAgentCoordinate(x: $0.x, y: max(0, $0.y - topInset)) }
            ?? FloatingAgentCoordinate(x: canvas.x - surfaceHalfWidth - pad, y: min(contentH - halfH - pad, contentH * 0.42))
        let (minX, maxX, minY, maxY) = (surfaceHalfWidth + pad, canvas.x - surfaceHalfWidth - pad, halfH + pad, contentH - halfH - pad)
        let (rightX, leftX) = (pt.x + surfaceHalfWidth + 12.0, pt.x - surfaceHalfWidth - 12.0)
        let preferredX = prefersAnchorCenter ? pt.x : rightX <= maxX ? rightX : leftX >= minX ? leftX : clamp(pt.x, min: minX, max: maxX)
        let beside = !prefersAnchorCenter && (rightX <= maxX || leftX >= minX)
        let dist = beside ? max(0, halfH - 38) : halfH + (prefersAnchorCenter ? 6.0 : 14.0)
        let (belowY, aboveY) = (pt.y + (prefersAbove ? selectionHeight : 0) + dist, pt.y - (prefersAbove ? 0 : selectionHeight) - dist)
        let preferredY = (prefersAbove && aboveY >= minY) ? aboveY : belowY <= maxY ? belowY : aboveY >= minY ? aboveY : clamp(pt.y, min: minY, max: maxY)
        return .init(x: clamp(preferredX, min: minX, max: maxX), y: clamp(preferredY, min: minY, max: max(minY, maxY)))
    }
    private static func clamp(_ value: Double, min minimum: Double, max maximum: Double) -> Double {
        maximum >= minimum ? Swift.max(minimum, Swift.min(value, maximum)) : (minimum + maximum) / 2
    }
}

public struct ImportedFileIdentity: Codable, Hashable, Sendable {
    public var volumeID, fileID: UInt64
    public var birthTimeSeconds, birthTimeNanoseconds: Int64
    public init(volumeID: UInt64, fileID: UInt64, birthTimeSeconds: Int64, birthTimeNanoseconds: Int64) {
        (self.volumeID, self.fileID, self.birthTimeSeconds, self.birthTimeNanoseconds) = (volumeID, fileID, birthTimeSeconds, birthTimeNanoseconds)
    }
    public func matchesAcrossVolumeDrift(_ other: ImportedFileIdentity) -> Bool {
        fileID == other.fileID && birthTimeSeconds == other.birthTimeSeconds && birthTimeNanoseconds == other.birthTimeNanoseconds
    }
}

public enum StudyItemStorage: Codable, Hashable, Sendable {
    case courseOwned(ownerCourseID: UUID, relativePath: String)
    case common(relativePath: String)
    case bundledSample
    public var relativePath: String? {
        switch self {
        case .courseOwned(_, let path), .common(let path): path
        case .bundledSample: nil
        }
    }
    public var ownerCourseID: UUID? {
        if case .courseOwned(let id, _) = self { return id }
        return nil
    }
    private enum Kind: String, Codable { case courseOwned, common, bundledSample }
    private enum CodingKeys: String, CodingKey { case kind, ownerCourseID, relativePath }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .courseOwned: self = .courseOwned(ownerCourseID: try c.decode(UUID.self, forKey: .ownerCourseID), relativePath: try c.decode(String.self, forKey: .relativePath))
        case .common: self = .common(relativePath: try c.decode(String.self, forKey: .relativePath))
        case .bundledSample: self = .bundledSample
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .courseOwned(let id, let path):
            try c.encode(Kind.courseOwned, forKey: .kind)
            try c.encode(id, forKey: .ownerCourseID)
            try c.encode(path, forKey: .relativePath)
        case .common(let path):
            try c.encode(Kind.common, forKey: .kind)
            try c.encode(path, forKey: .relativePath)
        case .bundledSample: try c.encode(Kind.bundledSample, forKey: .kind)
        }
    }
}

public struct StudyItem: Identifiable, Codable, Hashable, Sendable {
    public var id, title, subtitle: String
    public var kind: StudyItemKind
    public var urlPath, customDisplayTitle, contentDigest: String?
    public var importedFileIdentity: ImportedFileIdentity?
    public var isSample, isNotebookNote: Bool
    public var appearsInMaterials: Bool?
    public var storage: StudyItemStorage
    public var contentRevision: UInt64
    public var fileByteCount: UInt64?
    public var fileModificationTimeNanoseconds: Int64?

    public init(id: String, title: String, subtitle: String, kind: StudyItemKind, urlPath: String?, importedFileIdentity: ImportedFileIdentity? = nil, isSample: Bool, isNotebookNote: Bool = false, appearsInMaterials: Bool? = nil, customDisplayTitle: String? = nil, storage: StudyItemStorage? = nil, contentRevision: UInt64 = 1, contentDigest: String? = nil, fileByteCount: UInt64? = nil, fileModificationTimeNanoseconds: Int64? = nil) {
        (self.id, self.title, self.subtitle, self.kind, self.urlPath) = (id, title, subtitle, kind, urlPath)
        (self.importedFileIdentity, self.isSample, self.isNotebookNote, self.appearsInMaterials, self.customDisplayTitle) = (importedFileIdentity, isSample, isNotebookNote, appearsInMaterials, customDisplayTitle)
        (self.contentRevision, self.contentDigest, self.fileByteCount, self.fileModificationTimeNanoseconds) = (contentRevision, contentDigest, fileByteCount, fileModificationTimeNanoseconds)
        self.storage = storage ?? (isSample ? .bundledSample : .common(relativePath: ""))
    }
    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, kind, importedFileIdentity, isSample, isNotebookNote, appearsInMaterials, customDisplayTitle, storage, contentRevision, contentDigest, fileByteCount, fileModificationTimeNanoseconds
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (id, title, subtitle, kind, urlPath) = (try c.decode(String.self, forKey: .id), try c.decode(String.self, forKey: .title), try c.decode(String.self, forKey: .subtitle), try c.decode(StudyItemKind.self, forKey: .kind), nil)
        (importedFileIdentity, isSample, isNotebookNote) = (try c.decodeIfPresent(ImportedFileIdentity.self, forKey: .importedFileIdentity), try c.decode(Bool.self, forKey: .isSample), try c.decodeIfPresent(Bool.self, forKey: .isNotebookNote) ?? false)
        (appearsInMaterials, customDisplayTitle) = (try c.decodeIfPresent(Bool.self, forKey: .appearsInMaterials), try c.decodeIfPresent(String.self, forKey: .customDisplayTitle))
        storage = isSample ? (try c.decodeIfPresent(StudyItemStorage.self, forKey: .storage) ?? .bundledSample) : (try c.decode(StudyItemStorage.self, forKey: .storage))
        (contentRevision, contentDigest, fileByteCount, fileModificationTimeNanoseconds) = (try c.decodeIfPresent(UInt64.self, forKey: .contentRevision) ?? 1, try c.decodeIfPresent(String.self, forKey: .contentDigest), try c.decodeIfPresent(UInt64.self, forKey: .fileByteCount), try c.decodeIfPresent(Int64.self, forKey: .fileModificationTimeNanoseconds))
    }
    public var url: URL? { urlPath.map { URL(fileURLWithPath: $0) } }
    public var isImportedMarkdownFile: Bool { !isSample && kind == .markdown && url != nil }
    public var editsBackingMarkdownFile: Bool { !isSample && kind == .markdown && isNotebookNote }
    public var isCourseMaterial: Bool { appearsInMaterials ?? !isNotebookNote }
    public var canBecomeNotebookNote: Bool { isImportedMarkdownFile && !isNotebookNote }
}

public enum AgentRole: String, Codable, Sendable { case user, assistant }
public enum AgentReplyCompletionState: String, Codable, Hashable, Sendable { case generating, completed, interrupted }
public enum AgentReplySourceKind: String, Codable, Hashable, Sendable { case discussion, material, note, selection }

public struct AgentReplySource: Identifiable, Codable, Hashable, Sendable {
    private static let pageMarkerRegex = try! NSRegularExpression(pattern: #"^[【\[]?.*第\s*\d+\s*页"#)
    private static let headingPrefixRegex = try! NSRegularExpression(pattern: #"^(?:#{1,6}|[-*+>])\s+"#)

    public var discussionID, messageID, courseID: UUID?
    public var id: UUID
    public var itemID, sectionTitle, sectionLocationID: String?
    public var kind: AgentReplySourceKind
    public var title, label, excerpt: String
    public var pageIndex, sectionOrdinal, courseItemOrdinal: Int?
    public init(
        id: UUID = UUID(), itemID: String?, courseID: UUID? = nil, kind: AgentReplySourceKind,
        title: String, label: String, excerpt: String, pageIndex: Int? = nil,
        sectionTitle: String? = nil, sectionLocationID: String? = nil,
        sectionOrdinal: Int? = nil, courseItemOrdinal: Int? = nil
    ) {
        (self.id, self.itemID, self.courseID, self.kind, self.title, self.label) = (id, itemID, courseID, kind, title, label)
        (self.excerpt, self.pageIndex, self.sectionTitle, self.sectionLocationID, self.sectionOrdinal, self.courseItemOrdinal) = (excerpt, pageIndex, sectionTitle, sectionLocationID, sectionOrdinal, courseItemOrdinal)
    }
    public func positionLabel(language: WeiBeiInterfaceLanguage) -> String? {
        if let pageIndex { return language.text("第 \(pageIndex + 1) 页", "Page \(pageIndex + 1)") }
        if let sectionTitle, !sectionTitle.isEmpty { return sectionTitle }
        return sectionOrdinal.map { language.text("第 \($0) 节", "Section \($0)") }
    }
    public var highlightQuery: String {
        let lines = excerpt.components(separatedBy: .newlines).compactMap { rawLine -> String? in
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return nil }
            let r = NSRange(line.startIndex..<line.endIndex, in: line)
            guard Self.pageMarkerRegex.firstMatch(in: line, range: r) == nil else { return nil }
            line = Self.headingPrefixRegex.stringByReplacingMatches(in: line, range: r, withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return line.count >= 4 ? line : nil
        }
        return String((lines.first(where: { $0.count >= 8 }) ?? lines.first ?? "").prefix(120))
    }
}

public struct AgentReplySourceInlinePresentation: Sendable {
    private static let tetherablePunctuation = Set("，。、；：！？,.;:!?")
    private static let separatorCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "、,，;；/"))
    private static let titleUnescapeRegex = try! NSRegularExpression(pattern: #"\\([!-/:-@\[-\`{-~])"#)
    private static let sourceLinkScanRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t>]*(`{3,})[^`\n]*(?:\r\n|\r|\n)[\s\S]*?(?:^[ \t>]*\1`*[ \t]*\r?$|\z)|^[ \t>]*(~{3,})[^\n]*(?:\r\n|\r|\n)[\s\S]*?(?:^[ \t>]*\2~*[ \t]*\r?$|\z)|\\[`~\\]|(`++)[\s\S]+?(?<!`)\3(?!`)|\]\(\s*(weibei-source(?:-group)?://[^\s)]+)\s+(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)')\s*\)"#
    )

    public let markdown: String
    private let sourcesByURL: [String: AgentReplySource]
    private let additionalSourcesByURL: [String: [AgentReplySource]]

    public init(text: String, sources: [AgentReplySource], language: WeiBeiInterfaceLanguage) {
        let active = sources.filter { !$0.label.isEmpty && text.contains($0.label) }
        guard !active.isEmpty else {
            (markdown, sourcesByURL, additionalSourcesByURL) = (text, [:], [:])
            return
        }
        let literals = MarkdownLiteralRanges.ranges(in: text).compactMap { Range($0, in: text) }
        var nextRanges = active.map { Self.nextOccurrence(of: $0.label, in: text, from: text.startIndex, excluding: literals) }
        func earliest(from cursor: String.Index) -> (source: AgentReplySource, range: Range<String.Index>)? {
            var best: (idx: Int, range: Range<String.Index>)?
            for idx in active.indices {
                if let cached = nextRanges[idx], cached.lowerBound < cursor {
                    nextRanges[idx] = Self.nextOccurrence(of: active[idx].label, in: text, from: cursor, excluding: literals)
                }
                if let r = nextRanges[idx], best == nil || r.lowerBound < best!.range.lowerBound { best = (idx, r) }
            }
            return best.map { (active[$0.idx], $0.range) }
        }

        var (rendered, remaining, groupIndex, nextNumber) = ("", text[...], 0, 1)
        var (direct, additional, numberByID) = ([String: AgentReplySource](), [String: [AgentReplySource]](), [UUID: Int]())

        while let match = earliest(from: remaining.startIndex) {
            let prefix = remaining[..<match.range.lowerBound]
            var group = [match.source]
            remaining = remaining[match.range.upperBound...]
            while let next = earliest(from: remaining.startIndex),
                  remaining[..<next.range.lowerBound].unicodeScalars.allSatisfy(Self.separatorCharacters.contains) {
                group.append(next.source)
                remaining = remaining[next.range.upperBound...]
            }
            let (cleaned, punct) = Self.tetherPunctuation(prefix: prefix, remaining: &remaining)
            rendered += cleaned + punct
            let number = numberByID[match.source.id] ?? nextNumber
            if numberByID[match.source.id] == nil { (numberByID[match.source.id], nextNumber) = (number, nextNumber + 1) }
            let directURL = "weibei-source://\(match.source.id.uuidString.lowercased())"
            direct[directURL] = match.source
            rendered += Self.markdownLink(Self.circledGlyph(for: number), url: directURL, title: Self.tooltipLabel(for: match.source, language: language))
            if group.count > 1 {
                let groupURL = "weibei-source-group://\(groupIndex)"
                groupIndex += 1
                let extras = Array(group.dropFirst())
                additional[groupURL] = extras
                rendered += " " + Self.markdownLink("+\(extras.count)", url: groupURL, title: extras.map { Self.tooltipLabel(for: $0, language: language) }.joined(separator: "；"))
            }
        }
        (markdown, sourcesByURL, additionalSourcesByURL) = (rendered + remaining, direct, additional)
    }

    public func contains(_ url: URL) -> Bool { sourcesByURL[url.absoluteString] != nil || additionalSourcesByURL[url.absoluteString] != nil }
    public func source(for url: URL) -> AgentReplySource? { sourcesByURL[url.absoluteString] }
    public func additionalSources(for url: URL) -> [AgentReplySource] { additionalSourcesByURL[url.absoluteString] ?? [] }
    public func additionalSources(for urlString: String) -> [AgentReplySource] { additionalSourcesByURL[urlString] ?? [] }
    public static func linkTitles(in markdown: String) -> [String: String] {
        guard markdown.contains("weibei-source") else { return [:] }
        var titles: [String: String] = [:]
        for match in sourceLinkScanRegex.matches(in: markdown, range: NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)) {
            guard let destRange = Range(match.range(at: 4), in: markdown),
                  let titleRange = Range(match.range(at: 5), in: markdown) ?? Range(match.range(at: 6), in: markdown) else { continue }
            let (dest, rawTitle) = (String(markdown[destRange]), String(markdown[titleRange]))
            let title = rawTitle.contains("\\")
                ? titleUnescapeRegex.stringByReplacingMatches(in: rawTitle, range: NSRange(rawTitle.startIndex..<rawTitle.endIndex, in: rawTitle), withTemplate: "$1")
                : rawTitle
            if !title.isEmpty, let url = URL(string: dest), url.scheme == "weibei-source" || url.scheme == "weibei-source-group" { titles[dest] = title }
        }
        return titles
    }
    private static func tetherPunctuation(prefix: Substring, remaining: inout Substring) -> (Substring, String) {
        var trimmed = prefix
        while let last = trimmed.last, last.isWhitespace, !last.isNewline { trimmed = trimmed.dropLast() }
        if let last = trimmed.last, tetherablePunctuation.contains(last) { return (trimmed, "") }
        let lookahead = remaining.drop { $0.isWhitespace && !$0.isNewline }
        if let first = lookahead.first, tetherablePunctuation.contains(first) {
            remaining = lookahead.dropFirst()
            return (trimmed, String(first))
        }
        return (prefix, "")
    }
    public static func circledGlyph(for index: Int) -> String {
        let base: UInt32? = (1...20).contains(index) ? 0x2460 + UInt32(index - 1)
            : (21...35).contains(index) ? 0x3251 + UInt32(index - 21)
            : (36...50).contains(index) ? 0x32B1 + UInt32(index - 36) : nil
        return base.flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "[\(index)]"
    }
    private static func nextOccurrence(of label: String, in text: String, from start: String.Index, excluding literals: [Range<String.Index>]) -> Range<String.Index>? {
        var cursor = start
        while cursor < text.endIndex, let range = text.range(of: label, range: cursor..<text.endIndex) {
            if !literals.contains(where: { $0.overlaps(range) }) { return range }
            cursor = range.upperBound
        }
        return nil
    }
    private static func tooltipLabel(for source: AgentReplySource, language: WeiBeiInterfaceLanguage) -> String {
        source.positionLabel(language: language).map { "\(source.title) · \($0)" } ?? source.title
    }
    private static func markdownLink(_ label: String, url: String, title: String? = nil) -> String {
        let escaped = label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        guard let title, !title.isEmpty else { return "[\(escaped)](\(url))" }
        let escapedTitle = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "[\(escaped)](\(url) \"\(escapedTitle)\")"
    }
}

public enum AgentReplyActionKind: String, Codable, Hashable, Sendable { case writeNote, createRelation }
public enum AgentReplyActionState: String, Codable, Hashable, Sendable { case pending, executed, cancelled, failed }

public struct AgentReplyAction: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: AgentReplyActionKind
    public var state: AgentReplyActionState
    public var targetItemID, sourceItemID, proposedMarkdown, contextRevision, baselineContentDigest, resultContentDigest, failureMessage: String?
    public var evidence: [String]
    public var createdRelationID: UUID?
    public var createdAt, updatedAt: Date
    public init(
        id: UUID = UUID(), kind: AgentReplyActionKind, state: AgentReplyActionState = .pending,
        targetItemID: String? = nil, sourceItemID: String? = nil, proposedMarkdown: String? = nil,
        evidence: [String] = [], contextRevision: String? = nil, baselineContentDigest: String? = nil,
        resultContentDigest: String? = nil, createdRelationID: UUID? = nil, failureMessage: String? = nil,
        createdAt: Date = Date(), updatedAt: Date = Date()
    ) {
        (self.id, self.kind, self.state, self.targetItemID, self.sourceItemID) = (id, kind, state, targetItemID, sourceItemID)
        (self.proposedMarkdown, self.evidence, self.contextRevision, self.baselineContentDigest) = (proposedMarkdown, evidence, contextRevision, baselineContentDigest)
        (self.resultContentDigest, self.createdRelationID, self.failureMessage, self.createdAt, self.updatedAt) = (resultContentDigest, createdRelationID, failureMessage, createdAt, updatedAt)
    }
}

public struct AgentReplyMemoryUpdate: Codable, Hashable, Sendable {
    public var memoryIDs: [UUID]
    public var summary: String
    public var texts: [String]
    public init(memoryIDs: [UUID], summary: String, texts: [String] = []) { (self.memoryIDs, self.summary, self.texts) = (memoryIDs, summary, texts) }
    private enum CodingKeys: String, CodingKey { case memoryIDs, summary, texts }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (memoryIDs, summary, texts) = (try c.decode([UUID].self, forKey: .memoryIDs), try c.decode(String.self, forKey: .summary), try c.decodeIfPresent([String].self, forKey: .texts) ?? [])
    }
    public func revisions(for messageID: UUID, in memories: [LearningMemoryEntry]) -> [LearningMemoryRevisionRecord]? {
        let matches = memoryIDs.compactMap { id in memories.first { $0.id == id }?.revisions?.last { $0.messageID == messageID } }
        return matches.count == memoryIDs.count ? matches : nil
    }
}

public struct AgentReplyProfileUpdate: Codable, Hashable, Sendable {
    public var entryIDs: [UUID]
    public var summary: String
    public var texts: [String]
    public init(entryIDs: [UUID], summary: String, texts: [String]) { (self.entryIDs, self.summary, self.texts) = (entryIDs, summary, texts) }
}

public struct AgentReplyOrigin: Codable, Hashable, Sendable {
    public var requestID, chatID: UUID
    public var courseID: UUID?
    public init(requestID: UUID, chatID: UUID, courseID: UUID?) { (self.requestID, self.chatID, self.courseID) = (requestID, chatID, courseID) }
}

public struct AgentVisualization: Identifiable, Codable, Hashable, Sendable {
    public var id, specJSON: String
    public var stateJSON: String? = nil
}

private enum AgentMessageRawJSON: Codable {
    case object([String: Self]), array([Self]), string(String), number(Decimal), bool(Bool), null
    private static let prettyEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Decimal.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([Self].self) { self = .array(v) }
        else { self = .object(try c.decode([String: Self].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .object(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .bool(v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    var rawJSONString: String { String(data: try! Self.prettyEncoder.encode(self), encoding: .utf8)! }
    var blockType: String {
        if case let .object(v) = self, v.count == 1, let key = v.keys.first { return key }
        return "未知类型"
    }
}

public enum AgentMessageContentBlock: Codable, Hashable, Sendable {
    case text(String), visualization(AgentVisualization), unavailable(type: String, rawJSON: String)
    private enum CodingKeys: String, CodingKey { case text, visualization }
    private enum ValueKeys: String, CodingKey { case value = "_0" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.text) { self = .text(try c.nestedContainer(keyedBy: ValueKeys.self, forKey: .text).decode(String.self, forKey: .value)) }
        else if c.contains(.visualization) { self = .visualization(try c.nestedContainer(keyedBy: ValueKeys.self, forKey: .visualization).decode(AgentVisualization.self, forKey: .value)) }
        else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown agent content block")) }
    }
    public func encode(to encoder: Encoder) throws {
        func encodeWrapped<T: Encodable>(_ value: T, key: CodingKeys) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            var v = c.nestedContainer(keyedBy: ValueKeys.self, forKey: key)
            try v.encode(value, forKey: .value)
        }
        switch self {
        case let .text(text): try encodeWrapped(text, key: .text)
        case let .visualization(visualization): try encodeWrapped(visualization, key: .visualization)
        case let .unavailable(_, rawJSON): try JSONDecoder().decode(AgentMessageRawJSON.self, from: Data(rawJSON.utf8)).encode(to: encoder)
        }
    }
}

public struct AgentToolActivity: Identifiable, Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case running, completed, failed, cancelled }
    public var id, name: String
    public var state: State
    public var detail, resultSummary: String?
    public var sourceURLs: [String]?
    public var textOffset: Int?
    public init(id: String, name: String, state: State, detail: String? = nil, sourceURLs: [String]? = nil, resultSummary: String? = nil, textOffset: Int? = nil) {
        (self.id, self.name, self.state, self.detail, self.sourceURLs, self.resultSummary, self.textOffset) = (id, name, state, detail, sourceURLs, resultSummary, textOffset)
    }
    public func merging(_ update: Self) -> Self {
        var next = update
        if update.name == "$web_activity", ["$web_search", "$web_open", "$web_find"].contains(name) { next.name = name }
        (next.detail, next.sourceURLs, next.resultSummary, next.textOffset) = (update.detail ?? detail, update.sourceURLs ?? sourceURLs, update.resultSummary ?? resultSummary, textOffset ?? update.textOffset)
        return next
    }
}

public struct AgentMessage: Identifiable, Codable, Hashable, Sendable {
    private struct LossyContentBlock: Decodable {
        let block: AgentMessageContentBlock
        let failed: Bool
        init(from decoder: Decoder) throws {
            if let valid = try? AgentMessageContentBlock(from: decoder) { (block, failed) = (valid, false) }
            else {
                let raw = try AgentMessageRawJSON(from: decoder)
                (block, failed) = (.unavailable(type: raw.blockType, rawJSON: raw.rawJSONString), true)
            }
        }
    }

    public var id: UUID
    public var role: AgentRole
    public var text: String
    public var contentBlocks: [AgentMessageContentBlock]
    public var source, retryQuestion: String?
    public var completionState: AgentReplyCompletionState
    public var sources: [AgentReplySource]
    public var actions: [AgentReplyAction]
    public var memoryUpdate: AgentReplyMemoryUpdate?
    public var profileUpdate: AgentReplyProfileUpdate?
    public var origin: AgentReplyOrigin?
    public var failureKind: AgentFailureKind?
    public var toolActivities: [AgentToolActivity] = []
    public var requestContext: AgentRequestContext?
    public var toolTrace: [String]
    public var createdAt: Date
    public init(
        id: UUID = UUID(), role: AgentRole, text: String, contentBlocks: [AgentMessageContentBlock] = [],
        source: String?, completionState: AgentReplyCompletionState = .completed,
        sources: [AgentReplySource] = [], actions: [AgentReplyAction] = [],
        memoryUpdate: AgentReplyMemoryUpdate? = nil, profileUpdate: AgentReplyProfileUpdate? = nil,
        origin: AgentReplyOrigin? = nil, failureKind: AgentFailureKind? = nil,
        retryQuestion: String? = nil, requestContext: AgentRequestContext? = nil,
        toolTrace: [String] = [], createdAt: Date = Date()
    ) {
        (self.id, self.role, self.text, self.contentBlocks, self.source) = (id, role, text, contentBlocks, source)
        (self.completionState, self.sources, self.actions, self.memoryUpdate, self.profileUpdate) = (completionState, sources, actions, memoryUpdate, profileUpdate)
        (self.origin, self.failureKind, self.retryQuestion, self.requestContext, self.toolTrace, self.createdAt) = (origin, failureKind, retryQuestion, requestContext, toolTrace, createdAt)
    }
    private enum CodingKeys: String, CodingKey {
        case id, role, text, contentBlocks, source, completionState, sources, actions
        case memoryUpdate, profileUpdate, origin, failureKind, retryQuestion, toolActivities, requestContext, toolTrace, createdAt
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (id, role, text) = (try c.decode(UUID.self, forKey: .id), try c.decode(AgentRole.self, forKey: .role), try c.decode(String.self, forKey: .text))
        var trace: [String]
        do { trace = try c.decodeIfPresent([String].self, forKey: .toolTrace) ?? [] }
        catch { trace = ["tool-trace:decode-failed"] }
        func lossy<T: Decodable>(_ type: T.Type, _ key: CodingKeys, _ marker: String) -> T? {
            do { return try c.decodeIfPresent(type, forKey: key) }
            catch {
                trace.append(marker)
                return nil
            }
        }
        contentBlocks = []
        if c.contains(.contentBlocks), (try? c.decodeNil(forKey: .contentBlocks)) == false {
            if var unkeyed = try? c.nestedUnkeyedContainer(forKey: .contentBlocks) {
                var keptUnavailable = false
                do {
                    while !unkeyed.isAtEnd {
                        let d = try unkeyed.decode(LossyContentBlock.self)
                        contentBlocks.append(d.block)
                        keptUnavailable = keptUnavailable || d.failed
                    }
                    if keptUnavailable { trace.append("reply-content-block:decode-failed") }
                } catch {
                    trace.append("reply-content:decode-failed")
                    contentBlocks = []
                }
            } else if let single = lossy(LossyContentBlock.self, .contentBlocks, "reply-content:decode-failed") {
                contentBlocks = [single.block]
                if single.failed { trace.append("reply-content-block:decode-failed") }
            }
        }
        source = lossy(String.self, .source, "reply-source:decode-failed")
        completionState = lossy(AgentReplyCompletionState.self, .completionState, "reply-state:decode-failed") ?? .completed
        sources = lossy([AgentReplySource].self, .sources, "reply-sources:decode-failed") ?? []
        actions = lossy([AgentReplyAction].self, .actions, "reply-actions:decode-failed") ?? []
        memoryUpdate = lossy(AgentReplyMemoryUpdate.self, .memoryUpdate, "reply-memory:decode-failed")
        profileUpdate = lossy(AgentReplyProfileUpdate.self, .profileUpdate, "reply-profile:decode-failed")
        origin = lossy(AgentReplyOrigin.self, .origin, "reply-origin:decode-failed")
        failureKind = lossy(AgentFailureKind.self, .failureKind, "reply-failure:decode-failed")
        retryQuestion = lossy(String.self, .retryQuestion, "reply-retry:decode-failed")
        toolActivities = try c.decodeIfPresent([AgentToolActivity].self, forKey: .toolActivities) ?? []
        requestContext = try c.decodeIfPresent(AgentRequestContext.self, forKey: .requestContext)
        (toolTrace, createdAt) = (trace, try c.decode(Date.self, forKey: .createdAt))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encode(text, forKey: .text)
        if !contentBlocks.isEmpty { try c.encode(contentBlocks, forKey: .contentBlocks) }
        try c.encodeIfPresent(source, forKey: .source)
        if completionState != .completed { try c.encode(completionState, forKey: .completionState) }
        if !sources.isEmpty { try c.encode(sources, forKey: .sources) }
        if !actions.isEmpty { try c.encode(actions, forKey: .actions) }
        try c.encodeIfPresent(memoryUpdate, forKey: .memoryUpdate)
        try c.encodeIfPresent(profileUpdate, forKey: .profileUpdate)
        try c.encodeIfPresent(origin, forKey: .origin)
        try c.encodeIfPresent(failureKind, forKey: .failureKind)
        try c.encodeIfPresent(retryQuestion, forKey: .retryQuestion)
        if !toolActivities.isEmpty { try c.encode(toolActivities, forKey: .toolActivities) }
        try c.encodeIfPresent(requestContext, forKey: .requestContext)
        if !toolTrace.isEmpty { try c.encode(toolTrace, forKey: .toolTrace) }
        try c.encode(createdAt, forKey: .createdAt)
    }
    public var isUsableAgentAnswer: Bool {
        role == .assistant && completionState != .generating
            && (failureKind == nil || (failureKind == .cancelled && completionState == .interrupted))
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || contentBlocks.contains { if case .visualization = $0 { true } else { false } })
    }
}

public struct PendingNoteWriteState: Codable, Hashable, Sendable { public init() {} }

public struct PersistedWorkspace: Codable, Sendable {
    public var lastWork: WorkspaceResumePoint?
    public var importedItems: [StudyItem]
    public var notesByItemID: [String: String]
    public var pendingNoteWritesByItemID: [String: PendingNoteWriteState]?
    public var noteBackingContentDigestsByItemID, materialNotePairings, noteMaterialPairings, coursePortableStateDigests: [String: String]?
    public var selectedItemID, activeNotebookItemID, courseLibraryRootPath, modelName, agentProviderID, agentBaseURL: String?
    public var appearanceModeRaw, interfaceLanguageRaw, interfaceTextScaleRaw: String?
    public var readerTabIDs: [String]?
    public var courses: [Course]?
    public var courseItemMemberships: [CourseItemMembership]?
    public var activeCourseID, activeStudySessionID: UUID?
    public var courseLibraryRootIdentity: ImportedFileIdentity?
    public var courseLibraryRootBookmarkData: Data?
    public var noteSourceLinks: [NoteSourceLink]?
    public var studyLocationsByItemID: [String: StudyLocation]?
    public var studyLocationsByCourseID: [String: [String: StudyLocation]]?
    public var courseResumePoints: [CourseResumePoint]?
    public var coursePortableStateRevisions: [String: UInt64]?
    public var dirtyPortableCourseIDs: [UUID]?
    public var learningMemoryStates: [ScopedLearningMemoryState]?
    public var courseKnowledgeProfiles: [CourseKnowledgeProfile]?
    public var learningMemoryScopeMigrationVersion, studySessionScopeMigrationVersion: Int?
    public var learningMemoryEntries: [LearningMemoryEntry]?
    public var learningMemoryRevision: UInt64?
    public var studySessions: [StudySession]?
    public var selectionAskThreads: [SelectionAskThread]?
    public var selectionRemarkRecords: [SelectionRemarkRecord]?
    public var threePaneOrder: [WorkspacePaneRole]?
    public var showReader, showAgent, showNotes, showDailyInspiration, adaptImportedDocumentColors: Bool?

    public init(
        lastWork: WorkspaceResumePoint? = nil, importedItems: [StudyItem] = [], notesByItemID: [String: String] = [:],
        pendingNoteWritesByItemID: [String: PendingNoteWriteState]? = nil, noteBackingContentDigestsByItemID: [String: String]? = nil,
        selectedItemID: String? = nil, readerTabIDs: [String]? = nil, activeNotebookItemID: String? = nil,
        courses: [Course]? = nil, courseItemMemberships: [CourseItemMembership]? = nil, activeCourseID: UUID? = nil,
        courseLibraryRootPath: String? = nil, courseLibraryRootIdentity: ImportedFileIdentity? = nil,
        courseLibraryRootBookmarkData: Data? = nil, noteSourceLinks: [NoteSourceLink]? = nil,
        materialNotePairings: [String: String]? = nil, noteMaterialPairings: [String: String]? = nil,
        studyLocationsByItemID: [String: StudyLocation]? = nil, studyLocationsByCourseID: [String: [String: StudyLocation]]? = nil,
        courseResumePoints: [CourseResumePoint]? = nil, coursePortableStateRevisions: [String: UInt64]? = nil,
        coursePortableStateDigests: [String: String]? = nil, dirtyPortableCourseIDs: [UUID]? = nil,
        learningMemoryStates: [ScopedLearningMemoryState]? = nil, courseKnowledgeProfiles: [CourseKnowledgeProfile]? = nil,
        learningMemoryScopeMigrationVersion: Int? = nil, learningMemoryEntries: [LearningMemoryEntry]? = nil,
        learningMemoryRevision: UInt64? = nil, studySessions: [StudySession]? = nil,
        studySessionScopeMigrationVersion: Int? = nil, activeStudySessionID: UUID? = nil,
        selectionAskThreads: [SelectionAskThread]? = nil, selectionRemarkRecords: [SelectionRemarkRecord]? = nil,
        modelName: String? = nil, agentProviderID: String? = nil, agentBaseURL: String? = nil,
        threePaneOrder: [WorkspacePaneRole]? = nil, showReader: Bool? = nil, showAgent: Bool? = nil,
        showNotes: Bool? = nil, showDailyInspiration: Bool? = nil, appearanceModeRaw: String? = nil,
        adaptImportedDocumentColors: Bool? = nil, interfaceLanguageRaw: String? = nil, interfaceTextScaleRaw: String? = nil
    ) {
        (self.lastWork, self.importedItems, self.notesByItemID, self.pendingNoteWritesByItemID, self.noteBackingContentDigestsByItemID) = (lastWork, importedItems, notesByItemID, pendingNoteWritesByItemID, noteBackingContentDigestsByItemID)
        (self.selectedItemID, self.readerTabIDs, self.activeNotebookItemID, self.courses, self.courseItemMemberships) = (selectedItemID, readerTabIDs, activeNotebookItemID, courses, courseItemMemberships)
        (self.activeCourseID, self.courseLibraryRootPath, self.courseLibraryRootIdentity, self.courseLibraryRootBookmarkData) = (activeCourseID, courseLibraryRootPath, courseLibraryRootIdentity, courseLibraryRootBookmarkData)
        (self.noteSourceLinks, self.materialNotePairings, self.noteMaterialPairings, self.studyLocationsByItemID, self.studyLocationsByCourseID) = (noteSourceLinks, materialNotePairings, noteMaterialPairings, studyLocationsByItemID, studyLocationsByCourseID)
        (self.courseResumePoints, self.coursePortableStateRevisions, self.coursePortableStateDigests, self.dirtyPortableCourseIDs) = (courseResumePoints, coursePortableStateRevisions, coursePortableStateDigests, dirtyPortableCourseIDs)
        (self.learningMemoryStates, self.courseKnowledgeProfiles, self.learningMemoryScopeMigrationVersion, self.learningMemoryEntries, self.learningMemoryRevision) = (learningMemoryStates, courseKnowledgeProfiles, learningMemoryScopeMigrationVersion, learningMemoryEntries, learningMemoryRevision)
        (self.studySessions, self.studySessionScopeMigrationVersion, self.activeStudySessionID, self.selectionAskThreads, self.selectionRemarkRecords) = (studySessions, studySessionScopeMigrationVersion, activeStudySessionID, selectionAskThreads, selectionRemarkRecords)
        (self.modelName, self.agentProviderID, self.agentBaseURL, self.threePaneOrder, self.showReader, self.showAgent) = (modelName, agentProviderID, agentBaseURL, threePaneOrder, showReader, showAgent)
        (self.showNotes, self.showDailyInspiration, self.appearanceModeRaw, self.adaptImportedDocumentColors, self.interfaceLanguageRaw, self.interfaceTextScaleRaw) = (showNotes, showDailyInspiration, appearanceModeRaw, adaptImportedDocumentColors, interfaceLanguageRaw, interfaceTextScaleRaw)
    }
}

public enum PageNavigator {
    public static func previous(_ index: Int) -> Int { max(index - 1, 0) }
    public static func next(_ index: Int, pageCount: Int) -> Int { min(index + 1, max(pageCount - 1, 0)) }
    public static func display(_ index: Int, pageCount: Int) -> String { "\(min(index + 1, max(pageCount, 1))) / \(max(pageCount, 1))" }
}

public enum TopBarLeadingInset {
    public static func value(isFullScreen: Bool) -> Double { isFullScreen ? 12 : 80 }
}

public enum PDFModeChipPresentation {
    public static func showsLabel(isExpanded: Bool) -> Bool { isExpanded }
    public static func fillOpacity(isExpanded: Bool, isHovering: Bool) -> Double { isExpanded ? 0.86 : (isHovering ? 0.78 : 0.66) }
    public static func strokeOpacity(isExpanded: Bool, isHovering: Bool) -> Double { isExpanded ? 0.58 : (isHovering ? 0.34 : 0.18) }
    public static func controlOpacity(isExpanded: Bool, isHovering: Bool) -> Double { isExpanded ? 0.94 : (isHovering ? 0.84 : 0.70) }
}

public struct ReaderSearchResult: Equatable, Identifiable {
    public let id, pageIndex: Int
    public let preview, location: String
    public let matchRange: NSRange
    public init(id: Int, pageIndex: Int, preview: String, location: String = "", matchRange: NSRange = NSRange(location: NSNotFound, length: 0)) {
        (self.id, self.pageIndex, self.preview, self.location, self.matchRange) = (id, pageIndex, preview, location, matchRange)
    }
}

public enum ReaderSearch {
    public static func matchIndex(current: Int, step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return current < 0 ? (step < 0 ? count - 1 : 0) : ((current % count + step % count) % count + count) % count
    }
    public static func preview(in text: String, around range: NSRange) -> String { snippet(in: text, around: range).text }
    public static func cleaned(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    public static func snippet(in text: String, around range: NSRange) -> (text: String, matchRange: NSRange) {
        let source = text as NSString
        guard range.location != NSNotFound, range.location <= source.length,
              range.length <= source.length - range.location else { return ("", NSRange(location: NSNotFound, length: 0)) }
        let (start, end) = (max(0, range.location - 8), min(source.length, range.location + range.length + 32))
        let slice = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let before = source.substring(with: NSRange(location: slice.location, length: range.location - slice.location))
        let match = source.substring(with: range)
        let after = source.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(slice) - NSMaxRange(range)))
        func compact(_ v: String) -> String {
            v.components(separatedBy: .newlines).filter { $0.trimmingCharacters(in: .whitespaces) != "." }
                .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let prefix = (start > 0 ? "…" : "") + compact(before)
        let sep = prefix.hasSuffix(" ") || prefix.hasSuffix("…") || prefix.isEmpty ? "" : " "
        let snippetText = prefix + sep + match + (after.first?.isWhitespace == true ? " " : "") + compact(after) + (end < source.length ? "…" : "")
        return (snippetText, NSRange(location: (prefix + sep).utf16.count, length: match.utf16.count))
    }
    public static func firstMatch(in text: String, query: String) -> NSRange? {
        let q = cleaned(query)
        guard !q.isEmpty else { return nil }
        let r = (text as NSString).range(of: q, options: [.caseInsensitive, .diacriticInsensitive])
        return r.location == NSNotFound ? nil : r
    }
    public static func matches(in text: String, query: String) -> [NSRange] {
        let q = cleaned(query)
        guard !q.isEmpty else { return [] }
        let source = text as NSString
        var (search, result) = (NSRange(location: 0, length: source.length), [NSRange]())
        while search.length > 0 {
            let found = source.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: search)
            guard found.location != NSNotFound else { break }
            result.append(found)
            let next = NSMaxRange(found)
            search = NSRange(location: next, length: source.length - next)
        }
        return result
    }
}

public enum LibraryNavigator {
    public static func adjacentID(in ids: [String], selectedID: String?, step: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let selectedID, let index = ids.firstIndex(of: selectedID) else { return ids[0] }
        return ids[(index + step + ids.count) % ids.count]
    }
}
