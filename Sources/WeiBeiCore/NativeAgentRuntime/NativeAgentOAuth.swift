import CryptoKit
import Darwin
import Foundation

/// ChatGPT / openai-codex OAuth (`auth.openai.com`, PKCE S256, localhost callback, refresh + revoke).
public enum NativeOpenAIOAuth {
    public static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann", issuer = "https://auth.openai.com", originator = "weibei"
    public static let preferredPort: UInt16 = 1455, fallbackPort: UInt16 = 1457
    public static let scope = "openid profile email offline_access api.connectors.read api.connectors.invoke"
    public struct PKCE: Equatable, Sendable { public var verifier, challenge: String }

    public static func makePKCE(entropy: Data? = nil) -> PKCE {
        let verifier = entropy.flatMap { $0.count >= 32 ? base64URL($0) : nil } ?? randomBase64URL(64)
        return .init(verifier: verifier, challenge: base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))))
    }

    public static func authorizeURL(redirectURI: String, pkce: PKCE, state: String, issuer: String = issuer, clientID: String = clientID) -> URL {
        queryURL("\(issuer)/oauth/authorize", [("response_type", "code"), ("client_id", clientID), ("redirect_uri", redirectURI), ("scope", scope), ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"), ("id_token_add_organizations", "true"), ("codex_cli_simplified_flow", "true"), ("state", state), ("originator", originator)])
    }

    public static func accountID(fromJWT jwt: String) -> String? {
        jwtPayload(jwt).flatMap { (($0["chatgpt_account_id"] as? String) ?? ($0["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_account_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    }

    public static func expiresAt(fromJWT jwt: String, fallbackSeconds: TimeInterval = 3600) -> Date {
        (jwtPayload(jwt)?["exp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date().addingTimeInterval(fallbackSeconds)
    }

    public static func exchangeCode(code: String, redirectURI: String, pkce: PKCE, session: URLSession = .shared) async throws -> NativeAgentCredentialRecord {
        try record(fromTokenJSON: try await post("token", form: [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI), ("client_id", clientID), ("code_verifier", pkce.verifier)], timeout: 60, session: session))
    }

    public static func refresh(_ record: NativeAgentCredentialRecord, session: URLSession = .shared) async throws -> NativeAgentCredentialRecord {
        guard let rt = record.refreshToken, !rt.isEmpty else { throw NativeLLMFailure(code: "unauthorized", status: 401, message: "missing refresh token") }
        var next = try recordFromTokenJSON(try await post("token", json: ["client_id": clientID, "grant_type": "refresh_token", "refresh_token": rt], session: session), provider: record.provider)
        (next.refreshToken, next.accountID) = (next.refreshToken ?? rt, next.accountID ?? record.accountID)
        return next
    }

    public static func ensureFreshAccessToken(in store: NativeAgentCredentialStore = (try? NativeAgentCredentialStore.defaultStore()) ?? NativeAgentCredentialStore(fileURL: FileManager.default.temporaryDirectory), provider: String = AgentProviderID.openaiCodex.rawValue, now: Date = Date(), session: URLSession = .shared) async throws -> NativeAgentCredentialRecord {
        guard var record = try store.load()[provider], let token = record.accessToken, !token.isEmpty else { throw NativeLLMFailure(code: "unauthorized", status: 401, message: "ChatGPT subscription is not signed in") }
        if let expires = record.expiresAt, expires.timeIntervalSince(now) > 120 { return record }
        record = try await refresh(record, session: session)
        try store.upsert(record)
        return record
    }

    public static func logout(from store: NativeAgentCredentialStore, provider: String = AgentProviderID.openaiCodex.rawValue, session: URLSession = NativeOpenAIOAuth.shortTimeoutSession) async throws {
        if let r = try store.load()[provider], let token = r.refreshToken ?? r.accessToken { _ = try? await post("revoke", form: [("token", token), ("client_id", clientID)], session: session) }
        try store.remove(provider: provider)
        try store.scrubBackup(provider: provider)
    }

    public static func leftoverCredentialExists(in store: NativeAgentCredentialStore, provider: String = AgentProviderID.openaiCodex.rawValue) throws -> Bool {
        if try store.load()[provider] != nil { return true }
        let backup = store.fileURL.appendingPathExtension("bak")
        return FileManager.default.fileExists(atPath: backup.path) && (((try? JSONDecoder().decode([String: NativeAgentCredentialRecord].self, from: Data(contentsOf: backup))).map { $0[provider] != nil }) ?? true)
    }

    public static func loginWithBrowser(store: NativeAgentCredentialStore, language: WeiBeiInterfaceLanguage, openURL: @MainActor (URL) -> Void, session: URLSession = .shared) async throws -> NativeAgentCredentialRecord {
        let pkce = makePKCE(), state = randomBase64URL(32)
        CallbackWaiter.releasePreviousResultPage()
        let waiter = CallbackWaiter(expectedState: state, page: try OAuthResultPage(language: language))
        guard (try? waiter.listen(port: preferredPort)) != nil || (try? waiter.listen(port: fallbackPort)) != nil else { throw NativeLLMFailure(code: "oauth_port", message: "localhost callback ports 1455/1457 are busy") }
        let redirectURI = "http://localhost:\(waiter.boundPort)/auth/callback", url = authorizeURL(redirectURI: redirectURI, pkce: pkce, state: state)
        return try await waiter.runLogin(store: store) {
            await openURL(url)
            let code = try await waiter.waitForCode()
            try Task.checkCancellation()
            return try await exchangeCode(code: code, redirectURI: redirectURI, pkce: pkce, session: session)
        }
    }

    public static var shortTimeoutSession: URLSession {
        let c = URLSessionConfiguration.ephemeral
        (c.timeoutIntervalForRequest, c.timeoutIntervalForResource) = (2, 2)
        return URLSession(configuration: c)
    }
    public static func parseCallbackCode(fromHTTP request: String, expectedState: String) -> String? { CallbackWaiter(expectedState: expectedState).parseCode(fromHTTP: request) }
    public static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    public static func urlEncode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: ":/?#[]@!$&'()*+,;="))) ?? value }
    static func record(fromTokenJSON data: Data) throws -> NativeAgentCredentialRecord { try recordFromTokenJSON(data, provider: AgentProviderID.openaiCodex.rawValue) }
    static func formEncoded(_ pairs: [(String, String)]) -> Data { Data(pairs.map { "\(urlEncode($0.0))=\(urlEncode($0.1))" }.joined(separator: "&").utf8) }
    private static func randomBase64URL(_ count: Int) -> String { base64URL(Data((0..<count).map { _ in UInt8.random(in: 0...255) })) }
    static func queryURL(_ base: String, _ items: [(String, String)]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = items.map { .init(name: $0.0, value: $0.1) }
        return c.url!
    }

    static func postData(_ url: String, contentType: String, timeout: TimeInterval? = nil, headers: [String: String] = [:], body: Data, session: URLSession) async throws -> (Data, URLResponse) {
        var req = URLRequest(url: URL(string: url)!)
        (req.httpMethod, req.httpBody) = ("POST", body)
        if let timeout { req.timeoutInterval = timeout }
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        return try await session.data(for: req)
    }

    private static func post(_ path: String, form: [(String, String)]? = nil, json: [String: Any]? = nil, timeout: TimeInterval? = nil, session: URLSession) async throws -> Data {
        let (type, body) = try json.map { ("application/json", try JSONSerialization.data(withJSONObject: $0)) } ?? ("application/x-www-form-urlencoded", formEncoded(form ?? []))
        let (data, response) = try await postData("\(issuer)/oauth/\(path)", contentType: type, timeout: timeout, body: body, session: session)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NativeLLMFailure(code: http.statusCode == 401 ? "unauthorized" : "server_error", status: http.statusCode, message: "OAuth HTTP \(http.statusCode) \(String((String(data: data, encoding: .utf8) ?? "").prefix(400)))")
        }
        return data
    }

    private static func jwtPayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        let p = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: p + String(repeating: "=", count: (4 - p.count % 4) % 4)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func recordFromTokenJSON(_ data: Data, provider: String) throws -> NativeAgentCredentialRecord {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let access = obj["access_token"] as? String, !access.isEmpty else {
            throw NativeLLMFailure(code: "unauthorized", message: "token endpoint did not return access_token")
        }
        let idToken = obj["id_token"] as? String, expiresIn = (obj["expires_in"] as? Int).map(TimeInterval.init) ?? (obj["expires_in"] as? Double)
        return .init(provider: provider, accessToken: access, refreshToken: obj["refresh_token"] as? String, expiresAt: expiresIn.map { Date().addingTimeInterval($0) } ?? idToken.map { expiresAt(fromJWT: $0) }, accountID: idToken.flatMap(accountID(fromJWT:)))
    }
}

enum OAuthPageState: String, CaseIterable { case working, success, cancelled, invalid, expired, failed, saveFailed, disconnected, slow }

struct OAuthResultPage {
    let language: WeiBeiInterfaceLanguage
    let providerName, template, font: String
    let images: [String: String]

    init(language: WeiBeiInterfaceLanguage, provider: AgentProviderID = .openaiCodex) throws {
        (self.language, providerName) = (language, provider == .openaiCodex ? "ChatGPT" : provider.label(language: language))
        let root = try AgentResources.bundled().rootURL.appendingPathComponent("oauth")
        func asset(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name)) }
        (template, font) = (String(decoding: try asset("page.html"), as: UTF8.self), try asset("WeiBeiStele.ttf").base64EncodedString())
        images = try Dictionary(uniqueKeysWithValues: ["working", "success", "problem", "cancelled"].map { ($0, "data:image/webp;base64," + (try asset("\($0).webp")).base64EncodedString()) })
    }

    func copy(_ state: OAuthPageState) -> [String: String] {
        let t = language.text
        let row: (String, String, String, String) = switch state {
        case .working, .slow: (t("授权已到，稍等片刻。", "One moment. Almost there."), t("Webi 正在等登录结果。魏碑正在完成验证并保存登录信息。", "Webi is waiting with you while WeiBei verifies and saves your sign-in."), t("正在完成登录", "FINISHING SIGN-IN"), "working")
        case .success: (t("接好了，回魏碑吧。", "All set. Back to WeiBei."), t("\(providerName) 已连接，登录信息已保存。Webi 和小朱在魏碑等你。", "\(providerName) is connected and your sign-in is saved. Webi and Little Zhu will see you in WeiBei."), t("登录成功", "SIGNED IN"), "success")
        case .cancelled: (t("这次先不连，也没关系。", "No rush. Maybe later."), t("本次登录已取消。想继续时，可以在魏碑里重新发起登录。", "This sign-in was cancelled. You can start again from WeiBei whenever you are ready."), t("已取消登录", "SIGN-IN CANCELLED"), "cancelled")
        case .invalid: (t("这份授权，对不上。", "This authorization does not match."), t("这个页面不属于当前登录，或授权内容不完整。请回到魏碑，从当前登录入口继续。", "This page does not match the current sign-in, or its authorization is incomplete. Return to the current sign-in in WeiBei."), t("授权未通过校验", "AUTHORIZATION NOT VERIFIED"), "problem")
        case .expired: (t("等得有点久，重新来吧。", "Time to start again."), t("这次登录已超时。请返回魏碑重新登录，不要重复使用旧的授权页面。", "This sign-in has timed out. Start again from WeiBei rather than reusing this authorization page."), t("登录已过期", "SIGN-IN EXPIRED"), "problem")
        case .failed: (t("还差一步，没连上。", "Not connected just yet."), t("魏碑未能完成 \(providerName) 验证。请返回应用查看错误，检查网络后重新登录。", "WeiBei could not complete \(providerName) verification. Check the error in the app and your connection, then sign in again."), t("登录未完成", "SIGN-IN INCOMPLETE"), "problem")
        case .saveFailed: (t("验证到了，没能存好。", "Verified, but not saved."), t("登录信息未能保存，暂时不能确认连接成功。请回到魏碑查看错误并重试。", "Your sign-in could not be saved, so the connection is not confirmed. Return to WeiBei to check the error and try again."), t("保存登录信息失败", "SIGN-IN NOT SAVED"), "problem")
        case .disconnected: (t("结果要回魏碑看一下。", "Check the result in WeiBei."), t("此页面已无法取得应用状态，不能确认登录是否完成。请返回魏碑查看；如已退出应用，请重新打开。", "This page can no longer reach the app, so sign-in cannot be confirmed here. Check WeiBei, or reopen it if it was closed."), t("无法取得登录结果", "STATUS UNAVAILABLE"), "problem")
        }
        return [
            "title": row.0, "detail": row.1, "label": row.2, "art": row.3,
            "next": state == .working || state == .slow ? t("请稍候，也可以返回魏碑查看进度。", "Please wait, or check progress in WeiBei.") : t("返回魏碑，继续你的学习。", "Return to WeiBei to continue."),
            "hint": state == .slow ? t("验证比平时慢，请在魏碑中查看进度。", "This is taking longer than usual. Check progress in WeiBei.") : t("此页面可以关闭，不会中断应用中的操作。", "Closing this page will not interrupt the app."),
        ]
    }

    func html(state: OAuthPageState, statusURL: String? = nil) -> String {
        let all = Dictionary(uniqueKeysWithValues: OAuthPageState.allCases.map { ($0.rawValue, copy($0)) }), c = all[state.rawValue]!, t = language.text
        func json(_ v: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys]), as: UTF8.self) }
        return [
            "MOTION_CSS": WeiBeiMotionTokens.css, "LANG": language.rawValue, "FONT": font, "IMAGE": images[c["art"]!]!, "STATE": state.rawValue,
            "STATES": json(all), "IMAGES": json(images), "STATUS_URL": json(statusURL as Any? ?? NSNull()),
            "TITLE": c["title"]!, "DETAIL": c["detail"]!, "LABEL": c["label"]!, "NEXT": c["next"]!, "HINT": c["hint"]!,
            "CONTEXT": t("\(providerName) · 账号连接", "\(providerName) · Account connection"), "COMPANION": t("小朱", "LITTLE ZHU"),
            "PRIVACY": t("登录信息只交给魏碑，此页不展示账号或凭据。", "Sign-in details go to WeiBei. No account details or credentials are displayed here."),
            "SIGNATURE": t("把知识，留在自己手里。", "Keep knowledge in your hands."),
        ].reduce(template) { $0.replacingOccurrences(of: "{{\($1.key)}}", with: $1.value) }
    }
}

