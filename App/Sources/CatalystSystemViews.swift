import UIKit
import SwiftUI
import WebKit
import WeiBeiCore

extension UIKeyCommand {
    static func priority(_ input: String, action: Selector) -> UIKeyCommand {
        let cmd = UIKeyCommand(input: input, modifierFlags: [], action: action)
        cmd.wantsPriorityOverSystemBehavior = true
        return cmd
    }
}

struct AccessibilityFrameProbe: UIViewRepresentable {
    let identifier: String
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        (v.isUserInteractionEnabled, v.isAccessibilityElement) = (false, false)
        return v
    }
    func updateUIView(_ view: UIView, context: Context) { view.accessibilityIdentifier = identifier }
    func sizeThatFits(_ p: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? { CGSize(width: p.width ?? uiView.bounds.width, height: p.height ?? uiView.bounds.height) }
}

struct PaletteKeyboardBridge: View {
    var onKey: (UInt16) -> Bool
    var body: some View {
        HStack(spacing: 0) {
            Button("") { _ = onKey(126) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { _ = onKey(125) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { _ = onKey(36) }.keyboardShortcut(.return, modifiers: [])
            Button("") { _ = onKey(53) }.keyboardShortcut(.escape, modifiers: [])
        }.buttonStyle(.plain).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

final class CatalystKeyResponderView: UIView {
    var onMove: ((Int) -> Void)?, onKey: ((UIKey) -> Void)?, lastFocusRequest = 0, autoFocus = false
    private var pendingFocus = false
    override var canBecomeFirstResponder: Bool { true }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        if autoFocus { becomeFirstResponder() } else if pendingFocus { requestFocus() }
    }
    func requestFocus() {
        pendingFocus = true
        DispatchQueue.main.async { [weak self] in if let self, window != nil { pendingFocus = !becomeFirstResponder() } }
    }
    override var keyCommands: [UIKeyCommand]? {
        onMove == nil ? nil : [.priority(UIKeyCommand.inputUpArrow, action: #selector(arrow(_:))), .priority(UIKeyCommand.inputDownArrow, action: #selector(arrow(_:)))]
    }
    @objc private func arrow(_ cmd: UIKeyCommand) { onMove?(cmd.input == UIKeyCommand.inputUpArrow ? -1 : 1) }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let key = presses.first?.key else { return super.pressesBegan(presses, with: event) }
        if let onKey { return onKey(key) }
        if key.keyCode == .keyboardUpArrow || key.keyCode == .keyboardDownArrow { onMove?(key.keyCode == .keyboardUpArrow ? -1 : 1) }
        else { super.pressesBegan(presses, with: event) }
    }
}

struct CatalystSearchResultsKeyboardBridge: UIViewRepresentable {
    let focusRequest: Int, onMove: (Int) -> Void
    func makeUIView(context: Context) -> CatalystKeyResponderView { CatalystKeyResponderView() }
    func updateUIView(_ view: CatalystKeyResponderView, context: Context) {
        view.onMove = onMove
        if focusRequest == 0 { view.lastFocusRequest = 0 }
        else if view.lastFocusRequest != focusRequest {
            view.lastFocusRequest = focusRequest
            view.requestFocus()
        }
    }
    static func dismantleUIView(_ view: CatalystKeyResponderView, coordinator: ()) { view.resignFirstResponder() }
}

struct CatalystShortcutRecorder: UIViewRepresentable {
    var onChord: (AppShortcutChord) -> Void, onCancel: () -> Void
    func makeUIView(context: Context) -> CatalystKeyResponderView { CatalystKeyResponderView() }
    func updateUIView(_ view: CatalystKeyResponderView, context: Context) {
        view.autoFocus = true
        view.onKey = { key in
            if key.keyCode == .keyboardEscape { onCancel() }
            else if let chord = AppShortcutChord.from(key: key) { onChord(chord) }
        }
        if view.window != nil { view.becomeFirstResponder() }
    }
    static func dismantleUIView(_ view: CatalystKeyResponderView, coordinator: ()) { view.resignFirstResponder() }
}

enum CatalystResizeCursor: String {
    case resizeUpDown, resizeLeftRight, crosshair
    @MainActor func push() { CatalystDesktopWindow.shared.pushCursor(rawValue) }
}

final class ConversationWebClippingView: UIView {
    let webView: WKWebView
    var onViewportLayout: ((CGSize) -> Void)?
    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        (clipsToBounds, webView.clipsToBounds, webView.scrollView.isScrollEnabled) = (true, true, false)
        addSubview(webView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layoutSubviews() {
        super.layoutSubviews()
        webView.frame = bounds
        onViewportLayout?(bounds.size)
    }
}
