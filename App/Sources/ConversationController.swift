import UIKit
import WeiBeiCore
import Litext
import MarkdownView
import QuartzCore

enum CatalystInterfaceCopy {
    static var language: WeiBeiInterfaceLanguage = .chinese
    static func text(_ chinese: String, _ english: String) -> String { language.text(chinese, english) }
}

final class ConversationController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    var tappedLinkPoint: CGPoint?
    let fixtureMode: Bool
    var usesWorkspaceChrome = false, isFloatingConversation = false, reduceMotion = false, reservesReplySpace = false
    var auxiliaryView: ((LabMessage) -> UIView)?, messageLink: ((URL, AgentMessage) -> Void)?
    var interfaceLanguage: WeiBeiInterfaceLanguage = .chinese {
        didSet {
            CatalystInterfaceCopy.language = interfaceLanguage
            latest.accessibilityLabel = interfaceLanguage.text("回到最新消息", "Jump to latest")
            guard isViewLoaded else { return }
            collection.accessibilityLabel = interfaceLanguage.text("会话消息列表", "Conversation messages")
            updateSelectionActionsAppearance()
        }
    }
    var quoteText: ((String, UUID?) -> Bool)?, readingMessageChanged: ((UUID?) -> Void)?, contentHeightChanged: ((CGFloat) -> Void)?
    var submitQuestion: ((String) -> Bool)?, stopAnswer: (() -> Void)?
    var openSource: ((AgentReplySource) -> Void)?, openWorkspace: ((Int) -> Void)?, toggleWorkspace: (() -> Void)?, saveNote: ((String) -> Void)?

    let store = ContentStore(), flow = ConversationLayout(), input = UITextView(), selectionActions = ConversationSelectionActions(), metrics = LabMetrics()
    lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: flow)
    lazy var selection = ConversationSelection(controller: self)

    private let toolbar = UIStackView(), status = UILabel(), send = UIButton(type: .system), latest = UIButton(type: .custom), selectionPress = PrimarySelectionPressObserver()
    private var loadingSession = false, answering = false, layoutTransaction = false, changeScheduled = false, layoutRefreshScheduled = false, settleRefreshPending = false
    private var lastReadingMessageID: UUID?, savedHistory: [AgentMessage] = [], preparation: Task<Void, Never>?, replay: Task<Void, Never>?
    private var scenarioGeneration = 0, scenario = "rich", earlier = 0, laidOutWidth: CGFloat = 0, convergenceGeneration = 0, convergenceElapsed: Double = 0
    private var selectionCopyFeedbackTask: Task<Void, Never>?, pendingChanges: [String: PreparedBlock] = [:], convergence: WidthConvergence?, dragAnchor: Anchor?
    private(set) var messages: [LabMessage] = [], followsLatest = true, bodyWidth: CGFloat = 680, jumpToLatestAppearance: WeiBeiAppearanceMode = .paper
    var maximumBodyWidth: CGFloat = 760
    var hoverTitleScale: CGFloat? { didSet { if hoverTitleScale != oldValue { viewIfLoaded?.setNeedsLayout() } } }
    var workspaceBodyWidth: CGFloat? { didSet { if workspaceBodyWidth != oldValue { viewIfLoaded?.setNeedsLayout() } } }
    var selectionActionTextScale: CGFloat = 1 { didSet { if isViewLoaded, selectionActionTextScale != oldValue { updateSelectionActionsAppearance() } } }

    init(fixtureMode: Bool = false) {
        self.fixtureMode = fixtureMode
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    deinit { convergence?.stop() }

    private func setSendButton(stopping: Bool, label: String) {
        send.setImage(UIImage(systemName: stopping ? "stop.circle.fill" : "arrow.up.circle.fill"), for: .normal)
        send.accessibilityLabel = label
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WeiBeiNativePalette.paper(for: jumpToLatestAppearance)
        (collection.backgroundColor, collection.dataSource, collection.delegate, collection.alwaysBounceVertical, collection.keyboardDismissMode, collection.accessibilityLabel) =
            (.clear, self, self, true, .none, interfaceLanguage.text("会话消息列表", "Conversation messages"))
        configurePaneTopScrollEdges(in: collection)
        collection.register(MessageCell.self, forCellWithReuseIdentifier: "message")
        (flow.itemHeight, flow.onContentHeightChanged, flow.replyStartSection) = (
            { [weak self] in self?.itemHeight(at: $0) ?? 0 }, { [weak self] in self?.contentHeightChanged?($0) },
            { [weak self] in (self?.reservesReplySpace == true) ? self?.messages.lastIndex { $0.original?.role == .user } : nil })
        [toolbar, status, collection, input, send, latest, selectionActions].forEach(view.addSubview)

        (selectionPress.pressed, selectionPress.moved, selectionPress.released) = (
            { [weak self] pt, target in self?.selection.beginInteraction(at: pt, hitView: target) },
            { [weak self] in self?.selection.moveInteraction(at: $0) }, { [weak self] in self?.selection.endInteraction() })
        collection.addGestureRecognizer(selectionPress)
        selection.changed = { [weak self] in
            guard let self else { return }
            selectionCopyFeedbackTask?.cancel()
            selectionActions.copyFeedback = .none
            updateSelectionActions()
        }
        (selection.geometryChanged, selectionActions.copySelectedText, selectionActions.quoteSelectedText) = (
            { [weak self] in self?.updateSelectionActions() },
            { [weak self] in self?.copySelection(dismissingSelection: true) }, { [weak self] in self?.quoteSelection() })
        NotificationCenter.default.addObserver(self, selector: #selector(selectionPanelGeometryDidChange),
                                               name: ConversationSelectionPanelProbe.PanelView.geometryDidChange, object: nil)
        setupStandaloneControls()
        latest.setImage(UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        (latest.accessibilityLabel, latest.accessibilityIdentifier, latest.isHidden,
         latest.layer.cornerRadius, latest.layer.borderWidth, latest.layer.shadowOpacity, latest.layer.shadowRadius, latest.layer.shadowOffset) =
            ("回到最新消息", "chat-scroll-to-latest", true, 17, 1, 0.14, 9, CGSize(width: 0, height: 2))
        updateJumpToLatestAppearance(.paper)
        latest.addAction(UIAction { [weak self] _ in self?.scrollToLatest() }, for: .touchUpInside)
        if usesWorkspaceChrome {
            collection.contentInsetAdjustmentBehavior = .never
            [toolbar, status, input, send].forEach { $0.isHidden = true }
        }

        (store.changed, store.saveNote, store.interaction) = (
            { [weak self] in self?.contentChanged($0) }, { [weak self] in self?.saveNote?($0) }, { [weak self] in self?.selection.bind($0) })
        store.openLink = { [weak self] url, messageID in
            guard let self else { return }
            if let message = messages.first(where: { $0.id == messageID })?.original, let handler = messageLink { handler(url, message) }
            else { open(url) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(imageDidLoad(_:)), name: LabImages.didLoad, object: nil)
    }

    private func setupStandaloneControls() {
        (toolbar.spacing, toolbar.alignment) = (16, .center)
        let title = UILabel(), menu = UIButton(type: .system)
        (title.text, title.font) = ("对话", .systemFont(ofSize: 18, weight: .semibold))
        menu.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        (menu.accessibilityLabel, menu.showsMenuAsPrimaryAction) = ("会话操作", true)
        menu.widthAnchor.constraint(equalToConstant: 30).isActive = true
#if WEIBEI_ACCEPTANCE_CHECKS
        if fixtureMode {
            (title.text, menu.accessibilityLabel) = ("会话实验", "样本与验证")
            let items: [(String, () -> Void)] = [
                ("长历史 · 240 条起步", { [weak self] in self?.loadScenario("history") }),
                ("单条长回答 · 140 节", { [weak self] in self?.loadScenario("long") }),
                ("富内容与桌面操作", { [weak self] in self?.loadScenario("rich") }),
                ("开始固定流式重放", { [weak self] in self?.startReplay() }), ("运行必要行为检查", { [weak self] in self?.runChecks() }),
                ("采样连续滚动与热回看", { [weak self] in self?.sampleScroll() }), ("导出本次性能记录", { [weak self] in self?.exportEvidence() })
            ]
            menu.menu = UIMenu(children: items.map { title, fn in UIAction(title: title) { _ in fn() } })
        }
#endif
        func iconButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> UIButton {
            let btn = UIButton(type: .system)
            btn.setImage(UIImage(systemName: symbol), for: .normal)
            btn.accessibilityLabel = title
            btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
            return btn
        }
        [iconButton("阅读区", "sidebar.left") { [weak self] in self?.toggleWorkspace?() }, title,
         iconButton("载入更早记录", "clock.arrow.circlepath") { [weak self] in self?.prependHistory() }, menu].forEach(toolbar.addArrangedSubview)
        (status.font, status.textColor, status.text) = (.systemFont(ofSize: 12), .secondaryLabel, "选择资料或直接开始对话")
        (input.font, input.backgroundColor, input.layer.cornerRadius, input.textContainerInset, input.accessibilityLabel) =
            (.systemFont(ofSize: 16), .secondarySystemBackground, 8, UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10), "输入问题，⌘回车发送")
        setSendButton(stopping: false, label: "发送问题")
        send.addTarget(self, action: #selector(sendPressed), for: .touchUpInside)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
#if WEIBEI_ACCEPTANCE_CHECKS
        if fixtureMode, messages.isEmpty, preparation == nil {
            loadScenario("rich")
            if AppDelegate.checksConversation {
                Task {
                    await preparation?.value
                    runChecks { exit($0 ? 0 : 1) }
                }
            }
        }
#endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0 else { return }
        let topInset = usesWorkspaceChrome && !isFloatingConversation
            ? CatalystPaneToolbarPlacement.contentInset(in: view, titleScale: hoverTitleScale) : 0
        let topInsetChanged = flow.topInset != topInset
        if topInsetChanged { flow.topInset = topInset }
        let nextWidth = min(width, usesWorkspaceChrome ? (workspaceBodyWidth ?? max(1, min(960, width - 24))) : max(240, min(maximumBodyWidth, width - 56)))
        let widthChanged = nextWidth != bodyWidth, resized = widthChanged || laidOutWidth != width
        let viewportChanged = usesWorkspaceChrome && collection.bounds.height != view.bounds.height
        let follow = followsLatest && !selection.hasSelection
        let anchor = laidOutWidth > 0 && !follow && (resized || viewportChanged || topInsetChanged) ? (dragAnchor ?? captureAnchor()) : nil
        if widthChanged, let anchor { dragAnchor = anchor }
        let started = CACurrentMediaTime(), wasUpdating = layoutTransaction
        if resized || topInsetChanged || viewportChanged {
            (layoutTransaction, bodyWidth) = (true, nextWidth)
            if widthChanged {
                if laidOutWidth > 0 { reflowVisibleParagraphs() }
                else { messages.forEach { $0.blocks.forEach { b in autoreleasepool { _ = store.measure(b, width: bodyWidth) } } } }
            }
            let inset = max(0, (width - bodyWidth) / 2)
            (flow.sectionInset, flow.itemWidth) = (UIEdgeInsets(top: 14, left: inset, bottom: 10, right: inset), bodyWidth)
            flow.invalidateLayout()
        }
        if !usesWorkspaceChrome {
            (toolbar.frame, status.frame, input.frame, send.frame) = (
                CGRect(x: 28, y: 12, width: min(width - 56, 370), height: 34), CGRect(x: 28, y: 48, width: width - 56, height: 24),
                CGRect(x: 24, y: view.bounds.height - 112, width: width - 88, height: 88), CGRect(x: width - 56, y: view.bounds.height - 90, width: 40, height: 40))
        }
        collection.frame = usesWorkspaceChrome ? view.bounds : CGRect(x: 0, y: 78, width: width, height: max(100, view.bounds.height - 202))
        latest.frame = CGRect(x: max(0, width - 42), y: max(0, collection.frame.maxY - 44), width: 34, height: 34)
        if resized || topInsetChanged || viewportChanged {
            collection.layoutIfNeeded()
            if follow && !messages.isEmpty { scrollToLatest() }
            else if let anchor { restore(anchor) }
            layoutTransaction = wasUpdating
            if laidOutWidth > 0 { metrics.record("resize_ms", (CACurrentMediaTime() - started) * 1000) }
            scheduleWidthConvergence()
        }
        laidOutWidth = width
        updateSelectionActions()
    }

    private func reflowVisibleParagraphs() {
        var region = collection.bounds
        region.size.height *= 1.2
        for attrs in flow.layoutAttributesForElements(in: region) ?? [] {
            let p = attrs.indexPath
            guard p.section < messages.count, p.item >= 1 else { continue }
            if p.item > messages[p.section].blocks.count {
                if let cell = collection.cellForItem(at: p) as? MessageCell, let host = cell.auxiliary as? CatalystHostingView {
                    measureQuestion(messages[p.section], in: host)
                }
                continue
            }
            let block = messages[p.section].blocks[p.item - 1]
            if block.width != bodyWidth { autoreleasepool { _ = store.measure(block, width: bodyWidth) } }
        }
    }

    private func stopConvergence() {
        convergence?.stop()
        convergence = nil
    }
    private func scheduleWidthConvergence() {
        stopConvergence()
        convergenceGeneration &+= 1
        let generation = convergenceGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, generation == convergenceGeneration, convergence == nil else { return }
            dragAnchor = nil
            guard hasStaleParagraphWidths else {
                if settleRefreshPending {
                    settleRefreshPending = false
                    performLayoutRefresh()
                }
                return
            }
            (settleRefreshPending, convergenceElapsed) = (false, 0)
            convergence = WidthConvergence { [weak self] in self?.convergeWidthSlice() }
        }
    }

    private func convergeWidthSlice() {
        let started = CACurrentMediaTime(), firstVisible = collection.indexPathsForVisibleItems.min()?.section ?? 0
        for section in messages.indices.sorted(by: { abs($0 - firstVisible) < abs($1 - firstVisible) }) {
            for block in messages[section].blocks where block.width != bodyWidth {
                if CACurrentMediaTime() - started > 0.004 {
                    convergenceElapsed += (CACurrentMediaTime() - started) * 1000
                    return
                }
                autoreleasepool { _ = store.measure(block, width: bodyWidth) }
            }
        }
        convergenceElapsed += (CACurrentMediaTime() - started) * 1000
        stopConvergence()
        metrics.record("resize_convergence_ms", convergenceElapsed)
        convergenceElapsed = 0
        performLayoutRefresh()
    }

    var isConvergingWidth: Bool { convergence != nil }
    var hasStaleParagraphWidths: Bool { messages.contains { $0.blocks.contains { $0.width != bodyWidth } } }

    func requestLayoutRefresh() {
        if dragAnchor != nil {
            settleRefreshPending = true
            return
        }
        guard !layoutRefreshScheduled else { return }
        layoutRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in if let self, layoutRefreshScheduled { performLayoutRefresh() } }
    }

    private func performLayoutRefresh() {
        layoutRefreshScheduled = false
        guard isViewLoaded, !messages.isEmpty else { return }
        withAnchoredLayout { anchor in
            if let anchor, let s = messages.firstIndex(where: { $0.id == anchor.messageID }),
               anchor.item >= 1, anchor.item <= messages[s].blocks.count {
                _ = store.measure(messages[s].blocks[anchor.item - 1], width: bodyWidth)
            }
            flow.invalidateLayout()
        }
    }

    private func withAnchoredLayout(preserveFollow: Bool = true, follow overrideFollow: Bool? = nil, anchor overrideAnchor: Anchor?? = nil, _ work: (Anchor?) -> Void) {
        let follow = (overrideFollow ?? (preserveFollow && followsLatest)) && !selection.hasSelection
        let anchor = overrideAnchor ?? (follow ? nil : captureAnchor())
        let wasUpdating = layoutTransaction
        layoutTransaction = true
        work(anchor)
        collection.layoutIfNeeded()
        if follow { scrollToLatest() } else if let anchor { restore(anchor) }
        layoutTransaction = wasUpdating
    }

    private final class WidthConvergence {
        private var link: CADisplayLink?
        private let tick: () -> Void
        init(tick: @escaping () -> Void) {
            self.tick = tick
            link = CADisplayLink(target: self, selector: #selector(fire))
            link?.add(to: .main, forMode: .common)
        }
        @objc private func fire() { tick() }
        func stop() {
            link?.invalidate()
            link = nil
        }
        deinit { link?.invalidate() }
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { messages.count }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { messages[section].blocks.count + 2 }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "message", for: path) as! MessageCell
        configure(cell, at: path)
        return cell
    }
    private func reconfigureCell(at path: IndexPath) {
        if let cell = collection.cellForItem(at: path) as? MessageCell { configure(cell, at: path) }
    }

    func configure(_ cell: MessageCell, at path: IndexPath) {
        let message = messages[path.section]
        if path.item == 0 {
            cell.showHeader(message)
        } else if path.item <= message.blocks.count {
            let block = message.blocks[path.item - 1], stale = block.width != bodyWidth
            cell.show(body: store.view(for: block, width: bodyWidth))
            cell.body?.revealAppendedText(animated: message.state == .streaming && followsLatest, reduceMotion: reduceMotion)
            selection.paint(cell.body!)
            if stale { requestLayoutRefresh() }
        } else if let auxiliaryView, message.original != nil {
            let content = auxiliaryView(message)
            cell.showAuxiliary(content)
            if let host = content as? CatalystHostingView { measureQuestion(message, in: host) }
        } else {
            cell.showActions(message, copy: { UIPasteboard.general.string = message.copyableMarkdown },
                             quote: { [weak self] in self?.quote(message.copyableMarkdown, messageID: UUID(uuidString: message.id)) },
                             source: { [weak self] in
                                 if let source = message.original?.sources.first { self?.openSource?(source) } else { self?.openWorkspace?(0) }
                             })
        }
    }

    private func measureQuestion(_ message: LabMessage, in host: CatalystHostingView) {
        guard message.original?.role == .user, bodyWidth > 0 else { return }
        let size = host.controller.sizeThatFits(in: CGSize(width: bodyWidth, height: .greatestFiniteMagnitude))
        updateAuxiliaryHeight(size.height, for: message)
    }

    private func itemHeight(at path: IndexPath) -> CGFloat {
        guard path.section < messages.count else { return 0 }
        let m = messages[path.section]
        if path.item == 0 { return usesWorkspaceChrome ? 0 : 30 }
        if path.item > m.blocks.count { return usesWorkspaceChrome ? m.auxiliaryHeight : 42 }
        let index = path.item - 1
        return m.blocks[index].height + spacing(after: index, in: m.blocks)
    }

    // A heading belongs to the text below it. Keep the larger pause above
    // the heading, including when Markdown arrives in separate streaming blocks.
    private func spacing(after index: Int, in blocks: [PreparedBlock]) -> CGFloat {
        let normal = store.theme.spacings.paragraph
        if index + 1 < blocks.count, case .heading = blocks[index + 1].node {
            return normal + store.theme.spacings.headingBefore
        }
        if case .heading = blocks[index].node { return (normal * 0.7).rounded() }
        return normal
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
        (cell as? MessageCell)?.body?.saveInteractionState()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collection else { return }
        updateSelectionActions()
        guard !layoutTransaction else { return }
        followsLatest = distanceToBottom < 2 && !selection.hasSelection
        latest.isHidden = followsLatest || selection.hasSelection
        guard usesWorkspaceChrome else { return }
        if let path = collection.indexPathsForVisibleItems.min(),
           let id = UUID(uuidString: messages[path.section].id), lastReadingMessageID != id {
            lastReadingMessageID = id
            readingMessageChanged?(id)
        }
        if collection.contentOffset.y < 120 { prependSavedHistory() }
    }

    var distanceToBottom: CGFloat { max(0, collection.contentSize.height - collection.bounds.height - collection.contentOffset.y) }
    private func clampOffsetY(_ y: CGFloat) -> CGFloat { min(max(0, y), max(0, collection.contentSize.height - collection.bounds.height)) }
    private func resetSession(earlier: Int = 0) -> Int {
        preparation?.cancel()
        scenarioGeneration += 1
        (preparation, self.earlier, messages) = (nil, earlier, [])
        selection.clear()
        store.reset()
        collection.reloadData()
        return scenarioGeneration
    }

    private func prependBatch(start: Int, incoming: some Collection<LabMessage>, done: (() -> Void)? = nil) {
        let generation = scenarioGeneration
        preparation = Task { [weak self] in
            guard let self, !Task.isCancelled, generation == scenarioGeneration else { return }
            // Format each older message only when its turn to lay out arrives.
            // Don't eagerly run every history item through the formatter on open.
            var prepared: [LabMessage] = []
            prepared.reserveCapacity(incoming.count)
            for message in incoming {
                _ = await store.prepare(message, width: bodyWidth)
                guard !Task.isCancelled, generation == scenarioGeneration else { return }
                prepared.append(message)
            }
            // The session can change during any await above. Never bring back a
            // removed turn or substitute a superseded reply for the live text.
            if !fixtureMode && (earlier - start != prepared.count ||
                !prepared.elementsEqual(savedHistory[start..<earlier], by: { $0.original == $1 })) {
                preparation = nil
                prependSavedHistory()
                return
            }
            withAnchoredLayout { _ in
                self.messages.insert(contentsOf: prepared, at: 0)
                UIView.performWithoutAnimation { self.collection.performBatchUpdates { self.collection.insertSections(IndexSet(prepared.indices)) } }
            }
            (earlier, preparation) = (start, nil)
            done?()
        }
    }

    func prependHistory() {
#if WEIBEI_ACCEPTANCE_CHECKS
        if fixtureMode {
            guard preparation == nil, earlier > 0 else {
                status.text = "这个样本没有更早历史"
                return
            }
            let start = max(0, earlier - 80)
            status.text = "载入更早的 80 条…"
            return prependBatch(start: start, incoming: historyMessages(start..<earlier)) { [weak self] in
                if let self { status.text = "已载入 \(messages.count) 条 · 阅读位置保留" }
            }
        }
#endif
        prependSavedHistory()
    }

    @objc func sendPressed() {
#if WEIBEI_ACCEPTANCE_CHECKS
        if fixtureMode, replay != nil { return stopReplay() }
#endif
        if !fixtureMode, answering { return stopAnswer?() ?? () }
        guard input.markedTextRange == nil, !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
#if WEIBEI_ACCEPTANCE_CHECKS
        if fixtureMode {
            let text = input.text!
            input.text = ""
            return startReplay(question: text)
        }
#endif
        if submitQuestion?(input.text) == true { input.text = "" }
    }

    func showSession(_ session: StudySession, animateFirstTurn: Bool = false) async {
        loadViewIfNeeded()
        loadingSession = true
        defer { loadingSession = false }
        savedHistory = session.messages
        let firstPage = max(0, session.messages.count - 240)
        let generation = resetSession(earlier: session.messages.count)
        // Let the newest viewport paint before preparing the rest of the history.
        var initial: [LabMessage] = [], height: CGFloat = 0
        for value in savedHistory.dropFirst(firstPage).reversed() {
            let message = renderMessage(value)
            _ = await store.prepare(message, width: bodyWidth)
            guard generation == scenarioGeneration, !Task.isCancelled else { return }
            initial.append(message)
            height += message.blocks.enumerated().reduce(message.auxiliaryHeight) {
                $0 + $1.element.height + spacing(after: $1.offset, in: message.blocks)
            }
            if height >= max(collection.bounds.height, view.bounds.height) && value.role == .user { break }
            if height >= 2 * max(collection.bounds.height, view.bounds.height) { break }
        }
        messages = initial.reversed()
        earlier -= messages.count
        collection.reloadData()
        collection.layoutIfNeeded()
        scrollToLatest()
        if animateFirstTurn { messages.indices.forEach(animateInsertion(in:)) }
        status.text = session.title
        if earlier > firstPage {
            prependBatch(start: firstPage, incoming: savedHistory[firstPage..<earlier].lazy.map(renderMessage))
        }
    }

    private func renderMessage(_ value: AgentMessage) -> LabMessage {
        let started = CACurrentMediaTime()
        defer { metrics.record("workspace_format_ms", (CACurrentMediaTime() - started) * 1000) }
        let m = LabMessage(id: value.id.uuidString, author: value.role == .user ? "你" : "魏碑", markdown: value.text)
        (m.markdown, m.original, m.state) = (formattedMarkdown(value, memo: m.markdownMemo), value, .init(value.completionState))
        return m
    }

    private func formattedMarkdown(_ value: AgentMessage, memo: AgentMessageMarkdownMemo) -> String {
        if isFloatingConversation, WorkspaceStore.isAgentFailureMessage(value.text) { return "" }
        guard value.role == .assistant else { return usesWorkspaceChrome ? "" : value.text }
        let text = AgentNativeMessageContent.markdown(text: value.text, blocks: value.contentBlocks)
        return memo.outputs(text: text, sources: value.sources, language: interfaceLanguage, streaming: value.completionState == .generating).finalized
    }

    func setImages(_ images: LabImages) {
        guard store.images !== images else { return }
        store.images = images
        messages.forEach { $0.blocks.filter { !$0.imageSources.isEmpty }.forEach(contentChanged) }
    }

    func display(_ value: AgentMessage) async {
        let generation = scenarioGeneration
        if let message = messages.last(where: { $0.id == value.id.uuidString }) {
            let old = message.blocks, markdown = formattedMarkdown(value, memo: message.markdownMemo)
            if message.markdown != markdown { (message.markdown, message.revision) = (markdown, message.revision + 1) }
            (message.original, message.state) = (value, .init(value.completionState))
            if message.displayedRevision != message.revision || message.preparedTheme != store.themeRevision {
                guard await store.prepare(message, width: bodyWidth), generation == scenarioGeneration else { return }
                applyBlocks(message, previous: old)
            }
            refreshFooter(message)
        } else {
            let message = renderMessage(value)
            _ = await store.prepare(message, width: bodyWidth)
            guard generation == scenarioGeneration else { return }
            messages.append(message)
            UIView.performWithoutAnimation { collection.insertSections(IndexSet(integer: messages.count - 1)) }
            collection.layoutIfNeeded()
            if followsLatest || value.role == .user { scrollToLatest() }
            animateInsertion(in: messages.count - 1)
        }
    }

    private func animateInsertion(in section: Int) {
        let isQuestion = messages[section].original?.role == .user
        let duration = reduceMotion ? WeiBeiMotionTokens.durationSmExit : (isQuestion ? WeiBeiMotionTokens.durationLg : WeiBeiMotionTokens.durationMdExit)
        for path in collection.indexPathsForVisibleItems where path.section == section {
            guard let cell = collection.cellForItem(at: path) else { continue }
            let travel = isQuestion ? max(8, collection.bounds.maxY - cell.frame.maxY - 16) : 8
            (cell.contentView.alpha, cell.contentView.transform) = (0, reduceMotion ? .identity : CGAffineTransform(translationX: 0, y: travel))
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
                (cell.contentView.alpha, cell.contentView.transform) = (1, .identity)
            }
        }
    }

    func setAnswering(_ value: Bool, status text: String) {
        guard answering != value || status.text != text else { return }
        (answering, status.text) = (value, text)
        setSendButton(stopping: value, label: value ? "停止回答并保留正文" : "发送问题")
    }

    func updateJumpToLatestAppearance(_ appearance: WeiBeiAppearanceMode) {
        // Text and table cells still have the previous palette until refreshAppearance
        // has prepared them. Keep their paper underneath for that same interval.
        if usesWorkspaceChrome {
            if messages.isEmpty { view.backgroundColor = .clear }
            else if appearance != jumpToLatestAppearance, view.backgroundColor == .clear {
                view.backgroundColor = WeiBeiNativePalette.paper(for: jumpToLatestAppearance)
            }
        } else { view.backgroundColor = WeiBeiNativePalette.paper(for: appearance) }
        jumpToLatestAppearance = appearance
        let ink = WeiBeiNativePalette.ink(for: appearance)
        (latest.tintColor, latest.backgroundColor, latest.layer.borderColor, latest.layer.shadowColor) =
            (ink.withAlphaComponent(0.85), WeiBeiNativePalette.paperRaised(for: appearance),
             WeiBeiNativePalette.hairline(for: appearance).withAlphaComponent(0.6).cgColor, ink.cgColor)
        updateSelectionActionsAppearance()
    }

    func updateSavedHistory(_ values: [AgentMessage]) {
        savedHistory = values
        earlier = messages.first.flatMap { first in values.firstIndex { $0.id.uuidString == first.id } } ?? 0
    }

    func updateAuxiliaryHeight(_ height: CGFloat, for message: LabMessage) {
        guard height.isFinite, height > 0, message.auxiliaryHeight != ceil(height),
              messages.contains(where: { $0 === message }) else { return }
        message.auxiliaryHeight = ceil(height)
        requestLayoutRefresh()
    }

    func refreshAppearance() async {
        let generation = scenarioGeneration, follow = followsLatest, anchor = captureAnchor(), revision = store.themeRevision
        defer {
            if usesWorkspaceChrome, store.themeRevision == revision { view.backgroundColor = .clear }
        }
        for message in messages { guard await store.prepare(message, width: bodyWidth), generation == scenarioGeneration else { return } }
        withAnchoredLayout(follow: follow, anchor: anchor) { _ in
            if messages.enumerated().contains(where: { collection.numberOfItems(inSection: $0.offset) != $0.element.blocks.count + 2 }) { collection.reloadData() }
            collection.indexPathsForVisibleItems.forEach(reconfigureCell(at:))
            flow.invalidateLayout()
        }
    }

    func removeMessages(except ids: Set<UUID>) {
        let removed = IndexSet(messages.indices.filter { UUID(uuidString: messages[$0].id).map { !ids.contains($0) } ?? false })
        guard !removed.isEmpty else { return }
        withAnchoredLayout(preserveFollow: false) { _ in
            removed.reversed().forEach { messages.remove(at: $0) }
            UIView.performWithoutAnimation { collection.deleteSections(removed) }
        }
        selection.reconcileWithMessages()
    }

    func revealMessage(_ id: UUID, matching query: String? = nil) async {
        guard messages.contains(where: { $0.id == id.uuidString }) || savedHistory.contains(where: { $0.id == id }) else { return }
        let generation = scenarioGeneration
        while !messages.contains(where: { $0.id == id.uuidString }), earlier > 0 {
            prependSavedHistory()
            guard let preparation else { return }
            await preparation.value
            guard !Task.isCancelled, scenarioGeneration == generation else { return }
        }
        guard let section = messages.firstIndex(where: { $0.id == id.uuidString }) else { return }
        collection.layoutIfNeeded()
        let message = messages[section]
        let block = query.flatMap { word in message.blocks.firstIndex { $0.node.chatText.localizedCaseInsensitiveContains(word) } }
        let item = query == nil ? 0 : (message.original?.role == .user ? message.blocks.count + 1 : (block ?? 0) + 1)
        let path = IndexPath(item: item, section: section)
        guard let frame = collection.layoutAttributesForItem(at: path)?.frame else { return }
        collection.contentOffset.y = clampOffsetY(frame.minY - flow.topInset)
        if let query, !query.isEmpty {
            collection.layoutIfNeeded()
            if let cell = collection.cellForItem(at: path) as? MessageCell { highlight(query, in: cell) }
        }
        followsLatest = distanceToBottom < 2
        latest.isHidden = followsLatest
    }

    private func highlight(_ query: String, in cell: MessageCell) {
        func question(in view: UIView) -> UITextView? {
            if let field = view as? UITextView, field.accessibilityIdentifier == "chat-question-text" { return field }
            for subview in view.subviews {
                if let result = question(in: subview) { return result }
            }
            return nil
        }
        cell.layoutIfNeeded()
        var rect: CGRect?
        if let body = cell.body, let match = body.firstMatch(query) {
            rect = body.convert(match, to: cell)
        } else if let text = question(in: cell), let content = text.text {
            let range = (content as NSString).range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
            if range.location != NSNotFound, let start = text.position(from: text.beginningOfDocument, offset: range.location),
               let end = text.position(from: start, offset: range.length), let selection = text.textRange(from: start, to: end) {
                rect = text.convert(text.firstRect(for: selection), to: cell)
            }
        }
        let target = rect.flatMap { $0.isEmpty ? nil : $0 } ?? CGRect(x: 0, y: 0, width: cell.bounds.width, height: min(cell.bounds.height, 24))
        let top = cell.convert(target, to: collection).minY
        collection.contentOffset.y = clampOffsetY(top - flow.topInset - max(0, collection.bounds.height - flow.topInset) * 0.25)
        let marker = UIView(frame: target.insetBy(dx: -2, dy: -1))
        marker.isUserInteractionEnabled = false
        marker.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.34)
        marker.layer.cornerRadius = 3
        cell.contentView.addSubview(marker)
        UIView.animate(withDuration: reduceMotion ? 0 : 0.45, delay: 1.3, options: [.allowUserInteraction]) {
            marker.alpha = 0
        } completion: { _ in marker.removeFromSuperview() }
    }

    private func prependSavedHistory() {
        guard !loadingSession, preparation == nil, earlier > 0 else { return }
        let start = max(0, earlier - 80)
        prependBatch(start: start, incoming: savedHistory[start..<earlier].lazy.map(renderMessage))
    }

    private func applyBlocks(_ message: LabMessage, previous: [PreparedBlock]) {
        guard let section = messages.firstIndex(where: { $0 === message }) else { return }
        withAnchoredLayout { _ in
            let old = previous.count, new = message.blocks.count
            UIView.performWithoutAnimation {
                collection.performBatchUpdates {
                    if new > old { collection.insertItems(at: (old + 1...new).map { IndexPath(item: $0, section: section) }) }
                    if old > new { collection.deleteItems(at: (new + 1...old).map { IndexPath(item: $0, section: section) }) }
                    flow.invalidateLayout()
                }
            }
            for index in 0..<new where index >= old || previous[index] !== message.blocks[index] {
                reconfigureCell(at: IndexPath(item: index + 1, section: section))
            }
        }
    }

    private func refreshFooter(_ message: LabMessage) {
        if let section = messages.firstIndex(where: { $0 === message }) {
            reconfigureCell(at: IndexPath(item: message.blocks.count + 1, section: section))
        }
    }

    private func contentChanged(_ block: PreparedBlock) {
        guard messages.contains(where: { $0.blocks.contains(where: { $0 === block }) }) else { return }
        pendingChanges[block.id] = block
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { [weak self] in
            guard let self else { return }
            let changes = pendingChanges
            pendingChanges.removeAll()
            changeScheduled = false
            withAnchoredLayout { _ in
                for block in changes.values where self.messages.contains(where: { $0.blocks.contains(where: { $0 === block }) }) {
                    block.width = 0
                    let body = self.store.view(for: block, width: self.bodyWidth)
                    if case .markdown = block.kind {
                        body.markdown.invalidateInlineDecoration()
                        body.markdown.applySourceCitations()
                    }
                    block.height = body.measure(width: self.bodyWidth)
                }
                self.flow.invalidateLayout()
            }
        }
    }

    @objc private func imageDidLoad(_ notification: Notification) {
        guard let images = notification.object as? LabImages, images === store.images,
              let source = notification.userInfo?["source"] as? String else { return }
        messages.forEach { $0.blocks.filter { $0.imageSources.contains(source) }.forEach(contentChanged) }
    }

    struct Anchor { let messageID: String, item: Int, character: Int?, offset: CGFloat }

    func captureAnchor() -> Anchor? {
        let y = collection.contentOffset.y + 4
        guard let path = collection.indexPathsForVisibleItems.sorted().first(where: { (collection.layoutAttributesForItem(at: $0)?.frame.maxY ?? 0) > y }),
              path.section < messages.count, let frame = collection.layoutAttributesForItem(at: path)?.frame else { return nil }
        let message = messages[path.section]
        if let body = (collection.cellForItem(at: path) as? MessageCell)?.body, case .markdown = body.record?.kind {
            let ch = body.character(at: CGPoint(x: 3, y: max(0, y - frame.minY)))
            return Anchor(messageID: message.id, item: path.item, character: ch, offset: frame.minY + (body.rect(for: ch)?.minY ?? 0) - collection.contentOffset.y)
        }
        return Anchor(messageID: message.id, item: path.item, character: nil, offset: frame.minY - collection.contentOffset.y)
    }

    func restore(_ anchor: Anchor) {
        guard let section = messages.firstIndex(where: { $0.id == anchor.messageID }) else { return }
        let message = messages[section], path = IndexPath(item: min(anchor.item, message.blocks.count + 1), section: section)
        guard let frame = collection.layoutAttributesForItem(at: path)?.frame else { return }
        let textY = anchor.character.flatMap { ch in
            (path.item > 0 && path.item <= message.blocks.count) ? store.view(for: message.blocks[path.item - 1], width: bodyWidth).rect(for: ch)?.minY : nil
        } ?? 0
        collection.contentOffset.y = clampOffsetY(frame.minY + textY - anchor.offset)
    }

    func scrollToLatest() {
        let wasUpdating = layoutTransaction
        layoutTransaction = true
        defer { layoutTransaction = wasUpdating }
        collection.layoutIfNeeded()
        (collection.contentOffset.y, followsLatest, latest.isHidden) = (max(0, collection.contentSize.height - collection.bounds.height), true, true)
    }
    func selectionScroll(by distance: CGFloat) { (collection.contentOffset.y, followsLatest) = (clampOffsetY(collection.contentOffset.y + distance), false) }
    @discardableResult func quote(_ text: String, messageID: UUID? = nil) -> Bool { quoteText?(text, messageID) ?? false }

    private func updateSelectionActionsAppearance() {
        selectionActions.update(appearance: jumpToLatestAppearance, language: interfaceLanguage, textScale: selectionActionTextScale)
        updateSelectionActions()
    }
    @objc private func selectionPanelGeometryDidChange() { updateSelectionActions() }

    func updateSelectionActions() {
        guard isViewLoaded else { return }
        let obstacles = isFloatingConversation ? [] : ConversationSelectionPanelProbe.PanelView.rectangles(in: view)
        if selectionActions.copyFeedback == .confirmation {
            selectionActions.frame.size = selectionActions.intrinsicContentSize
            let frame = selectionActions.frame
            selectionActions.isHidden = !collection.frame.intersection(view.bounds).contains(frame) || obstacles.contains { $0.intersects(frame) }
            return
        }
        guard !selection.isInteracting, selection.hasSelection else {
            selectionActions.isHidden = true
            return
        }
        var viewport = collection.convert(collection.bounds, to: view).intersection(view.bounds)
        viewport.origin.y = max(viewport.minY, view.safeAreaInsets.top)
        viewport.size.height = max(0, collection.frame.maxY - viewport.minY - view.safeAreaInsets.bottom)
        let margin: CGFloat = 8
        viewport = viewport.insetBy(dx: margin, dy: margin)
        let rects = selection.visibleSelectionRects(in: view).compactMap { r -> CGRect? in
            let v = r.intersection(viewport)
            return v.isNull || v.isEmpty ? nil : v
        }.sorted { abs($0.minY - $1.minY) < 1 ? $0.minX < $1.minX : $0.minY < $1.minY }
        let size = selectionActions.intrinsicContentSize
        guard let anchor = selection.prefersFirstRect ? rects.first : rects.last,
              viewport.width >= size.width, viewport.height >= size.height else {
            selectionActions.isHidden = true
            return
        }
        let x = min(max(viewport.minX, anchor.midX - size.width / 2), viewport.maxX - size.width)
        let ys = [anchor.minY - margin - size.height, anchor.maxY + margin,
                  rects[0].minY - margin - size.height, rects[rects.count - 1].maxY + margin]
            + obstacles.flatMap { [$0.minY - margin - size.height, $0.maxY + margin] } + [viewport.minY, viewport.maxY - size.height]
        let xs = [x] + obstacles.flatMap { [$0.minX - margin - size.width, $0.maxX + margin] }
        let candidates = xs.flatMap { cx in ys.map { CGRect(origin: CGPoint(x: cx, y: $0), size: size) } }
        selectionActions.isHidden = false
        view.bringSubviewToFront(selectionActions)
        #if WEIBEI_ACCEPTANCE_CHECKS
        selectionActions.lastHitTestFailure = ""
        #endif
        func reachable(_ frame: CGRect) -> Bool {
            guard viewport.contains(frame), !obstacles.contains(where: { $0.intersects(frame) }) else { return false }
            selectionActions.frame = frame
            return selectionActions.buttonsAreReachable()
        }
        if candidates.contains(where: { frame in !rects.contains(where: { $0.intersects(frame) }) && reachable(frame) })
            || candidates.contains(where: reachable) { return }
        selectionActions.isHidden = true
    }

    func copySelection(dismissingSelection: Bool = false) {
        let text = selection.text()
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        let hasVisibleActions = !selectionActions.isHidden
        if dismissingSelection { selection.clear() }
        UIAccessibility.post(notification: .announcement, argument: selectionActions.copiedTitle)
        guard hasVisibleActions else { return }
        selectionActions.copyFeedback = dismissingSelection ? .confirmation : .inActions
        updateSelectionActions()
        selectionCopyFeedbackTask?.cancel()
        selectionCopyFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            selectionActions.copyFeedback = .none
            updateSelectionActions()
        }
    }

    func quoteSelection() {
        let text = selection.text()
        if !text.isEmpty, quote(text, messageID: selection.messageID) { selection.clear() }
    }

    func open(_ url: URL) {
#if WEIBEI_ACCEPTANCE_CHECKS
        if url.scheme == "weibei-note", fixtureMode { return openWorkspace?(1) ?? () }
        if url.scheme == "weibei-lab" { return openWorkspace?(url.host == "notes" ? 1 : 0) ?? () }
#endif
        if url.scheme == "https" || url.scheme == "http" { UIApplication.shared.open(url) }
    }

    override var keyCommands: [UIKeyCommand]? {
        let copy = UIKeyCommand(title: "复制会话选区", action: #selector(copy(_:)), input: "c", modifierFlags: .command)
        copy.wantsPriorityOverSystemBehavior = true
        var commands = usesWorkspaceChrome ? [] : [
            UIKeyCommand(title: "发送问题", action: #selector(sendPressed), input: "\r", modifierFlags: .command),
            UIKeyCommand(title: "聚焦输入框", action: #selector(focusInput), input: "l", modifierFlags: .command)
        ]
        if selection.hasSelection && selection.ownsFirstResponder { commands.append(copy) }
        return commands
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(copy(_:)) ? (selection.hasSelection && selection.ownsFirstResponder) : super.canPerformAction(action, withSender: sender)
    }
    override func copy(_ sender: Any?) { if selection.hasSelection { copySelection() } }
    @objc private func focusInput() { input.becomeFirstResponder() }

#if WEIBEI_ACCEPTANCE_CHECKS
    private func record(_ pairs: [(String, Double)]) { pairs.forEach { metrics.record($0, $1) } }
    private func historyMessages(_ range: Range<Int>) -> [LabMessage] {
        range.map { LabMessage(id: "history-\($0)", author: "魏碑 · 合成历史 \($0 + 1)", markdown: LabFixture.history($0)) }
    }

    func loadScenario(_ name: String) {
        stopReplay()
        replay = nil
        setSendButton(stopping: false, label: "发送问题")
        scenario = name
        let generation = resetSession(earlier: name == "history" ? 480 : 0)
        (status.text, send.isEnabled) = ("正在准备\(name == "history" ? "长历史" : name == "long" ? "长回答" : "富内容")…", false)
        let started = CACurrentMediaTime()
        preparation = Task { [weak self] in
            guard let self else { return }
            var prepared = name == "history" ? historyMessages(480..<720) : []
            prepared.append(LabMessage(id: "\(name)-answer", author: "魏碑 · 独立候选", markdown: name == "long" ? LabFixture.longAnswer : LabFixture.rich))
            for message in prepared {
                guard !Task.isCancelled, generation == scenarioGeneration else { return }
                _ = await store.prepare(message, width: bodyWidth)
            }
            guard !Task.isCancelled, generation == scenarioGeneration else { return }
            (messages, layoutTransaction) = (prepared, true)
            reloadCollection()
            if name == "history" { scrollToLatest() } else { (collection.contentOffset, followsLatest) = (.zero, false) }
            layoutTransaction = false
            record([("\(name)_first_prepare_and_layout_ms", (CACurrentMediaTime() - started) * 1000), ("\(name)_message_count", Double(messages.count)),
                    ("\(name)_body_block_count", Double(messages.reduce(0) { $0 + $1.blocks.count })),
                    ("\(name)_source_utf16_count", Double(messages.reduce(0) { $0 + $1.markdown.utf16.count }))])
            if let memory = LabMetrics.residentMemory() { metrics.record("\(name)_resident_memory_bytes", Double(memory)) }
            (status.text, send.isEnabled, preparation) = ("\(messages.count) 条会话 · 固定重放，未接通模型", true, nil)
        }
    }

    func startReplay(question: String = "请按固定事件重放这段回答，便于比较阅读体验。") {
        guard preparation == nil, replay == nil else { return }
        let generation = scenarioGeneration
        replay = Task { [weak self] in
            guard let self else { return }
            let q = await preparedMessage(question, author: "你")
            guard generation == scenarioGeneration else { return }
            guard !Task.isCancelled else {
                replay = nil
                return
            }
            let answer = LabMessage(author: "魏碑 · 固定事件重放", markdown: "")
            (answer.state, layoutTransaction) = (.streaming, true)
            let first = messages.count
            messages.append(contentsOf: [q, answer])
            UIView.performWithoutAnimation { self.collection.performBatchUpdates { self.collection.insertSections(IndexSet(integersIn: first..<self.messages.count)) } }
            collection.layoutIfNeeded()
            scrollToLatest()
            layoutTransaction = false
            setSendButton(stopping: true, label: "停止重放并保留正文")
            let chars = Array(LabFixture.replay), clock = ContinuousClock()
            var (cursor, deadline) = (0, clock.now)
            while cursor < chars.count, !Task.isCancelled, generation == scenarioGeneration {
                let end = min(chars.count, cursor + 24), old = answer.blocks
                answer.append(String(chars[cursor..<end]))
                cursor = end
                let started = CACurrentMediaTime()
                _ = await store.prepare(answer, width: bodyWidth)
                guard generation == scenarioGeneration else { return }
                applyBlocks(answer, previous: old)
                metrics.record("stream_apply_ms", (CACurrentMediaTime() - started) * 1000)
                deadline += .milliseconds(70)
                do { try await clock.sleep(until: deadline) } catch { break }
            }
            guard generation == scenarioGeneration else { return }
            if answer.state != .stopped { answer.state = Task.isCancelled ? .stopped : .complete }
            let previous = answer.blocks
            _ = await store.prepare(answer, width: bodyWidth)
            guard generation == scenarioGeneration else { return }
            applyBlocks(answer, previous: previous)
            refreshFooter(answer)
            setSendButton(stopping: false, label: "发送并重放固定回答")
            (status.text, replay) = (answer.state == .complete ? "重放完成 · 正文与尾字保留" : "已停止 · 已收到的正文保留", nil)
        }
    }

    func stopReplay() {
        replay?.cancel()
        if let message = messages.last, message.state == .streaming {
            message.state = .stopped
            refreshFooter(message)
        }
    }

    func sampleScroll(name requestedName: String? = nil, completed: (() -> Void)? = nil) {
        guard preparation == nil, replay == nil else { return }
        let before = (store.parseCount, store.measureCount, store.renderedCount)
        let distance = max(0, collection.contentSize.height - collection.bounds.height), name = requestedName ?? scenario
        status.text = "正在采样连续滚动与回看…"
        record([("\(name)_scroll_message_count", Double(messages.count)),
                ("\(name)_scroll_source_utf16_count", Double(messages.reduce(0) { $0 + $1.markdown.utf16.count })),
                ("\(name)_scroll_distance_pt", Double(distance))])
        metrics.scrollSample(name: name, step: { [weak self] elapsed in
            self?.collection.contentOffset.y = distance * min(1, max(0, elapsed < 6 ? elapsed / 6 : 1 - (elapsed - 6) / 6))
        }, completed: { [weak self] in
            guard let self else { return }
            record([("\(name)_scroll_new_parses", Double(store.parseCount - before.0)),
                    ("\(name)_scroll_new_measurements", Double(store.measureCount - before.1)),
                    ("\(name)_scroll_view_reconstructions", Double(store.renderedCount - before.2))])
            do {
                _ = try metrics.write(controller: self)
                status.text = "采样已保存 · 显示回调间隔，不等同于 FPS"
            } catch { status.text = "记录写入失败：\(error.localizedDescription)" }
            completed?()
        })
    }

    func exportEvidence() {
        do { present(UIDocumentPickerViewController(forExporting: [try metrics.write(controller: self)], asCopy: true), animated: true) }
        catch { status.text = "记录导出失败：\(error.localizedDescription)" }
    }

    private func expect(_ condition: Bool, _ message: String) throws { try CatalystBusinessCheck.require(condition, message) }
    private func unwrap<T>(_ value: T?, _ message: String) throws -> T { try CatalystBusinessCheck.unwrap(value, message) }
    private func waitUntil(_ message: String, seconds: Double = 8, _ ready: () -> Bool) async throws {
        try await CatalystBusinessCheck.until(message, seconds: seconds, pollMs: 20, ready)
    }
    private func check(_ key: String, _ work: () async throws -> Void) async throws {
        try await work()
        metrics.checks[key] = "passed"
    }
    private func relayout() {
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }
    private func reloadCollection() {
        collection.reloadData()
        collection.layoutIfNeeded()
    }
    private func loadAndPrepare(_ name: String) async {
        loadScenario(name)
        await preparation?.value
    }
    private func scrollTo(_ path: IndexPath, at position: UICollectionView.ScrollPosition = .top) {
        collection.scrollToItem(at: path, at: position, animated: false)
        collection.layoutIfNeeded()
    }
    private func scrollToMidHistory() {
        collection.contentOffset.y = min(4300, collection.contentSize.height / 3)
        collection.layoutIfNeeded()
    }
    private func sampleScrollAsync() async { await withCheckedContinuation { cont in sampleScroll { cont.resume() } } }
    private func setWorkspaceWidth(_ width: CGFloat) {
        (view.frame.size.width, workspaceBodyWidth) = (width, max(1, width - 24))
        relayout()
    }
    private func sameAnchor(_ a: Anchor?, _ b: Anchor?) -> Bool { a?.messageID == b?.messageID && a?.item == b?.item }
    private func cellBody(at path: IndexPath) -> BlockView? { (collection.cellForItem(at: path) as? MessageCell)?.body }
    private func trimmedCopy(_ block: PreparedBlock) -> String { store.view(for: block, width: bodyWidth).copyText().trimmingCharacters(in: .newlines) }
    private func makeProbe(frame: CGRect? = nil, chrome: Bool = false, replySpace: Bool = false, reduceMotion: Bool = false) -> ConversationController {
        let c = ConversationController(fixtureMode: false)
        (c.usesWorkspaceChrome, c.reservesReplySpace, c.reduceMotion) = (chrome, replySpace, reduceMotion)
        c.loadViewIfNeeded()
        if let frame {
            c.view.frame = frame
            c.relayout()
        }
        return c
    }
    private func preparedMessage(_ markdown: String, author: String = "检查样本", state: LabMessage.State = .complete, in target: ContentStore? = nil) async -> LabMessage {
        let message = LabMessage(author: author, markdown: markdown)
        message.state = state
        _ = await (target ?? store).prepare(message, width: bodyWidth)
        return message
    }
    private func loadSingle(_ markdown: String, author: String) async -> LabMessage {
        let msg = LabMessage(author: author, markdown: markdown)
        messages = [msg]
        _ = await store.prepare(msg, width: bodyWidth)
        reloadCollection()
        return msg
    }

    func runChecks(completed: ((Bool) -> Void)? = nil) {
        guard preparation == nil, replay == nil else { return }
        metrics.checks.removeAll()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await runHistoryAndResizeChecks()
                try await runStreamingAndReplayChecks()
                try await runRichTypographyAndMediaChecks()
                try await runSelectionProbeChecks()
                try await runCardCodeAndLongAnswerChecks()
                status.text = "\(metrics.checks.count) 项必要行为检查通过 · 桌面手感仍需单独体验"
            } catch {
                metrics.checks["failure"] = error.localizedDescription
                status.text = "行为检查未通过：\(error.localizedDescription)"
            }
            do {
                _ = try metrics.write(controller: self)
                if AppDelegate.checksConversation, let window = view.window { try CatalystBusinessCheck.snap(window, "window.png") }
            } catch { status.text = "检查记录写入失败：\(error.localizedDescription)" }
            completed?(metrics.checks["failure"] == nil)
        }
    }

    private func runHistoryAndResizeChecks() async throws {
        try expect(UIDevice.current.userInterfaceIdiom == .mac, "运行界面不是 Mac idiom")
        try await check("empty_conversation_scroll_does_not_load_history") {
            let empty = makeProbe(chrome: true)
            empty.scrollViewDidScroll(empty.collection)
            try expect(empty.preparation == nil && empty.messages.isEmpty, "空会话首次滚动不应读取不存在的历史")
        }
        try await check("history_refresh_while_older_messages_are_loading") {
            let probe = makeProbe(frame: CGRect(x: 0, y: 0, width: 724, height: 660), chrome: true, reduceMotion: true)
            var turns = (0..<720).map { AgentMessage(role: .assistant, text: LabFixture.history($0), source: nil) }
            let started = CACurrentMediaTime()
            await probe.showSession(StudySession(title: "长对话", messages: turns))
            record([("workspace_open_latest_layout_ms", (CACurrentMediaTime() - started) * 1000),
                    ("workspace_open_latest_message_count", Double(probe.messages.count)),
                    ("workspace_open_initial_formats", Double(probe.metrics.samples["workspace_format_ms"]?.count ?? 0))])
            try expect(probe.earlier > 1 && probe.messages.last?.original == turns.last && probe.distanceToBottom < 2, "没有先显示长对话的最近内容")
            // Refresh before the outstanding page is inserted. The deleted reply
            // must not reappear while navigating to the surviving older answer.
            let removed = turns.remove(at: probe.earlier - 1)
            let target = turns[probe.earlier - 2]
            probe.updateSavedHistory(turns)
            await probe.revealMessage(target.id)
            probe.collection.layoutIfNeeded()
            let ids = probe.messages.map(\.id)
            try expect(!ids.contains(removed.id.uuidString) && ids == turns.suffix(ids.count).map { $0.id.uuidString }, "旧批次覆盖了更新后的会话")
            try expect(probe.collection.indexPathsForVisibleItems.contains { ids[$0.section] == target.id.uuidString }, "无法回看仍然存在的回答")
        }
        try await check("hover_strip_attachment_preserves_input") {
            let pt = CGPoint(x: view.bounds.midX, y: 20), inputTarget = view.hitTest(pt, with: nil)
            let before = Set((view.gestureRecognizers ?? []).map(ObjectIdentifier.init))
            let probe = HoverPassThroughRegion.Probe(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 36))
            view.addSubview(probe)
            let attached = (view.gestureRecognizers ?? []).filter { !before.contains(ObjectIdentifier($0)) }
            let ok = attached.contains { $0 is UIHoverGestureRecognizer && $0.isEnabled } && view.hitTest(pt, with: nil) === inputTarget
            probe.removeFromSuperview()
            try expect(ok && attached.allSatisfy { $0.view == nil }, "空白顶部的悬停注册、输入穿透或移除未完成")
        }
        await loadAndPrepare("history")
        let parses = store.parseCount
        scrollToMidHistory()
        let anchor = try unwrap(captureAnchor(), "无法取得历史阅读锚点")
        try await check("prepend_preserves_reading_text") {
            prependHistory()
            await preparation?.value
            let after = try unwrap(captureAnchor(), "前插后阅读锚点丢失")
            try expect(sameAnchor(after, anchor) && after.character == anchor.character && abs(after.offset - anchor.offset) <= 1, "历史前插改变了正在阅读的文字或屏幕位置")
            try expect(store.parseCount - parses == 80, "前插重复解析了已有历史")
        }
        try await check("resize_preserves_reading_paragraph") {
            maximumBodyWidth = bodyWidth - 72
            relayout()
            try expect(sameAnchor(try unwrap(captureAnchor(), "改宽后锚点丢失"), anchor), "改宽离开了原来的正文段落")
            maximumBodyWidth = 760
            relayout()
        }
        let (savedFrame, savedChrome, savedBody) = (view.frame, usesWorkspaceChrome, workspaceBodyWidth)
        @MainActor func restoreChrome() {
            (usesWorkspaceChrome, workspaceBodyWidth, view.frame) = (savedChrome, savedBody, savedFrame)
            relayout()
        }
        do {
            defer { restoreChrome() }
            (usesWorkspaceChrome, workspaceBodyWidth) = (true, max(1, savedFrame.width - 24))
            for width in [max(280, savedFrame.width - 96), max(240, savedFrame.width - 192), savedFrame.width] {
                let before = captureAnchor()
                view.frame.size.width = width
                relayout()
                try expect(bodyWidth + flow.sectionInset.left + flow.sectionInset.right <= collection.bounds.width + 0.01, "原生窗口先收窄时正文宽度超出视口")
                workspaceBodyWidth = max(1, width - 24)
                relayout()
                try expect(sameAnchor(captureAnchor(), before), "连续改宽后离开了原来的正文段落")
            }
        }
        await sampleScrollAsync()
        try await check("drag_reflows_visible_only_then_converges") {
            scrollToMidHistory()
            @MainActor func waitConvergence() async throws {
                try await waitUntil("停手后屏幕外段落没有收敛到新宽度", seconds: 10) { !isConvergingWidth && !hasStaleParagraphWidths }
                try await Task.sleep(for: .milliseconds(40))
            }
            defer { restoreChrome() }
            usesWorkspaceChrome = true
            setWorkspaceWidth(savedFrame.width)
            try await waitConvergence()
            let reading = try unwrap(captureAnchor(), "连续改宽前没有阅读锚点"), total = messages.reduce(0) { $0 + $1.blocks.count }
            var maxMeasured = 0
            for step in 1...12 {
                let visBefore = Set(collection.indexPathsForVisibleItems), mBefore = store.measureCount, started = CACurrentMediaTime()
                let width = savedFrame.width - CGFloat(step) * 9
                setWorkspaceWidth(width)
                metrics.record("drag_frame_ms", (CACurrentMediaTime() - started) * 1000)
                let allowed = visBefore.union(collection.indexPathsForVisibleItems).count + 6, measured = store.measureCount - mBefore
                maxMeasured = max(maxMeasured, measured)
                try expect(measured <= allowed && measured < total, "拖动帧重排了屏幕外段落（第 \(step) 步测量 \(measured) 段，可见 \(allowed) 段，共 \(total) 段）")
                try expect(abs(bodyWidth - (width - 24)) < 0.5 && sameAnchor(captureAnchor(), reading)
                    && collection.visibleCells.compactMap { ($0 as? MessageCell)?.body }.allSatisfy { abs($0.frame.width - bodyWidth) < 0.5 }, "拖动帧宽度或段落锚点异常")
            }
            try await waitConvergence()
            try expect(sameAnchor(captureAnchor(), reading), "收敛后离开了正在阅读的段落")
            for (s, m) in messages.enumerated() {
                for (i, b) in m.blocks.enumerated() {
                    if let f = collection.layoutAttributesForItem(at: IndexPath(item: i + 1, section: s))?.frame {
                        try expect(abs(f.height - (b.height + spacing(after: i, in: m.blocks))) < 0.5, "收敛后列表高度与段落高度不一致")
                    }
                }
            }
            metrics.record("drag_frame_measured_paragraphs_max", Double(maxMeasured))
            for step in 0..<60 {
                let started = CACurrentMediaTime()
                setWorkspaceWidth(savedFrame.width - CGFloat(step % 2 == 0 ? 60 : 24) - CGFloat(step % 7))
                metrics.record("fastdrag_frame_ms", (CACurrentMediaTime() - started) * 1000)
                try await Task.sleep(for: .milliseconds(8))
            }
            try await waitConvergence()
            restoreChrome()
            try await waitConvergence()
        }
        try await check("closing_conversation_releases_width_worker") {
            weak var releasedWorker: WidthConvergence?
            autoreleasepool {
                let closing = ConversationController(fixtureMode: false)
                closing.convergence = WidthConvergence { [weak closing] in closing?.convergeWidthSlice() }
                releasedWorker = closing.convergence
            }
            try expect(releasedWorker == nil, "关闭会话后补排版计时器仍在运行")
        }
    }

    private func runStreamingAndReplayChecks() async throws {
        try await check("stream_keeps_unchanged_blocks_and_tail") {
            let message = await preparedMessage("第一段：中文与 emoji 👩🏽‍💻。\n\n第二段尚在增长")
            let first = message.blocks[0], beforeAppend = store.view(for: message.blocks.last!, width: bodyWidth)
            beforeAppend.revealAppendedText(animated: false)
            let oldLength = beforeAppend.copyText().trimmingCharacters(in: .newlines).utf16.count
            message.append("，尾字已经收到。")
            _ = await store.prepare(message, width: bodyWidth)
            try expect(message.blocks[0] === first, "流式更新替换了未改变的段落")
            let growing = store.view(for: message.blocks.last!, width: bodyWidth)
            growing.revealAppendedText(animated: true)
            try expect(growing.copyText().contains("尾字已经收到。") && growing === beforeAppend, "流式尾字未显示或替换了原生段落视图")
            guard let mask = growing.label.layer.mask, let settled = (mask.sublayers?.first as? CAShapeLayer)?.path,
                  let oldG = growing.rect(for: 0), let newG = growing.rect(for: oldLength) else {
                throw CatalystBusinessCheck.Failure("流式正文没有进入逐字淡入路径")
            }
            try expect(settled.contains(CGPoint(x: oldG.midX, y: oldG.midY), using: .evenOdd)
                && !settled.contains(CGPoint(x: newG.midX, y: newG.midY), using: .evenOdd)
                && mask.sublayers?.last?.animation(forKey: "stream-reveal") != nil, "淡入遮罩或动画异常")
            growing.revealAppendedText(animated: false)
            try expect(growing.label.layer.mask == nil, "停止淡入后仍保留文字遮罩")

            let unfinished = await preparedMessage("**尚未闭合", state: .streaming)
            try expect(trimmedCopy(unfinished.blocks[0]) == "尚未闭合" && unfinished.copyableMarkdown == "**尚未闭合", "流式粗体显示修补或复制原文错误")
            unfinished.state = .stopped
            _ = await store.prepare(unfinished, width: bodyWidth)
            try expect(trimmedCopy(unfinished.blocks[0]) == "尚未闭合" && unfinished.copyableText == "尚未闭合"
                       && unfinished.copyableMarkdown == "**尚未闭合", "停止后粗体排版、纯文本或 Markdown 原文错误")
            unfinished.state = .complete
            _ = await store.prepare(unfinished, width: bodyWidth)
            try expect(trimmedCopy(unfinished.blocks[0]) == "**尚未闭合", "正常完成后应按实际收到的 Markdown 排版")

            let equation = "$$x[n]=\\cos(2\\pi"
            let inFlight = await preparedMessage("先看波形。\n\n" + equation, state: .streaming)
            try expect(inFlight.blocks.count == 1 && inFlight.copyableText == "先看波形。" && inFlight.copyableMarkdown.hasSuffix(equation),
                       "未完成的公式污染正文或原文丢失")
            inFlight.state = .stopped
            _ = await store.prepare(inFlight, width: bodyWidth)
            try expect(inFlight.copyableText.contains(equation) && inFlight.copyableMarkdown.hasSuffix(equation),
                       "中途停止后未恢复已收到的公式原文")

            let pending = await preparedMessage("[来源](https://example.", state: .streaming), prevOpen = store.openLink
            var openedPending = false
            store.openLink = { _, _ in openedPending = true }
            store.view(for: pending.blocks[0], width: bodyWidth).onLink?(URL(string: MarkdownStreamingDisplay.pendingLink)!)
            store.openLink = prevOpen
            try expect(!openedPending, "尚未传完的链接可被打开")

            let anchored = makeProbe(frame: CGRect(x: 0, y: 0, width: 720, height: 640), chrome: true, replySpace: true, reduceMotion: true)
            func itemMinY(_ sec: Int) -> CGFloat { anchored.collection.layoutAttributesForItem(at: IndexPath(item: 0, section: sec))!.frame.minY }
            var turn = StudySession(id: UUID(), title: "发送位置检查")
            turn.messages = [AgentMessage(role: .user, text: "之前的问题", source: nil),
                             AgentMessage(role: .assistant, text: String(repeating: "之前的一段回答。\n\n", count: 24), source: nil),
                             AgentMessage(role: .user, text: "新的问题", source: nil)]
            await anchored.showSession(turn)
            let qTop = itemMinY(2) - anchored.flow.sectionInset.top
            try expect(abs(anchored.collection.contentOffset.y - qTop) < 1, "发送问题后没有留出回答空间")
            let partial = AgentMessage(role: .assistant, text: "短回答保持原位。", source: nil, completionState: .generating)
            await anchored.display(partial)
            try expect(abs(anchored.collection.contentOffset.y - qTop) < 1, "短回答把问题顶出了原位")
            anchored.flow.topInset = 40
            anchored.flow.invalidateLayout()
            anchored.scrollToLatest()
            let pinned = itemMinY(2) - anchored.collection.contentOffset.y
            try expect(abs(pinned - anchored.flow.topInset - anchored.flow.sectionInset.top) < 1 && itemMinY(0) >= anchored.flow.topInset, "置顶或首条消息位置异常")
            await anchored.revealMessage(turn.messages[2].id)
            let revealed = itemMinY(2) - anchored.collection.contentOffset.y
            try expect(revealed >= anchored.flow.topInset - 1 && revealed <= anchored.flow.topInset + anchored.flow.sectionInset.top + 1
                && anchored.collection.adjustedContentInset.top == 0, "跳转位置或顶部内边距异常")
            turn.messages.append(partial)
            await anchored.showSession(turn)
            try expect(anchored.messages.last?.state == .streaming, "切回仍在生成的对话时错误地显示了已停止")
            var finished = partial
            finished.completionState = .completed
            await anchored.display(finished)
            try expect(anchored.messages.last?.state == .complete, "没有新字符的流式结束仍须刷新状态")
            message.state = .stopped
            try expect(message.blocks[0] === first, "停止时重建了正文")
        }

        try await check("replay_stop_complete_and_history_reading") {
            @MainActor func startAndAwaitReplay(_ msg: String) async throws {
                self.startReplay()
                try await waitUntil(msg) { self.messages.last?.state == .streaming && (self.messages.last?.displayedRevision ?? -1) >= 2 }
            }
            try await startAndAwaitReplay("固定重放没有进入真实输出路径")
            scrollToMidHistory()
            let reading = captureAnchor()
            await replay?.value
            try expect(messages.last?.markdown == LabFixture.replay && messages.last?.state == .complete
                && sameAnchor(captureAnchor(), reading), "重放完成内容不完整或拉走阅读位置")

            try await startAndAwaitReplay("停止检查等不到实际输出")
            let stopping = messages.last!, received = stopping.markdown
            sendPressed()
            await replay?.value
            try expect(stopping.state == .stopped && stopping.markdown == received && stopping.displayedRevision == stopping.revision, "停止丢失了已经收到的内容")

            let controls = makeProbe(), prompt = UUID().uuidString, activity = UUID().uuidString
            var (submitted, stops) = ([String](), 0)
            controls.submitQuestion = {
                submitted.append($0)
                return true
            }
            (controls.stopAnswer, controls.input.text) = ({ stops += 1 }, prompt)
            for s in ["", activity, activity] { controls.setAnswering(true, status: s) }
            controls.sendPressed()
            try expect(stops == 1 && submitted.isEmpty && controls.input.text == prompt && controls.status.text == activity, "重复状态更新后，停止操作误发或清除了待发送问题")
            for _ in 0..<2 { controls.setAnswering(false, status: "") }
            controls.sendPressed()
            try expect(submitted == [prompt] && controls.input.text.isEmpty, "回答结束后未恢复发送和清空输入")
        }

        let probe = makeProbe(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        probe.messages = [LabMessage(author: "恢复检查", markdown: "# 标题\n\n*斜体正文*\n\n结束标记")]
        probe.reloadCollection()
        try expect(probe.collection.numberOfItems(inSection: 0) == 2, "未准备正文的初始状态没有建立")
        _ = probe.store.setTheme(.weiBei(fontSize: 14, appearance: .paper))
        await probe.refreshAppearance()
        try expect(probe.messages[0].blocks.count == 3 && probe.collection.numberOfItems(inSection: 0) == 5, "切换字号后列表未恢复全部正文")
        probe.messages = [LabMessage(author: "换肤检查", markdown: "可读正文\n\n| 观测 | 结果 |\n| --- | --- |\n| 样本 | 可读表格 |")]
        probe.reloadCollection()
        for appearance in [WeiBeiAppearanceMode.paper, .inkstone, .paper] {
            _ = probe.store.setTheme(.weiBei(fontSize: 16, appearance: appearance))
            probe.updateJumpToLatestAppearance(appearance)
            await probe.refreshAppearance()
            let texts = viewTexts(for: probe.messages[0], in: probe.store, width: probe.bodyWidth)
            for marker in ["可读正文", "可读表格"] {
                let value = try unwrap(texts.first { $0.string.contains(marker) }, "切换外观丢失\(marker)")
                let index = (value.string as NSString).range(of: marker).location
                let ink = value.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor
                try expect(ink == WeiBeiNativePalette.ink(for: appearance), "\(marker)仍然使用旧主题颜色")
            }
        }
    }

    private func viewTexts(for message: LabMessage, in target: ContentStore, width: CGFloat) -> [NSAttributedString] {
        message.blocks.flatMap { block -> [NSAttributedString] in
            let body = target.view(for: block, width: width)
            body.layoutIfNeeded()
            return ([body.label] + body.attachmentLabels).map(\.attributedText)
        }
    }

    private func runRichTypographyAndMediaChecks() async throws {
        await loadAndPrepare("rich")
        let blocks = messages[0].blocks, formulas = blocks.flatMap { $0.content.rendered.values }
        let widths = [bodyWidth, max(240, bodyWidth - 160)]
        try expect(!formulas.isEmpty && formulas.allSatisfy { $0.image != nil }, "数学资源没有完整生成真实公式")

        let typoStore = ContentStore()
        let headings = await preparedMessage((1...6).map { String(repeating: "#", count: $0) + " 中文标题 Heading \($0)" }.joined(separator: "\n\n"), in: typoStore)
        let sizes = headings.blocks.compactMap { (typoStore.view(for: $0, width: bodyWidth).label.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize }
        try expect(sizes.count == 6 && zip(sizes, sizes.dropFirst()).allSatisfy(>) && sizes.last == typoStore.theme.fonts.body.pointSize, "六级标题没有保留可见的字号层级")

        let styles = await preparedMessage(
            "普通 Plain **加粗 Bold** *斜体 Italic* ***粗斜 Both*** **外粗 *内斜 Nested* 结束** *外斜 **内粗 Reverse** 结束*\n\n"
            + "## *标题 Heading*\n\n| *表头 Header* |\n| --- |\n| ***单元 Cell*** |\n| **表格标签： **表格正文 |\n\n"
            + "> *引用 Quote*\n\n- ***列表 List***\n- **加拿大： **多伦多、温哥华\n- __墨西哥： __瓜达拉哈拉\n\n"
            + "中文*“斜体引号”*继续，中文__“下划线加粗”__继续，中文~~“删除引号”~~继续。", in: typoStore)
        let expectedStyles: [(String, Bool, Bool)] = [
            ("普通 Plain", false, false), ("加粗 Bold", true, false), ("斜体 Italic", false, true), ("粗斜 Both", true, true),
            ("内斜 Nested", true, true), ("内粗 Reverse", true, true), ("标题 Heading", true, true), ("表头 Header", true, true),
            ("单元 Cell", true, true), ("引用 Quote", false, true), ("列表 List", true, true), ("表格标签：", true, false),
            ("表格正文", false, false), ("加拿大：", true, false), ("多伦多、温哥华", false, false), ("墨西哥：", true, false),
            ("瓜达拉哈拉", false, false), ("斜体引号", false, true), ("下划线加粗", true, false)
        ]
        for width in widths {
            typoStore.reset()
            let texts = viewTexts(for: styles, in: typoStore, width: width)
            try expect(texts.allSatisfy { !$0.string.contains("**") && !$0.string.contains("__") && !$0.string.contains("~~") }, "中文格式标记泄漏到可见正文")
            let strike = try unwrap(texts.first { $0.string.contains("删除引号") }, "删除线正文缺失")
            let sLoc = (strike.string as NSString).range(of: "删除引号").location
            try expect(((strike.attribute(.strikethroughStyle, at: sLoc, effectiveRange: nil) as? NSNumber)?.intValue ?? 0) != 0, "中文引号删除线丢失")
            for (sample, bold, italic) in expectedStyles {
                let text = try unwrap(texts.first { $0.string.contains(sample) }, "样式正文缺失：\(sample)")
                let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: (text.string as NSString).range(of: sample)))
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    let attrs = CTRunGetAttributes(run) as NSDictionary, font = attrs[kCTFontAttributeName] as! CTFont
                    let slanted = abs(CTFontGetSlantAngle(font)) > 1 || abs(CTFontGetMatrix(font).c) > 0.1
                    try expect(slanted == italic && CTFontGetSymbolicTraits(font).contains(.boldTrait) == bold
                        && ((attrs[NSAttributedString.Key.underlineStyle] as? NSNumber)?.intValue ?? 0) == 0, "字形样式错误：\(sample)")
                }
            }
        }

        let streamedSource = "- **加拿大： **多伦多、温哥华", streamed = LabMessage(author: "排版检查", markdown: "")
        for end in Array(streamedSource.indices.dropFirst()) + [streamedSource.endIndex] {
            (streamed.markdown, streamed.revision) = (String(streamedSource[..<end]), streamed.revision + 1)
            _ = await typoStore.prepare(streamed, width: bodyWidth)
        }
        try expect(viewTexts(for: streamed, in: typoStore, width: bodyWidth).map(\.string).contains { $0.contains("加拿大： 多伦多、温哥华") && !$0.contains("**") }, "流式结束后仍残留加粗标记")

        let math = await preparedMessage("正文与 $E=mc^2$ 同行。\n\n$$\\int_0^1 x^2\\,dx = \\frac{1}{3}$$", in: typoStore)
        try expect(math.blocks.count == 2, "行内和独立公式没有保留各自段落")
        for width in widths {
            for (index, block) in math.blocks.enumerated() {
                let body = typoStore.view(for: block, width: width)
                body.layoutIfNeeded()
                let rect = try unwrap(body.rect(for: 0), "公式段落没有实际文字布局")
                try expect((index == 0 ? rect.minX < 1 : abs(rect.midX - width / 2) < 1) && !body.copyText().isEmpty, "公式对齐或可复制正文错误")
            }
        }

        let latex = Array(repeating: "x^2", count: 30).joined(separator: "+")
        let wide = await preparedMessage("$$" + latex + "$$\n\n| A | B |\n| --- | --- |\n| 3 | 4 |", in: typoStore)
        let formula = try unwrap(wide.blocks.first, "长公式缺失")
        let view = typoStore.view(for: formula, width: 280)
        view.layoutIfNeeded()
        let scroll = try unwrap(view.scrollViews(in: view.markdown).first, "长公式必须能横向阅读")
        try expect(scroll.contentSize.width > scroll.bounds.width && scroll.bounds.width <= 280 &&
                   formula.node.copyAction?.value == latex && wide.copyableText.contains("A\tB\n3\t4"), "公式或表格复制丢失结构")
        let bar = try unwrap(view.subviews.compactMap { $0 as? HorizontalScrollBar }.first { !$0.isHidden }, "公式缺少滚动条")
        try expect(bar.frame.minY + 1 >= scroll.convert(scroll.bounds, to: view).minY + scroll.contentSize.height &&
                   bar.frame.maxY <= view.bounds.height + 1, "横向滚动条盖住了公式")
        let columns = ["原始信号频率", "每秒采样次数", "每次采样的相位差", "观测频率", "还原结果"]
        let tableRows = [columns, Array(repeating: "---", count: columns.count), ["1 kHz", "8 kHz", "45°", "1 kHz", "可还原"]]
        let table = await preparedMessage(tableRows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n"), in: typoStore)
        let tableBlock = try unwrap(table.blocks.first, "表格缺失")
        for width: CGFloat in [280, 840, 300] {
            let grid = typoStore.view(for: tableBlock, width: width)
            grid.layoutIfNeeded()
            let control = try unwrap(grid.subviews.compactMap { $0 as? HorizontalScrollBar }.first, "表格缺少滚动控件")
            let scroller = try unwrap(control.scroll, "表格丢失滚动视图")
            try expect(control.isHidden == (scroller.contentSize.width <= scroller.bounds.width + 1), "表格缩放后滚动控件未同步")
            if width < 400 {
                try expect(!control.isHidden && control.frame.minY + 1 >= scroller.convert(scroller.bounds, to: grid).maxY &&
                           control.frame.maxY <= grid.bounds.height + 1, "滚动条遮住末行，或超出表格")
                control.accessibilityIncrement()
                try expect(scroller.contentOffset.x > 0, "表格无法查看下一列")
            }
        }
        bar.accessibilityIncrement()
        try expect(scroll.contentOffset.x > 0, "横向滚动条不可操作")
        bar.accessibilityDecrement()
        try expect(abs(scroll.contentOffset.x) < 1, "横向滚动条不能返回公式开头")
        let expectedFormula = "$$\n" + latex + "\n$$"
        let fullSelection = NSRange(location: 0, length: view.label.attributedText.length)
        try expect(view.copyText(range: fullSelection) == expectedFormula && view.copyText() == expectedFormula,
                   "完整选区复制丢失公式边界，正文长度 \(fullSelection.length)，复制结果 \(view.copyText().prefix(12))")
        try expect(wide.copyableText.hasPrefix(expectedFormula), "整条复制丢失公式边界 \(wide.copyableText.prefix(12))")
        try expect(wide.copyableMarkdown.contains("$$" + latex + "$$"), "Markdown 原文丢失定界符")

        for block in blocks where block.imageSources.isEmpty {
            switch (block.kind, block.node) {
            case (.markdown, .table), (.markdown, .codeBlock): break
            default: continue
            }
            let body = store.view(for: block, width: bodyWidth), rendered = body.markdown.textLabelView.attributedText
            for width in [max(120, bodyWidth - 72), bodyWidth] {
                _ = store.measure(block, width: width)
                body.layoutIfNeeded()
                try expect(body.markdown.textLabelView.attributedText === rendered, "仅改宽就重复生成了代码或表格正文")
            }
        }

        try expect(LabImages.shared.image(for: LabFixture.landscapeSource) != nil && blocks.count > 3, "图片或富内容样本不完整")
        let diagram = try unwrap(blocks.first { if case .diagram = $0.kind { true } else { false } }, "没有关系图内容")
        let diagramView = store.view(for: diagram, width: bodyWidth)
        try await waitUntil("离线关系图没有生成真实 SVG") { diagramView.diagramRendered }

        try await check("image_arrival_preserves_reading_text") {
            let imageIndex = try unwrap(blocks.firstIndex { $0.imageSources.contains(LabFixture.landscapeSource) }, "没有实际图片正文"), imageBlock = blocks[imageIndex]
            LabImages.shared.remove(LabFixture.landscapeSource)
            store.reset()
            imageBlock.width = 0
            _ = store.measure(imageBlock, width: bodyWidth)
            let pendingHeight = imageBlock.height
            reloadCollection()
            scrollTo(IndexPath(item: imageIndex + 2, section: 0))
            let beforeImage = captureAnchor()
            store.reset()
            reloadCollection()
            try await waitUntil("图片到达后缓存行高没有更新") { imageBlock.height != pendingHeight && !changeScheduled }
            let afterImage = captureAnchor()
            try expect(beforeImage != nil && sameAnchor(afterImage, beforeImage) && abs((afterImage?.offset ?? 0) - (beforeImage?.offset ?? 0)) <= 1, "图片到达使正在阅读的正文跳位")
            let image = try unwrap(LabImages.shared.image(for: LabFixture.landscapeSource), "改宽检查缺少已解码图片")
            for width in [min(bodyWidth, image.size.width) / 2, bodyWidth] {
                let body = store.view(for: imageBlock, width: width)
                body.layoutIfNeeded()
                guard let att = body.label.attributedText.attribute(.litextAttachment, at: 0, effectiveRange: nil) as? TextLabel.Attachment,
                      let iv = att.view?.subviews.compactMap({ $0 as? UIImageView }).first else {
                    throw CatalystBusinessCheck.Failure("改宽后图片视图丢失")
                }
                let expW = min(width, image.size.width)
                try expect(abs(iv.bounds.width - expW) < 1 && abs(iv.bounds.height - expW * image.size.height / image.size.width) < 1, "图片比例适配错误")
            }
        }
    }

    private func runSelectionProbeChecks() async throws {
        try await check("cross_paragraph_copy_survives_reuse") {
            let blocks = messages[0].blocks
            scrollTo(IndexPath(item: 2, section: 0))
            try expect(store.view(for: blocks[1], width: bodyWidth).label.becomeFirstResponder(), "正文没有取得复制焦点")
            selection.select(from: .init(blockID: blocks[1].id, character: 3), to: .init(blockID: blocks[2].id, character: 18))
            let selected = selection.text()
            try expect(selected.contains("\n\n") && !selected.isEmpty, "跨段复制没有包含两个段落")
            try expect(UIApplication.shared.sendAction(#selector(copy(_:)), to: nil, from: nil, for: nil) && UIPasteboard.general.string == selected, "系统复制命令没有复制整个跨段选区")
            for index in 0..<44 { _ = await store.prepare(LabMessage(author: "复用检查", markdown: "复用样本 \(index)"), width: bodyWidth) }
            try expect(selection.text() == selected, "视图复用后跨段选区丢失")
        }

        try await check("selection_primary_press_reverse_and_capsule") {
            let sp = ConversationController()
            addChild(sp)
            sp.view.frame = view.bounds
            view.addSubview(sp.view)
            sp.didMove(toParent: self)
            defer {
                sp.willMove(toParent: nil)
                sp.view.removeFromSuperview()
                sp.removeFromParent()
            }
            sp.view.layoutIfNeeded()
            let probeMsg = await sp.loadSingle("abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ\n\nSecond paragraph for a continuous selection.", author: "选区事件检查")
            let probeBody = sp.store.view(for: probeMsg.blocks[0], width: sp.bodyWidth), probeLabel = probeBody.label
            try expect(probeLabel.becomeFirstResponder(), "选区事件检查没有正文焦点")

            @MainActor func point(for ch: Int) throws -> CGPoint {
                let r = try unwrap(probeBody.rect(for: ch), "选区事件检查缺少文字位置")
                return CGPoint(x: r.minX + 0.1, y: r.midY)
            }
            @MainActor func move(to pt: CGPoint, in v: UIView = probeBody) { sp.selectionPress.moved?(v.convert(pt, to: sp.collection)) }
            @MainActor func gesture(at pt: CGPoint, in v: UIView, target: UIView, during: () -> Void = {}) {
                sp.selectionPress.pressed?(v.convert(pt, to: sp.collection), target)
                during()
                sp.selectionPress.released?()
                sp.updateSelectionActions()
            }
            @MainActor func expectCleared(_ msg: String, checkHighlight: Bool = false) throws {
                try expect(!sp.selection.hasSelection && sp.selectionActions.isHidden && (!checkHighlight || probeBody.displayedSelectionRects.isEmpty), msg)
            }
            @MainActor func drag(from start: Int, to finish: Int) async throws {
                let sPt = try point(for: start), ePt = try point(for: finish), range = NSRange(location: min(start, finish), length: abs(finish - start))
                var hiddenDuringDrag = false
                gesture(at: sPt, in: probeBody, target: probeLabel) {
                    probeLabel.selectionRange = NSRange(location: start, length: 0)
                    probeLabel.selectionRange = range
                    move(to: ePt)
                    hiddenDuringDrag = sp.selectionActions.isHidden
                }
                try expect(hiddenDuringDrag, "拖动时胶囊提前出现")
                let expected = probeBody.copyText(range: range), deadline = ContinuousClock.now + .seconds(10)
                while sp.selectionActions.isHidden, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
                if sp.selectionActions.isHidden {
                    if let w = sp.view.window { try? CatalystBusinessCheck.snap(w, "selection-probe-failure.png") }
                    throw CatalystBusinessCheck.Failure("松手后胶囊不可见：textMatches=\(sp.selection.text() == expected), frame=\(sp.selectionActions.frame), lastAttempt=\(sp.selectionActions.lastHitTestFailure)")
                }
                try expect(sp.selection.text() == expected && !sp.selectionActions.isHidden, "松手后起点、方向或胶囊状态不正确")
            }

            let jitter: (CGPoint, CGPoint) = try unwrap((1..<probeLabel.attributedText.length).lazy.compactMap { ch -> (CGPoint, CGPoint)? in
                guard let r = probeBody.rect(for: ch) else { return nil }
                let (a, b) = (CGPoint(x: r.midX - 0.5, y: r.midY), CGPoint(x: r.midX + 0.5, y: r.midY))
                return probeBody.character(at: a) != probeBody.character(at: b) ? (a, b) : nil
            }.first, "点击抖动检查缺少字符边界")
            gesture(at: jitter.0, in: probeBody, target: probeLabel) { move(to: jitter.1) }
            try expectCleared("轻微单击抖动被误判为选字")
            let wordRange = NSRange(location: 3, length: 8)
            gesture(at: jitter.0, in: probeBody, target: probeLabel) {
                probeLabel.selectionRange = wordRange
                move(to: jitter.1)
            }
            try expect(sp.selection.text() == probeBody.copyText(range: wordRange), "双击选词被轻微抖动覆盖")

            for (from, to) in [(3, 11), (22, 30), (30, 12)] { try await drag(from: from, to: to) }
            let cStart = try point(for: 18), cEnd = try point(for: 27)
            gesture(at: cStart, in: probeBody, target: probeLabel) {
                probeLabel.selectionRange = NSRange(location: 18, length: 0)
                move(to: cEnd)
                probeLabel.selectionRange = NSRange(location: 18, length: 9)
                probeLabel.selectionRange = nil
                move(to: cStart)
            }
            try expectCleared("拖回起点后遗留旧选区或胶囊", checkHighlight: true)

            try await drag(from: 30, to: 12)
            let excerpt = sp.selection.text(), capsule = sp.selectionActions, normalBg = capsule.copyButton.backgroundColor
            capsule.copyButton.setHovered(true)
            let hoverBg = capsule.copyButton.backgroundColor
            capsule.copyButton.isHighlighted = true
            let pressBg = capsule.copyButton.backgroundColor
            capsule.copyButton.isHighlighted = false
            capsule.copyButton.setHovered(false)
            try expect(hoverBg != normalBg && pressBg != hoverBg
                && capsule.copyButton.alignmentRectInsets == .zero && capsule.bounds.contains(capsule.copyButton.frame) && capsule.bounds.contains(capsule.quoteButton.frame),
                "选字工具条悬停、按压或边界状态异常")
            let actionFrame = capsule.frame
            capsule.copyButton.sendActions(for: .touchUpInside)
            try expect(UIPasteboard.general.string == excerpt && !sp.selection.hasSelection && probeLabel.selectionRange == nil
                && !capsule.isHidden && !capsule.isUserInteractionEnabled && capsule.quoteButton.isHidden
                && actionFrame.contains(capsule.frame) && capsule.frame.width < actionFrame.width, "胶囊复制确认状态异常")

            try await drag(from: 30, to: 12)
            let otherLabel = TextLabelView(attributedText: NSAttributedString(string: "another selected passage", attributes: [.font: UIFont.systemFont(ofSize: 14)]))
            (otherLabel.isSelectable, otherLabel.frame) = (true, CGRect(x: 0, y: 0, width: 300, height: 40))
            otherLabel.layoutIfNeeded()
            otherLabel.selectionRange = NSRange(location: 2, length: 7)
            let otherRange = otherLabel.selectionRange
            sp.copySelection()
            try expect(UIPasteboard.general.string == excerpt && sp.selection.text() == excerpt && otherLabel.selectionRange == otherRange
                && capsule.copyFeedback == .inActions && !capsule.quoteButton.isHidden, "键盘复制确认或选区状态异常")

            let secondBody = sp.store.view(for: probeMsg.blocks[1], width: sp.bodyWidth)
            let pStart = try unwrap(secondBody.rect(for: 0), "跨段起点没有文字位置"), targetPt = try point(for: 5)
            gesture(at: CGPoint(x: pStart.minX + 0.1, y: pStart.midY), in: secondBody, target: secondBody.label) {
                secondBody.label.selectionRange = nil
                move(to: targetPt)
            }
            try expect(sp.selection.hasSelection && !probeBody.displayedSelectionRects.isEmpty && !sp.selectionActions.isHidden, "局部选区为空时漏掉了反向跨段拖动")

            sp.selection.select(from: .init(blockID: probeMsg.blocks[0].id, character: 5), to: .init(blockID: probeMsg.blocks[1].id, character: 9))
            let crossExcerpt = sp.selection.text()
            let expectedCross = probeBody.copyText(range: NSRange(location: 5, length: probeLabel.attributedText.length - 5))
                + "\n\n" + secondBody.copyText(range: NSRange(location: 0, length: 9))
            try expect(crossExcerpt == expectedCross && otherLabel.selectionRange == otherRange, "跨段复制内容或其他控件选区错误")
            sp.input.text = "已经写好的草稿"
            var quotedPassage: String?
            sp.quoteText = { text, _ in
                quotedPassage = text
                return true
            }
            sp.selectionActions.quoteButton.sendActions(for: .touchUpInside)
            try expect(sp.input.text == "已经写好的草稿" && quotedPassage == crossExcerpt && !sp.selection.hasSelection && sp.selectionActions.isHidden, "胶囊引用状态错误")

            try await drag(from: 4, to: 18)
            let reflowExcerpt = sp.selection.text()
            sp.maximumBodyWidth = sp.bodyWidth / 2
            sp.relayout()
            sp.collection.layoutIfNeeded()
            try expect(sp.selection.text() == reflowExcerpt && !probeBody.displayedSelectionRects.isEmpty, "正文重新换行后选区或高亮丢失")
            sp.selection.select(from: .init(blockID: probeMsg.blocks[0].id, character: 0), to: .init(blockID: probeMsg.blocks[0].id, character: probeLabel.attributedText.length))
            sp.updateSelectionActions()
            try expect(!sp.selectionActions.isHidden && !sp.selection.visibleSelectionRects(in: sp.view).contains { $0.intersects(sp.selectionActions.frame) }, "有空白空间时胶囊仍遮挡多行选中文字")
            gesture(at: CGPoint(x: 1, y: 1), in: sp.collection, target: sp.collection)
            try expectCleared("点击空白后遗留选区、胶囊或高亮", checkHighlight: true)

            let linkURL = URL(string: "https://example.com/selection-check")!
            let linkMsg = await sp.loadSingle("[普通正文链接](\(linkURL.absoluteString))\n\n```swift\nlet quoted = 42\n```", author: "选区链接与代码检查")
            let linkBody = sp.store.view(for: linkMsg.blocks[0], width: sp.bodyWidth)
            let linkLayout = TextLabel.Layout(attributedString: linkBody.label.attributedText)
            linkLayout.containerSize = linkBody.label.bounds.size
            _ = linkLayout.sizeThatFits(linkBody.label.bounds.size)
            linkLayout.updateHighlightRegions()
            let linkRegion = try unwrap(linkLayout.highlightRegions.first { $0.kind == .link }, "普通正文链接没有高亮点击区域")
            var openedLink: URL?
            linkBody.onLink = { openedLink = $0 }
            sp.selection.textLabelView(linkBody.label, didTapHighlightRegion: linkRegion, at: .zero)
            try expect(linkBody.record?.preparedText != nil && openedLink == linkURL, "预排版正文链接没有转发到原始点击处理")

            let codeBody = sp.store.view(for: linkMsg.blocks[1], width: sp.bodyWidth), codeLabel = try unwrap(codeBody.attachmentLabels.first, "代码选区没有文字控件")
            @MainActor func codeGesture(_ during: () -> Void) { gesture(at: .zero, in: codeLabel, target: codeLabel, during: during) }
            codeGesture { codeLabel.selectionRange = NSRange(location: 4, length: 6) }
            try expect(sp.selection.text() == "quoted" && !sp.selectionActions.isHidden && !codeBody.displayedSelectionRects.isEmpty, "代码选字没有接入胶囊或高亮")
            sp.selectionActions.copyButton.sendActions(for: .touchUpInside)
            try expect(UIPasteboard.general.string == "quoted" && !sp.selection.hasSelection && capsule.copyFeedback == .confirmation && capsule.quoteButton.isHidden, "代码胶囊复制或收起错误")
            codeGesture {
                codeLabel.selectionRange = NSRange(location: 4, length: 6)
                codeLabel.selectionRange = nil
            }
            try expectCleared("代码拖回空选区后遗留胶囊")
            codeGesture { codeLabel.selectionRange = NSRange(location: 4, length: 6) }
            sp.removeMessages(except: [])
            try expectCleared("移除所选消息后遗留胶囊")
        }
    }

    private func runCardCodeAndLongAnswerChecks() async throws {
        let blocks = messages[0].blocks
        try await check("card_draft_and_fold_persist") {
            let card = try unwrap(blocks.first { if case .card = $0.kind { true } else { false } }, "未找到摘记卡")
            let cardView = store.view(for: card, width: bodyWidth), draftView = cardView.subviews.compactMap { $0 as? UITextView }.first!
            draftView.text = "用户的摘记草稿"
            cardView.textViewDidChange(draftView)
            (cardView.subviews.first { $0.accessibilityIdentifier == "toggle-card" } as! UIButton).sendActions(for: .touchUpInside)
            while changeScheduled { await Task.yield() }
            store.reset()
            reloadCollection()
            let restored = store.view(for: card, width: bodyWidth).subviews.compactMap { $0 as? UITextView }.first!
            try expect(restored.text == draftView.text && restored.isHidden && card.collapsed, "摘记草稿或折叠状态丢失")
        }
        try await check("code_highlight_selection_and_scroll_persist") {
            let code = try unwrap(blocks.first { if case let .codeBlock(lang, _) = $0.node { lang == "swift" } else { false } }, "没有代码附件")
            let codeView = store.view(for: code, width: bodyWidth)
            let codeLabel = try unwrap(codeView.attachmentLabels.first, "代码没有可选择文字"), scroller = try unwrap(codeView.scrollViews(in: codeView.markdown).first, "代码没有横向滚动控件")
            let highlighted = codeLabel.attributedText.copy() as! NSAttributedString
            codeLabel.selectionRange = NSRange(location: 3, length: 16)
            scroller.contentOffset.x = min(80, max(0, scroller.contentSize.width - scroller.bounds.width))
            try expect(scroller.contentOffset.x > 0, "长代码没有可横向阅读的完整宽度")
            codeView.saveInteractionState()
            let offset = scroller.contentOffset.x
            store.reset()
            CodeHighlighter.current.renderCache.removeAll()
            reloadCollection()
            let restored = store.view(for: code, width: bodyWidth)
            restored.restoreInteractionState()
            try expect(restored.attachmentLabels.first?.selectionRange == NSRange(location: 3, length: 16)
                && restored.scrollViews(in: restored.markdown).first?.contentOffset.x == offset
                && restored.attachmentLabels.first?.attributedText.isEqual(to: highlighted) == true
                && !code.content.highlightMaps.isEmpty, "代码附件复用或高亮恢复失败")
        }
        try await check("math_image_and_diagram_resources") {
            if AppDelegate.checksConversation, let diagram = blocks.first(where: { if case .diagram = $0.kind { true } else { false } }) {
                let path = IndexPath(item: blocks.firstIndex(where: { $0 === diagram })! + 1, section: 0)
                scrollTo(path, at: .centeredVertically)
                let vis = try unwrap(cellBody(at: path), "关系图没有显示在当前会话中")
                try await waitUntil("回收视图后关系图没有重新绘制", seconds: 10) { vis.diagramRendered }
                let data = try unwrap(try await vis.diagramSnapshot()?.pngData(), "关系图没有生成实际渲染快照")
                try CatalystBusinessCheck.mkdir(LabMetrics.directory)
                try data.write(to: LabMetrics.directory.appendingPathComponent("diagram.png"))
            }
        }
        selection.clear()
        try await check("single_long_answer_complete_and_revisitable") {
            await loadAndPrepare("long")
            try expect(messages.count == 1 && collection.numberOfSections == 1 && messages[0].markdown == LabFixture.longAnswer, "单条长回答被拆成假消息或截断")
            scrollToLatest()
            let answer = messages[0], tailPath = IndexPath(item: answer.blocks.count, section: 0)
            scrollTo(tailPath, at: .bottom)
            try expect(cellBody(at: tailPath)?.copyText().trimmingCharacters(in: .newlines)
                == LabFixture.longAnswer.components(separatedBy: "\n\n").last, "长回答最后一段未真实显示")
            let longCode = try unwrap(answer.blocks.first { if case let .codeBlock(_, text) = $0.node { text.trimmingCharacters(in: .whitespacesAndNewlines) == LabFixture.longCode } else { false } }, "长代码缺失")
            try expect(store.view(for: longCode, width: bodyWidth).copyText().contains(LabFixture.longCode), "长代码正文被截断")
            await sampleScrollAsync()
        }
        selection.clear()
    }
#endif
}
