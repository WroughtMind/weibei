import AppKit
import CoreGraphics
import WebKit
import XCTest
import WeiBeiCore
@testable import WeiBei

final class AgentVisualizationSizingTests: XCTestCase {
    @MainActor
    private static var sharedGenUISession: SharedGenUISession?

    override class func tearDown() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                sharedGenUISession?.tearDown()
                sharedGenUISession = nil
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    sharedGenUISession?.tearDown()
                    sharedGenUISession = nil
                }
            }
        }
        super.tearDown()
    }

    @MainActor
    func testGenUICardsInRowsKeepChartWidth() async throws {
        let (webView, _) = try await loadGenUI()
        let spec = #"""
        {"items":[
          {"type":"row","items":[
            {"type":"card","title":"材料数量","items":[{"type":"chart","kind":"bars","horizontal":true,"data":[{"label":"教材","value":3},{"label":"论文","value":20},{"label":"笔记","value":7}]}]},
            {"type":"card","title":"阅读路径","items":[{"type":"steps","steps":[{"title":"阅读"},{"title":"整理"},{"title":"讨论"}]}]}
          ]},
          {"type":"card","title":"材料清单","items":[{"type":"table","columns":["材料","数量"],"rows":[["教材",3],["论文",20],["笔记",7]]}]}
        ]}
        """#
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.render({spec: \(spec)})")
        for width in [420, 960] {
            webView.frame.size.width = CGFloat(width)
            let result = try await webView.evaluateJavaScript("""
            (() => {
              const chart = document.querySelector('[data-genui-chart]');
              const group = chart.parentElement, row = group.parentElement;
              const bars = [...chart.querySelectorAll('[style*="width:"]')].map(e => e.getBoundingClientRect().width);
              return {
                chartWidth: chart.getBoundingClientRect().width, rowWidth: row.getBoundingClientRect().width,
                minBar: Math.min(...bars), maxBar: Math.max(...bars)};
            })()
            """) as? [String: Any]
            let chartWidth = try XCTUnwrap(result?["chartWidth"] as? Double)
            let rowWidth = try XCTUnwrap(result?["rowWidth"] as? Double)
            XCTAssertGreaterThan(chartWidth / rowWidth, width == 420 ? 0.85 : 0.4)
            let minBar = try XCTUnwrap(result?["minBar"] as? Double)
            let maxBar = try XCTUnwrap(result?["maxBar"] as? Double)
            XCTAssertGreaterThan(minBar, 0)
            XCTAssertEqual(maxBar / minBar, 20.0 / 3, accuracy: 0.1)
        }
    }

    @MainActor
    func testGenUIAllowsBundledProgramButBlocksOtherInlineScripts() async throws {
        let (webView, _) = try await loadGenUI()
        let blocked = try await webView.evaluateJavaScript("""
        (() => {
          const script = document.createElement('script');
          script.textContent = 'window.untrustedScriptRan = true';
          document.head.append(script);
          script.remove();
          return typeof window.WeiBeiGenUIHost.render === 'function' && !window.untrustedScriptRan;
        })()
        """) as? Bool
        XCTAssertEqual(blocked, true)
    }

    @MainActor
    func testGenUIFollowsNativeThemesAndTextScaleWithoutLosingInput() async throws {
        let (webView, _) = try await loadGenUI()
        let spec: [String: Any] = ["items": [["type": "textarea", "id": "question"]]]
        var surfaces = Set<String>()
        for mode in WeiBeiAppearanceMode.allCases {
            let theme = agentVisualizationTheme(for: mode, textScale: 1.25)
            surfaces.insert(try XCTUnwrap(theme["surface"]))
            let data = try JSONSerialization.data(withJSONObject: [
                "id": "theme-check", "spec": spec, "theme": theme,
                "appearance": mode.isDark ? "dark" : "light",
            ])
            let payload = try XCTUnwrap(String(data: data, encoding: .utf8))
            let result = try await webView.evaluateJavaScript("""
            (() => {
              const payload = \(payload);
              window.WeiBeiGenUIHost.render(payload);
              const input = document.querySelector('textarea');
              if (\(mode == .paper)) {
                Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(input, '保留阅读疑问');
                input.dispatchEvent(new Event('input', {bubbles:true}));
              }
              const expected = document.createElement('i');
              expected.style.backgroundColor = payload.theme.surface;
              expected.style.color = payload.theme.ink;
              document.body.append(expected);
              const actual = getComputedStyle(input), colors = getComputedStyle(expected);
              const result = {
                surface: actual.backgroundColor === colors.backgroundColor,
                ink: actual.color === colors.color,
                size: actual.fontSize,
                value: input.value,
                shadow: getComputedStyle(document.querySelector('[data-genui]')).getPropertyValue('--dsl-g-shadow-card').trim(),
              };
              expected.remove();
              return result;
            })()
            """) as? [String: Any]
            XCTAssertEqual(result?["surface"] as? Bool, true, mode.rawValue)
            XCTAssertEqual(result?["ink"] as? Bool, true, mode.rawValue)
            XCTAssertEqual(result?["size"] as? String, "17.5px", mode.rawValue)
            XCTAssertEqual(result?["value"] as? String, "保留阅读疑问", mode.rawValue)
            XCTAssertEqual(result?["shadow"] as? String, "none", mode.rawValue)
        }
        XCTAssertEqual(surfaces.count, WeiBeiAppearanceMode.allCases.count)
    }

    func testGenUILoadFailureWaitsForUserReload() {
        var state = AgentVisualizationLoadState()
        let firstAttempt = state.attempt

        state.fail("首次失败", from: firstAttempt)
        XCTAssertEqual(state.failure, "首次失败")
        XCTAssertEqual(state.attempt, firstAttempt)

        let retriedAttempt = state.attempt
        state.fail("再次失败", from: retriedAttempt)
        XCTAssertEqual(state.failure, "再次失败")

        state.reload()
        XCTAssertNil(state.failure)
        XCTAssertGreaterThan(state.attempt, retriedAttempt)
    }

    @MainActor
    func testGenUIActionRoundTripShowsRejection() async throws {
        let (webView, router) = try await loadGenUI(immediateAnimationFrames: true)
        let actionProbe = GenUIActionProbe()
        router.onMessage = { actionProbe.handle($0) }
        defer { router.onMessage = nil }

        let spec = #"{"items":[{"type":"button","label":"继续解释","action":"explain"}]}"#
        let rendered = expectation(description: "display receipt")
        let actionReceived = expectation(description: "action receipt")
        actionProbe.onDisplay = { body in
            XCTAssertEqual(body["type"] as? String, "rendered")
            XCTAssertEqual(body["renderToken"] as? String, "valid")
            rendered.fulfill()
        }
        actionProbe.onAction = {
            actionReceived.fulfill()
        }
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.render({spec: \(spec), renderToken: 'valid', actionStatus: 'ready'}); document.querySelector('button').click()")
        await fulfillment(of: [rendered, actionReceived], timeout: 3)
        let requestID = try XCTUnwrap(actionProbe.requestID)
        XCTAssertEqual(actionProbe.action, "explain")
        let rejection = "当前无法提交这条回答。"
        let resultData = try JSONSerialization.data(withJSONObject: [
            "requestID": requestID,
            "accepted": false,
            "reason": rejection,
        ])
        let resultJSON = try XCTUnwrap(String(data: resultData, encoding: .utf8))
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.actionResult(\(resultJSON))")
        let rejectedDisabled = try await webView.evaluateJavaScript("document.querySelector('button').disabled") as? Bool
        let rejectedText = try await webView.evaluateJavaScript("document.getElementById('genui-root').textContent") as? String
        XCTAssertEqual(rejectedDisabled, false)
        XCTAssertTrue(rejectedText?.contains(rejection) == true)
        let failed = expectation(description: "invalid component receipt")
        actionProbe.onDisplay = { body in
            XCTAssertEqual(body["type"] as? String, "error")
            XCTAssertEqual(body["renderToken"] as? String, "invalid")
            failed.fulfill()
        }
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.render({spec: {items: [{type: 'unknown'}]}, renderToken: 'invalid'})")
        await fulfillment(of: [failed], timeout: 3)
    }

    @MainActor
    func testGenUIActionContinuesWhenBookkeepingDirectoryCannotBePrepared() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeiBeiGenUIAction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("AgentRuntime"))
        let store = WorkspaceStore(
            workspaceDirectory: root,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        store.modelName = "mock"
        store.agentProviderID = .openai
        let answered = expectation(description: "The interactive operation reaches the model")
        store.selfCheckAgentResponder = { _ in
            answered.fulfill()
            return StudyAgentReply(text: "回答")
        }
        defer { store.selfCheckAgentResponder = nil; store.cancelAllAgentRequests() }
        let rejection = store.submitAgentVisualizationAction(
            "继续解释",
            payloadJSON: "{}"
        )

        XCTAssertNil(rejection)
        await fulfillment(of: [answered], timeout: 8)
        await store.agentRequestTask?.value
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("AgentRuntime")), Data())
    }

    @MainActor
    func testGenUISubmitsLongActionsAndFormDataWithoutTruncating() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WeiBeiLongAction-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(
            workspaceDirectory: root,
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        store.agentProviderID = .openai
        store.modelName = "test-model"
        let action = String(repeating: "动作", count: 101)
        let field = String(repeating: "用户填写的正文", count: 6_000)
        let data = try JSONSerialization.data(withJSONObject: ["answer": field])
        let payload = String(decoding: data, as: UTF8.self)
        let submitted = expectation(description: "The complete interactive operation reaches the responder")
        store.selfCheckAgentResponder = { request in
            XCTAssertTrue(request.question.contains(action))
            XCTAssertTrue(request.question.contains(field))
            submitted.fulfill()
            return StudyAgentReply(text: "已收到")
        }
        defer { store.selfCheckAgentResponder = nil; store.cancelAllAgentRequests() }
        XCTAssertNil(store.submitAgentVisualizationAction(action, payloadJSON: payload))
        await fulfillment(of: [submitted], timeout: 8)
        await store.agentRequestTask?.value
    }

    @MainActor
    func testGenUIKeepsUsableComponentsWhenASiblingCannotRender() async throws {
        let (webView, _) = try await loadGenUI()
        let result = try await webView.evaluateJavaScript("""
        (() => {
          window.WeiBeiGenUIHost.render({spec: {items: [
            {type: 'callout', content: '可用的学习内容'},
            {type: 'callout'},
            {type: 'button', label: '继续学习', action: 'continue'}
          ]}});
          return {
            text: document.getElementById('genui-content').textContent,
            notice: document.getElementById('genui-status').textContent,
            available: document.querySelector('button')?.disabled === false
          };
        })()
        """) as? [String: Any]
        XCTAssertTrue((result?["text"] as? String)?.contains("可用的学习内容") == true)
        XCTAssertFalse((result?["notice"] as? String ?? "").isEmpty)
        XCTAssertEqual(result?["available"] as? Bool, true)
    }

    @MainActor
    func testGenUIKeepsFullFormInputAfterRedraw() async throws {
        let (webView, _) = try await loadGenUI()
        let input = String(repeating: "这是需要完整保留的课堂问题，包括背景、推理和引用。", count: 6_000)
            + "问题末尾"
        let encodedInput = try XCTUnwrap(
            String(data: JSONEncoder().encode(input), encoding: .utf8)
        )
        let result = try await webView.evaluateJavaScript("""
        (() => {
          const spec = {items:[{type:'textarea', id:'answer'}]};
          window.WeiBeiGenUIHost.render({spec});
          const control = document.querySelector('textarea');
          Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(control, \(encodedInput));
          control.dispatchEvent(new Event('input', {bubbles:true}));
          window.WeiBeiGenUIHost.render({spec, state: window.WeiBeiGenUIHost.snapshot()});
          return document.querySelector('textarea').value;
        })()
        """) as? String

        XCTAssertEqual(result, input)
    }

    @MainActor
    func testGenUICopyWritesFullText() async throws {
        let (webView, _) = try await loadGenUI()
        let text = String(repeating: "需要完整复制的学习内容。", count: 100) + "复制末尾"
        let data = try JSONSerialization.data(withJSONObject: [
            "spec": ["items": [["type": "copy", "text": text]]],
        ])
        let payload = try XCTUnwrap(String(data: data, encoding: .utf8))
        let result = try await webView.evaluateJavaScript("""
        (() => {
          Object.defineProperty(navigator, 'clipboard', {
            configurable: true,
            value: {writeText: text => { window.copiedText = text; return Promise.resolve(); }}
          });
          window.WeiBeiGenUIHost.render(\(payload));
          document.querySelector('button').click();
          return window.copiedText;
        })()
        """) as? String

        XCTAssertEqual(result, text)
    }

    @MainActor
    func testDSHGenUIBundledEnginesRenderOffline() async throws {
        let (webView, _) = try await loadGenUI()
        let spec = #"""
        {"items":[
          {"type":"mermaid","code":"graph LR; A[阅读] --> B[整理]"},
          {"type":"echart","preset":"bar","data":[{"label":"资料","value":3}]},
          {"type":"echart","option":{"xAxis":{"type":"category","data":["资料"]},"yAxis":{},"series":[{"type":"bar","data":[3]}]}},
          {"type":"scene3d","meshes":[{"shape":"box"}]}
        ]}
        """#
        let themeData = try JSONSerialization.data(withJSONObject: agentVisualizationTheme(for: .paper, textScale: 1))
        let theme = try XCTUnwrap(String(data: themeData, encoding: .utf8))
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.render({spec: \(spec), theme: \(theme)})")
        let webGL = try await webView.evaluateJavaScript("!!document.createElement('canvas').getContext('webgl2')") as? Bool
        let sceneSelector = webGL == true ? "canvas" : "svg path[style*='fill-opacity:']"
        let ready = """
        ['mermaid','echartsFull','three'].every(name => window.__GenuiAssets__?.[name])
        && document.querySelectorAll('svg .node').length === 2
        && [...document.querySelectorAll('canvas')].filter(canvas => !canvas.closest('[data-genui-scene3d]')).length >= 2
        && !!document.querySelector("[data-genui-scene3d] \(sceneSelector)")
        && !document.querySelector('[data-weibei-diagram-pending], [data-genui-error]')
        """
        var rendered = false
        for _ in 0..<500 {
            rendered = try await webView.evaluateJavaScript(ready) as? Bool == true
            if rendered { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let detail = try await webView.evaluateJavaScript("document.getElementById('genui-root').innerText") as? String
        if !rendered {
            let reasons = try? await webView.callAsyncJavaScript("""
            const stage=document.createElement('div')
            document.body.append(stage)
            const diag={
              api:!!window.__GenuiAssets__?.three,
              scene:document.querySelector('[data-genui-scene3d]')?.innerHTML?.slice(0,420),
              canvas:document.querySelectorAll('canvas').length,
              gpu:!!document.createElement('canvas').getContext('webgl2'),
              files:Array.from(document.scripts,s=>s.src.split('/').pop()).filter(Boolean)
            }
            try {
              const lib=await window.__GenuiAssets__.three
              diag.exports=Object.keys(lib)
              const dispose=await lib.mountScene(stage,{type:'scene3d',meshes:[{shape:'box'}]})
              diag.shape=stage.innerHTML.slice(0,240)
              dispose()
            } catch(err) {diag.message=String(err);diag.trace=String(err.stack).slice(0,590)}
            stage.remove()
            return JSON.stringify(diag)
            """, arguments: [:], in: nil, contentWorld: .page)
            print("scene-check", webGL as Any, reasons ?? "none")
        }
        XCTAssertTrue(rendered, detail ?? "本地图表资源未完成渲染")
        let sharedResources = try await webView.callAsyncJavaScript("""
        await Promise.all(Array.from(document.fonts, font => font.load()));
        const engines = Array.from(document.scripts, script => script.src);
        return typeof window.WeiBeiMermaid.render === 'function'
          && typeof window.__GenuiAssets__.echartsFull.createChart === 'function'
          && engines.filter(src => src.endsWith('/echarts-full.js')).length === 1
          && !engines.some(src => src.endsWith('/echarts-core.js') || src.endsWith('/mermaid.js'))
          && [...document.fonts].length > 0
          && [...document.fonts].every(font => font.status === 'loaded');
        """, arguments: [:], in: nil, contentWorld: .page) as? Bool
        XCTAssertEqual(sharedResources, true, "共享引擎和完整数学字体必须离线加载")
    }

    @MainActor
    func testDSHGenUITableRendersAndSortsLocally() async throws {
        let (webView, _) = try await loadGenUI()
        let spec = #"{"items":[{"type":"table","columns":["项目","数量"],"rows":[["乙",20],["甲",3]]}]}"#
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.render({spec: \(spec)})")
        let rows = try await webView.evaluateJavaScript("document.querySelectorAll('tbody tr').length") as? Int
        XCTAssertEqual(rows, 2)
        _ = try await webView.evaluateJavaScript("document.querySelectorAll('thead th button')[1].click()")
        let first = try await webView.evaluateJavaScript("document.querySelector('tbody tr').textContent") as? String
        XCTAssertTrue(first?.contains("甲") == true)
    }

    @MainActor
    func testGenUIWheelInsideWebContentReachesConversationScroller() {
        let conversationScroller = ConversationScrollProbe()
        let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 1_200))
        conversationScroller.documentView = documentView

        let visibleHost = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 600))
        documentView.addSubview(visibleHost)
        let container = ConversationWebClippingView(webView: WKWebView())
        container.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
        visibleHost.addSubview(container)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = conversationScroller
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(container.webView.frame, container.bounds)
        XCTAssertTrue(container.window === window)
        XCTAssertFalse(window.isVisible)

        let wheelEvent = conversationScrollWheelEvent()
        XCTAssertEqual(wheelEvent.type, .scrollWheel)
        XCTAssertEqual(wheelEvent.scrollingDeltaX, 0)
        XCTAssertEqual(wheelEvent.scrollingDeltaY, 24)

        let visiblePoint = container.convert(
            CGPoint(x: visibleHost.bounds.midX, y: container.bounds.midY),
            to: nil
        )
        XCTAssertTrue(container.forwardScrollWheel(wheelEvent, in: window, at: visiblePoint))

        XCTAssertEqual(conversationScroller.receivedWheelEventCount, 1)

        let clippedPoint = container.convert(
            CGPoint(x: container.bounds.midX, y: container.bounds.midY),
            to: nil
        )
        XCTAssertFalse(container.forwardScrollWheel(wheelEvent, in: window, at: clippedPoint))

        XCTAssertEqual(conversationScroller.receivedWheelEventCount, 1)
        withExtendedLifetime(window) {}
    }

    @MainActor
    func testGenUIHeightShrinksWhenACompressedPaneReopens() async throws {
        let (webView, router) = try await loadGenUI(width: 72, height: 180, immediateAnimationFrames: true)
        let heightProbe = GenUIHeightProbe()
        router.onMessage = { heightProbe.handle($0) }
        defer { router.onMessage = nil }

        let repeatedText = String(repeating: "快速切换后内容仍应完整刷新。", count: 20)
        let spec: [String: Any] = [
            "items": (0..<8).map { _ in
                ["type": "text", "content": repeatedText]
            },
        ]
        let data = try JSONSerialization.data(withJSONObject: ["spec": spec])
        let payload = try XCTUnwrap(String(data: data, encoding: .utf8))
        _ = try await webView.evaluateJavaScript("window.WeiBeiGenUIHost.render(\(payload))")

        try await waitForHeight(in: heightProbe, greaterThan: 1_000)
        let compressedHeight = try XCTUnwrap(heightProbe.heights.last)

        // Mirror the SwiftUI host: accept the measured height, then reopen wide.
        let reopenReportIndex = heightProbe.heights.count
        webView.frame.size.height = compressedHeight
        webView.frame.size.width = 640
        webView.layoutSubtreeIfNeeded()
        // A detached test view needs a rendering update to deliver ResizeObserver.
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        _ = try await webView.takeSnapshot(configuration: snapshot)


        try await waitForHeight(
            in: heightProbe,
            after: reopenReportIndex,
            lessThan: compressedHeight * 0.75
        )
        XCTAssertLessThan(try XCTUnwrap(heightProbe.heights.last), compressedHeight * 0.75)
    }

    @MainActor
    private func waitForHeight(
        in probe: GenUIHeightProbe,
        after index: Int = 0,
        greaterThan lowerBound: CGFloat? = nil,
        lessThan upperBound: CGFloat? = nil
    ) async throws {
        let matches: () -> Bool = {
            probe.heights.dropFirst(index).contains { height in
                (lowerBound.map { height > $0 } ?? true)
                    && (upperBound.map { height < $0 } ?? true)
            }
        }
        if matches() { return }
        let matched = expectation(description: "GenUI height in expected range")
        var fulfilled = false
        probe.onHeight = {
            guard !fulfilled, matches() else { return }
            fulfilled = true
            matched.fulfill()
        }
        defer { probe.onHeight = nil }
        await fulfillment(of: [matched], timeout: 2)
    }

    @MainActor
    private func loadGenUI(
        width: CGFloat = 640,
        height: CGFloat = 240,
        immediateAnimationFrames: Bool = false
    ) async throws -> (WKWebView, GenUIMessageRouter) {
        let session: SharedGenUISession
        if let existing = Self.sharedGenUISession {
            session = existing
        } else {
            let messages = WKUserContentController()
            let router = GenUIMessageRouter()
            messages.add(router, name: "weibeiGenUI")
            messages.addUserScript(WKUserScript(
                source: "window.__weibeiOrigRAF = window.requestAnimationFrame.bind(window);",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
            let configuration = WKWebViewConfiguration()
            configuration.preferences.inactiveSchedulingPolicy = .none
            configuration.userContentController = messages
            let webView = WKWebView(
                frame: NSRect(x: 0, y: 0, width: 640, height: 240),
                configuration: configuration
            )
            let loaded = expectation(description: "GenUI runtime loaded")
            var didFulfill = false
            let fulfillReady: @MainActor () -> Void = {
                guard !didFulfill else { return }
                didFulfill = true
                loaded.fulfill()
            }
            router.onReady = fulfillReady
            let navigationProbe = GenUINavigationProbe(onFinish: fulfillReady)
            webView.navigationDelegate = navigationProbe
            let entry = try XCTUnwrap(
                WeiBeiResources.bundle.url(forResource: "genui", withExtension: "html")
            )
            webView.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
            await fulfillment(of: [loaded], timeout: 10)
            router.onReady = nil
            session = SharedGenUISession(webView: webView, router: router, navigationProbe: navigationProbe)
            Self.sharedGenUISession = session
        }

        session.router.onMessage = nil
        session.webView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        session.webView.layoutSubtreeIfNeeded()
        // Drive frames synchronously when a test checks receipts/heights in the detached WebView.
        let rafAssign = immediateAnimationFrames
            ? "callback => { callback(); return 1; }"
            : "window.__weibeiOrigRAF"
        let resetID = "__reset-\(UUID().uuidString)"
        _ = try await session.webView.evaluateJavaScript("""
        (() => {
          window.requestAnimationFrame = \(rafAssign);
          delete window.copiedText;
          delete window.untrustedScriptRan;
          document.body.removeAttribute('style');
          document.body.removeAttribute('data-ds-dark-theme');
          document.documentElement.removeAttribute('style');
          window.WeiBeiGenUIHost.render({id: '\(resetID)', spec: {items: [{type: 'text', content: ''}]}});
        })()
        """)
        return (session.webView, session.router)
    }
}

@MainActor
private final class SharedGenUISession {
    let webView: WKWebView
    let router: GenUIMessageRouter
    let navigationProbe: GenUINavigationProbe

    init(webView: WKWebView, router: GenUIMessageRouter, navigationProbe: GenUINavigationProbe) {
        self.webView = webView
        self.router = router
        self.navigationProbe = navigationProbe
    }

    func tearDown() {
        router.onReady = nil
        router.onMessage = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "weibeiGenUI")
    }
}

@MainActor
private final class GenUIMessageRouter: NSObject, WKScriptMessageHandler {
    var onReady: (@MainActor () -> Void)?
    var onMessage: (@MainActor ([String: Any]) -> Void)?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any] else { return }
        if body["type"] as? String == "ready" {
            onReady?()
            return
        }
        onMessage?(body)
    }
}

@MainActor
private final class GenUIActionProbe {
    private(set) var requestID: Int?
    private(set) var action: String?
    var onDisplay: (([String: Any]) -> Void)?
    var onAction: (() -> Void)?

    func handle(_ body: [String: Any]) {
        if ["rendered", "error"].contains(body["type"] as? String ?? "") { onDisplay?(body) }
        guard body["type"] as? String == "action",
              let requestID = body["requestID"] as? NSNumber,
              let action = body["action"] as? String else { return }
        self.requestID = requestID.intValue
        self.action = action
        onAction?()
    }
}

private func conversationScrollWheelEvent() -> NSEvent {
    guard let cgEvent = CGEvent(
        scrollWheelEvent2Source: nil,
        units: .pixel,
        wheelCount: 1,
        wheel1: 24,
        wheel2: 0,
        wheel3: 0
    ), let event = NSEvent(cgEvent: cgEvent) else {
        preconditionFailure("Unable to create a native scroll-wheel event")
    }
    return event
}

private final class ConversationScrollProbe: NSScrollView {
    private(set) var receivedWheelEventCount = 0

    override func scrollWheel(with event: NSEvent) {
        receivedWheelEventCount += 1
    }
}

@MainActor
private final class GenUIHeightProbe {
    private(set) var heights: [CGFloat] = []
    var onHeight: (() -> Void)?

    func handle(_ body: [String: Any]) {
        guard body["type"] as? String == "height",
              let number = body["height"] as? NSNumber else { return }
        heights.append(CGFloat(number.doubleValue))
        onHeight?()
    }
}

@MainActor
private final class GenUINavigationProbe: NSObject, WKNavigationDelegate {
    private let onFinish: @MainActor () -> Void

    init(onFinish: @escaping @MainActor () -> Void) {
        self.onFinish = onFinish
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if (try? await webView.evaluateJavaScript("Boolean(window.WeiBeiGenUIHost)")) as? Bool == true {
                onFinish()
            }
        }
    }
}
