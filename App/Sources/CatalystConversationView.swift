import UIKit
import Combine
import SwiftUI
import WeiBeiCore
import MarkdownView
import MarkdownParser

struct CatalystConversationView: View {
    @EnvironmentObject private var store: WorkspaceStore
    private struct Citation {
        let sources: [AgentReplySource], point: CGPoint
    }
    @State private var citation: Citation?
    var wideTypography = false
    var bodyWidth: CGFloat? = nil
    var displayedMessages: [AgentMessage]? = nil
    var floatingThreadID: UUID? = nil
    var onContentHeight: (CGFloat) -> Void = { _ in }
    var onFocusComposer: () -> Void
    var onReadingMessage: (UUID?) -> Void

    var body: some View {
        Bridge(parent: self, workspace: store, streaming: store.streaming(in: floatingThreadID ?? store.activeStudySessionID))
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let citation {
                    Color.clear.frame(width: 1, height: 1)
                        .weiBeiChoicePanel(isPresented: Binding(get: { self.citation != nil }, set: { if !$0 { self.citation = nil } }), width: 296) {
                            AgentReplySourceList(sources: citation.sources) { source in
                                self.citation = nil
                                _ = store.openAgentReplySource(source)
                            }.padding(.vertical, 5)
                        }
                        .position(citation.point).allowsHitTesting(false)
                }
            }.onChange(of: floatingThreadID ?? store.activeStudySessionID) { _, _ in citation = nil }
    }

    private struct Bridge: UIViewControllerRepresentable {
        @Environment(\.weibeiReduceMotion) private var reduceMotion
        let parent: CatalystConversationView
        @ObservedObject var workspace: WorkspaceStore
        @ObservedObject var streaming: AgentStreamingState
        private let customAccent = WeiBeiThemeRuntime.customAccent

        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeUIViewController(context: Context) -> ConversationController {
            context.coordinator.makeController(parent: parent, workspace: workspace)
        }
        func updateUIViewController(_ controller: ConversationController, context: Context) {
            context.coordinator.sync(parent: parent, workspace: workspace, streaming: streaming, controller: controller,
                                     reduceMotion: reduceMotion, customAccent: customAccent)
        }
        static func dismantleUIViewController(_ controller: ConversationController, coordinator: Coordinator) { coordinator.stop() }
    }

    private struct ThemeKey: Equatable { let fontSize: CGFloat, appearance: WeiBeiAppearanceMode, customAccent: WeiBeiAccentColor? }

    @MainActor private final class Coordinator {
        static let emptyID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        struct SnapshotKey: Equatable { var revision: Int, sessionID: UUID?, streamingID: UUID?, streamingText: String }

        var presentCitation: (([AgentReplySource], CGPoint) -> Void)?
        weak var workspace: WorkspaceStore?
        var displayedSessionID: UUID?, requestedMessageID: UUID?, floatingThreadID: UUID?, themeKey: ThemeKey?
        private var searchMessage: UUID?, searchTerm: String?
        var previous: [UUID: AgentMessage] = [:], auxiliaryHosts: [String: CatalystHostingView] = [:]
        private var messageIndex: [UUID: Int] = [:], mainIndexDirty = true
        var pending: (session: StudySession, streamingOnlyID: UUID?)?, worker: Task<Void, Never>?
        var navigation: NSObjectProtocol?, imageContext: String?, messageSubscription: AnyCancellable?
        var messageRevision = 0, refreshAppearance = false, wideTypography = false, floatingMessages: [AgentMessage]?
        var lastSnapshot = SnapshotKey(revision: -1, sessionID: nil, streamingID: nil, streamingText: "")

        func makeController(parent: CatalystConversationView, workspace: WorkspaceStore) -> ConversationController {
            let c = ConversationController(fixtureMode: false)
            (c.usesWorkspaceChrome, c.isFloatingConversation, c.readingMessageChanged, c.contentHeightChanged) =
                (true, parent.floatingThreadID != nil, parent.onReadingMessage, parent.onContentHeight)
            c.openSource = { [weak workspace] in _ = workspace?.openAgentReplySource($0) }
            navigation = NotificationCenter.default.addObserver(forName: .weiBeiScrollAgentToMessage, object: nil, queue: .main) { [weak self, weak c] note in
                guard let id = note.object as? UUID else { return }
                let sessionID = note.userInfo?["sessionID"] as? UUID
                Task { @MainActor [weak self, weak c] in
                    if let sessionID, sessionID != (self?.floatingThreadID ?? self?.workspace?.activeStudySessionID) { return }
                    await c?.revealMessage(id)
                }
            }
            bind(workspace, controller: c)
            return c
        }

        func sync(parent: CatalystConversationView, workspace: WorkspaceStore, streaming: AgentStreamingState,
                  controller: ConversationController, reduceMotion: Bool, customAccent: WeiBeiAccentColor?) {
            presentCitation = { parent.citation = Citation(sources: $0, point: $1) }
            let floatingID = parent.floatingThreadID, targetID = floatingID ?? workspace.activeStudySessionID
            (controller.reduceMotion, controller.selectionActionTextScale, controller.isFloatingConversation, controller.reservesReplySpace,
             controller.workspaceBodyWidth, controller.readingMessageChanged, controller.contentHeightChanged, controller.interfaceLanguage,
             controller.view.backgroundColor, wideTypography) =
                (reduceMotion, workspace.interfaceTextScale.multiplier, floatingID != nil, floatingID == nil,
                 parent.bodyWidth, parent.onReadingMessage, parent.onContentHeight, workspace.interfaceLanguage, .clear, parent.wideTypography)
            let fontSize = (floatingID != nil ? AgentChatLayoutMetrics.floatingBodyFontSize : (parent.wideTypography ? 16.0 : 15.0))
                * workspace.interfaceTextScale.multiplier
            let nextTheme = ThemeKey(fontSize: fontSize, appearance: workspace.appearanceMode, customAccent: customAccent)
            var appearanceChanged = false
            if themeKey != nextTheme {
                themeKey = nextTheme
                appearanceChanged = controller.store.setTheme(.weiBei(fontSize: fontSize, appearance: workspace.appearanceMode))
                if appearanceChanged { controller.updateJumpToLatestAppearance(workspace.appearanceMode) }
            }
            let imgCtx = "\(workspace.currentMarkdownBaseURL?.absoluteString ?? "")|\(workspace.currentAttachmentDirectory?.path ?? "")"
            if imageContext != imgCtx {
                imageContext = imgCtx
                let h = MarkdownImageSchemeHandler()
                h.update(markdownBaseURLString: workspace.currentMarkdownBaseURL?.absoluteString ?? "",
                         attachmentDirectory: workspace.currentAttachmentDirectory,
                         appearanceMode: workspace.appearanceMode, interfaceLanguage: workspace.interfaceLanguage)
                controller.setImages(LabImages(loader: h))
            }
            controller.setAnswering(targetID.map { workspace.isAgentRunning(in: $0) } ?? false, status: streaming.activityText ?? "")
            let onFocus = parent.onFocusComposer
            controller.quoteText = { [weak workspace] text, messageID in
                guard let workspace, let targetID, workspace.addConversationQuote(text, messageID: messageID, in: targetID) else { return false }
                workspace.focusedPane = .agent
                onFocus()
                return true
            }
            let match = floatingID == nil ? workspace.chatSearch : nil
            let reveal = floatingID == nil ? (workspace.conversationRevealMessageID ?? match?.messageID) : workspace.selectionChatRevealMessageID
            let revealChanged = floatingID == nil ? (searchMessage != reveal || searchTerm != match?.query) : requestedMessageID != reveal
            if revealChanged { requestedMessageID = reveal }
            (searchMessage, searchTerm, floatingThreadID) = (reveal, match?.query, floatingID)
            let msgsChanged = parent.displayedMessages == nil ? lastSnapshot.revision != messageRevision : floatingMessages != parent.displayedMessages
            let nextSnap = SnapshotKey(revision: messageRevision, sessionID: targetID, streamingID: streaming.displayingMessageID, streamingText: streaming.text)
            let anyChanged = msgsChanged || lastSnapshot != nextSnap
            (lastSnapshot, floatingMessages) = (nextSnap, parent.displayedMessages)
            guard anyChanged || appearanceChanged || revealChanged else { return }

            var session = workspace.activeStudySession ?? StudySession(id: Self.emptyID, title: workspace.agentConversationSubtitle)
            (session.id, session.messages) = (floatingID ?? session.id, parent.displayedMessages ?? workspace.messages)
            var streamID: UUID?
            if let id = streaming.displayingMessageID, streaming.displayingChatID == targetID,
               let idx = session.messages.lastIndex(where: { $0.id == id }) {
                session.messages[idx] = streaming.applyingDisplayText(to: session.messages[idx])
                streamID = id
            }
            enqueue(session, streamingOnlyID: (msgsChanged || displayedSessionID != targetID) ? nil : streamID,
                    into: controller, refreshAppearance: appearanceChanged)
        }

        /// O(1) amortized lookup for CatalystMessageFooter without scanning store.messages per cell.
        func latestMessage(id: UUID, compact: Bool, sessionID: UUID?, fallback: AgentMessage) -> AgentMessage {
            guard let workspace else { return fallback }
            let msgs = compact ? workspace.conversationMessages(in: sessionID) : workspace.messages
            if (compact || !mainIndexDirty), let i = messageIndex[id], i < msgs.count, msgs[i].id == id { return msgs[i] }
            if !compact && !mainIndexDirty { return fallback }
            messageIndex.removeAll(keepingCapacity: true)
            for (i, msg) in msgs.enumerated() { messageIndex[msg.id] = i }
            if !compact { mainIndexDirty = false }
            return messageIndex[id].flatMap { $0 < msgs.count && msgs[$0].id == id ? msgs[$0] : nil } ?? fallback
        }

        func bind(_ workspace: WorkspaceStore, controller: ConversationController) {
            self.workspace = workspace
            messageSubscription = workspace.$messages.sink { [weak self] _ in
                self?.messageRevision += 1
                self?.mainIndexDirty = true
            }
            controller.auxiliaryView = { [weak self, weak workspace, weak controller] message in
                guard let self, let workspace, let original = message.original else { return UIView() }
                let sid = floatingThreadID ?? original.origin?.chatID, compact = floatingThreadID != nil
                let root = CatalystMessageFooter(
                    streaming: original.completionState == .generating ? workspace.streaming(in: sid) : inertAgentStreamingState,
                    sessionID: sid, wideTypography: wideTypography, compact: compact,
                    resolveMessage: { [weak self] in self?.latestMessage(id: original.id, compact: compact, sessionID: sid, fallback: original) ?? original },
                    plainText: { [weak message] in message?.copyableText ?? "" },
                    markdown: { [weak message] in message?.copyableMarkdown ?? "" },
                    onQuote: { [weak controller] text in controller?.quote(text, messageID: original.id) },
                    onHeight: { [weak controller, weak message] size in
                        DispatchQueue.main.async {
                            guard let controller, let message, message.original?.role != .user,
                                  abs(controller.bodyWidth - size.width) < 1 else { return }
                            controller.updateAuxiliaryHeight(size.height, for: message)
                        }
                    }
                ).environmentObject(workspace).environment(\.weiBeiTextScale, workspace.interfaceTextScale.multiplier)
                if let host = auxiliaryHosts[message.id] {
                    host.controller.rootView = AnyView(root)
                    return host
                }
                let host = CatalystHostingView(root)
                host.controller.safeAreaRegions = []
                auxiliaryHosts[message.id] = host
                if self.auxiliaryHosts.count > 36 {
                    self.auxiliaryHosts.keys.filter { $0 != message.id && self.auxiliaryHosts[$0]?.superview == nil }
                        .prefix(self.auxiliaryHosts.count - 36).forEach { self.auxiliaryHosts[$0] = nil }
                }
                return host
            }
            controller.store.workspaceAttachment = { [weak workspace] block, identifier, height in
                guard let workspace, let mid = UUID(uuidString: block.messageID) else { return UIView() }
                let initial = workspace.studySessions.lazy.flatMap(\.messages).first { $0.id == mid }?.contentBlocks ?? []
                return CatalystHostingView(AgentNativeContentAttachment(messageID: mid, identifier: identifier, initialBlocks: initial, onHeight: height).environmentObject(workspace))
            }
            controller.messageLink = { [weak self, weak workspace, weak controller] url, message in
                guard let workspace, let controller else { return }
                let pres = AgentReplySourceInlinePresentation(text: message.text, sources: message.sources, language: workspace.interfaceLanguage)
                if let source = pres.source(for: url) { return _ = workspace.openAgentReplySource(source) }
                let extras = pres.additionalSources(for: url)
                if !extras.isEmpty {
                    let index = controller.messages.firstIndex { $0.original?.id == message.id }
                    let cell = index.flatMap { controller.collection.cellForItem(at: IndexPath(item: $0, section: 0)) }
                    let frame = cell.map { $0.convert($0.bounds, to: controller.view).intersection(controller.view.bounds) } ?? .zero
                    let point = controller.tappedLinkPoint ?? CGPoint(x: frame.midX, y: max(0, frame.minY))
                    self?.presentCitation?(extras, point)
                    return
                }
                let payload = url.scheme.map { String(url.absoluteString.dropFirst($0.count + 1)).removingPercentEncoding ?? url.path } ?? url.path
                switch url.scheme?.lowercased() {
                case "weibei-note": workspace.openOrCreateWikiNote(title: payload)
                case "weibei-source": workspace.openSourceReference(payload)
                case _ where url.isFileURL: _ = CatalystDesktopWindow.shared.open(url)
                case "https", "http", "mailto": UIApplication.shared.open(url)
                default: break
                }
            }
        }

        func enqueue(_ session: StudySession, streamingOnlyID: UUID?, into controller: ConversationController, refreshAppearance: Bool) {
            self.refreshAppearance = self.refreshAppearance || refreshAppearance
            pending = (session, (pending == nil || pending?.streamingOnlyID == streamingOnlyID) ? streamingOnlyID : nil)
            guard worker == nil else { return }
            worker = Task { [weak self, weak controller] in
                guard let self, let controller else { return }
                while let item = pending, !Task.isCancelled {
                    pending = nil
                    let session = item.session
                    if displayedSessionID != session.id {
                        auxiliaryHosts.removeAll()
                        await controller.showSession(session, animateFirstTurn: displayedSessionID != nil && previous.isEmpty && session.messages.contains { $0.completionState == .generating })
                        (displayedSessionID, previous) = (session.id, Dictionary(uniqueKeysWithValues: session.messages.map { ($0.id, $0) }))
                    } else if let sid = item.streamingOnlyID, let msg = session.messages.last(where: { $0.id == sid }) {
                        // Streaming tick fast path: update only the active message; no Set or Dict rebuild.
                        if previous[sid] != msg {
                            previous[sid] = msg
                            await controller.display(msg, streaming: msg.completionState == .generating)
                        }
                    } else {
                        controller.updateSavedHistory(session.messages)
                        if session.messages.count(where: { self.previous[$0.id] != nil }) < previous.count {
                            let existingIDs = Set(session.messages.map(\.id))
                            controller.removeMessages(except: existingIDs)
                            previous = previous.filter { existingIDs.contains($0.key) }
                        }
                        let loaded = Set(controller.messages.map(\.id))
                        for v in session.messages where previous[v.id] != v {
                            guard !Task.isCancelled else { break }
                            let isNew = previous[v.id] == nil
                            previous[v.id] = v
                            if loaded.contains(v.id.uuidString) || isNew { await controller.display(v, streaming: v.completionState == .generating) }
                        }
                    }
                    if self.refreshAppearance {
                        self.refreshAppearance = false
                        await controller.refreshAppearance()
                    }
                    if let id = requestedMessageID, session.messages.contains(where: { $0.id == id }) {
                        requestedMessageID = nil
                        await controller.revealMessage(id, matching: searchTerm)
                        if floatingThreadID == nil, workspace?.conversationRevealMessageID == id { workspace?.conversationRevealMessageID = nil }
                        if floatingThreadID != nil, workspace?.selectionChatRevealMessageID == id { workspace?.selectionChatRevealMessageID = nil }
                    }
                }
                worker = nil
            }
        }

        func stop() {
            if let floatingThreadID { workspace?.landAgentStreamingDisplayImmediately(in: floatingThreadID) }
            auxiliaryHosts.removeAll()
            worker?.cancel()
            if let navigation { NotificationCenter.default.removeObserver(navigation) }
            (messageSubscription, worker, pending, navigation) = (nil, nil, nil, nil)
        }
        deinit { if let navigation { NotificationCenter.default.removeObserver(navigation) } }
    }
}

