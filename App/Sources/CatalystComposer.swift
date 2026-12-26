import UIKit
import SwiftUI

struct AgentComposerTextEditor: UIViewRepresentable {
    @Environment(\.weiBeiTextScale) private var textScale
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var active: Bool
    var focused: FocusState<Bool>.Binding, fontSize: CGFloat
    var lineLimit: ClosedRange<Int>?
    var focusRequest: Int, appearanceMode: WeiBeiAppearanceMode, accessibilityLabel: String
    var submitsAgentDraft = true, acceptSuggestion: (() -> Bool)? = nil
    var submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ComposerTextView {
        let v = ComposerTextView(), c = context.coordinator
        (v.backgroundColor, v.delegate, v.textContainerInset, v.textContainer.lineFragmentPadding, v.accessibilityIdentifier, v.text) = (.clear, c, .zero, 0, "agent-composer-input", text)
        (v.onLayout, v.onAttachment) = ({ [weak c] in c?.report($0) }, { [weak v, weak c] in if let v { c?.applyFocus(to: v) } })
        return v
    }

    func updateUIView(_ view: ComposerTextView, context: Context) {
        let c = context.coordinator, size = fontSize * textScale
        c.parent = self
        var dirty = false
        if c.appliedFontSize != size { (c.appliedFontSize, view.font, dirty) = (size, .systemFont(ofSize: size), true) }
        if c.appliedAppearance != appearanceMode {
            let ink = WeiBeiNativePalette.ink(for: appearanceMode)
            (c.appliedAppearance, view.textColor, view.tintColor) = (appearanceMode, ink, ink)
        }
        if c.appliedLineLimit != lineLimit { (c.appliedLineLimit, dirty) = (lineLimit, true) }
        if view.accessibilityLabel != accessibilityLabel { view.accessibilityLabel = accessibilityLabel }
        view.submitAgentDraft = submitsAgentDraft ? submit : nil
        if view.markedTextRange == nil, view.text != text {
            let accepted = !view.hasText && view.acceptSuggestion != nil
            view.text = text
            if accepted { view.selectedRange = NSRange(location: text.utf16.count, length: 0) }
            dirty = true
        }
        view.acceptSuggestion = acceptSuggestion
        c.applyFocus(to: view)
        if dirty { view.setNeedsLayout() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerTextView, context: Context) -> CGSize? {
        let w = max(1, proposal.width ?? uiView.bounds.width)
        return CGSize(width: w, height: Self.heights(uiView, width: w, lineLimit: lineLimit).fitted)
    }

    private static func heights(_ view: UITextView, width: CGFloat, lineLimit: ClosedRange<Int>?) -> (content: CGFloat, fitted: CGFloat) {
        let content = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height, line = view.font?.lineHeight ?? 20
        return (content, lineLimit.map { min(max(content, line * CGFloat($0.lowerBound)), line * CGFloat($0.upperBound)) } ?? max(line, content))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: AgentComposerTextEditor, appliedFocusRequest = 0, appliedFontSize: CGFloat = -1
        var appliedAppearance: WeiBeiAppearanceMode?, appliedLineLimit: ClosedRange<Int>?
        init(_ parent: AgentComposerTextEditor) { self.parent = parent }
        func applyFocus(to view: UITextView) {
            guard view.window != nil, parent.focusRequest != appliedFocusRequest else { return }
            if !view.isFirstResponder { view.becomeFirstResponder() }
            appliedFocusRequest = parent.focusRequest
        }
        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }
        func textViewDidBeginEditing(_ textView: UITextView) { (parent.active, parent.focused.wrappedValue) = (true, true) }
        func textViewDidEndEditing(_ textView: UITextView) { (parent.active, parent.focused.wrappedValue) = (false, false) }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", textView.markedTextRange == nil, (textView as? ComposerTextView)?.shiftPressed != true else { return true }
            guard !parent.submitsAgentDraft else { return true }
            parent.submit()
            return false
        }
        func report(_ view: UITextView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.bounds.width > 1 else { return }
                let h = AgentComposerTextEditor.heights(view, width: view.bounds.width, lineLimit: parent.lineLimit), scrolls = h.content > h.fitted + 1
                if view.isScrollEnabled != scrolls {
                    view.isScrollEnabled = scrolls
                    if !scrolls { view.contentOffset = .zero }
                    else if view.isFirstResponder, view.markedTextRange == nil { view.scrollRangeToVisible(view.selectedRange) }
                }
                if abs(parent.measuredHeight - h.fitted) > 0.5 { parent.measuredHeight = h.fitted }
            }
        }
    }

    final class ComposerTextView: UITextView {
        var submitAgentDraft: (() -> Void)?
        var shiftPressed = false
        var acceptSuggestion: (() -> Bool)?, onAttachment: (() -> Void)?, onLayout: ((UITextView) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onAttachment?()
        }
        override var keyCommands: [UIKeyCommand]? {
            acceptSuggestion != nil && !hasText && markedTextRange == nil ? [.priority("\t", action: #selector(useSuggestion))] + (super.keyCommands ?? []) : super.keyCommands
        }
        @objc private func useSuggestion() { if !hasText, markedTextRange == nil { _ = acceptSuggestion?() } }
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            shiftPressed = presses.contains { $0.key?.modifierFlags.contains(.shift) == true }
            super.pressesBegan(presses, with: event)
        }
        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            super.pressesEnded(presses, with: event)
            shiftPressed = false
        }
        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            super.pressesCancelled(presses, with: event)
            shiftPressed = false
        }
    }
}
