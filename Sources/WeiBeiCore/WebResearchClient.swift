import Darwin
import Foundation
import SwiftSoup

public enum WeiBeiWebResearchError: String, LocalizedError, Equatable, Sendable {
    case invalidURL = "网页地址无效。"
    case insecureURL = "网页读取只接受 HTTPS 地址。"
    case privateAddress = "网页读取不能访问本机、局域网或保留网络地址。"
    case unavailable = "网页暂时无法读取。"
    case unsupportedContent = "这个地址返回的不是可读取网页。"
    case responseTooLarge = "网页过大，继续解析可能耗尽内存。请在浏览器打开，或下载后导入资料库。"
    case emptyContent = "网页没有可读取的正文。"
    public var errorDescription: String? { rawValue }
}

public enum WeiBeiWebResearchURLPolicy {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let bracketSet = CharacterSet(charactersIn: "[]")
    private static let blockedIPv4Ranges: [ClosedRange<UInt32>] = [
        0x6440_0000...0x647F_FFFF, 0xA9FE_0000...0xA9FE_FFFF, 0xAC10_0000...0xAC1F_FFFF,
        0xC000_0000...0xC000_00FF, 0xC0A8_0000...0xC0A8_FFFF, 0xC612_0000...0xC613_FFFF,
    ]
    private static let blockedIPv4Prefixes: Set<UInt32> = [0xC000_02, 0xC058_63, 0xC633_64, 0xCB00_71]

    public static func isAvailableInCurrentRun(_ url: String, in userQuestion: String, currentRunSourceURLs: [String]) -> Bool {
        guard let requested = canonicalSourceURL(url) else { return false }
        return isExplicitlyProvided(url, in: userQuestion) || currentRunSourceURLs.contains { canonicalSourceURL($0) == requested }
    }
    public static func isExplicitlyProvided(_ url: String, in userQuestion: String) -> Bool {
        guard let requested = canonicalSourceURL(url), let detector = linkDetector else { return false }
        return detector.matches(in: userQuestion, range: NSRange(userQuestion.startIndex..., in: userQuestion)).contains { match in
            guard match.resultType == .link, let range = Range(match.range, in: userQuestion) else { return false }
            let detected = String(userQuestion[range])
            let trimmed = range.lowerBound > userQuestion.startIndex
                ? ["[": "]", "`": "`"][userQuestion[userQuestion.index(before: range.lowerBound)]].flatMap { detected.firstIndex(of: $0) }.map { String(detected[..<$0]) }
                : nil
            return canonicalSourceURL(detected) == requested || trimmed.flatMap(canonicalSourceURL) == requested
        }
    }
    public static func validatedPublicHTTPSURL(_ rawValue: String) throws -> URL {
        guard let (components, host) = parsedHTTPSComponents(rawValue), let url = components.url else {
            throw URLComponents(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() == "http"
                ? WeiBeiWebResearchError.insecureURL : .invalidURL
        }
        guard resolvedAddressesArePublic(host) else { throw WeiBeiWebResearchError.privateAddress }
        return url
    }
    fileprivate static func canonicalSourceURL(_ rawValue: String) -> String? {
        guard var (components, _) = parsedHTTPSComponents(rawValue) else { return nil }
        if components.port == 443 { components.port = nil }
        if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
        else if components.percentEncodedPath.count > 1, components.percentEncodedPath.hasSuffix("/"),
                !components.percentEncodedPath.dropLast().hasSuffix("/") { components.percentEncodedPath.removeLast() }
        return components.url?.absoluteString
    }
    private static func parsedHTTPSComponents(_ rawValue: String) -> (URLComponents, String)? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed), components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty, components.user == nil, components.password == nil else { return nil }
        (components.scheme, components.host, components.fragment) = ("https", host, nil)
        return (components, host)
    }
    private static func resolvedAddressesArePublic(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: bracketSet).lowercased()
        guard normalized != "localhost", !normalized.hasSuffix(".localhost"), !normalized.hasSuffix(".local") else { return false }
        var hints = addrinfo(), head: UnsafeMutablePointer<addrinfo>?
        (hints.ai_flags, hints.ai_family, hints.ai_socktype, hints.ai_protocol) = (AI_ADDRCONFIG, AF_UNSPEC, SOCK_STREAM, IPPROTO_TCP)
        guard getaddrinfo(normalized, "443", &hints, &head) == 0, let first = head else { return false }
        defer { freeaddrinfo(first) }
        var found = false
        for current in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let addr = current.pointee.ai_addr else { continue }
            switch Int32(addr.pointee.sa_family) {
            case AF_INET:
                found = true
                guard ipv4IsPublic(UInt32(bigEndian: UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr)) else { return false }
            case AF_INET6:
                found = true
                var addr6 = UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                guard ipv6IsPublic(withUnsafeBytes(of: &addr6, Array.init)) else { return false }
            default: break
            }
        }
        return found
    }
    private static func ipv4IsPublic(_ v: UInt32) -> Bool {
        let first = v >> 24
        return first != 0 && first != 10 && first != 127 && first < 224 && !blockedIPv4Ranges.contains { $0.contains(v) } && !blockedIPv4Prefixes.contains(v >> 8)
    }
    private static func ipv6IsPublic(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        if b.prefix(10).allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF { return ipv4IsPublic(b[12...15].reduce(0) { ($0 << 8) | UInt32($1) }) }
        return (b[0] & 0xE0) == 0x20 && !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0D && b[3] == 0xB8)
    }
}

