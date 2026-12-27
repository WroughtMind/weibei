#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import WeiBeiCore

func agentVisualizationTheme(for mode: WeiBeiAppearanceMode, textScale: CGFloat) -> [String: String] {
    let (c, p) = (weiBeiCSSColor, WeiBeiNativePalette.self)
    return [
        "surface": c(p.paperRaised(for: mode)), "ink": c(p.ink(for: mode)), "muted": c(p.secondaryInk(for: mode)),
        "soft": c(p.tertiaryInk(for: mode)), "border": c(p.hairline(for: mode)), "accent": c(p.accent(for: mode)),
        "on-accent": c(p.onAccent(for: mode)), "failure": c(p.defaultAccent(for: mode)), "success": c(p.moss(for: mode)),
        "link": c(p.link(for: mode)), "scale": String(Double(textScale)), "radius": "\(Int(WeiBeiMetric.controlRadius))px",
    ]
}

struct AgentVisualizationLoadState: Equatable {
    private(set) var attempt = 0, failure: String? = nil
    mutating func fail(_ message: String, from failedAttempt: Int) { if failedAttempt == attempt { failure = message } }
    mutating func reload() { (failure, attempt) = (nil, attempt + 1) }
}

struct AgentVisualizationView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weiBeiTextScale) private var textScale
    let messageID: UUID, visualization: AgentVisualization
    @State private var ui = (contentHeight: CGFloat(180), loadState: AgentVisualizationLoadState())
    @State private var rendered = false
    private static let previews = NSCache<NSString, WeiBeiPlatformImage>()
    private var previewID: NSString { "\(messageID)/\(visualization.id)/\(visualization.specJSON)" as NSString }

    var body: some View {
        let receiptToken = store.nativeVisualizationWaiters[messageID]?.token
        Group {
            if ui.loadState.failure != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.ui("互动内容加载失败，内容仍保留", "Interactive content failed to load, but it is still preserved")).weiBeiText(11, weight: .semibold)
                    Button(store.ui("重新加载", "Reload")) { ui.loadState.reload() }.buttonStyle(WeiBeiTextActionButtonStyle())
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            } else {
                AgentVisualizationWebView(
                    store: store, messageID: messageID, visualization: visualization, textScale: textScale,
                    loadAttempt: ui.loadState.attempt, receiptToken: receiptToken, onHeight: { ui.contentHeight = $0 },
                    onRender: { rendered = true }, onPreview: { image in
                        Self.previews.setObject(image, forKey: previewID)
                    }
                ) { failedAttempt, message in
                    WeiBeiLog.web.error("code=genui_runtime_failure attempt=\(failedAttempt, privacy: .public) detail=\(WeiBeiLog.truncated(message), privacy: .private)")
                    Task { @MainActor in
                        guard failedAttempt == ui.loadState.attempt else { return }
                        ui.loadState.fail(message, from: failedAttempt)
                        store.completeNativeVisualization(messageID: messageID, token: receiptToken, visualization: visualization, error: message)
                    }
                }.id(ui.loadState.attempt).frame(height: max(ui.contentHeight, 120))
                    .overlay {
                        if !rendered {
                            if let preview = Self.previews.object(forKey: previewID) {
                                Image(weiBeiNativeImage: preview).resizable().scaledToFit().allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            } else {
                                ProgressView().controlSize(.small).accessibilityLabel(store.ui("正在载入互动内容", "Loading interactive content"))
                            }
                        }
                    }
            }
        }
        .onChange(of: visualization.specJSON) { _, _ in ui.loadState.reload() }
        .onChange(of: ui.loadState.attempt) { _, _ in rendered = false }
        .onChange(of: receiptToken) { _, token in if token != nil, ui.loadState.failure != nil { ui.loadState.reload() } }
    }
}

