#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit
import WeiBeiCore

struct WorkspaceFileDropBridge: UIViewRepresentable {
    @Binding var isTargeted: Bool
    let receive: ([NSItemProvider], [URL]) -> Void, receiveNative: (WeiBeiDroppedFileResult) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    func updateUIView(_ view: Probe, context: Context) {
        (view.isTargeted, view.receive, view.receiveNative) = ($isTargeted, receive, receiveNative)
        view.attachToWindow()
    }

    final class Probe: UIView, UIDropInteractionDelegate {
        let registrationID = UUID().uuidString
        var isTargeted: Binding<Bool>?
        var receive: ([NSItemProvider], [URL]) -> Void = { _, _ in }, receiveNative: (WeiBeiDroppedFileResult) -> Void = { $0.release() }
        private weak var registeredToolbar: NSToolbar?, dropView: UIView?
        private var isRegistered = false
        private lazy var fileDropInteraction = UIDropInteraction(delegate: self)

#if WEIBEI_ACCEPTANCE_CHECKS
        var registeredInteraction: UIDropInteraction? { dropView.flatMap { fileDropInteraction.view === $0 && $0.window === window ? fileDropInteraction : nil } }
#endif

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachToWindow()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachToWindow()
        }

        func attachToWindow() {
            guard let window else { return detach() }
            if let root = window.rootViewController?.view, dropView !== root {
                dropView?.removeInteraction(fileDropInteraction)
                dropView = root
                root.addInteraction(fileDropInteraction)
            }
            guard let toolbar = window.windowScene?.titlebar?.toolbar, registeredToolbar !== toolbar else { return }
            if isRegistered { CatalystDesktopWindow.shared.unregisterFileDrop(id: registrationID) }
            (registeredToolbar, isRegistered) = (toolbar, true)
            CatalystDesktopWindow.shared.registerFileDrop(
                id: registrationID, toolbar: toolbar,
                targeted: { [weak self] in self?.isTargeted?.wrappedValue = $0 },
                receive: { [weak self] urls, scopes, directories, failures in
                    let result = WeiBeiDroppedFileResult(urls: urls, securityScopedURLs: scopes, temporaryDirectories: directories, failures: failures)
                    guard let self else { return result.release() }
                    self.receiveNative(result)
                }
            )
        }

        func detach() {
            dropView?.removeInteraction(fileDropInteraction)
            if isRegistered { CatalystDesktopWindow.shared.unregisterFileDrop(id: registrationID) }
            (dropView, registeredToolbar, isRegistered) = (nil, nil, false)
            if isTargeted?.wrappedValue == true { isTargeted?.wrappedValue = false }
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            session.localDragSession == nil && !session.items.isEmpty && (!CatalystDesktopWindow.shared.currentDraggedFileURLs().isEmpty || CatalystDesktopWindow.shared.currentDragContainsFilePromises())
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) { isTargeted?.wrappedValue = dropInteraction(interaction, canHandle: session) }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            let accepts = dropInteraction(interaction, canHandle: session)
            isTargeted?.wrappedValue = accepts
            return UIDropProposal(operation: accepts ? .copy : .cancel)
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            isTargeted?.wrappedValue = false
            guard session.localDragSession == nil else { return }
            let urls = CatalystDesktopWindow.shared.currentDraggedFileURLs()
            guard !urls.isEmpty || CatalystDesktopWindow.shared.currentDragContainsFilePromises() else { return }
            receive(session.items.map(\.itemProvider), urls)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) { isTargeted?.wrappedValue = false }
        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) { isTargeted?.wrappedValue = false }
    }
}
#endif
