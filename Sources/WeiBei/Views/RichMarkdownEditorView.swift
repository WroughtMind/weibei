#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import os
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import WeiBeiCore

enum WeiBeiWritingFont: String, CaseIterable, Identifiable {
    case system, serif, literary
    var id: String { rawValue }
    var displayName: String { self == .system ? "SF Pro / PingFang SC" : self == .serif ? "Songti SC" : "WeiBeiStele" }
}

final class MarkdownImageSchemeHandler: NSObject, WKURLSchemeHandler, URLSessionDataDelegate, URLSessionTaskDelegate {
    private final class RemoteLoad {
        let schemeTask: WKURLSchemeTask, requestURL: URL
        var dataTask: URLSessionDataTask?, data = Data(), mimeType = "", visitedURLs: Set<String>
        init(schemeTask: WKURLSchemeTask, requestURL: URL) {
            (self.schemeTask, self.requestURL, visitedURLs) = (schemeTask, requestURL, [requestURL.absoluteString])
        }
    }

    private final class NativeImageLoad: NSObject, WKURLSchemeTask {
        let request: URLRequest
        private var data = Data()
        private let completion: (Data?) -> Void
        init(request: URLRequest, completion: @escaping (Data?) -> Void) { (self.request, self.completion) = (request, completion) }
        func didReceive(_ response: URLResponse) {}
        func didReceive(_ data: Data) { self.data.append(data) }
        func didFinish() {
            let result = data
            DispatchQueue.main.async { self.completion(result) }
        }
        func didFailWithError(_ error: Error) { DispatchQueue.main.async { self.completion(nil) } }
    }

    var markdownBaseURLString = "", attachmentDirectory: URL?
    var appearanceMode: WeiBeiAppearanceMode = .paper, interfaceLanguage: WeiBeiInterfaceLanguage = .chinese
    private let loadLock = NSLock()
    private var remoteLoads: [Int: RemoteLoad] = [:], remoteTaskIDsBySchemeTask: [ObjectIdentifier: Int] = [:]
    private var pendingImageTaskIDs: Set<ObjectIdentifier> = [], isInvalidated = false, remoteSession: URLSession?
    private let remoteValidationQueue = DispatchQueue(label: "WeiBei.MarkdownRemoteImage.Validation", qos: .utility)
    private let remoteDelegateQueue: OperationQueue = {
        let q = OperationQueue()
        (q.name, q.maxConcurrentOperationCount) = ("WeiBei.MarkdownRemoteImage", 1)
        return q
    }()
    nonisolated private static let maxBytes = CourseProjectFileWorker.markdownImageMaximumByteCount

    var hasActiveRemoteSession: Bool { loadLock.withLock { remoteSession != nil } }