public enum WeiBeiWebResearchClient {
    fileprivate static let advisoryResponseBytes = 1_000_000
    fileprivate static let maximumResponseBytes = max(advisoryResponseBytes, Int(min(128 * 1_024 * 1_024, ProcessInfo.processInfo.physicalMemory / 16)))
    private static let ignoredHTMLTags: Set<String> = ["script", "style", "noscript", "svg"]
    private static let breakHTMLTags: Set<String> = ["br", "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6"]

    public static func open(_ rawURL: String, cursor: Int = 0, maximumCharacters: Int) async throws -> StudyAgentWebPage {
        try await open(rawURL, cursor: cursor, maximumCharacters: maximumCharacters, configuration: .ephemeral)
    }
    static func open(_ rawURL: String, cursor: Int = 0, maximumCharacters: Int, configuration: URLSessionConfiguration) async throws -> StudyAgentWebPage {
        let url = try WeiBeiWebResearchURLPolicy.validatedPublicHTTPSURL(rawURL)
        (configuration.urlCache, configuration.urlCredentialStorage, configuration.httpCookieStorage, configuration.httpShouldSetCookies) = (nil, nil, nil, false)
        (configuration.requestCachePolicy, configuration.timeoutIntervalForRequest, configuration.timeoutIntervalForResource) = (.reloadIgnoringLocalAndRemoteCacheData, 15, 20)
        configuration.httpAdditionalHeaders = ["Accept": "text/html,application/xhtml+xml,text/plain;q=0.9", "User-Agent": "WeiBei/1 Web Reader"]
        let delegate = WebResearchSessionDelegate(initialURL: url), session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let task = session.dataTask(with: request)
        let (data, http, finalURL) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { delegate.start(task: task, continuation: $0) }
        } onCancel: { delegate.cancel(task: task) }
        let encodings: [String.Encoding] = http.textEncodingName?.lowercased() == "iso-8859-1" ? [.isoLatin1, .utf8] : [.utf8, .isoLatin1]
        guard let decoded = encodings.lazy.compactMap({ String(data: data, encoding: $0) }).first else { throw WeiBeiWebResearchError.unsupportedContent }
        let isPlain = http.mimeType?.lowercased() == "text/plain", doc = isPlain ? nil : (try? SwiftSoup.parseHTML(decoded))
        let cleaned = normalizedText(isPlain ? decoded : (doc.map(visibleText(from:)) ?? decoded))
        guard !cleaned.isEmpty else { throw WeiBeiWebResearchError.emptyContent }
        let start = min(max(cursor, 0), cleaned.count), text = String(cleaned.dropFirst(start).prefix(min(max(maximumCharacters, 1_000), 20_000)))
        let parsedTitle = (try? doc?.title()).map(normalizedText) ?? ""
        return StudyAgentWebPage(
            url: finalURL.absoluteString, title: String((parsedTitle.isEmpty ? (finalURL.host ?? finalURL.absoluteString) : parsedTitle).prefix(300)),
            text: text, isTruncated: start + text.count < cleaned.count, links: doc.map { linkedHTTPSURLs(in: $0, relativeTo: finalURL) } ?? []
        )
    }
    static func linkedHTTPSURLs(in html: String, relativeTo pageURL: URL) -> [String] {
        (try? SwiftSoup.parseHTML(html)).map { linkedHTTPSURLs(in: $0, relativeTo: pageURL) } ?? []
    }
    private static func linkedHTTPSURLs(in doc: SwiftSoup.Document, relativeTo pageURL: URL) -> [String] {
        var links: [String] = [], seen = Set<String>()
        for anchor in (try? doc.select("a[href]").array()) ?? [] where links.count < 64 {
            guard let href = try? anchor.attr("href"), let resolved = URL(string: href, relativeTo: pageURL)?.absoluteURL,
                  let source = WeiBeiWebResearchURLPolicy.canonicalSourceURL(resolved.absoluteString), seen.insert(source).inserted else { continue }
            links.append(source)
        }
        return links
    }
    private static func visibleText(from doc: SwiftSoup.Document) -> String {
        var output = "", stack: [SwiftSoup.Node?] = [doc.body() ?? doc]
        while let step = stack.popLast() {
            switch step {
            case nil: output.append("\n")
            case let text as SwiftSoup.TextNode: output.append(text.getWholeText())
            case let el as SwiftSoup.Element:
                let tag = el.tagName().lowercased()
                if ignoredHTMLTags.contains(tag) { continue }
                if tag == "br" { output.append("\n") } else {
                    if breakHTMLTags.contains(tag) { stack.append(nil) }
                    stack.append(contentsOf: el.getChildNodes().reversed().map(Optional.some))
                }
            default: break
            }
        }
        return output
    }
    private static func normalizedText(_ value: String) -> String {
        value.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

private final class WebResearchSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Payload = (Data, HTTPURLResponse, URL)
    private let lock = NSLock()
    private var visitedURLs: Set<String>
    private var continuation: CheckedContinuation<Payload, Error>?, response: (http: HTTPURLResponse, url: URL)?, failure: WeiBeiWebResearchError?
    private var buffer = Data(), wasCancelled = false, loggedLarge = false
    init(initialURL: URL) { visitedURLs = [initialURL.absoluteString] }

    func start(task: URLSessionDataTask, continuation: CheckedContinuation<Payload, Error>) {
        let cancelled = lock.withLock {
            if !wasCancelled { self.continuation = continuation }
            return wasCancelled
        }
        if cancelled { continuation.resume(throwing: CancellationError()) } else { task.resume() }
    }
    func cancel(task: URLSessionDataTask) {
        lock.withLock { wasCancelled = true }
        task.cancel()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let rawURL = request.url?.absoluteString, let validated = try? WeiBeiWebResearchURLPolicy.validatedPublicHTTPSURL(rawURL),
              lock.withLock({ visitedURLs.insert(validated.absoluteString).inserted }) else { return completionHandler(nil) }
        var sanitized = request
        sanitized.url = validated
        for header in ["Authorization", "Cookie", "Referer"] { sanitized.setValue(nil, forHTTPHeaderField: header) }
        completionHandler(sanitized)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        func reject(_ error: WeiBeiWebResearchError) {
            lock.withLock { failure = failure ?? error }
            completionHandler(.cancel)
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), let finalRaw = http.url?.absoluteString else { return reject(.unavailable) }
        do {
            let validated = try WeiBeiWebResearchURLPolicy.validatedPublicHTTPSURL(finalRaw)
            guard ["text/html", "application/xhtml+xml", "text/plain"].contains(http.mimeType?.lowercased() ?? "") else { return reject(.unsupportedContent) }
            lock.withLock {
                self.response = (http, validated)
                buffer.reserveCapacity(min(max(Int(http.expectedContentLength), 0), WeiBeiWebResearchClient.advisoryResponseBytes))
            }
            completionHandler(.allow)
        } catch { reject((error as? WeiBeiWebResearchError) ?? .unavailable) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let (exceeded, log): (Bool, Bool) = lock.withLock {
            guard buffer.count + data.count <= WeiBeiWebResearchClient.maximumResponseBytes else {
                failure = .responseTooLarge
                return (true, false)
            }
            buffer.append(data)
            let shouldLog = !loggedLarge && buffer.count > WeiBeiWebResearchClient.advisoryResponseBytes
            loggedLarge = loggedLarge || shouldLog
            return (false, shouldLog)
        }
        if log { WeiBeiLog.workspace.info("code=large_web_response read_continued") }
        if exceeded { dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, result): (CheckedContinuation<Payload, Error>?, Result<Payload, Error>) = lock.withLock {
            defer { continuation = nil }
            if wasCancelled { return (continuation, .failure(CancellationError())) }
            if let failure { return (continuation, .failure(failure)) }
            if error == nil, let res = response { return (continuation, .success((buffer, res.http, res.url))) }
            return (continuation, .failure(WeiBeiWebResearchError.unavailable))
        }
        cont?.resume(with: result)
    }
}
