import Foundation
import UniformTypeIdentifiers
#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif

/// Shared file-operation dialogs on macOS and Mac Catalyst.
@MainActor
enum WorkspaceFileDialog {
    static let markdownType = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)

    struct Choice {
        let index: Int
        let text: String?
    }

    static func choose(title: String, message: String, buttons: [String], proposedName: String? = nil) async -> Choice {
#if targetEnvironment(macCatalyst)
        guard let presenter else { return Choice(index: 0, text: nil) }
        return await presentAlert(title: title, message: message, buttons: buttons, firstIsCancel: true, proposedName: proposedName, from: presenter)
#else
        let alert = NSAlert(), field = proposedName.map(NSTextField.init(string:))
        (alert.messageText, alert.informativeText) = (title, message)
        if let field {
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
            field.setAccessibilityLabel("新文件名")
            alert.accessoryView = field
        }
        buttons.forEach { alert.addButton(withTitle: $0) }
        return Choice(index: alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue, text: field?.stringValue)
#endif
    }

#if targetEnvironment(macCatalyst)
    static func pick(title: String, types: [UTType], multiple: Bool) async -> [URL] {
        guard let presenter else { return [] }
        let fileTypes = types.filter { $0 != .folder }
        if types.contains(.folder), !fileTypes.isEmpty {
            let sourceWindow = presenter.view.window, toolbar = sourceWindow?.windowScene?.titlebar?.toolbar
            if toolbar == nil, sourceWindow?.isKeyWindow != true {
                await showNativeOpenPanelFailure(NSError(domain: "WeiBei.NativeOpenPanel", code: 5), from: presenter)
                return []
            }
            let (urls, error): ([URL], NSError?) = await withCheckedContinuation { c in
                CatalystDesktopWindow.shared.presentOpenPanel(
                    title: title, contentTypeIdentifiers: fileTypes.map(\.identifier),
                    allowsMultipleSelection: multiple, canChooseDirectories: true, canChooseFiles: true, presentationToolbar: toolbar
                ) { c.resume(returning: ($0, $1)) }
            }
            if let error {
                await showNativeOpenPanelFailure(error, from: presenter)
                return []
            }
            return urls
        }
        let picker = Picker(forOpeningContentTypes: types, asCopy: false)
        (picker.title, picker.allowsMultipleSelection) = (title, multiple)
        return await presentPicker(picker, from: presenter)
    }

    static func export(_ data: Data, name: String) async throws {
        guard let presenter else { throw CocoaError(.featureUnsupported) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(name)
        try data.write(to: file, options: .atomic)
        _ = await presentPicker(Picker(forExporting: [file], asCopy: true), from: presenter)
    }

    static var presenter: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.windows.contains(where: \.isKeyWindow) }
            ?? scenes.first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
        var controller = (scene?.windows.first(where: \.isKeyWindow) ?? scene?.keyWindow)?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }

    private static func presentAlert(
        title: String, message: String, buttons: [String], firstIsCancel: Bool, proposedName: String? = nil, from presenter: UIViewController
    ) async -> Choice {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        if let proposedName { alert.addTextField { ($0.text, $0.accessibilityLabel) = (proposedName, "新文件名") } }
        return await withCheckedContinuation { c in
            for (index, label) in buttons.enumerated() {
                alert.addAction(UIAlertAction(title: label, style: (firstIsCancel && index == 0) ? .cancel : .default) { [weak alert] _ in
                    c.resume(returning: Choice(index: index, text: alert?.textFields?.first?.text))
                })
            }
            presenter.present(alert, animated: true)
        }
    }

    private static func presentPicker(_ picker: Picker, from presenter: UIViewController) async -> [URL] {
        picker.delegate = picker
        return await withCheckedContinuation { c in
            picker.completion = c
            presenter.present(picker, animated: true)
            picker.presentationController?.delegate = picker
        }
    }

    private static func showNativeOpenPanelFailure(_ error: NSError, from presenter: UIViewController) async {
        let store = AppDelegate.workspace
        let message = (error.code == 1 || error.code == 4)
            ? store.ui("当前窗口正在显示另一个文件选择器，请先关闭后重试。", "Another file picker is already open. Close it and try again.")
            : store.ui("当前窗口暂时无法打开文件选择器，请关闭其他弹窗后重试。", "The file picker cannot open in this window right now. Close other dialogs and try again.")
        _ = await presentAlert(title: store.ui("无法打开文件选择器", "File Picker Unavailable"), message: message, buttons: [store.ui("好", "OK")], firstIsCancel: false, from: presenter)
    }

    final class Picker: UIDocumentPickerViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var completion: CheckedContinuation<[URL], Never>?
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish([]) }
        private func finish(_ urls: [URL]) {
            let pending = completion
            completion = nil
            if presentingViewController != nil { dismiss(animated: true) { pending?.resume(returning: urls) } }
            else { pending?.resume(returning: urls) }
        }
    }
#endif
}
