import SwiftUI
import WeiBeiCore

/// 浮窗直接编辑该选区会话的草稿；主对话沿用本地编辑状态。
struct ComposerView<Header: View>: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @ObservedObject var agentAccount = AgentAccountService.shared
    @State private var mainDraft = ""
    @State private var editorHeight: CGFloat = 0
    @State private var previewHeight: CGFloat = 0
    @State private var suggestionHovered = false
    @State private var editorActive = false
    @State private var focusRequest = 0
    @State private var showsReasoningPicker = false
    var prompt: String
    var focused: FocusState<Bool>.Binding
    var fontSize: CGFloat
    var lineLimit: ClosedRange<Int>?
    var height: CGFloat
    /// Optional safety cap for a compact composer hosted inside a floating surface.
    var compactMaxHeight: CGFloat? = nil
    var sendButtonSize: CGFloat
    var trailingPadding: CGFloat
    var sendTrailing: CGFloat
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 0
    var isFloating = false
    var focusesOnAppear = false
    var focusTrigger = 0
    var showsReasoningEffort = false
    var sessionID: UUID? = nil
    var hasAttachedHeader = false
    @ViewBuilder var header: () -> Header
    var submit: () -> Void

    @MainActor
    init(
        agentAccount: AgentAccountService? = nil,
        prompt: String,
        focused: FocusState<Bool>.Binding,
        fontSize: CGFloat,
        lineLimit: ClosedRange<Int>?,
        height: CGFloat,
        compactMaxHeight: CGFloat? = nil,
        sendButtonSize: CGFloat,
        trailingPadding: CGFloat,
        sendTrailing: CGFloat,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 0,
        isFloating: Bool = false,
        focusesOnAppear: Bool = false,
        focusTrigger: Int = 0,
        showsReasoningEffort: Bool = false,
        sessionID: UUID? = nil,
        hasAttachedHeader: Bool = false,
        @ViewBuilder header: @escaping () -> Header,
        submit: @escaping () -> Void
    ) {
        _agentAccount = ObservedObject(wrappedValue: agentAccount ?? .shared)
        self.prompt = prompt
        self.focused = focused
        self.fontSize = fontSize
        self.lineLimit = lineLimit
        self.height = height
        self.compactMaxHeight = compactMaxHeight
        self.sendButtonSize = sendButtonSize
        self.trailingPadding = trailingPadding
        self.sendTrailing = sendTrailing
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.isFloating = isFloating
        self.focusesOnAppear = focusesOnAppear
        self.focusTrigger = focusTrigger
        self.showsReasoningEffort = showsReasoningEffort
        self.sessionID = sessionID
        self.hasAttachedHeader = hasAttachedHeader
        self.header = header
        self.submit = submit
    }

    private var targetID: UUID? { isFloating ? sessionID : store.activeStudySessionID }
    private var isRunning: Bool { targetID.map { store.isAgentRunning(in: $0) } ?? false }
    private var isStopping: Bool { targetID.flatMap { store.agentRuns[$0]?.isStoppingAgent } ?? false }

    private var visibleDraft: String { isFloating ? store.composerDraft(for: sessionID) : mainDraft }

    private var editorDraft: Binding<String> {
        guard isFloating else { return $mainDraft }
        return Binding(
            get: { store.composerDraft(for: sessionID) },
            set: { store.saveComposerDraft($0, for: sessionID) }
        )
    }

    private var canSend: Bool {
        !isStopping
            && !visibleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasReasoningControl: Bool {
        showsReasoningEffort && !agentAccount.reasoningLevels(provider: store.agentProviderID, model: store.agentReasoningModelName).isEmpty
    }

    private var showsControl: Bool {
        isRunning || canSend
    }

    private var suggestionInk: Color {
        Color(white: store.appearanceMode.isDark ? 0.68 : 0.42)
    }

    var body: some View {
        let suggestion = visibleDraft.isEmpty ? store.composerSuggestion(in: targetID) : nil
        let showsPrompt = visibleDraft.isEmpty && (isFloating || !editorActive)
        let textHeight = max(editorHeight, suggestion == nil ? 0 : previewHeight, fontSize + 3)
        let isMultiline = textHeight > (fontSize * textScale) * 1.65
        let corner: CGFloat = isFloating
            ? WeiBeiMetric.controlRadius
            : ((hasAttachedHeader || isMultiline) ? 16 : 22)
        let reservedControlHeight = sendButtonSize * textScale + verticalPadding * 2
        let controlBottomInset = max(verticalPadding, (height - sendButtonSize * textScale) / 2)
        let controlWidth = sendButtonSize * textScale + sendTrailing
        let textTrailingInset = max(trailingPadding, controlWidth) - (suggestion == nil ? 0 : controlWidth)
        let rowAlignment: VerticalAlignment = suggestion == nil ? .bottom : .lastTextBaseline
        VStack(spacing: 0) {
            if hasAttachedHeader {
                header()
                    .transition(.opacity)
            }
            HStack(alignment: rowAlignment, spacing: 0) {
                Text(suggestion?.text ?? prompt)
                    .weiBeiText(fontSize)
                    .foregroundStyle(suggestion == nil ? WeiBeiTheme.placeholderInk : suggestionInk)
                    .lineLimit(suggestion == nil ? 1 : lineLimit?.upperBound)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .alignmentGuide(.lastTextBaseline) { $0[.lastTextBaseline] }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        previewHeight = $0
                    }
                    .opacity(suggestion != nil || showsPrompt ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(height: textHeight, alignment: .topLeading)
                    .background(alignment: .topLeading) {
                        AgentComposerTextEditor(
                            text: editorDraft,
                            measuredHeight: $editorHeight,
                            active: $editorActive,
                            focused: focused,
                            fontSize: fontSize,
                            lineLimit: lineLimit,
                            focusRequest: focusRequest,
                            appearanceMode: store.appearanceMode,
                            accessibilityLabel: prompt,
                            acceptSuggestion: suggestion.map { candidate in { acceptSuggestion(candidate) } },
                            submit: commitAndSubmit
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: textHeight)
                        .accessibilityIdentifier("agent-composer-compact")
                    }
                    .padding(.vertical, verticalPadding)
                    .padding(.trailing, hasReasoningControl ? 0 : textTrailingInset)
                    .padding(.horizontal, horizontalPadding)
                    .frame(maxWidth: .infinity, minHeight: max(height, reservedControlHeight), alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { focusRequest &+= 1 }
                    .overlay(alignment: .bottomTrailing) {
                        if !hasReasoningControl && suggestion == nil && showsControl {
                            composerAction(nil)
                                .padding(.trailing, sendTrailing)
                                .padding(.bottom, controlBottomInset)
                        }
                    }
                if hasReasoningControl {
                    HStack(alignment: suggestion == nil ? .center : .lastTextBaseline, spacing: 12) {
                        reasoningEffortPicker
                        composerAction(suggestion)
                    }
                    .padding(.trailing, sendTrailing)
                    .padding(.bottom, suggestion == nil ? controlBottomInset : 0)
                } else if let suggestion {
                    composerAction(suggestion)
                        .padding(.trailing, sendTrailing)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: min(
                max(height, textHeight + verticalPadding * 2, reservedControlHeight),
                compactMaxHeight.map { $0 * textScale } ?? .greatestFiniteMagnitude
            ), alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .weibeiComposerCard(
            cornerRadius: corner,
            focused: focused.wrappedValue,
            fill: isFloating ? WeiBeiTheme.paperInset.opacity(0.38) : WeiBeiTheme.paperRaised
        )
        .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .animation(reduceMotion ? nil : WeiBeiMotion.layout, value: hasAttachedHeader)
        .animation(reduceMotion ? nil : WeiBeiMotion.layout, value: isMultiline)
        .onAppear {
            if !isFloating { mainDraft = store.composerDraft(for: targetID) }
            if focusesOnAppear || focused.wrappedValue { focusRequest &+= 1 }
        }
        .onChange(of: focused.wrappedValue) { _, focused in
            if focused { focusRequest &+= 1 }
        }
        .onChange(of: focusTrigger) { _, _ in focusRequest &+= 1 }
        .onChange(of: suggestion == nil) { _, cleared in
            if cleared { suggestionHovered = false }
        }
        .onChange(of: targetID) { _, id in
            if !isFloating { mainDraft = store.composerDraft(for: id) }
        }
        .onReceive(store.$agentDraft) { newValue in
            guard !isFloating, mainDraft != newValue else { return }
            mainDraft = newValue
        }
        .onChange(of: mainDraft) { _, newValue in
            store.saveComposerDraft(newValue, for: targetID)
            guard focused.wrappedValue else { return }
            guard let span = WeiBeiPerf.begin(
                "input.agent_to_next_main_queue_proxy"
            ) else {
                return
            }
            DispatchQueue.main.async {
                WeiBeiPerf.end(
                    span,
                    extra:
                        "outcome=completed endpoint=next_main_queue_proxy"
                )
            }
        }
        .onChange(of: store.agentReasoningModelKey) { _, _ in showsReasoningPicker = false }
        .task(id: store.activeAgentProfileID.uuidString
            + store.agentProviderID.rawValue
            + store.agentBaseURL
            + store.agentAuthMethod.rawValue) {
            guard showsReasoningEffort, store.agentProviderID == .openaiCodex else { return }
            agentAccount.refreshReasoningCatalogIfNeeded(
                provider: store.agentProviderID,
                baseURL: store.agentBaseURL,
                authMethod: store.agentAuthMethod
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentOAuthDidSucceed)) { _ in
            guard showsReasoningEffort, store.agentProviderID == .openaiCodex else { return }
            agentAccount.refreshModels(
                provider: store.agentProviderID,
                baseURL: store.agentBaseURL,
                authMethod: store.agentAuthMethod
            )
        }
    }

    @ViewBuilder
    private func composerAction(_ suggestion: AgentComposerSuggestion?) -> some View {
        if let suggestion {
            Button {
                _ = acceptSuggestion(suggestion)
            } label: {
                Text("Tab")
                    .weiBeiText(11)
                    .foregroundStyle(suggestionHovered ? WeiBeiTheme.ink : suggestionInk)
                    .frame(width: sendButtonSize * textScale, height: sendButtonSize * textScale)
                    .alignmentGuide(.lastTextBaseline) { $0[.lastTextBaseline] }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { suggestionHovered = $0 }
            .accessibilityLabel(store.ui("采用建议", "Use suggestion"))
            .accessibilityValue(suggestion.text)
            .accessibilityIdentifier("agent-composer-suggestion")
            .help(suggestion.text)
        } else {
            sendButton
                .opacity(showsControl ? 1 : 0)
                .disabled(!showsControl)
                .accessibilityHidden(!showsControl)
        }
    }

    private func acceptSuggestion(_ suggestion: AgentComposerSuggestion) -> Bool {
        guard visibleDraft.isEmpty, let targetID,
              store.acceptComposerSuggestion(suggestion, in: targetID) else { return false }
        if !isFloating { mainDraft = suggestion.text }
        focusRequest &+= 1
        return true
    }

    private var reasoningEffortPicker: some View {
        Button {
            showsReasoningPicker.toggle()
        } label: {
            HStack(spacing: 5) {
                ZStack(alignment: .leading) {
                    // Reserve the widest mode label so selection never resizes the editor.
                    ForEach(AgentReasoningMode.allCases, id: \.self) { mode in
                        Text(mode.label).hidden().accessibilityHidden(true)
                    }
                    Text(store.agentReasoningMode.label)
                }
                .weiBeiText(fontSize, weight: .regular)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9 * textScale, weight: .medium))
            }
            .padding(.horizontal, 6)
            .frame(minHeight: sendButtonSize * textScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(ReasoningModeButtonStyle(selected: showsReasoningPicker))
        .fixedSize()
        .popover(isPresented: $showsReasoningPicker, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            ReasoningModeMenu(selection: store.agentReasoningMode) { mode in
                store.agentReasoningMode = mode
                showsReasoningPicker = false
            }
        }
        .accessibilityLabel(store.ui("推理模式", "Reasoning mode"))
        .accessibilityValue(store.agentReasoningMode.label)
        .help(store.ui("Flash 快速回答，Think 深入思考。可在对话设置中调整对应强度。", "Flash for quick answers, Think for deeper reasoning. Configure their effort in Chat settings."))
        .accessibilityIdentifier("agent-reasoning-effort")
    }

    private func commitAndSubmit() {
        // A1: 正在回答或正在停止时，回车不做任何事；停止只留给停止按钮。
        guard !isRunning, canSend else { return }
        if !isFloating { store.saveComposerDraft(mainDraft, for: targetID) }
        submit()
    }

    private var sendButton: some View {
        Button {
            if isRunning, let targetID { store.cancelAgentRequest(in: targetID) }
            else { commitAndSubmit() }
        } label: {
            Image(systemName: isRunning ? "stop.fill" : isFloating ? "paperplane.fill" : "arrow.up")
        }
        .buttonStyle(WeiBeiIconButtonStyle(
            size: sendButtonSize,
            prominence: isRunning ? .neutral : .primary,
            cornerRadius: sendButtonSize / 2
        ))
        .accessibilityLabel(Text(isRunning ? store.ui("停止回答", "Stop response") : store.ui("发送", "Send")))
        .help(isRunning ? store.ui("停止回答", "Stop response") : store.ui("发送", "Send"))
        .keyboardShortcut(focused.wrappedValue && !isRunning ? KeyboardShortcut(.return, modifiers: [.command]) : nil)
        .transition(WeiBeiTransition.floating)
        .animation(WeiBeiMotion.visibility(showsControl), value: showsControl)
        .weiBeiFadeWhenReducingMotion(showsControl)
    }
}

extension ComposerView where Header == EmptyView {
    @MainActor
    init(
        agentAccount: AgentAccountService? = nil,
        prompt: String,
        focused: FocusState<Bool>.Binding,
        fontSize: CGFloat,
        lineLimit: ClosedRange<Int>?,
        height: CGFloat,
        compactMaxHeight: CGFloat? = nil,
        sendButtonSize: CGFloat,
        trailingPadding: CGFloat,
        sendTrailing: CGFloat,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 0,
        isFloating: Bool = false,
        focusesOnAppear: Bool = false,
        focusTrigger: Int = 0,
        showsReasoningEffort: Bool = false,
        sessionID: UUID? = nil,
        submit: @escaping () -> Void
    ) {
        self.init(
            agentAccount: agentAccount,
            prompt: prompt,
            focused: focused,
            fontSize: fontSize,
            lineLimit: lineLimit,
            height: height,
            compactMaxHeight: compactMaxHeight,
            sendButtonSize: sendButtonSize,
            trailingPadding: trailingPadding,
            sendTrailing: sendTrailing,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            isFloating: isFloating,
            focusesOnAppear: focusesOnAppear,
            focusTrigger: focusTrigger,
            showsReasoningEffort: showsReasoningEffort,
            sessionID: sessionID,
            hasAttachedHeader: false,
            header: { EmptyView() },
            submit: submit
        )
    }
}

private struct ReasoningModeMenu: View {
    let selection: AgentReasoningMode
    let choose: (AgentReasoningMode) -> Void
    @State private var hoveredMode: AgentReasoningMode?

    var body: some View {
        VStack(spacing: 6) {
            ForEach(AgentReasoningMode.allCases, id: \.self) { mode in
                Button { choose(mode) } label: {
                    HStack(spacing: 24) {
                        Text(mode.label)
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark")
                            .opacity(mode == selection ? 1 : 0)
                    }
                    .weiBeiText(13)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ReasoningModeButtonStyle(
                    selected: mode == selection,
                    menuHovered: hoveredMode == mode
                ))
                .onContinuousHover { phase in
                    switch phase {
                    case .active:
                        hoveredMode = mode
                    case .ended:
                        if hoveredMode == mode { hoveredMode = nil }
                    }
                }
                .accessibilityAddTraits(mode == selection ? .isSelected : [])
            }
        }
        .padding(10)
        .fixedSize(horizontal: true, vertical: true)
        .presentationBackground(WeiBeiTheme.paperRaised)
    }
}

/// Menu rows receive pointer state from their whole button, outside the label style.
private struct ReasoningModeButtonStyle: ButtonStyle {
    var selected: Bool
    var menuHovered: Bool? = nil

    func makeBody(configuration: Configuration) -> some View {
        ReasoningModeButtonBody(configuration: configuration, selected: selected, menuHovered: menuHovered)
    }
}

private struct ReasoningModeButtonBody: View {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @State private var triggerHovered = false
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let menuHovered: Bool?
    private var hovering: Bool { menuHovered ?? triggerHovered }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .foregroundStyle(WeiBeiTheme.secondaryInk)
            .background {
                shape
                    .fill(hovering || configuration.isPressed ? WeiBeiTheme.paperRaised : Color.clear)
                    .overlay {
                        shape
                            .fill(WeiBeiTheme.ink.opacity(configuration.isPressed ? 0.16 : hovering ? 0.11 : selected ? 0.04 : 0))
                    }
                    .compositingGroup()
                    .shadow(
                        color: Color.black.opacity(hovering && !configuration.isPressed ? 0.18 : 0),
                        radius: 3, y: 1
                    )
            }
            .contentShape(.interaction, shape)
            .onHover { if menuHovered == nil { triggerHovered = $0 } }
            .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hovering)
            .animation(reduceMotion || configuration.isPressed ? nil : WeiBeiMotion.press, value: configuration.isPressed)
    }
}
