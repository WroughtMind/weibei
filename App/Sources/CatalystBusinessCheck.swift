#if WEIBEI_ACCEPTANCE_CHECKS
import UIKit
import SwiftUI
import Combine
import WebKit
import PDFKit
import WeiBeiCore
import MarkdownView
import Litext

/// Isolated acceptance round trip through the production store, HTTP client,
/// editor bridge, and write gate. Enabled only in the check App.
@MainActor
enum CatalystBusinessCheck {
    private static var started = false
    private static var lastOnboardingUIElement: [String: String] = [:]
    private static let finalMarker = "【候选真实业务链路结束】"
    private static let noteMarker = "编辑器输入、保存与重开验证：中文 café 👩🏽‍💻。"
    private static let floatingBodyMarker = "WB514_FLOATING_BODY"
    private static let floatingDiagramCheckScript = #"""
    (() => {
      const root = document.querySelector('#genui-content'), svg = root?.querySelector('svg');
      const result = {ok: false, stage: 'diagram_root_missing', labels: []};
      if (!root) return result;
      if (!svg) { result.stage = 'diagram_svg_missing'; return result; }
      const rect = svg.getBoundingClientRect(), pack = r => [r.left, r.top, r.width, r.height].map(v => Math.round(v * 100) / 100);
      result.width = rect.width; result.height = rect.height; result.svg_rect = pack(rect);
      result.observed_labels = Array.from(svg.querySelectorAll('.nodeLabel')).slice(0, 4).map(l => l.textContent.trim().slice(0, 32));
      if (root.querySelector('[data-genui-error]')) { result.stage = 'diagram_render_error'; return result; }
      const text = svg.textContent || '';
      if (!text.includes('WB514_START') || !text.includes('WB514_END') || root.textContent.includes('graph LR')) { result.stage = 'diagram_labels_or_raw_source'; return result; }
      if (rect.width <= 0 || rect.height <= 0 || rect.left < -1 || rect.right > innerWidth + 1 || rect.top < -1 || rect.bottom > innerHeight + 1) { result.stage = 'diagram_svg_bounds'; return result; }
      const fits = (r, b, x, y) => (!x || (r.left >= b.left - 1 && r.right <= b.right + 1)) && (!y || (r.top >= b.top - 1 && r.bottom <= b.bottom + 1));
      const clips = v => ['hidden', 'clip', 'scroll', 'auto', 'overlay'].includes(v);
      const labels = Array.from(svg.querySelectorAll('.nodeLabel'));
      const inspectLabel = expected => {
        const matches = labels.filter(l => l.textContent.trim() === expected), obs = {text: expected, matches: matches.length, visible: false};
        const fail = s => { obs.stage = s; return obs; };
        if (matches.length !== 1) return fail('diagram_label_count');
        const label = matches[0], font = getComputedStyle(label), foreign = label.closest('foreignObject');
        obs.font = {family: font.fontFamily.slice(0, 96), size: font.fontSize, line_height: font.lineHeight};
        if (!foreign) return fail('diagram_label_foreign_object_missing');
        const bounds = foreign.getBoundingClientRect();
        obs.foreign_rect = pack(bounds); obs.foreign_size = [foreign.getAttribute('width'), foreign.getAttribute('height')];
        const walker = document.createTreeWalker(label, NodeFilter.SHOW_TEXT), ranges = [];
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          if (!node.textContent.trim()) continue;
          const r = document.createRange(); r.selectNodeContents(node);
          ranges.push(...Array.from(r.getClientRects()).filter(x => x.width > 0 && x.height > 0));
        }
        obs.text_rects = ranges.map(pack); obs.label_width = [label.clientWidth, label.scrollWidth];
        if (!ranges.length) return fail('diagram_label_text_empty');
        if (!ranges.every(r => fits(r, bounds, true, true))) return fail('diagram_label_foreign_object_clip');
        obs.clips = [];
        for (let p = label; p && root.contains(p); p = p.parentElement) {
          const st = getComputedStyle(p), cx = clips(st.overflowX), cy = clips(st.overflowY);
          if (!cx && !cy) continue;
          const pb = p.getBoundingClientRect(), vis = ranges.every(r => fits(r, pb, cx, cy));
          obs.clips.push({tag: p.localName, rect: pack(pb), x: st.overflowX, y: st.overflowY, visible: vis});
          if (!vis) return fail('diagram_label_ancestor_clip');
        }
        obs.visible = true; obs.stage = 'passed'; return obs;
      };
      result.labels = ['WB514_START', 'WB514_END'].map(inspectLabel);
      const failed = result.labels.find(l => !l.visible);
      if (failed) { result.stage = failed.stage; return result; }
      result.ok = true; result.stage = 'passed'; return result;
    })()
    """#

    // MARK: - Shared Helpers & UI Driver DSL

    private typealias Composer = AgentComposerTextEditor.ComposerTextView
    private enum Step {
        case press(String, String? = nil), wait(String), awaitEl(String, String), fill(String, String), shot(String), snap(String), hover(String)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    private static var bridge: CatalystWindowBridge { CatalystDesktopWindow.shared }
    static func require(_ ok: Bool, _ msg: String) throws { if !ok { throw Failure(msg) } }
    static func unwrap<T>(_ value: T?, _ msg: String) throws -> T {
        guard let value else { throw Failure(msg) }
        return value
    }
    static func mkdir(_ url: URL) throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    private static func near(_ a: CGFloat, _ b: CGFloat, _ tol: CGFloat = 1) -> Bool { abs(a - b) < tol }
    private static func rect(_ v: UIView, in target: UIView) -> CGRect { v.convert(v.bounds, to: target) }
    private static func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    private static func isReady(_ item: [String: String]?) -> Bool { item?["enabled"] == "true" && item?["hittable"] == "true" }
    private static func exitIfRequested(_ code: Int32) { if CommandLine.arguments.contains("--exit-after-check") { exit(code) } }
    private static func buildMeta() -> [String: Any] {
        ["source": Bundle.main.object(forInfoDictionaryKey: "WeiBeiGitCommit") as? String ?? "",
         "source_dirty": Bundle.main.object(forInfoDictionaryKey: "WeiBeiSourceDirty") as? Bool ?? true]
    }
    private static func allScenes() -> [UIWindowScene] { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene } }
    private static func allWindows() -> [UIWindow] { allScenes().flatMap(\.windows) }
    private static func workspaceToolbar() -> NSToolbar? { allScenes().compactMap { $0.titlebar?.toolbar }.first { $0.identifier == "weibei.workspace" } }
    private static func toolbarItems(in tb: NSToolbar? = nil) -> [NSUIViewToolbarItem] { (tb ?? workspaceToolbar())?.items.compactMap { $0 as? NSUIViewToolbarItem } ?? [] }
    private static func revealToolbar(_ toolbar: NSToolbar, error: String) async throws {
        try require(bridge.postToolbarHoverForCheck(toolbar: toolbar, inside: true)["queued"] == "true", error)
        try await until("toolbar revealed") { bridge.toolbarAutoHideStateForCheck(toolbar: toolbar)["all_shown"] == "true" }
    }
    private static func cliOption(_ prefix: String) -> String? { CommandLine.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) } }
    private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private static func descendants<T>(_ type: T.Type, in view: UIView) -> [T] { descendants(view).compactMap { $0 as? T } }
    private static func first<T>(_ type: T.Type, in view: UIView, where pred: (T) -> Bool = { _ in true }) -> T? {
        view.firstViewResult { child in
            guard let value = child as? T, pred(value) else { return nil }
            return value
        }
    }
    private static func byID(_ id: String, in view: UIView) -> UIView? { descendants(view).first { $0.accessibilityIdentifier == id } }
    private static func visiblePanes(in w: UIWindow) -> [PersistentPaneHost.Container] { descendants(PersistentPaneHost.Container.self, in: w).filter { !$0.isHidden && $0.bounds.width > 0 } }
    private static func activeImportSheet(requireContent: Bool = true) -> CatalystIndependentSheetSizingProbe.Probe? {
        CatalystIndependentSheetSizingProbe.Probe.checkInstances.allObjects.first { $0.window?.isHidden == false && (!requireContent || (!$0.isHidden && $0.contentSize != nil)) }
    }
    private static func writeJSON(_ object: Any, to url: URL, pretty: Bool = true) throws {
        try mkdir(url.deletingLastPathComponent())
        try JSONSerialization.data(withJSONObject: object, options: pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]).write(to: url, options: .atomic)
    }
    static func saveSnapshot(_ view: UIView, to url: URL, header: String? = nil) throws {
        try mkdir(url.deletingLastPathComponent())
        let h: CGFloat = header == nil ? 0 : 32
        let image = UIGraphicsImageRenderer(size: CGSize(width: view.bounds.width, height: view.bounds.height + h)).image { ctx in
            if let header {
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: view.bounds.width, height: h))
                NSString(string: header).draw(at: CGPoint(x: 10, y: 8), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black])
                ctx.cgContext.translateBy(x: -view.bounds.minX, y: h - view.bounds.minY)
            }
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        try unwrap(image.pngData(), "screenshot unavailable: \(url.lastPathComponent)").write(to: url)
    }
    static func snap(_ view: UIView, _ file: String, header: String? = nil) throws { try saveSnapshot(view, to: LabMetrics.directory.appendingPathComponent(file), header: header) }
    private static func setComposer(_ composer: UITextView, text: String) {
        composer.text = text
        composer.delegate?.textViewDidChange?(composer)
    }
    /// Scrolling out of the viewport is fine. Clipping inside the bubble or its collection cell is not.
    private static func questionFits(_ text: String, in window: UIWindow) -> Bool {
        window.layoutIfNeeded()
        guard let field = first(UITextView.self, in: window, where: {
            $0.accessibilityIdentifier == "chat-question-text" && $0.text == text && $0.window === window && !$0.bounds.isEmpty
        }), field.isSelectable, !field.isScrollEnabled else { return false }
        let needed = field.sizeThatFits(CGSize(width: field.bounds.width, height: .greatestFiniteMagnitude))
        let frame = rect(field, in: window)
        guard frame.height + 1 >= needed.height, frame.width + 1 >= needed.width else { return false }
        for ancestor in sequence(first: field as UIView, next: { $0.superview }).dropFirst() {
            if ancestor is UICollectionView { return true }
            if ancestor.clipsToBounds || ancestor is UICollectionViewCell {
                guard rect(ancestor, in: window).insetBy(dx: -1, dy: -1).contains(frame) else { return false }
            }
        }
        return false
    }

    private static func submitComposer(_ composer: UITextView) throws {
        try require(composer.isFirstResponder || composer.becomeFirstResponder(), "composer did not receive keyboard focus")
        let acceptsReturn = composer.delegate?.textView?(composer, shouldChangeTextIn: NSRange(location: composer.text.utf16.count, length: 0), replacementText: "\n")
        try require(acceptsReturn != false, "Return intercepted instead of inserting a newline")
        let action = NSSelectorFromString("performWorkspaceCommand:")
        let send = UIKeyCommand(title: "发送问题", action: action, input: "\r", modifierFlags: .command, propertyList: AppShortcutID.submitAgentDraft.rawValue)
        try require(UIApplication.shared.sendAction(action, to: nil, from: send, for: nil), "send command did not reach the workspace")
    }
    private static func waitEditorReady(_ store: WorkspaceStore, noteID: String, seconds: Double = 20) async throws -> MarkdownWebView {
        try await until("note editor ready", seconds: seconds) {
            guard !store.activeNoteIsLoading, store.activeNoteItemID == noteID,
                  let ed = await editor(documentID: store.activeNoteEditorDocumentID) else { return false }
            return (try? await ed.evaluateJavaScript("Boolean(document.querySelector('.ProseMirror'))") as? Bool) == true
        }
        return try unwrap(await editor(documentID: store.activeNoteEditorDocumentID), "note editor unavailable")
    }
    private static func paneFadeValid(_ pane: PersistentPaneHost.Container, in window: UIWindow, expectedBottom: CGFloat) -> Bool {
        guard let fade = pane.layer.mask as? CAGradientLayer, let end = fade.locations?.dropLast().last, let colors = fade.colors as? [CGColor] else { return false }
        let bottom = pane.convert(CGPoint(x: 0, y: CGFloat(end.doubleValue) * pane.bounds.height), to: window).y
        return fade.frame == pane.bounds && fade.opacity == 1 && colors.first?.alpha == 0 && colors.last?.alpha == 1 && near(bottom, expectedBottom)
    }
    private static func chatExtendsUnderToolbar(_ chat: ConversationController, in w: UIWindow) -> Bool {
        near(rect(chat.collection, in: w).minY, 0) && near(chat.collection.adjustedContentInset.top, chat.collection.contentInset.top) && conversationReachesToolbar(chat)
    }
    private static func settingsMounted(in windows: [UIWindow]? = nil) -> Bool { (windows ?? allWindows()).contains { byID("settings-panel-viewport", in: $0) != nil } }
    private static func threePaneSplit(in controller: ConversationController) throws -> StableDocumentSplitView {
        guard let split = controller.view.window.flatMap({ first(StableDocumentSplitView.self, in: $0) }),
              split.dividerViews.count == 2, split.dividerViews.allSatisfy({ !$0.isHidden }) else { throw Failure("three-pane dividers unavailable") }
        return split
    }
    private static func fullScreenHover(in window: UIWindow) -> HoverPassThroughRegion.Probe? {
        first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "fullscreen-toolbar-hover" && !$0.bounds.isEmpty }
    }
    private static func run(_ steps: [Step], in window: UIWindow? = nil) async throws {
        for step in steps {
            switch step {
            case let .press(id, val):
                if val == nil { try await waitForControl(id) }
                _ = try await ui("press", id, value: val)
            case let .wait(id): try await waitForControl(id)
            case let .awaitEl(id, desc): try await until(desc) { try await el(id) != nil }
            case let .fill(id, val):
                try await waitForControl(id)
                _ = try await ui("fill", id, value: val)
            case let .shot(name): _ = try await ui("screenshot", name)
            case let .snap(name):
                window?.layoutIfNeeded()
                if let window { try snap(window, name + ".png") }
            case let .hover(id):
                try await waitForControl(id)
                _ = try await ui("hover", id)
            }
        }
    }

    // MARK: - Quit Save & Drag Profile

    static func runQuitSaveCheck(store: WorkspaceStore) async {
        guard !started else { return }
        started = true
        let path = store.workspaceDirectory.appendingPathComponent("quit-save.json"), marker = "【退出时完成笔记动作】"
        do {
            if CommandLine.arguments.contains("--verify-quit-save") {
                var result = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
                let payload = try StudySessionMessageFile.decoder().decode(
                    PersistedStudySessionMessages.self,
                    from: Data(contentsOf: StudySessionMessageFile.fileURL(sessionID: UUID(uuidString: result["chat_id"] as! String)!, in: store.workspaceDirectory)))
                let action = payload.messages.first { $0.id.uuidString == result["message_id"] as? String }?.actions.first
                let body = try String(contentsOfFile: result["note_path"] as! String, encoding: .utf8)
                try require(action?.id.uuidString == result["action_id"] as? String && action?.state == .executed
                    && body.components(separatedBy: marker).count == 2 && action?.resultContentDigest == WorkspaceStore.noteContentDigest(Data(body.utf8)),
                    "Quit left note content and action state inconsistent")
                result["status"] = "passed"
                try writeJSON(result, to: path)
                exit(0)
            }
            let courseID = try await store.createCourseInLibraryAsync(title: "退出保存检查")
            guard let chat = store.createStudySession(courseID: courseID),
                  let noteID = await store.createCourseNotebookNote(courseID: courseID, title: "退出保存笔记", markdown: "原始正文", revealInWorkspace: false),
                  let noteURL = store.importedItems.first(where: { $0.id == noteID })?.url else { throw Failure("Quit check could not create its isolated note") }
            store.associateStudySession(chat.id, with: [courseID])
            let action = AgentReplyAction(kind: .writeNote, targetItemID: noteID, proposedMarkdown: marker)
            let reply = AgentMessage(role: .assistant, text: "已确认的笔记动作", source: nil, actions: [action],
                                     origin: AgentReplyOrigin(requestID: UUID(), chatID: chat.id, courseID: courseID))
            store.appendAgentMessage(reply)
            try require(await store.flushPendingWorkspaceSaveAsync(), "Quit check initial save failed")
            let result = buildMeta().merging([
                "pid": ProcessInfo.processInfo.processIdentifier, "chat_id": chat.id.uuidString,
                "message_id": reply.id.uuidString, "action_id": action.id.uuidString, "note_path": noteURL.path, "status": "awaiting_quit"
            ]) { _, n in n }
            store.agentActionSaveCheck = {
                try? writeJSON(result, to: path)
                try? await sleep(2000)
            }
            await store.confirmAgentReplyAction(messageID: reply.id, actionID: action.id)
            store.agentActionSaveCheck = nil
        } catch {
            try? error.localizedDescription.write(to: path, atomically: true, encoding: .utf8)
            exit(1)
        }
    }

    static func runDragProfile(store: WorkspaceStore) async {
        guard !started else { return }
        started = true
        do {
            UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
            let panes = cliOption("--drag-panes=") ?? "agent-notes", full = CommandLine.arguments.contains("--drag-content=full")
            store.paneState.setDocumentPanes(reader: true, agent: panes != "reader-notes", notes: panes != "reader-agent")
            if full {
                let inputs = store.storageURL.deletingLastPathComponent().appendingPathComponent("DragInputs", isDirectory: true)
                try mkdir(inputs)
                func seed(_ name: String, body: String, asNotes: Bool) async throws -> StudyItem {
                    let u = inputs.appendingPathComponent(name)
                    try body.write(to: u, atomically: true, encoding: .utf8)
                    let items: [StudyItem] = await withCheckedContinuation { c in store.importFiles([u], markdownAsNotes: asNotes) { c.resume(returning: $0) } }
                    return try unwrap(items.first, "drag inputs")
                }
                let material = try await seed("拖动采样材料.txt", body: (0..<80).map(LabFixture.history).joined(separator: "\n\n"), asNotes: false)
                let note = try await seed("拖动采样笔记.md", body: "# 拖动采样笔记\n\n" + (0..<40).map(LabFixture.history).joined(separator: "\n\n"), asNotes: true)
                store.openCourseNote(note.id)
                _ = try await waitEditorReady(store, noteID: note.id, seconds: 60)
                store.select(itemID: material.id)
                try await sleep(1500)
            }
            try require(store.createStudySession(courseID: nil) != nil, "session")
            let history = (0..<240).map { AgentMessage(role: $0 % 4 == 0 ? .user : .assistant, text: LabFixture.history($0), source: nil) }
            store.messages = history
            try await until("history displayed", seconds: 60) {
                conversation()?.messages.count == 240 && conversation()?.messages.last?.id == history.last?.id.uuidString
            }
            let controller = conversation()!
            if panes == "reader-notes" { try await sleep(400) }
            let split = try unwrap((controller.view.window ?? allWindows().first).flatMap { first(StableDocumentSplitView.self, in: $0) }, "split")
            if CommandLine.arguments.contains("--pane-open-check") {
                store.paneState.showNotes = false
                try await sleep(700)
                let d = split.dividerViews[0]
                d.onDragStart?()
                d.onDragChange?(-160)
                d.onDragEnd?(0)
                try await sleep(700)
                let before = [WorkspacePaneRole.reader, .agent].map { split.roleHosts[$0]!.frame.width }
                store.paneState.showNotes = true
                try await sleep(900)
                let after = [WorkspacePaneRole.reader, .agent, .notes].map { split.roleHosts[$0]!.frame.width }
                let rb = before[0] / before[1], ra = after[0] / after[1], passed = abs(rb - ra) < 0.05 && abs(rb - 1) > 0.2
                try writeJSON(["before": before.map(Double.init), "after": after.map(Double.init), "ratio_before": Double(rb), "ratio_after": Double(ra), "passed": passed],
                              to: LabMetrics.directory.appendingPathComponent("pane-open.json"))
                exit(passed ? 0 : 1)
            }
            try require(split.dividerViews.count == 2, "dividers")
            try await sleep(600)
            controller.collection.contentOffset.y = controller.collection.contentSize.height / 3
            controller.collection.layoutIfNeeded()
            try await sleep(600)
            let divider = split.dividerViews[panes == "agent-notes" ? 1 : 0], metrics = controller.metrics
            metrics.checks["drag_panes"] = panes
            let amplitude = cliOption("--drag-amplitude=").flatMap(Double.init) ?? 140, hz = cliOption("--drag-hz=").flatMap(Double.init) ?? 60
            let themeBefore = controller.store.themeRevision
            var widths: [CGFloat] = [], hostTimes: [String: [Double]] = [:]
            for (role, host) in split.roleHosts { host.layoutTiming = { hostTimes[role.rawValue, default: []].append($0 * 1000) } }
            defer { split.roleHosts.values.forEach { $0.layoutTiming = nil } }
            let savedAux = controller.auxiliaryView
            if CommandLine.arguments.contains("--drag-nofooters") {
                controller.auxiliaryView = nil
                controller.collection.reloadData()
                try await sleep(300)
            }
            defer { controller.auxiliaryView = savedAux }
            let sampler = DragSampler(name: "product_drag", metrics: metrics)
            sampler.start()
            defer { sampler.stop() }
            divider.onDragStart?()
            let started = CACurrentMediaTime()
            var (frames, deadline) = (0, ContinuousClock.now)
            while CACurrentMediaTime() - started < 20.0 {
                divider.onDragChange?(-amplitude * sin((CACurrentMediaTime() - started) * 2 * .pi / 1.2) + CGFloat(frames % 3))
                widths.append(controller.bodyWidth)
                frames += 1
                deadline += .microseconds(Int64(1_000_000 / hz))
                try await Task.sleep(until: deadline, clock: .continuous)
            }
            divider.onDragChange?(0)
            divider.onDragEnd?(0)
            try await sleep(800)
            sampler.stop()
            for (k, vals) in hostTimes { vals.forEach { metrics.record("product_drag_host_\(k)_layout_ms", $0) } }
            metrics.checks["drag_content"] = full ? "full" : "empty"
            for (k, v) in [("hz", hz), ("events", Double(frames)), ("amplitude", amplitude),
                           ("theme_changes", Double(controller.store.themeRevision - themeBefore)),
                           ("body_width_min", Double(widths.min() ?? 0)), ("body_width_max", Double(widths.max() ?? 0)),
                           ("messages", Double(controller.messages.count))] { metrics.record("product_drag_\(k)", v) }
            _ = try metrics.write(controller: controller)
            exit(0)
        } catch {
            try? error.localizedDescription.write(to: LabMetrics.directory.appendingPathComponent("drag-profile-failure.txt"), atomically: true, encoding: .utf8)
            exit(1)
        }
    }

    @MainActor private final class DragSampler: NSObject {
        private var observer: CFRunLoopObserver?, link: CADisplayLink?, turnStart: (wall: CFTimeInterval, cpu: Double)?, previous: CFTimeInterval?
        private let name: String, metrics: LabMetrics
        init(name: String, metrics: LabMetrics) { (self.name, self.metrics) = (name, metrics) }
        private static func cpuSeconds() -> Double {
            var info = thread_basic_info(), count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let thread = mach_thread_self()
            defer { mach_port_deallocate(mach_task_self_, thread) }
            let res = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) } }
            return res == KERN_SUCCESS ? Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000 : 0
        }
        func start() {
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, activity in
                guard let self else { return }
                if activity == .afterWaiting { turnStart = (CACurrentMediaTime(), Self.cpuSeconds()) }
                else if let s = turnStart {
                    let wall = (CACurrentMediaTime() - s.wall) * 1000, cpu = (Self.cpuSeconds() - s.cpu) * 1000
                    metrics.record("product_drag_turn_wall_ms", wall)
                    if wall > 20 {
                        metrics.record("product_drag_long_turn_wall_ms", wall)
                        metrics.record("product_drag_long_turn_cpu_ms", cpu)
                    }
                    turnStart = nil
                }
            }
            if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        }
        func stop() {
            link?.invalidate()
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            (link, observer) = (nil, nil)
        }
        @objc private func tick() {
            let now = CACurrentMediaTime()
            if let previous { metrics.record("\(name)_display_callback_interval_ms", (now - previous) * 1000) }
            previous = now
        }
    }

    // MARK: - Update Popover Input Checks

    private final class UpdatePopoverInputState: ObservableObject {
        @Published var showing = true
        var actions = 0, clickedWhilePresented = false
    }

    private struct UpdatePopoverInputView: View {
        @ObservedObject var state: UpdatePopoverInputState
        var body: some View {
            Button("更新浮窗输入检查") {
                (state.clickedWhilePresented, state.actions, state.showing) = (state.showing, state.actions + 1, false)
            }
            .buttonStyle(.plain).frame(width: 120, height: 30).contentShape(Rectangle())
            .background {
                UpdateNotesPopover(isPresented: $state.showing, content: WeiBeiUpdateNotesPanel(
                    update: WeiBeiAvailableUpdate(version: "0.0.3", releaseNotesLines: ["## 修复", "更新说明展开时，点击按钮直接执行操作。"],
                                                  informationOnly: false, informationURL: nil)))
            }
        }
    }

    private static func verifyPopoverPhases(state: UpdatePopoverInputState, label: String, click: (String) async throws -> Void) async throws {
        for phase in ["initial", "reopened"] {
            (state.showing, state.clickedWhilePresented) = (true, false)
            try await until("update notes presented from \(label) (\(phase))") { bridge.updateNotesVisibleForCheck() }
            let expected = state.actions + 1
            try await click(phase)
            try await until("first pointer click reaches \(label) update action (\(phase))") { state.actions == expected }
            try require(state.clickedWhilePresented, "\(label) update notes dismissed before action")
            try await until("\(label) update notes close after action (\(phase))") { !bridge.updateNotesVisibleForCheck() }
        }
    }

    private static func verifyUpdateToolbar(_ store: WorkspaceStore, window: UIWindow, endpoint: String) async throws -> [String: CGFloat] {
        let toolbar = try unwrap(window.windowScene?.titlebar?.toolbar, "workspace toolbar unavailable")
        let updates = AppDelegate.updates, center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let button = "workspace-update"
        func state() -> [String: String] { bridge.toolbarAutoHideStateForCheck(toolbar: toolbar) }
        func release(_ path: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: URL(string: endpoint + "/" + path)!)
            try require((response as? HTTPURLResponse)?.statusCode == 204, "update fixture unavailable")
        }
        func width(_ stage: String, largerThan previous: CGFloat) async throws -> CGFloat {
            let host = try unwrap(toolbarItems(in: toolbar).first { $0.itemIdentifier.rawValue == "weibei.navigation" }?.uiView as? CatalystTopBar.HostingView, "navigation missing")
            try await until("navigation fits \(stage) in UIKit and AppKit") {
                let ideal = host.sizeThatFits(UIView.layoutFittingExpandedSize).width
                return ideal > previous && near(host.bounds.width, ideal)
                    && near(CGFloat(Double(state()["navigation_width"] ?? "") ?? 0), ideal)
            }
            return host.bounds.width
        }
        try await sendWorkspacePointer(to: center)
        try await until("hidden three-button navigation") { state()["all_hidden"] == "true" }
        let before = try await width("initial controls", largerThan: 0)
        let viewport = state()["content_layout_rect"]
        try require(!updates.showsToolbarControl, "update appeared before feed delivery")
        try await release("publish-update")
        try await until("background discovery reveals toolbar") { updates.status == .available && state()["all_shown"] == "true" }
        let badge = try await width("badge", largerThan: before)
        try require(near(badge - before, 30) && !bridge.updateNotesVisibleForCheck(), "unexpected badge size or unsolicited notes")
        try await run([.shot("Update offered")])
        try await until("discovery yields to auto-hide") { state()["all_hidden"] == "true" }
        _ = try await ui("check-updates", store.ui("检查更新…", "Check for Updates…"))
        try await until("menu reveals existing update") { state()["all_shown"] == "true" }
        try require(updates.status == .available && !updates.isBusy && !bridge.updateNotesVisibleForCheck(), "recheck lost the update or opened notes")
        let location = try await ui("control-center", button)
        guard let x = location["window_x"] as? Double, let y = location["window_y"] as? Double else { throw Failure("badge location unavailable") }
        try await until("menu focus yields to auto-hide") { state()["all_hidden"] == "true" }
        // A single move must reveal the controls and open notes even if the
        // pointer then stays still. Don't send a second hover after the fade.
        try await sendWorkspacePointer(to: CGPoint(x: x, y: y))
        try await until("stationary pointer over hidden badge opens notes") {
            state()["all_shown"] == "true" && bridge.updateNotesVisibleForCheck()
        }
        try await run([.shot("Update notes")])
        _ = try await ui("click-control-center", button)
        try await until("first click downloads real bytes with notes closed") {
            updates.status == .downloading && (updates.downloadProgress ?? 0) > 0 && !bridge.updateNotesVisibleForCheck()
        }
        let progress = try await width("progress", largerThan: badge)
        try await run([.shot("Update progress")])
        try await release("finish-download")
        try await until("Sparkle prepared the archive", seconds: 60) { updates.status == .ready || updates.status == .failed }
        try require(updates.status == .ready, updates.errorDescription ?? "update not prepared")
        let ready = try await width("install choice", largerThan: badge)
        try require(state()["content_layout_rect"] == viewport, "update moved reading area")
        try await run([.shot("Update ready")])
        try await sendWorkspacePointer(to: center)
        store.presentCourseWorkspace()
        defer { store.dismissCourseWorkspace() }
        try await until("course page replaces native toolbar") { !toolbar.isVisible }
        try await run([.hover(button)])
        try await until("course header opens update notes") { bridge.updateNotesVisibleForCheck() }
        try await run([.shot("Course update notes")])
        try await sendWorkspacePointer(to: center)
        try await until("course notes dismissed") { !bridge.updateNotesVisibleForCheck() }
        return ["before": before, "badge": badge, "progress": progress, "ready": ready]
    }

    private static func verifyUpdatePopoverInput() async throws {
        guard let toolbar = workspaceToolbar(),
              let item = toolbarItems(in: toolbar).first(where: { $0.itemIdentifier.rawValue == "weibei.navigation" }),
              let host = item.uiView as? CatalystTopBar.HostingView else { throw Failure("update popover toolbar unavailable") }
        try await revealToolbar(toolbar, error: "update toolbar hover unavailable")
        let original = host.controller.rootView, state = UpdatePopoverInputState()
        host.update(AnyView(UpdatePopoverInputView(state: state)))
        defer { host.update(original) }
        try await verifyPopoverPhases(state: state, label: "toolbar") { _ in
            try require(host.controller.presentedViewController == nil, "update reading panel installed a modal input layer")
            let receipt = bridge.postToolbarClickForCheck(toolbar: toolbar, itemIdentifier: "weibei.navigation", xFraction: 0.5, yFraction: 0.5, activateWindow: false, routeThroughWorkspace: true)
            try require(receipt["queued"] == "true", "update pointer event unavailable")
        }
    }

    private static func verifyUpdatePopoverPageInput(store: WorkspaceStore) async throws -> [String: Any] {
        guard !store.courseWorkspacePresented, let window = conversation()?.view.window,
              let root = window.rootViewController, let toolbar = window.windowScene?.titlebar?.toolbar else {
            throw Failure("update notes page window unavailable")
        }
        let state = UpdatePopoverInputState(), host = CatalystTopBar.HostingView(index: 0, content: AnyView(UpdatePopoverInputView(state: state)))
        defer {
            host.tearDown()
            host.removeFromSuperview()
            store.dismissCourseWorkspace()
        }
        store.presentCourseWorkspace()
        try await until("course page hides the original native toolbar") { !toolbar.isVisible }
        root.view.layoutIfNeeded()
        host.frame = CGRect(x: 32, y: root.view.safeAreaInsets.top + 24, width: 120, height: 30)
        root.view.addSubview(host)
        var receipts: [String: Any] = ["course_workspace_presented": store.courseWorkspacePresented]
        try await verifyPopoverPhases(state: state, label: "page") { phase in
            var receipt = bridge.clickUpdateNotesPageSourceForCheck()
            receipt["uikit_window_bounds"] = NSCoder.string(for: window.bounds)
            receipts[phase] = receipt
            try require(receipt["queued"] == "true" && receipt["toolbar_visible"] == "false"
                && receipt["native_source_bounds"].map { NSCoder.cgRect(for: $0).size == window.bounds.size } == true,
                "update notes page anchor does not match the original viewport: \(receipt)")
        }
        return receipts
    }

    // MARK: - Main Business Round Trip

    static func run(store: WorkspaceStore, endpoint: String) async {
        guard !started else { return }
        started = true
        let scenario = Bundle.main.object(forInfoDictionaryKey: "WeiBeiAcceptanceScenario") as? String ?? "all"
        let root = store.storageURL.deletingLastPathComponent(), resultURL = root.appendingPathComponent("business-check.json")
        var result: [String: Any] = buildMeta().merging([
            "bundle_id": Bundle.main.bundleIdentifier ?? "", "platform": "Mac Catalyst", "scenario": scenario,
            "configuration": "Release", "checks": [String: String]()
        ]) { _, n in n }
        var checks: [String: String] = [:]

        func write(_ status: String) throws {
            (result["checks"], result["status"], result["recorded_at"]) = (checks, status, ISO8601DateFormatter().string(from: Date()))
            let resizeEvents = bridge.floatingResizeEventsForCheck()
            if !resizeEvents.isEmpty { result["floating_resize_events"] = resizeEvents }
            result["floating_resize_capture_state"] = bridge.floatingResizeStateForCheck()
            try writeJSON(result, to: resultURL)
        }
        func check(_ name: String, _ value: Bool) throws {
            checks[name] = value ? "passed" : "failed"
            try write("running")
            try require(value, name)
        }
        func checkStep(_ name: String, _ work: () async throws -> Void) async throws {
            try await work()
            try check(name, true)
        }
        func checkUntil(_ name: String, _ desc: String, seconds: Double = 20, _ ready: () async throws -> Bool) async throws {
            try await until(desc, seconds: seconds, ready)
            try check(name, true)
        }
        func flushNote(_ persistedNote: URL, marker: String, requireSnapshot: Bool = false) async throws -> Bool {
            let captured = await store.freshActiveNoteEditorSnapshot()
            await store.flushPendingNotePersistenceAsync(flushWorkspace: false)
            let content = try String(contentsOf: persistedNote, encoding: .utf8)
            return (!requireSnapshot || captured) && content.contains(marker)
        }
        func clickToolbar(_ controlID: String) async throws {
            let scene = try unwrap(allScenes().first { $0.titlebar?.toolbar?.identifier == "weibei.workspace" }, "toolbar pointer target unavailable")
            let toolbar = try unwrap(scene.titlebar?.toolbar, "toolbar pointer target unavailable")
            let window = try unwrap(scene.keyWindow, "toolbar pointer target unavailable")
            try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.safeAreaInsets.top / 2))
            try await until("native toolbar reveals before clicking " + controlID) {
                bridge.toolbarAutoHideStateForCheck(toolbar: toolbar)["all_shown"] == "true"
            }
            try await run([.press(controlID)])
        }
        func verifyAutoHide(in window: UIWindow, name: String) async throws -> [String: Any] {
            guard let scene = window.windowScene, let titlebar = scene.titlebar, let toolbar = titlebar.toolbar else { throw Failure("toolbar unavailable") }
            let inFullScreen = scene.isFullScreen, fsHover = fullScreenHover(in: window), fsFrame = fsHover.map { rect($0, in: window) }
            if inFullScreen { try require(titlebar.autoHidesToolbarInFullScreen && toolbar.items.isEmpty && fsFrame != nil, "system and workspace toolbars are not separated") }
            let panes = visiblePanes(in: window), hosts = panes.flatMap(\.subviews).compactMap { $0 as? CatalystHostingView }
            try require(hosts.count == 3, "three reading panes unavailable")
            let scrollViews = hosts.flatMap { descendants(UIScrollView.self, in: $0) }
            let initialFrames = hosts.map { rect($0, in: window) }, initialOffsets = scrollViews.map(\.contentOffset)
            let toolbarBottom = fsFrame?.maxY ?? window.safeAreaInsets.top
            var states: [[String: String]] = []
            for inside in [false, true, false] {
                try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: inside ? toolbarBottom / 2 : window.bounds.midY))
                if inFullScreen, let fsHover {
                    try await until("\(name) in-content hover \(inside)") { fsHover.toolbarVisible == inside }
                } else {
                    try await until("\(name) toolbar \(inside ? "reveals" : "hides")") {
                        let st = bridge.toolbarAutoHideStateForCheck(toolbar: toolbar)
                        return st[inside ? "all_shown" : "all_hidden"] == "true" && st[inside ? "window_buttons_shown" : "window_buttons_hidden"] == "true"
                            && st["toolbar_visible"] == "true" && st["hover_attached"] == "true"
                    }
                }
                states.append(bridge.toolbarAutoHideStateForCheck(toolbar: toolbar))
                try require(hosts.map { rect($0, in: window) } == initialFrames && scrollViews.map(\.contentOffset) == initialOffsets, "reading viewport moved during toolbar hover")
                try require(panes.allSatisfy { paneFadeValid($0, in: window, expectedBottom: inFullScreen ? max(window.safeAreaInsets.top, $0.fullScreenToolbarHeight) : window.safeAreaInsets.top) },
                            "toolbar reading gradient disappeared during hover")
            }
            var readerHover = try await verifyReaderToolbarHover(store, in: window, toolbarBottom: toolbarBottom)
            let marks = ["READ", "CHAT", "NOTE"]
            let probes = try marks.map { mark in
                try unwrap(first(HoverPassThroughRegion.Probe.self, in: window) {
                    $0.accessibilityIdentifier == "\(mark)-title-hover" && !$0.bounds.isEmpty
                }, "\(mark) hover target is missing")
            }
            let rows = probes.map { rect($0, in: window) }, pixel = 1 / window.traitCollection.displayScale
            try require(rows.allSatisfy { abs($0.minY - rows[0].minY) <= pixel && abs($0.height - rows[0].height) <= pixel },
                        "Pane activation rows are misaligned: \(rows)")
            // Compare the rendered lettering, not just transparent hit rectangles.
            var centers = [Double]()
            for (index, mark) in marks.enumerated() {
                let row = rows[index]
                try await sendWorkspacePointer(to: CGPoint(x: row.midX, y: row.midY))
                try await until("the pointer reveals \(mark) alone") {
                    probes.enumerated().allSatisfy { $0.element.toolbarVisible == ($0.offset == index) }
                }
                centers.append(try await verifyTitleCenter(mark, row: row, tolerance: pixel))
            }
            try require(centers.allSatisfy { abs($0 - centers[0]) <= Double(pixel) }, "Pane labels are misaligned: \(centers)")
            readerHover["visible_label_centers"] = centers
            try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.bounds.midY))
            try await until("all pane headers release the document") { probes.allSatisfy { $0.toolbarVisible == false } }
            try require(hosts.map { rect($0, in: window) } == initialFrames && scrollViews.map(\.contentOffset) == initialOffsets, "reading viewport moved during the toolbar handoff")
            try check(name, Set(states.compactMap { $0["content_layout_rect"] }).count == 1)
            return readerHover
        }

        do {
            try mkdir(LabMetrics.directory)
            if scenario == "reading" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                if store.courseLibraryRootURL == nil { store.bootstrapDefaultLibraryIfNeeded() }
                let lecture = root.appendingPathComponent("采样与混叠.pdf")
                let outline = root.appendingPathComponent("课前练习.txt")
                try "记录每一帧中车轮转过的角度。".write(to: outline, atomically: true, encoding: .utf8)
                let sheet = CGRect(x: 0, y: 0, width: 640, height: 860)
                try UIGraphicsPDFRenderer(bounds: sheet).writePDF(to: lecture) { context in
                    for page in 1...2 {
                        context.beginPage()
                        func printLine(_ s: String, x: CGFloat = 60, y: CGFloat, size: CGFloat = 15, bold: Bool = false) {
                            let font = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
                            (s as NSString).draw(at: CGPoint(x:x,y:y), withAttributes: [.font:font, .foregroundColor:UIColor(white:0.14,alpha:1)])
                        }
                        printLine("信号与系统       /       第一章                                    课堂讲义     ·     0\(page)",y:26,size:12)
                        printLine(page == 1 ? "从一只车轮理解采样" : "看不见的整圈去了哪里？",y:64,size:27,bold:true)
                        printLine("连续转动的车轮，每隔一段时间才会被相机记录一次。",y:122)
                        printLine("观察以下三帧，试着判断辐条转向。",y:152)
                        for (i,angle) in [0,350,340].enumerated() {
                            let center = CGPoint(x:132+CGFloat(i)*184,y:274)
                            let pen = context.cgContext
                            pen.saveGState()
                            pen.setLineWidth(1.5)
                            pen.setStrokeColor(UIColor(white:0.28,alpha:1).cgColor)
                            pen.strokeEllipse(in: CGRect(x:center.x-56,y:center.y-56,width:112,height:112))
                            pen.setStrokeColor(UIColor(red:0.14,green:0.36,blue:0.28,alpha:1).cgColor)
                            pen.setLineWidth(4)
                            pen.move(to:center)
                            let a = CGFloat(angle) * .pi / 180
                            pen.addLine(to: CGPoint(x:center.x+sin(a)*54,y:center.y-cos(a)*54))
                            pen.strokePath()
                            pen.restoreGState()
                            printLine("第 \(i+1) 帧",x:center.x-22,y:354,size:14)
                        }
                        printLine("一、选择参考点",y:424,size:18,bold:true)
                        printLine("同一根辐条每帧顺时针前进 350°，看上去就像逆时针后退 10°。",y:462)
                        printLine("如果只知道画面中的位置，可能的真实转速有多少种？",y:492)
                        printLine("二、改变拍摄频率",y:560,size:18,bold:true)
                        printLine("把每秒拍摄的画面数增加一倍。现在还会看到车轮倒转吗？",y:598)
                    }
                }
                let a = try await importHoverMaterial(outline, into: store)
                let b = try await importHoverMaterial(lecture, into: store)
                store.openContextualItem(a.id, kind:.material)
                store.openContextualItem(b.id, kind:.material)
                store.paneState.setDocumentPanes(reader:true,agent:false,notes:false)
                let path = LabMetrics.directory
                func current() -> ReaderPDFView? {
                    allWindows().compactMap { w in first(ReaderPDFView.self, in:w) { isVisible($0,in:w) && $0.document?.pageCount == 2 } }.first
                }
                try await until("PDF reader and two open documents") { current()?.currentPage != nil && store.readerTabMaterials.count >= 2 }
                let host = try unwrap(current()?.window, "missing PDF window")
                let scene = try unwrap(host.windowScene, "missing PDF scene")
                var placementEvents = [[String: CGFloat]]()
                let readerStart = CACurrentMediaTime()
                let tracking = current()?.documentView?.ancestor(of: UIScrollView.self)?.observe(\.contentOffset) { [weak pdf=current()] s, _ in
                    MainActor.assumeIsolated {
                        if let pdf, let page = pdf.document?.page(at: 0), placementEvents.count < 50 {
                            let origin = pdf.convert(page.bounds(for:pdf.displayBox),from:page).minY
                            placementEvents.append(["ms":(CACurrentMediaTime() - readerStart) * 1000,"scroll":s.contentOffset.y,
                                                    "inset":s.adjustedContentInset.top,"page":origin])
                        }
                    }
                }
                defer { tracking?.invalidate() }
                func picture(_ name:String) throws {
                    try snap(host,"onboarding-" + name + ".png")
                    if let start = Double((try? String(contentsOf:path.appendingPathComponent("demo-running"), encoding:.utf8)) ?? "") {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                func pdfPositions(_ name:String) async throws {
                    try await sendWorkspacePointer(to: CGPoint(x:host.bounds.midX,y:host.bounds.midY))
                    func heading() -> HoverPassThroughRegion.Probe? {
                        first(HoverPassThroughRegion.Probe.self,in:host) { $0.accessibilityIdentifier == "READ-title-hover" && !$0.bounds.isEmpty }
                    }
                    try await until("READ ready at top of PDF") { current()?.currentPage != nil && heading()?.toolbarVisible == false && fullScreenHover(in:host)?.toolbarVisible != true }
                    let pdf = try unwrap(current(),"PDF gone")
                    let page = try unwrap(pdf.document?.page(at:0),"no first page")
                    let line = try unwrap(page.selection(for:NSRange(location:0,length:5)),"no selectable first line")
                    let title = try unwrap(heading(),"missing READ")
                    func lineBox() -> CGRect { pdf.convert(pdf.convert(line.bounds(for:page),from:page),to:host) }
                    let frame = rect(title,in:host), point = CGPoint(x:frame.midX,y:frame.midY)
                    let before = lineBox()
                    try picture("pdf-" + name + "-rest")
                    try await sendWorkspacePointer(to:point)
                    try await until("document title and both tabs visible") { title.toolbarVisible == true && title.bounds.height > frame.height }
                    let active = rect(title,in:host)
                    let now = lineBox()
                    let scroll = pdf.documentView?.ancestor(of: UIScrollView.self)
                    let geometry: [String: CGFloat] = ["title":active.maxY, "before":before.minY,"after":now.minY,
                        "page":pdf.convert(pdf.convert(page.bounds(for:pdf.displayBox),from:page),to:host).minY,
                        "scroll": scroll?.contentOffset.y ?? -999, "adjusted":scroll?.adjustedContentInset.top ?? -999, "inset":scroll?.contentInset.top ?? -999]
                    result[name + "_geometry"] = geometry
                    let placement: [String: CGFloat] = ["scale":pdf.titleScale ?? -1,
                        "expected":scroll.map { CatalystPaneToolbarPlacement.documentTop(in: $0,titleScale:pdf.titleScale) } ?? -1,
                        "root":rect(pdf,in:host).minY,"viewport":scroll.map { rect($0,in:host).minY } ?? -1,
                        "in_tree":scroll?.isDescendant(of:pdf) == true ? CGFloat(1) : CGFloat(0)]
                    result[name + "_layout"] = placement
                    result[name + "_mode"] = pdf.displayMode.rawValue
                    result["first_page_placements"] = placementEvents
                    try write("running")
                    try picture("pdf-" + name)
                    try check(name + "_top_and_steady", now.minY >= active.maxY && now.maxY < host.bounds.height && abs(now.minY - before.minY) < 1)
                    _ = try await ui("click-control-center","contextual-material-list-button")
                    try await until("first click opens material selector") { store.materialPickerPresented }
                    try picture("pdf-" + name + "-list")
                    _ = try await ui("escape-key","SceneWindow")
                    try await until("Esc returns to the same PDF") { !store.materialPickerPresented && current()?.currentPage == page }
                    try await sendWorkspacePointer(to:CGPoint(x:host.bounds.midX,y:host.bounds.midY))
                    try await until("header releases PDF") { heading()?.toolbarVisible == false }
                    try check(name + "_picker_esc", store.selectedItemID == b.id && abs(lineBox().minY - before.minY) < 1)
                    try picture("pdf-" + name + "-return")
                    if name == "fullscreen" {
                        _ = try await ui("pdf-wheel-down","SceneWindow")
                        try await until("page margin scrolls away with the first page") { lineBox().maxY < 0 }
                        try await until("page settles") { scroll?.isDecelerating == false && scroll?.isDragging == false }
                        try picture("pdf-scroll")
                        let scrolled = lineBox().minY
                        result["after_wheel"] = scrolled
                        try write("running")
                        try await sendWorkspacePointer(to: point)
                        try await until("reveal title after scrolling") { heading()?.toolbarVisible == true }
                        try check("scrolled_hover_stays", abs(lineBox().minY - scrolled) < 1)
                        try await sendWorkspacePointer(to:CGPoint(x:host.bounds.midX,y:host.bounds.midY))
                        _ = try await ui("pdf-wheel-up","SceneWindow")
                        try await checkUntil("scroll_back_to_start","return to exact first line") { abs(lineBox().minY - before.minY) < 1 }
                        result["after_scroll_up"] = lineBox().minY
                        try picture("pdf-top-restored")
                    }
                }
                try await pdfPositions("windowed")
                result["fullscreen"] = try await enterWorkspaceFullScreen(scene)
                try await until("workspace toolbar in full screen") { fullScreenHover(in:host) != nil }
                try Data().write(to:path.appendingPathComponent("demo-start"))
                try await until("recording active") { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-running").path) }
                try await pdfPositions("fullscreen")
                try Data().write(to:path.appendingPathComponent("demo-stop"))
                try await until("saved PDF recording") { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-done").path) }
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "lookup" || scenario == "excerpt" || scenario == "sources" || scenario == "memory" || scenario == "styles" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                if store.courseLibraryRootURL == nil { store.bootstrapDefaultLibraryIfNeeded() }
                store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
                store.focus(.agent)
                let mainID = try unwrap(store.createStudySession(courseID: nil)?.id, "missing study session")
                store.setAgentProviderID(.custom)
                store.updateAgentBaseURL(endpoint)
                store.setAgentAuthMethod(.apiKey)
                store.updateModelName("catalyst-local-check")
                try require(AgentAccountService.shared.startAPIKeyLogin("catalyst-test-only", provider: .custom, baseURL: endpoint), "fixture credentials")
                try await until("client connected to local service") { conversation()?.view.window != nil && AgentProviderReadiness.isReadyToChat(for: store) }
                let window = try unwrap(conversation()?.view.window, "missing chat window")
                try await until("main composer mounted") { first(Composer.self, in: window) { $0.bounds.height > 0 } != nil }
                let composer = try unwrap(first(Composer.self, in: window) { $0.bounds.height > 0 }, "missing composer")
                let path = LabMetrics.directory
                func mark(_ name: String) throws { try Data().write(to: path.appendingPathComponent(name)) }
                func picture(_ name: String, in target: UIWindow? = nil) throws {
                    let target = target ?? window
                    target.layoutIfNeeded()
                    try snap(target, "onboarding-" + name + ".png")
                    if let time = try? String(contentsOf: path.appendingPathComponent("demo-running"), encoding: .utf8), let start = Double(time) {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                if scenario == "styles" {
                    let course = try await store.openSampleCourse()
                    let original = try unwrap(store.selectedMaterialItem, "sample material missing")
                    let note = try unwrap(store.activeNoteItem, "sample note missing")
                    let excerpts = store.excerpts(in:course)
                    let excerpt = try unwrap(excerpts.first { $0.documentAnchor?.pdf?.pageIndex == 1 }, "sample excerpt missing")
                    let wave = StudySession(title:"方波边缘的过冲",relatedCourseIDs:[course],messageCount:2)
                    let scale = StudySession(title:"傅里叶的想法",relatedCourseIDs:[course],messageCount:2)
                    for (session,ask,answer) in [(wave,"为什么波峰超过了方波？","在跳变附近，各个频率的分量相加，会越过原来的高度。"),
                                                (scale,"怎样把复杂的波形拆开？","先看变化最慢的一项，再逐步加上频率更高的正弦波。")] {
                        let content = [AgentMessage(role:.user,text:ask,source:nil), AgentMessage(role:.assistant,text:answer,source:nil)]
                        let url = StudySessionMessageFile.fileURL(sessionID:session.id,in:store.workspaceDirectory)
                        try mkdir(url.deletingLastPathComponent())
                        try StudySessionMessageFile.encoder().encode(PersistedStudySessionMessages(sessionID:session.id,messages:content)).write(to:url,options:.atomic)
                        store.studySessions.append(session)
                    }
                    let editor = try await waitEditorReady(store, noteID:note.id,seconds:90)
                    try await until("open sample book",seconds:60) { editor.window === window && first(ReaderPDFView.self,in:window){ $0.document != nil && isVisible($0,in:window) } != nil }
                    try mark("demo-start")
                    try await until("record sample course interactions",seconds:90) { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-running").path) }
                    store.presentCourseWorkspace(.sessions,selecting:scale.id.uuidString,courseID:course)
                    try await checkUntil("course_rows","both course conversations are visible",seconds:60) {
                        let state = try await ui("study-surface","SceneWindow")
                        result["course_frame"] = state
                        return state["first"] as? Bool == true && state["second"] as? Bool == true
                    }
                    try picture("course-conversations")
                    _ = try await ui("click-control-center","course-entry",value:wave.title)
                    try await checkUntil("open_other_course_chat","one click continues the selected course conversation",seconds:45) {
                        !store.courseWorkspacePresented && store.activeStudySessionID == wave.id && store.messages.first?.text == "为什么波峰超过了方波？"
                    }
                    try await until("chat ready for reading") { store.messages.last.flatMap { conversation(containing:$0.id) }?.collection.window === window }
                    try picture("course-continued")
                    store.openExcerptBook(courseID:course,at:excerpt.id)
                    try await checkUntil("excerpt_text_and_remark","actual excerpt and remark in the sheet",seconds:60) {
                        let state = try await ui("study-surface","SceneWindow")
                        result["excerpt_frame"] = state
                        return state["quote"] as? Bool == true && state["remark"] as? Bool == true
                    }
                    try picture("course-excerpts")
                    let screen = try await ui("pdf-window","excerpts")
                    let source = try unwrap(screen["image"] as? String,"missing window")
                    try Data(contentsOf:URL(fileURLWithPath:source)).write(to:path.appendingPathComponent("onboarding-course-sheet.png"))
                    _ = try await ui("escape-key","SceneWindow")
                    try await checkUntil("close_keeps_context","closing the book restores the same workspace") {
                        !store.excerptBookPresented && store.activeStudySessionID == wave.id && store.selectedMaterialItem?.id == original.id && store.activeNoteItem?.id == note.id && store.excerpts(in:course).map(\.id) == excerpts.map(\.id)
                    }
                    try picture("course-closed")
                    try mark("demo-stop")
                    try await until("finish actual recording"){ FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-done").path) }
                    try write("diagnostic_passed")
                    return exitIfRequested(0)
                }
                if scenario == "memory" {
                    let course = try await store.createCourseInLibraryAsync(title: "信号与系统")
                    let original = AgentMessage(role: .user, text: "相邻两帧里，怎么确认辐条到底转了几圈？", source: nil)
                    let answer = AgentMessage(role: .assistant, text: "只看这两帧，无法区分相差整圈的转动。要判断圈数，可以增加采样频率，或者先知道转速上限。", source: nil)
                    var messages = [original, answer]
                    for i in 1...12 {
                        messages.append(.init(role:.user, text:"第 \(i) 次实验的相机每秒拍 \(i*10) 帧，时间间隔是多少？",source:nil))
                        messages.append(.init(role:.assistant, text:"两帧之间相隔 1/\(i*10) 秒。比较这一段时间内辐条转过的角度。",source:nil))
                    }
                    let session = StudySession(title:"车轮转动的圈数",relatedCourseIDs:[course],messageCount:messages.count)
                    let file=StudySessionMessageFile.fileURL(sessionID:session.id,in:store.workspaceDirectory)
                    try mkdir(file.deletingLastPathComponent())
                    try StudySessionMessageFile.encoder().encode(PersistedStudySessionMessages(sessionID: session.id,messages: messages)).write(to:file,options:.atomic)
                    store.studySessions.append(session)
                    let target = LearningMemoryEntry(kind: .confusion, text:"相邻两帧之间可能藏着整圈，好奇如何确定转动方向。", evidence:"辐条的旋转", origin:.agentInference, sessionID:session.id,messageID:original.id)
                    let unrelated = LearningMemoryEntry(kind:.confusion,text:"课前先复习声音的传播速度。", evidence:"回声", origin:.userStatement)
                    store.learningMemoryStates = [.init(scope:.course(course),revision:1,entries:[unrelated,target])]
                    let location = CourseMemoryLocation(courseID:course,entryID:target.id,search:"整圈")
                    func scan(_ name:String) async throws -> [String:Any] {
                        let response = try await ui("memory-labels","SceneWindow")
                        result["labels_" + name] = response
                        return response
                    }
                    func filtered(_ response:[String:Any]) -> Bool {
                        response["visible"] as? Bool == true && response["other"] as? Bool == false &&
                        response["source"] as? Bool == true && response["manual"] as? Bool != true
                    }
                    func originalOnScreen() -> Bool {
                        guard let controller = conversation(containing: original.id),
                              let section = controller.messages.firstIndex(where: { $0.id == original.id.uuidString }) else { return false }
                        let cv = controller.collection
                        for path in cv.indexPathsForVisibleItems where path.section == section {
                            guard let cell = cv.cellForItem(at:path) as? MessageCell,
                                  let field = first(UITextView.self,in:cell,where:{ $0.accessibilityIdentifier == "chat-question-text" }) else { continue }
                            let frame = field.convert(field.bounds,to:cv)
                            result["original_y"] = [frame.minY-cv.bounds.minY,frame.maxY-cv.bounds.minY,controller.flow.topInset]
                            return field.text == original.text && frame.minY >= cv.bounds.minY + controller.flow.topInset && frame.maxY <= cv.bounds.maxY
                        }
                        return false
                    }
                    store.showCourseMemory(location)
                    try await waitForControl("learning-memory-open-source")
                    try mark("demo-start")
                    try await until("capturing course source") { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-running").path) }
                    let initial = try await scan("initial")
                    try picture("memory-filter")
                    try check("memory_source_and_filter",filtered(initial))
                    _ = try await ui("click-control-center","learning-memory-open-source")
                    try await checkUntil("original_message_visible","original question on screen and return path retained") {
                        !store.courseWorkspacePresented && store.memoryReturnLocation == location &&
                        store.activeStudySessionID == session.id && originalOnScreen()
                    }
                    try picture("memory-question")
                    let targetClick = try await ui("click-control-center","chat-memory-return")
                    let titleBottom = first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "CHAT-title-hover" }.map { rect($0,in:window).maxY } ?? window.safeAreaInsets.top
                    let clickY = (targetClick["window_y"] as? NSNumber)?.doubleValue ?? -1
                    result["memory_return_click"] = ["title":Double(titleBottom),"center":clickY]
                    try check("memory_return_clear_of_title", clickY > Double(titleBottom))
                    try await checkUntil("return_opens_memory","one physical click restores the course") { store.courseWorkspacePresented && store.courseMemoryLocation == location }
                    try await waitForControl("learning-memory-open-source")
                    let again = try await scan("return")
                    try picture("memory-return")
                    try check("filter_and_entry_restored",filtered(again) && store.courseMemoryLocation == location && store.memoryReturnLocation == nil)
                    store.deleteStudySession(session.id)
                    try await until("sample session removed") { !store.studySessions.contains { $0.id == session.id } }
                    let missing = try await scan("deleted")
                    try picture("memory-deleted")
                    try check("deleted_has_no_source_link",missing["unavailable"] as? Bool == true && missing["link"] as? Bool == false &&
                              missing["manual"] as? Bool == false && missing["visible"] as? Bool == true)
                    try mark("demo-stop")
                    try await until("memory clip saved") { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-done").path) }
                    try write("diagnostic_passed")
                    return exitIfRequested(0)
                }
                if scenario == "sources" {
                    let course = try await store.openSampleCourse()
                    let pdf = try unwrap(store.selectedMaterialItem, "the sample PDF")
                    var route = try unwrap(URLComponents(string: endpoint + "/acceptance-source"), "test endpoint")
                    route.queryItems = [URLQueryItem(name: "id", value: pdf.id)]
                    var request = URLRequest(url: try unwrap(route.url, "sample URL"))
                    request.setValue("Bearer catalyst-test-only", forHTTPHeaderField: "Authorization")
                    let (_,response) = try await URLSession.shared.data(for: request)
                    try require((response as? HTTPURLResponse)?.statusCode == 204, "source fixture")
                    let session = try unwrap(store.createStudySession(courseID: course)?.id,"source discussion")
                    store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
                    store.associateStudySession(session, with: [course])
                    store.focus(.agent)
                    try await until("sample discussion ready") {
                        store.activeStudySessionID == session && conversation()?.view.window == window &&
                            first(Composer.self, in: window) { isVisible($0, in: window) } != nil
                    }
                    try mark("demo-start")
                    try await until("recording started") { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-running").path) }
                    func askSource(_ question:String, key:String) async throws -> (AgentMessage,LabMessage) {
                        let input = try unwrap(first(Composer.self,in:window) { isVisible($0,in:window) },"input")
                        for n in stride(from:1, through:question.count, by:2) {
                            setComposer(input,text:String(question.prefix(n)))
                            try await Task.sleep(for:.milliseconds(80))
                        }
                        setComposer(input,text:question)
                        try await until("source question in draft") { store.composerDraft(for:session) == question }
                        let previous = store.messages.last?.id
                        try submitComposer(input)
                        try await until("source turn ended",seconds:45) {
                            guard let m=store.messages.last, m.role == .assistant, m.id != previous else { return false }
                            return m.completionState != .generating && !store.isAgentRunning(in:session)
                        }
                        let m = try unwrap(store.messages.last,"assistant reply")
                        result["text_"+key]=m.text
                        result["steps_"+key]=m.toolActivities.map { [$0.name,$0.state.rawValue,String($0.textOffset ?? -1),$0.resultSummary ?? ""] }
                        result["sources_"+key]=m.sources.map { [$0.title,$0.label,$0.itemID ?? ""] }
                        try write("running")
                        try await until("visible answer after tool") {
                            guard let reply=conversation(containing:m.id)?.messages.last else { return false }
                            return reply.id == m.id.uuidString && reply.displayedRevision == reply.revision && reply.state != .streaming
                        }
                        let visible = try unwrap(conversation(containing:m.id)?.messages.last, "visible answer")
                        result["plain_"+key] = visible.copyableText
                        result["md_"+key] = visible.copyableMarkdown
                        try await Task.sleep(for:.milliseconds(550))
                        try picture("tools-"+key)
                        try write("running")
                        return (m,visible)
                    }
                    let (m,shown) = try await askSource("跳变处的尖峰有多高？请查讲义第 2 页，列出公式和表格。",key:"read")
                    let formula = #"R = \frac{h_{max} - h_{0}}{\Delta h}"#
                    let source = shown.copyableMarkdown, plain = shown.copyableText
                    try check("source_mid_formula", m.text.contains(formula) && source.contains(formula) &&
                              plain.contains("尖峰宽度") && plain.contains("相对高度") && plain.hasSuffix("高度却不会降到零。"))
                    try check("source_evidence",m.sources.contains { $0.itemID == pdf.id } &&
                              m.toolActivities.contains { $0.name == "weibei_course_read" && $0.state == .completed })
                    let initial = UIPasteboard.general.changeCount
                    _ = try await ui("press", "chat-copy-markdown")
                    try await checkUntil("source_copy","exact markdown after a tool event") {
                        UIPasteboard.general.changeCount != initial && UIPasteboard.general.string == source
                    }
                    func checkSources(_ name: String) async throws {
                        let v = try await ui("source-line","chat-first-source")
                        result[name] = v
                        try check(name, v["same_line"] as? Bool == true && v["once"] as? Bool == true && v["page"] as? Bool == true)
                    }
                    try await checkSources("combined_source")
                    let collapsed = shown.auxiliaryHeight
                    _ = try await ui("click-control-center","chat-activity-toggle")
                    try await checkUntil("reading_expanded","reading details available") { shown.auxiliaryHeight > collapsed }
                    try picture("tools-details")
                    _ = try await ui("click-control-center","chat-activity-toggle")
                    try await checkUntil("reading_closed","finished reply folded without extra rows") { shown.auxiliaryHeight == collapsed }
                    _ = try await ui("click-control-center","chat-first-source")
                    try await checkUntil("opens_second_page","opens referenced PDF page without losing discussion",seconds:60) {
                        guard let reader = first(ReaderPDFView.self,in:window,where:{ isVisible($0,in:window) }),
                              let doc = reader.document, let page = reader.currentPage else { return false }
                        return store.activeStudySessionID == session && store.selectedMaterialItem?.id == pdf.id && doc.index(for:page) == 1
                    }
                    try await checkSources("combined_source_narrow")
                    try picture("tools-origin")
                    store.paneState.setDocumentPanes(reader:false,agent:true,notes:false)
                    store.focus(.agent)
                    let (bad,_) = try await askSource("另一份讲义的链接已经失效了，还能读到第 2 页吗？",key:"error")
                    try check("failed_read_explained",bad.toolActivities.contains { $0.name == "weibei_course_read" && $0.state == .failed } &&
                              bad.sources.isEmpty && bad.text.contains("没能读取"))
                    try await Task.sleep(for:.milliseconds(1200))
                    try mark("demo-stop")
                    try await until("recording done") { FileManager.default.fileExists(atPath:path.appendingPathComponent("demo-done").path) }
                    try write("diagnostic_passed")
                    return exitIfRequested(0)
                }
                if scenario == "excerpt" {
                    let courseID = try await store.openSampleCourse()
                    let record = try unwrap(store.selectionRemarkRecords.first { $0.courseID == courseID && $0.documentAnchor?.pdf?.pageIndex == 1 }, "second page excerpt missing")
                    let anchor = try unwrap(record.documentAnchor?.pdf, "missing page")
                    let line = try unwrap(anchor.lineRects.first?.cgRect, "missing text range")
                    let target = "weibei-source://excerpt/" + record.id.uuidString
                    let original = try unwrap(store.selectedMaterialItem, "missing source PDF")
                    let note = try unwrap(store.activeNoteItem, "missing sample note")
                    let chat = try unwrap(store.createStudySession(courseID: courseID)?.id, "sample discussion")
                    store.paneState.setDocumentPanes(reader: true, agent: true, notes: false)
                    store.focus(.agent)
                    store.associateStudySession(chat, with: [courseID])
                    let message = AgentMessage(role: .assistant, text: "把光滑的曲线加起来，也能画出接近方波的图形。放大跳变处，会看到曲线高出了一小截。\n\n[回到第 2 页的原句](\(target))", source: nil)
                    store.appendAgentMessage(AgentMessage(role:.user, text:"这段过冲可以在哪一页看到？",source:nil))
                    store.appendAgentMessage(message)
                    func pdf() -> ReaderPDFView? {
                        first(ReaderPDFView.self, in:window) { ($0.document?.pageCount ?? 0) >= 2 && isVisible($0,in:window) }
                    }
                    func onOriginal() -> Bool {
                        guard store.selectedMaterialItem?.id == original.id, store.excerptRevealRequest?.recordID == record.id,
                              let reader = pdf(), let page = reader.document?.page(at:anchor.pageIndex) else { return false }
                        let box=reader.convert(line, from:page)
                        return !box.isEmpty && reader.bounds.insetBy(dx:-1,dy:-1).contains(box)
                    }
                    func chatLink() -> CGPoint? {
                        guard let host=conversation(containing:message.id) else { return nil }
                        for lbl in descendants(TextLabelView.self, in:host.view) where isVisible(lbl, in: window) {
                            for run in lbl.layoutRuns(matching:.link) {
                                guard SourceCitationPresentation.url(from:run.attributes[.link])?.absoluteString.lowercased()==target.lowercased() else { continue }
                                let p=lbl.convert(CGPoint(x:run.rect.midX,y:lbl.bounds.height-run.rect.midY),to:window)
                                if window.bounds.contains(p) { return p }
                            }
                        }
                        return nil
                    }
                    try await until("chat renders the source link beside the sample PDF") { pdf()?.currentPage != nil && chatLink() != nil }
                    pdf()?.goToFirstPage(nil)
                    try await until("PDF starts on the first page") { pdf()?.currentPage == pdf()?.document?.page(at:0) }
                    try mark("demo-start")
                    try await until("capturing the actual source clicks") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                    try picture("excerpt-chat")
                    let chatClick=try unwrap(chatLink(), "native source link moved")
                    try await sendWorkspacePointer(to:chatClick,click:true)
                    try await checkUntil("chat_original_source","tap on chat link reveals the marked words on page two") { onOriginal() }
                    try picture("excerpt-origin")
                    store.paneState.setDocumentPanes(reader:true,agent:false,notes:true)
                    try require(store.openCourseNote(note.id,in:courseID),"restore note")
                    let ed=try await waitEditorReady(store,noteID:note.id)
                    try await until("notes pane is visible") { isVisible(ed,in:window) }
                    store.focus(.notes)
                    store.insertExcerptIntoCurrentNote(record)
                    let selector = ".weibei-source-reference[data-source-reference='" + target + "']"
                    let snippet = """
                      (() => {const el=document.querySelector("\(selector)");if(!el)return null;
                        el.scrollIntoView({block:'center',inline:'nearest',behavior:'instant'});
                        const rect=el.getClientRects()[0];return rect?[rect.x+rect.width/2,rect.y+rect.height/2,innerWidth,innerHeight]:null})()
                    """
                    func noteLink() async -> CGPoint? {
                        guard let a=try? await ed.evaluateJavaScript(snippet) as? [NSNumber],a.count==4,a[2].doubleValue>0 else { return nil }
                        let ratio=ed.bounds.width/a[2].doubleValue
                        let p=CGPoint(x:a[0].doubleValue*ratio,y:a[1].doubleValue*ratio)
                        return ed.bounds.contains(p) ? ed.convert(p,to:window) : nil
                    }
                    try await until("original identifier in note") { await noteLink() != nil }
                    let file=try unwrap(store.resolvedLibraryURL(for:note),"note file unavailable")
                    try check("excerpt_saved",try await flushNote(file,marker:target,requireSnapshot:true))
                    store.excerptRevealRequest=nil
                    pdf()?.goToFirstPage(nil)
                    try await until("return to first page before the second click") { pdf()?.currentPage == pdf()?.document?.page(at:0) }
                    let point=try unwrap(await noteLink(),"note link not on screen")
                    result["note_click"]=[point.x,point.y]
                    try picture("excerpt-note")
                    try await sendWorkspacePointer(to:point,click:true)
                    try await checkUntil("note_original_source","single click on saved note link reveals the exact marked words") { onOriginal() }
                    try picture("excerpt-return")
                    try mark("demo-stop")
                    try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                    try write("diagnostic_passed")
                    return exitIfRequested(0)
                }
                let local = try await store.createCourseInLibraryAsync(title: "信号与系统")
                let distant = try await store.createCourseInLibraryAsync(title: "声音的记录")
                store.activeCourseID = local
                let question = AgentMessage(role: .user, text: "电影里的车轮为什么会倒转？\n这和采样频率有什么关系？", source: nil)
                let final = AgentMessage(role: .assistant, text: "## 怎么避免看错方向？\n\n把采样频率提高到每秒 60 帧。车轮在相邻两帧间转过的角度变小，就更容易辨认它的方向。", source: nil)
                let messages: [AgentMessage] = [
                    question,
                    .init(role: .assistant, text: "## 先看一根辐条\n\n电影记录的是一张张照片。把一根辐条涂成红色，只对比前后两帧里它的位置。\n\n假设两次曝光之间，红色辐条转过了 **350°**。从下一张照片看，它也可能向后转了 **10°**。\n\n两种解释对得上同一组画面。", source: nil),
                    .init(role: .user, text: "那它什么时候看起来是静止的？", source: nil),
                    .init(role: .assistant, text: "## 刚好转过一圈\n\n每秒拍 24 张照片，车轮也恰好每秒转 24 圈。每次曝光，红色辐条都出现在同一个位置。\n\n如果只看电影，你会以为它停住了。", source: nil),
                    .init(role: .user, text: "如果慢一点，会看到什么？", source: nil),
                    .init(role: .assistant, text: "每秒转 **23 圈** 的时候，每拍一次就差 1/24 圈才转满一周。连起来看，车轮每秒倒退一整圈。\n\n这也是一段高速运动看起来很慢的原因。", source: nil),
                    .init(role: .user, text: "怎么拍才更容易分辨方向？", source: nil),
                    final,
                    .init(role: .user, text: "能用手机试试吗？", source: nil),
                    .init(role: .assistant, text: "可以。用慢动作拍一只旋转的纸风车，先看每一帧，再每隔几帧看一次。", source: nil)
                ]
                let otherAnswer = AgentMessage(role: .assistant, text: "录音的采样频率决定了可以保留的频率上限。", source: nil)
                let lesson = StudySession(title: "车轮旋转与帧率", relatedCourseIDs: [local], messageCount: messages.count)
                let audio = StudySession(title: "复原录音的细节", relatedCourseIDs: [distant], messageCount: 1)
                for (session, contents) in [(lesson, messages), (audio, [otherAnswer])] {
                    let url = StudySessionMessageFile.fileURL(sessionID: session.id, in: store.workspaceDirectory)
                    try mkdir(url.deletingLastPathComponent())
                    try StudySessionMessageFile.encoder().encode(PersistedStudySessionMessages(sessionID: session.id, messages: contents)).write(to: url, options: .atomic)
                    store.studySessions.append(session)
                }
                let draft = "画面闪烁的原因也一样吗？"
                setComposer(composer, text: draft)
                try await until("draft written") { store.composerDraft(for: mainID) == draft }
                try mark("demo-start")
                try await until("recording the real search surface") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                store.presentAllConversationsSearch()
                try await until("the palette has focus") { first(UITextField.self, in: window) { $0.isFirstResponder } != nil }
                try picture("lookup-open")
                UIPasteboard.general.string = "采样频率"
                _ = try await ui("select-all-and-paste", "SceneWindow")
                func matches(scoped: Bool) async throws -> Bool {
                    let data = try await ui("look-up-course-results", "SceneWindow")
                    result[scoped ? "current" : "all"] = data
                    return data["wheel"] as? Bool == true && data["sound"] as? Bool == !scoped && data["query"] as? Bool == true && data["waiting"] as? Bool == false
                }
                try await checkUntil("all_chats", "both titles in search results", seconds: 120) { try await matches(scoped: false) }
                try picture("lookup-both")
                func highlight() async throws -> String {
                    let data = try await ui("look-up-course-results", "SceneWindow")
                    return data["highlight"] as? String ?? ""
                }
                let initial = try await highlight()
                _ = try await ui("down-arrow", "SceneWindow")
                let down = try await highlight()
                try picture("lookup-down")
                _ = try await ui("up-arrow", "SceneWindow")
                let up = try await highlight()
                result["arrows"] = [initial, down, up]
                try picture("lookup-up")
                try check("cold_search", [lesson.id,audio.id].allSatisfy { store.studySession(withID: $0)?.messages.isEmpty == true })
                try await run([.press("scope", "当前课程")])
                try await checkUntil("course_only", "only current course matches", seconds: 120) { try await matches(scoped: true) }
                try await checkUntil("filter_keeps_keyboard_focus", "query field kept keyboard focus") {
                    first(UITextField.self, in: window) { $0.isFirstResponder && $0.text == "采样频率" } != nil
                }
                try picture("lookup-course")
                _ = try await ui("new-line", "SceneWindow")
                try await until("returned to the original chat") { !store.commandPalettePresented && store.activeStudySessionID == lesson.id }
                func visibleHit(_ message: AgentMessage) -> Bool {
                    guard store.chatSearch?.messageID == message.id, let controller = conversation(containing: message.id),
                          let section = controller.messages.firstIndex(where: { $0.id == message.id.uuidString }) else { return false }
                    let cv = controller.collection
                    for path in cv.indexPathsForVisibleItems where path.section == section {
                        guard let cell = cv.cellForItem(at: path) as? MessageCell else { continue }
                        let viewport = cv.bounds.inset(by: .init(top: controller.flow.topInset, left: 0, bottom: 0, right: 0))
                        if message.role == .user, let field = first(UITextView.self, in: cell, where: { $0.accessibilityIdentifier == "chat-question-text" }) {
                            let bounds = field.convert(field.bounds, to: cv)
                            if viewport.minY <= bounds.minY && bounds.maxY <= viewport.maxY && field.text == message.text { return true }
                        }
                        if let block = cell.body, let hit = block.firstMatch("采样频率") {
                            let bounds = block.convert(hit, to: cv)
                            if viewport.minY <= bounds.minY && bounds.maxY <= viewport.maxY { return true }
                        }
                    }
                    return false
                }
                try await checkUntil("go_to_first", "matching question visible in history") { visibleHit(question) }
                try require(store.chatSearch?.messageIDs == [question.id, final.id], "wrong matched message ids")
                try picture("lookup-first")
                let y = conversation()?.collection.contentOffset.y ?? 0
                let matchTitle = first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "CHAT-title-hover" }.map { rect($0,in:window).maxY } ?? window.safeAreaInsets.top
                let matchClick = try await ui("click-control-center","course-action",value:"下一条匹配消息")
                let matchY = (matchClick["window_y"] as? NSNumber)?.doubleValue ?? -1
                result["match_navigation_click"] = ["title":Double(matchTitle),"center":matchY]
                try check("match_clear_of_title",matchY > Double(matchTitle))
                try await checkUntil("go_to_next", "the matched sentence of the final answer is visible") { visibleHit(final) }
                let nextY = conversation()?.collection.contentOffset.y ?? 0
                result["move"] = Double(nextY - y)
                try require(nextY > y, "the next search match did not scroll")
                try picture("lookup-next")
                _ = try await ui("click-control-center","course-action",value:"上一条匹配消息")
                try await checkUntil("go_back", "the question is visible again") { visibleHit(question) }
                try picture("lookup-back")
                try await run([.press("close", "结束查找")])
                try await until("no active chat search") { store.chatSearch == nil }
                try check("close_preserves_context", store.activeStudySessionID == lesson.id && store.messages.map(\.id) == messages.map(\.id))
                try check("draft_still_present", store.composerDraft(for: mainID) == draft && store.studySession(withID: audio.id)?.messages.isEmpty == true)
                store.presentAllConversationsSearch()
                try await until("find before escape") { first(UITextField.self, in: window) { $0.isFirstResponder } != nil }
                _ = try await ui("escape-key", "SceneWindow")
                try await checkUntil("esc_keeps_chat", "escape dismisses the palette and keeps the active session") {
                    !store.commandPalettePresented && store.activeStudySessionID == lesson.id
                }
                try check("arrow_selection", Set([initial,down]) == Set(["wheel","sound"]) && up == initial)
                try mark("demo-stop")
                try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "followup" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                if store.courseLibraryRootURL == nil { store.bootstrapDefaultLibraryIfNeeded() }
                store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
                store.focus(.agent)
                let mainID = try unwrap(store.createStudySession(courseID: nil)?.id, "missing study session")
                store.setAgentProviderID(.custom)
                store.updateAgentBaseURL(endpoint)
                store.setAgentAuthMethod(.apiKey)
                store.updateModelName("catalyst-local-check")
                try require(AgentAccountService.shared.startAPIKeyLogin("catalyst-test-only", provider: .custom, baseURL: endpoint), "fixture credentials")
                try await until("client connected to local service") { conversation()?.view.window != nil && AgentProviderReadiness.isReadyToChat(for: store) }
                let window = try unwrap(conversation()?.view.window, "missing chat window")
                try await until("main composer mounted") { first(Composer.self, in: window) { $0.bounds.height > 0 } != nil }
                let composer = try unwrap(first(Composer.self, in: window) { $0.bounds.height > 0 }, "missing composer")
                let path = LabMetrics.directory
                func mark(_ name: String) throws { try Data().write(to: path.appendingPathComponent(name)) }
                func picture(_ name: String, in target: UIWindow? = nil) throws {
                    let target = target ?? window
                    target.layoutIfNeeded()
                    try snap(target, "onboarding-" + name + ".png")
                    if let time = try? String(contentsOf: path.appendingPathComponent("demo-running"), encoding: .utf8), let start = Double(time) {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                try mark("demo-start")
                try await until("capturing launch") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                let question = "电影里的车轮为什么像在倒转？"
                try require(composer.becomeFirstResponder(), "the question field cannot take focus")
                setComposer(composer, text: question)
                composer.selectedRange = NSRange(location: question.utf16.count, length: 0)
                try await until("first line visible") { store.composerDraft(for: mainID) == question && composer.isFirstResponder }
                var views = Set<ObjectIdentifier>(), evaluations = 0
                let focused: UIView? = window.firstViewResult { child in
                    evaluations += 1
                    views.insert(ObjectIdentifier(child))
                    return child.isFirstResponder ? child : nil
                }
                result["focus_lookup"] = [
                    "path_depth": sequence(first: composer as UIView, next: \.superview).count(where: { _ in true }),
                    "visited": views.count, "evaluations": evaluations
                ]
                try check("focus_scan_once", composer === focused && evaluations == views.count)
                _ = try await ui("new-line", "SceneWindow")
                try await until("Return adds a line break") { composer.text == question + "\n" && store.composerDraft(for: mainID) == composer.text }
                try check("return_inserts_newline", store.messages.isEmpty && !store.isAgentRunning(in: mainID))
                let full = question + "\n请用采样和混叠解释。"
                setComposer(composer, text: full)
                try await until("second line visible") { store.composerDraft(for: mainID) == full }
                try picture("twolines")
                _ = try await ui("send-question", "SceneWindow")
                try await until("Command Return submits this draft only") {
                    !store.isAgentRunning(in: mainID) && store.messages.last?.text.contains("这就是混叠") == true && questionFits(full, in: window)
                }
                try check("command_return_sends", store.messages.count == 2 && store.messages.first?.text == full && composer.text.isEmpty)
                try picture("keyboard")
                store.setInterfaceTextScale(.maximum)
                let courseID = try await store.createCourseInLibraryAsync(title: "信号与系统")
                let other = try unwrap(store.createStudySession(courseID: courseID)?.id, "missing session for learning history")
                store.associateStudySession(other, with: [courseID])
                store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
                store.focus(.agent)
                let detail = "能用电影里的车轮解释混叠。\n还想知道相同的帧率为什么会得到两种转速。\n下次先标出红色辐条，再比较相邻帧的角度。\n最后用慢动作核对转向。"
                let profile = "理解了相邻两个采样点之间的时间间隔。\n能把每秒的采样次数换算成采样间隔。\n还需要分清信号本身的频率和采样频率。\n下一步用两个正弦波验证临界条件。"
                let mem = LearningMemoryEntry(kind: .confusion, text: detail, evidence: "车轮的转向", origin: .agentInference)
                let knowledge = CourseKnowledgeProfileEntry(kind: .concept, text: profile)
                store.learningMemoryStates = [ScopedLearningMemoryState(scope: .course(courseID), revision: 1, entries: [mem])]
                store.courseKnowledgeProfiles = [CourseKnowledgeProfile(courseID: courseID, revision: 1, entries: [knowledge])]
                store.appendAgentMessage(AgentMessage(role: .user, text: "我懂了车轮的例子。下一步学什么？", source: nil))
                store.appendAgentMessage(AgentMessage(role: .assistant, text: "试着把红色辐条换成一条正弦曲线。用同一组点，看看能不能画出两个不同的波。", source: nil,
                    memoryUpdate: .init(memoryIDs: [mem.id], summary: "记下了你对转速的疑问", texts: [detail]),
                    profileUpdate: .init(entryIDs: [knowledge.id], summary: "更新了采样间隔的掌握情况", texts: [profile]),
                    origin: .init(requestID: UUID(), chatID: other, courseID: courseID)))
                for (name, tail) in [("memory", "用慢动作核对转向"), ("profile", "正弦波验证临界条件")] {
                    let tag = "agent-" + name + "-update-"
                    try await waitForControl(tag + "tag")
                    try await run([.press(tag + "tag")])
                    try await waitForControl(tag + "view-all")
                    let data = try await ui("expanded-detail", tag + "view-all", value: tail)
                    let height = data["height"] as? Double ?? 0
                    result[name + "_height"] = height
                    result[name + "_frame"] = data["box"]
                    result[name + "_window"] = data["window"]
                    result[name + "_visible"] = data["visible"] as? Bool == true
                    try picture("expanded-" + name)
                    try check(name + "_text_fully_expanded", height > 3 * 12 && data["visible"] as? Bool == true)
                    if name == "memory" { try await run([.press(tag + "tag")]) }
                }
                store.setInterfaceTextScale(.standard)
                let inputs = root.appendingPathComponent("对照实验", isDirectory: true)
                let sources = try ["光学", "声学"].map { subject -> URL in
                    let folder = inputs.appendingPathComponent(subject, isDirectory: true)
                    try mkdir(folder)
                    let url = folder.appendingPathComponent("实验记录.txt")
                    try Data("本次\(subject)实验的记录和数据".utf8).write(to: url)
                    return url
                }
                store.prepareConfirmedFileImport(sources)
                try await until("review is ready") {
                    store.confirmedFileImport?.stage == .reviewing && activeImportSheet()?.window != nil
                }
                try await waitForControl("import-destination")
                let sheet = try unwrap(activeImportSheet()?.window, "missing import review")
                try picture("sources", in: sheet)
                let labels = try await ui("check-disambiguation", "import-destination")
                result["source_labels_found"] = [labels["first"] as? Bool ?? false, labels["second"] as? Bool ?? false]
                try check("sources_and_conflict",
                          store.confirmedFileImport?.additions == 2 && store.confirmedFileImport?.duplicateCount == 0
                          && store.confirmedFileImport?.candidates.contains(where: {
                              if case .conflict = $0.disposition { return true }
                              return false
                          }) == true && labels["first"] as? Bool == true && labels["second"] as? Bool == true)
                try await run([.press("import-destination"), .press("import-destination-back")])
                try await waitForControl("import-destination")
                try check("review_retained", store.confirmedFileImport?.additions == 2)
                try await waitForControl("import-confirm")
                result["review_before_return"] = ["key": String(sheet.isKeyWindow), "state": String(describing: store.confirmedFileImport?.stage), "focus": first(UIView.self, in: sheet) { $0.isFirstResponder }.map { String(describing: type(of: $0)) } ?? "none"]
                _ = try await ui("new-line", "SceneWindow")
                try await checkUntil("return_confirms_import_after_destination", "two source items available") {
                    store.confirmedFileImport == nil && activeImportSheet() == nil && store.importedItems.count >= 2
                }
                try check("sources_preserved", try sources.allSatisfy { try Data(contentsOf: $0) == Data("本次\($0.deletingLastPathComponent().lastPathComponent)实验的记录和数据".utf8) })
                try picture("imported")
                let imported = Set(store.importedItems.map(\.id))
                store.prepareConfirmedFileImport(sources)
                try await until("repeat review is ready") {
                    store.confirmedFileImport?.stage == .reviewing && activeImportSheet()?.window != nil
                }
                try await waitForControl("import-destination")
                try picture("repeat", in: try unwrap(activeImportSheet()?.window, "second review"))
                try check("repeat_both_existing", store.confirmedFileImport?.duplicateCount == 2 && store.confirmedFileImport?.additions == 0)
                try await run([.press("import-confirm")])
                try await until("second review dismissed") { store.confirmedFileImport == nil && activeImportSheet() == nil }
                try check("repeat_does_not_create_copy", Set(store.importedItems.map(\.id)) == imported)
                try picture("noextra")
                store.prepareConfirmedFileImport(sources)
                try await waitForControl("import-destination")
                try await run([.press("import-destination"), .press("import-create-course")])
                func creationState(_ command: String) async throws -> [String:Any] { try await ui("course-title",command) }
                try await until("empty title prevents course creation") {
                    let state = try await creationState("inspect")
                    return state["present"] as? Bool == true && state["active"] as? Bool == false
                }
                _ = try await creationState("input")
                try await checkUntil("new_course_title_accepts_keys","course title receives typing") {
                    let state = try await creationState("inspect")
                    result["course_input"] = state
                    return state["present"] as? Bool == true && state["active"] as? Bool == true
                }
                let snapshot = try await ui("pdf-window","title")
                let fileName = try unwrap(snapshot["image"] as? String,"new-course title screenshot missing")
                try Data(contentsOf: URL(fileURLWithPath:fileName)).write(to:path.appendingPathComponent("onboarding-course-title.png"))
                _ = try await creationState("clear")
                try await until("clearing the title disables create") {
                    let state = try await creationState("inspect")
                    return state["present"] as? Bool == true && state["active"] as? Bool == false
                }
                _ = try await ui("new-line", "SceneWindow")
                let remains = try await creationState("inspect")
                try check("course_title_keeps_return", remains["present"] as? Bool == true && remains["active"] as? Bool == false &&
                          store.confirmedFileImport?.stage == .reviewing && Set(store.importedItems.map(\.id)) == imported)
                try mark("demo-stop")
                try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "conversation" || scenario == "sample" {
                let path = LabMetrics.directory
                func mark(_ name: String) throws { try Data().write(to: path.appendingPathComponent(name)) }
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                try await until("launch window available") { WorkspaceFileDialog.presenter?.view.window != nil }
                let window = try unwrap(WorkspaceFileDialog.presenter?.view.window, "missing launch window")
                func picture(_ name: String, in target: UIWindow? = nil) throws {
                    let target = target ?? window
                    target.layoutIfNeeded()
                    try snap(target, "onboarding-" + name + ".png")
                    if let time = try? String(contentsOf: path.appendingPathComponent("demo-running"), encoding: .utf8), let start = Double(time) {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                try mark("demo-start")
                try await until("capturing launch") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                try await checkStep("library_recovery") { try await verifyLibraryOnboarding(store) }
                try await waitForControl("empty-workspace-entry-chat")
                try await waitForControl("open-sample-course")
                try await waitForControl("empty-workspace-entry-doc")
                try await waitForControl("empty-workspace-entry-notes")
                try picture("launcher")
                if scenario == "sample" {
                    try await run([.press("empty-workspace-entry-doc")])
                    try await until("reader shows the sample course entry") {
                        store.showReader && !store.showAgent && !store.showNotes
                    }
                    try await waitForControl("open-sample-course")
                    try picture("empty-reader")
                    try check("sample_entry_without_account", !store.settingsPresented && !AgentProviderReadiness.isConfigured(for: store) && store.courses.isEmpty)
                    store.paneState.setDocumentPanes(reader: true, agent: true, notes: true)
                    try await until("three panes before configuring anything") {
                        visiblePanes(in: window).count == 3 && first(Composer.self, in: window) { $0.bounds.width > 0 } != nil
                    }
                    try await waitForControl("open-sample-course")
                    try picture("empty-trio")
                    for (lang, label) in [(WeiBeiInterfaceLanguage.english, "sample course"), (.chinese, "示例课")] {
                        store.interfaceLanguage = lang
                        try await until("visible localized sample action") {
                            let entry = try await el("open-sample-course", ready: true)
                            return isReady(entry) && entry?["label"]?.contains(label) == true
                        }
                        try picture("empty-" + lang.rawValue)
                    }
                    try check("bilingual_sample_entry", !store.settingsPresented && visiblePanes(in: window).count == 3)
                    try await run([.press("open-sample-course")])
                    try await until("example materials and notebook visible", seconds: 55) {
                        store.registeredSampleCourse != nil && store.activeNoteItemID != nil &&
                        store.showNotes && store.showReader && !store.showAgent &&
                        first(PDFView.self, in: window) { $0.currentPage != nil && isVisible($0, in: window) } != nil
                    }
                    let course = try unwrap(store.registeredSampleCourse, "sample not registered")
                    let note = try unwrap(store.courseNotes(in: course.id).first { $0.id == store.activeNoteItemID }, "no active sample notebook")
                    let ed = try await waitEditorReady(store, noteID: note.id)
                    try await until("sample note contents are visible") {
                        (try? await ed.evaluateJavaScript("document.querySelector('.ProseMirror').innerText.includes('傅里叶')") as? Bool) == true
                    }
                    try check("read_along_without_account", !store.settingsPresented && !AgentProviderReadiness.isConfigured(for: store) &&
                              store.courseMaterials(in: course.id).contains(where: { $0.id == store.selectedItemID }))
                    try picture("sample")
                    store.focus(.notes)
                    try await until("note entry has keyboard focus") {
                        (try? await ed.evaluateJavaScript("document.hasFocus() && document.activeElement?.isContentEditable === true") as? Bool) == true
                    }
                    let sentence = "我的理解：不同频率的正弦波可以叠加出更复杂的波形。"
                    UIPasteboard.general.string = sentence
                    _ = try await ui("append-note", "SceneWindow")
                    try await until("sample contains the added observation") {
                        (try? await ed.evaluateJavaScript("document.querySelector('.ProseMirror').innerText.includes('不同频率的正弦波')") as? Bool) == true
                    }
                    let file = try unwrap(store.resolvedLibraryURL(for: note), "sample notebook not saved")
                    try check("wrote_and_saved_note", try await flushNote(file, marker: sentence, requireSnapshot: true))
                    try picture("sample-written")
                    let realFolder = try unwrap(store.courseRootURL(for: course.id), "missing course folder")
                    let fm = FileManager.default
                    try require(realFolder.lastPathComponent == WorkspaceStore.sampleCourseTitle &&
                        fm.fileExists(atPath: realFolder.appendingPathComponent(".weibei-reading-tour").path) &&
                        store.workspaceDirectory.deletingLastPathComponent().path.contains("Application Support") &&
                        realFolder.path.hasPrefix(store.workspaceDirectory.deletingLastPathComponent().path + "/"), "must use isolated sample")
                    let savedIDs = Set(store.selectionRemarkRecords.filter { $0.courseID == course.id }.map(\.id))
                    try require(!savedIDs.isEmpty, "sample should contain excerpts")
                    let offline = root.appendingPathComponent(UUID().uuidString)
                    store.presentCourseWorkspace(.hub, courseID: course.id)
                    try await waitForControl("course-switcher")
                    try fm.moveItem(at: realFolder, to: offline)
                    defer {
                        if fm.fileExists(atPath: offline.path), !fm.fileExists(atPath: realFolder.path) {
                            try? fm.moveItem(at: offline, to: realFolder)
                        }
                    }
                    try await run([.press("course-switcher")])
                    func courseMenu(_ expected: String, excludes: String) async throws -> Bool {
                        let response = try await ui("inspect-course-actions", expected, value: excludes)
                        return response["action"] as? Bool == true && response["other"] as? Bool == false
                    }
                    try await checkUntil("disconnected_course_has_reconnect_not_delete", "reconnect replaces delete") {
                        try await courseMenu("重新连接…", excludes: "删除课程…")
                    }
                    try picture("course-offline")
                    store.interfaceLanguage = .english
                    try await checkUntil("english_course_menu", "offline course in English") {
                        try await courseMenu("Reconnect…", excludes: "Delete course…")
                    }
                    try picture("course-en")
                    store.interfaceLanguage = .chinese
                    try await until("Chinese menu is active") { try await courseMenu("重新连接…", excludes: "删除课程…") }
                    let hit = try await ui("click-control-center", "course-action", value: "重新连接…")
                    result["course_click"] = hit
                    try write("running")
                    try await checkUntil("no_destructive_action_in_recovery", "only recover, reveal and cancel") {
                        try await courseMenu("重新连接", excludes: "删除“\(course.title)”")
                    }
                    let screen = try await ui("pdf-window","reconnect-confirm")
                    let modalURL = try unwrap(screen["image"] as? String,"reconnect dialog screenshot missing")
                    try Data(contentsOf: URL(fileURLWithPath:modalURL)).write(to:path.appendingPathComponent("onboarding-reconnect-confirm.png"))
                    try fm.moveItem(at: offline, to: realFolder)
                    var confirmed = false
                    let confirmation = store.$transientNoteFeedback.sink { notice in
                        if case .message(let text, _) = notice, text.contains("已重新连接") && text.contains(course.title) { confirmed = true }
                    }
                    defer { confirmation.cancel() }
                    result["alert_click"] = try await ui("accept-reconnect","SceneWindow")
                    try write("running")
                    try await until("the reconnect action completes", seconds: 60) { confirmed }
                    try picture("reconnect-completed")
                    try write("running")
                    let afterNote = try unwrap(store.courseNotes(in: course.id).first { $0.id == note.id }, "note disappeared on reconnect")
                    let pathAfter = try unwrap(store.resolvedLibraryURL(for: afterNote), "no notebook after reconnect")
                    let contents = try String(contentsOf: pathAfter, encoding: .utf8)
                    try check("reconnected_same_note_and_excerpts", store.courseRootURL(for: course.id) == realFolder &&
                        CourseProjectPathPolicy.isSame(pathAfter, file) && contents.contains(sentence) &&
                        savedIDs == Set(store.selectionRemarkRecords.filter { $0.courseID == course.id }.map(\.id)))
                    try await run([.press("course-switcher")])
                    try await checkUntil("menu_restored_after_reconnect", "course menu returns to normal") {
                        try await courseMenu("删除课程…", excludes: "重新连接…")
                    }
                    try picture("course-reconnected")
                    try mark("demo-stop")
                    try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                    try write("diagnostic_passed")
                    return exitIfRequested(0)
                }
                try await run([.press("empty-workspace-entry-chat")])
                try await until("opening new chat") {
                    conversation()?.view.window != nil && first(Composer.self, in: window) != nil
                }
                try picture("emptychat")
                try check("chat_opens_without_setup", !store.settingsPresented && !AgentProviderReadiness.isConfigured(for: store))
                try await checkStep("setup_keeps_question") { try await verifyConnectionOnboarding(store, endpoint: endpoint) }
                try await clickToolbar("gearshape")
                try await waitForControl("settings-section-agent")
                var selectedRows = [String: String]()
                for code in ["interface", "agent", "shortcuts", "about"] {
                    let row = "settings-section-" + code
                    try await run([.press(row)])
                    try await until("selected settings section: " + code) {
                        UserDefaults.standard.string(forKey: "lastSettingsSection") == code
                    }
                    if code == "agent" { try await waitForControl("agent-composer-predictions") }
                    if code == "about" { try await waitForControl("settings-feedback") }
                    let item = try await el(row, ready: true)
                    try require(isReady(item), "selected section should be operable")
                    selectedRows[code] = item?["selected"] ?? "missing"
                    try picture(code)
                }
                result["selected_rows"] = selectedRows
                try check("all_settings_sections", selectedRows.count == 4 && store.settingsPresented)
                try await until("workspace hidden from settings") {
                    first(StableDocumentSplitView.self, in: window)?.accessibilityElementsHidden == true
                }
                try check("settings_hide_workspace", store.settingsPresented && settingsMounted(in: [window]))
                try await run([.press("settings-feedback")])
                try await run([.fill("feedback-title", "Saved draft"), .fill("feedback-body", "Keep my notes about reading a table.")])
                try await run([.press("feedback-version"), .press("feedback-copy")])
                let expected = "Saved draft\n\nKeep my notes about reading a table."
                try check("clipboard_omits_version", UIPasteboard.general.string == expected)
                try picture("draft")
                _ = try await ui("escape-key", "SceneWindow")
                try await until("escape dismissed feedback only") {
                    guard store.settingsPresented else { return false }
                    return try await el("feedback-title") == nil
                }
                try await run([.press("settings-feedback"), .press("feedback-copy")])
                try check("feedback_draft_kept", UIPasteboard.general.string == expected)
                try picture("draftreopened")
                try await run([.press("feedback-close"), .press("settings-panel-close")])
                try await until("workspace available after settings") {
                    !settingsMounted(in: [window]) && first(StableDocumentSplitView.self, in: window)?.accessibilityElementsHidden == false
                }
                try await clickToolbar("gearshape")
                try await waitForControl("settings-feedback")
                try check("about_remembered", store.settingsPresented && store.feedbackDraft.title == "Saved draft")
                try picture("about")
                try await run([.press("settings-panel-close")])
                try await until("settings dismissed") { !store.settingsPresented }
                let inputs = root.appendingPathComponent("对照实验", isDirectory: true)
                let sources = try ["光学", "声学"].map { subject -> URL in
                    let folder = inputs.appendingPathComponent(subject, isDirectory: true)
                    try mkdir(folder)
                    let url = folder.appendingPathComponent("实验记录.txt")
                    try Data("本次\(subject)实验的记录和数据".utf8).write(to: url)
                    return url
                }
                store.prepareConfirmedFileImport(sources)
                try await until("review is ready") {
                    store.confirmedFileImport?.stage == .reviewing && activeImportSheet()?.window != nil
                }
                try await waitForControl("import-destination")
                let sheet = try unwrap(activeImportSheet()?.window, "missing import review")
                try picture("sources", in: sheet)
                let labels = try await ui("check-disambiguation", "import-destination")
                result["source_labels_found"] = [labels["first"] as? Bool ?? false, labels["second"] as? Bool ?? false]
                try check("sources_and_conflict",
                          store.confirmedFileImport?.additions == 2 && store.confirmedFileImport?.duplicateCount == 0
                          && store.confirmedFileImport?.candidates.contains(where: {
                              if case .conflict = $0.disposition { return true }
                              return false
                          }) == true && labels["first"] as? Bool == true && labels["second"] as? Bool == true)
                try await run([.press("import-destination"), .press("import-destination-back")])
                try await waitForControl("import-destination")
                try check("review_retained", store.confirmedFileImport?.additions == 2)
                store.confirmFileImport()
                try await until("two source items available") {
                    store.confirmedFileImport == nil && activeImportSheet() == nil && store.importedItems.count >= 2
                }
                try check("sources_preserved", try sources.allSatisfy { try Data(contentsOf: $0) == Data("本次\($0.deletingLastPathComponent().lastPathComponent)实验的记录和数据".utf8) })
                try picture("imported")
                try mark("demo-stop")
                try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "business" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                if store.courseLibraryRootURL == nil { store.bootstrapDefaultLibraryIfNeeded() }
                let lecture = root.appendingPathComponent("从声音到距离.html")
                let notebook = root.appendingPathComponent("声音与距离.md")
                let lectureHTML = """
                <!doctype html><html lang="zh-CN"><meta charset="utf-8"><style>
                body{margin:44px auto;padding:0 6%;max-width:600px;color:#282923;line-height:1.85;font:16px/1.85 -apple-system}
                h1{font-family:serif;font-weight:600} h2{font-size:20px;margin-top:1.6em}
                .kicker{font-size:12px;letter-spacing:3px;color:#777568;margin:18px 0 20px}
                strong{color:#486351} .eq{padding:16px 0;border-block:1px solid #d5d5ca;text-align:center;font:italic 22px Georgia}
                </style><body>
                <p class="kicker">物理实验 / 第 4 讲</p>
                <h1>从声音到距离</h1>
                <p>站在山谷里拍一下手。听到回声时，声音已经往返了一次。记下这段时间，就能估算山壁离你有多远。</p>
                <h2>一、回声<strong>定位</strong>的原理</h2>
                <p>设声速为 <em>v</em>，从拍手到听见回声的时间为 <em>t</em>。声波先走向山壁，反射后再原路返回。</p>
                <p class="eq">2d = v × t</p>
                <p>测量时，选择一面平整的墙壁。记录环境温度，尽量避开其他反射面。</p>
                <h2>二、准备一组测量</h2>
                <p>固定麦克风，把声源放在旁边。录下两次响声，分别圈出波形的第一个峰值。读出两个峰值的时间差。</p>
                <p>试着往后退五米，再重复一次操作。两次记录增加的时间差，应该接近声音传播十米所用的时间。</p>
                <h2>三、如何读图</h2>
                <p>波峰之间的间隔比波峰的高度更重要。最高的波峰未必对应第一束回声，需要保留记录的前沿。</p>
                <h2>四、为什么要除以二</h2>
                <p>在回声<em>定位</em>实验里，路程是距离的两倍。如果记录的时间是 0.20 秒，声速是 340 米每秒，那么山壁距我们约 34 米。</p>
                <p class="eq">d = 340 × 0.20 / 2 = 34 m</p>
                <h2>五、再想一步</h2>
                <p>如果反射面正在移动，结论会发生什么变化？记录运动方向，比较相邻两次测量的结果。</p></body></html>
                """
                try lectureHTML.write(to: lecture, atomically: true, encoding: .utf8)
                try "# 声音与距离\n\n记下从发声到听到回声的时间。".write(to: notebook, atomically: true, encoding: .utf8)
                let source = try await importHoverMaterial(lecture, into: store)
                let notes: [StudyItem] = await withCheckedContinuation { cont in
                    store.importFiles([notebook], selectsFirstImportedItem: false, markdownAsNotes: true) { cont.resume(returning: $0) }
                }
                let note = try unwrap(notes.first, "missing note")
                let path = LabMetrics.directory
                func mark(_ name: String) throws { try Data().write(to: path.appendingPathComponent(name)) }
                try mark("demo-start")
                try await until("capturing lecture") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                store.paneState.setDocumentPanes(reader: true, agent: false, notes: true)
                store.select(itemID: source.id)
                store.openCourseNote(note.id)
                func indicator() -> UIActivityIndicatorView? {
                    allWindows().compactMap { byID("note-editor-loading", in: $0) as? UIActivityIndicatorView }.first
                }
                try await until("note progress while starting the editor") {
                    guard let progress = indicator(), let host = progress.window else { return false }
                    return !progress.bounds.isEmpty && isVisible(progress, in: host)
                }
                let loading = try unwrap(indicator(), "missing note progress")
                let host = try unwrap(loading.window, "no window during note loading")
                result["loading_frame"] = String(describing: loading.convert(loading.bounds, to: host))
                try check("note_opening", loading.isAnimating && !loading.isUserInteractionEnabled)
                try snap(host, "onboarding-note-opening.png")
                let ed = try await waitEditorReady(store, noteID: note.id, seconds: 60)
                try await until("two-pane notebook") { ed.window != nil && ed.bounds.width > 100 && indicator() == nil }
                try check("note_opened", loading.superview == nil && ed.window === host)
                let window = try unwrap(ed.window, "no document window")
                func picture(_ name: String, target: UIWindow? = nil) throws {
                    let w = target ?? window
                    w.layoutIfNeeded()
                    try snap(w, "demo-" + name + ".png")
                    addTime(name)
                }
                func addTime(_ name: String) {
                    if let start = Double((try? String(contentsOf: path.appendingPathComponent("demo-running"), encoding: .utf8)) ?? "") {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                func previewPicture(_ name: String) async throws {
                    let response = try await ui("pdf-window", name)
                    let file = try unwrap(response["image"] as? String, "no PDF screenshot")
                    try Data(contentsOf: URL(fileURLWithPath:file)).write(to:path.appendingPathComponent("demo-" + name + ".png"))
                    addTime(name)
                }
                func lectureView() async -> WKWebView? {
                    for web in descendants(WKWebView.self, in: window) where web !== ed && isVisible(web, in: window) {
                        if (try? await web.evaluateJavaScript("document.body?.innerText.includes('山壁')") as? Bool) == true { return web }
                    }
                    return nil
                }
                try await until("HTML material opens in the left pane") { await lectureView() != nil }
                let web = try unwrap(await lectureView(), "missing lecture")
                try picture("lesson")
                let readTitle = try unwrap(first(HoverPassThroughRegion.Probe.self, in: window, where: { $0.accessibilityIdentifier == "READ-title-hover" }), "missing reading title")
                let readEdge = rect(readTitle, in: window).maxY
                let webOrigin = web.scrollView.convert(CGPoint.zero, to: window).y
                let kicker = try await web.evaluateJavaScript("document.querySelector('.kicker').getBoundingClientRect().top") as? NSNumber
                result["html_first"] = ["title_bottom": readEdge, "origin": webOrigin, "content": CGFloat(kicker?.doubleValue ?? -1)]
                try check("top_of_html_below_title", webOrigin >= readEdge)
                store.focus(.reader)
                store.revealDocumentSearch()
                store.readerSearch = "回声定位"
                try await checkUntil("cross_run_search", "two hits span bold and italic text") {
                    store.paneState.readerSearchResults.count == 2 && store.paneState.readerSearchResultMaterialID == source.id
                }
                store.paneState.selectReaderSearchResult(1)
                try await checkUntil("hit_is_on_screen", "selected text visible after navigating to next hit") {
                    (try? await web.evaluateJavaScript("(() => { const r = window.weiBeiSearchHits?.[1]?.getBoundingClientRect(); return !!r && r.top >= 0 && r.bottom <= innerHeight && scrollY > 0; })()") as? Bool) == true
                }
                try await previewPicture("search")
                store.hideDocumentSearch()
                store.focus(.notes)
                try await until("editor keyboard focus") {
                    (try? await ed.evaluateJavaScript("document.hasFocus() && document.activeElement?.isContentEditable === true") as? Bool) == true
                }
                let pasted = """
                # 声音与距离

                两声之间的**时间差**对应往返路程。单程距离要除以二。

                $$
                d = \\frac{v\\,t}{2}
                $$

                次数\t声速\t时间差\t距离
                第一次\t340 m/s\t0.10 s\t17 m
                第二次\t340 m/s\t0.20 s\t34 m
                第三次\t340 m/s\t0.30 s\t51 m

                ## 结论

                往返时间增加一倍，测得的距离也增加一倍。
                """
                UIPasteboard.general.string = pasted
                _ = try await ui("select-all-and-paste", "SceneWindow")
                try await checkUntil("paste_keeps_formula_table_and_emphasis", "native paste produced formatted note") {
                    (try? await ed.evaluateJavaScript("""
                    (()=>{const root=document.querySelector('.ProseMirror');
                    return !!root && root.querySelectorAll('tr').length===4 && root.querySelectorAll('tr:last-child td').length===4
                      && root.querySelector('strong')?.textContent==='时间差' && root.textContent.includes('增加一倍')
                      && !!root.querySelector('.weibei-math-block, .katex, [data-latex], [data-math]') && root.scrollWidth <= root.clientWidth + 1 })()
                    """) as? Bool) == true
                }
                try await previewPicture("pasted")
                let saved = try unwrap(store.resolvedLibraryURL(for: note), "missing note file")
                try check("saved_content_matches_document",try await flushNote(saved, marker: "增加一倍", requireSnapshot: true))
                let onDisk = try String(contentsOf: saved, encoding: .utf8)
                try check("saved_math_and_table",onDisk.contains("\\frac") && onDisk.contains("340 m/s") && onDisk.contains("**时间差**"))
                // Use the real paste command again, this time with enough data for several printed pages.
                var rows = ["测量\t声速\t时间差\t距离"]
                for index in 1...42 {
                    let delay = String(format: "%.2f s", Double(index) / 10)
                    rows.append("第 \(index) 组\t340 m/s\t\(delay)\t\(index * 17) m")
                }
                let appendix = """
                # 距离测量记录

                记录每一组声音的往返时间，根据声速求出距离。

                \(rows.joined(separator: "\n"))

                最后一组距离为 714 m，所有测量结果都已记录。
                """
                UIPasteboard.general.string = appendix
                _ = try await ui("select-all-and-paste", "SceneWindow")
                try await until("second paste contains all rows") {
                    (try? await ed.evaluateJavaScript("document.querySelectorAll('.ProseMirror tr').length === 43") as? Bool) == true
                }
                let captured = await store.freshActiveNoteEditorSnapshot()
                await store.flushPendingNotePersistenceAsync(flushWorkspace: false)
                let current = try unwrap(store.importedItems.first { $0.id == note.id }, "note lost after changing heading")
                let renamed = try unwrap(store.resolvedLibraryURL(for: current), "renamed file no longer registered")
                result["note_file"] = renamed.lastPathComponent
                try check("heading_rename", captured && renamed.lastPathComponent == "距离测量记录.md" && !FileManager.default.fileExists(atPath: saved.path))
                let fullTable = try String(contentsOf: renamed, encoding: .utf8)
                try check("full_table_saved", fullTable.contains("第 42 组") && fullTable.contains("最后一组距离为 714 m"))
                UIPasteboard.general.string = "已核对全部测量结果。"
                _ = try await ui("append-note", "SceneWindow")
                try await until("same note accepts more text after heading rename") {
                    (try? await ed.evaluateJavaScript("document.querySelector('.ProseMirror').innerText.includes('已核对全部测量结果')") as? Bool) == true
                }
                try check("continue_editing_renamed_note", try await flushNote(renamed, marker: "已核对全部测量结果", requireSnapshot: true))
                // The preview is in an independent Catalyst sheet, not a pane in the
                // active UIWindowScene. Observe it with the same driver as the user.
                func waitPreview() async throws {
                    try await until("enabled export in the system sheet", seconds: 360) {
                        let save = try await el("note-pdf-save", ready: true)
                        if let failure = save?["render_error"] { throw Failure("note PDF: " + failure) }
                        return isReady(save)
                    }
                }
                let noteTitle = try unwrap(first(HoverPassThroughRegion.Probe.self, in: window, where: { $0.accessibilityIdentifier == "NOTE-title-hover" }), "note hover area")
                let target = rect(noteTitle, in: window)
                try await sendWorkspacePointer(to: CGPoint(x: target.midX, y: target.midY))
                try await until("revealed note actions") { noteTitle.toolbarVisible == true }
                try await run([.press("note-pdf-open")])
                try await waitPreview()
                try await previewPicture("a4")
                try await run([.press("note-pdf-adjust-layout"), .wait("note-pdf-size"),
                    .press("note-pdf-settings", "页面"), .wait("note-pdf-logo")])
                try await previewPicture("page")
                try await run([.press("paper", "纸张"), .press("paper-size", "A5")])
                try await waitPreview()
                try await previewPicture("export")
                let exports = FileManager.default.temporaryDirectory.appendingPathComponent("weibei-pdf-\(UUID().uuidString)", isDirectory: true)
                try mkdir(exports)
                defer { try? FileManager.default.removeItem(at: exports) }
                try await run([.press("note-pdf-save")])
                _ = try await ui("save-pdf", "note-pdf", value: exports.path)
                func outputURL() throws -> URL? {
                    try FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil).first { $0.pathExtension.lowercased() == "pdf" }
                }
                try await until("saved PDF and back to editor") {
                    guard store.notePDFExportRequest == nil, ed.window != nil, let url = try outputURL() else { return false }
                    return PDFDocument(url:url) != nil
                }
                let file = try unwrap(try outputURL(), "saved PDF missing")
                let doc = try unwrap(PDFDocument(url: file), "exported file cannot be reopened")
                let pages = (0..<doc.pageCount).compactMap { doc.page(at:$0)?.string?.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace } }
                let widths = (0..<doc.pageCount).compactMap { doc.page(at:$0)?.bounds(for:.mediaBox).width }
                result["pdf_pages"] = pages.count
                result["pdf_widths"] = widths.map { Double($0) }
                result["pdf_chars"] = pages.map(\.count)
                result["page_starts"] = pages.map { String($0.prefix(80)) }
                result["page_ends"] = pages.map { String($0.suffix(84)) }
                try check("saved_pages_are_a5", widths.count == doc.pageCount && widths.allSatisfy { abs($0 - NotePDFOptions.Paper.a5.size.width) < 1 })
                try check("a5_table_reaches_last_row", pages.count == doc.pageCount && pages.count >= 2 && pages.joined().contains("714") && pages.joined().contains("最后一组"))
                let tables = pages.filter { $0.contains("340") }
                try check("page_headers_repeated", tables.count > 1 && tables.allSatisfy { $0.contains("声速") && $0.contains("距离") })
                let reopened = try await importHoverMaterial(file, into: store)
                store.openContextualItem(reopened.id, kind: .material)
                func reader() -> ReaderPDFView? {
                    first(ReaderPDFView.self, in: window) { isVisible($0, in: window) && $0.document?.pageCount == doc.pageCount }
                }
                try await until("opened saved A5 note beside the editor") { reader()?.currentPage != nil }
                let viewer = try unwrap(reader(), "missing saved PDF in reader pane")
                try await previewPicture("opened")
                for n in 1..<doc.pageCount {
                    _ = try await ui("press", "pdf-next", value: "下一页")
                    try await until("reader turns to page \(n + 1)") {
                        guard let shown = viewer.document?.page(at: n), viewer.currentPage == shown else { return false }
                        let box = viewer.convert(shown.bounds(for: .mediaBox), from: shown)
                        return !box.isEmpty && viewer.bounds.intersects(box)
                    }
                    if n == doc.pageCount - 1 {
                        let visiblePage = try unwrap(viewer.currentPage, "missing page")
                        let text = visiblePage.string ?? ""
                        let target = (text as NSString).range(of: "714")
                        guard target.location != NSNotFound, let selection = visiblePage.selection(for: target) else { throw Failure("last row absent") }
                        try await checkUntil("last_cell_on_screen", "last distance cell visible in reader") {
                            let bounds = viewer.convert(selection.bounds(for: visiblePage), from: visiblePage)
                            return bounds.width > 0 && bounds.height > 0 && viewer.bounds.contains(bounds)
                        }
                    }
                    try await previewPicture(n == doc.pageCount - 1 ? "lastpage" : "nextpage")
                }
                try check("export_keeps_note", store.activeNoteItemID == note.id)
                try mark("demo-stop")
                try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                try require(!checks.values.contains("failed"), "at least one client check failed")
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "picker" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                if store.courseLibraryRootURL == nil { store.bootstrapDefaultLibraryIfNeeded() }
                let src = root.appendingPathComponent("观察车轮的运动.txt")
                let passage = "当相邻画面之间缺少足够的信息，我们很难从采样点判断车轮真正的转动方向。"
                try ("信号与系统   /   第二讲\n\n采样和混叠\n\n" + passage + "\n\n用手机慢动作拍摄一辆自行车。逐帧观察同一根辐条的位置，再试着描述转速和方向。").write(to: src, atomically: true, encoding: .utf8)
                let material = try await importHoverMaterial(src, into: store)
                let noteSrc = root.appendingPathComponent("采样笔记.md")
                try "# 采样笔记\n\n## 观察\n\n视频里，车轮为什么会倒转？\n\n- 记录每一帧的角度\n- 估计转动的方向\n\n## 关键条件\n\n采样频率要足够高。".write(to: noteSrc, atomically: true, encoding: .utf8)
                let notes: [StudyItem] = await withCheckedContinuation { cont in
                    store.importFiles([noteSrc], selectsFirstImportedItem: false, markdownAsNotes: true) { cont.resume(returning: $0) }
                }
                let note = try unwrap(notes.first, "missing note")
                store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
                store.focus(.agent)
                let mainID = try unwrap(store.createStudySession(courseID: nil)?.id, "missing study session")
                store.setAgentProviderID(.custom)
                store.updateAgentBaseURL(endpoint)
                store.setAgentAuthMethod(.apiKey)
                store.updateModelName("catalyst-local-check")
                try require(AgentAccountService.shared.startAPIKeyLogin("catalyst-test-only", provider: .custom, baseURL: endpoint), "fixture credentials")
                try await until("client connected to local service") { conversation()?.view.window != nil && AgentProviderReadiness.isReadyToChat(for: store) }
                let window = try unwrap(conversation()?.view.window, "missing chat window")
                let main = try unwrap(conversation(), "missing chat")
                try await until("main composer mounted") { first(Composer.self, in: window) { $0.bounds.height > 0 } != nil }
                let composer = try unwrap(first(Composer.self, in: window) { $0.bounds.height > 0 }, "missing composer")
                let path = LabMetrics.directory
                func mark(_ name: String) throws { try Data().write(to: path.appendingPathComponent(name)) }
                func picture(_ name: String) throws {
                    window.layoutIfNeeded()
                    try snap(window, "demo-" + name + ".png")
                    if let time = try? String(contentsOf: path.appendingPathComponent("demo-running"), encoding: .utf8), let start = Double(time) {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                func send(_ question: String, via input: Composer, sessionID: UUID, animate: Bool = false) async throws {
                    if animate {
                        // Cadence of the recorded keystrokes. Readiness uses conditions, not this delay.
                        for i in stride(from: 2, to: question.count, by: 2) {
                            setComposer(input, text: String(question.prefix(i)))
                            try await Task.sleep(for: .milliseconds(62))
                        }
                    }
                    setComposer(input, text: question)
                    try await until("question persisted in intended composer") { store.composerDraft(for: sessionID) == question }
                    try submitComposer(input)
                }
                func completed(_ suffix: String, in session: UUID) async throws {
                    try await until("HTTP response ends with \(suffix)") {
                        guard !store.isAgentRunning(in: session), let reply = store.conversationMessages(in: session).last,
                              reply.role == .assistant, reply.text.contains(suffix),
                              let cc = conversation(containing: reply.id), let last = cc.messages.last else { return false }
                        return last.state == .complete && last.markdown.contains(suffix) && last.copyableText.contains(suffix)
                    }
                }
                try mark("demo-start")
                try await until("window capture started") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                let question = "电影里的车轮为什么有时像在倒转？\n请用这个例子解释采样和混叠，再写出能还原信号的条件。"
                try await send(question, via: composer, sessionID: mainID, animate: true)
                try await until("real partial answer and complete question") {
                    store.isAgentRunning(in: mainID) && store.agentStreaming.text.count > 45 && questionFits(question, in: window)
                }
                try picture("stream")
                try await completed("这就是混叠", in: mainID)
                main.scrollToLatest()
                try await until("answer actions ready") { isReady(try await el("chat-copy-answer", ready: true)) }
                try picture("chat")
                try check("streamed_and_complete", store.messages.last?.completionState == .completed && composer.text.isEmpty)
                let reply = try unwrap(main.messages.last, "first answer")
                func copyOnce(_ id: String, _ expected: String, _ name: String) async throws {
                    let initial = UIPasteboard.general.changeCount
                    _ = try await ui("press", id)
                    do {
                        try await checkUntil(name, "one real click copies the exact message") {
                            UIPasteboard.general.changeCount != initial && UIPasteboard.general.string == expected
                        }
                    } catch {
                        checks[name] = "failed"
                        result["failed_" + name] = ["written": UIPasteboard.general.changeCount != initial,
                                                     "key_window": window.isKeyWindow, "active": UIApplication.shared.applicationState == .active]
                        try picture("copyfailure")
                        try write("running")
                    }
                }
                try require(reply.copyableText.contains("f_s") && !reply.copyableText.contains("## "), "plain answer is missing the formula")
                try await copyOnce("chat-copy-answer", reply.copyableText, "plain_copy_preserved")
                try picture("copy")
                try require(reply.copyableMarkdown.contains("$$") && reply.copyableMarkdown.contains("## "), "source is missing formatting")
                try await copyOnce("chat-copy-markdown", reply.copyableMarkdown, "markdown_copy_preserved")
                let askID = try unwrap(store.messages.first(where: { $0.role == .user })?.id, "first question")
                await main.revealMessage(askID)
                try await until("question wrap") { questionFits(question, in: window) }
                try picture("question")
                let titleProbe = try unwrap(first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "CHAT-title-hover" && !$0.bounds.isEmpty }, "hover title")
                let textView = try unwrap(first(UITextView.self, in: window) { $0.accessibilityIdentifier == "chat-question-text" && $0.text == question }, "question")
                result["question_and_title_y"] = [Double(rect(textView, in: window).minY), Double(rect(titleProbe, in: window).maxY)]
                if rect(textView, in: window).minY < rect(titleProbe, in: window).maxY {
                    checks["question_clear_of_title"] = "failed"
                } else { try check("question_clear_of_title", true) }
                try await copyOnce("chat-copy-question", question, "question_copy_preserved")
                try picture("copiedquestion")
                main.scrollToLatest()
                let next = "如果信号最高频率是 1 kHz，分别用 1.5 kHz、2 kHz 和 8 kHz 采样会发生什么？\n请列表比较这三种频率。"
                try await send(next, via: composer, sessionID: mainID, animate: true)
                try await completed("一串零", in: mainID)
                main.scrollToLatest()
                try await until("latest action visible") { main.collection.visibleCells.contains { $0 is MessageCell } && main.messages.count >= 4 }
                try picture("followup")
                try check("second_turn_same_session", store.activeStudySessionID == mainID && store.messages.filter { $0.role == .user }.count == 2)
                func actualQuestionInk() -> Bool {
                    guard let field = first(UITextView.self, in: main.view, where: {
                        $0.accessibilityIdentifier == "chat-question-text" && $0.text == next
                    }), field.textStorage.length > 0 else { return false }
                    let ink = WeiBeiNativePalette.ink(for: store.appearanceMode)
                    let actual = field.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
                    result["question_ink_\(store.appearanceMode.isDark ? "night" : "day")"] = [
                        "desired": ink.description, "rendered": actual?.description ?? "-", "typing": field.textColor?.description ?? "-"
                    ]
                    return actual == ink && questionFits(next, in: window)
                }
                func verifyPalette(_ dark: Bool) async throws {
                    let key = dark ? "dark_ink" : "paper_ink"
                    store.appearancePreference = dark ? .dark : .light
                    do {
                        try await until("actual visible paragraph and table change ink", seconds: 8) {
                            window.layoutIfNeeded()
                            guard store.appearanceMode.isDark == dark, main.jumpToLatestAppearance == store.appearanceMode,
                                  main.view.backgroundColor == .clear, actualQuestionInk() else { return false }
                            let bodies = main.collection.visibleCells.compactMap { ($0 as? MessageCell)?.body }
                            let ink = WeiBeiNativePalette.ink(for: store.appearanceMode)
                            let labels = bodies.flatMap { [$0.label] + $0.attachmentLabels }
                            return ["先比较信号", "低于 750"].allSatisfy { marker in
                                labels.contains { label in
                                    let text = label.attributedText
                                    let range = (text.string as NSString).range(of: marker)
                                    return range.location != NSNotFound && (text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor) == ink
                                }
                            }
                        }
                        try check(key, true)
                    } catch {
                        checks[key] = "failed"
                        result[key + "_reason"] = error.localizedDescription
                        try write("running")
                    }
                }
                try await verifyPalette(true)
                try picture("chat-dark")
                // Keep the still visible in the recording, then exercise a quick round trip.
                try await Task.sleep(for: .milliseconds(1150))
                try picture("settled-night")
                try await verifyPalette(false)
                try await verifyPalette(true)
                try await verifyPalette(false)
                try picture("settled-light")
                store.select(itemID: material.id)
                store.openCourseNote(note.id)
                store.paneState.setDocumentPanes(reader: true, agent: true, notes: true)
                _ = try await waitEditorReady(store, noteID: note.id)
                let marks = ["READ", "CHAT", "NOTE"]
                func probe(_ mark: String) -> HoverPassThroughRegion.Probe? {
                    first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "\(mark)-title-hover" && !$0.bounds.isEmpty }
                }
                try await until("three mounted title rows") { marks.compactMap(probe).count == 3 && visiblePanes(in: window).count == 3 }
                try picture("theme-reflow")
                try check("paper_question_after_reflow", actualQuestionInk())
                let probes = marks.compactMap(probe)
                let rows = probes.map { rect($0, in: window) }
                let initial = visiblePanes(in: window).map { rect($0, in: window) }
                try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.bounds.midY))
                try await until("title rows release") { probes.allSatisfy { $0.toolbarVisible == false } }
                for i in [0, 1, 2, 1] {
                    let row = rows[i]
                    try await sendWorkspacePointer(to: CGPoint(x: row.midX, y: row.midY))
                    try await until("only \(marks[i]) reveals") {
                        probes.enumerated().allSatisfy { $0.element.toolbarVisible == ($0.offset == i) }
                    }
                    _ = try await verifyTitleCenter(marks[i], row: row, tolerance: 1)
                    if i == 1 { try picture("panes") }
                }
                try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.bounds.midY))
                try await until("toolbar left document unobstructed") { probes.allSatisfy { $0.toolbarVisible == false } }
                try check("native_tab_hover", visiblePanes(in: window).map { rect($0, in: window) } == initial)
                try picture("reading")
                try check("paper_question_after_hover", actualQuestionInk())
                let long = "请把刚才的采样问题写成长公式，再给一个表格。\n1. 保留最后的相位项。\n2. 长变量 frequency_response_at_the_critical_sampling_rate 也要保留。\n最后，给出直观结论。"
                try await send(long, via: composer, sessionID: mainID)
                try await until("multiline question reflows inside narrow native pane") { questionFits(long, in: window) && composer.text.isEmpty }
                try picture("bubble")
                try await completed("最后一列", in: mainID)
                main.scrollToLatest()
                let mathID = try unwrap(store.messages.last?.id, "wide reply")
                await main.revealMessage(mathID)
                func controls() -> [HorizontalScrollBar] {
                    descendants(HorizontalScrollBar.self, in: main.collection).filter {
                        isVisible($0, in: window) && rect(main.collection, in: window).contains(rect($0, in: window))
                    }
                }
                try await until("wide formula and table can scroll") { controls().count >= 2 }
                try picture("formula")
                let bars = controls()
                let wide = bars.compactMap(\.scroll)
                for bar in bars {
                    let item = try unwrap(bar.scroll, "missing scroller")
                    let frame = rect(bar, in: window)
                    try await sendWorkspacePointer(to: CGPoint(x: frame.maxX - 2, y: frame.maxY - 2), click: true)
                    try await until("mouse reached end of overflowing content") { item.contentOffset.x >= item.contentSize.width - item.bounds.width - 1 }
                    let end = item.contentOffset.x
                    let keyCheck = "native_keys_\(Int(frame.maxY))"
                    result[keyCheck + "_focus"] = bar.isFirstResponder
                    try write("running")
                    do {
                        _ = try await ui("left-arrow", "SceneWindow")
                        try await until("left arrow moves selected surface", seconds: 4) { item.contentOffset.x < end - 1 }
                        _ = try await ui("right-arrow", "SceneWindow")
                        try await until("right arrow restores last term or column", seconds: 4) { item.contentOffset.x >= end - 1 }
                        try check(keyCheck, true)
                    } catch {
                        checks[keyCheck] = "failed"
                        result[keyCheck + "_error"] = error.localizedDescription
                        try write("running")
                        if item.contentOffset.x < end - 1 { try await sendWorkspacePointer(to: CGPoint(x: frame.maxX - 2, y: frame.maxY - 2), click: true) }
                    }
                }
                try await until("last column readable") { wide.allSatisfy { $0.contentOffset.x + $0.bounds.width >= $0.contentSize.width - 1 } }
                try picture("overflow")
                result["wide_surfaces"] = wide.map { [Double($0.bounds.width), Double($0.contentSize.width), Double($0.contentOffset.x)] }
                try check("wide_answer_scroll", wide.count >= 2)
                main.scrollToLatest()
                try await until("last line on screen") {
                    main.collection.indexPathsForVisibleItems.contains { $0.section == main.messages.count - 1 && $0.item == (main.messages.last?.blocks.count ?? -1) + 1 }
                }
                try picture("table")
                try check("wide_answer_tail", main.messages.last?.copyableMarkdown.contains("最后一列") == true)
                let reader = try unwrap(first(UITextView.self, in: window) { $0.delegate is SelectablePlainTextReader.Coordinator }, "missing native reader")
                let range = (reader.text as NSString).range(of: passage)
                try require(range.location != NSNotFound, "selected source missing")
                reader.selectedRange = range
                reader.delegate?.textViewDidChangeSelection?(reader)
                try await until("selection attached") { store.selectionAttachments.first?.text == passage && store.selectionAnchor != nil }
                store.askSelection()
                func floatingComposer() -> Composer? { first(Composer.self, in: window) { $0 !== composer && $0.isFirstResponder } }
                try await until("floating composer focus") { floatingComposer() != nil }
                let floatingID = try unwrap(store.activeSelectionAskThreadID, "floating session")
                let input = try unwrap(floatingComposer(), "floating input")
                let small = "帮我把选中这句解释得更直白一点。\n我知道什么是采样，想知道它怎么影响我们看到的车轮。\n保留最后的结论。"
                try await send(small, via: input, sessionID: floatingID)
                try await completed("这就是混叠", in: floatingID)
                let firstID = try unwrap(store.conversationMessages(in: floatingID).first { $0.role == .user }?.id, "floating question")
                let floating = try unwrap(conversation(containing: firstID), "floating controller")
                await floating.revealMessage(firstID)
                try await until("initial floating question complete") { questionFits(small, in: window) }
                func panel() throws -> CGRect {
                    main.view.convert(try unwrap(ConversationSelectionPanelProbe.PanelView.rectangles(in: main.view).first, "floating panel frame"), to: window)
                }
                var sizes: [CGFloat] = [try panel().width]
                for delta: CGFloat in [38, -58, 20] {
                    let before = try panel()
                    let values = [before.maxX - 3, before.midY, delta, 0].map { String(Double($0)) }
                    _ = try await ui("drag-window-point", "SceneWindow", value: values.joined(separator: ","))
                    try await until("real drag remeasures the floating user bubble") {
                        let resized = try panel().width
                        return abs(resized - before.width) > 5 && questionFits(small, in: window)
                    }
                    sizes.append(try panel().width)
                    try picture("floating")
                }
                result["floating_widths"] = sizes
                try check("floating_question_reflow", store.activeStudySessionID == mainID && store.messages.last?.id == mathID && questionFits(small, in: window))
                floating.scrollToLatest()
                try await until("floating tail appears") {
                    floating.collection.indexPathsForVisibleItems.contains { $0.section == floating.messages.count - 1 && $0.item == (floating.messages.last?.blocks.count ?? -1) + 1 }
                }
                try picture("restored")
                store.dismissFloatingSelectionAgent()
                try await until("floating selection closed") { bridge.floatingResizeStateForCheck()["registered"] == false }
                try await clickToolbar("gearshape")
                try await waitForControl("settings-section-about")
                try await until("workspace hidden from the settings accessibility tree") {
                    first(StableDocumentSplitView.self, in: window)?.accessibilityElementsHidden == true
                }
                try await run([.press("settings-section-about"), .press("settings-feedback")])
                try await run([.fill("feedback-title", "Chat layout"), .fill("feedback-body", "Check the final line and the last column.")])
                try await run([.press("feedback-version"), .press("feedback-copy")])
                let copied = try unwrap(UIPasteboard.general.string, "no draft on clipboard")
                try check("feedback_private_copy", copied == "Chat layout\n\nCheck the final line and the last column.")
                try picture("settings")
                _ = try await ui("escape-key", "SceneWindow")
                try await until("only the feedback sheet closes") {
                    guard store.settingsPresented else { return false }
                    return try await el("feedback-title") == nil
                }
                try await run([.press("settings-feedback"), .press("feedback-copy")])
                try check("feedback_draft_resumed", UIPasteboard.general.string == copied)
                try await run([.press("feedback-close"), .press("settings-panel-close")])
                try await until("workspace reopened") { !settingsMounted(in: [window]) && first(StableDocumentSplitView.self, in: window)?.accessibilityElementsHidden == false }
                try await clickToolbar("gearshape")
                try await waitForControl("settings-feedback")
                try picture("remember")
                try check("settings_remembers_page", store.settingsPresented && store.feedbackDraft.title == "Chat layout")
                try await run([.press("settings-panel-close")])
                try await until("settings closed") { !store.settingsPresented }
                let nextDraft = "如果重新取样呢？"
                let stopTarget = "请放慢一点，逐步说明采样间隔和时间轴的关系。"
                try await send(stopTarget, via: composer, sessionID: mainID)
                try await until("stop during a real streamed answer") {
                    store.isAgentRunning(in: mainID) && store.agentStreaming.text.hasSuffix("**采样间隔") && composer.text.isEmpty
                }
                let received = store.agentStreaming.text
                setComposer(composer, text: nextDraft)
                try await until("next question saved while streaming") { store.composerDraft(for: mainID) == nextDraft }
                _ = try await ui("press", "stop-answer", value: "停止回答")
                try await until("interrupted turn preserves output and the next draft") {
                    guard !store.isAgentRunning(in: mainID), let last = store.messages.last else { return false }
                    return last.completionState == .interrupted && last.text.hasPrefix(received) &&
                        store.composerDraft(for: mainID) == nextDraft && composer.text == nextDraft &&
                        main.messages.last?.markdown.contains("时间轴") == true
                }
                try await until("the stopped reply finished rendering") {
                    guard let stopped = main.messages.last else { return false }
                    return stopped.state == .stopped && stopped.revision == stopped.displayedRevision
                }
                let stopped = try unwrap(main.messages.last, "stopped reply")
                result["interrupted_displays"] = [stopped.copyableText, stopped.copyableMarkdown, received]
                try check("native_stop_display_and_source", stopped.copyableText.hasSuffix("叫作采样间隔") &&
                          stopped.copyableMarkdown == received && received.hasSuffix("**采样间隔"))
                try picture("stop")
                try check("native_stop_keeps_draft", true)
                // Keep the finished frame on screen for the recording.
                try await Task.sleep(for: .milliseconds(1650))
                try mark("demo-stop")
                try await until("screen recording finalized") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                try require(!checks.values.contains("failed"), "at least one client check failed")
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "toolbar" || scenario == "scale" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                store.interfaceLanguage = .chinese
                store.appearanceStyle = .paperInk
                store.appearancePreference = .light
                store.setInterfaceTextScale(.standard)
                if store.courseLibraryRootURL == nil { store.bootstrapDefaultLibraryIfNeeded() }
                let front = root.appendingPathComponent("信号与系统.txt")
                let back = root.appendingPathComponent("课堂练习.txt")
                let sketch = root.appendingPathComponent("采样笔记.md")
                try "第二讲    采样和混叠\n\n从连续到离散\n\n采样是把连续信号转换为离散序列的过程。每一次采样，都会记录一个时刻的信号值。\n\n看一看电影里车轮的辐条。为什么车轮向前转动，画面里却像在倒退？\n\n试着改变采样频率，观察它对还原信号的影响。".write(to: front, atomically: true, encoding: .utf8)
                try "练习    相机里的车轮\n\n1. 每秒拍摄 24 张照片，车轮每秒转 23 圈。每两帧之间，辐条向前转了几度？\n\n2. 如果倒着转，最少需要多少度？\n\n3. 改成每秒拍摄 60 张照片，再算一次。".write(to: back, atomically: true, encoding: .utf8)
                try "# 采样笔记\n\n## 观察\n\n两帧之间，车轮向前转了 **350°**。\n\n## 换个角度\n\n- 顺时针转 350°\n- 逆时针转 10°\n\n两者到达同一个位置。".write(to: sketch, atomically: true, encoding: .utf8)
                let a = try await importHoverMaterial(front, into: store)
                let b = try await importHoverMaterial(back, into: store)
                let notes: [StudyItem] = await withCheckedContinuation { cont in
                    store.importFiles([sketch], selectsFirstImportedItem: false, markdownAsNotes: true) { cont.resume(returning: $0) }
                }
                let note = try unwrap(notes.first, "missing note")
                store.select(itemID: a.id)
                store.select(itemID: b.id)
                store.selectReaderTab(a.id)
                store.openCourseNote(note.id)
                store.paneState.setDocumentPanes(reader: true, agent: true, notes: true)
                _ = store.createStudySession(courseID: nil)
                store.setAgentProviderID(.custom)
                store.updateAgentBaseURL(endpoint)
                store.setAgentAuthMethod(.apiKey)
                store.updateModelName("catalyst-local-check")
                try require(AgentAccountService.shared.startAPIKeyLogin("catalyst-test-only", provider: .custom, baseURL: endpoint), "fixture credentials")
                let editorWeb = try await waitEditorReady(store, noteID: note.id)
                let window = try unwrap(editorWeb.window, "missing document window")
                let marks = ["READ", "CHAT", "NOTE"]
                func probe(_ mark: String) -> HoverPassThroughRegion.Probe? {
                    first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "\(mark)-title-hover" && !$0.bounds.isEmpty }
                }
                try await until("all three panes, paper tabs, draft and real UI") {
                    store.readerTabMaterials.map(\.id) == [a.id, b.id] && store.selectedItemID == a.id &&
                    marks.compactMap(probe).count == 3 && visiblePanes(in: window).count == 3 && AgentProviderReadiness.isReadyToChat(for: store)
                }
                let composer = try unwrap(first(Composer.self, in: window), "missing input")
                let question = "电影里的车轮为什么会倒转？请用采样解释一下。"
                setComposer(composer, text: question)
                try await until("compose") { store.agentDraft == question }
                try submitComposer(composer)
                try await until("lesson answer") {
                    !store.isAgentRunningInActiveChat && store.messages.last?.text.contains("这就是混叠") == true
                }
                let path = LabMetrics.directory
                func picture(_ name: String) throws {
                    try snap(window, "demo-" + name + ".png")
                    if let time = try? String(contentsOf: path.appendingPathComponent("demo-running"), encoding: .utf8), let start = Double(time) {
                        result["time_" + name] = Date().timeIntervalSince1970 - start
                    }
                }
                let middle = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
                func release() async throws {
                    try await sendWorkspacePointer(to: middle)
                    try await until("exit releases all headings") { marks.allSatisfy { probe($0)?.toolbarVisible == false } }
                }
                try await release()
                let frames = visiblePanes(in: window).map { rect($0, in: window) }
                let rows = marks.compactMap(probe).map { rect($0, in: window) }
                guard let read = probe("READ") else { throw Failure("READ probe") }
                let pointer = CGPoint(x: rows[0].midX, y: rows[0].midY)
                try Data().write(to: path.appendingPathComponent("demo-start"))
                try await until("recording started") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-running").path) }
                try picture("reading")
                func enter(_ i: Int) async throws {
                    try await sendWorkspacePointer(to: CGPoint(x: rows[i].midX, y: rows[i].midY))
                    try await until("only \(marks[i]) opens") {
                        marks.enumerated().allSatisfy { probe($0.element)?.toolbarVisible == ($0.offset == i) }
                    }
                    _ = try await verifyTitleCenter(marks[i], row: rows[i], tolerance: 1)
                }
                if scenario == "toolbar" {
                try await enter(0)
                try await until("paper tabs expand with the active header") { read.bounds.height > rows[0].height }
                try picture("panes")
                func choose(_ index: Int, id: String) async throws {
                    let row = rows[0], point = CGPoint(x: row.minX + row.width * (index == 0 ? 0.24 : 0.74), y: row.minY - PaneTitleMetrics.slipHeight(1) / 2)
                    try await sendWorkspacePointer(to: CGPoint(x: (pointer.x + point.x) / 2, y: row.minY + 2))
                    try await sendWorkspacePointer(to: point)
                    try await until("reader slips stay active along diagonal") { read.toolbarVisible == true }
                    try await sendWorkspacePointer(to: point, click: true)
                    try await until("paper tab \(index) switches source without touching the editor") {
                        store.selectedItemID == id && store.activeNoteItemID == note.id && store.readerTabMaterials.count == 2
                    }
                }
                try await choose(1, id: b.id)
                try picture("switch")
                try await choose(0, id: a.id)
                try check("paper_tab_diagonal_switch_back", store.selectedItemID == a.id && store.readerTabIDs.count == 2)
                try await enter(1)
                try picture("chat")
                try await enter(2)
                try picture("note")
                try await release()
                try check("only_intended_header", visiblePanes(in: window).map { rect($0, in: window) } == frames)
                let before = read.visits, prior = read.openings
                // Send the path through the same AppKit event queue as toolbar acceptance.
                // End above both title AND slips, with a measured margin on either side.
                let yEnd = rows[0].minY - PaneTitleMetrics.slipHeight(1) - 12
                for dy: CGFloat in [60, 24, 10, 0, -10, -30, yEnd - pointer.y] {
                    try require(bridge.postWorkspaceMoveForCheck(CGPoint(x: pointer.x, y: pointer.y + dy)), "could not post window movement")
                    try await Task.sleep(for: .milliseconds(8))
                }
                result["sweep"] = ["visits": read.visits-before, "openings": read.openings-prior,
                                   "armed": read.armedForCheck ? 1 : 0]
                try await until("AppKit pass crosses the header and exits") { read.visits > before && !read.armedForCheck && read.toolbarVisible == false }
                try check("passing_pointer_does_not_open", read.openings == prior)
                result["crossed_row_events"] = read.visits - before
                try await enter(1)
                let drag = [rows[1].midX, rows[1].midY, CGFloat(24), CGFloat(94)].map { String(Double($0)) }
                _ = try await ui("drag-window-point", "SceneWindow", value: drag.joined(separator: ","))
                try await release()
                try check("vertical_drag_keeps_order", visiblePanes(in: window).map { rect($0, in: window) } == frames)
                try await enter(0)
                try await choose(1, id: b.id)
                try await release()
                try picture("released")
                } else {
                    store.selectReaderTab(b.id)
                }
                try await until("second plain text tab is laid out") {
                    first(UITextView.self, in: window) { $0.text?.hasPrefix("练习    相机里的车轮") == true && $0.bounds.width > 0 } != nil
                }
                let reader = try unwrap(first(UITextView.self, in: window) {
                    $0.text?.hasPrefix("练习    相机里的车轮") == true
                }, "the second reading tab must be a text view")
                func firstLinesVisible(_ scale: String) async throws {
                    try await checkUntil("headings_clear_first_lines_" + scale, "text and notes below their own header") {
                        window.layoutIfNeeded()
                        guard let read = probe("READ"), let note = probe("NOTE"),
                              let top = try await editorWeb.evaluateJavaScript("document.querySelector('.ProseMirror > :first-child')?.getBoundingClientRect().top") as? NSNumber else { return false }
                        let readBottom = rect(read, in: window).maxY
                        let noteBottom = rect(note, in: window).maxY
                        let firstLine = reader.convert(reader.caretRect(for: reader.beginningOfDocument), to: window).minY
                        let heading = rect(editorWeb, in: window).minY + CGFloat(top.doubleValue)
                        result["first_lines_" + scale] = ["read_title_end":readBottom, "read":firstLine, "note_title_end":noteBottom, "note":heading]
                        return firstLine > readBottom && heading > noteBottom && heading < window.bounds.height && firstLine < window.bounds.height
                    }
                }
                try await firstLinesVisible("standard")
                let sample = (reader.text as NSString).range(of: "每秒拍摄 24 张照片")
                try require(sample.location != NSNotFound, "test passage missing")
                let pending = "每秒 24 帧意味着什么？"
                setComposer(composer, text: pending)
                try await until("draft before selecting text") { store.agentDraft == pending }
                try require(reader.becomeFirstResponder(), "the reading pane cannot take focus")
                reader.selectedRange = sample
                func checkPosition(_ stage: String) async throws {
                    try await checkUntil("menu_follows_" + stage, "menu stays with the selected line") {
                        window.layoutIfNeeded()
                        let surfaces = descendants(ConversationSelectionPanelProbe.PanelView.self, in: window).filter { isVisible($0, in: window) }
                        result["geometry_" + stage] = ["surfaces": surfaces.count, "selected": reader.selectedRange.length,
                            "anchored": store.selectionAnchor != nil, "isFocused": reader.isFirstResponder, "draft": store.agentDraft == pending,
                            "range": NSStringFromRange(reader.selectedRange)] as [String: Any]
                        guard let range = reader.selectedTextRange, !range.isEmpty,
                              let surface = surfaces.first, let anchor = store.selectionAnchor else { return false }
                        let frame = rect(surface, in:window)
                        let box = reader.selectionRects(for: range).map(\.rect).reduce(CGRect.null) { $0.union($1) }
                        let text = reader.convert(box, to: window)
                        let target = SelectionAnchorContentPoint.fromLocalPoint(CGPoint(x: box.midX, y: box.maxY), in: reader)
                        result["panel_" + stage] = ["x":frame.minX, "y":frame.minY, "w":frame.width, "h":frame.height, "menu_x":frame.midX, "selection_x":text.midX, "text_min":text.minY, "text_max":text.maxY, "anchor_y":anchor.y, "target":target?.y ?? -1000]
                        return !text.isEmpty && !frame.intersects(text) && abs((target?.y ?? -1000) - anchor.y) < 1 &&
                            abs(text.midX - frame.midX) < 2 && frame.minY >= text.maxY && window.bounds.contains(frame) &&
                            store.agentDraft == pending && reader.selectedRange == sample
                    }
                    let response = try await ui("pdf-window", stage)
                    let file = try unwrap(response["image"] as? String, "missing client screenshot")
                    try Data(contentsOf: URL(fileURLWithPath: file)).write(to:path.appendingPathComponent("onboarding-range-" + stage + ".png"))
                }
                try await checkPosition("before")
                let originalSelection = store.selectionContext?.id
                let pinned = store.selectionAttachments.map(\.id)
                func currentPointSize() -> CGFloat {
                    (reader.attributedText.attribute(.font, at: sample.location, effectiveRange: nil) as? UIFont)?.pointSize ?? 0
                }
                let initialSize = currentPointSize()
                store.setInterfaceTextScale(.maximum)
                try await until("plain text follows 160 percent scale inside three panes") {
                    abs(currentPointSize() - 24) < 0.1 && reader.selectedRange == sample && reader.window === window
                }
                try await firstLinesVisible("maximum")
                try await checkPosition("maximum")
                try picture("scale")
                store.setInterfaceTextScale(.standard)
                try await until("text returns to the same selection") { abs(currentPointSize() - initialSize) < 0.1 && reader.selectedRange == sample }
                try await checkPosition("restored")
                try check("plain_text_scale_retains_selection", reader.window === window && store.selectedItemID == b.id && originalSelection != nil && originalSelection == store.selectionContext?.id && pinned == store.selectionAttachments.map(\.id))
                if scenario == "scale" {
                    try Data().write(to: path.appendingPathComponent("demo-stop"))
                    try await until("screen recording done") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                    try write("diagnostic_passed")
                    return exitIfRequested(0)
                }
                reader.selectedRange = NSRange(location: sample.location, length: 0)
                let initialOrder = store.visibleDocumentPaneOrder
                try require(initialOrder == [.reader, .agent, .notes], "unexpected pane layout")
                func moveChat(from: Int, to: Int, order: [WorkspacePaneRole]) async throws {
                    try await sendWorkspacePointer(to: CGPoint(x: rows[from].midX, y: rows[from].midY))
                    try await until("chat title is ready to drag") { probe("CHAT")?.toolbarVisible == true }
                    let frame = try unwrap(probe("CHAT").map { rect($0, in: window) }, "chat header gone")
                    let target = rows[to].midX
                    let delta = [frame.midX, frame.midY, target - frame.midX, CGFloat(0)].map { String(Double($0)) }
                    _ = try await ui("drag-window-point", "SceneWindow", value: delta.joined(separator: ","))
                    try await until("horizontal drag moves visible panes with their contents") {
                        guard store.visibleDocumentPaneOrder == order, let chat = probe("CHAT") else { return false }
                        return abs(rect(chat, in: window).midX - target) < frame.width / 2 && store.threePaneReorderDrag == nil
                    }
                    try await release()
                }
                try await moveChat(from: 1, to: 2, order: [.reader, .notes, .agent])
                try picture("reordered")
                try await moveChat(from: 2, to: 1, order: initialOrder)
                try check("horizontal_drag_preserves_contents", store.activeNoteItemID == note.id && store.selectedItemID == b.id && store.messages.last?.text.contains("这就是混叠") == true)
                let liveInput = try unwrap(first(Composer.self, in: window) { isVisible($0, in: window) && $0.bounds.height > 0 }, "active split composer")
                try require(liveInput.becomeFirstResponder(), "draft not focused")
                let observations = (1...40).map { i in "第\(i) 帧　转过 \(i * 350)°，相对上一帧退了 10°。" }
                let pasted = (["请帮我检查这组逐帧记录。"] + observations + ["最后一帧还符合这个规律吗？"]).joined(separator: "\n")
                UIPasteboard.general.string = pasted
                _ = try await ui("select-all-and-paste", "SceneWindow")
                try await checkUntil("paste_tall_draft", "pasted draft scrolls on its own and keeps the response visible") {
                    window.layoutIfNeeded()
                    guard let transcript = conversation(), let selected = liveInput.selectedTextRange else { return false }
                    let caret = liveInput.caretRect(for: selected.end)
                    let box = rect(liveInput, in: window), feed = rect(transcript.view, in: window)
                    result["tall_draft"] = ["cursor":caret.maxY,"bottom":liveInput.bounds.maxY,"offset":liveInput.contentOffset.y,
                        "height":box.height,"text":liveInput.contentSize.height,"chat":feed.height,"window":window.bounds.height]
                    return liveInput.isScrollEnabled && liveInput.text == pasted && store.agentDraft == pasted &&
                        liveInput.contentSize.height > box.height && window.bounds.contains(box) && feed.maxY <= box.minY + 1 &&
                        feed.height > box.height && liveInput.contentOffset.y > 0 && caret.maxY <= liveInput.bounds.maxY + 1
                }
                try picture("longdraft")
                UIPasteboard.general.string = "第 40 帧会回到哪里？"
                _ = try await ui("select-all-and-paste", "SceneWindow")
                try await checkUntil("replace_long_draft", "select all and replace releases the view and caret") {
                    store.agentDraft == "第 40 帧会回到哪里？" && !liveInput.isScrollEnabled &&
                    liveInput.bounds.height < (liveInput.font?.lineHeight ?? 20) * 2 && abs(liveInput.contentOffset.y) < 1
                }
                try picture("shortdraft")
                try await checkStep("copy_mixed_pdf_both_directions") {
                    try await verifyPDFImageSelection(in: window, directory: root)
                }
                try picture("return")
                try Data().write(to: path.appendingPathComponent("demo-stop"))
                try await until("recording saved") { FileManager.default.fileExists(atPath: path.appendingPathComponent("demo-done").path) }
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if scenario == "toolbar" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                try await until("the workspace owns its document window") {
                    allScenes().contains { $0.titlebar?.toolbar?.identifier == "weibei.workspace" && $0.keyWindow != nil }
                }
                let scene = try unwrap(allScenes().first { $0.titlebar?.toolbar?.identifier == "weibei.workspace" }, "workspace window unavailable")
                let window = try unwrap(scene.keyWindow, "workspace window unavailable")
                result["update_widths"] = try await verifyUpdateToolbar(store, window: window, endpoint: endpoint)
                try check("dynamic_update_toolbar", true)
                let notesURL = root.appendingPathComponent("阅读提纲.txt"), pdfURL = root.appendingPathComponent("阅读讲义.pdf")
                try "阅读提纲".write(to: notesURL, atomically: true, encoding: .utf8)
                try writeReadingCheckPDF(at: pdfURL)
                let material = try await importHoverMaterial(notesURL, into: store), pdf = try await importHoverMaterial(pdfURL, into: store)
                result["windowed_reader_hover"] = try await verifySingleReaderHover(store, in: window, pdf: pdf, originalMaterial: material)
                try check("windowed_reader_pointer", true)
                result["workspace_full_screen_transition"] = try await enterWorkspaceFullScreen(scene)
                try await until("the full-screen toolbar is attached") { fullScreenHover(in: window) != nil }
                result["single_reader_full_screen_hover"] = try await verifySingleReaderHover(store, in: window, pdf: pdf, originalMaterial: material)
                try check("full_screen_pdf_toolbar_handoff", true)
                try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.bounds.midY))
                try await until("full-screen toolbar hidden") { fullScreenHover(in: window)?.toolbarVisible == false }
                AppDelegate.updates.checkForUpdates()
                try await until("existing update brought into focus in full screen") { fullScreenHover(in: window)?.toolbarVisible == true }
                try require(AppDelegate.updates.status == .ready && !bridge.updateNotesVisibleForCheck(), "focus changed the install choice or opened notes")
                try await run([.hover("workspace-update")])
                try await until("full-screen update notes") { bridge.updateNotesVisibleForCheck() }
                try await run([.shot("Full-screen update notes")])
                try check("full_screen_update_focus", true)
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }
            if let previous = try? Data(contentsOf: resultURL), let saved = try JSONSerialization.jsonObject(with: previous) as? [String: Any],
               saved["status"] as? String == "awaiting_reopen" {
                (result, checks) = (saved, saved["checks"] as? [String: String] ?? [:])
                store.continueLastWork()
                store.ensureAllStudySessionMessagesLoaded()
                try await until("reopened note editor") { !store.activeNoteIsLoading && store.noteText.contains(noteMarker) }
                let renderedMarker = String(decoding: try JSONEncoder().encode(finalMarker), as: UTF8.self)
                try await until("reopened note editor content") {
                    guard let wv = await editor(documentID: store.activeNoteEditorDocumentID) else { return false }
                    return (try? await wv.evaluateJavaScript("document.querySelector('.ProseMirror')?.textContent?.includes(\(renderedMarker)) === true") as? Bool) == true
                }
                let history = store.studySessions.flatMap(\.messages)
                try check("reopen_original_note_and_session_files",
                          store.noteText.contains(finalMarker)
                          && history.contains { $0.text.contains(finalMarker) && $0.completionState == .completed }
                          && history.contains { $0.role == .assistant && $0.completionState == .interrupted && !$0.text.isEmpty })
                try await until("reopened conversation display") { conversation()?.messages.last?.original?.completionState == .interrupted }
                if let window = conversation()?.view.window { try snap(window, "workspace.png") }
                try write("passed")
                return exitIfRequested(0)
            }

            try check("mac_idiom_and_isolated_storage", UIDevice.current.userInterfaceIdiom == .mac
                      && root.path.contains(".businesscheck/") && WeiBeiAgentDataPaths.nativeAgentDirectory.path.contains(".businesscheck/"))
            try check("original_update_service_through_native_bridge", AppDelegate.updates.status != .failed)
            try await checkUntil("native_workspace_toolbar_controls", "native workspace toolbar controls") {
                allScenes().contains { scene in
                    let items = toolbarItems(in: scene.titlebar?.toolbar)
                    return items.count == 3 && items.allSatisfy {
                        guard let host = $0.uiView as? CatalystTopBar.HostingView else { return false }
                        host.layoutIfNeeded()
                        let parent = sequence(first: host as UIResponder, next: { $0.next }).dropFirst().first { $0 is UIViewController } as? UIViewController
                        let sz = $0.uiView.intrinsicContentSize
                        return parent != nil && host.controller.parent === parent && host.controller.view.superview === host
                            && host.controller.sizingOptions.contains(.intrinsicContentSize) && $0.isEnabled && $0.uiView.isUserInteractionEnabled
                            && $0.uiView.window != nil && !$0.uiView.bounds.isEmpty && sz.width > 0 && sz.height > 0
                            && $0.uiView.bounds.width + 1 >= sz.width && $0.uiView.bounds.height + 1 >= sz.height
                            && !$0.label.isEmpty && (($0.itemMenuFormRepresentation as? UIMenu)?.children.contains { $0 is UIAction } == true)
                    }
                }
            }
            try await checkStep("update_popover_first_pointer_click", verifyUpdatePopoverInput)
            result["update_notes_page_anchor"] = try await verifyUpdatePopoverPageInput(store: store)
            try check("update_popover_page_anchor_and_first_pointer_click", true)
            try await checkStep("library_onboarding_failure_retry_picker_cancel_and_recovery") { try await verifyLibraryOnboarding(store) }
            UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")

            let origPref = store.appearancePreference
            for role in [WorkspacePaneRole.reader, .agent, .notes] {
                let initial = store.isPaneVisible(role)
                for expected in [false, true] {
                    try await clickToolbar(role.systemImage)
                    try await until("\(role.rawValue) changes after native pointer click") { (store.isPaneVisible(role) == initial) == expected }
                }
                try check("native_toolbar_\(role.rawValue)_pointer_toggle", true)
            }
            let libraryWasOpen = store.showLibrary
            for expected in [false, true] {
                try await clickToolbar("sidebar.left")
                try await until("library changes after native pointer click") { (store.showLibrary == libraryWasOpen) == expected }
            }
            try check("native_toolbar_library_pointer_toggle", true)
            let appearanceWasDark = store.appearanceMode.isDark
            try await clickToolbar(appearanceWasDark ? "sun.max" : "moon")
            try await until("appearance changes after native pointer click") { store.appearanceMode.isDark != appearanceWasDark }
            try await clickToolbar(appearanceWasDark ? "moon" : "sun.max")
            try await until("appearance restores after native pointer click") { store.appearanceMode.isDark == appearanceWasDark }
            try check("native_toolbar_appearance_pointer_toggle", true)
            store.appearancePreference = origPref

            try await checkStep("native_toolbar_render_snapshots") {
                let tbItems = toolbarItems()
                try require(tbItems.count == 3, "toolbar snapshot groups unavailable")
                for item in tbItems {
                    try require(item.uiView.window != nil && !item.uiView.bounds.isEmpty, "toolbar snapshot host unavailable")
                    item.uiView.layoutIfNeeded()
                    try snap(item.uiView, item.itemIdentifier.rawValue.replacingOccurrences(of: "weibei.", with: "toolbar-") + ".png")
                }
            }

            try await clickToolbar("gearshape")
            try await checkUntil("native_toolbar_settings_pointer_open", "settings opens after native pointer click") { store.settingsPresented && settingsMounted() }
            store.settingsPresented = false
            try await until("settings closes after pointer-check cleanup") { !settingsMounted() }

            let origStyle = store.appearanceStyle
            store.appearanceStyle = .clearGlass
            try await checkUntil("signed_native_window_material", "native window material") { bridge.materialWindowCount() > 0 }
            store.appearanceStyle = origStyle

            let (material, note, persistedNote, inputs) = try await verifyImports(store: store, root: root, check: check)
            store.openCourseNote(note.id)
            store.paneState.setDocumentPanes(reader: true, agent: true, notes: true)
            let noteEditor = try await waitEditorReady(store, noteID: note.id)
            try await until("note and conversation viewports extend under the native toolbar") {
                guard let w = noteEditor.window, let chat = conversation(), chat.collection.window === w else { return false }
                let noteOK = near(rect(noteEditor, in: w).minY, 0) && noteEditor.scrollView.contentInsetAdjustmentBehavior == .never
                guard let title = first(HoverPassThroughRegion.Probe.self, in: w, where: {
                    $0.accessibilityIdentifier == "CHAT-title-hover" && !$0.bounds.isEmpty
                }) else { return false }
                // The viewport reaches the top. Content starts below the actual hover title.
                let contentTop = rect(chat.view, in: w).minY + chat.flow.topInset
                let chatOK = chatExtendsUnderToolbar(chat, in: w) && chat.collection.contentInsetAdjustmentBehavior == .never
                    && near(contentTop, rect(title, in: w).maxY) && chat.collection.contentInset.top == 0
                let panes = visiblePanes(in: w), fadeOK = panes.count == 3 && panes.allSatisfy { paneFadeValid($0, in: w, expectedBottom: w.safeAreaInsets.top) }
                if #available(iOS 26.0, *) {
                    guard let reader = byID("persistent-pane-reader", in: w), let text = first(UITextView.self, in: reader),
                          ([text, chat.collection, noteEditor.scrollView] as [UIScrollView]).allSatisfy({ $0.topEdgeEffect.isHidden }) else { return false }
                }
                return noteOK && chatOK && fadeOK
            }
            try check("original_import_reader_and_editor", noteEditor.bounds.width > 100 && noteEditor.bounds.height > 100)
            try await checkUntil("first_lines_clear_hover_titles", "first text and note rows clear the floating toolbar") {
                guard let w = noteEditor.window, let reader = byID("persistent-pane-reader", in: w),
                      let text = first(UITextView.self, in: reader, where: { $0.text?.contains("WB452_SOURCE") == true }),
                      let readTitle = byID("READ-title-hover", in: w), let noteTitle = byID("NOTE-title-hover", in: w),
                      let heading = try await noteEditor.evaluateJavaScript("document.querySelector('.ProseMirror > :first-child')?.getBoundingClientRect().top") as? NSNumber
                else { return false }
                let firstLine = text.convert(text.caretRect(for: text.beginningOfDocument), to: w).minY
                let noteLine = rect(noteEditor, in: w).minY + CGFloat(heading.doubleValue)
                return firstLine > rect(readTitle, in: w).maxY && firstLine < w.bounds.height &&
                    noteLine > rect(noteTitle, in: w).maxY && noteLine < w.bounds.height
            }
            result["native_toolbar_auto_hide_stable_reading_reader_hover"] = try await verifyAutoHide(in: noteEditor.window!, name: "native_toolbar_auto_hide_stable_reading")
            result["contextual_picker_layout"] = try await verifyContextualPickerAlignment(store, in: noteEditor.window!, noteEditor: noteEditor)
            try check("material_and_note_pickers_align", true)
            if scenario == "picker" {
                try write("diagnostic_passed")
                return exitIfRequested(0)
            }

            store.noteEditorCommand = NoteEditorCommand(kind: .insertMarkdown, markdown: "\n\n" + noteMarker)
            try await until("editor command acknowledged") { store.noteEditorCommand == nil && store.noteText.contains(noteMarker) }
            try check("original_editor_snapshot_and_note_write_gate", try await flushNote(persistedNote, marker: noteMarker, requireSnapshot: true))
            let pdfURL = try await verifyNotePDFExport(store: store, note: note, inputs: inputs, check: check)
            try await checkStep("pdf_image_and_native_drag_copy_keep_visible_page") { try await verifyPDFImageSelection(in: noteEditor.window!, directory: inputs) }

            let attachmentDir = store.currentAttachmentDirectory!
            try mkdir(attachmentDir)
            let imageURL = attachmentDir.appendingPathComponent("candidate-image.png")
            try unwrap(LabFixture.landscapePNG, "candidate attachment fixture is invalid").write(to: imageURL, options: .atomic)

            try await checkStep("chat_connection_settings_cancel_retry_models_and_draft") { try await verifyConnectionOnboarding(store, endpoint: endpoint) }
            let activeConn = store.activeAgentProfileID
            try check("active_connection_profile_matches_configuration", store.agentCredentialProfiles.contains {
                $0.id == activeConn && $0.provider == .custom && $0.authMethod == .apiKey && $0.baseURL == endpoint && $0.modelName == "catalyst-local-check"
            })
            _ = try store.createAgentConnection(provider: .openaiCodex, authMethod: .subscription, baseURL: "")
            store.selectAgentCredentialProfile(activeConn)
            try check("connection_profile_switch_back", store.activeAgentProfileID == activeConn
                      && store.agentProviderID == .custom && store.agentAuthMethod == .apiKey && store.agentBaseURL == endpoint && store.modelName == "catalyst-local-check")

            let fsResult = try await verifyFullScreenSettings(store: store, pdfURL: pdfURL, material: material, check: check, verifyAutoHide: verifyAutoHide)
            result["settings_full_screen"] = fsResult.settingsFullScreen
            result["native_toolbar_full_screen_auto_hide_stable_reading_reader_hover"] = fsResult.fullScreenReaderHover
            result["single_reader_full_screen_hover"] = fsResult.singleReaderHover

            store.select(itemID: material.id)
            try await until("original composer mounted") {
                AgentProviderReadiness.isConfigured(for: store) && conversation()?.view.window.map { first(Composer.self, in: $0) { $0.bounds.height > 0 } != nil } == true
            }
            let window = conversation()!.view.window!
            var composer = first(Composer.self, in: window)!
            let question = "读取这份候选资料，解释阅读位置。WB452_ITEM=\(material.id) WB452_IMAGE=\(imageURL.absoluteString)"
            setComposer(composer, text: question)
            try await until("local composer draft published") { store.agentDraft == question }
            store.agentDraft = question
            store.agentDraft = ""
            try await until("composer receives same-frame clearing") { composer.text.isEmpty }
            setComposer(composer, text: question)
            try await until("next local draft published") { store.agentDraft == question }

            func answerControl(_ path: String) async throws {
                var req = URLRequest(url: URL(string: endpoint + path)!)
                req.setValue("Bearer catalyst-test-only", forHTTPHeaderField: "Authorization")
                try require((try await URLSession.shared.data(for: req).1 as? HTTPURLResponse)?.statusCode == 204, "test answer \(path) failed")
            }
            try await answerControl("/hold-answer")
            try check("composer_prediction_enabled_by_default", store.composerPredictionsEnabled)
            try submitComposer(composer)
            try await checkStep("waiting_status_not_clipped") {
                let origMotion = store.motionPreference
                defer { store.motionPreference = origMotion }
                for pref in [origMotion, .reduce, .full] {
                    store.motionPreference = pref
                    let reduced = pref.resolvesReduceMotion(systemReduceMotion: UIAccessibility.isReduceMotionEnabled)
                    try await until("waiting status fits in \(pref.rawValue) motion") {
                        guard let v = conversation()?.view, let ind = waitingStatus(in: v), let w = ind.window,
                              descendants(v).contains(where: { $0 is AgentThinkingOrbitNSView }) == !reduced else { return false }
                        let f = rect(ind, in: w)
                        return f.width > 0 && f.height > 0 && sequence(first: ind, next: { $0.superview }).dropFirst().allSatisfy {
                            !$0.clipsToBounds || (f.minY >= rect($0, in: w).minY - 1 && f.maxY <= rect($0, in: w).maxY + 1)
                        }
                    }
                }
            }
            try await checkUntil("full_question_fits_native_bubble", "the full question fits the measured message cell") {
                questionFits(question, in: window)
            }
            let change = UIPasteboard.general.changeCount
            try await run([.press("chat-copy-question")])
            try await checkUntil("copy_preserves_full_question", "one click writes the entire multiline question to the system clipboard") {
                UIPasteboard.general.changeCount != change && UIPasteboard.general.string == question
            }
            try await answerControl("/continue-answer")
            try await until("real HTTP stream began") {
                store.isAgentRunningInActiveChat && store.agentStreaming.displayingChatID == store.activeStudySessionID && store.agentStreaming.text.count > 80
            }
            try await until("UIKit received real message") { conversation()?.messages.last?.original?.role == .assistant && conversation()?.messages.last?.blocks.isEmpty == false }
            let controller = conversation()!
            try check("return_clears_original_composer", composer.text.isEmpty)
            try check("status_disappears_at_first_text", waitingStatus(in: controller.view) == nil)
            let originalFirstBlock = controller.messages.last!.blocks.first!
            try await until("real HTTP stream completed", seconds: 60) { !store.isAgentRunningInActiveChat && store.messages.last?.text.contains(finalMarker) == true }
            try await until("UIKit final tail") { controller.messages.last?.markdown.contains(finalMarker) == true }
            let reply = store.messages.last!
            try check("original_http_agent_tools_and_uikit_stream", reply.completionState == .completed && !reply.sources.isEmpty && controller.messages.last!.blocks.first === originalFirstBlock)

            let followUp = "能按刚才那份资料再举个例子吗？我想看一下如果读到一半换去另一份资料，再回来时页面会停在哪儿，还有之前选中的那段文字会不会保留。"
            try await until("predicted follow-up arrives") { store.composerSuggestion(in: store.activeStudySessionID)?.text == followUp }
            try await waitForControl("agent-composer-suggestion")
            try await until("mounted composer registers the native Tab command") {
                guard let mounted = first(Composer.self, in: window, where: {
                    $0.window === window && !$0.isHidden && $0.text.isEmpty && $0.keyCommands?.contains { $0.input == "\t" } == true
                }) else { return false }
                composer = mounted
                return true
            }
            try snap(window, "composer-prediction.png")
            let msgIDs = store.messages.map(\.id)
            try require(composer.isFirstResponder || composer.becomeFirstResponder(), "could not focus the composer to accept the prediction")
            var visited = Set<ObjectIdentifier>(), repeated = false
            let focused: UIView? = window.firstViewResult { child in
                if !visited.insert(ObjectIdentifier(child)).inserted { repeated = true }
                return child.isFirstResponder ? child : nil
            }
            try check("single_pass_to_focused_composer", focused === composer && !repeated)
            composer.insertText("问")
            try await until("typing hides the suggestion") {
                store.composerDraft(for: store.activeStudySessionID) == "问" && composer.acceptSuggestion == nil
            }
            composer.deleteBackward()
            try await checkUntil("composer_prediction_after_deletion", "clear restores the same suggestion and keeps focus") {
                composer.isFirstResponder && composer.text.isEmpty && composer.selectedRange.location == 0 &&
                    composer.acceptSuggestion != nil && store.composerSuggestion(in: store.activeStudySessionID)?.text == followUp
            }
            _ = try await ui("type-tab", "agent-composer-compact")
            try await until("Tab turns the suggestion into an editable draft") {
                composer.text == followUp && composer.selectedRange.location == followUp.utf16.count && store.composerDraft(for: store.activeStudySessionID) == followUp
            }
            try check("composer_prediction_fills_draft_without_sending",
                      store.messages.map(\.id) == msgIDs && !store.isAgentRunningInActiveChat && store.composerSuggestion(in: store.activeStudySessionID) == nil)
            store.composerPredictionsEnabled = false
            if let id = store.activeStudySessionID { store.replaceComposerDraft("", for: id) }

            try await checkStep("native_citation_typography_and_hover_title") { try await verifyCitationPresentation(appearance: store.appearanceMode) }
            try check("original_source_navigation", store.openAgentReplySource(reply.sources[0]) && store.selectedItemID == material.id)
            if let imgIdx = controller.messages.last?.blocks.firstIndex(where: { $0.imageSources.contains(imageURL.absoluteString) }) {
                controller.collection.scrollToItem(at: IndexPath(item: imgIdx + 1, section: controller.messages.count - 1), at: .centeredVertically, animated: false)
                controller.collection.layoutIfNeeded()
            }
            try await checkUntil("original_attachment_loader", "original local image decoded") { controller.store.images.image(for: imageURL.absoluteString) != nil }
            try await checkUntil("image_mounted_in_visible_message", "image visible in its actual cell") {
                guard let body = controller.collection.visibleCells.compactMap({ ($0 as? MessageCell)?.body })
                    .first(where: { $0.record?.imageSources.contains(imageURL.absoluteString) == true }) else { return false }
                return descendants(UIImageView.self, in: body).contains { $0.image != nil && $0.window != nil && !$0.isHidden && $0.bounds.width > 100 && $0.bounds.height > 50 }
            }

            store.openCourseNote(note.id)
            try await until("original note selection completed") { store.activeNoteItemID == note.id && !store.activeNoteIsLoading && store.noteText.contains(noteMarker) }
            store.applyLastAgentAnswerToNote()
            try await until("original answer saved into note") { store.noteEditorCommand == nil && store.noteText.contains(finalMarker) }
            try check("original_answer_to_note", try await flushNote(persistedNote, marker: finalMarker))

            result["floating_rich_answer"] = try await verifySelectionChat(store, material: material, mainComposer: composer, mainConversation: controller)
            try check("selection_chat_composers_and_citation", true)
            try check("floating_math_diagram_and_layout", true)

            store.agentDraft = "WB452_STOP：持续输出，检查停止时保留已收到正文。"
            store.submitAgentDraft()
            try await until("stoppable stream") {
                store.isAgentRunningInActiveChat && store.agentStreaming.displayingMessageID != nil
                    && store.agentStreaming.displayingMessageID != reply.id && store.agentStreaming.displayingChatID == store.activeStudySessionID
                    && store.agentStreaming.text.count > 180
            }
            let received = store.agentStreaming.text
            store.cancelAgentRequest(restoreDraft: false)
            await store.waitForAgentRequestsToStop()
            try await until("stopped message displayed") { !store.isAgentRunningInActiveChat && controller.messages.last?.state == .stopped }
            try check("stop_preserves_received_text", store.messages.last?.completionState == .interrupted
                      && store.messages.last?.text.hasPrefix(received) == true && controller.messages.last?.markdown.hasPrefix(received) == true)

            for (name, work) in [
                ("divider_interface_language_updates", { try await verifyDividerLanguage(controller, workspace: store) }),
                ("divider_batches_widths_and_reflows_during_drag", { try await verifyDividerResize(controller) }),
                ("conversation_appearance_and_scale_after_resize", { try await verifyConversationAppearance(controller, workspace: store) })
            ] { try await checkStep(name, work) }
            result["workspace_history"] = try await measureWorkspaceHistory(store)
            try check("history_and_long_answer_through_original_messages", true)
            try require(await store.flushPendingWorkspaceSaveAsync(), "workspace save failed")
            (result["note_path"], result["resident_memory_bytes"]) = (persistedNote.path, LabMetrics.residentMemory())
            try write("awaiting_reopen")
            exitIfRequested(0)
        } catch {
            recordFailureDiagnostics(error: error, store: store, root: root, result: &result)
            try? write("failed")
            let capture = LabMetrics.directory
            if FileManager.default.fileExists(atPath: capture.appendingPathComponent("demo-running").path) {
                try? Data().write(to: capture.appendingPathComponent("demo-stop"))
                try? await until("failure capture finalized", seconds: 10) { FileManager.default.fileExists(atPath: capture.appendingPathComponent("demo-done").path) }
            }
            store.showImportantOperationError("候选业务检查失败：\(error.localizedDescription)")
            exitIfRequested(1)
        }
    }

    // MARK: - Extracted Round-Trip Phases

    private static func verifyImports(store: WorkspaceStore, root: URL, check: (String, Bool) throws -> Void) async throws -> (StudyItem, StudyItem, URL, URL) {
        let inputs = root.appendingPathComponent("Inputs", isDirectory: true)
        try mkdir(inputs)
        let materialURL = inputs.appendingPathComponent("候选验证材料.txt"), noteURL = inputs.appendingPathComponent("清晨散步.md")
        try "# 阅读位置\n\n候选独立合成资料：内容增长时保留同一处文字。材料标记 WB452_SOURCE。\n".write(to: materialURL, atomically: true, encoding: .utf8)
        try "# 清晨散步\n\n出门时天还阴着，沿河走到第三座桥，水面亮了起来。\n\n| 地点 | 记录 |\n| --- | --- |\n| 桥头 | 灰鹭停在浅滩。 |\n\n> 下周再带旧书。\n\n- 查查旧桥。\n"
            .write(to: noteURL, atomically: true, encoding: .utf8)
        var confirmed: [StudyItem] = []
        for (url, asNotes) in [(materialURL, false), (noteURL, true)] {
            let prevIDs = Set(store.importedItems.map(\.id))
            var transferredDirs: [URL] = []
            if !asNotes {
                func dropReceiver() -> WorkspaceFileDropBridge.Probe? {
                    allWindows().filter { !$0.isHidden }.flatMap { descendants(WorkspaceFileDropBridge.Probe.self, in: $0) }.first { $0.window != nil }
                }
                try await until("workspace UIKit file-drop registration") { dropReceiver()?.registeredInteraction != nil }
                guard let rec = dropReceiver(), let interaction = rec.registeredInteraction,
                      let target = interaction.view, let window = target.window else { throw Failure("file-drop receiver missing") }
                let metaFolder = inputs.appendingPathComponent("ProtectedMetadata", isDirectory: true), metaURL = metaFolder.appendingPathComponent(url.lastPathComponent)
                try mkdir(metaFolder)
                try Data(contentsOf: url).write(to: metaURL)
                try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: metaURL.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metaURL.path) }
                let cp = NSItemProvider()
                cp.registerFileRepresentation(forTypeIdentifier: "public.plain-text", fileOptions: [], visibility: .all) { c in
                    c(url, false, nil)
                    return nil
                }
                cp.registerDataRepresentation(forTypeIdentifier: "com.apple.finder.node", visibility: .all) { c in
                    c(Data(), nil)
                    return nil
                }
                let session = FileDropCheckSession(provider: cp, target: target)
                defer { bridge.finishFileDropCheck() }
                _ = bridge.prepareFileDropCheck(id: rec.registrationID, urls: [])
                let rejectsText = !rec.dropInteraction(interaction, canHandle: session)
                let nativeChecks = bridge.prepareFileDropCheck(id: rec.registrationID, urls: [metaURL])
                let acceptsFile = rec.dropInteraction(interaction, canHandle: session)
                rec.dropInteraction(interaction, sessionDidEnter: session)
                let shown = rec.isTargeted?.wrappedValue == true, proposesCopy = rec.dropInteraction(interaction, sessionDidUpdate: session).operation == .copy
                rec.dropInteraction(interaction, performDrop: session)
                rec.dropInteraction(interaction, sessionDidEnd: session)
                try check("workspace_file_drop_receiver",
                          nativeChecks["registered_window"] == true && nativeChecks["promised_file_recognized"] == true && nativeChecks.values.allSatisfy { $0 }
                          && !cp.hasItemConformingToTypeIdentifier("public.file-url") && rejectsText && acceptsFile && shown && proposesCopy
                          && rec.isTargeted?.wrappedValue == false && target === window.rootViewController?.view
                          && target.bounds.width >= window.bounds.width * 0.9 && target.bounds.height >= window.bounds.height * 0.9)
            } else {
                let provider = NSItemProvider(item: url.absoluteString as NSString, typeIdentifier: "public.file-url")
                try require(store.receiveDroppedFiles([provider], asNotes: true), "note file-drop provider was rejected")
            }
            try await until("confirmed import review") { store.confirmedFileImport?.stage == .reviewing }
            if !asNotes {
                transferredDirs = store.confirmedFileImportTemporaryDirectories
                let received = try unwrap(store.confirmedFileImport?.sourceURLs.first, "external drop did not preserve representation")
                try require(transferredDirs.count == 1 && received.deletingLastPathComponent() == transferredDirs.first
                    && (try Data(contentsOf: received) == Data(contentsOf: url)) && Set(store.importedItems.map(\.id)) == prevIDs,
                    "external drop did not preserve the exported representation before confirmation")
            }
            try await until("confirmed import fitted native sheet") {
                guard let sheet = activeImportSheet(), let sz = sheet.contentSize, let win = sheet.window, !win.isHidden,
                      let sceneSize = win.windowScene?.effectiveGeometry.systemFrame.size else { return false }
                return near(win.bounds.width, sz.width) && near(win.bounds.height, sz.height)
                    && near(sceneSize.width, sz.width) && near(sceneSize.height, sz.height) && sz.width > 100 && sz.height > 100
            }
            if !asNotes, let win = activeImportSheet()?.window {
                try snap(win, "confirmed-import.png")
                let originalCourse = store.confirmedFileImport?.courseID
                try await waitForControl("import-destination")
                _ = try await ui("press", "import-destination")
                try await waitForControl("import-create-course")
                try await waitForControl("import-destination-back")
                _ = try await ui("screenshot", "import-destination-choices")
                _ = try await ui("press", "import-destination-back")
                try await waitForControl("import-destination")
                try check("confirmed_import_destination_back_preserves_review",
                          store.confirmedFileImport?.stage == .reviewing && store.confirmedFileImport?.courseID == originalCourse)
            }
            store.confirmFileImport()
            try await until("confirmed import completes and dismisses") { store.confirmedFileImport == nil && activeImportSheet() == nil }
            if !asNotes {
                try check("workspace_external_transfer_preserves_bytes_and_cleans_staging",
                          store.confirmedFileImportTemporaryDirectories.isEmpty
                          && transferredDirs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }
                          && FileManager.default.fileExists(atPath: url.path))
            }
            let added = store.importedItems.filter { !prevIDs.contains($0.id) }
            guard added.count == 1, let imported = added.first, let copied = store.resolvedLibraryURL(for: imported) else {
                throw Failure("confirmed import missing item or copy")
            }
            try require(try Data(contentsOf: copied) == Data(contentsOf: url), "confirmed import bytes mismatch")
            confirmed.append(imported)
        }
        try check("confirmed_import_review_copy_and_dismiss", confirmed.count == 2)
        return (confirmed[0], confirmed[1], try unwrap(store.resolvedLibraryURL(for: confirmed[1]), "original import returned no note"), inputs)
    }

    private static func verifyNotePDFExport(store: WorkspaceStore, note: StudyItem, inputs: URL, check: (String, Bool) throws -> Void) async throws -> URL {
        let fileCommand = store.ui("导出笔记为 PDF…", "Export Note as PDF…").lowercased().replacingOccurrences(of: " ", with: "_")
        func label(_ id: String) async throws -> String? { try await el(id)?["label"] }
        func waitPreview() async throws {
            try await until("note PDF preview completed", seconds: 360) {
                let c = try await el("note-pdf-save", ready: true)
                if let failure = c?["render_error"] { throw Failure("note PDF: " + failure) }
                return isReady(c)
            }
        }
        func openExport() async throws {
            try await run([.press("com.apple.menu.file"), .press(fileCommand)])
            try await waitPreview()
        }
        try await run([.shot("Note before PDF export")])
        try await openExport()
        try await run([.shot("Note PDF export")])
        let openPageCount = try await label("note-pdf-page-count")
        try check("note_pdf_export_opens_in_app", store.notePDFExportRequest?.itemID == note.id && openPageCount == store.ui("1 页", "1 page"))
        do {
            let lang = store.interfaceLanguage
            defer { store.setInterfaceLanguage(lang) }
            store.setInterfaceLanguage(.chinese)
            try await until("Chinese labels appear in PDF export", seconds: 360) { try await label("note-pdf-page-count") == "1 页" }
            let hiddenSize = try await el("note-pdf-size") == nil
            let layoutSummary = try await label("note-pdf-layout-summary")
            try check("note_pdf_export_defaults_to_preview_without_settings", hiddenSize && layoutSummary == "A4 纵向 · 含页码")
            try await run([.shot("Note PDF export Chinese"), .press("note-pdf-adjust-layout"), .wait("note-pdf-size"),
                           .shot("Note PDF export Style Chinese"), .press("note-pdf-settings", "页面"), .wait("note-pdf-logo"),
                           .shot("Note PDF export Page Chinese"), .press("note-pdf-settings", "样式"), .wait("note-pdf-size")])
            let switchedPageCount = try await label("note-pdf-page-count")
            try check("note_pdf_export_switches_settings_in_place", store.notePDFExportRequest?.itemID == note.id && switchedPageCount == "1 页")
            let initialSize = try await el("note-pdf-size")?["value"]
            _ = try await ui("drag-slider", "note-pdf-size", value: "0.22,0.44")
            try await until("PDF preview completed after dragging the size slider", seconds: 360) {
                let adj = try await el("note-pdf-size")?["value"], save = try await el("note-pdf-save", ready: true)
                return initialSize != nil && adj != nil && adj != initialSize && isReady(save)
            }
            try check("note_pdf_export_updates_preview_after_size_adjustment", true)
            try await run([.press("note-pdf-settings", "页面"), .press("note-pdf-orientation", "横向"), .press("note-pdf-adjust-layout")])
            try await waitPreview()
            try check("note_pdf_export_keeps_direct_choice_after_collapsing", try await label("note-pdf-layout-summary") == "A4 横向 · 含页码")
            try await run([.shot("Note PDF export Landscape Chinese")])
        }
        try await run([.press("note-pdf-cancel")])
        try await until("note PDF export sheet closed") { store.notePDFExportRequest == nil }
        try check("note_pdf_export_keeps_note_selection", store.activeNoteItemID == note.id)
        try await openExport()
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("weibei-pdf-\(UUID().uuidString)", isDirectory: true)
        try mkdir(exports)
        defer { try? FileManager.default.removeItem(at: exports) }
        try await run([.press("note-pdf-save")])
        _ = try await ui("save-pdf", "note-pdf", value: exports.path)
        try await until("system PDF save finished in the selected folder") {
            let files = try FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
            guard let url = files.first(where: { $0.pathExtension == "pdf" }), let doc = PDFDocument(url: url) else { return false }
            return store.notePDFExportRequest == nil && doc.pageCount == 1 && (doc.string?.precomposedStringWithCompatibilityMapping ?? "").contains("编辑器输入")
        }
        try check("note_pdf_export_saves_preview_to_disk", store.activeNoteItemID == note.id)
        let pdfURL = inputs.appendingPathComponent("bounded-worker.pdf")
        try writeReadingCheckPDF(at: pdfURL)
        let extracted = await Task.detached { BoundedPDFTextExtractor.page(from: pdfURL, pageIndex: 0, maximumCharacters: 1000)?.text }.value
        try check("signed_bounded_pdf_worker", extracted?.contains("WB452 PDF text worker") == true)
        return pdfURL
    }

    private static func enterWorkspaceFullScreen(_ scene: UIWindowScene) async throws -> [String: Bool] {
        try require(bridge.setWorkspaceFullScreenForCheck(true), "workspace full-screen check unavailable")
        var state: [String: Bool] = [:]
        try await until("workspace finishes entering full screen") {
            state = bridge.fullScreenWindowStateForCheck()
            return scene.isFullScreen && state["workspace_entered_full_screen"] == true && state["workspace_on_active_space"] == true
        }
        return state
    }

    private static func verifyFullScreenSettings(
        store: WorkspaceStore, pdfURL: URL, material: StudyItem, check: (String, Bool) throws -> Void,
        verifyAutoHide: (UIWindow, String) async throws -> [String: Any]
    ) async throws -> (settingsFullScreen: [String: Bool], fullScreenReaderHover: [String: Any], singleReaderHover: [String: Any]) {
        let scene = try unwrap(conversation()?.view.window?.windowScene, "workspace full-screen check unavailable")
        _ = try await enterWorkspaceFullScreen(scene)
        let scenesBefore = Set(UIApplication.shared.connectedScenes.map(\.session.persistentIdentifier))
        let window = try unwrap(conversation()?.view.window, "workspace window disappeared before opening settings"), boundsBefore = window.bounds
        try await until("full-screen workspace controls are attached") { scene.titlebar?.toolbar?.items.isEmpty == true && fullScreenHover(in: window) != nil }
        let fullScreenReaderHover = try await verifyAutoHide(window, "native_toolbar_full_screen_auto_hide_stable_reading")
        let hover = try unwrap(fullScreenHover(in: window), "full-screen settings target unavailable")
        let frame = rect(hover, in: window)
        let pdf = try await importHoverMaterial(pdfURL, into: store)
        let singleReaderHover = try await verifySingleReaderHover(store, in: window, pdf: pdf, originalMaterial: material)
        let pt = CGPoint(x: frame.maxX - CGFloat(TopBarLeadingInset.value(isFullScreen: true)) - WeiBeiTopBarButton.width * store.interfaceTextScale.multiplier / 2, y: frame.midY)
        try await sendWorkspacePointer(to: pt)
        try await until("full-screen settings hover reveals the controls") { hover.toolbarVisible == true }
        try await sendWorkspacePointer(to: pt, click: true)
        try await until("connection cards inside the original workspace") {
            store.settingsPresented && settingsMounted(in: [window]) && !AgentAccountService.shared.isRefreshingModels
                && AgentAccountService.shared.hasLoadedModels(provider: .custom) && AgentAccountService.shared.liveModelIDs.contains("catalyst-local-check")
        }
        let panel = try unwrap(byID("settings-panel-viewport", in: window), "settings panel is not mounted in the workspace")
        try check("native_toolbar_full_screen_settings_pointer_open", true)
        let panelFrame = rect(panel, in: window), state = bridge.fullScreenWindowStateForCheck()
        try check("settings_panel_stays_in_original_full_screen_window",
                  panel.window === window && panel.window?.windowScene === scene
                  && Set(UIApplication.shared.connectedScenes.map(\.session.persistentIdentifier)) == scenesBefore
                  && window.bounds == boundsBefore && panelFrame.width > 0 && panelFrame.height > 0 && window.bounds.contains(panelFrame)
                  && state["workspace_full_screen"] == true && state["workspace_on_active_space"] == true)
        try snap(window, "connection-cards.png")
        try check("connection_cards_settings_and_authenticated_models", true)
        store.settingsPresented = false
        try await until("settings panel closes without replacing the workspace") { !settingsMounted(in: [window]) && window.windowScene === scene }
        _ = bridge.setWorkspaceFullScreenForCheck(false)
        try await until("workspace finishes returning to window mode") {
            !scene.isFullScreen && bridge.fullScreenWindowStateForCheck()["workspace_exited_full_screen"] == true
        }
        return (state, fullScreenReaderHover, singleReaderHover)
    }

    private static func writeReadingCheckPDF(at url: URL) throws {
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 500)).writePDF(to: url) { ctx in
            ctx.beginPage()
            NSString(string: "WB452 PDF text worker").draw(at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
    }

    private static func importHoverMaterial(_ url: URL, into store: WorkspaceStore) async throws -> StudyItem {
        let imported: [StudyItem] = await withCheckedContinuation { cont in
            store.importFiles([url], selectsFirstImportedItem: false) { cont.resume(returning: $0) }
        }
        return try unwrap(imported.first, "reading material import failed: " + url.lastPathComponent)
    }

    private static func verifySingleReaderHover(_ store: WorkspaceStore, in window: UIWindow, pdf: StudyItem, originalMaterial: StudyItem) async throws -> [String: Any] {
        let origPanes = (store.showReader, store.showAgent, store.showNotes), origFocus = store.focusedPane, origPicker = store.materialPickerPresented
        defer {
            store.closeReaderTab(pdf.id)
            store.selectReaderTab(originalMaterial.id)
            store.paneState.setDocumentPanes(reader: origPanes.0, agent: origPanes.1, notes: origPanes.2)
            store.focus(origFocus)
            store.materialPickerPresented = origPicker
        }
        store.openContextualItem(originalMaterial.id, kind: .material)
        store.openContextualItem(pdf.id, kind: .material)
        store.paneState.setDocumentPanes(reader: true, agent: false, notes: false)
        try await until("full-width PDF with its material tabs") {
            guard let split = first(StableDocumentSplitView.self, in: window), let reader = split.roleHosts[.reader] else { return false }
            return reader.bounds.width >= split.bounds.width - 1 && store.readerTabMaterials.count >= 2
                && descendants(PDFView.self, in: reader).contains { $0.currentPage != nil }
        }
        let toolbar = fullScreenHover(in: window)
        try require(window.windowScene?.isFullScreen != true || toolbar != nil, "full-screen toolbar is missing above the PDF")
        return try await verifyReaderToolbarHover(store, in: window, toolbarBottom: toolbar.map { rect($0, in: window).maxY } ?? window.safeAreaInsets.top,
                                                  workspaceBar: toolbar, hasTabs: true)
    }

    private static func verifyTitleCenter(_ mark: String, row: CGRect, tolerance: CGFloat) async throws -> Double {
        let label = "\(mark)-title-mark"
        try await until("visible \(mark) label") { try await el(label)?["enabled"] == "true" }
        let position = try await ui("control-center", label)
        let y = try unwrap(position["window_y"] as? Double, "missing \(mark) center")
        try require(abs(y - Double(row.midY)) <= Double(tolerance), "\(mark) label at \(y) is not centered on its activation row \(row)")
        return y
    }

    private static func verifyReaderToolbarHover(
        _ store: WorkspaceStore, in window: UIWindow, toolbarBottom: CGFloat,
        workspaceBar: HoverPassThroughRegion.Probe? = nil, hasTabs: Bool = false
    ) async throws -> [String: Any] {
        let probe = try unwrap(first(HoverPassThroughRegion.Probe.self, in: window) { $0.accessibilityIdentifier == "READ-title-hover" && !$0.bounds.isEmpty }, "READ hover target is missing")
        try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.bounds.midY))
        let pixel = 1 / window.traitCollection.displayScale
        try await until("hidden READ activates on its title row only") {
            probe.toolbarVisible == false && abs(probe.bounds.height - PaneTitleMetrics.height(store.interfaceTextScale.multiplier)) <= pixel
        }
        let frame = rect(probe, in: window), gap = frame.minY - toolbarBottom
        let slipHeight = PaneTitleMetrics.slipHeight(store.interfaceTextScale.multiplier)
        let expectedGap = CatalystPaneToolbarPlacement.minimumGap + slipHeight
        try require(abs(gap - expectedGap) <= pixel, "READ gap is \(gap), expected \(expectedGap): \(frame), bottom \(toolbarBottom)")

        let action = "contextual-material-list-button", readPoint = CGPoint(x: frame.midX, y: frame.midY)
        var evidence: [String: Any] = ["read_frame": String(describing: frame), "workspace_bottom_pt": Double(toolbarBottom), "gap_pt": Double(gap)]
        let slipPoint = CGPoint(x: frame.midX, y: frame.minY - slipHeight / 2)
        try await sendWorkspacePointer(to: slipPoint)
        try await sleep(300)
        try require(!probe.inside && probe.toolbarVisible == false, "hidden tabs intercepted the document")
        try await sendWorkspacePointer(to: readPoint)
        try await until("the system pointer reveals READ at \(frame)") { probe.toolbarVisible == true }
        try await until("the visible READ exposes its material button") { try await el(action)?["enabled"] == "true" }
        try require(probe.toolbarVisible == true, "READ closed under a stationary pointer")
        if hasTabs {
            evidence["read_with_tabs_center"] = try await verifyTitleCenter("READ", row: frame, tolerance: pixel)
            try await until("visible paper tabs extend the active surface above READ") { rect(probe, in: window).contains(slipPoint) }
            try await sendWorkspacePointer(to: slipPoint)
            try await sleep(300)
            try require(probe.inside && probe.toolbarVisible == true, "moving into the tabs dismissed READ")
            try await sendWorkspacePointer(to: readPoint)
            evidence["tabs_active_only_when_visible"] = true
        }
        if let workspaceBar {
            try require(workspaceBar.toolbarVisible == false, "the workspace toolbar intercepted the PDF toolbar")
            _ = try await ui("screenshot", "Full-screen PDF reading toolbar")
            let bar = rect(workspaceBar, in: window)
            try await sendWorkspacePointer(to: CGPoint(x: bar.midX, y: bar.midY))
            do {
                try await until("moving to the workspace buttons releases READ") {
                    guard fullScreenHover(in: window)?.toolbarVisible == true, probe.toolbarVisible == false else { return false }
                    return try await el(action, ready: true)?["hittable"] != "true"
                }
            } catch {
                _ = try? await ui("screenshot", "Full-screen toolbar handoff failure")
                let cur = fullScreenHover(in: window)
                throw Failure("\(error.localizedDescription); workspace inside=\(cur?.inside == true) visible=\(cur?.toolbarVisible == true), READ inside=\(probe.inside) visible=\(probe.toolbarVisible == true)")
            }
            _ = try await ui("screenshot", "Full-screen workspace toolbar")
        } else {
            _ = try await ui("screenshot", window.windowScene?.isFullScreen == true ? "Full-screen split reading toolbar" : "Windowed reading toolbar")
            try await sendWorkspacePointer(to: CGPoint(x: frame.midX, y: toolbarBottom + CatalystPaneToolbarPlacement.minimumGap / 2))
            try await until("READ closes in the gap between toolbars") {
                guard !probe.inside, probe.toolbarVisible == false else { return false }
                return try await el(action, ready: true)?["hittable"] != "true"
            }
        }
        guard hasTabs else { return evidence }
        try await sendWorkspacePointer(to: readPoint)
        try await until("returning to READ restores its buttons") { probe.toolbarVisible == true && workspaceBar?.toolbarVisible != true }
        let click = try await ui("click-control-center", action)
        guard let x = click["window_x"] as? Double, let y = click["window_y"] as? Double else { throw Failure("READ click location unavailable") }
        let point = CGPoint(x: x, y: y)
        do {
            try await until("the first READ click opens the material picker") { store.materialPickerPresented }
        } catch {
            _ = try? await ui("screenshot", "READ click failure")
            let hierarchy = window.hitTest(point, with: nil).map { sequence(first: $0, next: \.superview).map { String(describing: type(of: $0)) } } ?? []
            throw Failure("\(error.localizedDescription); click=\(click) window=\(bridge.toolbarClickReceiptForCheck()) hit=\(hierarchy) READ visible=\(probe.toolbarVisible == true)")
        }
        evidence["first_click_opened_material_picker"] = true
        evidence["click_point"] = String(describing: point)
        evidence["accessibility_hittable_at_click"] = click["accessibility_hittable"]
        evidence["window_received_click"] = bridge.toolbarClickReceiptForCheck()
        _ = try await ui("screenshot", workspaceBar == nil ? "Windowed material picker after first READ click" : "Material picker after first READ click")
        store.materialPickerPresented = false
        try await sendWorkspacePointer(to: CGPoint(x: frame.midX, y: toolbarBottom + CatalystPaneToolbarPlacement.minimumGap / 2))
        try await sendWorkspacePointer(to: readPoint)
        let colors = "reader-document-colors-button"
        try await until("returning to the PDF exposes the color button") { try await el(colors)?["enabled"] == "true" }
        let originalColors = store.adaptImportedDocumentColors
        defer { if store.adaptImportedDocumentColors != originalColors { store.toggleImportedDocumentColorAdaptation() } }
        _ = try await ui("click-control-center", colors)
        try await until("the first color button click changes document colors") { store.adaptImportedDocumentColors != originalColors }
        evidence["first_click_changed_document_colors"] = true
        return evidence
    }

    private static func sendWorkspacePointer(to point: CGPoint, click: Bool = false) async throws {
        _ = try await ui(click ? "click-window-point" : "hover-window-point", "SceneWindow", value: "\(Double(point.x)),\(Double(point.y))")
    }

    private static func recordFailureDiagnostics(error: Error, store: WorkspaceStore, root: URL, result: inout [String: Any]) {
        result["failure"] = error.localizedDescription
        result["onboarding_ui_state"] = lastOnboardingUIElement
        result["connection_setup_finish"] = AgentConnectionSetupView.checkLastFinishState ?? ["phase": "action_not_received"]
        result["failure_state"] = [
            "settings_presented": store.settingsPresented, "agent_running": store.isAgentRunningInActiveChat,
            "library_root": store.courseLibraryRootURL?.absoluteString ?? "nil", "needs_initial_setup": store.needsInitialLibrarySetup,
            "configured": AgentProviderReadiness.isConfigured(for: store), "ready_to_chat": AgentProviderReadiness.isReadyToChat(for: store),
            "import_stage": store.confirmedFileImport.map { String(describing: $0.stage) } ?? "dismissed", "message_count": store.messages.count
        ]
        result["failure_native_windows"] = bridge.fullScreenWindowDiagnosticsForCheck()
        if let w = activeImportSheet(requireContent: false)?.window ?? conversation()?.view.window ?? allWindows().first {
            try? saveSnapshot(w, to: root.appendingPathComponent("business-failure.png"))
        }
    }

    // MARK: - Picker, Selection Chat, Floating Answer, Citation, Divider, History & Onboarding Checks

    private static func verifyPDFImageSelection(in window: UIWindow, directory: URL) async throws {
        let url = directory.appendingPathComponent("mixed-selection.pdf")
        let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor.black]
        let chineseTitle = "城市的记忆"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 250, height: 100)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 250, height: 100))
            ("RASTER RATE" as NSString).draw(at: .zero, withAttributes: font)
            (chineseTitle as NSString).draw(at: CGPoint(x: 0, y: 55), withAttributes: font)
        }
        let paper = CGRect(x: 0, y: 0, width: 550, height: 680)
        try UIGraphicsPDFRenderer(bounds: paper).writePDF(to: url) { ctx in
            for idx in 0..<3 {
                ctx.beginPage()
                ("NATIVE BODY" as NSString).draw(at: CGPoint(x: 50, y: 110), withAttributes: font)
                if idx == 1 { image.draw(at: CGPoint(x: 50, y: 195)) }
            }
        }
        var selected = "", selectedPage = -1
        let reader = PDFReaderRepresentable(
            url: url, browseMode: .scroll, onRestorationFinished: { _, _, _ in }, search: ReaderSearchBridge(),
            appearanceMode: .paper, adaptsDocumentColors: true, pageIndex: .constant(0), pageCount: .constant(3),
            railTargetPageIndex: .constant(nil)
        ) { text, _, index, _ in (selected, selectedPage) = (text, index) }
        let parent = try unwrap(window.rootViewController, "missing PDF test window")
        let host = UIHostingController(rootView: reader)
        parent.addChild(host)
        host.view.frame = parent.view.bounds.insetBy(dx: 30, dy: 45)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        defer {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        func pdfView() -> ReaderPDFView? { first(ReaderPDFView.self, in: host.view) }
        try await until("mixed PDF loaded") { pdfView()?.document?.pageCount == 3 }
        let view = try unwrap(pdfView(), "missing middle PDF page"), page = try unwrap(view.document?.page(at: 1), "missing middle PDF page")
        view.go(to: page)
        func imageLine(at printedY: CGFloat) -> UITextView? {
            view.hitTest(view.convert(CGPoint(x: 115, y: paper.height - printedY), from: page), with: nil) as? UITextView
        }
        try await until("raster text under its printed position", seconds: 180) { imageLine(at: 210)?.text == "RASTER RATE" }
        let title = try unwrap(imageLine(at: 265).flatMap { $0.text == chineseTitle ? $0 : nil }, "incomplete Chinese image title")
        let line = try unwrap(imageLine(at: 210), "missing PDF text")
        let native = try unwrap(page.selection(for: page.bounds(for: .cropBox))?.selectionsByLine().first { $0.string?.contains("NATIVE BODY") == true }, "missing PDF text")

        func dragAndCopy(_ r: CGRect, containing expected: String, ocrLine: UITextView? = nil, reverse: Bool = false) async throws {
            let start = reverse ? r.maxX - 1 : r.minX + 1
            let end = reverse ? r.minX - 1 : r.maxX - 1
            let coords = [start, r.midY, end - start, 0].map { String(Double($0)) }.joined(separator: ",")
            _ = try await ui("drag-window-point", "SceneWindow", value: coords)
            do {
                // The reader publishes a settled selection asynchronously. A prefix
                // reported mid-drag must never become the expected clipboard text.
                try await until("PDF drag selected \(expected)") {
                    guard selectedPage == 1, selected.contains(expected) else { return false }
                    guard let ocrLine else { return view.currentSelection?.string == selected }
                    guard ocrLine.isFirstResponder, let range = ocrLine.selectedTextRange else { return false }
                    return selected == expected && ocrLine.text(in: range) == selected
                }
            } catch {
                _ = try? await ui("screenshot", "PDF selection after drag")
                let fields = [line, title].map { "\($0.text ?? "") \($0.selectedRange), focus \($0.isFirstResponder), offset \($0.contentOffset)" }
                throw Failure("PDF drag expected \(expected), reported \(selected.debugDescription) on page \(selectedPage); \(fields); pdf=\(view.currentSelection?.string.debugDescription ?? "nil"); window drag \(coords)")
            }
            let draggedText = selected
            _ = try await ui("copy-selection", "SceneWindow")
            guard let visible = view.currentPage, view.document?.index(for: visible) == 1 else { throw Failure("PDF drag on \(expected) left the middle page") }
            let copied = UIPasteboard.general.string
            guard copied == draggedText else {
                let responder = descendants(window).first(where: \.isFirstResponder)
                throw Failure("PDF copy expected \(draggedText.debugDescription), got \(String(describing: copied)); responder \(String(describing: responder.map { type(of: $0) }))")
            }
        }
        try await dragAndCopy(rect(line, in: window), containing: "RASTER RATE", ocrLine: line)
        try await dragAndCopy(view.convert(view.convert(native.bounds(for: page), from: page), to: window), containing: "ATIVE BOD")
        try await dragAndCopy(rect(line, in: window), containing: "RASTER RATE", ocrLine: line)
        try await dragAndCopy(rect(title, in: window), containing: chineseTitle, ocrLine: title)
        _ = try await ui("screenshot", "Selected Chinese image title")
        try snap(window, "demo-pdfselection.png")
        try await dragAndCopy(rect(line, in: window), containing: "RASTER RATE", ocrLine: line, reverse: true)
    }

    private static func verifyContextualPickerAlignment(_ store: WorkspaceStore, in window: UIWindow, noteEditor: WKWebView) async throws -> [String: Any] {
        let materialID = store.selectedMaterialItem?.id, noteID = store.activeNoteItemID
        store.showContextualBrowser(.material)
        store.showContextualBrowser(.note)
        defer { (store.materialPickerPresented, store.notePickerPresented) = (false, false) }
        let searchLabel = store.ui("搜索名称、文件名或标签", "Search titles, filenames or tags")
        func searchFields() -> [UITextField] {
            descendants(UITextField.self, in: window).filter { $0.accessibilityLabel == searchLabel && isVisible($0, in: window) }
                .sorted { rect($0, in: window).minX < rect($1, in: window).minX }
        }
        func visibleHosts() -> [CatalystHostingView] {
            visiblePanes(in: window).filter { isVisible($0, in: window) }.flatMap { descendants(CatalystHostingView.self, in: $0) }
        }
        var frames: [CGRect] = []
        try await until("both picker search fields align below the toolbar") {
            window.layoutIfNeeded()
            frames = searchFields().map { rect($0, in: window) }
            return frames.count == 2 && near(frames[0].minY, frames[1].minY)
                && frames.allSatisfy { $0.width <= 320 && $0.height <= 30 && $0.minY >= window.safeAreaInsets.top }
        }
        let framesBefore = frames, hostingControllers = visibleHosts(), hostIDs = hostingControllers.map { ObjectIdentifier($0.controller) }
        func safeAreasMatch() -> Bool {
            !hostingControllers.isEmpty && hostingControllers.allSatisfy {
                near($0.controller.view.safeAreaInsets.top, max(0, window.safeAreaInsets.top - rect($0, in: window).minY))
            }
        }
        func framesMatch(_ current: [CGRect]) -> Bool {
            current.count == framesBefore.count && zip(current, framesBefore).allSatisfy { near($0.minY, $1.minY) && near($0.height, $1.height) }
        }
        try require(safeAreasMatch(), "picker pane lost the native title-bar safe area before opening settings")
        try await until("note picker search focus preserves field geometry") {
            window.layoutIfNeeded()
            let ff = searchFields()
            return ff.last?.isFirstResponder == true && framesMatch(ff.map { rect($0, in: window) })
        }
        store.focus(.notes)
        let focusReq = store.focusRequest
        try await until("notes pane focus request reaches the editor host") {
            (noteEditor.navigationDelegate as? RichMarkdownEditorView.Coordinator).map { $0.isReady && $0.focusRequest == focusReq } == true
        }
        try await until("notes pane focus keeps the visible picker search active") {
            (try? await noteEditor.evaluateJavaScript("document.hasFocus()") as? Bool) == false && searchFields().last?.isFirstResponder == true
        }
        store.settingsPresented = true
        defer { store.settingsPresented = false }
        try await until("settings mounted over the pickers") { settingsMounted(in: [window]) }
        store.settingsPresented = false
        try await until("settings closes without moving the picker content") {
            guard !settingsMounted(in: [window]) else { return false }
            frames = searchFields().map { rect($0, in: window) }
            return framesMatch(frames) && visibleHosts().map { ObjectIdentifier($0.controller) } == hostIDs && safeAreasMatch()
        }
        try require(store.selectedMaterialItem?.id == materialID && store.activeNoteItemID == noteID, "picker changed the current material or note")
        try snap(window, "contextual-pickers.png")
        let reqBefore = store.focusRequest
        (store.materialPickerPresented, store.notePickerPresented) = (false, false)
        try await until("closing the picker restores editor input without a new focus request") {
            let docFocused = (try? await noteEditor.evaluateJavaScript("document.hasFocus() && document.activeElement?.isContentEditable === true") as? Bool) == true
            return store.focusRequest == reqBefore && !noteEditor.isHidden && descendants(noteEditor).contains(where: \.isFirstResponder) && docFocused
        }
        return ["top_difference": abs(frames[0].minY - frames[1].minY), "settings_preserved_pane_geometry": true]
    }

    private static func verifySelectionChat(_ store: WorkspaceStore, material: StudyItem,
                                            mainComposer: Composer, mainConversation: ConversationController) async throws -> [String: Any] {
        guard let mainID = store.activeStudySessionID, let window = mainComposer.window else { throw Failure("main composer unavailable") }
        let mainHistory = store.messages, mainDraft = "主会话草稿：稍后比较这段解释。", draft = "浮窗草稿：这一句再展开说明。"
        setComposer(mainComposer, text: mainDraft)
        store.select(itemID: material.id)
        func reader() -> UITextView? { first(UITextView.self, in: window) { $0.delegate is SelectablePlainTextReader.Coordinator } }
        func floatingComposer() -> Composer? { first(Composer.self, in: window) { $0 !== mainComposer } }
        func draftsIntact() -> Bool { mainComposer.text == mainDraft && floatingComposer()?.text == draft }
        func hasQuote(_ sid: UUID, where pred: (ConversationQuoteAttachment) -> Bool) -> Bool { store.conversationQuotes(in: sid).contains(where: pred) }
        func workspaceVisible() -> Bool {
            window.layoutIfNeeded()
            guard let c = window.rootViewController?.view, let split = first(StableDocumentSplitView.self, in: c) else { return false }
            return c.bounds.contains(rect(split, in: c)) && c.bounds.contains(rect(mainComposer, in: c))
        }
        func capture(_ name: String, label: String? = nil) throws {
            guard workspaceVisible(), let content = window.rootViewController?.view else { throw Failure("workspace or main composer outside visible content") }
            try snap(content, name, header: label)
        }
        try await until("selection reader and main draft ready") { reader() != nil && store.composerDraft(for: mainID) == mainDraft }
        let textView = reader()!, passage = "候选独立合成资料：内容增长时保留同一处文字。", range = (textView.text as NSString).range(of: passage)
        try require(range.location != NSNotFound, "selection passage unavailable")
        textView.selectedRange = range
        textView.delegate?.textViewDidChangeSelection?(textView)
        try await until("selection attached before asking") { store.selectionAttachments.first?.text == passage && store.selectionAnchor != nil }
        try require(store.activeSelectionAskThreadID == nil, "selection sent a question without asking")
        let attachments = store.selectionAttachments
        store.askSelection()
        try await until("floating composer receives focus") { floatingComposer()?.isFirstResponder == true }
        guard let threadID = store.activeSelectionAskThreadID, let composer = floatingComposer(),
              threadID != mainID, mainComposer.text == mainDraft, store.selectionAttachments == attachments else {
            throw Failure("Ask changed the main composer or selection")
        }
        try capture("selection-composers.png")
        let origScale = store.interfaceTextScale
        store.setInterfaceTextScale(.standard)
        defer { store.setInterfaceTextScale(origScale) }
        setComposer(composer, text: "解释刚才选中的原文。WB452_ITEM=\(material.id) WB514_FLOATING_RICH")
        try await until("floating draft saved") { store.composerDraft(for: threadID) == composer.text }
        try submitComposer(composer)
        try await until("floating answer displayed", seconds: 60) {
            !store.isAgentRunning(in: threadID) && store.conversationMessages(in: threadID).last?.text.contains(finalMarker) == true && composer.text.isEmpty
        }
        try require(store.messages == mainHistory && mainConversation.messages.last?.id == mainHistory.last?.id.uuidString
            && mainComposer.text == mainDraft && store.selectionAttachments == attachments, "floating send changed the main conversation")
        let richReply = try unwrap(store.conversationMessages(in: threadID).last.flatMap { $0.role == .assistant ? $0 : nil }, "floating rich answer unavailable")
        let richEvidence = try await verifyFloatingRichAnswer(messageID: richReply.id, in: window)
        try capture("selection-rich-answer.png", label: "Floating selection answer · native inline/display math + rendered diagram")

        setComposer(composer, text: draft)
        try await until("floating follow-up saved") { store.composerDraft(for: threadID) == draft }
        let target = WorkspaceStore.AgentConversationTarget(sessionID: mainID, workingDirectory: store.workspaceDirectory, courseID: nil)
        let discussion = try store.executeDiscussionTool(.discussionRead(chatID: threadID), target: target, focusItemIDs: [material.id])
        guard let source = discussion.discussions?.first?.messages?.first?.source, let messageID = source.messageID else { throw Failure("discussion citation unavailable") }
        func dismissFloating(_ desc: String, _ extra: () -> Bool = { true }) async throws {
            store.dismissFloatingSelectionAgent()
            try await until(desc) { floatingComposer() == nil && extra() }
        }
        func reopenFloating(_ err: String, _ desc: String, _ extra: () -> Bool) async throws {
            try require(store.openAgentReplySource(source), err)
            try await until(desc, extra)
        }
        try await dismissFloating("floating composer closed")
        try await reopenFloating("discussion citation did not open", "citation revealed and floating draft restored") {
            store.selectionChatRevealMessageID == nil && floatingComposer()?.text == draft
                && floatingMessage(messageID, in: window).map { isVisible($0, in: window) } == true
        }
        try require(store.activeStudySessionID == mainID && mainComposer.text == mainDraft, "citation replaced the main conversation")
        try capture("selection-discussion.png")
        let origStyle = store.appearanceStyle
        store.appearanceStyle = .mistGlass
        try await until("floating conversation uses the frosted workspace theme") {
            bridge.materialWindowCount() > 0 && [.glassMist, .glassSlate].contains(store.appearanceMode) && floatingComposer()?.window === window
        }
        try capture("selection-discussion-mist.png")
        store.appearanceStyle = origStyle

        try require(mainConversation.quoteText?("主会话引用片段", nil) == true, "main conversation rejected the selected text")
        try await until("main quote appears above its composer without changing either draft") {
            store.conversationQuotes(in: mainID).map(\.text) == ["主会话引用片段"] && mainComposer.isFirstResponder && draftsIntact() && workspaceVisible()
        }
        func selectVisibleParagraph(in controller: ConversationController, containing marker: String? = nil) throws -> String {
            controller.collection.layoutIfNeeded()
            let visible = controller.collection.bounds.insetBy(dx: 0, dy: 8)
            let bodies = controller.collection.indexPathsForVisibleItems.sorted().compactMap { (controller.collection.cellForItem(at: $0) as? MessageCell)?.body }
            // Inline math uses the live Markdown label so it can reflow with the panel.
            // A cached layout is not a prerequisite for selecting visible text.
            guard let body = bodies.first(where: { body in
                guard let block = body.record, case .markdown = block.kind,
                      block.imageSources.isEmpty, block.node.attachmentText == nil,
                      body.label.attributedText.length > 0, isVisible(body.label, in: window),
                      visible.contains(rect(body.label, in: controller.collection)) else { return false }
                switch block.node {
                case .heading, .paragraph: return marker.map { body.label.attributedText.string.contains($0) } ?? true
                default: return false
                }
            }), let block = body.record else { throw Failure("no fully visible text to quote in " + (controller.isFloatingConversation ? "floating panel" : "main conversation")) }
            let range = NSRange(location: 0, length: body.label.attributedText.length), excerpt = body.copyText(range: range)
            controller.selection.select(from: .init(blockID: block.id, character: 0), to: .init(blockID: block.id, character: NSMaxRange(range)))
            controller.updateSelectionActions()
            try require(!excerpt.isEmpty && controller.selection.text() == excerpt && !controller.selectionActions.isHidden, "visible selection and quote text differ")
            return excerpt
        }
        func isReachable(_ button: UIButton) -> Bool {
            button.superview?.layoutIfNeeded()
            let b = button.bounds.insetBy(dx: 1, dy: 1)
            let pts = [CGPoint(x: b.midX, y: b.midY), CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
            return !b.isEmpty && pts.allSatisfy { p in window.hitTest(button.convert(p, to: window), with: nil).map { $0 === button || $0.isDescendant(of: button) } ?? false }
        }
        func capsuleReachable(_ conv: ConversationController) -> Bool { isReachable(conv.selectionActions.copyButton) && isReachable(conv.selectionActions.quoteButton) }
        func verifyHover(_ id: String, button: UIButton, shot: String, _ desc: String, checkNotHighlighted: Bool = false) async throws {
            try await run([.hover(id)])
            try await until(desc) { (!checkNotHighlighted || !button.isHighlighted) && (button.backgroundColor?.cgColor.alpha ?? 0) > 0 }
            try capture(shot)
        }

        let mainExcerpt = try selectVisibleParagraph(in: mainConversation), mainActions = mainConversation.selectionActions, mainCopy = mainActions.copyButton
        try require(capsuleReachable(mainConversation), "selection capsule button is covered or outside its hit surface")
        try capture("selection-capsule-main.png")
        try await verifyHover("conversation-selection-copy", button: mainCopy, shot: "selection-capsule-hover.png",
                              "selection copy shows pointer hover feedback", checkNotHighlighted: true)
        try await waitForControl("conversation-selection-copy")
        let fbGen = store.transientNoteStatusGeneration, actionFrame = mainActions.frame
        let copyFB = Task { @MainActor in
            try await until("copy success feedback is mounted", seconds: 90) {
                try Task.checkCancellation()
                guard mainActions.copyFeedback == .confirmation, isVisible(mainCopy, in: window) else { return false }
                try require(actionFrame.contains(mainActions.frame) && !mainActions.isUserInteractionEnabled && store.transientNoteStatusGeneration == fbGen,
                            "copy confirmation left the selection controls or showed a workspace status")
                try Task.checkCancellation()
                try capture("selection-copy-feedback.png")
                return true
            }
        }
        defer { copyFB.cancel() }
        _ = try await ui("press", "conversation-selection-copy")
        try await copyFB.value
        try require(UIPasteboard.general.string == mainExcerpt && !mainConversation.selection.hasSelection
            && (mainActions.isHidden || mainActions.copyFeedback == .confirmation) && draftsIntact(), "main capsule copy changed selection or drafts")

        _ = try selectVisibleParagraph(in: mainConversation)
        try await dismissFloating("closing floating panel restores the main selection capsule") {
            ConversationSelectionPanelProbe.PanelView.rectangles(in: mainConversation.view).isEmpty
                && mainConversation.selection.text() == mainExcerpt && mainComposer.text == mainDraft && store.composerDraft(for: threadID) == draft
                && !mainActions.isHidden && capsuleReachable(mainConversation)
        }
        try await reopenFloating("discussion citation did not reopen after capsule copy",
                                 "reopening floating panel keeps the main capsule reachable and both drafts") {
            draftsIntact() && !ConversationSelectionPanelProbe.PanelView.rectangles(in: mainConversation.view).isEmpty && capsuleReachable(mainConversation)
        }
        func verifyPreview(trigger: String, sourceID: String, shot: String, afterClose: () async throws -> Bool) async throws {
            try await run([.press(trigger), .awaitEl(sourceID, "preview offers its source"), .shot(shot), .press(sourceID)])
            try await until("closing preview") {
                let closed = try await el(sourceID) == nil
                return closed ? try await afterClose() : false
            }
        }
        func attachCapsuleQuote(in conv: ConversationController, session: UUID, excerpt: String, shot: String, composerFocused: () -> Bool) async throws -> ConversationQuoteAttachment {
            try require(isReachable(conv.selectionActions.quoteButton), "selection capsule button is covered or outside its hit surface")
            try await run([.press("conversation-selection-quote")])
            try await until("capsule attaches quote without changing drafts") {
                hasQuote(session) { $0.text == excerpt && $0.messageID != nil }
                    && composerFocused() && draftsIntact() && !conv.selection.hasSelection && conv.selectionActions.isHidden && workspaceVisible()
            }
            try await until("quote pill is visible") {
                guard let q = store.conversationQuotes(in: session).last else { return false }
                return try await el("conversation-quote-\(q.id.uuidString)") != nil
            }
            try capture(shot)
            return try unwrap(store.conversationQuotes(in: session).last.flatMap { $0.messageID != nil ? $0 : nil }, "quote lost its message anchor")
        }
        let mainQuote = try await attachCapsuleQuote(in: mainConversation, session: mainID, excerpt: mainExcerpt, shot: "selection-quote-main.png") { mainComposer.isFirstResponder }
        try await dismissFloating("main quote preview target is uncovered and floating draft is saved") {
            store.composerDraft(for: threadID) == draft && mainComposer.text == mainDraft
        }
        try capture("selection-quote-main-visible.png")
        let fragment = try unwrap(store.selectionAttachments.first, "missing selection fragment")
        try await run([.wait("agent-selection-fragment-\(fragment.id.uuidString)"), .wait("agent-selection-fragment-remove-\(fragment.id.uuidString)"),
                       .hover("agent-selection-fragment-\(fragment.id.uuidString)")])
        try require(try await el("agent-selection-fragment-source-\(fragment.id.uuidString)") == nil, "hover opened the selection fragment preview")
        try await verifyPreview(trigger: "conversation-quote-\(mainQuote.id.uuidString)",
                                sourceID: "conversation-quote-source-\(mainQuote.id.uuidString)", shot: "Conversation quote preview") {
            guard let sid = mainQuote.messageID, let sec = mainConversation.messages.firstIndex(where: { $0.id == sid.uuidString }),
                  let firstBody = mainConversation.collection.cellForItem(at: IndexPath(item: 1, section: sec)) else { return false }
            var vp = mainConversation.collection.bounds
            (vp.origin.y, vp.size.height) = (vp.origin.y + mainConversation.flow.topInset, vp.size.height - mainConversation.flow.topInset)
            let fr = rect(firstBody, in: mainConversation.collection)
            return near(fr.minY, vp.minY, 2) && vp.intersection(fr).height > 1 && isVisible(firstBody, in: window)
        }
        try await verifyPreview(trigger: "agent-selection-fragment-\(fragment.id.uuidString)",
                                sourceID: "agent-selection-fragment-source-\(fragment.id.uuidString)", shot: "Selection fragment preview") {
            store.selectionAttachments.contains { $0.id == fragment.id }
        }

        try await reopenFloating("floating discussion did not reopen after main quote preview",
                                 "floating quote target and draft are restored after main preview") {
            floatingComposer()?.text == draft && floatingMessage(messageID, in: window) != nil
        }
        guard let floatingConv = conversation(containing: messageID).flatMap({ $0.isFloatingConversation ? $0 : nil }),
              let quotedMsg = store.conversationMessages(in: threadID).first(where: { $0.id == messageID }) else {
            throw Failure("floating message quote action unavailable")
        }
        floatingConv.quote(quotedMsg.text, messageID: quotedMsg.id)
        try await until("floating quote attaches to its own composer") {
            hasQuote(threadID) { $0.text == quotedMsg.text && $0.messageID == quotedMsg.id }
                && floatingComposer()?.isFirstResponder == true && draftsIntact() && workspaceVisible()
        }
        let wholeQuote = try unwrap(store.conversationQuotes(in: threadID).last, "floating footer quote is missing")
        try await waitForControl("conversation-quote-\(wholeQuote.id.uuidString)")
        await floatingConv.revealMessage(richReply.id, matching: floatingBodyMarker)
        let floatingExcerpt = try selectVisibleParagraph(in: floatingConv, containing: floatingBodyMarker)
        try require(floatingExcerpt.contains("$x+1$") && !floatingExcerpt.contains("\u{FFFC}"), "floating selection lost the inline formula")
        try require(capsuleReachable(floatingConv), "selection capsule button is covered or outside its hit surface")
        try await verifyHover("conversation-selection-quote", button: floatingConv.selectionActions.quoteButton,
                              shot: "selection-capsule-floating.png", "floating quote shows pointer hover feedback")
        let floatingPill = try await attachCapsuleQuote(in: floatingConv, session: threadID, excerpt: floatingExcerpt, shot: "selection-quote-floating.png") { floatingComposer()?.isFirstResponder == true }
        try require(floatingPill.messageID == richReply.id && floatingPill.text == floatingExcerpt, "floating quote changed the selected message or formula")
        try await run([.press("conversation-quote-remove-\(floatingPill.id.uuidString)")])
        try await until("removing a floating quote preserves both drafts and main quotes") {
            !hasQuote(threadID) { $0.id == floatingPill.id } && hasQuote(mainID) { $0.id == mainQuote.id } && draftsIntact()
        }

        func panelFrame() throws -> CGRect {
            mainConversation.view.convert(try unwrap(ConversationSelectionPanelProbe.PanelView.rectangles(in: mainConversation.view).first, "floating panel geometry is unavailable"), to: window)
        }
        let underlyingWebs = descendants(WKWebView.self, in: window).filter { isVisible($0, in: window) && !$0.isDescendant(of: floatingConv.view) }
        try require(!underlyingWebs.isEmpty, "underlying web content is unavailable for pointer checks")
        let webStateJS = "JSON.stringify({focus:document.hasFocus(),scroll:Array.from(document.querySelectorAll('*')).flatMap((e,i)=>e.scrollLeft||e.scrollTop?[[i,e.scrollLeft,e.scrollTop]]:[]),window:[scrollX,scrollY],selection:(()=>{const s=getSelection();return s?[s.anchorNode?.nodeName,s.anchorOffset,s.focusNode?.nodeName,s.focusOffset,s.toString()]:null;})()})"
        var webStates: [(WKWebView, String)] = []
        for wv in underlyingWebs { webStates.append((wv, try unwrap(try await wv.evaluateJavaScript(webStateJS) as? String, "underlying web state unavailable"))) }
        let drags: [(String, (CGRect) -> CGPoint, CGSize, (CGRect, CGRect) -> Bool)] = [
            ("side resize", { CGPoint(x: $0.maxX - 3, y: $0.midY) }, CGSize(width: 24, height: 0), { near($0.width - $1.width, 24, 2) }),
            ("corner resize", { CGPoint(x: $0.maxX - 5, y: $0.minY + 5) }, CGSize(width: 16, height: -12),
             { near($0.width - $1.width, 16, 2) && near($0.height - $1.height, 12, 2) && near($0.minY - $1.minY, -12, 2) }),
            ("header move", { CGPoint(x: $0.midX, y: $0.minY + 22) }, CGSize(width: -24, height: -16),
             { near($0.minX - $1.minX, -24, 2) && near($0.minY - $1.minY, -16, 2) })
        ]
        for (label, origin, delta, verify) in drags {
            let before = try panelFrame(), pt = origin(before)
            _ = try await ui("drag-window-point", "SceneWindow", value: [pt.x, pt.y, delta.width, delta.height].map { String(Double($0)) }.joined(separator: ","))
            try await until("floating \(label) with real pointer") { verify(try panelFrame(), before) }
        }
        for (wv, before) in webStates {
            try require(try await wv.evaluateJavaScript(webStateJS) as? String == before, "floating resize or move changed underlying web content")
        }
        try require(draftsIntact() && hasQuote(mainID) { $0.id == mainQuote.id }, "floating pointer resize or move changed drafts or the main quote")
        try capture("selection-quote-floating-resize.png")
        try await dismissFloating("closing the floating panel leaves main quote pills visible") {
            hasQuote(mainID) { $0.id == mainQuote.id } && mainComposer.text == mainDraft
        }
        try await until("closing the floating panel releases native resize capture") {
            let st = bridge.floatingResizeStateForCheck()
            return st["registered"] == false && st["tracking"] == false && st["monitor"] == false
        }
        store.clearSelectionAttachments()
        for sid in [mainID, threadID] { store.removeConversationQuotes(Set(store.conversationQuotes(in: sid).map(\.id)), in: sid) }

        do {
            let msg = store.ui("已更新", "Updated")
            store.showTransientNoteStatus(msg)
            defer { store.dismissTransientNoteStatus() }
            try await until("short workspace status hugs its content") {
                guard let surf = byID("workspace-status-surface-layout", in: window),
                      let icon = byID("workspace-status-icon-layout", in: window),
                      let txt = byID("workspace-status-layout-" + msg, in: window),
                      [surf, icon, txt].allSatisfy({ isVisible($0, in: window) }) else { return false }
                let fr = rect(surf, in: window), lead = rect(icon, in: window).minX - fr.minX, trail = fr.maxX - rect(txt, in: window).maxX
                guard lead > 0, abs(trail - lead) <= 1 else { return false }
                try capture("workspace-status-compact.png")
                return true
            }
        }
        let (prov, mod) = (store.agentProviderID, store.modelName)
        defer {
            store.setAgentProviderID(prov)
            store.updateModelName(mod)
        }
        store.setAgentProviderID(.azureOpenAI)
        store.updateModelName("gpt-5.4")
        AgentAccountService.shared.startAPIKeyLogin("catalyst-test-only", provider: .azureOpenAI, baseURL: store.agentBaseURL)
        try await until("reasoning composer configured") { AgentProviderReadiness.isConfigured(for: store) && store.agentReasoningEffort == "low" }
        store.agentReasoningEffort = "medium"
        try require(store.agentReasoningEffort == "medium", "Selected effort did not apply")
        setComposer(mainComposer, text: "第一行\n第二行\n第三行")
        try await until("reasoning composer grows for multiple lines") { mainComposer.bounds.height >= (mainComposer.font?.lineHeight ?? 20) * 3 - 2 }
        let lines = Int(window.bounds.height / (mainComposer.font?.lineHeight ?? 20)) + 1
        let longDraft = (1...lines).map { "第\($0)行记录" }.joined(separator: "\n")
        setComposer(mainComposer, text: longDraft)
        try await until("a draft taller than the window scrolls inside the composer") {
            window.layoutIfNeeded()
            return mainComposer.isScrollEnabled && mainComposer.contentSize.height > mainComposer.bounds.height &&
                mainComposer.bounds.height <= window.bounds.height / 2 && mainComposer.text == longDraft &&
                window.bounds.contains(rect(mainComposer, in: window))
        }
        setComposer(mainComposer, text: "解释这段内容。")
        try await until("reasoning composer shrinks to one line") {
            window.layoutIfNeeded()
            guard let c = window.rootViewController?.view else { return false }
            return !mainComposer.isScrollEnabled && mainComposer.bounds.height <= (mainComposer.font?.lineHeight ?? 20) + 2
                && c.bounds.maxY - rect(mainComposer, in: c).maxY <= 40
        }
        try capture("reasoning-composer.png")
        return richEvidence
    }

    private static func verifyFloatingRichAnswer(messageID: UUID, in window: UIWindow) async throws -> [String: Any] {
        var evidence: [String: Any] = [:], diagnostic: [String: Any] = [:]
        do {
            try await until("floating answer text, formula attachments and diagram fit their real views", seconds: 30) {
                window.layoutIfNeeded()
                func stage(_ name: String) -> Bool {
                    diagnostic["stage"] = name
                    return false
                }
                guard let row = floatingMessage(messageID, in: window), isVisible(row, in: window) else { return stage("floating_row_missing") }
                let rowFrame = rect(row, in: window).insetBy(dx: -1, dy: -1)
                guard let ctrl = conversation(containing: messageID), ctrl.isFloatingConversation,
                      let msg = ctrl.messages.first(where: { $0.id == messageID.uuidString }) else { return stage("floating_body_missing") }
                let bodies = descendants(BlockView.self, in: ctrl.view).filter { $0.record?.messageID == messageID.uuidString && $0.window === window }
                guard let body = bodies.first(where: { $0.label.attributedText.string.contains(floatingBodyMarker) }) else { return stage("floating_body_missing") }
                body.layoutIfNeeded()
                let text = body.label.attributedText, mathImages = msg.blocks.first?.content.rendered.values.compactMap(\.image) ?? []
                let mRange = (text.string as NSString).range(of: floatingBodyMarker)
                let font = mRange.location == NSNotFound ? nil : text.attribute(.font, at: mRange.location, effectiveRange: nil) as? UIFont
                guard mRange.location != NSNotFound, let font, abs(font.pointSize - AgentChatLayoutMetrics.floatingBodyFontSize) < 0.01 else { return stage("floating_body_font") }
                guard mathImages.count == 2, mathImages.allSatisfy({ $0.cgImage != nil && $0.size.width > 0 && $0.size.height > 0 }) else { return stage("floating_math_images") }
                guard !text.string.contains("\\frac"), !text.string.contains("$") else { return stage("floating_raw_math") }
                guard fullyVisible(body, in: window) else { return stage("floating_body_visibility") }
                var mathAttachments = 0
                for p in bodies {
                    p.label.attributedText.enumerateAttributes(in: NSRange(location: 0, length: p.label.attributedText.length)) { a, _, _ in
                        if a[.litextAttachment] is TextLabel.Attachment, a[.litextLineDrawingAction] != nil { mathAttachments += 1 }
                    }
                }
                let measured = body.label.intrinsicContentSize
                guard mathAttachments >= 2 else { return stage("floating_math_attachments") }
                guard body.bounds.width > 1, measured.height > 1, body.bounds.height + 1 >= measured.height,
                      rowFrame.contains(rect(body, in: window)) else { return stage("floating_native_layout") }
                diagnostic["stage"] = "floating_diagram_view_missing"
                for wv in descendants(WKWebView.self, in: window) where rowFrame.contains(rect(wv, in: window)) {
                    guard fullyVisible(wv, in: window) else {
                        diagnostic["stage"] = "floating_diagram_view_visibility"
                        continue
                    }
                    guard let diagram = try? await wv.evaluateJavaScript(floatingDiagramCheckScript) as? [String: Any] else {
                        diagnostic["stage"] = "floating_diagram_bridge_result"
                        continue
                    }
                    if diagram["stage"] as? String == "diagram_root_missing" { continue }
                    (diagnostic["diagram"], diagnostic["stage"]) = (diagram, diagram["stage"] as? String ?? "floating_diagram_result")
                    guard diagram["ok"] as? Bool == true else { continue }
                    evidence = ["body_font_size_pt": font.pointSize, "math_images": mathImages.count,
                                "native_math_attachments": mathAttachments, "diagram": diagram, "screenshot": "selection-rich-answer.png"]
                    return true
                }
                return false
            }
        } catch {
            diagnostic.merge(buildMeta()) { _, n in n }
            diagnostic["status"] = "failed"
            try? writeJSON(diagnostic, to: LabMetrics.directory.appendingPathComponent("floating-rich-diagnostic.json"), pretty: false)
            throw Failure(error.localizedDescription + " (stage: " + (diagnostic["stage"] as? String ?? "unrecorded") + ")")
        }
        return evidence
    }

    private static func fullyVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard isVisible(view, in: window) else { return false }
        let frame = rect(view, in: window)
        guard window.bounds.insetBy(dx: -1, dy: -1).contains(frame) else { return false }
        return sequence(first: view, next: { $0.superview }).dropFirst().allSatisfy { !$0.clipsToBounds || rect($0, in: window).insetBy(dx: -1, dy: -1).contains(frame) }
    }

    private static func verifyCitationPresentation(appearance: WeiBeiAppearanceMode) async throws {
        let source = AgentReplySource(itemID: nil, kind: .material, title: "引用教材", label: "[材料：A]", excerpt: "合成摘录", pageIndex: 6)
        let presentation = AgentReplySourceInlinePresentation(text: "依据 " + source.label + "，继续推导。", sources: [source], language: .chinese), bodySize: CGFloat = 16
        func citationLabel(in view: UIView) -> TextLabelView? {
            view.firstViewResult(skippingHidden: true) { child in
                guard let label = child as? TextLabelView,
                      label.layoutRuns(matching: .link).contains(where: { SourceCitationPresentation.url(from: $0.attributes[.link]) != nil }) else { return nil }
                return label
            }
        }
        func verify(owner: UIView, label: TextLabelView? = nil) throws {
            owner.layoutIfNeeded()
            guard let inter = owner.interactions.compactMap({ $0 as? UIToolTipInteraction }).first,
                  let lbl = label ?? citationLabel(in: owner) else { throw Failure("citation tooltip or label was not attached") }
            lbl.layoutIfNeeded()
            guard let run = lbl.layoutRuns(matching: .link).first(where: { SourceCitationPresentation.url(from: $0.attributes[.link]) != nil }),
                  let font = run.attributes[.font] as? UIFont else { throw Failure("native citation missing") }
            try require(abs(font.pointSize - bodySize * 0.85) < 0.01 && abs((run.attributes[.baselineOffset] as? CGFloat ?? 0) - bodySize * 0.16) < 0.01,
                        "native citation did not receive its small raised typography")
            let r = lbl.convert(CGRect(x: run.rect.minX, y: lbl.bounds.height - run.rect.maxY, width: run.rect.width, height: run.rect.height), to: owner)
            let pt = CGPoint(x: r.midX, y: r.midY), cfg = try unwrap(inter.delegate?.toolTipInteraction?(inter, configurationAt: pt), "native citation hover title missing")
            try require(cfg.toolTip == "引用教材 · 第 7 页" && cfg.sourceRect?.contains(pt) == true
                && inter.delegate?.toolTipInteraction?(inter, configurationAt: CGPoint(x: -1, y: -1)) == nil, "native citation hover title mismatch")
        }
        let contentStore = ContentStore()
        _ = contentStore.setTheme(.weiBei(fontSize: bodySize, appearance: appearance))
        for md in [presentation.markdown, "| 推导 |\n| --- |\n| " + presentation.markdown + " |"] {
            let msg = LabMessage(author: "魏碑", markdown: md)
            try require(await contentStore.prepare(msg, width: 320), "citation fixture did not prepare")
            try verify(owner: contentStore.view(for: try unwrap(msg.blocks.first, "citation fixture empty"), width: 320))
        }
        let coord = CatalystMessageMarkdown.Coordinator(), standalone = coord.makeView()
        coord.update(standalone, markdown: presentation.markdown, fontSize: bodySize, appearance: appearance)
        standalone.frame = CGRect(x: 0, y: 0, width: 320, height: standalone.boundingSize(for: 320).height)
        try verify(owner: standalone, label: standalone.textLabelView)

        let controller = ConversationController(fixtureMode: false)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 720)
        let images = LabImages(), imgSrc = LabFixture.landscapeSource
        controller.setImages(images)
        _ = controller.store.setTheme(.weiBei(fontSize: bodySize, appearance: appearance))
        var session = StudySession(title: "引用与图片重绘")
        session.messages = [AgentMessage(role: .assistant, text: "依据 " + source.label + "，继续推导。 ![合成图](\(imgSrc))", source: nil, sources: [source])]
        await controller.showSession(session)
        let imgView = controller.store.view(for: try unwrap(controller.messages.first?.blocks.first, "image citation fixture missing"), width: 320)
        let mBefore = controller.store.measureCount
        NotificationCenter.default.post(name: LabImages.didLoad, object: images, userInfo: ["source": imgSrc])
        try await until("citation redraw after image readiness") { controller.store.measureCount > mBefore }
        try verify(owner: imgView)
    }

    private static func verifyDividerLanguage(_ controller: ConversationController, workspace: WorkspaceStore) async throws {
        let split = try threePaneSplit(in: controller), orig = workspace.interfaceLanguage
        defer { workspace.setInterfaceLanguage(orig) }
        for lang in [WeiBeiInterfaceLanguage.english, .chinese] {
            workspace.setInterfaceLanguage(lang)
            try await until("divider applies changed interface language") {
                let exp = (lang.text("调整分栏宽度", "Resize panes"),
                           lang.text("双击均分相邻两栏；按住 Option 松手可跳过吸附。", "Double-click to split the adjacent panes evenly. Hold Option while releasing to skip snapping."),
                           lang.text("均分相邻两栏", "Split adjacent panes evenly"))
                return split.dividerViews.allSatisfy { $0.interfaceLanguage == lang && $0.accessibilityLabel == exp.0 && $0.accessibilityHint == exp.1 && $0.accessibilityCustomActions?.first?.name == exp.2 }
                    && controller.collection.accessibilityLabel == lang.text("会话消息列表", "Conversation messages")
            }
        }
    }

    private static func verifyDividerResize(_ controller: ConversationController) async throws {
        for (index, divider) in try threePaneSplit(in: controller).dividerViews.enumerated() {
            let origW = controller.bodyWidth, mBefore = controller.store.measureCount
            divider.onDragStart?()
            do {
                defer {
                    divider.onDragChange?(0)
                    divider.onDragEnd?(0)
                }
                for d in [CGFloat(6), 12, 18] { divider.onDragChange?(index == 0 ? d : -d) }
                try require(controller.store.measureCount == mBefore, "intermediate divider widths synchronously remeasured the conversation")
                try await until("conversation reflows during divider drag") { abs(controller.bodyWidth - origW) > 1 && controller.bodyWidth == controller.workspaceBodyWidth }
            }
            try await until("divider restores original width") { near(controller.bodyWidth, origW) }
        }
    }

    private static func verifyConversationAppearance(_ controller: ConversationController, workspace: WorkspaceStore) async throws {
        let orig = (workspace.interfaceTextScale, workspace.appearancePreference, workspace.appearanceStyle)
        let s: WeiBeiTypography.TextScale = orig.0 == .large ? .standard : .large
        let p: WeiBeiAppearancePreference = orig.1 == .dark ? .light : .dark
        let st: WeiBeiAppearanceStyle = orig.2 == .clearGlass ? .paperInk : .clearGlass
        defer {
            workspace.setInterfaceTextScale(orig.0)
            (workspace.appearancePreference, workspace.appearanceStyle) = (orig.1, orig.2)
        }
        let question = try unwrap(workspace.messages.last { $0.role == .user }, "missing question for theme change")
        await controller.revealMessage(question.id)
        for (sc, pr, sy) in [(s, orig.1, orig.2), (s, p, orig.2), (s, p, st), orig] {
            workspace.setInterfaceTextScale(sc)
            (workspace.appearancePreference, workspace.appearanceStyle) = (pr, sy)
            try await until("conversation applies changed typography and appearance") {
                guard let w = controller.view.window, questionFits(question.text, in: w),
                      let field = first(UITextView.self, in: controller.view, where: {
                          $0.accessibilityIdentifier == "chat-question-text" && $0.text == question.text
                      }), field.textStorage.length > 0 else { return false }
                return controller.store.theme == .weiBei(fontSize: 15 * sc.multiplier, appearance: workspace.appearanceMode)
                    && controller.messages.allSatisfy { $0.preparedTheme == controller.store.themeRevision }
                    && field.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == WeiBeiNativePalette.ink(for: workspace.appearanceMode)
            }
        }
    }

    private static func measureWorkspaceHistory(_ store: WorkspaceStore) async throws -> [String: Any] {
        let origSession = try unwrap(store.activeStudySessionID, "missing original session"), origPanes = (store.showReader, store.showAgent, store.showNotes)
        store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
        store.focus(.agent)
        try require(store.createStudySession(courseID: nil) != nil, "history session creation")
        let history = (0..<720).map { AgentMessage(role: .assistant, text: LabFixture.history($0), source: nil) }, started = CACurrentMediaTime()
        store.messages = history
        try await until("original history first page", seconds: 60) { conversation()?.messages.count == 240 && conversation()?.messages.last?.id == history.last?.id.uuidString }
        let ctrl = conversation()!
        try await until("single conversation pane fades within the original toolbar") {
            guard let w = ctrl.collection.window, let pane = visiblePanes(in: w).first else { return false }
            return near(rect(pane, in: w).minY, 0) && paneFadeValid(pane, in: w, expectedBottom: w.safeAreaInsets.top) && chatExtendsUnderToolbar(ctrl, in: w)
        }
        var measured: [String: Any] = ["first_history_page_ms": (CACurrentMediaTime() - started) * 1000, "first_page_messages": 240]
        await ctrl.revealMessage(history.first!.id)
        try require(ctrl.messages.count == 720, "original saved history incomplete")
        let parses = ctrl.store.parseCount, measurements = ctrl.store.measureCount
        ctrl.scrollToLatest()
        ctrl.collection.contentOffset.y -= 240
        let origLang = ctrl.interfaceLanguage
        ctrl.interfaceLanguage = .english
        defer { ctrl.interfaceLanguage = origLang }
        let jump = try unwrap(byID("chat-scroll-to-latest", in: ctrl.view) as? UIButton, "circular jump-to-latest control")
        try require(!jump.isHidden && jump.currentTitle == nil && jump.currentImage != nil && jump.bounds.size == CGSize(width: 34, height: 34), "circular jump-to-latest control")
        jump.sendActions(for: .touchUpInside)
        try require(ctrl.followsLatest && jump.isHidden && ctrl.collection.panGestureRecognizer.allowedScrollTypesMask == .all, "jump-to-latest or scroll mask failed")
        if let w = ctrl.view.window {
            for x in [CGFloat(24), ctrl.collection.bounds.midX, ctrl.collection.bounds.maxX - 24] {
                for y in stride(from: CGFloat(40), to: ctrl.collection.bounds.height - 80, by: 40) {
                    let pt = CGPoint(x: x, y: ctrl.collection.bounds.minY + y)
                    try require(w.hitTest(ctrl.collection.convert(pt, to: w), with: nil)?.isDescendant(of: ctrl.collection) == true, "conversation margin outside scroll view: \(pt)")
                }
            }
        }
        await withCheckedContinuation { c in ctrl.sampleScroll(name: "workspace_history") { c.resume() } }
        try require(ctrl.store.parseCount == parses && ctrl.store.measureCount == measurements, "unchanged history processed during scrolling")
        let long = AgentMessage(role: .assistant, text: LabFixture.longAnswer, source: nil), longStarted = CACurrentMediaTime()
        store.messages = [long]
        try await until("original long answer complete", seconds: 60) {
            guard let v = conversation()?.messages.last else { return false }
            return v.id == long.id.uuidString && v.displayedRevision == v.revision && v.markdown.contains("【长回答结束：全部 140 节】") && v.blocks.count > 140
        }
        (measured["first_long_answer_ms"], measured["long_answer_blocks"]) = ((CACurrentMediaTime() - longStarted) * 1000, ctrl.messages.last!.blocks.count)
        _ = store.activateStudySession(origSession, expectedCourseID: nil, expectedScopeNeedsReview: false)
        store.paneState.setDocumentPanes(reader: origPanes.0, agent: origPanes.1, notes: origPanes.2)
        return measured
    }

    private static func verifyLibraryOnboarding(_ store: WorkspaceStore) async throws {
        let window = try unwrap(WorkspaceFileDialog.presenter?.view.window, "onboarding window missing")
        let origOverride = ProcessInfo.processInfo.environment["WEIBEI_WORKSPACE_DIR"]
        let fixture = store.workspaceDirectory.deletingLastPathComponent().appendingPathComponent("Onboarding", isDirectory: true)
        try mkdir(fixture)
        setenv("WEIBEI_WORKSPACE_DIR", fixture.appendingPathComponent("State").path, 1)
        defer { if let origOverride { setenv("WEIBEI_WORKSPACE_DIR", origOverride, 1) } else { unsetenv("WEIBEI_WORKSPACE_DIR") } }
        let blocked = CourseLibraryLayout.defaultRootURL(), original = Data("Existing file must survive failed library creation.".utf8)
        try original.write(to: blocked)
        (store.courseLibraryRootURL, store.courseLibraryRootPath, store.courseLibraryRootIdentity, store.courseLibraryRootBookmarkData) = (nil, nil, nil, nil)
        UserDefaults.standard.set(false, forKey: "weibei.libraryPlacementConfirmed")
        store.bootstrapDefaultLibraryIfNeeded()
        func needsRecovery() -> Bool { store.needsInitialLibrarySetup && store.importantOperationNotice == .defaultLibraryBootstrapFailed }
        try await until("failed library creation shown on the launch screen") {
            let r = try await el("library-placement-retry"), c = try await el("library-placement-choose")
            return r != nil && c != nil
        }
        let confirmMissing = try await el("library-placement-confirm") == nil
        try require(needsRecovery() && confirmMissing && store.launcherLibraryFailure != nil, "failed library was presented as ready")
        let duplicate = try await el("workspace-status-message")
        try require(duplicate == nil, "duplicate recovery notice")
        try await run([.snap("onboarding-library-failure"), .press("library-placement-retry")], in: window)
        try require(needsRecovery() && (try Data(contentsOf: blocked) == original), "failed retry discarded the library error or file")
        func openPicker(_ label: String) async throws -> WorkspaceFileDialog.Picker {
            try await run([.press("library-placement-choose")])
            try await until(label) { (WorkspaceFileDialog.presenter as? WorkspaceFileDialog.Picker).map { $0.view.window != nil && !$0.isBeingPresented } == true }
            return try unwrap(WorkspaceFileDialog.presenter as? WorkspaceFileDialog.Picker, "picker disappeared")
        }
        let cancelled = try await openPicker("library location picker")
        cancelled.documentPickerWasCancelled(cancelled)
        try await until("cancelled library picker releases busy state") { !store.libraryLocationBusy }
        try require(needsRecovery(), "cancelling the library picker lost recovery state")
        let selected = fixture.appendingPathComponent("Selected", isDirectory: true), retained = selected.appendingPathComponent("keep.txt")
        try mkdir(selected)
        try original.write(to: retained)
        let picker = try await openPicker("library location picker reopens")
        picker.documentPicker(picker, didPickDocumentsAt: [selected])
        let expected = selected.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true)
        try await until("chosen library saved and recovery notice dismissed") {
            let notice = try await el("library-placement-notice")
            return store.courseLibraryRootURL.map { CourseProjectPathPolicy.isSame($0, expected) } == true
                && !store.libraryLocationBusy && store.importantOperationNotice == nil && store.importantOperationError == nil && notice == nil
        }
        try require((try Data(contentsOf: blocked) == original) && (try Data(contentsOf: retained) == original)
            && FileManager.default.fileExists(atPath: expected.appendingPathComponent(CourseLibraryLayout.commonNotesDirectoryName).path)
            && !store.settingsPresented, "library recovery changed existing files or opened settings")
        try await run([.snap("onboarding-library-recovered")], in: window)
    }

    private static func verifyConnectionOnboarding(_ store: WorkspaceStore, endpoint: String) async throws {
        let window = try unwrap(conversation()?.view.window, "chat onboarding window missing")
        store.setAgentProviderID(.custom)
        store.updateAgentBaseURL(endpoint)
        store.updateModelName("")
        let profileID = store.activeAgentProfileID, profileCount = store.agentCredentialProfiles.count
        let credentialID = try AgentProviderEndpoint(provider: .custom, baseURL: endpoint).credentialProviderID
        let credentials = try NativeAgentCredentialStore.defaultStore()
        func noCredsCommitted() throws -> Bool { try credentials.load()[credentialID] == nil && store.agentCredentialProfiles.count == profileCount }
        func submitCreds(_ key: String, await id: String, _ desc: String, open: Bool = true) async throws {
            let prefix: [Step] = open ? [.press("agent-open-connection-settings"), .awaitEl("connection-setup-key", "credentials form opens")] : []
            try await run(prefix + [.fill("connection-setup-key", key), .press("connection-setup-connect"), .awaitEl(id, desc)], in: window)
        }
        try require(try credentials.load()[credentialID] == nil, "first-chat fixture already has credentials")
        try await until("unconfigured chat opens directly to the composer") { first(Composer.self, in: window) != nil }
        let blankSetupMissing = try await el("agent-open-connection-settings") == nil
        try require(blankSetupMissing, "a blank chat asked for credentials before the first question")
        let composer = first(Composer.self, in: window)!, draft = "连接完成后继续回答这个问题：中文 café。"
        setComposer(composer, text: draft)
        try await until("onboarding question draft and inline setup") { try await el("agent-open-connection-settings") != nil && store.agentDraft == draft }
        try await run([.snap("onboarding-chat-entry"), .press("agent-open-connection-settings"), .awaitEl("connection-setup-connect", "credential form opens in settings")], in: window)
        try require(store.settingsPresented && settingsMounted(), "connection setup did not open in settings")
        try await run([.snap("onboarding-chat-credentials"), .press("connection-setup-close"), .awaitEl("agent-open-connection-settings", "connection settings close")], in: window)
        try require(first(Composer.self, in: window)?.text == draft && store.agentDraft == draft && (try noCredsCommitted()) && store.activeAgentProfileID == profileID,
                    "closing setup changed the question or connection")
        try await submitCreds("rejected-test-key", await: "connection-setup-model-message", "authentication failure is shown in settings")
        try require(try await el("connection-setup-model-message")?["label"]?.contains(store.ui("未接受这组凭据", "did not accept these credentials")) == true
            && (try noCredsCommitted()), "rejected credentials were committed")
        try await run([.snap("onboarding-chat-rejected"), .press("connection-setup-change"), .awaitEl("connection-setup-key", "failed credentials remain editable")], in: window)
        let fields = descendants(UITextField.self, in: window)
        try require(fields.contains { $0.isSecureTextEntry && $0.text == "rejected-test-key" }
            && fields.contains { !$0.isSecureTextEntry && $0.text == endpoint }, "retry discarded entered credentials or endpoint")
        try await submitCreds("catalyst-test-only", await: "connection-setup-model", "authenticated model list appears in settings", open: false)
        try await run([.snap("onboarding-chat-models"), .press("connection-setup-close"), .awaitEl("agent-open-connection-settings", "cancelling model selection closes setup")], in: window)
        try require(try noCredsCommitted(), "cancelling model choice saved a partial connection")
        try await submitCreds("catalyst-test-only", await: "connection-setup-model", "model list reloads")
        try await run([.press("connection-setup-model"), .press("connection-setup-enter-model"), .awaitEl("connection-setup-manual-model", "manual model field"),
                       .fill("connection-setup-manual-model", "catalyst-local-check")], in: window)
        try require(descendants(UITextField.self, in: window).contains { $0.text == "catalyst-local-check" }, "model ID input changed spelling")
        var (committedProvider, committedType): (String?, String?) = (nil, nil)
        let changes = NotificationCenter.default.publisher(for: .weiBeiAgentCredentialsDidChange).sink {
            (committedProvider, committedType) = ($0.userInfo?["provider"] as? String, $0.userInfo?["type"] as? String)
        }
        defer { changes.cancel() }
        try await run([.press("connection-setup-use-model")])
        try await until("connection commits and returns to the question") {
            let close = try await el("connection-setup-close")
            return AgentProviderReadiness.isReadyToChat(for: store) && close == nil
        }
        try require(committedProvider == credentialID && committedType == AgentCredentialType.apiKey.rawValue
            && store.modelName == "catalyst-local-check" && store.activeAgentProfileID == profileID && store.agentCredentialProfiles.count == profileCount
            && (try credentials.load()[credentialID]?.apiKey == "catalyst-test-only")
            && first(Composer.self, in: window)?.text == draft && store.agentDraft == draft && !store.settingsPresented,
            "connection settings did not preserve the question or active connection")
        try await run([.snap("onboarding-chat-ready")], in: window)
    }

    // MARK: - UI Driver & View Tree Helpers

    private static func el(_ id: String, ready: Bool = false) async throws -> [String: String]? {
        let response = try await ui(ready ? "ready" : "query", id), element = response["element"] as? [String: String]
        lastOnboardingUIElement = element ?? ["id": id, "exists": "false", "visible_controls": response["visible_controls"] as? String ?? ""]
        return element
    }
    private static func waitForControl(_ id: String) async throws {
        try await until("enabled and hittable control: " + id) { isReady(try await el(id, ready: true)) }
    }
    private static func ui(_ action: String, _ id: String, value: String? = nil) async throws -> [String: Any] {
        let token = UUID().uuidString
        var request = ["token": token, "action": action, "id": id]
        request["value"] = value
        let path = try unwrap(ProcessInfo.processInfo.environment["WEIBEI_ONBOARDING_UI_DIRECTORY"].flatMap { $0.isEmpty ? nil : $0 }, "Xcode UI driver directory missing")
        let channel = URL(fileURLWithPath: path, isDirectory: true), responseURL = channel.appendingPathComponent("onboarding-ui-response.json")
        try JSONSerialization.data(withJSONObject: request).write(to: channel.appendingPathComponent("onboarding-ui-request.json"), options: .atomic)
        var response: [String: Any]?
        try await until("Xcode UI driver response: \(action) \(id)", seconds: 360) {
            guard let data = try? Data(contentsOf: responseURL),
                  let res = try? JSONSerialization.jsonObject(with: data) as? [String: Any], res["token"] as? String == token else { return false }
            response = res
            return true
        }
        return response ?? [:]
    }
    static func until(_ description: String, seconds: Double = 20, pollMs: Int = 40, _ ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(Int64(seconds * 1000))
        while !(try await ready()) {
            if ContinuousClock.now >= deadline { throw Failure("timeout: " + description) }
            try await sleep(pollMs)
        }
    }
    private static func conversationReachesToolbar(_ controller: ConversationController) -> Bool {
        guard let window = controller.collection.window else { return false }
        for view in sequence(first: controller.collection as UIView, next: \.superview) {
            if view.clipsToBounds && rect(view, in: window).minY > 1 { return false }
            if view is PersistentPaneHost.Container { return true }
        }
        return false
    }
    private static func editor(documentID: String) async -> MarkdownWebView? {
        for view in allWindows().flatMap({ descendants(MarkdownWebView.self, in: $0) }).filter({ !$0.isHidden && $0.bounds.width > 100 }) {
            if (try? await view.evaluateJavaScript("window.weiBeiMarkdownEditable") as? Bool) == true,
               (try? await view.evaluateJavaScript("window.weiBeiDocumentID") as? String) == documentID { return view }
        }
        return nil
    }
    private static func conversation(containing messageID: UUID? = nil) -> ConversationController? {
        func children(_ c: UIViewController) -> [UIViewController] { [c] + c.children.flatMap(children) }
        return allWindows().compactMap(\.rootViewController).flatMap(children).compactMap { $0 as? ConversationController }
            .first { ctrl in messageID.map { id in ctrl.messages.contains { $0.id == id.uuidString } } ?? true }
    }
    private static func floatingMessage(_ id: UUID, in window: UIWindow) -> UIView? {
        conversation(containing: id).flatMap { $0.isFloatingConversation && $0.view.window === window ? $0.collection : nil }
    }
    private static func isVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window, view.bounds.width > 1, view.bounds.height > 1 else { return false }
        var visible = rect(view, in: window).intersection(window.bounds)
        for current in sequence(first: view, next: \.superview) {
            guard !current.isHidden, current.alpha > 0.01 else { return false }
            if current.clipsToBounds { visible = visible.intersection(rect(current, in: window)) }
        }
        return !visible.isNull && visible.width > 1 && visible.height > 1
    }
    private static func waitingStatus(in view: UIView) -> UIView? {
        byID("agent-thinking-status-layout", in: view).flatMap { $0.window != nil && !$0.isHidden ? $0 : nil }
    }
}

@MainActor private final class FileDropCheckSession: NSObject, UIDropSession {
    let items: [UIDragItem], target: UIView, localDragSession: UIDragSession? = nil
    let allowsMoveOperation = false, isRestrictedToDraggingApplication = false, progress = Progress(totalUnitCount: 1)
    var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle = .none
    init(provider: NSItemProvider, target: UIView) {
        (items, self.target) = ([UIDragItem(itemProvider: provider)], target)
        super.init()
    }
    func location(in view: UIView) -> CGPoint { target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: view) }
    func hasItemsConforming(toTypeIdentifiers identifiers: [String]) -> Bool {
        items.contains { item in identifiers.contains { item.itemProvider.hasItemConformingToTypeIdentifier($0) } }
    }
    func canLoadObjects(ofClass aClass: NSItemProviderReading.Type) -> Bool { items.contains { $0.itemProvider.canLoadObject(ofClass: aClass) } }
    func loadObjects(ofClass aClass: NSItemProviderReading.Type, completion: @escaping ([NSItemProviderReading]) -> Void) -> Progress {
        preconditionFailure("Unexpected object loading in the file-drop receiver check")
    }
}
#endif