private struct CatalystMessageFooter: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @ObservedObject var streaming: AgentStreamingState
    let sessionID: UUID?, wideTypography: Bool, compact: Bool
    let resolveMessage: () -> AgentMessage, plainText: () -> String, markdown: () -> String, onQuote: (String) -> Void, onHeight: (CGSize) -> Void

    var body: some View {
        let current = streaming.applyingDisplayText(to: resolveMessage())
        let text = (streaming.isDisplaying(current.id) && !streaming.text.isEmpty) ? streaming.text : current.text
        let showThinking = current.completionState == .generating && !current.toolActivities.contains { $0.state == .running }
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 8) {
            if current.role == .user {
                AgentBubble(message: current, isChatWideTypography: wideTypography, compact: compact)
                    .contextMenu { Button { onQuote(text) } label: { Label(store.ui("引用到输入框", "Quote into the input"), systemImage: "text.quote") } }
            } else if compact && WorkspaceStore.isAgentFailureMessage(text) {
                FloatingSelectionMessageBubble(message: current, text: text, isError: true)
            } else {
                if showThinking { AgentThinkingIndicator(activityText: streaming.activityText, chatWideTypography: wideTypography, compact: compact) }
                AgentBubble(message: current, isChatWideTypography: wideTypography, showsBody: false, compact: compact,
                            plainText: plainText, markdown: markdown, onQuote: onQuote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onHeight($0) }
        .onChange(of: reduceMotion, initial: true) { _, enabled in if compact { store.setAgentStreamingReduceMotion(enabled, in: sessionID) } }
    }
}

