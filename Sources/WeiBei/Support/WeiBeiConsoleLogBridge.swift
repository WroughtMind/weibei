import WebKit
import WeiBeiCore

/// 网页 console.error / error / unhandledrejection 统一报错桥（无状态，不持有视图）。
final class WeiBeiConsoleLogBridge: NSObject, WKScriptMessageHandler {
    private let surface: WeiBeiWebSurface

    init(surface: WeiBeiWebSurface) { self.surface = surface }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "weibeiConsoleError",
              let body = message.body as? [String: Any],
              let kind = body["kind"] as? String else { return }
        let detail = (body["detail"] as? String) ?? ""
        WeiBeiLog.web.error(
            "web_console_error surface=\(self.surface.rawValue, privacy: .public) kind=\(kind, privacy: .public) detail=\(WeiBeiLog.truncated(detail), privacy: .public)"
        )
    }
}