    private func makeRemoteSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        (cfg.httpCookieStorage, cfg.urlCredentialStorage, cfg.httpShouldSetCookies, cfg.urlCache) = (nil, nil, false, nil)
        (cfg.requestCachePolicy, cfg.timeoutIntervalForRequest, cfg.timeoutIntervalForResource, cfg.waitsForConnectivity) =
            (.reloadIgnoringLocalAndRemoteCacheData, 15, 30, false)
        return URLSession(configuration: cfg, delegate: self, delegateQueue: remoteDelegateQueue)
    }

    func invalidate() {
        let session: URLSession? = loadLock.withLock {
            guard !isInvalidated else { return nil }
            isInvalidated = true
            defer {
                remoteSession = nil
                remoteLoads.removeAll()
                remoteTaskIDsBySchemeTask.removeAll()
                pendingImageTaskIDs.removeAll()
            }
            return remoteSession
        }
        session?.invalidateAndCancel()
    }

    func update(markdownBaseURLString: String, attachmentDirectory: URL?, appearanceMode: WeiBeiAppearanceMode, interfaceLanguage: WeiBeiInterfaceLanguage) {
        (self.markdownBaseURLString, self.attachmentDirectory, self.appearanceMode, self.interfaceLanguage) =
            (markdownBaseURLString, attachmentDirectory, appearanceMode, interfaceLanguage)
    }

    private func resolvedSourceURL(_ source: String) -> URL? { URL(string: source, relativeTo: URL(string: markdownBaseURLString))?.absoluteURL }

    /// Native chat shares the same bounded file and remote-image policy as the editor.
    func loadImage(source: String, completion: @escaping (Data?) -> Void) {
        guard loadLock.withLock({ !isInvalidated }) else { return completion(nil) }
        if source.hasPrefix("data:") {
            Task { @MainActor in
                let data = await Task.detached(priority: .utility) { Self.inlineImageData(source) }.value
                completion(loadLock.withLock { isInvalidated } ? nil : data)
            }
            return
        }
        var c = URLComponents()
        (c.scheme, c.host) = ("weibeiimage", "image")
        if let src = resolvedSourceURL(source) { c.queryItems = [URLQueryItem(name: "src", value: src.absoluteString)] }
        guard let url = c.url, c.queryItems != nil else { return completion(nil) }
        start(NativeImageLoad(request: URLRequest(url: url), completion: completion))
    }

    nonisolated private static func inlineImageData(_ source: String) -> Data? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        let header = String(source[source.index(source.startIndex, offsetBy: 5)..<comma])
        let payload = String(source[source.index(after: comma)...])
        let decoded = header.hasSuffix(";base64") ? Data(base64Encoded: payload) : payload.removingPercentEncoding.map { Data($0.utf8) }
        let valid = decoded.flatMap { data -> Data? in
            guard data.count <= Self.maxBytes,
                  MarkdownAttachmentStore.validatedImageMIMEType(data: data, suggestedMIMEType: String(header.split(separator: ";").first ?? ""), allowsSVG: true) != nil else { return nil }
            return data
        }
        return valid
    }

    func validatedLocalImageURL(source: String) async -> URL? {
        guard let url = resolvedSourceURL(source), url.isFileURL, await Self.localImageData(url, inside: localImageRoots) != nil else { return nil }
        return url
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) { start(urlSchemeTask) }

    private func start(_ task: WKURLSchemeTask) {
        guard let reqURL = task.request.url,
              let rawSrc = URLComponents(url: reqURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "src" })?.value,
              let parsed = URL(string: rawSrc) else { return fail(task, code: 1) }
        let srcURL = parsed.isFileURL ? parsed.standardizedFileURL : parsed
        if srcURL.isFileURL {
            let id = ObjectIdentifier(task as AnyObject)
            guard loadLock.withLock({ !isInvalidated && pendingImageTaskIDs.insert(id).inserted }) else { return }
            let roots = localImageRoots
            Task { @MainActor in
                let image = await Self.localImageData(srcURL, inside: roots)
                // Navigation and scroll reuse may already have stopped this scheme task.
                guard loadLock.withLock({ !isInvalidated && pendingImageTaskIDs.remove(id) != nil }) else {
                    if task is NativeImageLoad { fail(task, code: 2) }
                    return
                }
                if let image { send(image.data, mimeType: image.mime, for: reqURL, task: task) }
                else { sendMissingImage(for: reqURL, task: task) }
            }
        } else if srcURL.scheme?.lowercased() == "https" {
            loadRemoteImage(srcURL, requestURL: reqURL, task: task)
        } else { fail(task, code: 2) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask as AnyObject)
        let load: RemoteLoad? = loadLock.withLock {
            pendingImageTaskIDs.remove(taskID)
            return remoteTaskIDsBySchemeTask.removeValue(forKey: taskID).flatMap { remoteLoads.removeValue(forKey: $0) }
        }
        load?.dataTask?.cancel()
    }

    private var localImageRoots: [URL] {
        ([URL(string: markdownBaseURLString)].compactMap { $0 }.filter(\.isFileURL)) + (attachmentDirectory.map { [$0] } ?? [])
    }

    nonisolated private static func localImageData(_ fileURL: URL, inside roots: [URL]) async -> (data: Data, mime: String)? {
        return await Task.detached(priority: .utility) { () -> (data: Data, mime: String)? in
            guard let root = roots.first(where: { CourseProjectPathPolicy.relativePath(of: fileURL, inside: $0) != nil }),
                  let data = try? CourseProjectFileWorker.readBoundedRegularFile(at: fileURL, inside: root, maximumByteCount: Self.maxBytes) else { return nil }
            let ext = fileURL.pathExtension
            let suggested = ext.lowercased() == "svg" ? "image/svg+xml" : MarkdownAttachmentStore.mimeType(forFileExtension: ext)
            return MarkdownAttachmentStore.validatedImageMIMEType(data: data, suggestedMIMEType: suggested, allowsSVG: true).map { (data, $0) }
        }.value
    }

    private func loadRemoteImage(_ sourceURL: URL, requestURL: URL, task urlSchemeTask: WKURLSchemeTask) {
        let schemeTaskID = ObjectIdentifier(urlSchemeTask as AnyObject)
        guard loadLock.withLock({ !isInvalidated && pendingImageTaskIDs.insert(schemeTaskID).inserted }) else { return }
        remoteValidationQueue.async { [weak self] in
            guard let self else { return }
            guard let request = Self.sanitizedRemoteRequest(for: sourceURL) else {
                DispatchQueue.main.async {
                    if self.loadLock.withLock({ !self.isInvalidated && self.pendingImageTaskIDs.remove(schemeTaskID) != nil }) { self.fail(urlSchemeTask, code: 3) }
                }
                return
            }
            let load = RemoteLoad(schemeTask: urlSchemeTask, requestURL: requestURL)
            let dataTask: URLSessionDataTask? = self.loadLock.withLock {
                guard !self.isInvalidated, self.pendingImageTaskIDs.remove(schemeTaskID) != nil else { return nil }
                let session = self.remoteSession ?? self.makeRemoteSession()
                self.remoteSession = session
                let task = session.dataTask(with: request)
                (load.dataTask, self.remoteLoads[task.taskIdentifier], self.remoteTaskIDsBySchemeTask[schemeTaskID]) = (task, load, task.taskIdentifier)
                return task
            }
            dataTask?.resume()
        }
    }

    private func send(_ data: Data, mimeType: String, textEncodingName: String? = nil, for requestURL: URL, task: WKURLSchemeTask) {
        task.didReceive(URLResponse(url: requestURL, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: textEncodingName))
        task.didReceive(data)
        task.didFinish()
    }

    static func sanitizedRemoteRequest(for url: URL) -> URLRequest? {
        guard let validatedURL = try? WeiBeiWebResearchURLPolicy.validatedPublicHTTPSURL(url.absoluteString) else { return nil }
        var req = URLRequest(url: validatedURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.httpShouldHandleCookies = false
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        return req
    }

    private func activeRemoteLoad(for id: Int) -> RemoteLoad? { loadLock.withLock { remoteLoads[id] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.expectedContentLength <= Int64(Self.maxBytes),
              let mime = response.mimeType?.lowercased(), mime.hasPrefix("image/"), mime != "image/svg+xml",
              let load = activeRemoteLoad(for: dataTask.taskIdentifier) else {
            completionHandler(.cancel)
            return failRemoteLoad(taskIdentifier: dataTask.taskIdentifier, code: 4)
        }
        load.mimeType = mime
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let load = activeRemoteLoad(for: dataTask.taskIdentifier),
              data.count <= Self.maxBytes, load.data.count <= Self.maxBytes - data.count else {
            dataTask.cancel()
            return failRemoteLoad(taskIdentifier: dataTask.taskIdentifier, code: 5)
        }
        load.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let load = activeRemoteLoad(for: task.taskIdentifier) else { return completionHandler(nil) }
        guard let url = request.url, let sanitized = Self.sanitizedRemoteRequest(for: url),
              let destination = sanitized.url, load.visitedURLs.insert(destination.absoluteString).inserted else {
            completionHandler(nil)
            return failRemoteLoad(taskIdentifier: task.taskIdentifier, code: 6)
        }
        completionHandler(sanitized)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse, completionHandler: @escaping (CachedURLResponse?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error == nil else { return failRemoteLoad(taskIdentifier: task.taskIdentifier, code: 7) }
        let id = task.taskIdentifier
        guard let load = activeRemoteLoad(for: id) else { return }
        let mime = MarkdownAttachmentStore.validatedImageMIMEType(data: load.data, suggestedMIMEType: load.mimeType, allowsSVG: false)
        // Remove the task on the same queue as WebKit's stop callback.
        DispatchQueue.main.async {
            guard let current = self.takeRemoteLoad(taskIdentifier: id) else { return }
            guard let mime else { return self.fail(current.schemeTask, code: 7) }
            self.send(current.data, mimeType: mime, for: current.requestURL, task: current.schemeTask)
        }
    }

    private func takeRemoteLoad(taskIdentifier id: Int) -> RemoteLoad? {
        loadLock.withLock {
            guard let load = remoteLoads.removeValue(forKey: id) else { return nil }
            remoteTaskIDsBySchemeTask.removeValue(forKey: ObjectIdentifier(load.schemeTask as AnyObject))
            return load
        }
    }
    private func failRemoteLoad(taskIdentifier id: Int, code: Int) {
        DispatchQueue.main.async {
            if let load = self.takeRemoteLoad(taskIdentifier: id) { self.fail(load.schemeTask, code: code) }
        }
    }
    private func fail(_ task: WKURLSchemeTask, code: Int) {
        task.didFailWithError(NSError(domain: "WeiBei.MarkdownImageScheme", code: code,
                                      userInfo: [NSLocalizedDescriptionKey: interfaceLanguage.text("图片无法读取", "Image could not be read")]))
    }

    private func sendMissingImage(for requestURL: URL, task: WKURLSchemeTask) {
        let c = WeiBeiNativePalette.cssHex(for: appearanceMode)
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"156\" height=\"34\" viewBox=\"0 0 156 34\"><rect width=\"156\" height=\"34\" rx=\"3\" fill=\"\(c.paperRaised)\"/><path d=\"M18 22l5-6 4 4 3-3 6 5\" fill=\"none\" stroke=\"\(c.accent)\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/><rect x=\"17\" y=\"11\" width=\"20\" height=\"14\" rx=\"2\" fill=\"none\" stroke=\"\(c.accent)\" stroke-width=\"1.2\"/><text x=\"48\" y=\"22\" fill=\"\(c.muted)\" font-family=\"-apple-system, BlinkMacSystemFont, 'Songti SC', serif\" font-size=\"13\">\(interfaceLanguage.text("图片未找到", "Image missing"))</text></svg>"
        send(Data(svg.utf8), mimeType: "image/svg+xml", textEncodingName: "utf-8", for: requestURL, task: task)
    }
}

enum MarkdownWebNetworkGuard {
    private static let id = "com.changfenhuang.weibei.markdown.block-network.v1"
    private static let rules = #"[{"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://.*"},"action":{"type":"block"}}]"#

    static func install(in controller: WKUserContentController, completion: @escaping (Result<Void, Error>) -> Void) {
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: id, encodedContentRuleList: rules) { list, error in
            DispatchQueue.main.async {
                if let list {
                    controller.add(list)
                    completion(.success(()))
                } else {
                    completion(.failure(error ?? NSError(domain: "WeiBei.MarkdownWebNetworkGuard", code: 1, userInfo: [NSLocalizedDescriptionKey: "content rule list unavailable"])))
                }
            }
        }
    }
}

final class MarkdownWebView: WKWebView {
    var pasteImageFromClipboard: (() -> Bool)?, onWindowAttachment: (() -> Void)?
#if targetEnvironment(macCatalyst)
    var passesVerticalScrollToSuperview = false { didSet { scrollView.isScrollEnabled = !passesVerticalScrollToSuperview } }
    var titleScale: CGFloat? { didSet { if titleScale != oldValue { setNeedsLayout() } } }
    private var appliedDocumentTop: CGFloat = 0
    override func layoutSubviews() {
        super.layoutSubviews()
        updateDocumentTop()
    }

    func updateDocumentTop(force: Bool = false) {
        guard window != nil, !bounds.isEmpty else { return }
        let top = CatalystPaneToolbarPlacement.documentTop(in: self, titleScale: titleScale)
        guard top != appliedDocumentTop || (force && top > 0) else { return }
        appliedDocumentTop = top
        // Markdown scrolls inside #editor. An outer WKScrollView inset would
        // create a second vertical scroll area and displace the selection.
        evaluateJavaScript("document.getElementById('editor')?.style.setProperty('--weibei-document-top','\(top)px')")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onWindowAttachment?() }
    }
    override func paste(_ sender: Any?) { if pasteImageFromClipboard?() != true { super.paste(sender) } }
    @discardableResult
    func scrollOuterSuperview(deltaY: CGFloat) -> Bool {
        guard passesVerticalScrollToSuperview, let scroll = sequence(first: self as UIView, next: { $0.superview }).dropFirst().compactMap({ $0 as? UIScrollView }).first else { return false }
        let inset = scroll.adjustedContentInset
        let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
        let y = min(max(scroll.contentOffset.y + deltaY, -inset.top), maxY)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        return true
    }
#else
    var passesVerticalScrollToSuperview = false { didSet { updateScrollWheelMonitor() } }
    private var scrollWheelMonitor: Any?
    deinit { removeScrollWheelMonitor() }

    override var fittingSize: NSSize { passesVerticalScrollToSuperview ? NSSize(width: max(bounds.width, 1), height: max(bounds.height, 1)) : super.fittingSize }
    override var intrinsicContentSize: NSSize { passesVerticalScrollToSuperview ? fittingSize : super.intrinsicContentSize }
    override var acceptsFirstResponder: Bool { passesVerticalScrollToSuperview ? false : super.acceptsFirstResponder }
    override func hitTest(_ point: NSPoint) -> NSView? {
        passesVerticalScrollToSuperview && NSApp.currentEvent?.type == .scrollWheel ? nil : super.hitTest(point)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateScrollWheelMonitor()
        if window != nil { onWindowAttachment?() }
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "v", pasteImageFromClipboard?() == true { return }
        super.keyDown(with: event)
    }
    override func scrollWheel(with event: NSEvent) {
        guard passesVerticalScrollToSuperview, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
              let outer = nearestSuperviewScrollView() else { return super.scrollWheel(with: event) }
        outer.scrollWheel(with: event)
    }

    private func nearestSuperviewScrollView() -> NSScrollView? { sequence(first: superview, next: { $0?.superview }).compactMap { $0 as? NSScrollView }.first }
    private func updateScrollWheelMonitor() {
        guard passesVerticalScrollToSuperview, window != nil else { return removeScrollWheelMonitor() }
        guard scrollWheelMonitor == nil else { return }
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.passesVerticalScrollToSuperview, event.window === self.window,
                  abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                  let outer = self.nearestSuperviewScrollView() else { return event }
            outer.scrollWheel(with: event)
            return nil
        }
    }
    private func removeScrollWheelMonitor() {
        if let monitor = scrollWheelMonitor { NSEvent.removeMonitor(monitor) }
        scrollWheelMonitor = nil
    }
    @discardableResult
    func scrollOuterSuperview(deltaY: CGFloat) -> Bool {
        guard passesVerticalScrollToSuperview, let outer = nearestSuperviewScrollView(), let doc = outer.documentView else { return false }
        let clip = outer.contentView
        let nextY = min(max(clip.bounds.origin.y + deltaY * (doc.isFlipped ? 1 : -1), 0), max(0, doc.bounds.height - clip.bounds.height))
        guard abs(nextY - clip.bounds.origin.y) > 0.01 else { return false }
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: nextY))
        outer.reflectScrolledClipView(clip)
        return true
    }