private struct AgentVisualizationWebView: ReaderPlatformRepresentable {
    var store: WorkspaceStore, messageID: UUID, visualization: AgentVisualization
    var textScale: CGFloat, loadAttempt: Int, receiptToken: UUID?
    var onHeight: (CGFloat) -> Void, onRender: () -> Void, onPreview: (WeiBeiPlatformImage) -> Void
    var onFailure: (Int, String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makePlatformView(context: Context) -> ConversationWebClippingView {
        let (controller, config) = (WKUserContentController(), WeiBeiWebViewConfiguration.make(surface: .genui, allowingInlineMedia: true, nonPersistent: true))
        controller.add(context.coordinator, name: Coordinator.handlerName)
        config.userContentController = controller
        WeiBeiWebViewConfiguration.installConsoleErrorBridge(on: controller, surface: .genui)
        let view = WKWebView(frame: .zero, configuration: config)
        (view.navigationDelegate, view.underPageBackgroundColor, view.allowsLinkPreview, context.coordinator.webView) = (context.coordinator, .clear, false, view)
#if targetEnvironment(macCatalyst)
        (view.isOpaque, view.backgroundColor) = (false, .clear)
#else
        view.setValue(false, forKey: "drawsBackground")
#endif
        if let entry = WeiBeiResources.bundle.url(forResource: "genui", withExtension: "html") {
            view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        } else { onFailure(loadAttempt, "互动界面运行文件缺失（genui.html missing）") }
        return ConversationWebClippingView(webView: view)
    }

    func updatePlatformView(_ view: ConversationWebClippingView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.renderIfReady()
    }

    static func dismantlePlatformView(_ container: ConversationWebClippingView, coordinator: Coordinator) {
        let view = container.webView
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        view.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.handlerName)
        (view.navigationDelegate, coordinator.webView) = (nil, nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        static let handlerName = "weibeiGenUI"
        weak var webView: WKWebView?
        var parent: AgentVisualizationWebView
        private var isReady = false, sentFingerprint: String? = nil
        private var appliedAccent: (String, String)?, activeRender: (token: String, vis: AgentVisualization)?

        init(parent: AgentVisualizationWebView) { self.parent = parent }
        private func encodeJSON(_ object: Any, options: JSONSerialization.WritingOptions = []) -> String? { (try? JSONSerialization.data(withJSONObject: object, options: options)).flatMap { String(data: $0, encoding: .utf8) } }
        private func decodeJSON(_ text: String, options: JSONSerialization.ReadingOptions = []) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8), options: options) }
        private func fail(_ message: String) { parent.onFailure(parent.loadAttempt, message) }

        @MainActor
        func renderIfReady() {
            guard isReady, let webView else { return }
            let (store, vis, mode) = (parent.store, parent.visualization, parent.store.appearanceMode)
            let status = store.isAgentRunningInActiveChat ? "processing" : "ready"
            let reason: String? = store.isStoppingAgent ? store.ui("正在停止上一条回答，请稍候。", "The previous response is stopping. Please wait.")
                : !store.isAskingAgent ? nil
                : store.isAgentRunningInActiveChat ? store.ui("这个互动操作正在处理中。", "This interactive action is being processed.")
                : store.ui("另一条对话正在回答，结束后才能继续。", "Another chat is responding. Wait for it to finish.")
            let fingerprint = [vis.id, vis.specJSON, mode.rawValue, String(Double(parent.textScale)), status, reason ?? "", parent.receiptToken?.uuidString ?? ""].joined(separator: "|")
            let colors = (weiBeiCSSColor(WeiBeiNativePalette.accent(for: mode)), weiBeiCSSColor(WeiBeiNativePalette.onAccent(for: mode)))
            guard fingerprint != sentFingerprint else {
                if appliedAccent?.0 != colors.0 || appliedAccent?.1 != colors.1 {
                    webView.evaluateJavaScript("window.WeiBeiGenUIHost.setAccent('\(colors.0)', '\(colors.1)')")
                    appliedAccent = colors
                }
                return
            }
            guard let spec = decodeJSON(vis.specJSON) as? [String: Any] else { return fail("互动图原始数据不是有效的 JSON") }
            let token = UUID().uuidString
            activeRender = (token, vis)
            let payload: [String: Any] = ([
                "renderToken": token, "id": vis.id, "spec": spec, "appearance": mode.isDark ? "dark" : "light",
                "theme": agentVisualizationTheme(for: mode, textScale: parent.textScale), "actionStatus": status,
                "actionUnavailableReason": reason, "state": vis.stateJSON.flatMap { decodeJSON($0, options: .fragmentsAllowed) },
            ] as [String: Any?]).compactMapValues { $0 }
            guard let json = encodeJSON(payload) else { return fail("互动图数据无法编码") }
            (sentFingerprint, appliedAccent) = (fingerprint, colors)
            webView.evaluateJavaScript("window.WeiBeiGenUIHost.render(\(json))") { [weak self] _, error in
                if let error, let self, self.activeRender?.token == token { self.fail(error.localizedDescription) }
            }
        }

        @MainActor
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == Self.handlerName, let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                if let webView { WeiBeiQuietScrollers.configureRecursively(in: webView, hasVerticalScroller: false, hasHorizontalScroller: false) }
                (isReady, sentFingerprint) = (true, nil)
                renderIfReady()
            case "rendered":
                if let active = activeRender, body["renderToken"] as? String == active.token {
                    parent.onRender()
                    parent.store.completeNativeVisualization(messageID: parent.messageID, token: parent.receiptToken, visualization: active.vis, error: nil)
                    if body["diagram"] as? Bool == true, let webView, !webView.bounds.isEmpty {
                        webView.takeSnapshot(with: nil) { [weak self] image, _ in
                            guard let self, let image, self.activeRender?.token == active.token, self.webView != nil else { return }
                            self.parent.onPreview(image)
                        }
                    }
                }
            case "height":
                if let v = body["height"] as? NSNumber, v.doubleValue.isFinite { parent.onHeight(max(CGFloat(v.doubleValue), 120)) }
            case "diagnostic":
                if body["code"] as? String == "genui_repaired_partial" { WeiBeiLog.web.info("code=genui_repaired_partial supported_content_rendered") }
            case "state":
                if let state = body["state"], let json = encodeJSON(state, options: [.sortedKeys]) {
                    parent.store.saveAgentVisualizationState(messageID: parent.messageID, visualizationID: parent.visualization.id, stateJSON: json)
                }
            case "action":
                guard let requestID = body["requestID"] as? NSNumber else { return }
                let rejection: String? = if let action = body["action"] as? String, let payload = body["payload"], let json = encodeJSON(payload, options: [.sortedKeys]) {
                    parent.store.submitAgentVisualizationAction(action, payloadJSON: json)?.message(parent.store.ui)
                } else { "互动数据无法读取，未提交回答。" }
                let result: [String: Any] = (["requestID": requestID, "accepted": rejection == nil, "reason": rejection] as [String: Any?]).compactMapValues { $0 }
                if let json = encodeJSON(result) { webView?.evaluateJavaScript("window.WeiBeiGenUIHost.actionResult(\(json))") }
            case "error":
                if body["renderToken"] as? String == activeRender?.token { fail(body["message"] as? String ?? "互动界面运行错误") }
            default: break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url, ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
