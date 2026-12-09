import WebKit

/// 各 WebKit 面的标记，报错桥用它归类日志。
enum WeiBeiWebSurface: String { case reader, editor, genui }

/// Shared WebKit configuration helpers.
enum WeiBeiWebViewConfiguration {
    static func make(
        surface: WeiBeiWebSurface, allowingInlineMedia: Bool = true, nonPersistent: Bool = false
    ) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if nonPersistent { config.websiteDataStore = .nonPersistent() }
        config.suppressesIncrementalRendering = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        if allowingInlineMedia {
            config.mediaTypesRequiringUserActionForPlayback = []
            config.preferences.isElementFullscreenEnabled = true
        }
        installConsoleErrorBridge(on: config.userContentController, surface: surface)
        return config
    }

    static func installConsoleErrorBridge(on controller: WKUserContentController, surface: WeiBeiWebSurface) {
        controller.add(WeiBeiConsoleLogBridge(surface: surface), name: "weibeiConsoleError")
        controller.addUserScript(consoleErrorUserScript)
    }

    private static let consoleErrorUserScript = WKUserScript(
        source: """
        (function () {
          var forward = function (kind, detail) {
            try {
              var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.weibeiConsoleError;
              if (!h) return;
              var s = String(detail == null ? "" : detail);
              h.postMessage({ kind: kind, detail: s.length > 500 ? s.slice(0, 500) + "…" : s });
            } catch (e) {}
          };
          var orig = console.error;
          console.error = function () {
            try {
              orig.apply(console, arguments);
              var parts = [];
              for (var i = 0; i < arguments.length; i++) {
                try { parts.push(typeof arguments[i] === "string" ? arguments[i] : JSON.stringify(arguments[i])); }
                catch (e) { parts.push(String(arguments[i])); }
              }
              forward("console", parts.join(" "));
            } catch (e) {}
          };
          window.addEventListener("error", function (e) {
            forward("page", (e.message || "") + " line=" + (e.lineno || 0) + " col=" + (e.colno || 0));
          });
          window.addEventListener("unhandledrejection", function (e) {
            var r = e.reason, d = "";
            try { d = r && r.message ? String(r.message) : String(r); } catch (err) { d = String(r); }
            forward("rejection", d);
          });
        })();
        """,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false
    )
}
