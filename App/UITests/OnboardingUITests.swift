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
        let autoFillMonitor = addUIInterruptionMonitor(withDescription: "Password AutoFill") { _ in
            // The window can arrive after the immediate post-click check below.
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
        var demoRecording: Process?
        var demoStart: Double?
        let editorFrames = channel.appendingPathComponent("editor-frames")
        func captureEditorFrame() throws {
            guard let demoStart else { return }
            let ms = Int((ProcessInfo.processInfo.systemUptime - demoStart) * 1000)
            let shot = app.windows.matching(identifier: "SceneWindow").firstMatch.screenshot()
            try shot.pngRepresentation.write(to: editorFrames.appendingPathComponent(String(format: "%08d.png", ms)))
        }
        let demoMovie = channel.appendingPathComponent("demo.mov")
        var recordedUnreachable = Set<String>()
        while app.state != .notRunning, Date() < deadline {
            guard let data = try? Data(contentsOf: requestURL),
                  let request = try JSONSerialization.jsonObject(with: data) as? [String: String],
                  let token = request["token"], token != handled,
                  let action = request["action"], let id = request["id"] else {
                if demoStart != nil { try captureEditorFrame() }
                // Application state updates arrive asynchronously. Yield the
                // main actor so a completed App cannot remain cached as running.
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            handled = token
            let controls = app.descendants(matching: .any)
            let matches: XCUIElementQuery
            if action == "press", let label = request["value"] {
                matches = controls.matching(NSPredicate(format: "label == %@", label))
            } else {
                matches = controls.matching(identifier: id)
            }
            let element = matches.firstMatch
            currentRequest = action + " " + id + " " + token
            if ["ready", "press", "fill", "hover", "drag-window-point"].contains(action),
               element.exists, !element.isHittable {
                _ = dismissPythonLocalNetworkPromptIfPresent()
            }
            var response: [String: Any] = ["token": token]
            switch action {
            case "demo-still":
                let window = app.windows.matching(identifier: "SceneWindow").firstMatch
                let image = window.screenshot().pngRepresentation
                let file = channel.appendingPathComponent("still.png")
                try image.write(to: file, options: .atomic)
                response["path"] = file.path
            case "demo-scroll-to-slider":
                let window = app.windows.matching(identifier: "SceneWindow").firstMatch
                let pointer = window.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.68))
                let target = window.frame.midY + 20
                pointer.hover()
                for _ in 0..<6 {
                    let error = element.frame.midY - target
                    if abs(error) < 75 { break }
                    pointer.scroll(byDeltaX: 0, deltaY: -min(180, max(-180, error)))
                    try await Task.sleep(for: .milliseconds(300))
                }
                print("Saturation slider after scrolling: " + String(describing: element.frame))
            case "demo-start-recording":
                demoStart = Double(request["value"] ?? "")
                try FileManager.default.createDirectory(at: editorFrames, withIntermediateDirectories: true)
                let r = app.windows.matching(identifier: id).firstMatch.frame.integral
                response["region"] = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
                let recorder = Process()
                recorder.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                recorder.arguments = ["-x", "-v", "-C", "-R" + [r.minX, r.minY, r.width, r.height].map { String(Int($0)) }.joined(separator: ","), demoMovie.path]
                try? recorder.run()
                demoRecording = recorder
            case "demo-end-recording":
                demoStart = nil
                if let recorder = demoRecording, recorder.isRunning {
                    recorder.interrupt()
                    for _ in 0..<30 where recorder.isRunning { try await Task.sleep(for: .milliseconds(100)) }
                }
                response["movie"] = demoMovie.path
                response["editorFrames"] = editorFrames.path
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
                                 "enabled": String(snapshot.isEnabled),
                                 "frame": String(describing: snapshot.frame),
                                 "matches": String(snapshots.count)]
                    if snapshot.elementType == .slider,
                       let value = snapshot.value {
                        state["value"] = String(describing: value)
                    }
                    if action == "ready" {
                        let hittable = element.isHittable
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
                start.press(forDuration: 0.15, thenDragTo: end, withVelocity: XCUIGestureVelocity(rawValue: 190), thenHoldForDuration: 0.2)
            case "copy-selection":
                app.typeKey("c", modifierFlags: .command)
            case "click-control-center":
                let window = app.windows.matching(identifier: "SceneWindow").firstMatch
                guard window.exists, element.exists, element.isEnabled, !element.frame.isEmpty else {
                    throw DriverFailure(errorDescription: "Missing mounted button: " + id)
                }
                let bounds = window.frame
                let target = element.frame
                let center = CGPoint(x: target.midX, y: target.midY)
                guard bounds.contains(center) else { throw DriverFailure(errorDescription: "Button outside workspace: " + id) }
                let point = CGVector(dx: center.x - bounds.minX, dy: center.y - bounds.minY)
                let coordinate = window.coordinate(withNormalizedOffset: .zero).withOffset(point)
                guard CGWarpMouseCursorPosition(center) == .success else {
                    throw DriverFailure(errorDescription: "Could not move the system pointer onto " + id)
                }
                coordinate.hover()
                response["window_x"] = Double(point.dx)
                response["window_y"] = Double(point.dy)
                response["accessibility_hittable"] = element.isHittable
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
                    start.press(forDuration: 0.15, thenDragTo: end, withVelocity: XCUIGestureVelocity(rawValue: 190), thenHoldForDuration: 0.2)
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
            case "type-tab":
                app.typeKey(.tab, modifierFlags: [])
            case "press", "fill", "hover":
                guard element.exists, element.isEnabled, element.isHittable else {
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
                    if autoFill.exists {
                        autoFill.typeKey(.escape, modifierFlags: [])
                        XCTAssertFalse(autoFill.exists, "Password AutoFill stayed open before text entry")
                    }
                    element.typeKey("a", modifierFlags: .command)
                    if id == "card-editor-name" {
                        for group in ["Platform", " Studio"] {
                            element.typeText(group)
                            try captureEditorFrame()
                        }
                    } else { element.typeText(value) }
                }
            default:
                throw DriverFailure(errorDescription: "Unknown UI operation: \(action)")
            }
            if demoStart != nil && action == "press" && (id.hasPrefix("edit-") || id.hasPrefix("card-editor-")) {
                try await Task.sleep(for: .milliseconds(260))
                try captureEditorFrame()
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