/// Native Markdown for standalone rich-answer surfaces.
struct CatalystMessageMarkdown: UIViewRepresentable {
    var markdown: String, fontSize: CGFloat, appearanceMode: WeiBeiAppearanceMode, openLink: (URL) -> Void
    private let customAccent = WeiBeiThemeRuntime.customAccent

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MarkdownTextView { context.coordinator.makeView() }
    func updateUIView(_ view: MarkdownTextView, context: Context) {
        view.linkHandler = { value, _, _ in
            if case let .url(url) = value { openLink(url) }
            else if case let .string(str) = value, let url = URL(string: str) { openLink(url) }
        }
        context.coordinator.update(view, markdown: markdown, fontSize: fontSize, appearance: appearanceMode, customAccent: customAccent)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MarkdownTextView, context: Context) -> CGSize? {
        context.coordinator.sizeThatFits(proposedWidth: proposal.width, view: uiView)
    }

    private final class MeasuringTextView: SourceCitationMarkdownView {
        var onSizeInvalidation: (() -> Void)?
        override func invalidateIntrinsicContentSize() {
            super.invalidateIntrinsicContentSize()
            onSizeInvalidation?()
        }
    }

    @MainActor final class Coordinator {
        private struct RenderKey: Equatable { let markdown: String, fontSize: CGFloat, appearance: WeiBeiAppearanceMode, customAccent: WeiBeiAccentColor? }
        var isMeasuring = false, measurement = NativeMarkdownMeasurement(), citationTitles: [String: String] = [:]
        private var lastKey: RenderKey?, citationTooltips: SourceCitationTooltips?

