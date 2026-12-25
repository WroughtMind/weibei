import XCTest

/// Drives the separately built acceptance App through Xcode's public UI testing
/// service. Product assertions stay in CatalystBusinessCheck, beside the real
/// store, files and credentials; this runner only queries, clicks and types.
final class OnboardingUITests: XCTestCase {
    private struct DriverFailure: LocalizedError {
        let errorDescription: String?
    }

    @MainActor
    func testFirstUseInTheActualApp() async throws {
        continueAfterFailure = false
        let configuration = Bundle(for: Self.self)
        let appPath = try XCTUnwrap(configuration.object(forInfoDictionaryKey: "WeiBeiCheckAppPath") as? String)
        XCTAssertFalse(appPath.isEmpty)
        // Xcode sandboxes its UI runner. Use the runner's own temporary folder,
        // rather than asking it to write into the acceptance App's data folder.
        let channel = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeiBeiOnboardingUI-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: channel, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: channel) }
        let requestURL = channel.appendingPathComponent("onboarding-ui-request.json")
        let responseURL = channel.appendingPathComponent("onboarding-ui-response.json")

        let app = XCUIApplication(url: URL(fileURLWithPath: appPath))
        // Runner tools can leave this external permission prompt over the App.
        // Hosted CI declines it; all product reachability checks still apply.
        let canDeclineExternalPythonNetwork = configuration.object(forInfoDictionaryKey: "WeiBeiCIExternalPromptHandling") as? String == "1"
        var decliningExternalPrompt = false
        var currentRequest = "startup"
        func normalizedSystemText(_ value: String) -> String {
            value.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
                .replacingOccurrences(of: "’", with: "'").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        func hasSystemText(_ element: XCUIElement, _ text: String) -> Bool {
            // AppKit buttons may carry their on-screen caption in AXTitle.
            [element.title, element.label, element.value as? String ?? ""].contains { normalizedSystemText($0) == text }
        }
        func dismissPythonLocalNetworkPromptIfPresent() -> Bool {
            guard canDeclineExternalPythonNetwork, !decliningExternalPrompt else { return false }
            decliningExternalPrompt = true
            defer { decliningExternalPrompt = false }
            let notifications = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
            guard notifications.state != .notRunning else { return false }
            let dialogs = notifications.dialogs.allElementsBoundByIndex
            guard dialogs.count == 1, let dialog = dialogs.first else { return false }
            let title = "Allow \"Python\" to find devices on local networks?"
            let titles = dialog.staticTexts.allElementsBoundByIndex.filter { hasSystemText($0, title) }
            let buttons = dialog.buttons.allElementsBoundByIndex.filter { hasSystemText($0, "Don't Allow") }
            guard titles.count == 1, buttons.count == 1, let decline = buttons.first,
                  decline.isEnabled, decline.isHittable else { return false }
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Declining external Python local network request: \(currentRequest) at \(ISO8601DateFormatter().string(from: Date()))"
            attachment.lifetime = .keepAlways
            add(attachment)
            decline.click()
            let dismissed = dialog.waitForNonExistence(timeout: 3)
            if dismissed { app.activate() }
            print("CI external Python network request declined: dismissed=\(dismissed), request=\(currentRequest)")
            return dismissed
        }
        func isHittableAfterSystemPrompt(_ element: XCUIElement) -> Bool {
            if element.isHittable { return true }
            return dismissPythonLocalNetworkPromptIfPresent() && element.isHittable
        }
        var openedKeyField = false
        let autoFillMonitor = addUIInterruptionMonitor(withDescription: "Password AutoFill") { _ in
            // Window sharing also reports a dialog on every pointer event.
            // Query AutoFill only if this run actually visited a secure field.
            guard openedKeyField else { return false }
            let autoFill = app.windows["SafariPlatformSupportAutoCompleteWindow"]
            guard autoFill.exists else { return false }
            autoFill.typeKey(.escape, modifierFlags: [])
            return !autoFill.exists
        }
        defer { removeUIInterruptionMonitor(autoFillMonitor) }
        let networkMonitor = addUIInterruptionMonitor(withDescription: "CI external Python local network request") { _ in
            dismissPythonLocalNetworkPromptIfPresent()
        }
        defer { removeUIInterruptionMonitor(networkMonitor) }
        app.launchArguments = ["--exit-after-check"]
        app.launchEnvironment["WEIBEI_ONBOARDING_UI_DIRECTORY"] = channel.path
        app.launch()
        defer { if app.state != .notRunning { app.terminate() } }
        let inactivityLimit: TimeInterval = 360 // Same bound as the existing CI app launch.
        var deadline = Date().addingTimeInterval(inactivityLimit)
        var handled: String?
        var recordedUnreachable = Set<String>()
        while app.state != .notRunning, Date() < deadline {
            guard let data = try? Data(contentsOf: requestURL),
                  let request = try JSONSerialization.jsonObject(with: data) as? [String: String],
                  let token = request["token"], token != handled,
                  let action = request["action"], let id = request["id"] else {
                // Application state updates arrive asynchronously. Yield the
                // main actor so a completed App cannot remain cached as running.
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            handled = token
            if action == "fill" && id == "connection-setup-key" { openedKeyField = true }
            let controls = app.descendants(matching: .any)
            let matches: XCUIElementQuery
            if action == "press", id == "paper" {
                matches = controls.matching(NSPredicate(format: "(label == %@ OR label == %@) AND elementType != %d", "纸张", "A4", XCUIElement.ElementType.staticText.rawValue))
            } else if action == "press", id == "paper-size" {
                matches = controls.matching(NSPredicate(format: "label == %@ OR title == %@", "A5", "A5"))
            } else if action == "click-control-center", id == "course-entry", let title = request["value"] {
                matches = app.buttons.matching(NSPredicate(format:"label CONTAINS %@ OR title CONTAINS %@",title,title))
            } else if (action == "press" || action == "click-control-center"), id == "course-action", let title = request["value"] {
                matches = controls.matching(NSPredicate(format: "label == %@ OR title == %@ OR value == %@", title, title, title))
            } else if action == "press", let label = request["value"] {
                matches = controls.matching(NSPredicate(format: "label == %@", label))
            } else {
                matches = controls.matching(identifier: id)
            }
            let element = matches.firstMatch
            currentRequest = action + " " + id + " " + token
            var response: [String: Any] = ["token": token]
            switch action {
            case "source-line":
                let root = try app.snapshot()
                let tags = matchingSnapshots(in:root,identifier:id)
                guard let tag = tags.first, let detail = matchingSnapshots(in:root,identifier:"chat-activity-toggle").first else {
                    throw DriverFailure(errorDescription:"Missing source tag or disclosure")
                }
                response["source"] = tag.label
                response["toggle"] = detail.label
                response["x"] = [tag.frame.minX, tag.frame.maxX, detail.frame.minX]
                response["y"] = [tag.frame.midY, detail.frame.midY]
                response["page"] = tag.label.contains("第 2 页")
                response["once"] = tags.count == 1 && !detail.label.contains("魏碑导览")
                response["same_line"] = tag.frame.maxX <= detail.frame.minX && abs(tag.frame.midY - detail.frame.midY) <= 2
            case "study-surface":
                let root = try app.snapshot()
                var lines = [String]()
                func readPanel(_ node:any XCUIElementSnapshot) {
                    if !node.frame.isEmpty { lines += [node.title,node.label,node.value as? String ?? ""] }
                    node.children.forEach { readPanel($0) }
                }
                readPanel(root)
                for (match,word) in ["first":"方波边缘的过冲","second":"傅里叶的想法","quote":"Gibbs Phenomenon","remark":"观察方波跳变处的过冲"] {
                    response[match] = lines.contains { $0.contains(word) }
                }
            case "memory-labels":
                var texts = [String](), linked = false
                func read(_ node: any XCUIElementSnapshot) {
                    texts.append(node.label)
                    if let value = node.value as? String { texts.append(value) }
                    if node.identifier == "learning-memory-open-source" { linked = true }
                    node.children.forEach { read($0) }
                }
                read(try app.snapshot())
                for (key,word) in ["visible":"之间可能藏着整圈", "other":"复习声音的传播速度","source":"车轮转动的圈数", "manual":"用户维护","unavailable":"原对话不可用"] {
                    response[key] = texts.contains { $0.contains(word) }
                }
                response["link"] = linked
            case "look-up-course-results":
                func includes(_ node: any XCUIElementSnapshot, _ text: String) -> Bool {
                    if node.label.contains(text) || (node.value as? String)?.contains(text) == true { return true }
                    return node.children.contains { includes($0, text) }
                }
                let root = try app.snapshot()
                func selection(_ node: any XCUIElementSnapshot) -> String? {
                    if node.isSelected {
                        if includes(node, "车轮旋转与帧率") { return "wheel" }
                        if includes(node, "复原录音的细节") { return "sound" }
                    }
                    for child in node.children { if let selected = selection(child) { return selected } }
                    return nil
                }
                response["highlight"] = selection(root) ?? ""
                response["wheel"] = includes(root, "车轮旋转与帧率")
                response["sound"] = includes(root, "复原录音的细节")
                response["query"] = includes(root, "采样频率")
                response["waiting"] = includes(root, "正在搜索") || includes(root, "正在索引")
            case "check-disambiguation":
                func containsTitle(_ snapshot: any XCUIElementSnapshot, title: String) -> Bool {
                    if snapshot.elementType == .staticText && (snapshot.label.contains(title) || (snapshot.value as? String)?.contains(title) == true) { return true }
                    return snapshot.children.contains { containsTitle($0, title: title) }
                }
                let root = try app.snapshot()
                response["first"] = containsTitle(root, title: "光学/实验记录.txt")
                response["second"] = containsTitle(root, title: "声学/实验记录.txt")
            case "course-title":
                // The Catalyst field is hosted by the sheet's native window.
                // Use the same key path users have and observe its visible action.
                if id == "input" {
                    for key in ["o", "p", "t", "i", "c", "s"] { app.typeKey(key, modifierFlags: []) }
                } else if id == "clear" {
                    app.typeKey("a", modifierFlags: .command)
                    app.typeKey(.delete, modifierFlags: [])
                }
                let root = try app.snapshot()
                var present = false, active = false, typed = false
                func scan(_ node: any XCUIElementSnapshot) {
                    let text = [node.title, node.label, node.value as? String ?? ""]
                    if node.elementType == .button && text.contains("创建课程") && !node.frame.isEmpty {
                        present = true
                        if node.isEnabled { active = true }
                    }
                    if text.contains("optics") { typed = true }
                    node.children.forEach { scan($0) }
                }
                scan(root)
                response["present"] = present
                response["active"] = active
                response["typed"] = typed
            case "accept-reconnect":
                let window = app.windows.matching(identifier:"SceneWindow").firstMatch
                let bounds = window.frame
                var targets = [CGRect](), alertText = [String]()
                func mounted(_ node: any XCUIElementSnapshot) {
                    guard node.elementType != .touchBar else { return }
                    let text = [node.title, node.label, node.value as? String ?? ""]
                    if node.elementType == .staticText { alertText.append(contentsOf: text) }
                    if node.elementType == .button && node.isEnabled && text.contains("重新连接") && !node.frame.isEmpty &&
                        bounds.contains(CGPoint(x:node.frame.midX, y:node.frame.midY)) { targets.append(node.frame) }
                    node.children.forEach { mounted($0) }
                }
                mounted(try app.snapshot())
                func distance(_ r:CGRect) -> CGFloat { hypot(r.midX - bounds.midX, r.midY - bounds.midY) }
                guard let hit = targets.min(by: { distance($0) < distance($1) }) else {
                    throw DriverFailure(errorDescription:"Missing visible reconnect button")
                }
                response["short_location"] = alertText.contains { $0.contains(" › ") && !$0.contains("/Users/") }
                response["x"] = hit.midX - bounds.minX
                response["y"] = hit.midY - bounds.minY
                let target = window.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:hit.midX - bounds.minX,dy:hit.midY - bounds.minY))
                target.hover()
                target.press(forDuration:0.08)
            case "inspect-course-actions":
                let other = try XCTUnwrap(request["value"])
                func present(_ text: String) -> Bool {
                    controls.matching(NSPredicate(format: "label == %@ OR title == %@ OR value == %@", text, text, text)).firstMatch.exists
                }
                response["action"] = present(id)
                response["other"] = present(other)
            case "pdf-window":
                let image = channel.appendingPathComponent("pdf-window.png")
                try app.screenshot().pngRepresentation.write(to: image, options: .atomic)
                response["image"] = image.path
            case "screenshot":
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = id
                attachment.lifetime = .keepAlways
                add(attachment)
            case "query", "ready":
                // One snapshot keeps observation atomic when a banner or form
                // disappears between requests. Live attribute reads can fail
                // after an earlier `exists` returned true.
                let root = try app.snapshot()
                let snapshots = matchingSnapshots(in: root, identifier: id)
                if let snapshot = snapshots.first {
                    // Secure/text field contents must never enter diagnostics.
                    let text = snapshot.elementType == .staticText ? snapshot.value as? String : nil
                    var state = ["id": id, "label": text ?? snapshot.label,
                                 "enabled": String(snapshot.isEnabled), "selected": String(snapshot.isSelected),
                                 "frame": String(describing: snapshot.frame),
                                 "matches": String(snapshots.count)]
                    if snapshot.elementType == .slider,
                       let value = snapshot.value {
                        state["value"] = String(describing: value)
                    }
                    if action == "ready" {
                        let hittable = isHittableAfterSystemPrompt(element)
                        state["hittable"] = String(hittable)
                        let waitingForPDF = id == "note-pdf-save" && !snapshot.isEnabled
                        if waitingForPDF {
                            state["render_error"] = matchingSnapshots(in: root, identifier: "note-pdf-render-error").first?.label
                        }
                        if (!hittable || waitingForPDF), recordedUnreachable.insert(id).inserted {
                            let screenshot = XCTAttachment(screenshot: app.screenshot())
                            screenshot.name = "Waiting for control: " + id
                            screenshot.lifetime = .keepAlways
                            add(screenshot)
                        }
                    }
                    response["element"] = state
                } else {
                    response["visible_controls"] = identifiedControls(in: root).joined(separator: "\n")
                }
            case "drag-slider":
                let positions = (request["value"] ?? "").split(separator: ",").compactMap { Double($0) }
                guard element.exists, element.elementType == .slider, element.isHittable,
                      positions.count == 2, positions.allSatisfy({ (0...1).contains($0) }) else {
                    throw DriverFailure(errorDescription: "Slider drag has no valid target or positions")
                }
                let start = element.coordinate(withNormalizedOffset: CGVector(dx: positions[0], dy: 0.5))
                let end = element.coordinate(withNormalizedOffset: CGVector(dx: positions[1], dy: 0.5))
                start.press(forDuration: 0.1, thenDragTo: end)
            case "copy-selection":
                app.typeKey("c", modifierFlags: .command)
            case "check-updates":
                app.menuBars.firstMatch.menuBarItems["魏碑"].click()
                app.menuItems[id].click()
            case "control-center", "click-control-center":
                let window = app.windows.matching(identifier: "SceneWindow").firstMatch
                guard window.exists, element.exists, element.isEnabled, !element.frame.isEmpty else {
                    throw DriverFailure(errorDescription: "Missing mounted button: " + id)
                }
                let bounds = window.frame
                let target = element.frame
                let center = CGPoint(x: target.midX, y: target.midY)
                guard bounds.contains(center) else { throw DriverFailure(errorDescription: "Button outside workspace: " + id) }
                let point = CGVector(dx: center.x - bounds.minX, dy: center.y - bounds.minY)
                response["window_x"] = Double(point.dx)
                response["window_y"] = Double(point.dy)
                if action == "control-center" { break }
                let coordinate = window.coordinate(withNormalizedOffset: .zero).withOffset(point)
                guard CGWarpMouseCursorPosition(center) == .success else {
                    throw DriverFailure(errorDescription: "Could not move the system pointer onto " + id)
                }
                coordinate.hover()
                coordinate.press(forDuration: 0.08)
            case "hover-window-point", "click-window-point", "drag-window-point":
                let values = (request["value"] ?? "").split(separator: ",").compactMap { Double($0) }
                guard values.count == (action == "drag-window-point" ? 4 : 2), values.allSatisfy(\.isFinite) else {
                    throw DriverFailure(errorDescription: "Invalid window pointer coordinates: \(values)")
                }
                // The workspace can be briefly absent from accessibility as
                // WindowServer transfers it to the full-screen Space.
                let window = app.windows.matching(identifier: id).firstMatch
                guard window.exists || window.waitForExistence(timeout: 20) else {
                    let snapshot = try app.snapshot()
                    throw DriverFailure(errorDescription: "Window \(id) unavailable for \(action): \(snapshot.children.map(\.identifier))")
                }
                if action == "drag-window-point", !window.isHittable {
                    _ = dismissPythonLocalNetworkPromptIfPresent()
                }
                let frame = window.frame
                let bounds = CGRect(origin: .zero, size: frame.size)
                let startPoint = CGPoint(x: values[0], y: values[1])
                guard bounds.contains(startPoint) else {
                    throw DriverFailure(errorDescription: "Pointer target is outside the test window")
                }
                let origin = window.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: startPoint.x, dy: startPoint.y))
                if action == "hover-window-point" {
                    _ = dismissPythonLocalNetworkPromptIfPresent()
                    // XCTest synthesizes its own pointer. Keep the WindowServer
                    // cursor over the same point after the gesture has completed.
                    let screenPoint = CGPoint(x: frame.minX + startPoint.x, y: frame.minY + startPoint.y)
                    guard CGWarpMouseCursorPosition(screenPoint) == .success else {
                        throw DriverFailure(errorDescription: "Could not position the system pointer in the test window")
                    }
                    start.hover()
                    if let position = CGEvent(source: nil)?.location {
                        print("Workspace hover at \(screenPoint), system pointer at \(position)")
                    }
                } else if action == "click-window-point" {
                    start.click()
                } else {
                    let endPoint = CGPoint(x: values[0] + values[2], y: values[1] + values[3])
                    guard bounds.contains(endPoint) else {
                        throw DriverFailure(errorDescription: "Window drag left the test window")
                    }
                    let end = origin.withOffset(CGVector(dx: endPoint.x, dy: endPoint.y))
                    start.press(forDuration: 0.1, thenDragTo: end)
                }
            case "save-pdf":
                let folder = try XCTUnwrap(request["value"])
                _ = dismissPythonLocalNetworkPromptIfPresent()
                let panel = app.descendants(matching: .sheet).matching(identifier: "save-panel").firstMatch
                let confirm = panel.buttons["OKButton"]
                guard confirm.waitForExistence(timeout: 12), confirm.isHittable else {
                    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                    attachment.name = "System PDF save dialog"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    throw DriverFailure(errorDescription: "The system PDF save confirmation is unreachable")
                }
                panel.textFields["saveAsNameTextField"].typeKey("g", modifierFlags: [.command, .shift])
                app.typeKey("a", modifierFlags: .command)
                app.typeText(folder)
                app.typeKey(.return, modifierFlags: [])
                let folderName = URL(fileURLWithPath: folder).lastPathComponent
                let selectedFolder = panel.descendants(matching: .any).matching(
                    NSPredicate(format: "label == %@ OR value == %@", folderName, folderName)
                ).firstMatch
                guard selectedFolder.waitForExistence(timeout: 12), confirm.isEnabled, confirm.isHittable else {
                    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                    attachment.name = "System PDF save destination"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    throw DriverFailure(errorDescription: "The system PDF save dialog did not select the requested folder")
                }
                confirm.click()
            case "append-note":
                app.typeKey(.downArrow, modifierFlags: .command)
                app.typeKey(.return, modifierFlags: [])
                app.typeKey("v", modifierFlags: .command)
            case "select-all-and-paste":
                app.typeKey("a", modifierFlags: .command)
                app.typeKey("v", modifierFlags: .command)
            case "pdf-wheel-down", "pdf-wheel-up":
                let target = app.windows.matching(identifier: id).firstMatch
                let distance = target.frame.height / 2
                target.scroll(byDeltaX: 0, deltaY: action == "pdf-wheel-down" ? -distance : distance * 2)
            case "new-line":
                app.typeKey(.return, modifierFlags: [])
            case "send-question":
                app.typeKey(.return, modifierFlags: .command)
            case "expanded-detail":
                let snapshot = try app.windows.matching(identifier: "SceneWindow").firstMatch.snapshot()
                func detail(_ element: any XCUIElementSnapshot) -> CGRect? {
                    if let term = request["value"], element.label.contains(term) || (element.value as? String)?.contains(term) == true,
                       element.elementType == .staticText || element.elementType == .textView { return element.frame }
                    for child in element.children {
                        if let match = detail(child) { return match }
                    }
                    return nil
                }
                let box = detail(snapshot) ?? .zero
                response["height"] = Double(box.height)
                response["window"] = NSStringFromRect(snapshot.frame)
                response["box"] = NSStringFromRect(box)
                response["visible"] = !box.isEmpty && snapshot.frame.insetBy(dx: -1, dy: -1).contains(box)
            case "up-arrow":
                app.typeKey(.upArrow, modifierFlags: [])
            case "down-arrow":
                app.typeKey(.downArrow, modifierFlags: [])
            case "left-arrow":
                app.typeKey(.leftArrow, modifierFlags: [])
            case "right-arrow":
                app.typeKey(.rightArrow, modifierFlags: [])
            case "escape-key":
                app.typeKey(.escape, modifierFlags: [])
            case "type-tab":
                app.typeKey(.tab, modifierFlags: [])
            case "press", "fill", "hover":
                guard element.exists, isHittableAfterSystemPrompt(element), element.isEnabled else {
                    let screenshot = XCTAttachment(screenshot: app.screenshot())
                    screenshot.name = "Unreachable control: " + id
                    screenshot.lifetime = .keepAlways
                    add(screenshot)
                    let frame = element.exists ? String(describing: element.frame) : "missing"
                    throw DriverFailure(errorDescription: "Unreachable mounted control: \(id), frame=\(frame), matches=\(matches.count)")
                }
                if action == "hover" { element.hover() }
                else { element.click() }
                if action == "fill" {
                    let value = try XCTUnwrap(request["value"])
                    // A secure field may open the system Password AutoFill window.
                    // Dismiss that window directly before typing, so XCTest's
                    // interruption handling cannot invalidate the target field.
                    let autoFill = app.windows["SafariPlatformSupportAutoCompleteWindow"]
                    if openedKeyField && autoFill.exists {
                        autoFill.typeKey(.escape, modifierFlags: [])
                        XCTAssertFalse(autoFill.exists, "Password AutoFill stayed open before text entry")
                    }
                    element.typeKey("a", modifierFlags: .command)
                    element.typeText(value)
                }
            default:
                throw DriverFailure(errorDescription: "Unknown UI operation: \(action)")
            }
            try JSONSerialization.data(withJSONObject: response).write(to: responseURL, options: .atomic)
            // A complete UI round can exceed the launch bound on Intel. Keep
            // the stall limit while allowing successfully handled requests to continue.
            deadline = Date().addingTimeInterval(inactivityLimit)
        }
        XCTAssertEqual(app.state, .notRunning, "The acceptance App did not finish its checks")
    }

    @MainActor
    private func matchingSnapshots(in root: any XCUIElementSnapshot, identifier: String) -> [any XCUIElementSnapshot] {
        (root.identifier == identifier ? [root] : [])
            + root.children.flatMap { matchingSnapshots(in: $0, identifier: identifier) }
    }

    @MainActor
    private func identifiedControls(in root: any XCUIElementSnapshot) -> [String] {
        // Keep only control identifiers and geometry, never labels or field values.
        (root.identifier.isEmpty ? [] : ["\(root.identifier): \(root.elementType) \(root.frame)"])
            + root.children.flatMap { identifiedControls(in: $0) }
    }
}
