import SwiftUI
import WeiBeiCore

/// 浮窗直接编辑该选区会话的草稿；主对话沿用本地编辑状态。
struct ComposerView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @State private var ui = (
        mainDraft: "", editorHeight: CGFloat(0), previewHeight: CGFloat(0),
        suggestionHovered: false, editorActive: false, showsReasoningPicker: false, triggerHovered: false,
        focusRequest: 0, hoveredMode: nil as AgentReasoningMode?
    )

    @ObservedObject var agentAccount: AgentAccountService = .shared
    var prompt: String, focused: FocusState<Bool>.Binding, fontSize: CGFloat, lineLimit: ClosedRange<Int>?
    var height: CGFloat, compactMaxHeight: CGFloat? = nil, sendButtonSize: CGFloat, trailingPadding: CGFloat, sendTrailing: CGFloat
    var horizontalPadding: CGFloat = 10, verticalPadding: CGFloat = 0, isFloating = false, focusesOnAppear = false
    var focusTrigger = 0, showsReasoningEffort = false, sessionID: UUID? = nil, attachedHeader: AnyView? = nil, submit: () -> Void

    private var targetID: UUID? { isFloating ? sessionID : store.activeStudySessionID }
    private var isRunning: Bool { targetID.map { store.isAgentRunning(in: $0) } ?? false }
    private var isStopping: Bool { targetID.flatMap { store.agentRuns[$0]?.isStoppingAgent } ?? false }
    private var visibleDraft: String { isFloating ? store.composerDraft(for: sessionID) : ui.mainDraft }
    private var editorDraft: Binding<String> { isFloating ? Binding(get: { store.composerDraft(for: sessionID) }, set: { store.saveComposerDraft($0, for: sessionID) }) : $ui.mainDraft }
    private var canSend: Bool { !isStopping && !visibleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasReasoningControl: Bool { showsReasoningEffort && !agentAccount.reasoningLevels(provider: store.agentProviderID, model: store.agentReasoningModelName).isEmpty }
    private var showsControl: Bool { isRunning || canSend }
    private var suggestionInk: Color { Color(white: store.appearanceMode.isDark ? 0.68 : 0.42) }

    var body: some View {
        let suggestion = visibleDraft.isEmpty ? store.composerSuggestion(in: targetID) : nil
        let textHeight = max(ui.editorHeight, suggestion == nil ? 0 : ui.previewHeight, fontSize + 3)
        let isMultiline = textHeight > (fontSize * textScale) * 1.65
        let corner: CGFloat = isFloating ? WeiBeiMetric.controlRadius : ((attachedHeader != nil || isMultiline) ? 16 : 22)
        let (btnH, reservedH) = (sendButtonSize * textScale, sendButtonSize * textScale + verticalPadding * 2)
        let (bottomInset, controlW) = (max(verticalPadding, (height - btnH) / 2), btnH + sendTrailing)
        let textTrailing = max(trailingPadding, controlW) - (suggestion == nil ? 0 : controlW)
        let refreshID = store.activeAgentProfileID.uuidString + store.agentProviderID.rawValue + store.agentBaseURL + store.agentAuthMethod.rawValue

        VStack(spacing: 0) {
            if let attachedHeader { attachedHeader.transition(.opacity) }
            HStack(alignment: suggestion == nil ? .bottom : .lastTextBaseline, spacing: 0) {
                Text(suggestion?.text ?? prompt)
                    .weiBeiText(fontSize).foregroundStyle(suggestion == nil ? WeiBeiTheme.placeholderInk : suggestionInk)
                    .lineLimit(suggestion == nil ? 1 : lineLimit?.upperBound).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).alignmentGuide(.lastTextBaseline) { $0[.lastTextBaseline] }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.previewHeight = $0 }
                    .opacity(suggestion != nil || (visibleDraft.isEmpty && (isFloating || !ui.editorActive)) ? 1 : 0)
                    .allowsHitTesting(false).accessibilityHidden(true).frame(height: textHeight, alignment: .topLeading)
                    .background(alignment: .topLeading) {
                        AgentComposerTextEditor(
                            text: editorDraft, measuredHeight: $ui.editorHeight, active: $ui.editorActive, focused: focused,
                            fontSize: fontSize, lineLimit: lineLimit, focusRequest: ui.focusRequest, appearanceMode: store.appearanceMode,
                            accessibilityLabel: prompt, acceptSuggestion: suggestion.map { c in { acceptSuggestion(c) } }, submit: commitAndSubmit
                        ).frame(maxWidth: .infinity).frame(height: textHeight).accessibilityIdentifier("agent-composer-compact")
                    }
                    .padding(.vertical, verticalPadding).padding(.trailing, hasReasoningControl ? 0 : textTrailing).padding(.horizontal, horizontalPadding)
                    .frame(maxWidth: .infinity, minHeight: max(height, reservedH), alignment: .leading)
                    .contentShape(Rectangle()).onTapGesture { ui.focusRequest &+= 1 }
                    .overlay(alignment: .bottomTrailing) {
                        if !hasReasoningControl && suggestion == nil && showsControl { composerAction(nil).padding(.trailing, sendTrailing).padding(.bottom, bottomInset) }
                    }
                if hasReasoningControl {
                    HStack(alignment: suggestion == nil ? .center : .lastTextBaseline, spacing: 12) {
                        reasoningEffortPicker
                        composerAction(suggestion)
                    }.padding(.trailing, sendTrailing).padding(.bottom, suggestion == nil ? bottomInset : 0)
                } else if let suggestion {
                    composerAction(suggestion).padding(.trailing, sendTrailing)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: min(max(height, textHeight + verticalPadding * 2, reservedH), compactMaxHeight.map { $0 * textScale } ?? .greatestFiniteMagnitude), alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .weibeiComposerCard(cornerRadius: corner, focused: focused.wrappedValue, fill: isFloating ? WeiBeiTheme.paperInset.opacity(0.38) : WeiBeiTheme.paperRaised)
        .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .animation(reduceMotion ? nil : WeiBeiMotion.layout, value: attachedHeader != nil)
        .animation(reduceMotion ? nil : WeiBeiMotion.layout, value: isMultiline)
        .onAppear {
            if !isFloating { ui.mainDraft = store.composerDraft(for: targetID) }
            if focusesOnAppear || focused.wrappedValue { ui.focusRequest &+= 1 }
        }
        .onChange(of: focused.wrappedValue) { _, on in if on { ui.focusRequest &+= 1 } }
        .onChange(of: focusTrigger) { _, _ in ui.focusRequest &+= 1 }
        .onChange(of: suggestion == nil) { _, cleared in if cleared { ui.suggestionHovered = false } }
        .onChange(of: targetID) { _, id in if !isFloating { ui.mainDraft = store.composerDraft(for: id) } }
        .onReceive(store.$agentDraft) { value in if !isFloating, ui.mainDraft != value { ui.mainDraft = value } }
        .onChange(of: ui.mainDraft) { _, newValue in
            store.saveComposerDraft(newValue, for: targetID)
            guard focused.wrappedValue, let span = WeiBeiPerf.begin("input.agent_to_next_main_queue_proxy") else { return }
            DispatchQueue.main.async { WeiBeiPerf.end(span, extra: "outcome=completed endpoint=next_main_queue_proxy") }
        }
        .onChange(of: store.agentReasoningModelKey) { _, _ in ui.showsReasoningPicker = false }
        .task(id: refreshID) { refreshCodexCatalog(models: false) }
        .onReceive(NotificationCenter.default.publisher(for: .weiBeiAgentOAuthDidSucceed)) { _ in refreshCodexCatalog(models: true) }
    }

    private func refreshCodexCatalog(models: Bool) {
        guard showsReasoningEffort, store.agentProviderID == .openaiCodex else { return }
        if models { agentAccount.refreshModels(provider: store.agentProviderID, baseURL: store.agentBaseURL, authMethod: store.agentAuthMethod) }
        else { agentAccount.refreshReasoningCatalogIfNeeded(provider: store.agentProviderID, baseURL: store.agentBaseURL, authMethod: store.agentAuthMethod) }
    }

    @ViewBuilder
    private func composerAction(_ suggestion: AgentComposerSuggestion?) -> some View {
        if let suggestion {
            Button { _ = acceptSuggestion(suggestion) } label: {
                Text("Tab").weiBeiText(11).foregroundStyle(ui.suggestionHovered ? WeiBeiTheme.ink : suggestionInk)
                    .frame(width: sendButtonSize * textScale, height: sendButtonSize * textScale)
                    .alignmentGuide(.lastTextBaseline) { $0[.lastTextBaseline] }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { ui.suggestionHovered = $0 }
            .accessibilityLabel(store.ui("采用建议", "Use suggestion")).accessibilityValue(suggestion.text)
            .accessibilityIdentifier("agent-composer-suggestion").help(suggestion.text)
        } else {
            let label = isRunning ? store.ui("停止回答", "Stop response") : store.ui("发送", "Send")
            Button { if isRunning, let targetID { store.cancelAgentRequest(in: targetID) } else { commitAndSubmit() } } label: {
                Image(systemName: isRunning ? "stop.fill" : isFloating ? "paperplane.fill" : "arrow.up")
            }
            .buttonStyle(WeiBeiIconButtonStyle(size: sendButtonSize, prominence: isRunning ? .neutral : .primary, cornerRadius: sendButtonSize / 2))
            .accessibilityLabel(Text(label)).help(label)
            .keyboardShortcut(focused.wrappedValue && !isRunning ? KeyboardShortcut(.return, modifiers: [.command]) : nil)
            .transition(WeiBeiTransition.floating).animation(WeiBeiMotion.visibility(showsControl), value: showsControl)
            .weiBeiFadeWhenReducingMotion(showsControl).opacity(showsControl ? 1 : 0).disabled(!showsControl).accessibilityHidden(!showsControl)
        }
    }

    private func acceptSuggestion(_ suggestion: AgentComposerSuggestion) -> Bool {
        guard visibleDraft.isEmpty, let targetID, store.acceptComposerSuggestion(suggestion, in: targetID) else { return false }
        if !isFloating { ui.mainDraft = suggestion.text }
        ui.focusRequest &+= 1
        return true
    }

    private func commitAndSubmit() {
        guard !isRunning, canSend else { return }
        if !isFloating { store.saveComposerDraft(ui.mainDraft, for: targetID) }
        submit()
    }

    private var reasoningEffortPicker: some View {
        Button { ui.showsReasoningPicker.toggle() } label: {
            HStack(spacing: 5) {
                ZStack(alignment: .leading) {
                    ForEach(AgentReasoningMode.allCases, id: \.self) { Text($0.label).hidden().accessibilityHidden(true) }
                    Text(store.agentReasoningMode.label)
                }.weiBeiText(fontSize, weight: .regular)
                Image(systemName: "chevron.down").font(.system(size: 9 * textScale, weight: .medium))
            }.padding(.horizontal, 6).frame(minHeight: sendButtonSize * textScale).contentShape(Rectangle())
        }
        .buttonStyle(ReasoningModeButtonStyle(selected: ui.showsReasoningPicker, hovered: ui.triggerHovered, reduceMotion: reduceMotion))
        .onHover { ui.triggerHovered = $0 }.fixedSize()
        .popover(isPresented: $ui.showsReasoningPicker, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(spacing: 6) {
                ForEach(AgentReasoningMode.allCases, id: \.self) { mode in
                    let isSelected = mode == store.agentReasoningMode
                    Button { (store.agentReasoningMode, ui.showsReasoningPicker) = (mode, false) } label: {
                        HStack(spacing: 24) {
                            Text(mode.label)
                            Spacer(minLength: 0)
                            Image(systemName: "checkmark").opacity(isSelected ? 1 : 0)
                        }.weiBeiText(13).padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(ReasoningModeButtonStyle(selected: isSelected, hovered: ui.hoveredMode == mode, reduceMotion: reduceMotion))
                    .onContinuousHover { if case .active = $0 { ui.hoveredMode = mode } else if ui.hoveredMode == mode { ui.hoveredMode = nil } }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }.padding(10).fixedSize(horizontal: true, vertical: true).presentationBackground(WeiBeiTheme.paperRaised)
        }
        .accessibilityLabel(store.ui("推理模式", "Reasoning mode")).accessibilityValue(store.agentReasoningMode.label)
        .help(store.ui("Flash 快速回答，Think 深入思考。可在对话设置中调整对应强度。", "Flash for quick answers, Think for deeper reasoning. Configure their effort in Chat settings."))
        .accessibilityIdentifier("agent-reasoning-effort")
    }
}

private struct ReasoningModeButtonStyle: ButtonStyle {
    var selected, hovered, reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        let (pressed, shape) = (configuration.isPressed, RoundedRectangle(cornerRadius: 6, style: .continuous))
        configuration.label.foregroundStyle(WeiBeiTheme.secondaryInk)
            .background {
                shape.fill(hovered || pressed ? WeiBeiTheme.paperRaised : .clear)
                    .overlay { shape.fill(WeiBeiTheme.ink.opacity(pressed ? 0.16 : hovered ? 0.11 : selected ? 0.04 : 0)) }
                    .compositingGroup().shadow(color: .black.opacity(hovered && !pressed ? 0.18 : 0), radius: 3, y: 1)
            }
            .contentShape(.interaction, shape)
            .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hovered)
            .animation(reduceMotion || pressed ? nil : WeiBeiMotion.press, value: pressed)
    }
}