#if targetEnvironment(macCatalyst)
                UIApplication.shared.open(url)
#else
                NSWorkspace.shared.open(url)
#endif
                return decisionHandler(.cancel)
            }
            decisionHandler(navigationAction.request.url?.isFileURL == true && navigationAction.targetFrame?.isMainFrame != false ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error.localizedDescription) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error.localizedDescription) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            (isReady, sentFingerprint) = (false, nil)
            fail("互动界面进程已退出")
        }
    }
}

struct UnavailableAgentContentBlockView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let type, rawJSON: String
    @State private var exportError: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Text(store.ui("这里原有互动内容，但当前无法读取。原始数据仍已保留。", "Interactive content was here, but it cannot currently be read. Its raw data is still preserved.")).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk)
            Text(store.ui("类型：\(type)", "Type: \(type)")).weiBeiText(10).foregroundStyle(WeiBeiTheme.tertiaryInk)
            Button(store.ui("导出原始数据", "Export raw data"), action: exportRawData).buttonStyle(WeiBeiTextActionButtonStyle())
            if let exportError { Text(exportError).weiBeiText(10).foregroundStyle(WeiBeiTheme.failure).textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(WeiBeiTheme.paperInset.opacity(0.55), in: shape).overlay { shape.stroke(WeiBeiTheme.hairline.opacity(0.58), lineWidth: 1) }
    }

    private func exportRawData() {
        let (filename, failMessage) = (store.ui("互动内容原始数据.json", "interactive-content-raw.json"), store.ui("原始数据未能导出，请换一个位置后重试。", "The raw data could not be exported. Choose another location and try again."))
#if targetEnvironment(macCatalyst)
        Task {
            do {
                try await WorkspaceFileDialog.export(Data(rawJSON.utf8), name: filename)
                exportError = nil
            } catch { exportError = failMessage }
        }
#else
        let panel = NSSavePanel()
        (panel.allowedContentTypes, panel.nameFieldStringValue) = ([.json], filename)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(rawJSON.utf8).write(to: url, options: .atomic)
            exportError = nil
        } catch {
            WeiBeiLog.web.error("code=genui_raw_export_failed underlying=\(WeiBeiLog.code(error), privacy: .public)")
            exportError = failMessage
        }
#endif
    }
}