final class CallbackWaiter: @unchecked Sendable {
    private static let activeLock = NSLock()
    private static var active: CallbackWaiter?

    static func releasePreviousResultPage() {
        guard let prev = activeLock.withLock({ active }),
              prev.lock.withLock({ () -> Bool in
                  guard prev.state.terminalAt != nil else { return false }
                  prev.state.shouldStop = true
                  return true
              }) else { return }
        shutdown(prev.listenFD, SHUT_RDWR)
        _ = prev.stopped.wait(timeout: .now() + 3)
    }

    private struct State {
        var shouldStop = false, pageState: OAuthPageState = .working, terminalAt: Date?
        var continuation: CheckedContinuation<String, Error>?, codeResult: Result<String, Error>?
        var hasCode: Bool { if case .success = codeResult { return true } else { return false } }
    }

    private let expectedState: String, page: OAuthResultPage?, resultOnly: Bool
    private let lock = NSLock(), stopped = DispatchSemaphore(value: 0)
    private var state = State(), listenFD: Int32 = -1
    private(set) var boundPort: UInt16 = 0
    init(expectedState: String, page: OAuthResultPage? = nil, resultOnly: Bool = false) { (self.expectedState, self.page, self.resultOnly) = (expectedState, page, resultOnly) }

    func listen(port: UInt16) throws {
        let portError = NativeLLMFailure(code: "oauth_port", message: "could not listen on localhost:\(port)"), fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw portError }
        var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)), reuse: Int32 = 1, len = socklen_t(MemoryLayout<sockaddr_in>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 } }
        guard ok, Darwin.listen(fd, 8) == 0 else {
            close(fd)
            throw portError
        }
        (boundPort, listenFD) = (UInt16(bigEndian: addr.sin_port), fd)
        Self.activeLock.withLock { Self.active = self }
        DispatchQueue.global(qos: .userInitiated).async { self.acceptLoop() }
    }

    func runLogin(store: NativeAgentCredentialStore, obtain: () async throws -> NativeAgentCredentialRecord) async throws -> NativeAgentCredentialRecord {
        try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                let record = try await obtain()
                try Task.checkCancellation()
                do { try store.upsert(record) } catch {
                    complete(.saveFailed)
                    throw error
                }
                complete(.success)
                return record
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                complete(cancelled ? .cancelled : (error as? NativeLLMFailure)?.code == "oauth_timeout" ? .expired : .failed)
                if cancelled { cancel() }
                throw cancelled ? CancellationError() : error
            }
        } onCancel: { self.cancel() }
    }

    func waitForCode() async throws -> String {
        try await withCheckedThrowingContinuation { pending in
            lock.withLock { () -> Result<String, Error>? in
                if let r = state.codeResult { return r }
                state.continuation = pending
                return nil
            }.map { pending.resume(with: $0) }
        }
    }

    func complete(_ next: OAuthPageState) { lock.withLock { if state.pageState == .working || next == .success { (state.pageState, state.terminalAt) = (next, Date()) } } }
    func cancel() {
        complete(.cancelled)
        finish(.failure(CancellationError()))
    }

    private func acceptLoop() {
        defer {
            close(listenFD)
            Self.activeLock.withLock { if Self.active === self { Self.active = nil } }
            stopped.signal()
        }
        let deadline = ContinuousClock.now + .seconds(300)
        while true {
            let s = lock.withLock { state }
            if s.shouldStop || (s.terminalAt.map { Date().timeIntervalSince($0) > 300 } ?? false) { return }
            if ContinuousClock.now >= deadline, s.terminalAt == nil, !s.hasCode, !resultOnly {
                complete(.expired)
                finish(.failure(NativeLLMFailure(code: "oauth_timeout", message: "browser sign-in timed out")))
            }
            var fd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            if poll(&fd, 1, 200) > 0 {
                let client = accept(listenFD, nil, nil)
                if client >= 0 { serve(client) }
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var tv = timeval(tv_sec: 2, tv_usec: 0), noPipe: Int32 = 1
        for opt in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(client, SOL_SOCKET, opt, &tv, socklen_t(MemoryLayout<timeval>.size)) }
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
        var req = Data(), buf = [UInt8](repeating: 0, count: 2048)
        while req.count < 8192 {
            let n = recv(client, &buf, min(buf.count, 8192 - req.count), 0)
            guard n > 0 else { break }
            req.append(contentsOf: buf.prefix(n))
            if req.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }
        Array(handle(String(data: req, encoding: .utf8) ?? "").utf8).withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = send(client, raw.baseAddress!.advanced(by: off), raw.count - off, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { break }
                off += n
            }
        }
    }

    private typealias Parsed = (path: String, items: [URLQueryItem], matchesState: Bool)
    private func parsedRequest(_ request: String) -> Parsed? {
        guard let parts = request.components(separatedBy: "\r\n").first?.split(separator: " "),
              parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/"), let url = URL(string: "http://localhost\(parts[1])") else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return (url.path, items, items.filter { $0.name == "state" }.map(\.value) == [expectedState])
    }

    func handle(_ request: String) -> String {
        guard let parsed = parsedRequest(request) else { return http("", status: "400 Bad Request") }
        let statusPath = "/auth/status?state=\(NativeOpenAIOAuth.urlEncode(expectedState))", cur = lock.withLock { state }
        switch parsed.path {
        case "/auth/status": return parsed.matchesState ? http("{\"state\":\"\(cur.pageState.rawValue)\"}", type: "application/json") : http("{}", status: "403 Forbidden", type: "application/json")
        case "/auth/result": return parsed.matchesState && page != nil ? http(page!.html(state: cur.pageState, statusURL: statusPath)) : http("", status: "403 Forbidden")
        case "/auth/callback" where !resultOnly:
            let next: OAuthPageState
            if !parsed.matchesState { next = .invalid }
            else if cur.pageState != .working || cur.hasCode { next = cur.pageState }
            else if let err = parsed.items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
                next = err == "access_denied" ? .cancelled : .failed
                complete(next)
                finish(.failure(next == .cancelled ? (CancellationError() as Error) : NativeLLMFailure(code: "oauth_callback", message: "authorization was not granted")))
            } else if let code = parseCode(from: parsed) {
                next = .working
                finish(.success(code))
            } else { next = .invalid }
            return page.map { http($0.html(state: next, statusURL: next == .working ? statusPath : nil), status: next == .invalid ? "400 Bad Request" : "200 OK") } ?? http("", status: "500 Internal Server Error")
        default: return http("", status: "404 Not Found")
        }
    }

    func parseCode(fromHTTP request: String) -> String? { parsedRequest(request).flatMap(parseCode(from:)) }
    private func parseCode(from p: Parsed) -> String? {
        guard p.path == "/auth/callback", p.matchesState, !p.items.contains(where: { $0.name == "error" }) else { return nil }
        let codes = p.items.filter { $0.name == "code" }
        return codes.count == 1 ? codes[0].value.flatMap { $0.isEmpty ? nil : $0 } : nil
    }
    private func http(_ body: String, status: String = "200 OK", type: String = "text/html") -> String {
        "HTTP/1.1 \(status)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n" + body
    }
    private func finish(_ result: Result<String, Error>) {
        lock.withLock { () -> CheckedContinuation<String, Error>? in
            guard state.codeResult == nil else { return nil }
            let saved = state.continuation
            (state.codeResult, state.continuation) = (result, nil)
            return saved
        }?.resume(with: result)
    }
}
