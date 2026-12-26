#if !targetEnvironment(macCatalyst)
import AppKit
import SwiftUI

final class AgentComposerNativeScrollView: NSScrollView {
    private var appliedFocusRequest = 0, pendingFocusRequest = 0

    func applyFocusRequest(_ request: Int) {
        pendingFocusRequest = request
        guard request != appliedFocusRequest, let textView = documentView as? NSTextView,
              let window, window.makeFirstResponder(textView) else { return }
        appliedFocusRequest = request
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyFocusRequest(pendingFocusRequest)
    }
}

struct AgentComposerTextEditor: NSViewRepresentable {
    @Environment(\.weiBeiTextScale) private var textScale
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var active: Bool
    var focused: FocusState<Bool>.Binding
    var fontSize: CGFloat
    var lineLimit: ClosedRange<Int>?
    var focusRequest: Int
    var appearanceMode: WeiBeiAppearanceMode
    var accessibilityLabel: String
    var submitsAgentDraft = true
    var acceptSuggestion: (() -> Bool)? = nil
    var submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> AgentComposerNativeScrollView {
        let scrollView = AgentComposerNativeScrollView(), textView = AgentComposerNativeTextView()
        (scrollView.borderType, scrollView.drawsBackground, scrollView.hasHorizontalScroller, scrollView.hasVerticalScroller, scrollView.autohidesScrollers) =
            (.noBorder, false, false, true, true)
        (textView.delegate, textView.drawsBackground, textView.isRichText, textView.allowsUndo, textView.isHorizontallyResizable, textView.isVerticallyResizable) =
            (context.coordinator, false, false, true, false, true)
        (textView.autoresizingMask, textView.minSize, textView.textContainerInset, textView.string) = ([.width], .zero, .zero, text)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.focusChanged = { [weak coordinator = context.coordinator] in coordinator?.setFocused($0) }
        if let container = textView.textContainer {
            (container.lineFragmentPadding, container.widthTracksTextView, container.containerSize) =
                (0, true, NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        }
        textView.setAccessibilityIdentifier("agent-composer-input")
        scrollView.documentView = textView
        applyPresentation(to: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: AgentComposerNativeScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let hadSuggestion = context.coordinator.parent.acceptSuggestion != nil
        context.coordinator.parent = self
        scrollView.applyFocusRequest(focusRequest)
        applyPresentation(to: textView)
        if !textView.hasMarkedText(), textView.string != text {
            let acceptedSuggestion = textView.string.isEmpty && hadSuggestion
            textView.string = text
            if acceptedSuggestion { textView.setSelectedRange(NSRange(location: text.utf16.count, length: 0)) }
        }
        guard focused.wrappedValue, textView.window?.firstResponder !== textView else { return }
        DispatchQueue.main.async { [weak textView] in
            if let textView, self.focused.wrappedValue { textView.window?.makeFirstResponder(textView) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: AgentComposerNativeScrollView, context: Context) -> CGSize? {
        guard let textView = scrollView.documentView as? NSTextView else { return nil }
        let width = max(proposal.width ?? scrollView.bounds.width, 1)
        let heights = Self.heights(for: textView, width: width, lineLimit: lineLimit)
        textView.frame.size = NSSize(width: width, height: max(heights.content, heights.fitted))
        context.coordinator.report(height: heights.fitted)
        return CGSize(width: width, height: heights.fitted)
    }

    static func heights(for textView: NSTextView, width: CGFloat, lineLimit: ClosedRange<Int>?) -> (content: CGFloat, fitted: CGFloat) {
        guard let textContainer = textView.textContainer, let layoutManager = textView.layoutManager else { return (1, 1) }
        let resolvedWidth = max(width, 1)
        (textView.frame.size.width, textContainer.containerSize) = (resolvedWidth, NSSize(width: resolvedWidth, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.ensureLayout(for: textContainer)
        let lineHeight = layoutManager.defaultLineHeight(for: textView.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize))
        let contentHeight = max(layoutManager.usedRect(for: textContainer).height, layoutManager.extraLineFragmentRect.maxY, lineHeight)
        guard let lineLimit else { return (contentHeight, contentHeight) }
        return (contentHeight, min(max(contentHeight, lineHeight * CGFloat(lineLimit.lowerBound)), lineHeight * CGFloat(lineLimit.upperBound)))
    }

    private func applyPresentation(to textView: NSTextView) {
        let ink = WeiBeiNativePalette.ink(for: appearanceMode)
        (textView.font, textView.textColor, textView.insertionPointColor) = (NSFont.systemFont(ofSize: fontSize * textScale), ink, ink)
        textView.setAccessibilityLabel(accessibilityLabel)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AgentComposerTextEditor
        init(_ parent: AgentComposerTextEditor) { self.parent = parent }

        func setFocused(_ value: Bool) {
            if parent.active != value { parent.active = value }
            if parent.focused.wrappedValue != value { parent.focused.wrappedValue = value }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string { parent.text = textView.string }
            guard let scrollView = textView.enclosingScrollView, scrollView.bounds.width > 1 else { return }
            report(height: AgentComposerTextEditor.heights(for: textView, width: scrollView.bounds.width, lineLimit: parent.lineLimit).fitted)
        }

        func report(height: CGFloat) {
            guard height.isFinite, abs(parent.measuredHeight - height) > 0.5 else { return }
            let measuredHeight = parent.$measuredHeight
            DispatchQueue.main.async { if abs(measuredHeight.wrappedValue - height) > 0.5 { measuredHeight.wrappedValue = height } }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertTab(_:)),
               textView.string.isEmpty, !textView.hasMarkedText(), parent.acceptSuggestion?() == true { return true }
            let isReturn = commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            guard isReturn, !parent.submitsAgentDraft, !textView.hasMarkedText(), NSApp.currentEvent?.modifierFlags.contains(.shift) != true else { return false }
            parent.submit()
            return true
        }
    }
}

private final class AgentComposerNativeTextView: NSTextView {
    var focusChanged: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focusChanged?(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { focusChanged?(false) }
        return ok
    }
}
#endif
