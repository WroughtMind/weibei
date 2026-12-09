import SwiftUI
import UniformTypeIdentifiers
import WeiBeiCore

struct UserOperationRiskPresenter: ViewModifier {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var choices: UserOperationRiskCenter
    var context: UserOperationRiskCenter.Context = .workspace

    func body(content: Content) -> some View {
        let request = choices.pendingRequest.flatMap { $0.context == context ? $0 : nil }
        content.alert(request?.title ?? "", isPresented: Binding(get: { request != nil }, set: { _ in }), presenting: request) { request in
            Button(request.actionLabel) { choices.respond(to: request.id, continuing: true) }
            Button(store.ui("先不", "Not Now"), role: .cancel) { choices.respond(to: request.id, continuing: false) }
        } message: { Text($0.message) }
    }
}

/// Internal workspace drag payload (distinct from plain text to avoid external file-drop conflict).
enum WeiBeiWorkspaceDrag: Codable, Equatable, Sendable, Transferable {
    case course(UUID), item(String), relationMaterial(String)

    static let contentType = UTType(exportedAs: "com.changfenhuang.weibei.workspace-drag", conformingTo: .data)
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: contentType) }
}

/// Width-keyed measurement cache for mounted Markdown views.
struct NativeMarkdownMeasurement {
    private var lastWidth: CGFloat?, cachedSize: CGSize?

    mutating func invalidate() { cachedSize = nil }

    mutating func sizeThatFits(proposedWidth: CGFloat?, viewWidth: CGFloat, measure: (CGFloat) -> CGFloat) -> CGSize? {
        if proposedWidth == 0 { return .zero }
        let resolved = proposedWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? lastWidth ?? (viewWidth.isFinite && viewWidth > 0 ? viewWidth : nil)
        guard let width = resolved else { return nil }
        lastWidth = width
        if let cachedSize, cachedSize.width == width { return cachedSize }
        let size = CGSize(width: width, height: max(1, ceil(measure(width))))
        cachedSize = size
        return size
    }
}

extension View {
    @ViewBuilder
    func weiBeiKeyboardShortcut(_ chord: AppShortcutChord?) -> some View { if let chord { keyboardShortcut(chord.swiftUIKeyEquivalent, modifiers: chord.swiftUIModifiers) } else { self } }

    @ViewBuilder
    func weiBeiOnExitCommand(perform action: @escaping () -> Void) -> some View {
#if targetEnvironment(macCatalyst)
        onKeyPress(.escape) {
            action()
            return .handled
        }
#else
        onExitCommand(perform: action)
#endif
    }
}

private extension AppShortcutChord {
    var swiftUIKeyEquivalent: KeyEquivalent { ["return": KeyEquivalent.return, "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow][key] ?? KeyEquivalent(Character(key)) }

    var swiftUIModifiers: EventModifiers {
        [(AppShortcutModifiers.command, EventModifiers.command), (.option, .option), (.control, .control), (.shift, .shift)].reduce(into: EventModifiers()) { if modifiers.contains($1.0) { $0.insert($1.1) } }
    }
}

struct WeiBeiAppearanceTransition: ViewModifier {
    var mode: WeiBeiAppearanceMode
    @State private var wash = (opacity: 0.0, color: Color.clear)

    func body(content: Content) -> some View {
        content
            .overlay { wash.color.opacity(wash.opacity).allowsHitTesting(false) }
            .onChange(of: mode) { oldMode, _ in
                guard oldMode.isDark != mode.isDark else { return wash.opacity = 0 }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { wash = (0.16, Color(weiBeiNativeColor: oldMode.windowBackground)) }
                withAnimation(WeiBeiMotion.appearance) { wash.opacity = 0 }
            }
    }
}