        func makeView() -> MarkdownTextView {
            let view = MeasuringTextView()
            (view.onSizeInvalidation, view.throttleInterval) = ({ [weak self] in if let self, !isMeasuring { measurement.invalidate() } }, nil)
            citationTooltips = SourceCitationTooltips(view: view, container: { [weak view] in view }, titles: { [weak self] in self?.citationTitles ?? [:] })
            return view
        }
        func update(_ view: MarkdownTextView, markdown: String, fontSize: CGFloat, appearance: WeiBeiAppearanceMode,
                    customAccent: WeiBeiAccentColor? = WeiBeiThemeRuntime.customAccent) {
            let key = RenderKey(markdown: markdown, fontSize: fontSize, appearance: appearance, customAccent: customAccent)
            guard lastKey != key else { return }
            lastKey = key
            measurement.invalidate()
            citationTitles = AgentReplySourceInlinePresentation.linkTitles(in: markdown)
            let theme = MarkdownTheme.weiBei(fontSize: fontSize, appearance: appearance)
            view.setContentImmediately(MarkdownContent(parserResult: MarkdownParser().parse(markdown), theme: theme), theme: theme)
            view.invalidateIntrinsicContentSize()
        }
        func sizeThatFits(proposedWidth: CGFloat?, view: MarkdownTextView) -> CGSize? {
            isMeasuring = true
            defer { isMeasuring = false }
            return measurement.sizeThatFits(proposedWidth: proposedWidth, viewWidth: view.bounds.width) { view.boundingSize(for: $0).height }
        }
    }
}

struct CatalystRichAnswer: View {
    let markdown: String, fontSize: CGFloat, appearanceMode: WeiBeiAppearanceMode
    let messageID: UUID?, contentBlocks: [AgentMessageContentBlock], openLink: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(AgentAnswerMarkdownSegments.split(markdown).enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let text): CatalystMessageMarkdown(markdown: text, fontSize: fontSize, appearanceMode: appearanceMode, openLink: openLink)
                case .attachment(let id):
                    if let messageID { AgentNativeContentAttachment(messageID: messageID, identifier: id, initialBlocks: contentBlocks, onHeight: { _ in }) }
                }
            }
        }
    }
}