#endif
}

struct RichMarkdownEditorView: ReaderPlatformRepresentable {
    @AppStorage("weibei.notes.typewriterMode") private var notesTypewriterMode = false
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.weiBeiTextScale) private var textScale
    var documentID = "", markdown: String
    @Binding var command: NoteEditorCommand?
    var editingSession: NoteEditingSession? = nil, isEditable = true, isFocused = false, focusRequest = 0
    var markdownBaseURL: URL?, attachmentDirectory: URL?
    var searchQuery = "", searchRequest = 0, readerSearchNavigationRequest = 0, readerSearchRequestedIndex = 0, readerSearchSessionID = 0, readerSearchReturnRequest = 0
    var readerLocationID: String?, readerLocationRequestID: UUID?, onReaderSearchResults: ((String, [ReaderSearchResult], Int) -> Void)?
    var appearanceMode: WeiBeiAppearanceMode = .paper, interfaceLanguage: WeiBeiInterfaceLanguage = .chinese
    var hidesHostedDocument = false, isCompactPreview = false, isChatWideTypography = false, streamsMarkdownUpdates = false
    var onSelectionChange: (String, SelectionPopoverAnchor?) -> Void
    var onSelectionFormattingChange: (NoteSelectionFormatting?) -> Void = { _ in }, onLinkEditorRequest: () -> Void = {}
    var onAskAgentWithSelection: (String, SelectionPopoverAnchor?) -> Void
    var onContentHeightChange: (CGFloat) -> Void = { _ in }, onReaderLocationApplied: (UUID) -> Void = { _ in }
    var onReaderLocationUnavailable: (UUID, Int?) -> Void = { _, _ in }, onActiveHeadingChange: (Int?) -> Void = { _ in }
    var onOutlineChange: ([NoteEditorOutlineItem]) -> Void = { _ in }, onWikiLink: (String) -> Void = { _ in }
    var onSourceReference: (String) -> Void = { _ in }, onRenderReady: () -> Void = {}
    var onFinalizedRenderReady: (CGFloat) -> Void = { _ in }, onRenderFailure: () -> Void = {}
    var onContentCommandPending: (String, NoteEditorCommand) -> Void = { _, _ in }, onContentCommandApplied: (String, NoteEditorCommand) -> Void = { _, _ in }
    var onCommandRejected: (String, NoteEditorCommand) -> Void = { _, _ in }, onSearchResult: (String, Bool) -> Void = { _, _ in }
    var selectionAskMarks: String = "[]", onSelectionAskMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var selectionRemarkMarks: String = "[]", onSelectionRemarkMark: (String, SelectionPopoverAnchor?) -> Void = { _, _ in }
    var translationContext: ReaderTranslationContext?, onTranslationStatus: (ReaderTranslationStatus) -> Void = { _ in }
    private static let localImageScheme = "weibeiimage"
    private let customAccent = WeiBeiThemeRuntime.customAccent

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func platformSizeThatFits(_ proposal: ProposedViewSize, view: WKWebView, context: Context) -> CGSize? { proposedFillSize(proposal, view: view) }

    func makePlatformView(context: Context) -> WKWebView {
        let c = context.coordinator
        (c.reduceMotion, c.textScale, c.notesTypewriterMode, c.customAccent) = (reduceMotion, textScale, notesTypewriterMode, customAccent)
        let config = WeiBeiWebViewConfiguration.make(surface: .editor), controller = WKUserContentController()
        c.imageSchemeHandler.update(markdownBaseURLString: markdownBaseURL?.absoluteString ?? "", attachmentDirectory: attachmentDirectory,
                                    appearanceMode: appearanceMode, interfaceLanguage: interfaceLanguage)
        config.setURLSchemeHandler(c.imageSchemeHandler, forURLScheme: Self.localImageScheme)
        Self.scriptMessageNames.forEach { controller.add(c, name: $0) }
        controller.addUserScript(WKUserScript(source: bootstrapScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = controller
        WeiBeiWebViewConfiguration.installConsoleErrorBridge(on: controller, surface: .editor)

        let view = MarkdownWebView(frame: .zero, configuration: config)
        configureReaderWebViewTransparency(view, transparent: true, topScrollEdges: true)
#if targetEnvironment(macCatalyst)
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.titleScale = isCompactPreview ? nil : context.environment.documentHoverTitleScale
#endif
        view.passesVerticalScrollToSuperview = isCompactPreview
        Self.applyWebAppearance(to: view, appearanceMode: appearanceMode)
        view.pasteImageFromClipboard = { [weak c] in c?.pasteImageFromClipboard() ?? false }
        view.onWindowAttachment = { [weak c] in c?.applyFocus() }
        (view.navigationDelegate, c.webView) = (c, view)
        WeiBeiPerf.event("webview.markdown_create",
                         extra: "instance=\(c.performanceInstanceID.uuidString.lowercased()) surface=\(isEditable ? "editor" : "preview") compact=\(isCompactPreview ? 1 : 0) wide=\(isChatWideTypography ? 1 : 0) doc=\(documentID) mdlen=\(markdown.count)")
        let resourceURL = WeiBeiResources.editorURL
#if targetEnvironment(macCatalyst)
        // The file may be ready before the web process can paint anything.
        // Keep this progress indicator local to the actual editor instance.
        if editingSession != nil, isEditable, !isCompactPreview, resourceURL != nil {
            let loading = UIActivityIndicatorView(style: .medium)
            loading.accessibilityLabel = interfaceLanguage.text("正在载入笔记", "Loading note")
            loading.accessibilityIdentifier = "note-editor-loading"
            loading.isUserInteractionEnabled = false
            loading.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(loading)
            NSLayoutConstraint.activate([
                loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                loading.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            c.loadingIndicator = loading
            loading.startAnimating()
        }
#endif
        MarkdownWebNetworkGuard.install(in: controller) { [weak view, weak c] result in
            guard let view else { return }
            guard case .success = result else { return c?.reportRenderFailure() ?? () }
            if let resourceURL { view.loadFileURL(resourceURL, allowingReadAccessTo: resourceURL.deletingLastPathComponent().deletingLastPathComponent()) }
            else { view.loadHTMLString("<p>\(interfaceLanguage.text("编辑器资源缺失。", "Editor resources are missing."))</p>", baseURL: nil) }
        }
        return view
    }

    private var bootstrapScript: String {
        let j = ReaderWebSearch.json
        let baseTheme = (appearanceMode == .glassLight || appearanceMode == .glassMist) ? "xuan"
            : (appearanceMode == .glassDark || appearanceMode == .glassSlate) ? "stele" : appearanceMode.webThemeName
        let glassAttr = appearanceMode.isGlass ? "document.documentElement.dataset.weibeiGlass = \(j(appearanceMode.webThemeName));" : ""
        return """
        Object.assign(window, { initialMarkdown: \(j(markdown)), weiBeiDocumentID: \(j(documentID)), weiBeiDocumentGeneration: \(editingSession?.documentGeneration ?? 0), weiBeiMarkdownEditable: \(isEditable), weiBeiMarkdownBaseURL: \(j(markdownBaseURL?.absoluteString ?? "")), weiBeiLocalImageScheme: \(j(Self.localImageScheme)), weiBeiTheme: \(j(appearanceMode.webThemeName)), weiBeiInterfaceLanguage: \(j(interfaceLanguage.rawValue)), weiBeiMarkdownCompactPreview: \(isCompactPreview), weiBeiChatWideTypography: \(isChatWideTypography), weiBeiReduceMotion: \(reduceMotion), weiBeiTypewriterMode: \(notesTypewriterMode), weiBeiTextScale: \(textScale) });
        document.documentElement.style.setProperty('--weibei-text-scale', String(window.weiBeiTextScale));
        \(Self.accentStyleScript(for: appearanceMode))
        Object.assign(document.documentElement.dataset, { weibeiReduceMotion: window.weiBeiReduceMotion, weibeiTheme: \(j(baseTheme)), weibeiLanguage: window.weiBeiInterfaceLanguage, weibeiCompactPreview: "\(isCompactPreview)", weibeiChatWide: "\(isChatWideTypography)" });
        \(glassAttr)
        if (window.weiBeiMarkdownCompactPreview) window.addEventListener("wheel", (e) => { if (Math.abs(e.deltaY) < Math.abs(e.deltaX)) return; e.preventDefault(); window.webkit?.messageHandlers?.compactPreviewWheel?.postMessage({ documentID: window.weiBeiDocumentID || "", deltaY: e.deltaY }); }, { capture: true, passive: false });
        window.WeiBeiSelectionAskMarks = window.WeiBeiSelectionAskMarks || { apply: m => window.WeiBeiEditor?.setSelectionAskMarks(m) };
        window.WeiBeiSelectionRemarkMarks = window.WeiBeiSelectionRemarkMarks || { apply: m => window.WeiBeiEditor?.setSelectionRemarkMarks(m) };
        """
    }

    func updatePlatformView(_ view: WKWebView, context: Context) {
        let c = context.coordinator, old = c.parent
        (c.parent, view.isHidden) = (self, hidesHostedDocument)
        (view as? MarkdownWebView)?.passesVerticalScrollToSuperview = isCompactPreview
#if targetEnvironment(macCatalyst)
        (view as? MarkdownWebView)?.titleScale = isCompactPreview ? nil : context.environment.documentHoverTitleScale
#endif
        Self.applyWebAppearance(to: view, appearanceMode: appearanceMode)
        if !c.isReady, old.streamsMarkdownUpdates, !streamsMarkdownUpdates { c.pendingStreamingCompletion = true }
        else if streamsMarkdownUpdates { c.pendingStreamingCompletion = false }

        if editingSession != nil { c.transitionV2DocumentIfNeeded(to: documentID, markdown: markdown) }
        else if c.documentID != documentID {
            (c.documentID, c.pendingStreamingCompletion) = (documentID, false)
            c.setDocumentID(documentID)
        }
        let nextBaseURL = markdownBaseURL?.absoluteString ?? ""
        c.imageSchemeHandler.update(markdownBaseURLString: nextBaseURL, attachmentDirectory: attachmentDirectory, appearanceMode: appearanceMode, interfaceLanguage: interfaceLanguage)
        if old.markdownBaseURL?.absoluteString ?? "" != nextBaseURL { c.callEditorStrings("setMarkdownBaseURL", nextBaseURL) }
        if old.isEditable != isEditable { c.setEditable(isEditable) }

        if c.isReady {
            c.syncWebSettings(old: old, accent: customAccent, reduceMotion: reduceMotion, textScale: textScale, typewriter: notesTypewriterMode)
            if editingSession == nil {
                if streamsMarkdownUpdates, isCompactPreview, !isEditable {
                    if c.webMarkdown != markdown || !old.streamsMarkdownUpdates { c.updateStreamingMarkdown(markdown) }
                } else if old.streamsMarkdownUpdates { c.finishStreamingMarkdown(markdown) }
                else if c.webMarkdown != markdown { c.setMarkdown(markdown) }
            }
            c.syncInteractiveState(forceMarks: false)
        } else {
            (c.customAccent, c.reduceMotion, c.textScale, c.notesTypewriterMode) = (customAccent, reduceMotion, textScale, notesTypewriterMode)
        }
        c.runPendingCommandIfReady()
        c.updateTranslation(in: view)
    }

    static func dismantlePlatformView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.translation.stop(in: view)
        coordinator.rejectUnconfirmedContentCommands()
        coordinator.unbindEditingSession()
        coordinator.imageSchemeHandler.invalidate()
        WeiBeiPerf.event("webview.markdown_destroy", extra: "instance=\(coordinator.performanceInstanceID.uuidString.lowercased())")
        view.navigationDelegate = nil
        scriptMessageNames.forEach { view.configuration.userContentController.removeScriptMessageHandler(forName: $0) }
    }

    private static let scriptMessageNames = [
        "editorReady", "dirtyChanged", "snapshotReady", "commandApplied", "commandRejected", "outlineChanged", "selectionChanged",
        "askAgentWithSelection", "linkEditorRequested", "wikiLinkActivated", "sourceReferenceActivated", "editorFailure",
        "imageAttachmentRequested", "imagePickerRequested", "contentHeightChanged", "finalizedStreaming", "activeHeadingChanged",
        "compactPreviewWheel", "selectionAskMark", "remarkMark",
    ]

    static func accentStyleScript(for mode: WeiBeiAppearanceMode) -> String {
        let a = weiBeiCSSColor(WeiBeiNativePalette.accent(for: mode)), s = weiBeiCSSColor(WeiBeiNativePalette.accentSoft(for: mode))
        let sel = weiBeiCSSColor(WeiBeiNativePalette.selectionFill(for: mode))
        return "(() => { const s = document.documentElement.style; s.setProperty('--accent', '\(a)'); s.setProperty('--accent-soft', '\(s)'); s.setProperty('--selection', '\(sel)'); })();"
    }

    private static func applyWebAppearance(to view: WKWebView, appearanceMode: WeiBeiAppearanceMode) {
        view.underPageBackgroundColor = WeiBeiNativePalette.paper(for: appearanceMode)
#if targetEnvironment(macCatalyst)
        view.overrideUserInterfaceStyle = appearanceMode.isDark ? .dark : .light
#else
        view.appearance = NSAppearance(named: appearanceMode.isDark ? .darkAqua : .aqua)
#endif
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private static let bridgeLogger = Logger(subsystem: "app.weibei.Weibei", category: "NoteEditorBridge")
        private struct InFlightCommand { let command: NoteEditorCommand, documentID: String, documentGeneration: UInt64, minimumRevision: UInt64 }

        var parent: RichMarkdownEditorView, documentID: String
        weak var webView: WKWebView?
#if targetEnvironment(macCatalyst)
        weak var loadingIndicator: UIActivityIndicatorView?
#endif
        var isReady = false, reduceMotion = false, notesTypewriterMode = false, textScale: CGFloat = 1
        var customAccent: WeiBeiAccentColor?, webMarkdown = "", pendingStreamingCompletion = false, lastCommandID: UUID?
        let translation = ReaderWebTranslation(), performanceInstanceID = UUID()
        fileprivate let imageSchemeHandler = MarkdownImageSchemeHandler()

        var focusRequest: Int { parent.focusRequest }
        var readerLocationID: String? { get { parent.readerLocationID } set { parent.readerLocationID = newValue } }
        var readerLocationRequestID: UUID? { get { parent.readerLocationRequestID } set { parent.readerLocationRequestID = newValue } }
        var onFinalizedRenderReady: (CGFloat) -> Void { get { parent.onFinalizedRenderReady } set { parent.onFinalizedRenderReady = newValue } }
        var onRenderFailure: () -> Void { get { parent.onRenderFailure } set { parent.onRenderFailure = newValue } }

        private let readerWebSearchSession = ReaderWebSearchSession()
        private var lastReaderLocationRequestID: UUID?, lastActiveHeadingIndex: Int?
        private var queuedCommands: [InFlightCommand] = [], inFlightCommand: InFlightCommand?
        private var editingSessionBindingToken: UUID?, pendingV2DocumentID: String?
        private var lastAppliedSearchQuery = "", lastAppliedSearchRequest = 0, lastAppliedFocusRequest = -1
        private var lastAppliedSelectionAskMarks = "", lastAppliedSelectionRemarkMarks = ""
        private var finalizedRenderGeneration = 0, hasReportedRenderFailure = false, pendingFinalizedRenderGeneration: Int?

        init(parent: RichMarkdownEditorView) { (self.parent, self.documentID, self.customAccent) = (parent, parent.documentID, parent.customAccent) }
        private var markdownBaseURLString: String { parent.markdownBaseURL?.absoluteString ?? "" }

        func bindEditingSession() {
            guard let session = parent.editingSession, editingSessionBindingToken == nil else { return }
            editingSessionBindingToken = session.bindSnapshotRequestHandler(compactTypography: { [weak self] in
                guard let view = self?.webView, view.window != nil else { return nil }
                return try? await view.evaluateJavaScript("matchMedia(document.getElementById('compact-note-typography').media).matches") as? Bool
            }) { [weak self] in self?.dispatchV2($0) }
        }

        func unbindEditingSession() {
            guard let session = parent.editingSession, let token = editingSessionBindingToken else { return }
            session.unbindSnapshotRequestHandler(token)
            editingSessionBindingToken = nil
        }

        func transitionV2DocumentIfNeeded(to nextDocumentID: String, markdown: String) {
            guard let session = parent.editingSession else { return }
            if nextDocumentID == session.documentID {
                guard isReady, !session.dirty, webMarkdown != markdown else { return }
                session.replaceDocument(with: nextDocumentID)
                documentID = nextDocumentID
                return loadV2Document(markdown)
            }
            guard pendingV2DocumentID != nextDocumentID else { return }
            let sourceDocumentID = session.documentID
            let loadNext = { [weak self, weak session] (nextMarkdown: String) in
                guard let self, let session, self.pendingV2DocumentID == nextDocumentID else { return }
                self.pendingV2DocumentID = nil
                session.replaceDocument(with: nextDocumentID)
                self.documentID = nextDocumentID
                self.loadV2Document(nextMarkdown)
            }
            pendingV2DocumentID = nextDocumentID
            guard isReady, session.dirty else { return loadNext(markdown) }
            session.requestSnapshot { [weak self] result in
                if case .success(let snapshot) = result { loadNext(sourceDocumentID.hasPrefix("draft:") ? snapshot.markdown : markdown) }
                else {
                    self?.pendingV2DocumentID = nil
                    self?.reportRenderFailure()
                }
            }
        }

        private func loadV2Document(_ markdown: String) {
            guard isReady, let session = parent.editingSession else { return }
            webMarkdown = markdown
            dispatchSession(.loadDocument, payload: NoteEditorLoadDocumentPayload(markdown: markdown, initialRevision: session.currentRevision))
        }

        private func dispatchSession<Payload: Codable>(_ type: NoteEditorCommandType, minimumRevision: UInt64? = nil, payload: Payload) {
            guard let session = parent.editingSession else { return }
            dispatchV2(NoteEditorCommandEnvelope(documentID: session.documentID, documentGeneration: session.documentGeneration,
                                                 minimumRevision: minimumRevision, type: type, payload: payload))
        }
        private func encodeEnvelope<Payload>(_ envelope: NoteEditorCommandEnvelope<Payload>) -> String? {
            (try? JSONEncoder().encode(envelope)).flatMap { String(data: $0, encoding: .utf8) }
        }
        private func dispatchV2<Payload>(_ envelope: NoteEditorCommandEnvelope<Payload>) {
            if let json = encodeEnvelope(envelope) { callEditor("dispatchCommand", json) }
        }
        private func decodeV2Event<Event: Decodable>(_ type: Event.Type, from body: Any) -> Event? {
            guard JSONSerialization.isValidJSONObject(body), let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { reportRenderFailure() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { reportRenderFailure() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reportRenderFailure() }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.navigationType == .linkActivated else { return decisionHandler(.allow) }
            guard let targetURL = navigationAction.request.url else { return decisionHandler(.cancel) }
            if Self.isSamePageFragment(targetURL, currentURL: webView.url) { return decisionHandler(.allow) }
            let scheme = targetURL.scheme?.lowercased()
            if scheme == "weibei-source" || scheme == "weibei-source-group" {
                parent.onSourceReference(targetURL.absoluteString)
            } else if scheme == "http" || scheme == "https" || scheme == "mailto" {
#if targetEnvironment(macCatalyst)
                UIApplication.shared.open(targetURL, options: [:], completionHandler: nil)
#else
                NSWorkspace.shared.open(targetURL)
#endif
            }
            decisionHandler(.cancel)
        }

        private static func isSamePageFragment(_ targetURL: URL, currentURL: URL?) -> Bool {
            guard targetURL.fragment?.isEmpty == false, let currentURL,
                  var target = URLComponents(url: targetURL, resolvingAgainstBaseURL: true),
                  var current = URLComponents(url: currentURL, resolvingAgainstBaseURL: true) else { return false }
            (target.fragment, current.fragment) = (nil, nil)
            return target.url == current.url
        }

        fileprivate func reportRenderFailure() {
            guard !hasReportedRenderFailure else { return }
#if targetEnvironment(macCatalyst)
            loadingIndicator?.removeFromSuperview()
#endif
            (hasReportedRenderFailure, pendingFinalizedRenderGeneration, isReady) = (true, nil, false)
            finalizedRenderGeneration &+= 1
            if let webView { translation.stop(in: webView) }
            rejectUnconfirmedContentCommands()
            parent.onRenderFailure()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body as? [String: Any]
            guard message.name == "editorReady" || (body?["documentID"] as? String).map({ $0 == documentID }) ?? documentID.isEmpty else { return }
            switch message.name {
            case "editorReady": handleEditorReady(body: body)
            case "dirtyChanged":
                if let e = decodeV2Event(NoteEditorDirtyChangedEvent.self, from: message.body) { _ = parent.editingSession?.receive(e) }
            case "snapshotReady":
                if let e = decodeV2Event(NoteEditorSnapshotReadyEvent.self, from: message.body),
                   parent.editingSession?.receive(e) == true { webMarkdown = e.markdown }
            case "commandApplied", "commandRejected":
                if let e = decodeV2Event(NoteEditorCommandResultEvent.self, from: message.body) {
                    finishCommand(e.commandID, documentID: e.documentID, documentGeneration: e.documentGeneration,
                                  rejectionReason: message.name == "commandRejected" ? (e.reason ?? "rejected") : nil)
                }
            case "outlineChanged":
                if let e = decodeV2Event(NoteEditorOutlineChangedEvent.self, from: message.body),
                   e.documentID == parent.editingSession?.documentID, e.documentGeneration == parent.editingSession?.documentGeneration {
                    parent.onOutlineChange(e.items)
                }
            case "selectionChanged":
                guard let body, let text = body["text"] as? String else { return }
                parent.onSelectionChange(text, anchor(from: body["rect"] as? [String: Any]))
                parent.onSelectionFormattingChange(text.isEmpty ? nil : NoteSelectionFormatting(
                    activeMarks: Set(body["activeMarks"] as? [String] ?? []), blockType: body["blockType"] as? String ?? "",
                    canConvertToMath: body["canConvertToMath"] as? Bool ?? false, linkTarget: body["linkTarget"] as? String ?? ""
                ))
            case "askAgentWithSelection":
                if let body { parent.onAskAgentWithSelection(body["text"] as? String ?? "", anchor(from: body["rect"] as? [String: Any])) }
            case "linkEditorRequested": parent.onLinkEditorRequest()
            case "selectionAskMark", "remarkMark":
                let isAsk = message.name == "selectionAskMark"
                if let body, let id = body[isAsk ? "threadId" : "recordId"] as? String, !id.isEmpty {
                    (isAsk ? parent.onSelectionAskMark : parent.onSelectionRemarkMark)(id, anchor(from: body["rect"] as? [String: Any]))
                }
            case "wikiLinkActivated": if let title = body?["title"] as? String { parent.onWikiLink(title) }
            case "sourceReferenceActivated": if let ref = body?["reference"] as? String { parent.onSourceReference(ref) }
            case "imageAttachmentRequested":
                if parent.isEditable, let body, let id = body["id"] as? String {
                    let url = body["dataURL"] as? String, name = body["name"] as? String ?? "", mime = body["mime"] as? String ?? ""
                    enqueueImagePaste(requestID: id) { directory, base in
                        guard let url else { throw MarkdownAttachmentStore.attachmentError(code: 9, message: "图片数据不完整") }
                        return try MarkdownAttachmentStore.save(dataURL: url, originalName: name, mime: mime,
                                                                attachmentDirectory: directory, markdownBaseURLString: base)
                    }
                }
            case "imagePickerRequested":
                if parent.isEditable, let id = body?["id"] as? String { presentImagePicker(requestID: id, documentID: documentID) }
            case "contentHeightChanged":
                guard let height = body?["height"] as? Double else { return }
                WeiBeiPerf.event("webview.markdown_height_received", extra: "instance=\(performanceInstanceID.uuidString.lowercased())")
                parent.onContentHeightChange(CGFloat(height))
            case "finalizedStreaming":
                guard let height = body?["height"] as? Double, height.isFinite, height > 0, pendingFinalizedRenderGeneration == finalizedRenderGeneration else { return }
                pendingFinalizedRenderGeneration = nil
                parent.onFinalizedRenderReady(CGFloat(height))
            case "editorFailure": reportRenderFailure()
            case "activeHeadingChanged":
                guard let body else { return }
                lastActiveHeadingIndex = (body["index"] as? NSNumber)?.intValue
                parent.onActiveHeadingChange(lastActiveHeadingIndex)
            case "compactPreviewWheel":
                if let deltaY = body?["deltaY"] as? Double { (webView as? MarkdownWebView)?.scrollOuterSuperview(deltaY: CGFloat(deltaY)) }
            default: break
            }
        }

        private func handleEditorReady(body: [String: Any]?) {
            (hasReportedRenderFailure, isReady) = (false, true)
            bindEditingSession()
            callEditorStrings("setMarkdownBaseURL", markdownBaseURLString)
            if let session = parent.editingSession {
                documentID = session.documentID
                loadV2Document(parent.markdown)
            } else {
                setDocumentID(documentID)
                let initial = body?["markdown"] as? String
                if let initial { webMarkdown = initial }
                if parent.streamsMarkdownUpdates { updateStreamingMarkdown(parent.markdown) }
                else if pendingStreamingCompletion {
                    pendingStreamingCompletion = false
                    finishStreamingMarkdown(parent.markdown)
                } else if let initial, parent.markdown != initial { setMarkdown(parent.markdown) }
                else { webMarkdown = parent.markdown }
            }
            setEditable(parent.isEditable)
#if targetEnvironment(macCatalyst)
            (webView as? MarkdownWebView)?.updateDocumentTop(force: true)
#endif
            syncWebSettings(old: nil, accent: customAccent, reduceMotion: reduceMotion, textScale: textScale, typewriter: notesTypewriterMode)
            syncInteractiveState(forceMarks: true)
            runPendingCommandIfReady()
            if let webView { updateTranslation(in: webView) }
#if targetEnvironment(macCatalyst)
            loadingIndicator?.removeFromSuperview()
#endif
            parent.onRenderReady()
        }

        func syncWebSettings(old: RichMarkdownEditorView?, accent: WeiBeiAccentColor?, reduceMotion: Bool, textScale: CGFloat, typewriter: Bool) {
            let initial = old == nil, modeChanged = initial || old?.appearanceMode != parent.appearanceMode
            func syncScalar<T: Equatable>(_ current: inout T, to next: T, method: String, whenInitial: Bool) {
                guard (initial && whenInitial) || current != next else { return }
                current = next
                callEditor(method, "\(next)")
            }
            if modeChanged {
                let theme = parent.appearanceMode.webThemeName
                if parent.editingSession != nil { dispatchSession(.setTheme, payload: NoteEditorThemePayload(theme: theme)) }
                else { callEditorStrings("setTheme?.", theme) }
            }
            if modeChanged || customAccent != accent {
                customAccent = accent
                evaluate(RichMarkdownEditorView.accentStyleScript(for: parent.appearanceMode))
            }
            if initial || old?.interfaceLanguage != parent.interfaceLanguage {
                let lang = parent.interfaceLanguage.rawValue
                if parent.editingSession != nil { dispatchSession(.setLanguage, payload: NoteEditorLanguagePayload(language: lang)) }
                else { callEditorStrings("setInterfaceLanguage?.", lang) }
            }
            syncScalar(&self.reduceMotion, to: reduceMotion, method: "setReduceMotion?.", whenInitial: false)
            syncScalar(&self.textScale, to: textScale, method: "setTextScale?.", whenInitial: true)
            syncScalar(&notesTypewriterMode, to: typewriter, method: "setTypewriterMode?.", whenInitial: true)
            if initial || old?.isChatWideTypography != parent.isChatWideTypography {
                evaluate("window.weiBeiChatWideTypography = \(parent.isChatWideTypography); document.documentElement.dataset.weibeiChatWide = '\(parent.isChatWideTypography)';")
            }
        }

        func syncInteractiveState(forceMarks: Bool) {
            applyReaderLocation()
            applySearch()
            applyFocus()
            applySelectionMarks(ask: true, force: forceMarks)
            applySelectionMarks(ask: false, force: forceMarks)
        }

        func applyReaderLocation() {
            guard isReady, let requestID = parent.readerLocationRequestID,
                  requestID != lastReaderLocationRequestID, let locationID = parent.readerLocationID else { return }
            let index: Int? = locationID == "markdown-preamble" ? -1 : locationID.split(separator: "-").last.flatMap { Int($0) }
            guard let index else {
                lastReaderLocationRequestID = requestID
                return parent.onReaderLocationUnavailable(requestID, lastActiveHeadingIndex)
            }
            let requestedDocID = documentID
            webView?.evaluateJavaScript("window.WeiBeiEditor?.scrollToHeading(\(index))") { [weak self] value, error in
                guard let self, self.documentID == requestedDocID, self.parent.readerLocationRequestID == requestID else { return }
                self.lastReaderLocationRequestID = requestID
                if error == nil, value as? Bool == true { self.parent.onReaderLocationApplied(requestID) }
                else { self.parent.onReaderLocationUnavailable(requestID, self.lastActiveHeadingIndex) }
            }
        }

        private func resetFinalizedRender() {
            finalizedRenderGeneration &+= 1
            pendingFinalizedRenderGeneration = nil
        }

        func setMarkdown(_ text: String) {
            readerWebSearchSession.resetQuery()
            resetFinalizedRender()
            webMarkdown = text
            callEditorStrings("setMarkdown", text)
        }

        func updateTranslation(in view: WKWebView) {
            let ctx = isReady && !parent.isEditable && !parent.hidesHostedDocument ? parent.translationContext : nil
            translation.update(in: view, context: ctx, rootSelector: "#editor .ProseMirror", snapshotImportedHTML: false, onStatus: parent.onTranslationStatus)
        }

        func updateStreamingMarkdown(_ text: String) {
            resetFinalizedRender()
            let previous = webMarkdown
            webMarkdown = text
            if !previous.isEmpty, text.hasPrefix(previous) {
                let suffix = text[previous.endIndex...]
                if !suffix.isEmpty { callEditorStrings("appendStreamingMarkdown", String(suffix)) }
            } else { callEditorStrings("updateStreamingMarkdown", text) }
        }

        func finishStreamingMarkdown(_ text: String) {
            finalizedRenderGeneration &+= 1
            let generation = finalizedRenderGeneration, finalizedDocID = documentID
            (pendingFinalizedRenderGeneration, webMarkdown) = (generation, text)
            webView?.evaluateJavaScript("(() => window.WeiBeiEditor?.finishStreamingMarkdown(\(ReaderWebSearch.json(text))) === true)();") { [weak self] value, error in
                guard let self, generation == self.finalizedRenderGeneration, finalizedDocID == self.documentID else { return }
                if error != nil || value as? Bool != true {
                    self.pendingFinalizedRenderGeneration = nil
                    self.reportRenderFailure()
                }
            }
        }

        func callEditor(_ method: String, _ args: String = "") { evaluate("window.WeiBeiEditor?.\(method)(\(args))") }
        func callEditorStrings(_ method: String, _ args: String...) { callEditor(method, args.map(ReaderWebSearch.json).joined(separator: ", ")) }
        func setEditable(_ editable: Bool) { dispatchSession(.setEditable, payload: NoteEditorEditablePayload(editable: editable)) }
        func setDocumentID(_ id: String) {
            readerWebSearchSession.resetQuery()
            lastActiveHeadingIndex = nil
            callEditorStrings("setDocumentID", id)
        }

        func runPendingCommandIfReady() {
            ingestCommandBinding()
            guard isReady, pendingV2DocumentID == nil, inFlightCommand == nil, let next = queuedCommands.first else { return }
            inFlightCommand = next
            let cmd = next.command
            switch cmd.kind {
            case .selectionCommand:
                dispatchQueued(.executeSelectionCommand, minimumRevision: next.minimumRevision,
                               payload: NoteEditorSelectionCommandPayload(action: cmd.markdown, value: cmd.value), source: next)
            case .reloadDocument:
                webMarkdown = cmd.markdown
                dispatchQueued(.loadDocument, payload: NoteEditorLoadDocumentPayload(markdown: cmd.markdown, initialRevision: next.minimumRevision), source: next)
            case .scrollToHeading:
                guard let index = Int(cmd.markdown) else { return rejectCommand(next, reason: "invalid heading index") }
                dispatchQueued(.scrollToHeading, minimumRevision: next.minimumRevision, payload: NoteEditorScrollPayload(index: index), source: next)
            case .replaceSelection, .applyAgentPatch, .insertMarkdown:
                let type: NoteEditorCommandType = cmd.kind == .replaceSelection ? .replaceSelection
                    : cmd.kind == .applyAgentPatch ? .applyMarkdownFragment : .insertStructuredBlock
                dispatchQueued(type, minimumRevision: next.minimumRevision, payload: NoteEditorMarkdownPayload(markdown: cmd.markdown), source: next)
            }
        }

        private func ingestCommandBinding() {
            guard let pending = parent.command, pending.id != lastCommandID,
                  !queuedCommands.contains(where: { $0.command.id == pending.id }),
                  let session = parent.editingSession else { return }
            if pending.kind == .scrollToHeading, let target = pending.value, target != session.documentID { return }
            let source = InFlightCommand(command: pending, documentID: session.documentID,
                                         documentGeneration: session.documentGeneration, minimumRevision: session.currentRevision)
            if let tail = queuedCommands.last, tail.command.id != inFlightCommand?.command.id,
               tail.command.kind == pending.kind, pending.kind == .reloadDocument || pending.kind == .scrollToHeading {
                queuedCommands[queuedCommands.count - 1] = source
            } else { queuedCommands.append(source) }
            if pending.kind.isContentCommand { parent.onContentCommandPending(source.documentID, pending) }
            let ingestedID = pending.id
            DispatchQueue.main.async { if self.parent.command?.id == ingestedID { self.parent.command = nil } }
        }

        private func dispatchQueued<Payload: Codable>(_ type: NoteEditorCommandType, minimumRevision: UInt64? = nil, payload: Payload, source: InFlightCommand) {
            let envelope = NoteEditorCommandEnvelope(commandID: source.command.id.uuidString, documentID: source.documentID,
                                                     documentGeneration: source.documentGeneration, minimumRevision: minimumRevision, type: type, payload: payload)
            guard let json = encodeEnvelope(envelope), let webView else { return rejectCommand(source, reason: "bridge unavailable") }
            webView.evaluateJavaScript("window.WeiBeiEditor?.dispatchCommand(\(json))") { [weak self] result, error in
                guard let self, self.inFlightCommand?.command.id == source.command.id else { return }
                if let error {
                    Self.bridgeLogger.error("editor command evaluation failed: \(error.localizedDescription, privacy: .private)")
                    self.rejectCommand(source, reason: "javascript evaluation failed")
                } else if result as? Bool != true {
                    Self.bridgeLogger.error("editor command was not accepted by the web bridge")
                    self.rejectCommand(source, reason: "command was not accepted")
                }
            }
        }

        private func finishCommand(_ commandID: String, documentID: String, documentGeneration: UInt64, rejectionReason: String?) {
            guard let id = UUID(uuidString: commandID), let inFlight = inFlightCommand,
                  id == inFlight.command.id, documentID == inFlight.documentID,
                  documentGeneration == inFlight.documentGeneration, queuedCommands.first?.command.id == id else { return }
            let source = queuedCommands.removeFirst()
            inFlightCommand = nil
            if let rejectionReason {
                Self.bridgeLogger.error("editor command rejected: \(rejectionReason, privacy: .private)")
                if parent.command?.id == source.command.id { parent.command = nil }
                parent.onCommandRejected(source.documentID, source.command)
            } else {
                lastCommandID = source.command.id
                if source.command.kind.isContentCommand { parent.onContentCommandApplied(source.documentID, source.command) }
            }
            runPendingCommandIfReady()
        }

        func rejectUnconfirmedContentCommands() {
            ingestCommandBinding()
            let abandoned = queuedCommands
            (queuedCommands, inFlightCommand) = ([], nil)
            if let bound = parent.command, bound.id == lastCommandID || abandoned.contains(where: { $0.command.id == bound.id }) { parent.command = nil }
            for source in abandoned where source.command.kind.isContentCommand { parent.onCommandRejected(source.documentID, source.command) }
        }

        private func rejectCommand(_ source: InFlightCommand, reason: String) {
            guard inFlightCommand?.command.id == source.command.id else { return }
            finishCommand(source.command.id.uuidString, documentID: source.documentID, documentGeneration: source.documentGeneration, rejectionReason: reason)
        }

        private func evaluate(_ script: String) {
            webView?.evaluateJavaScript(script) { _, error in
                if let error { Self.bridgeLogger.warning("editor script failed: \(error.localizedDescription) script: \(script.prefix(160), privacy: .public)") }
            }
        }

        func applySearch() {
            if !parent.isEditable, let onReaderSearchResults = parent.onReaderSearchResults {
                guard let webView, isReady else { return }
                func bridge(_ p: RichMarkdownEditorView) -> ReaderSearchBridge {
                    ReaderSearchBridge(query: p.searchQuery, navigationRequest: p.readerSearchNavigationRequest,
                                       requestedIndex: p.readerSearchRequestedIndex, sessionID: p.readerSearchSessionID,
                                       returnRequest: p.readerSearchReturnRequest, onResults: p.onReaderSearchResults ?? onReaderSearchResults)
                }
                return readerWebSearchSession.apply(bridge(parent), root: ".ProseMirror", in: webView) { [weak self] in
                    self.map { bridge($0.parent) } ?? ReaderSearchBridge()
                }
            }
            let query = ReaderSearch.cleaned(parent.searchQuery)
            guard query != lastAppliedSearchQuery || parent.searchRequest != lastAppliedSearchRequest else { return }
            let cfg = WKFindConfiguration()
            cfg.backwards = query == lastAppliedSearchQuery && parent.searchRequest < lastAppliedSearchRequest
            let restoreFocus = query.isEmpty && parent.isFocused && parent.focusRequest != lastAppliedFocusRequest
            (lastAppliedSearchQuery, lastAppliedSearchRequest) = (query, parent.searchRequest)
            if !query.isEmpty { parent.onSelectionChange("", nil) }
            webView?.evaluateJavaScript("window.weiBeiSuppressSelectionReport = \(!query.isEmpty);") { [weak self] _, _ in
                self?.webView?.find(query, configuration: cfg) { [weak self] result in
                    guard let self else { return }
                    if restoreFocus && self.parent.searchQuery.isEmpty {
                        self.lastAppliedFocusRequest = -1
                        self.applyFocus()
                    }
                    if !query.isEmpty { self.parent.onSearchResult(query, result.matchFound) }
                }
            }
        }

        func applyFocus() {
            guard isReady, parent.isFocused, parent.focusRequest != lastAppliedFocusRequest,
                  let webView, webView.window != nil, !webView.isHidden else { return }
#if targetEnvironment(macCatalyst)
            guard webView.becomeFirstResponder() else { return }
#else
            guard webView.window?.makeFirstResponder(webView) == true else { return }
#endif
            lastAppliedFocusRequest = parent.focusRequest
            if parent.editingSession != nil { dispatchSession(.focus, payload: NoteEditorEmptyPayload()) }
            else { evaluate("document.querySelector('.ProseMirror')?.focus()") }
        }

        func applySelectionMarks(ask: Bool, force: Bool = false) {
            guard isReady, !parent.isEditable else { return }
            let marks = ask ? parent.selectionAskMarks : parent.selectionRemarkMarks
            guard force || marks != (ask ? lastAppliedSelectionAskMarks : lastAppliedSelectionRemarkMarks) else { return }
            if ask { lastAppliedSelectionAskMarks = marks } else { lastAppliedSelectionRemarkMarks = marks }
            let target = ask ? "WeiBeiSelectionAskMarks" : "WeiBeiSelectionRemarkMarks"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                if let self, self.isReady, !self.parent.isEditable { self.evaluate("window.\(target)?.apply(\(marks));") }
            }
        }

        private var pendingImagePaste: Task<Void, Never>?

        func pasteImageFromClipboard() -> Bool {
            guard parent.isEditable, parent.editingSession != nil else { return false }
#if targetEnvironment(macCatalyst)
            let board = UIPasteboard.general
            guard !board.hasStrings, !board.types.contains(UTType.html.identifier),
                  let type = board.types.first(where: { UTType($0)?.conforms(to: .image) == true }),
                  let bytes = board.data(forPasteboardType: type) else { return false }
#else
            let board = NSPasteboard.general
            guard board.string(forType: .string) == nil, board.types?.contains(.html) != true,
                  let type = board.types?.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true }),
                  let bytes = board.data(forType: type) else { return false }
#endif
            enqueueImagePaste { directory, base in
                try MarkdownAttachmentStore.saveClipboardImage(bytes, attachmentDirectory: directory, markdownBaseURLString: base)
            }
            return true
        }

        private func enqueueImagePaste(requestID: String? = nil,
                                       save: @escaping @Sendable (URL, String) throws -> MarkdownAttachment) {
            let session = parent.editingSession, generation = session?.documentGeneration, id = documentID
            let previous = pendingImagePaste
            pendingImagePaste = Task { @MainActor [weak self] in
                await previous?.value
                guard let self, self.documentID == id, self.parent.editingSession === session,
                      session?.documentGeneration == generation,
                      let result = await self.saveImageForCurrentNote(save) else { return }
                if let requestID {
                    self.resolveAttachmentResult(result, requestID: requestID, resolve: "resolveAttachment", reject: "rejectAttachment")
                } else if let session {
                    switch result {
                    case .success(let a):
                        self.dispatchSession(.insertStructuredBlock, minimumRevision: session.currentRevision,
                                             payload: NoteEditorMarkdownPayload(markdown: MarkdownAttachmentStore.markdownImage(for: a)))
                    case .failure(let err): self.callEditorStrings("notifyImageFailure", err.localizedDescription)
                    }
                }
            }
        }

        // Moving a note can change its folder without changing its editor session.
        // Only insert a relative link returned for the folder that still owns the note.
        @MainActor
        func saveImageForCurrentNote(_ save: @escaping @Sendable (URL, String) throws -> MarkdownAttachment) async -> Result<MarkdownAttachment, Error>? {
            let id = documentID, session = parent.editingSession, generation = session?.documentGeneration
            while parent.isEditable && !Task.isCancelled {
                let directory = parent.attachmentDirectory, base = markdownBaseURLString
                guard let directory else {
                    let message = parent.interfaceLanguage.text("图片无法写入本地附件目录", "Image could not be written to the local attachments folder")
                    return .failure(MarkdownAttachmentStore.attachmentError(code: 9, message: message))
                }
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try save(directory, base) }
                }.value
                guard documentID == id, parent.editingSession === session, session?.documentGeneration == generation,
                      parent.isEditable, !Task.isCancelled else { return nil }
                if directory == parent.attachmentDirectory && base == markdownBaseURLString { return result }
            }
            return nil
        }

        private func resolveAttachmentResult(_ result: Result<MarkdownAttachment, Error>, requestID: String, resolve: String, reject: String, fallback: String? = nil) {
            switch result {
            case let .success(a): callEditorStrings(resolve, requestID, a.src, a.alt)
            case let .failure(err):
                let msg = err.localizedDescription
                callEditorStrings(reject, requestID, msg.isEmpty ? (fallback ?? msg) : msg)
            }
        }

        private func presentImagePicker(requestID: String, documentID requestedDocID: String) {
            guard let window = webView?.window else {
                return callEditorStrings("rejectImagePicker", requestID, parent.interfaceLanguage.text("无法打开图片选择器", "Image picker could not be opened"))
            }
            let types: [UTType] = [.png, .jpeg, .gif, .webP, .tiff, .heic]
#if targetEnvironment(macCatalyst)
            Task { [weak self] in
                guard let self else { return }
                let urls = await WorkspaceFileDialog.pick(title: parent.interfaceLanguage.text("插入图片", "Insert Image"), types: types, multiple: false)
                self.completeImagePicker(url: urls.first, requestID: requestID, documentID: requestedDocID)
            }
#else
            let panel = NSOpenPanel()
            (panel.title, panel.prompt, panel.allowedContentTypes) = (parent.interfaceLanguage.text("插入图片", "Insert Image"), parent.interfaceLanguage.text("插入", "Insert"), types)
            (panel.allowsMultipleSelection, panel.canChooseDirectories, panel.canChooseFiles) = (false, false, true)
            panel.beginSheetModal(for: window) { [weak self] response in
                self?.completeImagePicker(url: response == .OK ? panel.url : nil, requestID: requestID, documentID: requestedDocID)
            }
#endif
        }

        private func completeImagePicker(url: URL?, requestID: String, documentID requestedDocID: String) {
            guard documentID == requestedDocID else { return callEditorStrings("discardImagePicker", requestID) }
            guard let fileURL = url else { return callEditorStrings("cancelImagePicker", requestID) }
            let scoped = fileURL.startAccessingSecurityScopedResource()
            let fallback = parent.interfaceLanguage.text("图片读取或写入失败，请检查文件与附件目录权限", "Image could not be read or saved. Check the file and attachments folder permissions.")
            Task { @MainActor [weak self] in
                defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
                guard let self, self.documentID == requestedDocID else { return }
                let result = await self.saveImageForCurrentNote { dir, base in
                    let data = try CourseProjectFileWorker.readBoundedRegularFile(at: fileURL, maximumByteCount: MarkdownAttachmentStore.saveMaximumImageByteCount)
                    return try MarkdownAttachmentStore.save(
                        data: data, originalName: fileURL.lastPathComponent, mime: MarkdownAttachmentStore.mimeType(forFileExtension: fileURL.pathExtension),
                        attachmentDirectory: dir, markdownBaseURLString: base
                    )
                }
                guard let result else { return self.callEditorStrings("discardImagePicker", requestID) }
                self.resolveAttachmentResult(result, requestID: requestID, resolve: "resolveImagePicker", reject: "rejectImagePicker", fallback: fallback)
            }
        }

        private func anchor(from rect: [String: Any]?) -> SelectionPopoverAnchor? { SelectionAnchorContentPoint.fromWebPayload(rect, in: webView) }
    }
}
