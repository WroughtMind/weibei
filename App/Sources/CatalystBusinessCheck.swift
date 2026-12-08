#if WEIBEI_ACCEPTANCE_CHECKS
import UIKit
import SwiftUI
import Combine
import WebKit
import PDFKit
import WeiBeiCore
import MarkdownView
import Litext

/// One isolated product round trip through the production store, HTTP client,
/// editor bridge and write gate. Enabled only in the separately identified check App.
@MainActor
enum CatalystBusinessCheck {
    private static var started = false
    private static var fileDropDiagnostics: [String: Any] = [:]
    private static var contextualPickerDiagnostics: [String: Any] = [:]
    private static var lastOnboardingUIElement: [String: String] = [:]
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }
    private static let finalMarker = "【候选真实业务链路结束】"
    private static let noteMarker = "编辑器输入、保存与重开验证：中文 café 👩🏽‍💻。"
    private static let floatingBodyMarker = "WB514_FLOATING_BODY"
    // Executed against the actual mounted GenUI DOM. Diagnostics contain only
    // the synthetic labels, geometry and effective fonts, never the SVG CSS.
    private static let floatingDiagramCheckScript = #"""
    (() => {
      const root = document.querySelector('#genui-content');
      const svg = root?.querySelector('svg');
      const result = {ok: false, stage: 'diagram_root_missing', labels: []};
      if (!root) return result;
      if (!svg) { result.stage = 'diagram_svg_missing'; return result; }
      const rect = svg.getBoundingClientRect();
      const pack = r => [r.left, r.top, r.width, r.height].map(v => Math.round(v * 100) / 100);
      result.width = rect.width; result.height = rect.height;
      result.svg_rect = pack(rect);
      result.observed_labels = Array.from(svg.querySelectorAll('.nodeLabel'))
        .slice(0, 4).map(label => label.textContent.trim().slice(0, 32));
      if (root.querySelector('[data-genui-error]')) { result.stage = 'diagram_render_error'; return result; }
      const text = svg.textContent || '';
      if (!text.includes('WB514_START') || !text.includes('WB514_END') || root.textContent.includes('graph LR')) {
        result.stage = 'diagram_labels_or_raw_source'; return result;
      }
      if (rect.width <= 0 || rect.height <= 0 || rect.left < -1 || rect.right > innerWidth + 1 || rect.top < -1 || rect.bottom > innerHeight + 1) {
        result.stage = 'diagram_svg_bounds'; return result;
      }
      const fits = (r, b, x, y) => (!x || (r.left >= b.left - 1 && r.right <= b.right + 1))
        && (!y || (r.top >= b.top - 1 && r.bottom <= b.bottom + 1));
      const clips = value => ['hidden', 'clip', 'scroll', 'auto', 'overlay'].includes(value);
      const labels = Array.from(svg.querySelectorAll('.nodeLabel'));
      const inspectLabel = expected => {
        const matches = labels.filter(label => label.textContent.trim() === expected);
        const observed = {text: expected, matches: matches.length, visible: false};
        const fail = stage => { observed.stage = stage; return observed; };
        if (matches.length !== 1) return fail('diagram_label_count');
        const label = matches[0];
        const font = getComputedStyle(label);
        observed.font = {family: font.fontFamily.slice(0, 96), size: font.fontSize, line_height: font.lineHeight};
        const foreign = label.closest('foreignObject');
        if (!foreign) return fail('diagram_label_foreign_object_missing');
        const bounds = foreign.getBoundingClientRect();
        observed.foreign_rect = pack(bounds);
        observed.foreign_size = [foreign.getAttribute('width'), foreign.getAttribute('height')];
        const walker = document.createTreeWalker(label, NodeFilter.SHOW_TEXT);
        const ranges = [];
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          if (!node.textContent.trim()) continue;
          const range = document.createRange();
          range.selectNodeContents(node);
          ranges.push(...Array.from(range.getClientRects()).filter(r => r.width > 0 && r.height > 0));
        }
        observed.text_rects = ranges.map(pack);
        observed.label_width = [label.clientWidth, label.scrollWidth];
        if (!ranges.length) return fail('diagram_label_text_empty');
        if (!ranges.every(r => fits(r, bounds, true, true))) {
          return fail('diagram_label_foreign_object_clip');
        }
        observed.clips = [];
        for (let parent = label; parent && root.contains(parent); parent = parent.parentElement) {
          const style = getComputedStyle(parent);
          const clipX = clips(style.overflowX), clipY = clips(style.overflowY);
          if (!clipX && !clipY) continue;
          const parentBounds = parent.getBoundingClientRect();
          const visible = ranges.every(r => fits(r, parentBounds, clipX, clipY));
          observed.clips.push({tag: parent.localName, rect: pack(parentBounds),
            x: style.overflowX, y: style.overflowY, visible});
          if (!visible) return fail('diagram_label_ancestor_clip');
        }
        observed.visible = true; observed.stage = 'passed';
        return observed;
      };
      result.labels = ['WB514_START', 'WB514_END'].map(inspectLabel);
      const failed = result.labels.find(label => !label.visible);
      if (failed) { result.stage = failed.stage; return result; }
      result.ok = true; result.stage = 'passed';
      return result;
    })()
    """#

    /// Real Quit while a confirmed action is in flight must save both the note and
    /// its executed state. The gate exists only in the isolated acceptance App.
    static func runQuitSaveCheck(store: WorkspaceStore) async {
        guard !started else { return }; started = true
        let path = store.workspaceDirectory.appendingPathComponent("quit-save.json")
        let marker = "【退出时完成笔记动作】"
        do {
            if CommandLine.arguments.contains("--verify-quit-save") {
                var result = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
                let chatID = UUID(uuidString: result["chat_id"] as! String)!
                let payload = try StudySessionMessageFile.decoder().decode(PersistedStudySessionMessages.self,
                    from: Data(contentsOf: StudySessionMessageFile.fileURL(sessionID: chatID, in: store.workspaceDirectory)))
                let action = payload.messages.first { $0.id.uuidString == result["message_id"] as? String }?.actions.first
                let body = try String(contentsOfFile: result["note_path"] as! String, encoding: .utf8)
                guard action?.id.uuidString == result["action_id"] as? String,
                      action?.state == .executed,
                      body.components(separatedBy: marker).count == 2,
                      action?.resultContentDigest == WorkspaceStore.noteContentDigest(Data(body.utf8)) else {
                    throw Failure("Quit left note content and action state inconsistent")
                }
                result["status"] = "passed"
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: path, options: .atomic)
                exit(0)
            }
            let courseID = try await store.createCourseInLibraryAsync(title: "退出保存检查")
            guard let chat = store.createStudySession(courseID: courseID),
                  let noteID = await store.createCourseNotebookNote(courseID: courseID, title: "退出保存笔记",
                    markdown: "原始正文", revealInWorkspace: false),
                  let noteURL = store.importedItems.first(where: { $0.id == noteID })?.url else {
                throw Failure("Quit check could not create its isolated note")
            }
            store.associateStudySession(chat.id, with: [courseID])
            let action = AgentReplyAction(kind: .writeNote, targetItemID: noteID, proposedMarkdown: marker)
            let reply = AgentMessage(role: .assistant, text: "已确认的笔记动作", source: nil, actions: [action],
                origin: AgentReplyOrigin(requestID: UUID(), chatID: chat.id, courseID: courseID))
            store.appendAgentMessage(reply)
            guard await store.flushPendingWorkspaceSaveAsync() else { throw Failure("Quit check initial save failed") }
            let result: [String: Any] = [
                "source": Bundle.main.object(forInfoDictionaryKey: "WeiBeiGitCommit") as? String ?? "",
                "source_dirty": Bundle.main.object(forInfoDictionaryKey: "WeiBeiSourceDirty") as? Bool ?? true,
                "pid": ProcessInfo.processInfo.processIdentifier, "chat_id": chat.id.uuidString,
                "message_id": reply.id.uuidString, "action_id": action.id.uuidString,
                "note_path": noteURL.path, "status": "awaiting_quit"
            ]
            store.agentActionSaveCheck = {
                try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: path, options: .atomic)
                await withCheckedContinuation { done in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { done.resume() }
                }
            }
            await store.confirmAgentReplyAction(messageID: reply.id, actionID: action.id)
            store.agentActionSaveCheck = nil
            // The external CI process requests normal Quit; do not replace it with exit().
        } catch {
            try? error.localizedDescription.write(to: path, atomically: true, encoding: .utf8)
            exit(1)
        }
    }

    /// Drives the real three-pane divider the way a pointer does — a new width on
    /// every frame — over a synthetic long conversation, and records the display
    /// callback intervals. Isolated identity only; never the production workspace.
    static func runDragProfile(store: WorkspaceStore) async {
        guard !started else { return }; started = true
        do {
            UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
            // --drag-panes=agent-notes (default) | reader-agent | reader-notes
            let panes = CommandLine.arguments.first { $0.hasPrefix("--drag-panes=") }.map { String($0.dropFirst("--drag-panes=".count)) } ?? "agent-notes"
            store.paneState.setDocumentPanes(reader: true, agent: panes != "reader-notes", notes: panes != "reader-agent")
            // --drag-content=full opens a real material in the reader and a real note in the
            // editor, like a working session; default leaves both panes at their empty state.
            if CommandLine.arguments.contains("--drag-content=full") {
                let inputs = store.storageURL.deletingLastPathComponent().appendingPathComponent("DragInputs", isDirectory: true)
                try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
                let materialURL = inputs.appendingPathComponent("拖动采样材料.txt")
                try (0..<80).map { LabFixture.history($0) }.joined(separator: "\n\n").write(to: materialURL, atomically: true, encoding: .utf8)
                let noteURL = inputs.appendingPathComponent("拖动采样笔记.md")
                try ("# 拖动采样笔记\n\n" + (0..<40).map { LabFixture.history($0) }.joined(separator: "\n\n")).write(to: noteURL, atomically: true, encoding: .utf8)
                let materials: [StudyItem] = await withCheckedContinuation { done in store.importFiles([materialURL]) { done.resume(returning: $0) } }
                let notes: [StudyItem] = await withCheckedContinuation { done in store.importFiles([noteURL], markdownAsNotes: true) { done.resume(returning: $0) } }
                guard let material = materials.first, let note = notes.first else { throw Failure("drag inputs") }
                store.openCourseNote(note.id)
                try await until("note editor ready", seconds: 60) {
                    guard !store.activeNoteIsLoading, store.activeNoteItemID == note.id,
                          let editor = await editor(documentID: store.activeNoteEditorDocumentID) else { return false }
                    return (try? await editor.evaluateJavaScript("Boolean(document.querySelector('.ProseMirror'))") as? Bool) == true
                }
                store.select(itemID: material.id)
                try await Task.sleep(for: .milliseconds(1500))
            }
            guard store.createStudySession(courseID: nil) != nil else { throw Failure("session") }
            let history = (0..<240).map { AgentMessage(role: $0 % 4 == 0 ? .user : .assistant, text: LabFixture.history($0), source: nil) }
            store.messages = history
            try await until("history displayed", seconds: 60) {
                conversation()?.messages.count == 240 && conversation()?.messages.last?.id == history.last?.id.uuidString
            }
            let controller = conversation()!
            if panes == "reader-notes" { try await Task.sleep(for: .milliseconds(400)) }
            if CommandLine.arguments.contains("--pane-open-check") {
                // Two panes at an uneven split, then a third opens: the two already on
                // screen must keep their proportion inside the space left to them.
                guard let window = controller.view.window ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first,
                      let split = descendants(window).compactMap({ $0 as? StableDocumentSplitView }).first else { throw Failure("split") }
                store.paneState.showNotes = false
                try await Task.sleep(for: .milliseconds(700))
                let divider = split.dividerViews[0]
                divider.onDragStart?(); divider.onDragChange?(-160); divider.onDragEnd?(0)
                try await Task.sleep(for: .milliseconds(700))
                let before = [WorkspacePaneRole.reader, .agent].map { split.roleHosts[$0]!.frame.width }
                store.paneState.showNotes = true
                try await Task.sleep(for: .milliseconds(900))
                let after = [WorkspacePaneRole.reader, .agent, .notes].map { split.roleHosts[$0]!.frame.width }
                let ratioBefore = before[0] / before[1], ratioAfter = after[0] / after[1]
                let result: [String: Any] = ["before": before.map { Double($0) }, "after": after.map { Double($0) },
                    "ratio_before": Double(ratioBefore), "ratio_after": Double(ratioAfter),
                    "passed": abs(ratioBefore - ratioAfter) < 0.05 && abs(ratioBefore - 1) > 0.2]
                try FileManager.default.createDirectory(at: LabMetrics.directory, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: LabMetrics.directory.appendingPathComponent("pane-open.json"), options: .atomic)
                exit(result["passed"] as! Bool ? 0 : 1)
            }
            guard let window = controller.view.window ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first,
                  let split = descendants(window).compactMap({ $0 as? StableDocumentSplitView }).first,
                  split.dividerViews.count == 2 else { throw Failure("dividers") }
            try await Task.sleep(for: .milliseconds(600))
            controller.collection.contentOffset.y = controller.collection.contentSize.height / 3
            controller.collection.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            let divider = split.dividerViews[panes == "agent-notes" ? 1 : 0]
            let metrics = controller.metrics
            metrics.checks["drag_panes"] = panes
            let seconds = 20.0
            let amplitude = CommandLine.arguments.first { $0.hasPrefix("--drag-amplitude=") }.flatMap { Double($0.dropFirst("--drag-amplitude=".count)) } ?? 140
            let themeRevisionBefore = controller.store.themeRevision
            var widths: [CGFloat] = []
            // Per-pane host layout cost, so a stall can be attributed to a pane.
            var hostTimes: [String: [Double]] = [:]
            for (role, host) in split.roleHosts {
                let key = "\(role.rawValue)"
                host.layoutTiming = { hostTimes[key, default: []].append($0 * 1000) }
            }
            defer { for host in split.roleHosts.values { host.layoutTiming = nil } }
            // --drag-nofooters removes the SwiftUI footers (user bubbles / actions) to
            // measure their share; product behaviour is unchanged otherwise.
            let savedAuxiliary = controller.auxiliaryView
            if CommandLine.arguments.contains("--drag-nofooters") {
                controller.auxiliaryView = nil
                controller.collection.reloadData()
                try await Task.sleep(for: .milliseconds(300))
            }
            defer { controller.auxiliaryView = savedAuxiliary }
            let sampler = DisplayIntervalSampler(name: "product_drag", metrics: metrics)
            sampler.start()
            let turns = RunLoopTurnSampler(metrics: metrics)
            turns.start()
            defer { turns.stop() }
            divider.onDragStart?()
            let started = CACurrentMediaTime()
            var frames = 0
            // --drag-hz=60 (default: one event per display frame, like a pointer) | 125 (stress)
            let hz = CommandLine.arguments.first { $0.hasPrefix("--drag-hz=") }.flatMap { Double($0.dropFirst("--drag-hz=".count)) } ?? 60
            var deadline = ContinuousClock.now
            while CACurrentMediaTime() - started < seconds {
                let t = CACurrentMediaTime() - started
                // Back-and-forth like a hand: 1.2 s period, ±amplitude pt, plus small jitter.
                let delta = -amplitude * sin(t * 2 * .pi / 1.2) + CGFloat(frames % 3)
                divider.onDragChange?(delta)
                widths.append(controller.bodyWidth)
                frames += 1
                deadline += .microseconds(Int64(1_000_000 / hz))
                try await Task.sleep(until: deadline, clock: .continuous)
            }
            metrics.record("product_drag_hz", hz)
            divider.onDragChange?(0)
            divider.onDragEnd?(0)
            try await Task.sleep(for: .milliseconds(800))
            sampler.stop()
            metrics.record("product_drag_events", Double(frames))
            for (key, values) in hostTimes { for value in values { metrics.record("product_drag_host_\(key)_layout_ms", value) } }
            metrics.checks["drag_content"] = CommandLine.arguments.contains("--drag-content=full") ? "full" : "empty"
            metrics.record("product_drag_amplitude", amplitude)
            metrics.record("product_drag_theme_changes", Double(controller.store.themeRevision - themeRevisionBefore))
            metrics.record("product_drag_body_width_min", Double(widths.min() ?? 0))
            metrics.record("product_drag_body_width_max", Double(widths.max() ?? 0))
            metrics.record("product_drag_messages", Double(controller.messages.count))
            _ = try metrics.write(controller: controller)
            exit(0)
        } catch {
            try? error.localizedDescription.write(to: LabMetrics.directory.appendingPathComponent("drag-profile-failure.txt"), atomically: true, encoding: .utf8)
            exit(1)
        }
    }

    /// Wall time and main-thread CPU time per run-loop turn. A long turn with little
    /// CPU means the main thread was blocked (render-server fences, IPC), which the
    /// display-callback intervals alone cannot tell apart from computation.
    @MainActor private final class RunLoopTurnSampler {
        private var observer: CFRunLoopObserver?
        private var turnStart: (wall: CFTimeInterval, cpu: Double)?
        private let metrics: LabMetrics
        init(metrics: LabMetrics) { self.metrics = metrics }
        private static func cpuSeconds() -> Double {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let thread = mach_thread_self()
            defer { mach_port_deallocate(mach_task_self_, thread) }
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
            }
            guard result == KERN_SUCCESS else { return 0 }
            return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000
        }
        func start() {
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, activity in
                guard let self else { return }
                if activity == .afterWaiting {
                    self.turnStart = (CACurrentMediaTime(), Self.cpuSeconds())
                } else if let start = self.turnStart {
                    let wall = (CACurrentMediaTime() - start.wall) * 1000
                    let cpu = (Self.cpuSeconds() - start.cpu) * 1000
                    self.metrics.record("product_drag_turn_wall_ms", wall)
                    if wall > 20 {
                        self.metrics.record("product_drag_long_turn_wall_ms", wall)
                        self.metrics.record("product_drag_long_turn_cpu_ms", cpu)
                    }
                    self.turnStart = nil
                }
            }
            self.observer = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        func stop() {
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
        }
    }

    /// Mount the real presenter in the original native toolbar. The action must
    /// arrive on the first posted mouse click while its reading panel is open.
    private final class UpdatePopoverInputState: ObservableObject {
        @Published var showing = true
        var actions = 0
        var clickedWhilePresented = false
    }

    private struct UpdatePopoverInputView: View {
        @ObservedObject var state: UpdatePopoverInputState
        var body: some View {
            Button("更新浮窗输入检查") {
                state.clickedWhilePresented = state.showing
                state.actions += 1
                state.showing = false
            }
            .buttonStyle(.plain)
            .frame(width: 120, height: 30)
            .contentShape(Rectangle())
            .background {
                UpdateNotesPopover(isPresented: $state.showing, content:
                    WeiBeiUpdateNotesPanel(update: WeiBeiAvailableUpdate(version: "0.0.3",
                        releaseNotesLines: ["## 修复", "更新说明展开时，点击按钮直接执行操作。"],
                        informationOnly: false, informationURL: nil)))
            }
        }
    }

    @MainActor private static func verifyUpdatePopoverInput() async throws {
        guard let toolbar = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .compactMap({ $0.titlebar?.toolbar }).first(where: { $0.identifier == "weibei.workspace" }),
              let item = toolbar.items.compactMap({ $0 as? NSUIViewToolbarItem })
                .first(where: { $0.itemIdentifier.rawValue == "weibei.navigation" }),
              let host = item.uiView as? CatalystTopBar.HostingView else {
            throw Failure("update popover toolbar unavailable")
        }
        // The update panel is opened by hovering a toolbar control. Preserve
        // that real precondition before testing its first click.
        guard CatalystDesktopWindow.shared.postToolbarHoverForCheck(toolbar: toolbar, inside: true)["queued"] == "true" else {
            throw Failure("update toolbar hover unavailable")
        }
        try await until("update toolbar controls revealed") {
            CatalystDesktopWindow.shared.toolbarAutoHideStateForCheck(toolbar: toolbar)["all_shown"] == "true"
        }
        let original = host.controller.rootView
        let state = UpdatePopoverInputState()
        host.update(AnyView(UpdatePopoverInputView(state: state)))
        defer { host.update(original) }
        // Repeat after closing once: native focus and toolbar hosting windows
        // differ on the second presentation. Use the outer workspace route.
        for phase in ["initial", "reopened"] {
            state.showing = true
            state.clickedWhilePresented = false
            try await until("update notes presented from toolbar (\(phase))") {
                CatalystDesktopWindow.shared.updateNotesVisibleForCheck()
            }
            guard host.controller.presentedViewController == nil else {
                throw Failure("update reading panel installed a modal input layer")
            }
            let expectedActions = state.actions + 1
            let receipt = CatalystDesktopWindow.shared.postToolbarClickForCheck(toolbar: toolbar,
                itemIdentifier: "weibei.navigation", xFraction: 0.5, yFraction: 0.5,
                activateWindow: false, routeThroughWorkspace: true)
            guard receipt["queued"] == "true" else { throw Failure("update pointer event unavailable") }
            do {
                try await until("first pointer click reaches update action (\(phase))") { state.actions == expectedActions }
            } catch {
                throw Failure("\(error.localizedDescription); receipt=\(receipt); toolbar=\(CatalystDesktopWindow.shared.toolbarAutoHideStateForCheck(toolbar: toolbar))")
            }
            guard state.clickedWhilePresented else {
                throw Failure("update notes dismissed before the checked pointer action")
            }
            try await until("update notes close after action (\(phase))") {
                !CatalystDesktopWindow.shared.updateNotesVisibleForCheck()
            }
        }
    }

    @MainActor private static func verifyUpdatePopoverPageInput(store: WorkspaceStore) async throws -> [String: Any] {
        guard !store.courseWorkspacePresented,
              let window = conversation()?.view.window, let root = window.rootViewController,
              let toolbar = window.windowScene?.titlebar?.toolbar else {
            throw Failure("update notes page window unavailable")
        }
        let state = UpdatePopoverInputState()
        let host = CatalystTopBar.HostingView(index: 0, content: AnyView(UpdatePopoverInputView(state: state)))
        defer {
            host.tearDown()
            host.removeFromSuperview()
            store.dismissCourseWorkspace()
        }
        // The production course-page state owns visibility; changing the
        // native toolbar directly would be overwritten by its SwiftUI owner.
        store.presentCourseWorkspace()
        try await until("course page hides the original native toolbar") { !toolbar.isVisible }
        root.view.layoutIfNeeded()
        host.frame = CGRect(x: 32, y: root.view.safeAreaInsets.top + 24, width: 120, height: 30)
        root.view.addSubview(host)
        var receipts: [String: Any] = ["course_workspace_presented": store.courseWorkspacePresented]
        // The library/course header is ordinary page content with a hidden
        // toolbar. A click derived from the native anchor must hit this button.
        for phase in ["initial", "reopened"] {
            state.showing = true
            state.clickedWhilePresented = false
            try await until("update notes presented from page (\(phase))") {
                CatalystDesktopWindow.shared.updateNotesVisibleForCheck()
            }
            let expectedActions = state.actions + 1
            var receipt = CatalystDesktopWindow.shared.clickUpdateNotesPageSourceForCheck()
            receipt["uikit_window_bounds"] = NSCoder.string(for: window.bounds)
            receipts[phase] = receipt
            guard receipt["queued"] == "true", receipt["toolbar_visible"] == "false",
                  let bounds = receipt["native_source_bounds"], NSCoder.cgRect(for: bounds).size == window.bounds.size else {
                throw Failure("update notes page anchor does not match the original viewport: \(receipt)")
            }
            try await until("first pointer click reaches page update action (\(phase))") { state.actions == expectedActions }
            guard state.clickedWhilePresented else { throw Failure("page update notes dismissed before action") }
            try await until("page update notes close after action (\(phase))") {
                !CatalystDesktopWindow.shared.updateNotesVisibleForCheck()
            }
        }
        return receipts
    }

    @MainActor private final class DisplayIntervalSampler: NSObject {
        private var link: CADisplayLink?
        private var previous: CFTimeInterval?
        private let name: String
        private let metrics: LabMetrics
        init(name: String, metrics: LabMetrics) { self.name = name; self.metrics = metrics }
        func start() {
            let link = CADisplayLink(target: self, selector: #selector(fire))
            link.add(to: .main, forMode: .common); self.link = link
        }
        func stop() { link?.invalidate(); link = nil }
        @objc private func fire() {
            let now = CACurrentMediaTime()
            if let previous { metrics.record("\(name)_display_callback_interval_ms", (now - previous) * 1000) }
            previous = now
        }
    }

    static func run(store: WorkspaceStore, endpoint: String) async {
        guard !started else { return }; started = true
        let scenario = Bundle.main.object(forInfoDictionaryKey: "WeiBeiAcceptanceScenario") as? String ?? "all"
        let root = store.storageURL.deletingLastPathComponent()
        let resultURL = root.appendingPathComponent("business-check.json")
        var result: [String: Any] = [
            "source": Bundle.main.object(forInfoDictionaryKey: "WeiBeiGitCommit") as? String ?? "",
            "source_dirty": Bundle.main.object(forInfoDictionaryKey: "WeiBeiSourceDirty") as? Bool ?? true,
            "bundle_id": Bundle.main.bundleIdentifier ?? "", "platform": "Mac Catalyst",
            "scenario": scenario,
            "configuration": "Release", "transport": "original client against isolated local SSE fixture; no live model claim",
            "ui_evidence": "in-process behavior checks; Xcode system pointer injection covers selection actions, quotes and floating geometry; no human hardware acceptance", "checks": [String: String]()
        ]
        var checks: [String: String] = [:]
        func write(_ status: String) throws {
            result["checks"] = checks; result["status"] = status
            let resizeEvents = CatalystDesktopWindow.shared.floatingResizeEventsForCheck()
            if !resizeEvents.isEmpty { result["floating_resize_events"] = resizeEvents }
            result["floating_resize_capture_state"] = CatalystDesktopWindow.shared.floatingResizeStateForCheck()
            result["recorded_at"] = ISO8601DateFormatter().string(from: Date())
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: resultURL, options: .atomic)
        }
        func check(_ name: String, _ value: Bool) throws {
            checks[name] = value ? "passed" : "failed"
            try write("running")
            if !value { throw Failure(name) }
        }
        func clickToolbar(_ controlID: String) async throws {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.titlebar?.toolbar?.identifier == "weibei.workspace" }),
                  let toolbar = scene.titlebar?.toolbar, let window = scene.keyWindow else {
                throw Failure("toolbar pointer target unavailable")
            }
            try await sendWorkspacePointer(to: CGPoint(x: window.bounds.midX, y: window.safeAreaInsets.top / 2))
            try await until("native toolbar reveals before clicking " + controlID) {
                CatalystDesktopWindow.shared.toolbarAutoHideStateForCheck(toolbar: toolbar)["all_shown"] == "true"
            }
            try await activate(controlID)
        }
        func captureToolbarSnapshots() throws {
            guard let toolbar = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .compactMap({ $0.titlebar?.toolbar }).first(where: { $0.identifier == "weibei.workspace" }) else {
                throw Failure("toolbar snapshot source unavailable")
            }
            let items = toolbar.items.compactMap { $0 as? NSUIViewToolbarItem }
            guard items.count == 3 else { throw Failure("toolbar snapshot groups unavailable") }
            var snapshots: [[String: String]] = []
            for item in items {
                let host = item.uiView
                guard host.window != nil, !host.bounds.isEmpty else { throw Failure("toolbar snapshot host unavailable") }
                host.layoutIfNeeded()
                var rendered = false
                let image = UIGraphicsImageRenderer(bounds: host.bounds).image { _ in
                    rendered = host.drawHierarchy(in: host.bounds, afterScreenUpdates: true)
                }
                guard rendered, let data = image.pngData() else { throw Failure("toolbar snapshot rendering incomplete") }
                let file = item.itemIdentifier.rawValue.replacingOccurrences(of: "weibei.", with: "toolbar-") + ".png"
                try data.write(to: LabMetrics.directory.appendingPathComponent(file))
                snapshots.append(["item": item.itemIdentifier.rawValue, "file": file,
                                  "ui_view_bounds": String(describing: host.bounds)])
            }
            result["toolbar_render_snapshots"] = snapshots
            result["toolbar_snapshot_scope"] = "attached NSUIViewToolbarItem UIView hierarchy; excludes native window chrome"
            try check("native_toolbar_render_snapshots", true)
        }
        func enterWorkspaceFullScreen(_ scene: UIWindowScene) async throws {
            guard CatalystDesktopWindow.shared.setWorkspaceFullScreenForCheck(true) else {
                throw Failure("workspace full-screen check unavailable")
            }
            try await until("workspace finishes entering full screen") {
                let state = CatalystDesktopWindow.shared.fullScreenWindowStateForCheck()
                result["workspace_full_screen_transition"] = state
                return scene.isFullScreen && state["workspace_entered_full_screen"] == true
                    && state["workspace_on_active_space"] == true
            }
        }

        func verifyToolbarAutoHide(in window: UIWindow, name: String) async throws {
            guard let scene = window.windowScene, let titlebar = scene.titlebar,
                  let toolbar = titlebar.toolbar else { throw Failure("toolbar unavailable") }
            let inFullScreen = scene.isFullScreen
            let fullScreenHover = fullScreenToolbarHover(in: window)
            let fullScreenFrame = fullScreenHover.map { $0.convert($0.bounds, to: window) }
            if inFullScreen {
                guard titlebar.autoHidesToolbarInFullScreen, toolbar.items.isEmpty,
                      fullScreenFrame != nil else { throw Failure("system and workspace toolbars are not separated") }
            }
            let panes = descendants(window).compactMap { $0 as? PersistentPaneHost.Container }
                .filter { !$0.isHidden && $0.bounds.width > 0 }
            let hosts = panes.flatMap(\.subviews).compactMap { $0 as? CatalystHostingView }
            guard hosts.count == 3 else { throw Failure("three reading panes unavailable") }
            let scrollViews = hosts.flatMap(descendants).compactMap { $0 as? UIScrollView }
            func geometry() -> [CGRect] { hosts.map { $0.convert($0.bounds, to: window) } }
            let initialFrames = geometry()
            let initialOffsets = scrollViews.map(\.contentOffset)
            var states: [[String: String]] = []
            // Native events pass through the same monitor as user input. No
            // fixture writes the controller's visibility or content geometry.
            for inside in [false, true, false] {
                let toolbarBottom = fullScreenFrame?.maxY ?? window.safeAreaInsets.top
                let point = CGPoint(x: window.bounds.midX, y: inside ? toolbarBottom / 2 : window.bounds.midY)
                try await sendWorkspacePointer(to: point)
                if inFullScreen, let fullScreenHover {
                    try await until("\(name) in-content hover \(inside)") { fullScreenHover.toolbarVisible == inside }
                } else {
                    try await until("\(name) toolbar \(inside ? "reveals" : "hides")") {
                        let state = CatalystDesktopWindow.shared.toolbarAutoHideStateForCheck(toolbar: toolbar)
                        result[name + "_latest_state"] = state
                        return state[inside ? "all_shown" : "all_hidden"] == "true"
                            && state[inside ? "window_buttons_shown" : "window_buttons_hidden"] == "true"
                            && state["toolbar_visible"] == "true" && state["hover_attached"] == "true"
                    }
                }
                states.append(CatalystDesktopWindow.shared.toolbarAutoHideStateForCheck(toolbar: toolbar))
                guard geometry() == initialFrames, scrollViews.map(\.contentOffset) == initialOffsets else {
                    throw Failure("reading viewport moved during toolbar hover")
                }
                guard panes.allSatisfy({ pane in
                    guard let fade = pane.layer.mask as? CAGradientLayer,
                          let end = fade.locations?.dropLast().last,
                          let colors = fade.colors as? [CGColor] else { return false }
                    let fadeBottom = pane.convert(CGPoint(x: 0, y: CGFloat(end.doubleValue) * pane.bounds.height), to: window).y
                    let expectedBottom = inFullScreen
                        ? max(window.safeAreaInsets.top, pane.fullScreenToolbarHeight) : window.safeAreaInsets.top
                    return fade.frame == pane.bounds && fade.opacity == 1
                        && colors.first?.alpha == 0 && colors.last?.alpha == 1
                        && abs(fadeBottom - expectedBottom) < 1
                }) else {
                    throw Failure("toolbar reading gradient disappeared during hover")
                }
            }
            result[name + "_states"] = states
            result[name + "_pane_frames"] = initialFrames.map { String(describing: $0) }
            result[name + "_scroll_offsets"] = initialOffsets.map { String(describing: $0) }
            result[name + "_gradient_preserved"] = true
            let toolbarBottom = fullScreenFrame?.maxY ?? window.safeAreaInsets.top
            result[name + "_reader_hover"] = try await verifyReaderToolbarHover(store, in: window, toolbarBottom: toolbarBottom)
            guard geometry() == initialFrames, scrollViews.map(\.contentOffset) == initialOffsets else {
                throw Failure("reading viewport moved during the toolbar handoff")
            }
            try check(name, Set(states.compactMap { $0["content_layout_rect"] }).count == 1)
        }
        do {
            // Focused business checks must not depend on a preceding conversation run.
            try FileManager.default.createDirectory(at: LabMetrics.directory, withIntermediateDirectories: true)
            if scenario == "toolbar" {
                UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
                try await until("the workspace owns its document window") {
                    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                        .contains { $0.titlebar?.toolbar?.identifier == "weibei.workspace" && $0.keyWindow != nil }
                }
                guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.titlebar?.toolbar?.identifier == "weibei.workspace" }),
                      let window = scene.keyWindow else { throw Failure("workspace window unavailable") }
                let notesURL = root.appendingPathComponent("阅读提纲.txt")
                let pdfURL = root.appendingPathComponent("阅读讲义.pdf")
                try "阅读提纲".write(to: notesURL, atomically: true, encoding: .utf8)
                try writeReadingCheckPDF(at: pdfURL)
                let material = try await importHoverMaterial(notesURL, into: store)
                let pdf = try await importHoverMaterial(pdfURL, into: store)
                result["windowed_reader_hover"] = try await verifySingleReaderHover(store, in: window, pdf: pdf, originalMaterial: material)
                try check("windowed_reader_pointer", true)
                try await enterWorkspaceFullScreen(scene)
                try await until("the full-screen toolbar is attached") { fullScreenToolbarHover(in: window) != nil }
                result["single_reader_full_screen_hover"] = try await verifySingleReaderHover(store, in: window, pdf: pdf, originalMaterial: material)
                try check("full_screen_pdf_toolbar_handoff", true)
                try write("diagnostic_passed")
                if CommandLine.arguments.contains("--exit-after-check") { exit(0) }
                return
            }
            if let previous = try? Data(contentsOf: resultURL),
               let saved = try JSONSerialization.jsonObject(with: previous) as? [String: Any],
               saved["status"] as? String == "awaiting_reopen" {
                result = saved; checks = saved["checks"] as? [String: String] ?? [:]
                store.continueLastWork()
                store.ensureAllStudySessionMessagesLoaded()
                try await until("reopened note editor") { !store.activeNoteIsLoading && store.noteText.contains(noteMarker) }
                let renderedMarker = String(decoding: try JSONEncoder().encode(finalMarker), as: UTF8.self)
                try await until("reopened note editor content") {
                    guard let webView = await editor(documentID: store.activeNoteEditorDocumentID) else { return false }
                    return (try? await webView.evaluateJavaScript("document.querySelector('.ProseMirror')?.textContent?.includes(\(renderedMarker)) === true") as? Bool) == true
                }
                let history = store.studySessions.flatMap(\.messages)
                try check("reopen_original_note_and_session_files",
                    store.noteText.contains(finalMarker) && history.contains { $0.text.contains(finalMarker) && $0.completionState == .completed }
                    && history.contains { $0.role == .assistant && $0.completionState == .interrupted && !$0.text.isEmpty })
                try await until("reopened conversation display") {
                    conversation()?.messages.last?.original?.completionState == .interrupted
                }
                if let window = conversation()?.view.window {
                    let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try snapshot.pngData()?.write(to: LabMetrics.directory.appendingPathComponent("workspace.png"))
                }
                try write("passed")
                if CommandLine.arguments.contains("--exit-after-check") { exit(0) }
                return
            }
            try check("mac_idiom_and_isolated_storage", UIDevice.current.userInterfaceIdiom == .mac
                && root.path.contains(".businesscheck/")
                && WeiBeiAgentDataPaths.nativeAgentDirectory.path.contains(".businesscheck/"))
            try check("original_update_service_through_native_bridge", AppDelegate.updates.status != .failed)
            // Verify that all three control groups live in native toolbar items,
            // rather than being drawn underneath the window's titlebar hit region.
            // Also require controller containment and bounds covering the full
            // content. This checks hosting geometry, not real mouse delivery.
            try await until("native workspace toolbar controls") {
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.contains { scene in
                    let items = scene.titlebar?.toolbar?.items.compactMap { $0 as? NSUIViewToolbarItem } ?? []
                    return items.count == 3 && items.allSatisfy {
                        guard let host = $0.uiView as? CatalystTopBar.HostingView else { return false }
                        host.layoutIfNeeded()
                        var responder = host.next
                        while let value = responder, !(value is UIViewController) { responder = value.next }
                        guard let parent = responder as? UIViewController,
                              host.controller.parent === parent,
                              host.controller.view.superview === host,
                              host.controller.sizingOptions.contains(.intrinsicContentSize) else { return false }
                        let contentSize = $0.uiView.intrinsicContentSize
                        return $0.isEnabled && $0.uiView.isUserInteractionEnabled
                            && $0.uiView.window != nil && !$0.uiView.bounds.isEmpty
                            && contentSize.width > 0 && contentSize.height > 0
                            && $0.uiView.bounds.width + 1 >= contentSize.width
                            && $0.uiView.bounds.height + 1 >= contentSize.height
                            && !$0.label.isEmpty
                            && (($0.itemMenuFormRepresentation as? UIMenu)?.children.contains { $0 is UIAction } == true)
                    }
                }
            }
            try check("native_workspace_toolbar_controls", true)
            try await verifyUpdatePopoverInput()
            try check("update_popover_first_pointer_click", true)
            result["update_notes_page_anchor"] = try await verifyUpdatePopoverPageInput(store: store)
            try check("update_popover_page_anchor_and_first_pointer_click", true)
            try await verifyLibraryOnboarding(store)
            try check("library_onboarding_failure_retry_picker_cancel_and_recovery", true)
            UserDefaults.standard.set(true, forKey: "weibei.libraryPlacementConfirmed")
            for role in [WorkspacePaneRole.reader, .agent, .notes] {
                let wasVisible = store.isPaneVisible(role)
                try await clickToolbar(role.systemImage)
                try await until("\(role.rawValue) changes after native pointer click") { store.isPaneVisible(role) != wasVisible }
                try await clickToolbar(role.systemImage)
                try await until("\(role.rawValue) restores after native pointer click") { store.isPaneVisible(role) == wasVisible }
                try check("native_toolbar_\(role.rawValue)_pointer_toggle", true)
            }
            let libraryWasOpen = store.showLibrary
            try await clickToolbar("sidebar.left")
            try await until("library changes after native pointer click") { store.showLibrary != libraryWasOpen }
            try await clickToolbar("sidebar.left")
            try await until("library restores after native pointer click") { store.showLibrary == libraryWasOpen }
            try check("native_toolbar_library_pointer_toggle", true)
            let appearanceWasDark = store.appearanceMode.isDark
            let originalAppearancePreference = store.appearancePreference
            try await clickToolbar(appearanceWasDark ? "sun.max" : "moon")
            try await until("appearance changes after native pointer click") { store.appearanceMode.isDark != appearanceWasDark }
            try await clickToolbar(appearanceWasDark ? "moon" : "sun.max")
            try await until("appearance restores after native pointer click") { store.appearanceMode.isDark == appearanceWasDark }
            try check("native_toolbar_appearance_pointer_toggle", true)
            // Restore a possible system preference only after both event actions.
            store.appearancePreference = originalAppearancePreference
            try captureToolbarSnapshots()
            try await clickToolbar("gearshape")
            try await until("settings opens after native pointer click") {
                store.settingsPresented && UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows).flatMap(descendants).contains { $0.accessibilityIdentifier == "settings-panel-viewport" }
            }
            try check("native_toolbar_settings_pointer_open", true)
            result["settings_pointer_observed"] = store.settingsPresented
            // Fixture cleanup only; opening settings above must come from events.
            store.settingsPresented = false
            try await until("settings closes after pointer-check cleanup") {
                !UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows).flatMap(descendants).contains { $0.accessibilityIdentifier == "settings-panel-viewport" }
            }
            let originalStyle = store.appearanceStyle
            store.appearanceStyle = .clearGlass
            try await until("native window material") {
                return CatalystDesktopWindow.shared.materialWindowCount() > 0
            }
            try check("signed_native_window_material", CatalystDesktopWindow.shared.materialWindowCount() > 0)
            store.appearanceStyle = originalStyle
            let inputs = root.appendingPathComponent("Inputs", isDirectory: true)
            try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
            let materialURL = inputs.appendingPathComponent("候选验证材料.txt")
            try "# 阅读位置\n\n候选独立合成资料：内容增长时保留同一处文字。材料标记 WB452_SOURCE。\n".write(to: materialURL, atomically: true, encoding: .utf8)
            let noteTitle = "清晨散步"
            let noteURL = inputs.appendingPathComponent(noteTitle + ".md")
            try """
            # \(noteTitle)

            出门时天还阴着。沿河走到第三座桥，雾刚散开，水面也亮了起来。

            ## 沿途所见

            | 地点 | 记录 |
            | --- | --- |
            | 桥头 | 灰鹭停在浅滩，风把水纹推向东岸。 |
            | 旧书摊 | 带回一本散文集，书页间夹着一张车票。 |
            | 河边石阶 | 下过雨，石阶上留着几片银杏叶。 |

            > 摊主说，下周还会带几本写这条河的旧书。

            ## 下次再走

            - 查查散文集里提到的那座旧桥。
            - 从桥头沿河走回书摊，试试半小时能不能走完。
            """.write(to: noteURL, atomically: true, encoding: .utf8)
            var confirmedItems: [StudyItem] = []
            let importSheet = {
                // Catalyst can host the sheet outside connectedScenes.windows.
                CatalystIndependentSheetSizingProbe.Probe.checkInstances.allObjects
                    .first { $0.window?.isHidden == false && !$0.isHidden && $0.contentSize != nil }
            }
            for (url, asNotes) in [(materialURL, false), (noteURL, true)] {
                let previousIDs = Set(store.importedItems.map(\.id))
                let provider = NSItemProvider(item: url.absoluteString as NSString,
                    typeIdentifier: "public.file-url")
                var transferredDirectories: [URL] = []
                if !asNotes {
                    // Model the real Catalyst payload: content/Finder-node types
                    // on the provider, with the file address on the native board.
                    // This verifies the production UIKit entry; physical cross-app
                    // mouse acceptance is recorded separately.
                    var receiver: WorkspaceFileDropBridge.Probe?
                    try await until("workspace UIKit file-drop registration") {
                        receiver = workspaceFileDropReceiver()
                        return receiver?.registeredInteraction != nil
                    }
                    guard let receiver, let interaction = receiver.registeredInteraction,
                          let target = interaction.view, let window = target.window else {
                        throw Failure("workspace file-drop receiver disappeared")
                    }
                    // The native board gives an inaccessible source address;
                    // only the provider's exported representation is readable.
                    let metadataFolder = inputs.appendingPathComponent("ProtectedMetadata", isDirectory: true)
                    try FileManager.default.createDirectory(at: metadataFolder, withIntermediateDirectories: true)
                    let metadataURL = metadataFolder.appendingPathComponent(url.lastPathComponent)
                    try Data(contentsOf: url).write(to: metadataURL)
                    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: metadataURL.path)
                    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path) }
                    let contentProvider = NSItemProvider()
                    contentProvider.registerFileRepresentation(forTypeIdentifier: "public.plain-text",
                        fileOptions: [], visibility: .all) { completion in
                        completion(url, false, nil)
                        return nil
                    }
                    contentProvider.registerDataRepresentation(forTypeIdentifier: "com.apple.finder.node",
                        visibility: .all) { completion in completion(Data(), nil); return nil }
                    let session = FileDropCheckSession(provider: contentProvider, target: target)
                    defer { CatalystDesktopWindow.shared.finishFileDropCheck() }
                    _ = CatalystDesktopWindow.shared.prepareFileDropCheck(id: receiver.registrationID, urls: [])
                    let rejectsText = !receiver.dropInteraction(interaction, canHandle: session)
                    var checks = CatalystDesktopWindow.shared.prepareFileDropCheck(id: receiver.registrationID, urls: [metadataURL])
                    checks["content_provider_without_file_url"] = !contentProvider.hasItemConformingToTypeIdentifier("public.file-url")
                    checks["plain_text_rejected"] = rejectsText
                    checks["mounted_root_receiver"] = target === window.rootViewController?.view
                        && target.bounds.width >= window.bounds.width * 0.9
                        && target.bounds.height >= window.bounds.height * 0.9
                    checks["file_accepted_at_uikit_entry"] = receiver.dropInteraction(interaction, canHandle: session)
                    receiver.dropInteraction(interaction, sessionDidEnter: session)
                    checks["drag_guidance_shown"] = receiver.isTargeted?.wrappedValue == true
                    checks["copy_proposed"] = receiver.dropInteraction(interaction, sessionDidUpdate: session).operation == .copy
                    receiver.dropInteraction(interaction, performDrop: session)
                    receiver.dropInteraction(interaction, sessionDidEnd: session)
                    checks["drag_guidance_cleared"] = receiver.isTargeted?.wrappedValue == false
                    fileDropDiagnostics = checks
                    result["file_drop_state"] = checks
                    try check("workspace_file_drop_receiver", checks["registered_window"] == true
                        && checks["promised_file_recognized"] == true && checks.values.allSatisfy { $0 })
                } else {
                    guard store.receiveDroppedFiles([provider], asNotes: true) else {
                        throw Failure("note file-drop provider was rejected")
                    }
                }
                try await until("confirmed import review") {
                    store.confirmedFileImport?.stage == .reviewing
                }
                if !asNotes {
                    transferredDirectories = store.confirmedFileImportTemporaryDirectories
                    guard let received = store.confirmedFileImport?.sourceURLs.first,
                          transferredDirectories.count == 1,
                          received.deletingLastPathComponent() == transferredDirectories.first,
                          try Data(contentsOf: received) == Data(contentsOf: url),
                          Set(store.importedItems.map(\.id)) == previousIDs else {
                        throw Failure("external drop did not preserve the exported representation before confirmation")
                    }
                }
                try await until("confirmed import fitted native sheet") {
                    guard let sheet = importSheet(), let size = sheet.contentSize,
                          let window = sheet.window, !window.isHidden,
                          let sceneSize = window.windowScene?.effectiveGeometry.systemFrame.size else { return false }
                    return abs(window.bounds.width - size.width) < 1
                        && abs(window.bounds.height - size.height) < 1
                        && abs(sceneSize.width - size.width) < 1
                        && abs(sceneSize.height - size.height) < 1
                        && size.width > 100 && size.height > 100
                }
                if !asNotes, let window = importSheet()?.window {
                    let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try snapshot.pngData()?.write(to: LabMetrics.directory.appendingPathComponent("confirmed-import.png"))
                }
                store.confirmFileImport()
                try await until("confirmed import completes and dismisses") {
                    store.confirmedFileImport == nil && importSheet() == nil
                }
                if !asNotes {
                    try check("workspace_external_transfer_preserves_bytes_and_cleans_staging",
                        store.confirmedFileImportTemporaryDirectories.isEmpty
                            && transferredDirectories.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }
                            && FileManager.default.fileExists(atPath: url.path))
                }
                let added = store.importedItems.filter { !previousIDs.contains($0.id) }
                guard added.count == 1, let imported = added.first,
                      let copiedURL = store.resolvedLibraryURL(for: imported),
                      try Data(contentsOf: copiedURL) == Data(contentsOf: url) else {
                    throw Failure("confirmed import did not preserve the material/note")
                }
                confirmedItems.append(imported)
            }
            let materials = Array(confirmedItems.prefix(1))
            let notes = Array(confirmedItems.suffix(1))
            try check("confirmed_import_review_copy_and_dismiss", confirmedItems.count == 2)
            guard let material = materials.first, let note = notes.first,
                  let persistedNote = store.resolvedLibraryURL(for: note) else { throw Failure("original import returned no material/note") }
            store.openCourseNote(note.id)
            store.paneState.showReader = true; store.paneState.showAgent = true; store.paneState.showNotes = true
            store.paneState.setDocumentPanes(reader: true, agent: true, notes: true)
            try await until("original editor ready") {
                guard !store.activeNoteIsLoading, store.activeNoteItemID == note.id,
                      let editor = await editor(documentID: store.activeNoteEditorDocumentID) else { return false }
                return (try? await editor.evaluateJavaScript("Boolean(document.querySelector('.ProseMirror'))") as? Bool) == true
            }
            let noteEditor = await editor(documentID: store.activeNoteEditorDocumentID)!
            try await until("note viewport extends under the native toolbar") {
                guard let window = noteEditor.window else { return false }
                return abs(noteEditor.convert(noteEditor.bounds, to: window).minY) < 1
                    && noteEditor.scrollView.contentInsetAdjustmentBehavior == .never
            }
            try await until("conversation viewport extends under the native toolbar") {
                guard let chat = conversation(), let window = chat.collection.window else { return false }
                return chat.collection.contentInsetAdjustmentBehavior == .never
                    && abs(chat.collection.adjustedContentInset.top - chat.collection.contentInset.top) < 1
                    && abs(chat.collection.convert(chat.collection.bounds, to: window).minY) < 1
                    && conversationReachesToolbar(chat)
                    && abs(chat.flow.topInset - chat.view.safeAreaInsets.top) < 1
                    && chat.collection.contentInset.top == 0
            }
            if #available(iOS 26.0, *) {
                try await until("pane edges do not add separate toolbar materials") {
                    guard let window = noteEditor.window, let chat = conversation(),
                          let reader = descendants(window).first(where: { $0.accessibilityIdentifier == "persistent-pane-reader" }),
                          let text = descendants(reader).compactMap({ $0 as? UITextView }).first else { return false }
                    // The shared pane mask owns the effect for all three viewports.
                    let scrolls: [UIScrollView] = [text, chat.collection, noteEditor.scrollView]
                    return scrolls.allSatisfy { $0.topEdgeEffect.isHidden }
                }
            }
            try await until("all three panes fade within the original toolbar") {
                guard let window = noteEditor.window else { return false }
                let panes = descendants(window).compactMap { $0 as? PersistentPaneHost.Container }
                    .filter { !$0.isHidden && $0.bounds.width > 0 }
                return panes.count == 3 && panes.allSatisfy { pane in
                    guard let fade = pane.layer.mask as? CAGradientLayer,
                          let end = fade.locations?.dropLast().last else { return false }
                    let fadeBottom = pane.convert(CGPoint(x: 0, y: CGFloat(end.doubleValue) * pane.bounds.height), to: window).y
                    return fade.frame == pane.bounds && abs(fadeBottom - window.safeAreaInsets.top) < 1
                }
            }
            try check("original_import_reader_and_editor", materials.count == 1 && notes.count == 1
                && noteEditor.bounds.width > 100 && noteEditor.bounds.height > 100)
            try await verifyToolbarAutoHide(in: noteEditor.window!, name: "native_toolbar_auto_hide_stable_reading")
            result["contextual_picker_layout"] = try await verifyContextualPickerAlignment(store, in: noteEditor.window!, noteEditor: noteEditor)
            try check("material_and_note_pickers_align", true)
            if scenario == "picker" {
                try write("diagnostic_passed")
                if CommandLine.arguments.contains("--exit-after-check") { exit(0) }
                return
            }
            store.noteEditorCommand = NoteEditorCommand(kind: .insertMarkdown, markdown: "\n\n" + noteMarker)
            try await until("editor command acknowledged") { store.noteEditorCommand == nil && store.noteText.contains(noteMarker) }
            let captured = await store.freshActiveNoteEditorSnapshot()
            await store.flushPendingNotePersistenceAsync(flushWorkspace: false)
            try check("original_editor_snapshot_and_note_write_gate", captured && (try String(contentsOf: persistedNote, encoding: .utf8)).contains(noteMarker))

            let fileCommand = store.ui("导出笔记为 PDF…", "Export Note as PDF…")
                .lowercased().replacingOccurrences(of: " ", with: "_")
            func waitForPDFPreview() async throws {
                // Intel's first accessibility snapshot can outlast the default
                // control wait. Let pagination reach readiness or report an error.
                try await until("note PDF preview completed", seconds: 360) {
                    let control = try await accessibilityElement("note-pdf-save", forInteraction: true)
                    if let failure = control?["render_error"] { throw Failure("note PDF: " + failure) }
                    return control?["enabled"] == "true" && control?["hittable"] == "true"
                }
            }
            func openPDFExport() async throws {
                try await activate("com.apple.menu.file")
                try await activate(fileCommand)
                try await waitForPDFPreview()
            }
            _ = try await onboardingUICommand("screenshot", id: "Note before PDF export")
            try await openPDFExport()
            _ = try await onboardingUICommand("screenshot", id: "Note PDF export")
            let pageCount = try await accessibilityElement("note-pdf-page-count")?["label"]
            try check("note_pdf_export_opens_in_app", store.notePDFExportRequest?.itemID == note.id
                      && pageCount == store.ui("1 页", "1 page"))
            do {
                let language = store.interfaceLanguage
                defer { store.setInterfaceLanguage(language) }
                store.setInterfaceLanguage(.chinese)
                try await until("Chinese labels appear in PDF export", seconds: 360) {
                    try await accessibilityElement("note-pdf-page-count")?["label"] == "1 页"
                }
                let defaultLayout = try await accessibilityElement("note-pdf-layout-summary")?["label"]
                let hiddenSizeControl = try await accessibilityElement("note-pdf-size") == nil
                try check("note_pdf_export_defaults_to_preview_without_settings",
                          hiddenSizeControl && defaultLayout == "A4 纵向 · 含页码")
                _ = try await onboardingUICommand("screenshot", id: "Note PDF export Chinese")
                try await activate("note-pdf-adjust-layout")
                try await waitForOnboardingControl("note-pdf-size")
                _ = try await onboardingUICommand("screenshot", id: "Note PDF export Style Chinese")
                _ = try await onboardingUICommand("press", id: "note-pdf-settings", value: "页面")
                try await waitForOnboardingControl("note-pdf-logo")
                _ = try await onboardingUICommand("screenshot", id: "Note PDF export Page Chinese")
                _ = try await onboardingUICommand("press", id: "note-pdf-settings", value: "样式")
                try await waitForOnboardingControl("note-pdf-size")
                let updatedPageCount = try await accessibilityElement("note-pdf-page-count")?["label"]
                try check("note_pdf_export_switches_settings_in_place",
                          store.notePDFExportRequest?.itemID == note.id && updatedPageCount == "1 页")
                let initialSize = try await accessibilityElement("note-pdf-size")?["value"]
                _ = try await onboardingUICommand("drag-slider", id: "note-pdf-size", value: "0.22,0.44")
                try await until("PDF preview completed after dragging the size slider", seconds: 360) {
                    let adjustedSize = try await accessibilityElement("note-pdf-size")?["value"]
                    let saveButton = try await accessibilityElement("note-pdf-save", forInteraction: true)
                    return initialSize != nil && adjustedSize != nil && adjustedSize != initialSize
                        && saveButton?["enabled"] == "true" && saveButton?["hittable"] == "true"
                }
                try check("note_pdf_export_updates_preview_after_size_adjustment", true)
                _ = try await onboardingUICommand("press", id: "note-pdf-settings", value: "页面")
                _ = try await onboardingUICommand("press", id: "note-pdf-orientation", value: "横向")
                try await activate("note-pdf-adjust-layout")
                try await waitForPDFPreview()
                let customLayout = try await accessibilityElement("note-pdf-layout-summary")?["label"]
                try check("note_pdf_export_keeps_direct_choice_after_collapsing", customLayout == "A4 横向 · 含页码")
                _ = try await onboardingUICommand("screenshot", id: "Note PDF export Landscape Chinese")
            }
            try await activate("note-pdf-cancel")
            try await until("note PDF export sheet closed") { store.notePDFExportRequest == nil }
            try check("note_pdf_export_keeps_note_selection", store.activeNoteItemID == note.id)

            try await openPDFExport()
            let exports = FileManager.default.temporaryDirectory
                .appendingPathComponent("weibei-pdf-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: exports) }
            try await activate("note-pdf-save")
            _ = try await onboardingUICommand("save-pdf", id: "note-pdf", value: exports.path)
            try await until("system PDF save finished in the selected folder") {
                let files = try FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
                guard let url = files.first(where: { $0.pathExtension == "pdf" }),
                      let savedDocument = PDFDocument(url: url) else { return false }
                let text = savedDocument.string?.precomposedStringWithCompatibilityMapping ?? ""
                return store.notePDFExportRequest == nil && savedDocument.pageCount == 1 && text.contains("编辑器输入")
            }
            try check("note_pdf_export_saves_preview_to_disk", store.activeNoteItemID == note.id)

            let pdfURL = inputs.appendingPathComponent("bounded-worker.pdf")
            try writeReadingCheckPDF(at: pdfURL)
            let extracted = await Task.detached { BoundedPDFTextExtractor.page(from: pdfURL, pageIndex: 0, maximumCharacters: 1000)?.text }.value
            try check("signed_bounded_pdf_worker", extracted?.contains("WB452 PDF text worker") == true)

            let attachmentDirectory = store.currentAttachmentDirectory!
            try FileManager.default.createDirectory(at: attachmentDirectory, withIntermediateDirectories: true)
            let imageURL = attachmentDirectory.appendingPathComponent("candidate-image.png")
            guard let image = LabFixture.landscapePNG else { throw Failure("candidate attachment fixture is invalid") }
            try image.write(to: imageURL, options: .atomic)
            try await verifyConnectionOnboarding(store, endpoint: endpoint)
            try check("chat_inline_connection_cancel_retry_models_and_draft", true)
            let activeConnection = store.activeAgentProfileID
            try check("active_connection_profile_matches_configuration", store.agentCredentialProfiles.contains {
                $0.id == activeConnection && $0.provider == .custom && $0.authMethod == .apiKey
                    && $0.baseURL == endpoint && $0.modelName == "catalyst-local-check"
            })
            _ = try store.createAgentConnection(provider: .openaiCodex, authMethod: .subscription, baseURL: "")
            store.selectAgentCredentialProfile(activeConnection)
            try check("connection_profile_switch_back", store.activeAgentProfileID == activeConnection
                && store.agentProviderID == .custom && store.agentAuthMethod == .apiKey
                && store.agentBaseURL == endpoint && store.modelName == "catalyst-local-check")
            result["workspace_before_full_screen"] = CatalystDesktopWindow.shared.fullScreenWindowDiagnosticsForCheck()
            guard let workspaceScene = conversation()?.view.window?.windowScene else {
                throw Failure("workspace full-screen check unavailable")
            }
            try await enterWorkspaceFullScreen(workspaceScene)
            let scenesBeforeSettings = Set(UIApplication.shared.connectedScenes.map { $0.session.persistentIdentifier })
            guard let window = conversation()?.view.window else {
                throw Failure("workspace window disappeared before opening settings")
            }
            let windowBoundsBeforeSettings = window.bounds
            try await until("full-screen workspace controls are attached") {
                workspaceScene.titlebar?.toolbar?.items.isEmpty == true && fullScreenToolbarHover(in: window) != nil
            }
            try await verifyToolbarAutoHide(in: window, name: "native_toolbar_full_screen_auto_hide_stable_reading")
            guard let hover = fullScreenToolbarHover(in: window) else {
                throw Failure("full-screen settings target unavailable")
            }
            let frame = hover.convert(hover.bounds, to: window)
            let pdf = try await importHoverMaterial(pdfURL, into: store)
            result["single_reader_full_screen_hover"] = try await verifySingleReaderHover(
                store, in: window, pdf: pdf, originalMaterial: material
            )
            let buttonInset = CGFloat(TopBarLeadingInset.value(isFullScreen: true))
                + WeiBeiTopBarButton.width * store.interfaceTextScale.multiplier / 2
            let settingsPoint = CGPoint(x: frame.maxX - buttonInset, y: frame.midY)
            try await sendWorkspacePointer(to: settingsPoint)
            try await until("full-screen settings hover reveals the controls") { hover.toolbarVisible == true }
            try await sendWorkspacePointer(to: settingsPoint, click: true)
            try await until("connection cards inside the original workspace") {
                store.settingsPresented && descendants(window).contains { $0.accessibilityIdentifier == "settings-panel-viewport" }
                    && !AgentAccountService.shared.isRefreshingModels
                    && AgentAccountService.shared.hasLoadedModels(provider: .custom)
                    && AgentAccountService.shared.liveModelIDs.contains("catalyst-local-check")
            }
            guard let panel = descendants(window).first(where: {
                $0.accessibilityIdentifier == "settings-panel-viewport"
            }) else { throw Failure("settings panel is not mounted in the workspace") }
            try check("native_toolbar_full_screen_settings_pointer_open", true)
            result["settings_full_screen_pointer_observed"] = store.settingsPresented
            let panelFrame = panel.convert(panel.bounds, to: window)
            let state = CatalystDesktopWindow.shared.fullScreenWindowStateForCheck()
            result["settings_full_screen"] = state
            result["settings_panel_frame"] = String(describing: panelFrame)
            result["settings_native_windows"] = CatalystDesktopWindow.shared.fullScreenWindowDiagnosticsForCheck()
            try check("settings_panel_stays_in_original_full_screen_window",
                panel.window === window && panel.window?.windowScene === workspaceScene
                    && Set(UIApplication.shared.connectedScenes.map { $0.session.persistentIdentifier }) == scenesBeforeSettings
                    && window.bounds == windowBoundsBeforeSettings
                    && panelFrame.width > 0 && panelFrame.height > 0 && window.bounds.contains(panelFrame)
                    && state["workspace_full_screen"] == true && state["workspace_on_active_space"] == true)
            let settingsSnapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try settingsSnapshot.pngData()?.write(to: LabMetrics.directory.appendingPathComponent("connection-cards.png"))
            try check("connection_cards_settings_and_authenticated_models", true)
            store.settingsPresented = false
            try await until("settings panel closes without replacing the workspace") {
                !descendants(window).contains { $0.accessibilityIdentifier == "settings-panel-viewport" }
                    && window.windowScene === workspaceScene
            }
            _ = CatalystDesktopWindow.shared.setWorkspaceFullScreenForCheck(false)
            try await until("workspace finishes returning to window mode") {
                let state = CatalystDesktopWindow.shared.fullScreenWindowStateForCheck()
                result["workspace_full_screen_transition"] = state
                return !workspaceScene.isFullScreen && state["workspace_exited_full_screen"] == true
            }
            store.select(itemID: material.id)
            try await until("original composer mounted") {
                AgentProviderReadiness.isConfigured(for: store)
                    && conversation()?.view.window.map { window in
                        descendants(window).contains { $0 is AgentComposerTextEditor.ComposerTextView && $0.bounds.height > 0 }
                    } == true
            }
            var composer = descendants(conversation()!.view.window!).compactMap { $0 as? AgentComposerTextEditor.ComposerTextView }.first!
            composer.text = "读取这份候选资料，解释阅读位置。WB452_ITEM=\(material.id) WB452_IMAGE=\(imageURL.absoluteString)"
            composer.delegate?.textViewDidChange?(composer)
            try await until("local composer draft published") { store.pendingComposerDraft == composer.text }
            let question = composer.text!
            // A fast send can publish the draft and its clearing before SwiftUI draws another frame.
            store.agentDraft = question; store.agentDraft = ""
            try await until("composer receives same-frame clearing") { composer.text.isEmpty }
            composer.text = question
            composer.delegate?.textViewDidChange?(composer)
            try await until("next local draft published") { store.pendingComposerDraft == question }
            var answerControl = URLRequest(url: URL(string: endpoint + "/hold-answer")!)
            answerControl.setValue("Bearer catalyst-test-only", forHTTPHeaderField: "Authorization")
            let (_, held) = try await URLSession.shared.data(for: answerControl)
            guard (held as? HTTPURLResponse)?.statusCode == 204 else { throw Failure("test answer hold failed") }
            try check("composer_prediction_enabled_by_default", store.composerPredictionsEnabled)
            _ = composer.delegate?.textView?(composer, shouldChangeTextIn: NSRange(location: composer.text.utf16.count, length: 0), replacementText: "\n")
            let originalMotion = store.motionPreference
            do {
                defer { store.motionPreference = originalMotion }
                for preference in [originalMotion, .reduce, .full] {
                    store.motionPreference = preference
                    let reduced = preference.resolvesReduceMotion(systemReduceMotion: UIAccessibility.isReduceMotionEnabled)
                    try await until("waiting status mounted in \(preference.rawValue) motion") {
                        guard let view = conversation()?.view else { return false }
                        return waitingStatus(in: view) != nil
                            && descendants(view).contains { $0 is AgentThinkingOrbitNSView } == !reduced
                    }
                    try await until("waiting status fits its row", seconds: 1.5) {
                        guard let view = conversation()?.view, let indicator = waitingStatus(in: view) else { return false }
                        let frame = indicator.convert(indicator.bounds, to: indicator.window)
                        guard frame.width > 0, frame.height > 0 else { return false }
                        var clippingBounds: [String] = []
                        defer { result["waiting_status_layout"] = ["status": String(describing: frame), "clipping_bounds": clippingBounds] }
                        var parent = indicator.superview
                        while let view = parent {
                            if view.clipsToBounds {
                                let bounds = view.convert(view.bounds, to: view.window)
                                clippingBounds.append(String(describing: bounds))
                                if frame.minY < bounds.minY - 1 || frame.maxY > bounds.maxY + 1 { return false }
                            }
                            parent = view.superview
                        }
                        return true
                    }
                }
            }
            try check("waiting_status_not_clipped", true)
            answerControl.url = URL(string: endpoint + "/continue-answer")!
            let (_, response) = try await URLSession.shared.data(for: answerControl)
            guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw Failure("test answer release failed") }
            try await until("real HTTP stream began") {
                store.isAgentRunningInActiveChat && store.agentStreaming.displayingChatID == store.activeStudySessionID
                    && store.agentStreaming.text.count > 80
            }
            try await until("UIKit received real message") { conversation()?.messages.last?.original?.role == .assistant && conversation()?.messages.last?.blocks.isEmpty == false }
            let controller = conversation()!
            try check("return_clears_original_composer", composer.text.isEmpty)
            try check("status_disappears_at_first_text", waitingStatus(in: controller.view) == nil)
            let originalFirstBlock = controller.messages.last!.blocks.first!
            try await until("real HTTP stream completed", seconds: 60) { !store.isAgentRunningInActiveChat && store.messages.last?.text.contains(finalMarker) == true }
            try await until("UIKit final tail") { controller.messages.last?.markdown.contains(finalMarker) == true }
            let reply = store.messages.last!
            try check("original_http_agent_tools_and_uikit_stream", reply.completionState == .completed && !reply.sources.isEmpty
                && controller.messages.last!.blocks.first === originalFirstBlock)
            let followUp = "能按刚才那份资料再举个例子吗？我想看一下如果读到一半换去另一份资料，再回来时页面会停在哪儿，还有之前选中的那段文字会不会保留。"
            try await until("predicted follow-up arrives") {
                store.composerSuggestion(in: store.activeStudySessionID)?.text == followUp
            }
            try await waitForOnboardingControl("agent-composer-suggestion")
            try await until("mounted composer registers the native Tab command") {
                guard let mounted = descendants(window).compactMap({ $0 as? AgentComposerTextEditor.ComposerTextView })
                    .first(where: {
                        $0.window === window && !$0.isHidden && $0.text.isEmpty
                            && $0.keyCommands?.contains { $0.input == "\t" } == true
                    }) else {
                    return false
                }
                composer = mounted
                return true
            }
            let predictionSnapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            guard let predictionImage = predictionSnapshot.pngData() else {
                throw Failure("prediction screenshot could not be rendered")
            }
            try predictionImage.write(to: LabMetrics.directory.appendingPathComponent("composer-prediction.png"))
            let messageIDs = store.messages.map(\.id)
            guard composer.isFirstResponder || composer.becomeFirstResponder() else {
                throw Failure("could not focus the composer to accept the prediction")
            }
            _ = try await onboardingUICommand("type-tab", id: "agent-composer-compact")
            try await until("Tab turns the suggestion into an editable draft") {
                composer.text == followUp && composer.selectedRange.location == followUp.utf16.count
                    && store.composerDraft(for: store.activeStudySessionID) == followUp
            }
            try check("composer_prediction_fills_draft_without_sending", store.messages.map(\.id) == messageIDs
                && !store.isAgentRunningInActiveChat && store.composerSuggestion(in: store.activeStudySessionID) == nil)
            store.composerPredictionsEnabled = false
            if let id = store.activeStudySessionID { store.replaceComposerDraft("", for: id) }
            result["first_round_message_count"] = store.messages.count
            result["parse_count"] = controller.store.parseCount
            try await verifyCitationPresentation(appearance: store.appearanceMode)
            try check("native_citation_typography_and_hover_title", true)
            try check("original_source_navigation", store.openAgentReplySource(reply.sources[0]) && store.selectedItemID == material.id)
            if let imageBlock = controller.messages.last?.blocks.firstIndex(where: { $0.imageSources.contains(imageURL.absoluteString) }) {
                controller.collection.scrollToItem(at: IndexPath(item: imageBlock + 1, section: controller.messages.count - 1), at: .centeredVertically, animated: false)
                controller.collection.layoutIfNeeded()
            }
            try await until("original local image decoded") { controller.store.images.image(for: imageURL.absoluteString) != nil }
            try check("original_attachment_loader", controller.store.images.image(for: imageURL.absoluteString) != nil)
            try await until("image visible in its actual cell") {
                guard let body = controller.collection.visibleCells.compactMap({ ($0 as? MessageCell)?.body })
                    .first(where: { $0.record?.imageSources.contains(imageURL.absoluteString) == true }) else { return false }
                return descendants(body).compactMap { $0 as? UIImageView }.contains {
                    $0.image != nil && $0.window != nil && !$0.isHidden && $0.bounds.width > 100 && $0.bounds.height > 50
                }
            }
            try check("image_mounted_in_visible_message", true)
            store.openCourseNote(note.id)
            try await until("original note selection completed") {
                store.activeNoteItemID == note.id && !store.activeNoteIsLoading && store.noteText.contains(noteMarker)
            }
            store.applyLastAgentAnswerToNote()
            try await until("original answer saved into note") { store.noteEditorCommand == nil && store.noteText.contains(finalMarker) }
            _ = await store.freshActiveNoteEditorSnapshot()
            await store.flushPendingNotePersistenceAsync(flushWorkspace: false)
            try check("original_answer_to_note", (try String(contentsOf: persistedNote, encoding: .utf8)).contains(finalMarker))

            result["floating_rich_answer"] = try await verifySelectionChat(store, material: material, mainComposer: composer, mainConversation: controller)
            try check("selection_chat_composers_and_citation", true)
            try check("floating_11pt_math_diagram_and_layout", true)

            store.agentDraft = "WB452_STOP：持续输出，检查停止时保留已收到正文。"
            store.pendingComposerDraft = store.agentDraft
            store.submitAgentDraft()
            try await until("stoppable stream") {
                store.isAgentRunningInActiveChat && store.agentStreaming.displayingMessageID != nil
                    && store.agentStreaming.displayingMessageID != reply.id
                    && store.agentStreaming.displayingChatID == store.activeStudySessionID
                    && store.agentStreaming.text.count > 180
            }
            let received = store.agentStreaming.text
            store.cancelAgentRequest(restoreDraft: false)
            await store.waitForAgentRequestsToStop()
            try await until("stopped message displayed") { !store.isAgentRunningInActiveChat && controller.messages.last?.state == .stopped }
            try check("stop_preserves_received_text", store.messages.last?.completionState == .interrupted
                && store.messages.last?.text.hasPrefix(received) == true && controller.messages.last?.markdown.hasPrefix(received) == true)
            try await verifyDividerLanguage(controller, workspace: store)
            try check("divider_interface_language_updates", true)
            try await verifyDividerResize(controller)
            try check("divider_batches_widths_and_reflows_during_drag", true)
            try await verifyConversationAppearance(controller, workspace: store)
            try check("conversation_appearance_and_scale_after_resize", true)
            result["workspace_history"] = try await measureWorkspaceHistory(store)
            try check("history_and_long_answer_through_original_messages", true)
            guard await store.flushPendingWorkspaceSaveAsync() else { throw Failure("workspace save failed") }
            result["note_path"] = persistedNote.path
            result["resident_memory_bytes"] = LabMetrics.residentMemory()
            try write("awaiting_reopen")
            if CommandLine.arguments.contains("--exit-after-check") { exit(0) }
        } catch {
            result["failure"] = error.localizedDescription
            result["onboarding_ui_state"] = lastOnboardingUIElement
            result["library_state"] = [
                "root": store.courseLibraryRootURL?.absoluteString ?? "nil",
                "needs_initial_setup": String(store.needsInitialLibrarySetup),
                "busy": String(store.libraryLocationBusy),
                "notice": String(describing: store.importantOperationNotice),
                "error": store.importantOperationError ?? "nil",
                "placement_confirmed": String(UserDefaults.standard.bool(forKey: "weibei.libraryPlacementConfirmed"))
            ]
            result["connection_state"] = [
                "provider": store.agentProviderID.rawValue,
                "auth_method": store.agentAuthMethod.rawValue,
                "configured": String(AgentProviderReadiness.isConfigured(for: store)),
                "ready_to_chat": String(AgentProviderReadiness.isReadyToChat(for: store)),
                "model_list_failure": String(describing: AgentAccountService.shared.modelListFailure),
                "live_models": AgentAccountService.shared.liveModelIDs.joined(separator: ","),
                "is_refreshing": String(AgentAccountService.shared.isRefreshingModels)
            ]
            result["connection_setup_finish"] = AgentConnectionSetupView.checkLastFinishState ?? ["phase": "action_not_received"]
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            let sheetProbes = CatalystIndependentSheetSizingProbe.Probe.checkInstances.allObjects
            let sheetProbeStates: [[String: String]] = sheetProbes.map { probe in
                let window = probe.window
                let scene = window?.windowScene
                let root = window?.rootViewController
                let rootView = root?.viewIfLoaded
                let presentation = root?.presentationController
                var state: [String: String] = [:]
                state["frame"] = String(describing: probe.frame)
                state["hidden"] = String(probe.isHidden)
                state["content_size"] = String(describing: probe.contentSize)
                state["window_bounds"] = String(describing: window?.bounds)
                state["window_hidden"] = String(describing: window?.isHidden)
                state["root_controller"] = root.map { String(reflecting: type(of: $0)) } ?? "nil"
                state["root_preferred_size"] = String(describing: root?.preferredContentSize)
                state["root_contains_probe"] = String(rootView.map { probe.isDescendant(of: $0) } ?? false)
                state["root_view_window_matches"] = String(window != nil && rootView?.window === window)
                state["presented_root_matches"] = String(root != nil && presentation?.presentedViewController === root)
                state["root_has_presented_child"] = String(root?.presentedViewController != nil)
                state["presentation_controller"] = presentation.map { String(reflecting: type(of: $0)) } ?? "nil"
                state["rooted_window_count"] = String(scene?.windows.filter { $0.rootViewController != nil }.count ?? 0)
                state["scene_minimum_size"] = String(describing: scene?.sizeRestrictions?.minimumSize)
                state["scene_maximum_size"] = String(describing: scene?.sizeRestrictions?.maximumSize)
                state["geometry_request"] = probe.checkGeometryRequest ?? ""
                state["geometry_error"] = probe.checkGeometryError ?? ""
                state["scene_frame"] = String(describing: scene?.effectiveGeometry.systemFrame)
                state["scene_connected"] = String(scene.map { UIApplication.shared.connectedScenes.contains($0) } ?? false)
                return state
            }
            result["file_drop_state"] = fileDropDiagnostics
            result["contextual_picker_layout"] = contextualPickerDiagnostics
            result["confirmed_import_state"] = [
                "stage": store.confirmedFileImport.map { String(describing: $0.stage) } ?? "dismissed",
                "destination_error": store.confirmedFileImport?.destinationError ?? "",
                "candidate_count": store.confirmedFileImport?.candidates.count ?? 0,
                "sheet_probes": sheetProbeStates
            ]
            result["failure_state"] = [
                "exit_after_check_requested": CommandLine.arguments.contains("--exit-after-check"),
                "application_state": UIApplication.shared.applicationState.rawValue,
                "settings_presented": store.settingsPresented,
                "scene_states": UIApplication.shared.connectedScenes.map { $0.activationState.rawValue },
                "window_scenes": UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map { scene in
                    ["id": scene.session.persistentIdentifier,
                     "activation_state": String(scene.activationState.rawValue),
                     "full_screen": String(scene.isFullScreen),
                     "allows_full_screen": String(describing: scene.sizeRestrictions?.allowsFullScreen),
                     "toolbar": scene.titlebar?.toolbar.map { String(describing: $0.identifier) } ?? "",
                     "toolbar_identity": scene.titlebar?.toolbar.map { String(describing: ObjectIdentifier($0)) } ?? ""]
                },
                "motion_preference": store.motionPreference.rawValue,
                "system_reduce_motion": UIAccessibility.isReduceMotionEnabled,
                "agent_running": store.isAgentRunningInActiveChat,
                "stream_text_count": store.agentStreaming.text.count,
                "messages": store.messages.map { ["role": $0.role.rawValue, "state": $0.completionState.rawValue, "text_count": String($0.text.count)] },
                "views": windows.flatMap(descendants).map { view in
                    var state = ["type": String(reflecting: type(of: view)), "frame": String(describing: view.frame), "hidden": String(view.isHidden),
                                 "frame_in_window": String(describing: view.convert(view.bounds, to: view.window)),
                                 "clips": String(view.clipsToBounds), "interactive": String(view.isUserInteractionEnabled)]
                    if #available(iOS 26.0, *), let scroll = view as? UIScrollView {
                        state["top_edge_hidden"] = String(scroll.topEdgeEffect.isHidden)
                    }
                    if let hover = view as? HoverPassThroughRegion.Probe {
                        state["hover_target"] = hover.accessibilityIdentifier
                        state["pointer_inside"] = String(hover.inside)
                        state["toolbar_visible"] = hover.toolbarVisible.map { String($0) }
                    }
                    return state
                }
            ]
            result["failure_native_windows"] = CatalystDesktopWindow.shared.fullScreenWindowDiagnosticsForCheck()
            if let controller = conversation() {
                let collection = controller.collection
                result["conversation_state"] = [
                    "messages": controller.messages.map { message in
                        ["id": message.id, "state": message.original?.completionState.rawValue ?? "",
                         "blocks": String(message.blocks.count), "auxiliary_height": String(describing: message.auxiliaryHeight)]
                    },
                    "section_items": (0..<collection.numberOfSections).map { collection.numberOfItems(inSection: $0) },
                    "visible_items": collection.indexPathsForVisibleItems.map { [$0.section, $0.item] },
                    "bounds": String(describing: collection.bounds),
                    "content_size": String(describing: collection.contentSize),
                    "follows_latest": controller.followsLatest
                ]
            }
            if let window = sheetProbes.first(where: { $0.window?.isHidden == false })?.window
                ?? conversation()?.view.window ?? windows.first {
                let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try? snapshot.pngData()?.write(to: root.appendingPathComponent("business-failure.png"))
            }
            try? write("failed")
            store.showImportantOperationError("候选业务检查失败：\(error.localizedDescription)")
            if CommandLine.arguments.contains("--exit-after-check") { exit(1) }
        }
    }

    private static func writeReadingCheckPDF(at url: URL) throws {
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 500)).writePDF(to: url) { context in
            context.beginPage()
            NSString(string: "WB452 PDF text worker").draw(at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
    }

    private static func importHoverMaterial(_ url: URL, into store: WorkspaceStore) async throws -> StudyItem {
        let imported: [StudyItem] = await withCheckedContinuation { continuation in
            store.importFiles([url], selectsFirstImportedItem: false) { continuation.resume(returning: $0) }
        }
        guard let item = imported.first else { throw Failure("reading material import failed: " + url.lastPathComponent) }
        return item
    }

    private static func fullScreenToolbarHover(in window: UIWindow) -> HoverPassThroughRegion.Probe? {
        descendants(window).compactMap { $0 as? HoverPassThroughRegion.Probe }
            .first { $0.accessibilityIdentifier == "fullscreen-toolbar-hover" && !$0.bounds.isEmpty }
    }

    private static func verifySingleReaderHover(
        _ store: WorkspaceStore, in window: UIWindow,
        pdf: StudyItem, originalMaterial: StudyItem
    ) async throws -> [String: Any] {
        let originalPanes = (reader: store.showReader, agent: store.showAgent, notes: store.showNotes)
        let originalFocus = store.focusedPane
        let originalPicker = store.materialPickerPresented
        defer {
            store.closeReaderTab(pdf.id)
            store.selectReaderTab(originalMaterial.id)
            store.paneState.setDocumentPanes(reader: originalPanes.reader, agent: originalPanes.agent, notes: originalPanes.notes)
            store.focus(originalFocus)
            store.materialPickerPresented = originalPicker
        }
        store.openContextualItem(originalMaterial.id, kind: .material)
        store.openContextualItem(pdf.id, kind: .material)
        store.paneState.setDocumentPanes(reader: true, agent: false, notes: false)
        try await until("full-width PDF with its paper tabs") {
            guard let split = descendants(window).compactMap({ $0 as? StableDocumentSplitView }).first,
                  let reader = split.roleHosts[.reader] else { return false }
            return reader.bounds.width >= split.bounds.width - 1 && store.readerTabMaterials.count >= 2
                && descendants(reader).compactMap { $0 as? PDFView }.contains { $0.currentPage != nil }
        }
        let toolbar = fullScreenToolbarHover(in: window)
        if window.windowScene?.isFullScreen == true && toolbar == nil { throw Failure("full-screen toolbar is missing above the PDF") }
        let bottom = toolbar.map { $0.convert($0.bounds, to: window).maxY } ?? window.safeAreaInsets.top
        return try await verifyReaderToolbarHover(store, in: window, toolbarBottom: bottom, workspaceBar: toolbar, hasPaperTabs: true)
    }

    private static func verifyReaderToolbarHover(
        _ store: WorkspaceStore, in window: UIWindow, toolbarBottom: CGFloat,
        workspaceBar: HoverPassThroughRegion.Probe? = nil, hasPaperTabs: Bool = false
    ) async throws -> [String: Any] {
        guard let probe = descendants(window).compactMap({ $0 as? HoverPassThroughRegion.Probe })
            .first(where: { $0.accessibilityIdentifier == "READ-title-hover" && !$0.bounds.isEmpty }) else {
            throw Failure("READ hover target is missing")
        }
        let frame = probe.convert(probe.bounds, to: window)
        let gap = frame.minY - toolbarBottom
        let pixel = 1 / window.traitCollection.displayScale
        let expectedGap = CatalystReaderToolbarPlacement.minimumGap + (hasPaperTabs ? 0 : ReaderMaterialTabs.titleOnlyTopInset)
        guard abs(gap - expectedGap) <= pixel else {
            throw Failure("READ gap is \(gap), expected \(expectedGap): \(frame), bottom \(toolbarBottom)")
        }

        let action = "contextual-material-list-button"
        var evidence: [String: Any] = ["read_frame": String(describing: frame), "workspace_bottom_pt": Double(toolbarBottom), "gap_pt": Double(gap)]
        let readPoint = CGPoint(x: frame.midX, y: frame.midY)
        try await sendWorkspacePointer(to: readPoint)
        try await until("the system pointer reveals READ at \(frame)") { probe.toolbarVisible == true }
        try await until("the visible READ exposes its material button") {
            try await accessibilityElement(action)?["enabled"] == "true"
        }
        guard probe.toolbarVisible == true else { throw Failure("READ closed under a stationary pointer") }
        if let workspaceBar {
            guard workspaceBar.toolbarVisible == false else { throw Failure("the workspace toolbar intercepted the PDF toolbar") }
            _ = try await onboardingUICommand("screenshot", id: "Full-screen PDF reading toolbar")
            let bar = workspaceBar.convert(workspaceBar.bounds, to: window)
            try await sendWorkspacePointer(to: CGPoint(x: bar.midX, y: bar.midY))
            do {
                try await until("moving to the workspace buttons releases READ") {
                    guard fullScreenToolbarHover(in: window)?.toolbarVisible == true, probe.toolbarVisible == false else { return false }
                    return try await accessibilityElement(action, forInteraction: true)?["hittable"] != "true"
                }
            } catch {
                _ = try? await onboardingUICommand("screenshot", id: "Full-screen toolbar handoff failure")
                let current = fullScreenToolbarHover(in: window)
                throw Failure("\(error.localizedDescription); workspace inside=\(current?.inside == true) visible=\(current?.toolbarVisible == true), READ inside=\(probe.inside) visible=\(probe.toolbarVisible == true)")
            }
            _ = try await onboardingUICommand("screenshot", id: "Full-screen workspace toolbar")
        } else {
            let name = window.windowScene?.isFullScreen == true ? "Full-screen split reading toolbar" : "Windowed reading toolbar"
            _ = try await onboardingUICommand("screenshot", id: name)
            try await sendWorkspacePointer(to: CGPoint(x: frame.midX, y: toolbarBottom + gap / 2))
            try await until("READ closes in the gap between toolbars") {
                guard !probe.inside, probe.toolbarVisible == false else { return false }
                return try await accessibilityElement(action, forInteraction: true)?["hittable"] != "true"
            }
        }
        guard hasPaperTabs else { return evidence }
        try await sendWorkspacePointer(to: readPoint)
        try await until("returning to READ restores its buttons") {
            probe.toolbarVisible == true && workspaceBar?.toolbarVisible != true
        }
        let click = try await onboardingUICommand("click-control-center", id: action)
        guard let x = click["window_x"] as? Double, let y = click["window_y"] as? Double else { throw Failure("READ click location unavailable") }
        let point = CGPoint(x: x, y: y)
        do {
            try await until("the first READ click opens the material picker") { store.materialPickerPresented }
        } catch {
            _ = try? await onboardingUICommand("screenshot", id: "READ click failure")
            var target = window.hitTest(point, with: nil)
            var hierarchy: [String] = []
            while let view = target { hierarchy.append(String(describing: type(of: view))); target = view.superview }
            let received = CatalystDesktopWindow.shared.toolbarClickReceiptForCheck()
            throw Failure("\(error.localizedDescription); click=\(click) window=\(received) hit=\(hierarchy) READ visible=\(probe.toolbarVisible == true)")
        }
        evidence["first_click_opened_material_picker"] = true
        evidence["click_point"] = String(describing: point)
        evidence["accessibility_hittable_at_click"] = click["accessibility_hittable"]
        evidence["window_received_click"] = CatalystDesktopWindow.shared.toolbarClickReceiptForCheck()
        let name = workspaceBar == nil ? "Windowed material picker after first READ click" : "Material picker after first READ click"
        _ = try await onboardingUICommand("screenshot", id: name)
        store.materialPickerPresented = false
        try await sendWorkspacePointer(to: CGPoint(x: frame.midX, y: toolbarBottom + gap / 2))
        try await sendWorkspacePointer(to: readPoint)
        let colors = "reader-document-colors-button"
        try await until("returning to the PDF exposes the color button") {
            try await accessibilityElement(colors)?["enabled"] == "true"
        }
        let originalColors = store.adaptImportedDocumentColors
        defer {
            if store.adaptImportedDocumentColors != originalColors { store.toggleImportedDocumentColorAdaptation() }
        }
        _ = try await onboardingUICommand("click-control-center", id: colors)
        try await until("the first color button click changes document colors") {
            store.adaptImportedDocumentColors != originalColors
        }
        evidence["first_click_changed_document_colors"] = true
        return evidence
    }

    private static func sendWorkspacePointer(to point: CGPoint, click: Bool = false) async throws {
        let coordinates = [point.x, point.y].map { String(Double($0)) }.joined(separator: ",")
        _ = try await onboardingUICommand(click ? "click-window-point" : "hover-window-point", id: "SceneWindow", value: coordinates)
    }

    private static func verifyContextualPickerAlignment(_ store: WorkspaceStore, in window: UIWindow, noteEditor: WKWebView) async throws -> [String: Any] {
        let materialID = store.selectedMaterialItem?.id
        let noteID = store.activeNoteItemID
        store.showContextualBrowser(.material)
        store.showContextualBrowser(.note)
        defer { store.materialPickerPresented = false; store.notePickerPresented = false }
        var frames: [CGRect] = []
        func searchFields() -> [UITextField] {
            descendants(window).compactMap { $0 as? UITextField }.filter {
                $0.accessibilityLabel == store.ui("搜索名称、文件名或标签", "Search titles, filenames or tags")
                    && isVisible($0, in: window)
            }.sorted { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX }
        }
        func layoutState() -> [String: Any] {
            let fields: [[String: String]] = searchFields().map { field in
                ["window_frame": String(describing: field.convert(field.bounds, to: window)),
                 "bounds": String(describing: field.bounds),
                 "intrinsic_size": String(describing: field.intrinsicContentSize),
                 "font": String(describing: field.font),
                 "first_responder": String(field.isFirstResponder),
                 "parent_frame": String(describing: field.superview.map { $0.convert($0.bounds, to: window) }),
                 "parent_identifier": field.superview?.accessibilityIdentifier ?? ""]
            }
            let hosts: [[String: String]] = descendants(window)
                .compactMap { $0 as? PersistentPaneHost.Container }.filter { isVisible($0, in: window) }
                .flatMap { descendants($0).compactMap { $0 as? CatalystHostingView } }.map { host in
                    let frame = host.convert(host.bounds, to: window)
                    return ["controller": String(describing: ObjectIdentifier(host.controller)),
                            "window_frame": String(describing: frame),
                            "safe_area": String(describing: host.controller.view.safeAreaInsets),
                            "expected_top": String(describing: max(0, window.safeAreaInsets.top - frame.minY))]
                }
            return ["fields": fields, "hosts": hosts,
                    "window_bounds": String(describing: window.bounds),
                    "window_safe_area": String(describing: window.safeAreaInsets)]
        }
        try await until("both picker search fields align below the toolbar") {
            window.layoutIfNeeded()
            let fields = descendants(window).compactMap { $0 as? UITextField }.filter {
                $0.accessibilityLabel == store.ui("搜索名称、文件名或标签", "Search titles, filenames or tags")
                    && isVisible($0, in: window)
            }
            frames = fields.map { $0.convert($0.bounds, to: window) }.sorted { $0.minX < $1.minX }
            return frames.count == 2 && abs(frames[0].minY - frames[1].minY) < 1
                && frames.allSatisfy { $0.width <= 320 && $0.height <= 30 && $0.minY >= window.safeAreaInsets.top }
        }
        let framesBeforeSettings = frames
        contextualPickerDiagnostics["before_settings"] = layoutState()
        let paneHosts = descendants(window).compactMap { $0 as? PersistentPaneHost.Container }
            .filter { isVisible($0, in: window) }
        let hostingControllers = paneHosts.flatMap { descendants($0).compactMap { $0 as? CatalystHostingView } }
        let hostIDs = hostingControllers.map { ObjectIdentifier($0.controller) }
        func paneSafeAreasMatchWindow() -> Bool {
            !hostingControllers.isEmpty && hostingControllers.allSatisfy { host in
                let frame = host.convert(host.bounds, to: window)
                let expectedTop = max(0, window.safeAreaInsets.top - frame.minY)
                return abs(host.controller.view.safeAreaInsets.top - expectedTop) < 1
            }
        }
        guard paneSafeAreasMatchWindow() else {
            throw Failure("picker pane lost the native title-bar safe area before opening settings")
        }
        // Exercise the real asynchronous focus transition before settings can
        // dismiss it. The original geometry baseline must survive both states.
        try await until("note picker search focus preserves field geometry") {
            window.layoutIfNeeded()
            let focusedFields = searchFields()
            let focusedFrames = focusedFields.map { $0.convert($0.bounds, to: window) }
            contextualPickerDiagnostics["focused_before_settings"] = layoutState()
            return focusedFields.last?.isFirstResponder == true
                && focusedFrames.count == framesBeforeSettings.count
                && zip(focusedFrames, framesBeforeSettings).allSatisfy {
                    abs($0.minY - $1.minY) < 1 && abs($0.height - $1.height) < 1
                }
        }
        // The real Focus Notes command must keep typing in the visible picker.
        store.focus(.notes)
        let pickerFocusRequest = store.focusRequest
        try await until("notes pane focus request reaches the editor host") {
            guard let coordinator = noteEditor.navigationDelegate as? RichMarkdownEditorView.Coordinator else { return false }
            return coordinator.isReady && coordinator.focusRequest == pickerFocusRequest
        }
        try await until("notes pane focus keeps the visible picker search active") {
            // Observe after the same web view has processed prior JS commands.
            guard let documentFocused = try await noteEditor.evaluateJavaScript("document.hasFocus()") as? Bool else { return false }
            contextualPickerDiagnostics["after_pane_focus_request"] = layoutState()
            contextualPickerDiagnostics["hidden_editor_has_focus"] = documentFocused
            return !documentFocused && searchFields().last?.isFirstResponder == true
        }
        store.settingsPresented = true
        defer { store.settingsPresented = false }
        try await until("settings mounted over the pickers") {
            descendants(window).contains { $0.accessibilityIdentifier == "settings-panel-viewport" }
        }
        contextualPickerDiagnostics["settings_mounted"] = layoutState()
        store.settingsPresented = false
        try await until("settings closes without moving the picker content") {
            let settingsClosed = !descendants(window).contains(where: { $0.accessibilityIdentifier == "settings-panel-viewport" })
            contextualPickerDiagnostics["after_settings"] = layoutState()
            contextualPickerDiagnostics["settings_closed"] = settingsClosed
            guard settingsClosed else { return false }
            if contextualPickerDiagnostics["first_after_settings"] == nil {
                contextualPickerDiagnostics["first_after_settings"] = contextualPickerDiagnostics["after_settings"]
            }
            let currentFields = descendants(window).compactMap { $0 as? UITextField }.filter {
                $0.accessibilityLabel == store.ui("搜索名称、文件名或标签", "Search titles, filenames or tags")
                    && isVisible($0, in: window)
            }
            frames = currentFields.map { $0.convert($0.bounds, to: window) }.sorted { $0.minX < $1.minX }
            let currentHostIDs = descendants(window).compactMap { $0 as? PersistentPaneHost.Container }
                .filter { isVisible($0, in: window) }
                .flatMap { descendants($0).compactMap { $0 as? CatalystHostingView } }
                .map { ObjectIdentifier($0.controller) }
            let fieldCountMatches = frames.count == framesBeforeSettings.count
            let positionsMatch = zip(frames, framesBeforeSettings).allSatisfy {
                abs($0.minY - $1.minY) < 1 && abs($0.height - $1.height) < 1
            }
            let hostsMatch = currentHostIDs == hostIDs
            let safeAreasMatch = paneSafeAreasMatchWindow()
            contextualPickerDiagnostics["checks"] = ["field_count": fieldCountMatches,
                "positions": positionsMatch, "controllers": hostsMatch, "safe_areas": safeAreasMatch]
            return fieldCountMatches && positionsMatch && hostsMatch && safeAreasMatch
        }
        guard store.selectedMaterialItem?.id == materialID, store.activeNoteItemID == noteID else {
            throw Failure("picker changed the current material or note")
        }
        let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try snapshot.pngData()?.write(to: LabMetrics.directory.appendingPathComponent("contextual-pickers.png"))
        // Showing the editor again must apply the request deferred while hidden,
        // without issuing a new one just to make this check pass.
        let requestBeforeClosing = store.focusRequest
        store.materialPickerPresented = false
        store.notePickerPresented = false
        try await until("closing the picker restores editor input without a new focus request") {
            let documentFocused = (try? await noteEditor.evaluateJavaScript(
                "document.hasFocus() && document.activeElement?.isContentEditable === true"
            ) as? Bool) == true
            let nativeFocused = descendants(noteEditor).contains(where: \.isFirstResponder)
            let unchanged = store.focusRequest == requestBeforeClosing
            contextualPickerDiagnostics["editor_focus_restored"] = ["request_unchanged": unchanged,
                "native_editor_focused": nativeFocused, "document_focused": documentFocused]
            return unchanged && !noteEditor.isHidden && nativeFocused && documentFocused
        }
        return ["search_frames": frames.map { String(describing: $0) },
                "search_frames_before_settings": framesBeforeSettings.map { String(describing: $0) },
                "layout_diagnostics": contextualPickerDiagnostics,
                "settings_preserved_pane_geometry": true,
                "top_difference": abs(frames[0].minY - frames[1].minY)]
    }

    private static func verifySelectionChat(_ store: WorkspaceStore, material: StudyItem,
                                            mainComposer: AgentComposerTextEditor.ComposerTextView,
                                            mainConversation: ConversationController) async throws -> [String: Any] {
        guard let mainID = store.activeStudySessionID, let window = mainComposer.window else { throw Failure("main composer unavailable") }
        let mainHistory = store.messages
        let mainDraft = "主会话草稿：稍后比较这段解释。"
        mainComposer.text = mainDraft
        mainComposer.delegate?.textViewDidChange?(mainComposer)
        store.select(itemID: material.id)
        func reader() -> UITextView? {
            descendants(window).compactMap { $0 as? UITextView }.first { $0.delegate is SelectablePlainTextReader.Coordinator }
        }
        func floatingComposer() -> AgentComposerTextEditor.ComposerTextView? {
            descendants(window).compactMap { $0 as? AgentComposerTextEditor.ComposerTextView }.first { $0 !== mainComposer }
        }
        func workspaceIsFullyVisible() -> Bool {
            window.layoutIfNeeded()
            guard let content = window.rootViewController?.view,
                  let split = descendants(content).compactMap({ $0 as? StableDocumentSplitView }).first else { return false }
            return content.bounds.contains(split.convert(split.bounds, to: content))
                && content.bounds.contains(mainComposer.convert(mainComposer.bounds, to: content))
        }
        func capture(_ name: String, label: String? = nil) throws {
            guard let content = window.rootViewController?.view,
                  let split = descendants(content).compactMap({ $0 as? StableDocumentSplitView }).first,
                  content.bounds.contains(split.convert(split.bounds, to: content)),
                  content.bounds.contains(mainComposer.convert(mainComposer.bounds, to: content)) else {
                throw Failure("workspace or main composer outside visible content")
            }
            // Capture workspace content; the native toolbar is outside this view.
            let labelHeight: CGFloat = label == nil ? 0 : 32
            let snapshot = UIGraphicsImageRenderer(size: CGSize(width: content.bounds.width, height: content.bounds.height + labelHeight)).image { context in
                if let label {
                    UIColor.white.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: content.bounds.width, height: labelHeight))
                    NSString(string: label).draw(at: CGPoint(x: 10, y: 8), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black])
                    context.cgContext.translateBy(x: -content.bounds.minX, y: labelHeight - content.bounds.minY)
                }
                content.drawHierarchy(in: content.bounds, afterScreenUpdates: true)
            }
            try snapshot.pngData()?.write(to: LabMetrics.directory.appendingPathComponent(name))
        }
        try await until("selection reader and main draft ready") { reader() != nil && store.composerDraft(for: mainID) == mainDraft }
        let textView = reader()!
        let passage = "候选独立合成资料：内容增长时保留同一处文字。"
        let range = (textView.text as NSString).range(of: passage)
        guard range.location != NSNotFound else { throw Failure("selection passage unavailable") }
        textView.selectedRange = range
        textView.delegate?.textViewDidChangeSelection?(textView)
        try await until("selection attached before asking") {
            store.selectionAttachments.first?.text == passage && store.selectionAnchor != nil
        }
        guard store.activeSelectionAskThreadID == nil else { throw Failure("selection sent a question without asking") }
        let attachments = store.selectionAttachments
        store.askSelection()
        try await until("floating composer receives focus") { floatingComposer()?.isFirstResponder == true }
        guard let threadID = store.activeSelectionAskThreadID, let composer = floatingComposer(),
              threadID != mainID, mainComposer.text == mainDraft, store.selectionAttachments == attachments else {
            throw Failure("Ask changed the main composer or selection")
        }
        try capture("selection-composers.png")
        let originalTextScale = store.interfaceTextScale
        store.setInterfaceTextScale(.standard)
        defer { store.setInterfaceTextScale(originalTextScale) }
        composer.text = "解释刚才选中的原文。WB452_ITEM=\(material.id) WB514_FLOATING_RICH"
        composer.delegate?.textViewDidChange?(composer)
        try await until("floating draft saved") { store.composerDraft(for: threadID) == composer.text }
        _ = composer.delegate?.textView?(composer, shouldChangeTextIn: NSRange(location: composer.text.utf16.count, length: 0), replacementText: "\n")
        try await until("floating answer displayed", seconds: 60) {
            !store.isAgentRunning(in: threadID)
                && store.conversationMessages(in: threadID).last?.text.contains(finalMarker) == true
                && composer.text.isEmpty
        }
        guard store.messages == mainHistory, mainConversation.messages.last?.id == mainHistory.last?.id.uuidString,
              mainComposer.text == mainDraft, store.selectionAttachments == attachments else {
            throw Failure("floating send changed the main conversation")
        }
        guard let richReply = store.conversationMessages(in: threadID).last, richReply.role == .assistant else {
            throw Failure("floating rich answer unavailable")
        }
        var richEvidence = try await verifyFloatingRichAnswer(messageID: richReply.id, in: window)
        try capture("selection-rich-answer-11pt.png", label: "Floating selection answer · 11 pt · native inline/display math + rendered diagram")
        let draft = "浮窗草稿：这一句再展开说明。"
        composer.text = draft
        composer.delegate?.textViewDidChange?(composer)
        try await until("floating follow-up saved") { store.composerDraft(for: threadID) == draft }
        let target = WorkspaceStore.AgentConversationTarget(sessionID: mainID, workingDirectory: store.workspaceDirectory, courseID: nil)
        let discussion = try store.executeDiscussionTool(.discussionRead(chatID: threadID), target: target, focusItemIDs: [material.id])
        guard let source = discussion.discussions?.first?.messages?.first?.source, let messageID = source.messageID else {
            throw Failure("discussion citation unavailable")
        }
        store.dismissFloatingSelectionAgent()
        try await until("floating composer closed") { floatingComposer() == nil }
        guard store.openAgentReplySource(source) else { throw Failure("discussion citation did not open") }
        try await until("citation revealed and floating draft restored") {
            guard store.selectionChatRevealMessageID == nil, floatingComposer()?.text == draft,
                  let message = floatingMessage(messageID, in: window) else { return false }
            return isVisible(message, in: window)
        }
        guard store.activeStudySessionID == mainID, mainComposer.text == mainDraft else { throw Failure("citation replaced the main conversation") }
        try capture("selection-discussion.png")
        let originalAppearanceStyle = store.appearanceStyle
        store.appearanceStyle = .mistGlass
        try await until("floating conversation uses the frosted workspace theme") {
            CatalystDesktopWindow.shared.materialWindowCount() > 0
                && [.glassMist, .glassSlate].contains(store.appearanceMode)
                && floatingComposer()?.window === window
        }
        try capture("selection-discussion-mist.png")
        store.appearanceStyle = originalAppearanceStyle
        mainConversation.quoteText?("主会话引用片段", nil)
        let mainQuoted = mainDraft
        try await until("main quote appears above its composer without changing either draft") {
            store.conversationQuotes(in: mainID).map(\.text) == ["主会话引用片段"]
                && mainComposer.isFirstResponder && mainComposer.text == mainQuoted && floatingComposer()?.text == draft
                && workspaceIsFullyVisible()
        }
        func selectVisibleParagraph(in controller: ConversationController) throws -> String {
            controller.collection.layoutIfNeeded()
            let bodies = controller.collection.indexPathsForVisibleItems.sorted().compactMap {
                (controller.collection.cellForItem(at: $0) as? MessageCell)?.body
            }
            let visible = controller.collection.bounds.insetBy(dx: 0, dy: 8)
            guard let body = bodies.first(where: {
                $0.record?.preparedText != nil && $0.label.attributedText.length > 0
                    && visible.contains($0.label.convert($0.label.bounds, to: controller.collection))
            }),
                  let block = body.record else { throw Failure("capsule quote has no visible paragraph") }
            let range = NSRange(location: 0, length: body.label.attributedText.length)
            let excerpt = body.copyText(range: range)
            controller.selection.select(from: .init(blockID: block.id, character: 0),
                                        to: .init(blockID: block.id, character: NSMaxRange(range)))
            controller.updateSelectionActions()
            guard !excerpt.isEmpty, !controller.selectionActions.isHidden else {
                throw Failure("capsule quote is not visible: floating=\(controller.isFloatingConversation), paragraph=\(body.label.convert(body.label.bounds, to: controller.collection)), viewport=\(visible), hit=\(controller.selectionActions.lastHitTestFailure)")
            }
            return excerpt
        }
        func reachableCapsuleButton(_ button: UIButton) throws -> UIButton {
            button.superview?.layoutIfNeeded()
            let bounds = button.bounds.insetBy(dx: 1, dy: 1)
            let points = [CGPoint(x: bounds.midX, y: bounds.midY),
                          CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                          CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)]
            guard !bounds.isEmpty, points.allSatisfy({ point in
                guard let hit = window.hitTest(button.convert(point, to: window), with: nil) else { return false }
                return hit === button || hit.isDescendant(of: button)
            }) else { throw Failure("selection capsule button is covered or outside its hit surface") }
            return button
        }
        let mainExcerpt = try selectVisibleParagraph(in: mainConversation)
        let mainCopy = try reachableCapsuleButton(mainConversation.selectionActions.copyButton)
        _ = try reachableCapsuleButton(mainConversation.selectionActions.quoteButton)
        try capture("selection-capsule-main.png")
        try await waitForOnboardingControl("conversation-selection-copy")
        _ = try await onboardingUICommand("hover", id: "conversation-selection-copy")
        try await until("selection copy shows pointer hover feedback") {
            !mainCopy.isHighlighted && (mainCopy.backgroundColor?.cgColor.alpha ?? 0) > 0
        }
        try capture("selection-capsule-hover.png")
        try await waitForOnboardingControl("conversation-selection-copy")
        // Capture the short-lived confirmation while XCTest handles the click.
        let feedbackGeneration = store.transientNoteStatusGeneration
        let mainActions = mainConversation.selectionActions
        let actionFrame = mainActions.frame
        let copyFeedback = Task { @MainActor in
            try await until("copy success feedback is mounted") {
                try Task.checkCancellation()
                guard mainActions.copyFeedback == .confirmation, isVisible(mainCopy, in: window) else { return false }
                guard actionFrame.contains(mainActions.frame), !mainActions.isUserInteractionEnabled,
                      store.transientNoteStatusGeneration == feedbackGeneration else {
                    throw Failure("copy confirmation left the selection controls or showed a workspace status")
                }
                try Task.checkCancellation()
                try capture("selection-copy-feedback.png")
                return true
            }
        }
        defer { copyFeedback.cancel() }
        _ = try await onboardingUICommand("press", id: "conversation-selection-copy")
        try await copyFeedback.value
        guard UIPasteboard.general.string == mainExcerpt, !mainConversation.selection.hasSelection,
              mainActions.isHidden || mainActions.copyFeedback == .confirmation,
              mainComposer.text == mainQuoted, floatingComposer()?.text == draft else {
            throw Failure("main capsule copy changed the selected text or either draft")
        }
        _ = try selectVisibleParagraph(in: mainConversation)
        store.dismissFloatingSelectionAgent()
        try await until("closing floating panel restores the main selection capsule") {
            floatingComposer() == nil
                && ConversationSelectionPanelProbe.PanelView.rectangles(in: mainConversation.view).isEmpty
                && mainConversation.selection.text() == mainExcerpt
                && mainComposer.text == mainQuoted && store.composerDraft(for: threadID) == draft
                && !mainConversation.selectionActions.isHidden
                && (try? reachableCapsuleButton(mainConversation.selectionActions.copyButton)) != nil
                && (try? reachableCapsuleButton(mainConversation.selectionActions.quoteButton)) != nil
        }
        guard store.openAgentReplySource(source) else { throw Failure("discussion citation did not reopen after capsule copy") }
        try await until("reopening floating panel keeps the main capsule reachable and both drafts") {
            floatingComposer()?.text == draft && mainComposer.text == mainQuoted
                && !ConversationSelectionPanelProbe.PanelView.rectangles(in: mainConversation.view).isEmpty
                && (try? reachableCapsuleButton(mainConversation.selectionActions.copyButton)) != nil
                && (try? reachableCapsuleButton(mainConversation.selectionActions.quoteButton)) != nil
        }
        _ = try reachableCapsuleButton(mainConversation.selectionActions.quoteButton)
        try await activate("conversation-selection-quote")
        try await until("main capsule attaches a quote without touching either draft") {
            store.conversationQuotes(in: mainID).contains(where: { $0.text == mainExcerpt && $0.messageID != nil })
                && mainComposer.isFirstResponder && mainComposer.text == mainQuoted && floatingComposer()?.text == draft
                && !mainConversation.selection.hasSelection && mainConversation.selectionActions.isHidden
                && workspaceIsFullyVisible()
        }
        try await until("main quote pill is visible") {
            guard let quote = store.conversationQuotes(in: mainID).last else { return false }
            return try await accessibilityElement("conversation-quote-\(quote.id.uuidString)") != nil
        }
        try capture("selection-quote-main.png")
        guard let mainQuote = store.conversationQuotes(in: mainID).last, mainQuote.messageID != nil else {
            throw Failure("main quote lost its message anchor")
        }
        store.dismissFloatingSelectionAgent()
        try await until("main quote preview target is uncovered and floating draft is saved") {
            floatingComposer() == nil && store.composerDraft(for: threadID) == draft
                && mainComposer.text == mainQuoted
        }
        try capture("selection-quote-main-visible.png")
        // Crossing an existing selection attachment must not open a hover preview popover.
        guard let fragment = store.selectionAttachments.first else { throw Failure("missing selection fragment") }
        try await waitForOnboardingControl("agent-selection-fragment-\(fragment.id.uuidString)")
        try await waitForOnboardingControl("agent-selection-fragment-remove-\(fragment.id.uuidString)")
        _ = try await onboardingUICommand("hover", id: "agent-selection-fragment-\(fragment.id.uuidString)")
        guard try await accessibilityElement("agent-selection-fragment-source-\(fragment.id.uuidString)") == nil else {
            throw Failure("hover opened the selection fragment preview")
        }
        try await activate("conversation-quote-\(mainQuote.id.uuidString)")
        try await until("quote preview offers its source") {
            try await accessibilityElement("conversation-quote-source-\(mainQuote.id.uuidString)") != nil
        }
        _ = try await onboardingUICommand("screenshot", id: "Conversation quote preview")
        try await activate("conversation-quote-source-\(mainQuote.id.uuidString)")
        try await until("returning to the quoted message closes the preview") {
            try await accessibilityElement("conversation-quote-source-\(mainQuote.id.uuidString)") == nil
        }
        try await until("returning to the quoted message reveals the start of its source") {
            guard let sourceID = mainQuote.messageID,
                  let section = mainConversation.messages.firstIndex(where: { $0.id == sourceID.uuidString }),
                  let firstBody = mainConversation.collection.cellForItem(at: IndexPath(item: 1, section: section)) else { return false }
            var viewport = mainConversation.collection.bounds
            viewport.origin.y += mainConversation.flow.topInset
            viewport.size.height -= mainConversation.flow.topInset
            let frame = firstBody.convert(firstBody.bounds, to: mainConversation.collection)
            return abs(frame.minY - viewport.minY) < 2 && viewport.intersection(frame).height > 1
                && isVisible(firstBody, in: window)
        }
        try await activate("agent-selection-fragment-\(fragment.id.uuidString)")
        try await waitForOnboardingControl("agent-selection-fragment-source-\(fragment.id.uuidString)")
        _ = try await onboardingUICommand("screenshot", id: "Selection fragment preview")
        try await activate("agent-selection-fragment-source-\(fragment.id.uuidString)")
        try await until("closing the fragment preview keeps its selections") {
            try await accessibilityElement("agent-selection-fragment-source-\(fragment.id.uuidString)") == nil
                && store.selectionAttachments.contains(where: { $0.id == fragment.id })
        }
        guard store.openAgentReplySource(source) else { throw Failure("floating discussion did not reopen after main quote preview") }
        try await until("floating quote target and draft are restored after main preview") {
            floatingComposer()?.text == draft && floatingMessage(messageID, in: window) != nil
        }
        guard let floatingConversation = conversation(containing: messageID), floatingConversation.isFloatingConversation,
              let quotedMessage = store.conversationMessages(in: threadID).first(where: { $0.id == messageID }) else {
            throw Failure("floating message quote action unavailable")
        }
        let floatingQuoted = draft
        floatingConversation.quote(quotedMessage.text, messageID: quotedMessage.id)
        try await until("floating quote attaches to its own composer") {
            store.conversationQuotes(in: threadID).contains(where: { $0.text == quotedMessage.text && $0.messageID == quotedMessage.id })
                && floatingComposer()?.isFirstResponder == true && floatingComposer()?.text == floatingQuoted
                && mainComposer.text == mainQuoted && workspaceIsFullyVisible()
        }
        guard let wholeQuote = store.conversationQuotes(in: threadID).last else {
            throw Failure("floating footer quote is missing")
        }
        // Its new row changes panel placement. Wait for the real mounted pill
        // before selecting text, just as a person would see the settled layout.
        try await waitForOnboardingControl("conversation-quote-\(wholeQuote.id.uuidString)")
        let floatingExcerpt = try selectVisibleParagraph(in: floatingConversation)
        _ = try reachableCapsuleButton(floatingConversation.selectionActions.copyButton)
        _ = try reachableCapsuleButton(floatingConversation.selectionActions.quoteButton)
        try await waitForOnboardingControl("conversation-selection-quote")
        _ = try await onboardingUICommand("hover", id: "conversation-selection-quote")
        try await until("floating quote shows pointer hover feedback") {
            (floatingConversation.selectionActions.quoteButton.backgroundColor?.cgColor.alpha ?? 0) > 0
        }
        try capture("selection-capsule-floating.png")
        let floatingCapsuleQuoted = floatingQuoted
        try await activate("conversation-selection-quote")
        try await until("floating capsule attaches a quote without touching main draft") {
            store.conversationQuotes(in: threadID).contains(where: { $0.text == floatingExcerpt && $0.messageID != nil })
                && floatingComposer()?.isFirstResponder == true && floatingComposer()?.text == floatingCapsuleQuoted
                && mainComposer.text == mainQuoted && !floatingConversation.selection.hasSelection
                && floatingConversation.selectionActions.isHidden && workspaceIsFullyVisible()
        }
        try await until("floating quote pill is visible") {
            guard let quote = store.conversationQuotes(in: threadID).last else { return false }
            return try await accessibilityElement("conversation-quote-\(quote.id.uuidString)") != nil
        }
        try capture("selection-quote-floating.png")
        guard let floatingPill = store.conversationQuotes(in: threadID).last else { throw Failure("floating quote unavailable") }
        try await activate("conversation-quote-remove-\(floatingPill.id.uuidString)")
        try await until("removing a floating quote preserves both drafts and main quotes") {
            !store.conversationQuotes(in: threadID).contains(where: { $0.id == floatingPill.id })
                && store.conversationQuotes(in: mainID).contains(where: { $0.id == mainQuote.id })
                && mainComposer.text == mainQuoted && floatingComposer()?.text == floatingQuoted
        }
        func panelFrame() throws -> CGRect {
            guard let frame = ConversationSelectionPanelProbe.PanelView.rectangles(in: mainConversation.view).first else {
                throw Failure("floating panel geometry is unavailable")
            }
            return mainConversation.view.convert(frame, to: window)
        }
        func dragPanel(from point: CGPoint, by delta: CGSize) async throws {
            let coordinates = [point.x, point.y, delta.width, delta.height]
                .map { String(Double($0)) }.joined(separator: ",")
            _ = try await onboardingUICommand("drag-window-point", id: "SceneWindow", value: coordinates)
        }
        // A resize must not also scroll or select the web content that Catalyst
        // can report as the original touch target underneath the floating panel.
        let underlyingWebViews = descendants(window).compactMap { $0 as? WKWebView }.filter {
            isVisible($0, in: window) && !$0.isDescendant(of: floatingConversation.view)
        }
        guard !underlyingWebViews.isEmpty else { throw Failure("underlying web content is unavailable for pointer checks") }
        let webPointerStateScript = #"""
        JSON.stringify({
          focus: document.hasFocus(),
          scroll: Array.from(document.querySelectorAll('*')).flatMap((e, i) =>
            e.scrollLeft || e.scrollTop ? [[i, e.scrollLeft, e.scrollTop]] : []),
          window: [scrollX, scrollY],
          selection: (() => { const s = getSelection(); return s
            ? [s.anchorNode?.nodeName, s.anchorOffset, s.focusNode?.nodeName, s.focusOffset, s.toString()]
            : null; })()
        })
        """#
        var webPointerStates: [(WKWebView, String)] = []
        for webView in underlyingWebViews {
            guard let snapshot = try await webView.evaluateJavaScript(webPointerStateScript) as? String else {
                throw Failure("underlying web pointer state is unavailable before resize")
            }
            webPointerStates.append((webView, snapshot))
        }
        let beforeSide = try panelFrame()
        try await dragPanel(from: CGPoint(x: beforeSide.maxX - 3, y: beforeSide.midY),
                            by: CGSize(width: 24, height: 0))
        try await until("floating side still resizes with the real pointer") {
            abs(try panelFrame().width - beforeSide.width - 24) < 2
        }
        let beforeCorner = try panelFrame()
        try await dragPanel(from: CGPoint(x: beforeCorner.maxX - 5, y: beforeCorner.minY + 5),
                            by: CGSize(width: 16, height: -12))
        try await until("floating corner still resizes with the real pointer") {
            let frame = try panelFrame()
            return abs(frame.width - beforeCorner.width - 16) < 2
                && abs(frame.height - beforeCorner.height - 12) < 2
                && abs(frame.minY - beforeCorner.minY + 12) < 2
        }
        let beforeMove = try panelFrame()
        try await dragPanel(from: CGPoint(x: beforeMove.midX, y: beforeMove.minY + 22),
                            by: CGSize(width: -24, height: -16))
        try await until("floating header still moves with the real pointer") {
            let frame = try panelFrame()
            return abs(frame.minX - beforeMove.minX + 24) < 2
                && abs(frame.minY - beforeMove.minY + 16) < 2
        }
        for (webView, before) in webPointerStates {
            guard try await webView.evaluateJavaScript(webPointerStateScript) as? String == before else {
                throw Failure("floating resize or move changed underlying web focus, scrolling or selection")
            }
        }
        guard mainComposer.text == mainQuoted, floatingComposer()?.text == floatingQuoted,
              store.conversationQuotes(in: mainID).contains(where: { $0.id == mainQuote.id }) else {
            throw Failure("floating pointer resize or move changed drafts or the main quote")
        }
        richEvidence["quote_capsule_and_remove_pointer"] = "passed"
        richEvidence["quote_preview_and_source_pointer"] = "passed"
        richEvidence["floating_side_corner_and_header_pointer"] = "passed"
        richEvidence["floating_pointer_preserves_underlying_web_content"] = "passed"
        try capture("selection-quote-floating-resize.png")
        store.dismissFloatingSelectionAgent()
        try await until("closing the floating panel leaves main quote pills visible") {
            floatingComposer() == nil
                && store.conversationQuotes(in: mainID).contains(where: { $0.id == mainQuote.id })
                && mainComposer.text == mainQuoted
        }
        try await until("closing the floating panel releases native resize capture") {
            let state = CatalystDesktopWindow.shared.floatingResizeStateForCheck()
            return state["registered"] == false && state["tracking"] == false && state["monitor"] == false
        }
        richEvidence["floating_resize_capture_released"] = "passed"
        store.clearSelectionAttachments()
        store.removeConversationQuotes(Set(store.conversationQuotes(in: mainID).map(\.id)), in: mainID)
        store.removeConversationQuotes(Set(store.conversationQuotes(in: threadID).map(\.id)), in: threadID)
        do {
            let message = store.ui("已更新", "Updated")
            store.showTransientNoteStatus(message)
            defer { store.dismissTransientNoteStatus() }
            try await until("short workspace status hugs its content") {
                let views = descendants(window)
                guard let surface = views.first(where: { $0.accessibilityIdentifier == "workspace-status-surface-layout" }),
                      let icon = views.first(where: { $0.accessibilityIdentifier == "workspace-status-icon-layout" }),
                      let text = views.first(where: { $0.accessibilityIdentifier == "workspace-status-layout-" + message }),
                      [surface, icon, text].allSatisfy({ isVisible($0, in: window) }) else { return false }
                let frame = surface.convert(surface.bounds, to: window)
                let leading = icon.convert(icon.bounds, to: window).minX - frame.minX
                let trailing = frame.maxX - text.convert(text.bounds, to: window).maxX
                guard leading > 0, abs(trailing - leading) <= 1 else { return false }
                try capture("workspace-status-compact.png")
                return true
            }
        }
        richEvidence["workspace_status_hugs_content"] = "passed"
        // Exercise the real composer with a documented model, using only the isolated fixture endpoint.
        let provider = store.agentProviderID
        let model = store.modelName
        defer { store.setAgentProviderID(provider); store.updateModelName(model) }
        store.setAgentProviderID(.azureOpenAI)
        store.updateModelName("gpt-5.4")
        AgentAccountService.shared.startAPIKeyLogin("catalyst-test-only", provider: .azureOpenAI, baseURL: store.agentBaseURL)
        try await until("reasoning composer configured") {
            AgentProviderReadiness.isConfigured(for: store) && store.agentReasoningEffort == "low"
        }
        store.agentReasoningMode = .think
        guard store.agentReasoningEffort == "high" else { throw Failure("Think default is not high") }
        store.agentReasoningMappings[store.agentReasoningMappingKey(.think)] = "medium"
        guard store.agentReasoningEffort == "medium" else { throw Failure("Think mapping did not apply") }
        store.agentReasoningMappings.removeValue(forKey: store.agentReasoningMappingKey(.think))
        store.agentReasoningMode = .flash
        guard store.agentReasoningEffort == "low" else { throw Failure("Flash default is not low") }
        mainComposer.text = "第一行\n第二行\n第三行"
        mainComposer.delegate?.textViewDidChange?(mainComposer)
        try await until("reasoning composer grows for multiple lines") {
            mainComposer.bounds.height >= (mainComposer.font?.lineHeight ?? 20) * 3 - 2
        }
        mainComposer.text = "解释这段内容。"
        mainComposer.delegate?.textViewDidChange?(mainComposer)
        try await until("reasoning composer shrinks to one line") {
            window.layoutIfNeeded()
            guard let content = window.rootViewController?.view else { return false }
            return mainComposer.bounds.height <= (mainComposer.font?.lineHeight ?? 20) + 2
                && content.bounds.maxY - mainComposer.convert(mainComposer.bounds, to: content).maxY <= 40
        }
        try capture("reasoning-composer.png")
        return richEvidence
    }

    private static func verifyFloatingRichAnswer(messageID: UUID, in window: UIWindow) async throws -> [String: Any] {
        var evidence: [String: Any] = [:]
        var diagnostic: [String: Any] = [:]
        do {
            try await until("floating 11pt text, formula attachments and diagram fit their real views", seconds: 30) {
                window.layoutIfNeeded()
                diagnostic = ["stage": "floating_row_missing"]
                guard let row = floatingMessage(messageID, in: window) else { return false }
                diagnostic["row_frame"] = String(describing: row.convert(row.bounds, to: window))
                diagnostic["stage"] = "floating_row_visibility"
                guard isVisible(row, in: window) else { return false }
                diagnostic["stage"] = "floating_body_missing"
                guard let controller = conversation(containing: messageID), controller.isFloatingConversation,
                      let message = controller.messages.first(where: { $0.id == messageID.uuidString }) else { return false }
                let bodies = descendants(controller.view).compactMap { $0 as? BlockView }
                    .filter { $0.record?.messageID == messageID.uuidString && $0.window === window }
                guard let body = bodies.first(where: {
                    $0.label.attributedText.string.contains(floatingBodyMarker)
                }) else { return false }
                body.layoutIfNeeded()
                let text = body.label.attributedText
                let mathImages = message.blocks.first?.content.rendered.values.compactMap(\.image) ?? []
                let markerRange = (text.string as NSString).range(of: floatingBodyMarker)
                let font = markerRange.location == NSNotFound ? nil
                    : text.attribute(.font, at: markerRange.location, effectiveRange: nil) as? UIFont
                diagnostic["body_frame"] = String(describing: body.convert(body.bounds, to: window))
                diagnostic["font_size_pt"] = font?.pointSize ?? 0
                diagnostic["line_height_pt"] = font?.lineHeight ?? 0
                diagnostic["math_images"] = mathImages.count
                diagnostic["math_images_valid"] = mathImages.allSatisfy { $0.cgImage != nil && $0.size.width > 0 && $0.size.height > 0 }
                diagnostic["stage"] = "floating_body_font"
                guard markerRange.location != NSNotFound,
                      let font, abs(font.pointSize - 11) < 0.01 else { return false }
                diagnostic["stage"] = "floating_math_images"
                guard mathImages.count == 2,
                      mathImages.allSatisfy({ $0.cgImage != nil && $0.size.width > 0 && $0.size.height > 0 }) else { return false }
                diagnostic["stage"] = "floating_raw_math"
                guard !text.string.contains("\\frac"), !text.string.contains("$") else { return false }
                diagnostic["stage"] = "floating_body_visibility"
                guard fullyVisible(body, in: window) else { return false }
                var mathAttachments = 0
                for paragraph in bodies {
                    let paragraphText = paragraph.label.attributedText
                    paragraphText.enumerateAttributes(in: NSRange(location: 0, length: paragraphText.length)) { attributes, _, _ in
                        if attributes[.litextAttachment] is TextLabel.Attachment,
                           attributes[.litextLineDrawingAction] != nil { mathAttachments += 1 }
                    }
                }
                let measured = body.label.intrinsicContentSize
                let rowFrame = row.convert(row.bounds, to: window)
                let bodyFrame = body.convert(body.bounds, to: window)
                diagnostic["native_math_attachments"] = mathAttachments
                diagnostic["measured_body_size"] = String(describing: measured)
                diagnostic["stage"] = "floating_math_attachments"
                guard mathAttachments >= 2 else { return false }
                diagnostic["stage"] = "floating_native_layout"
                guard body.bounds.width > 1,
                      measured.height > 1, body.bounds.height + 1 >= measured.height,
                      rowFrame.insetBy(dx: -1, dy: -1).contains(bodyFrame) else { return false }
                diagnostic["stage"] = "floating_diagram_view_missing"
                for webView in descendants(window).compactMap({ $0 as? WKWebView }) {
                    let webFrame = webView.convert(webView.bounds, to: window)
                    guard rowFrame.insetBy(dx: -1, dy: -1).contains(webFrame) else { continue }
                    diagnostic["web_frame"] = String(describing: webFrame)
                    guard fullyVisible(webView, in: window) else {
                        diagnostic["stage"] = "floating_diagram_view_visibility"
                        continue
                    }
                    let diagram: [String: Any]
                    do {
                        guard let value = try await webView.evaluateJavaScript(floatingDiagramCheckScript) as? [String: Any] else {
                            diagnostic["stage"] = "floating_diagram_bridge_result"
                            continue
                        }
                        if value["stage"] as? String == "diagram_root_missing" { continue }
                        diagram = value
                    } catch {
                        diagnostic["stage"] = "floating_diagram_javascript"
                        diagnostic["javascript_error"] = String(error.localizedDescription.prefix(200))
                        continue
                    }
                    diagnostic["diagram"] = diagram
                    diagnostic["stage"] = diagram["stage"] as? String ?? "floating_diagram_result"
                    guard diagram["ok"] as? Bool == true else { continue }
                    evidence = ["body_font_size_pt": font.pointSize, "body_frame": String(describing: bodyFrame),
                                "measured_body_size": String(describing: measured), "math_images": mathImages.count,
                                "native_math_attachments": mathAttachments, "diagram": diagram,
                                "screenshot": "selection-rich-answer-11pt.png"]
                    return true
                }
                return false
            }
        } catch {
            diagnostic["source"] = Bundle.main.object(forInfoDictionaryKey: "WeiBeiGitCommit") as? String ?? ""
            diagnostic["source_dirty"] = Bundle.main.object(forInfoDictionaryKey: "WeiBeiSourceDirty") as? Bool ?? true
            diagnostic["status"] = "failed"
            let path = LabMetrics.directory.appendingPathComponent("floating-rich-diagnostic.json")
            do {
                try FileManager.default.createDirectory(at: LabMetrics.directory, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: diagnostic, options: [.sortedKeys]).write(to: path, options: .atomic)
            } catch {
                print("floating rich diagnostic could not be saved: \(error.localizedDescription)")
            }
            throw Failure(error.localizedDescription + " (stage: " + (diagnostic["stage"] as? String ?? "unrecorded") + ")")
        }
        return evidence
    }

    private static func fullyVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard isVisible(view, in: window) else { return false }
        let frame = view.convert(view.bounds, to: window)
        guard window.bounds.insetBy(dx: -1, dy: -1).contains(frame) else { return false }
        var ancestor = view.superview
        while let current = ancestor {
            if current.clipsToBounds && !current.convert(current.bounds, to: window).insetBy(dx: -1, dy: -1).contains(frame) { return false }
            ancestor = current.superview
        }
        return true
    }

    private static func verifyCitationPresentation(appearance: WeiBeiAppearanceMode) async throws {
        let source = AgentReplySource(itemID: nil, kind: .material, title: "引用教材", label: "[材料：A]", excerpt: "合成摘录", pageIndex: 6)
        let presentation = AgentReplySourceInlinePresentation(text: "依据 " + source.label + "，继续推导。", sources: [source], language: .chinese)
        let bodySize: CGFloat = 16
        func citationLabel(in view: UIView) -> TextLabelView? {
            guard !view.isHidden else { return nil }
            if let label = view as? TextLabelView,
               label.layoutRuns(matching: .link).contains(where: { SourceCitationPresentation.url(from: $0.attributes[.link]) != nil }) {
                return label
            }
            for child in view.subviews {
                if let label = citationLabel(in: child) { return label }
            }
            return nil
        }
        func verify(owner: UIView, label: TextLabelView, interaction: UIToolTipInteraction) throws {
            guard let run = label.layoutRuns(matching: .link).first(where: { SourceCitationPresentation.url(from: $0.attributes[.link]) != nil }),
                  let font = run.attributes[.font] as? UIFont,
                  abs(font.pointSize - bodySize * 0.85) < 0.01,
                  abs((run.attributes[.baselineOffset] as? CGFloat ?? 0) - bodySize * 0.16) < 0.01 else {
                throw Failure("native citation did not receive its small raised typography")
            }
            let rect = label.convert(CGRect(x: run.rect.minX, y: label.bounds.height - run.rect.maxY,
                                            width: run.rect.width, height: run.rect.height), to: owner)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            guard let configuration = interaction.delegate?.toolTipInteraction?(interaction, configurationAt: point),
                  configuration.toolTip == "引用教材 · 第 7 页", configuration.sourceRect?.contains(point) == true,
                  interaction.delegate?.toolTipInteraction?(interaction, configurationAt: CGPoint(x: -1, y: -1)) == nil else {
                throw Failure("native citation hover title did not match its glyph and source")
            }
        }
        let contentStore = ContentStore()
        _ = contentStore.setTheme(.weiBei(fontSize: bodySize, appearance: appearance))
        for markdown in [presentation.markdown, "| 推导 |\n| --- |\n| " + presentation.markdown + " |"] {
            let message = LabMessage(author: "魏碑", markdown: markdown)
            guard await contentStore.prepare(message, width: 320), let block = message.blocks.first else {
                throw Failure("citation fixture did not prepare")
            }
            let view = contentStore.view(for: block, width: 320)
            view.layoutIfNeeded()
            view.label.layoutIfNeeded()
            guard let interaction = view.interactions.compactMap({ $0 as? UIToolTipInteraction }).first,
                  let label = citationLabel(in: view) else {
                throw Failure("conversation or table citation tooltip was not attached")
            }
            try verify(owner: view, label: label, interaction: interaction)
        }
        let coordinator = CatalystMessageMarkdown.Coordinator()
        let standalone = coordinator.makeView()
        coordinator.update(standalone, markdown: presentation.markdown, fontSize: bodySize, appearance: appearance)
        standalone.frame = CGRect(x: 0, y: 0, width: 320, height: standalone.boundingSize(for: 320).height)
        standalone.layoutIfNeeded()
        standalone.textLabelView.layoutIfNeeded()
        guard let standaloneInteraction = standalone.interactions.compactMap({ $0 as? UIToolTipInteraction }).first else {
            throw Failure("standalone citation tooltip was not attached")
        }
        try verify(owner: standalone, label: standalone.textLabelView, interaction: standaloneInteraction)

        let controller = ConversationController(fixtureMode: false)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 720)
        let images = LabImages()
        controller.setImages(images)
        _ = controller.store.setTheme(.weiBei(fontSize: bodySize, appearance: appearance))
        let imageSource = LabFixture.landscapeSource
        let imageMessage = AgentMessage(role: .assistant, text: "依据 " + source.label + "，继续推导。 ![合成图](\(imageSource))", source: nil, sources: [source])
        var session = StudySession(title: "引用与图片重绘")
        session.messages = [imageMessage]
        await controller.showSession(session)
        guard let imageBlock = controller.messages.first?.blocks.first else {
            throw Failure("image citation fixture did not prepare")
        }
        let imageView = controller.store.view(for: imageBlock, width: 320)
        let measurements = controller.store.measureCount
        NotificationCenter.default.post(name: LabImages.didLoad, object: images, userInfo: ["source": imageSource])
        try await until("citation redraw after image readiness") { controller.store.measureCount > measurements }
        imageView.layoutIfNeeded()
        imageView.label.layoutIfNeeded()
        guard let imageInteraction = imageView.interactions.compactMap({ $0 as? UIToolTipInteraction }).first,
              let imageLabel = citationLabel(in: imageView) else {
            throw Failure("image redraw lost its citation")
        }
        try verify(owner: imageView, label: imageLabel, interaction: imageInteraction)
    }

    private static func verifyDividerLanguage(_ controller: ConversationController, workspace: WorkspaceStore) async throws {
        guard let window = controller.view.window,
              let split = descendants(window).compactMap({ $0 as? StableDocumentSplitView }).first,
              split.dividerViews.count == 2, split.dividerViews.allSatisfy({ !$0.isHidden }) else {
            throw Failure("three-pane dividers unavailable")
        }
        let originalLanguage = workspace.interfaceLanguage
        defer { workspace.setInterfaceLanguage(originalLanguage) }
        for language in [WeiBeiInterfaceLanguage.english, .chinese] {
            workspace.setInterfaceLanguage(language)
            try await until("divider applies changed interface language") {
                let expected = (
                    language.text("调整分栏宽度", "Resize panes"),
                    language.text("双击均分相邻两栏；按住 Option 松手可跳过吸附。", "Double-click to split the adjacent panes evenly. Hold Option while releasing to skip snapping."),
                    language.text("均分相邻两栏", "Split adjacent panes evenly")
                )
                return split.dividerViews.allSatisfy {
                    $0.interfaceLanguage == language
                        && $0.accessibilityLabel == expected.0
                        && $0.accessibilityHint == expected.1
                        && $0.accessibilityCustomActions?.first?.name == expected.2
                }
                    && controller.collection.accessibilityLabel
                        == language.text("会话消息列表", "Conversation messages")
            }
        }
    }

    private static func verifyDividerResize(_ controller: ConversationController) async throws {
        guard let window = controller.view.window,
              let split = descendants(window).compactMap({ $0 as? StableDocumentSplitView }).first,
              split.dividerViews.count == 2, split.dividerViews.allSatisfy({ !$0.isHidden }) else {
            throw Failure("three-pane dividers unavailable")
        }
        for (index, divider) in split.dividerViews.enumerated() {
            let originalWidth = controller.bodyWidth
            let measurements = controller.store.measureCount
            divider.onDragStart?()
            do {
                defer { divider.onDragChange?(0); divider.onDragEnd?(0) }
                for delta in [CGFloat(6), 12, 18] {
                    divider.onDragChange?(index == 0 ? delta : -delta)
                }
                guard controller.store.measureCount == measurements else {
                    throw Failure("intermediate divider widths synchronously remeasured the conversation")
                }
                // Await a display pass while the pointer remains held: text must
                // reflow now, not wait for onDragEnd to catch up.
                try await until("conversation reflows during divider drag") {
                    abs(controller.bodyWidth - originalWidth) > 1
                        && controller.bodyWidth == controller.workspaceBodyWidth
                }
            }
            try await until("divider restores original width") { abs(controller.bodyWidth - originalWidth) < 1 }
        }
    }

    private static func verifyConversationAppearance(_ controller: ConversationController, workspace: WorkspaceStore) async throws {
        let original = (workspace.interfaceTextScale, workspace.appearancePreference, workspace.appearanceStyle)
        let scale: WeiBeiTypography.TextScale = original.0 == .large ? .standard : .large
        let preference: WeiBeiAppearancePreference = original.1 == .dark ? .light : .dark
        let style: WeiBeiAppearanceStyle = original.2 == .clearGlass ? .paperInk : .clearGlass
        defer {
            workspace.setInterfaceTextScale(original.0)
            workspace.appearancePreference = original.1; workspace.appearanceStyle = original.2
        }
        for (scale, preference, style) in [
            (scale, original.1, original.2), (scale, preference, original.2), (scale, preference, style), original
        ] {
            workspace.setInterfaceTextScale(scale)
            workspace.appearancePreference = preference; workspace.appearanceStyle = style
            try await until("conversation applies changed typography and appearance") {
                controller.store.theme == .weiBei(fontSize: 14 * scale.multiplier, appearance: workspace.appearanceMode)
                    && controller.messages.allSatisfy { $0.preparedTheme == controller.store.themeRevision }
            }
        }
    }

    private static func measureWorkspaceHistory(_ store: WorkspaceStore) async throws -> [String: Any] {
        guard let originalSession = store.activeStudySessionID else { throw Failure("missing original session") }
        let originalPanes = (reader: store.showReader, agent: store.showAgent, notes: store.showNotes)
        store.paneState.setDocumentPanes(reader: false, agent: true, notes: false)
        store.focus(.agent)
        guard store.createStudySession(courseID: nil) != nil else { throw Failure("history session creation") }
        let beforeController = conversation()
        let beforePreparation = beforeController?.store.preparationMS ?? [:]
        let history = (0..<720).map { AgentMessage(role: .assistant, text: LabFixture.history($0), source: nil) }
        let started = CACurrentMediaTime()
        store.messages = history
        try await until("original history first page", seconds: 60) {
            conversation()?.messages.count == 240 && conversation()?.messages.last?.id == history.last?.id.uuidString
        }
        let controller = conversation()!
        try await until("single conversation pane fades within the original toolbar") {
            guard let window = controller.collection.window,
                  let pane = descendants(window).compactMap({ $0 as? PersistentPaneHost.Container })
                      .first(where: { !$0.isHidden && $0.bounds.width > 0 }),
                  let fade = pane.layer.mask as? CAGradientLayer,
                  let end = fade.locations?.dropLast().last else { return false }
            let fadeBottom = pane.convert(CGPoint(x: 0, y: CGFloat(end.doubleValue) * pane.bounds.height), to: window).y
            return abs(pane.convert(pane.bounds, to: window).minY) < 1
                && abs(fadeBottom - window.safeAreaInsets.top) < 1
                && abs(controller.collection.convert(controller.collection.bounds, to: window).minY) < 1
                && abs(controller.collection.adjustedContentInset.top - controller.collection.contentInset.top) < 1
                && conversationReachesToolbar(controller)
        }
        var measured: [String: Any] = [
            "first_history_page_ms": (CACurrentMediaTime() - started) * 1000,
            "first_page_messages": 240,
            "body_width_pt": controller.bodyWidth,
            "font_size_pt": controller.store.theme.fonts.body.pointSize,
            "cache_state": "first entry to these fixtures in an App that has completed the business round trip; not cold App launch"
        ]
        measured["first_page_preparation_ms"] = controller.store.preparationMS.reduce(into: [String: Double]()) {
            $0[$1.key] = $1.value - (controller === beforeController ? (beforePreparation[$1.key] ?? 0) : 0)
        }
        await controller.revealMessage(history.first!.id)
        guard controller.messages.count == 720 else { throw Failure("original saved history incomplete") }
        let parses = controller.store.parseCount, measurements = controller.store.measureCount
        controller.scrollToLatest()
        controller.collection.contentOffset.y -= 240
        let originalLanguage = controller.interfaceLanguage
        controller.interfaceLanguage = .english
        defer { controller.interfaceLanguage = originalLanguage }
        guard let jump = descendants(controller.view).compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "chat-scroll-to-latest" }),
              !jump.isHidden, jump.currentTitle == nil, jump.currentImage != nil,
              jump.bounds.size == CGSize(width: 34, height: 34) else { throw Failure("circular jump-to-latest control") }
        jump.sendActions(for: .touchUpInside)
        guard controller.followsLatest, jump.isHidden else { throw Failure("jump-to-latest action") }
        guard controller.collection.panGestureRecognizer.allowedScrollTypesMask == .all else { throw Failure("trackpad or mouse scrolling disabled") }
        if let window = controller.view.window {
            for x in [CGFloat(24), controller.collection.bounds.midX, controller.collection.bounds.maxX - 24] {
                for y in stride(from: CGFloat(40), to: controller.collection.bounds.height - 80, by: 40) {
                    let point = CGPoint(x: x, y: controller.collection.bounds.minY + y)
                    let hit = window.hitTest(controller.collection.convert(point, to: window), with: nil)
                    guard hit?.isDescendant(of: controller.collection) == true else { throw Failure("conversation margin outside scroll view: \(point)") }
                }
            }
        }
        measured["jump_control_and_scroll_hit_region"] = "passed; hit testing and native masks, not physical trackpad acceptance"
        await withCheckedContinuation { continuation in
            controller.sampleScroll(name: "workspace_history") { continuation.resume() }
        }
        guard controller.store.parseCount == parses, controller.store.measureCount == measurements else {
            throw Failure("unchanged history processed during scrolling")
        }
        measured["scroll_new_parses"] = controller.store.parseCount - parses
        measured["scroll_new_measurements"] = controller.store.measureCount - measurements
        measured["scroll_messages"] = controller.messages.count
        let long = AgentMessage(role: .assistant, text: LabFixture.longAnswer, source: nil)
        let beforeLongPreparation = controller.store.preparationMS
        let longStarted = CACurrentMediaTime()
        store.messages = [long]
        try await until("original long answer complete", seconds: 60) {
            guard let value = conversation()?.messages.last else { return false }
            return value.id == long.id.uuidString && value.displayedRevision == value.revision
                && value.markdown.contains("【长回答结束：全部 140 节】") && value.blocks.count > 140
        }
        measured["first_long_answer_ms"] = (CACurrentMediaTime() - longStarted) * 1000
        measured["long_answer_preparation_ms"] = controller.store.preparationMS.reduce(into: [String: Double]()) {
            $0[$1.key] = $1.value - (beforeLongPreparation[$1.key] ?? 0)
        }
        measured["long_answer_utf16_count"] = long.text.utf16.count
        measured["long_answer_blocks"] = controller.messages.last!.blocks.count
        measured["resident_memory_bytes"] = LabMetrics.residentMemory()
        _ = store.activateStudySession(originalSession, expectedCourseID: nil, expectedScopeNeedsReview: false)
        store.paneState.setDocumentPanes(reader: originalPanes.reader, agent: originalPanes.agent, notes: originalPanes.notes)
        return measured
    }

    /// Drive the mounted production controls through the Xcode UI test runner
    /// and the real document-picker delegate. The only fixtures are the selected
    /// folder and HTTP service; this does not claim physical mouse or live OAuth acceptance.
    private static func verifyLibraryOnboarding(_ store: WorkspaceStore) async throws {
        guard let window = WorkspaceFileDialog.presenter?.view.window else { throw Failure("onboarding window missing") }
        let originalOverride = ProcessInfo.processInfo.environment["WEIBEI_WORKSPACE_DIR"]
        let fixture = store.workspaceDirectory.deletingLastPathComponent().appendingPathComponent("Onboarding", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        setenv("WEIBEI_WORKSPACE_DIR", fixture.appendingPathComponent("State").path, 1)
        defer {
            if let originalOverride { setenv("WEIBEI_WORKSPACE_DIR", originalOverride, 1) }
            else { unsetenv("WEIBEI_WORKSPACE_DIR") }
        }
        let blocked = CourseLibraryLayout.defaultRootURL()
        let original = Data("Existing file must survive failed library creation.".utf8)
        try original.write(to: blocked)
        // The acceptance App owns an empty, isolated library. Reproduce a fresh
        // install whose default folder is occupied, without deleting that library.
        store.courseLibraryRootURL = nil
        store.courseLibraryRootPath = nil
        store.courseLibraryRootIdentity = nil
        store.courseLibraryRootBookmarkData = nil
        UserDefaults.standard.set(false, forKey: "weibei.libraryPlacementConfirmed")
        store.bootstrapDefaultLibraryIfNeeded()
        try await until("failed library creation shown on the launch screen") {
            let retry = try await accessibilityElement("library-placement-retry")
            let choose = try await accessibilityElement("library-placement-choose")
            return retry != nil && choose != nil
        }
        guard store.needsInitialLibrarySetup, store.importantOperationNotice == .defaultLibraryBootstrapFailed,
              try await accessibilityElement("library-placement-confirm") == nil else {
            throw Failure("failed library was presented as ready")
        }
        try onboardingSnapshot("onboarding-library-failure", window: window)
        try await activate("library-placement-retry")
        guard store.needsInitialLibrarySetup, store.importantOperationNotice == .defaultLibraryBootstrapFailed,
              try Data(contentsOf: blocked) == original else { throw Failure("failed retry discarded the library error or file") }
        try await activate("library-placement-choose")
        try await until("library location picker") { (WorkspaceFileDialog.presenter as? WorkspaceFileDialog.Picker).map { $0.view.window != nil && !$0.isBeingPresented } == true }
        guard let cancelled = WorkspaceFileDialog.presenter as? WorkspaceFileDialog.Picker else { throw Failure("picker disappeared") }
        cancelled.documentPickerWasCancelled(cancelled)
        try await until("cancelled library picker releases busy state") { !store.libraryLocationBusy }
        guard store.needsInitialLibrarySetup, store.importantOperationNotice == .defaultLibraryBootstrapFailed else {
            throw Failure("cancelling the library picker lost recovery state")
        }
        let selected = fixture.appendingPathComponent("Selected", isDirectory: true)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        let retained = selected.appendingPathComponent("keep.txt")
        try original.write(to: retained)
        try await activate("library-placement-choose")
        try await until("library location picker reopens") { (WorkspaceFileDialog.presenter as? WorkspaceFileDialog.Picker).map { $0.view.window != nil && !$0.isBeingPresented } == true }
        guard let picker = WorkspaceFileDialog.presenter as? WorkspaceFileDialog.Picker else { throw Failure("picker disappeared") }
        picker.documentPicker(picker, didPickDocumentsAt: [selected])
        let expected = selected.appendingPathComponent(CourseLibraryLayout.defaultFolderName, isDirectory: true)
        try await until("chosen library saved and recovery notice dismissed") {
            let notice = try await accessibilityElement("library-placement-notice")
            return store.courseLibraryRootURL.map { CourseProjectPathPolicy.isSame($0, expected) } == true
                && !store.libraryLocationBusy
                && store.importantOperationNotice == nil && store.importantOperationError == nil
                && notice == nil
        }
        guard try Data(contentsOf: blocked) == original, try Data(contentsOf: retained) == original,
              FileManager.default.fileExists(atPath: expected.appendingPathComponent(CourseLibraryLayout.commonNotesDirectoryName).path),
              !store.settingsPresented else { throw Failure("library recovery changed existing files or opened settings") }
        try onboardingSnapshot("onboarding-library-recovered", window: window)
    }

    private static func verifyConnectionOnboarding(_ store: WorkspaceStore, endpoint: String) async throws {
        guard let window = conversation()?.view.window else { throw Failure("chat onboarding window missing") }
        store.setAgentProviderID(.custom)
        store.updateAgentBaseURL(endpoint)
        store.updateModelName("")
        let profileID = store.activeAgentProfileID
        let profileCount = store.agentCredentialProfiles.count
        let credentialID = try AgentProviderEndpoint(provider: .custom, baseURL: endpoint).credentialProviderID
        let credentials = try NativeAgentCredentialStore.defaultStore()
        guard try credentials.load()[credentialID] == nil else { throw Failure("first-chat fixture already has credentials") }
        try await until("unconnected chat and original composer") {
            try await accessibilityElement("agent-connect-inline") != nil
                && descendants(window).contains { $0 is AgentComposerTextEditor.ComposerTextView }
        }
        let composer = descendants(window).compactMap { $0 as? AgentComposerTextEditor.ComposerTextView }.first!
        let draft = "连接完成后继续回答这个问题：中文 café。"
        composer.text = draft
        composer.delegate?.textViewDidChange?(composer)
        try await until("onboarding question draft published") { store.pendingComposerDraft == draft }
        try onboardingSnapshot("onboarding-chat-entry", window: window)
        try await activate("agent-connect-inline")
        try await until("inline credentials form opens") { try await accessibilityElement("connection-setup-connect") != nil }
        guard !store.settingsPresented else { throw Failure("first chat redirected to settings") }
        try onboardingSnapshot("onboarding-chat-credentials", window: window)
        try await activate("connection-setup-close")
        try await until("inline connection closes") { try await accessibilityElement("agent-connect-inline") != nil }
        guard descendants(window).compactMap({ $0 as? AgentComposerTextEditor.ComposerTextView }).first?.text == draft,
              store.pendingComposerDraft == draft,
              try credentials.load()[credentialID] == nil, store.activeAgentProfileID == profileID else {
            throw Failure("closing setup changed the question or connection")
        }
        try await activate("agent-connect-inline")
        try await until("credentials form reopens") { try await accessibilityElement("connection-setup-key") != nil }
        try await enter("rejected-test-key", in: "connection-setup-key")
        try await activate("connection-setup-connect")
        try await until("authentication failure remains in chat") { try await accessibilityElement("connection-setup-model-message") != nil }
        // This is the error contract: a 401 must tell the user to correct the
        // credentials, rather than reporting an empty catalog or network failure.
        guard try await accessibilityElement("connection-setup-model-message")?["label"]?
                .contains(store.ui("未接受这组凭据", "did not accept these credentials")) == true,
              try credentials.load()[credentialID] == nil,
              store.agentCredentialProfiles.count == profileCount else { throw Failure("rejected credentials were committed") }
        try onboardingSnapshot("onboarding-chat-rejected", window: window)
        try await activate("connection-setup-change")
        try await until("failed credentials remain editable") { try await accessibilityElement("connection-setup-key") != nil }
        guard descendants(window).compactMap({ $0 as? UITextField }).contains(where: { $0.isSecureTextEntry && $0.text == "rejected-test-key" }),
              descendants(window).compactMap({ $0 as? UITextField }).contains(where: { !$0.isSecureTextEntry && $0.text == endpoint }) else {
            throw Failure("retry discarded entered credentials or endpoint")
        }
        try await enter("catalyst-test-only", in: "connection-setup-key")
        try await activate("connection-setup-connect")
        try await until("authenticated model list appears inline") { try await accessibilityElement("connection-setup-model") != nil }
        try onboardingSnapshot("onboarding-chat-models", window: window)
        try await activate("connection-setup-close")
        try await until("cancelling model selection closes setup") { try await accessibilityElement("agent-connect-inline") != nil }
        guard try credentials.load()[credentialID] == nil, store.agentCredentialProfiles.count == profileCount else {
            throw Failure("cancelling model choice saved a partial connection")
        }
        try await activate("agent-connect-inline")
        try await until("credentials form opens again") { try await accessibilityElement("connection-setup-key") != nil }
        try await enter("catalyst-test-only", in: "connection-setup-key")
        try await activate("connection-setup-connect")
        try await until("model list reloads") { try await accessibilityElement("connection-setup-model") != nil }
        try await activate("connection-setup-enter-model")
        try await until("manual model field") { try await accessibilityElement("connection-setup-manual-model") != nil }
        try await enter("catalyst-local-check", in: "connection-setup-manual-model")
        guard descendants(window).compactMap({ $0 as? UITextField }).contains(where: { $0.text == "catalyst-local-check" }) else {
            throw Failure("model ID input changed capitalization or spelling")
        }
        var committedProvider: String?
        var committedType: String?
        let credentialChanges = NotificationCenter.default.publisher(for: .weiBeiAgentCredentialsDidChange).sink { notice in
            committedProvider = notice.userInfo?["provider"] as? String
            committedType = notice.userInfo?["type"] as? String
        }
        defer { credentialChanges.cancel() }
        try await activate("connection-setup-use-model")
        try await until("connection commits and returns to the question") {
            let closeButton = try await accessibilityElement("connection-setup-close")
            return AgentProviderReadiness.isReadyToChat(for: store) && closeButton == nil
        }
        guard committedProvider == credentialID, committedType == AgentCredentialType.apiKey.rawValue else {
            throw Failure("committed connection did not identify its credential change")
        }
        guard store.modelName == "catalyst-local-check", store.activeAgentProfileID == profileID,
              store.agentCredentialProfiles.count == profileCount,
              try credentials.load()[credentialID]?.apiKey == "catalyst-test-only",
              descendants(window).compactMap({ $0 as? AgentComposerTextEditor.ComposerTextView }).first?.text == draft,
              store.pendingComposerDraft == draft, !store.settingsPresented else {
            throw Failure("inline connection did not preserve the question or active connection")
        }
        try onboardingSnapshot("onboarding-chat-ready", window: window)
    }

    private static func accessibilityElement(_ id: String, forInteraction: Bool = false) async throws -> [String: String]? {
        let response = try await onboardingUICommand(forInteraction ? "ready" : "query", id: id)
        let element = response["element"] as? [String: String]
        lastOnboardingUIElement = element ?? ["id": id, "exists": "false",
                                              "visible_controls": response["visible_controls"] as? String ?? ""]
        return element
    }

    private static func activate(_ id: String) async throws {
        try await waitForOnboardingControl(id)
        _ = try await onboardingUICommand("press", id: id)
    }

    private static func enter(_ value: String, in id: String) async throws {
        try await waitForOnboardingControl(id)
        _ = try await onboardingUICommand("fill", id: id, value: value)
    }

    private static func waitForOnboardingControl(_ id: String) async throws {
        try await until("enabled and hittable control: " + id) {
            let element = try await accessibilityElement(id, forInteraction: true)
            return element?["enabled"] == "true" && element?["hittable"] == "true"
        }
    }

    private static func onboardingUICommand(_ action: String, id: String, value: String? = nil) async throws -> [String: Any] {
        let token = UUID().uuidString
        var request = ["token": token, "action": action, "id": id]
        request["value"] = value
        guard let path = ProcessInfo.processInfo.environment["WEIBEI_ONBOARDING_UI_DIRECTORY"], !path.isEmpty else {
            throw Failure("Xcode UI driver directory missing")
        }
        let channel = URL(fileURLWithPath: path, isDirectory: true)
        let responseURL = channel.appendingPathComponent("onboarding-ui-response.json")
        try JSONSerialization.data(withJSONObject: request).write(
            to: channel.appendingPathComponent("onboarding-ui-request.json"), options: .atomic)
        var response: [String: Any]?
        // A single Xcode interaction can include several accessibility snapshots and
        // system interruption handling. Match the UI runner’s inactivity limit.
        try await until("Xcode UI driver response: " + action + " " + id, seconds: 360) {
            guard let data = try? Data(contentsOf: responseURL),
                  let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  result["token"] as? String == token else { return false }
            response = result
            return true
        }
        return response ?? [:]
    }

    private static func onboardingSnapshot(_ name: String, window: UIWindow) throws {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else { throw Failure("onboarding screenshot unavailable") }
        try data.write(to: LabMetrics.directory.appendingPathComponent(name + ".png"))
    }

    private static func until(_ description: String, seconds: Double = 20, _ ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(Int64(seconds * 1000))
        while !(try await ready()) {
            if ContinuousClock.now >= deadline { throw Failure("timeout: " + description) }
            try await Task.sleep(for: .milliseconds(40))
        }
    }
    private static func conversationReachesToolbar(_ controller: ConversationController) -> Bool {
        guard let window = controller.collection.window else { return false }
        var ancestor: UIView? = controller.collection
        while let view = ancestor {
            // A viewport at y=0 is insufficient if an intermediate SwiftUI clip
            // still starts below the toolbar. Inspect the complete drawing path.
            if view.clipsToBounds && view.convert(view.bounds, to: window).minY > 1 { return false }
            if view is PersistentPaneHost.Container { return true }
            ancestor = view.superview
        }
        return false
    }
    private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private static func workspaceFileDropReceiver() -> WorkspaceFileDropBridge.Probe? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .filter { !$0.isHidden }.flatMap(descendants).compactMap { $0 as? WorkspaceFileDropBridge.Probe }
            .first { $0.window != nil }
    }
    private static func editor(documentID: String) async -> MarkdownWebView? {
        let views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .flatMap(descendants).compactMap { $0 as? MarkdownWebView }.filter { !$0.isHidden && $0.bounds.width > 100 }
        for view in views {
            guard (try? await view.evaluateJavaScript("window.weiBeiMarkdownEditable") as? Bool) == true,
                  (try? await view.evaluateJavaScript("window.weiBeiDocumentID") as? String) == documentID else { continue }
            return view
        }
        return nil
    }
    private static func conversation(containing messageID: UUID? = nil) -> ConversationController? {
        func children(_ controller: UIViewController) -> [UIViewController] { [controller] + controller.children.flatMap(children) }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .compactMap(\.rootViewController).flatMap(children).compactMap { $0 as? ConversationController }
            .first { controller in messageID.map { id in controller.messages.contains { $0.id == id.uuidString } } ?? true }
    }
    private static func floatingMessage(_ id: UUID, in window: UIWindow) -> UIView? {
        guard let controller = conversation(containing: id), controller.isFloatingConversation,
              controller.view.window === window else { return nil }
        return controller.collection
    }
    private static func isVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window, view.bounds.width > 1, view.bounds.height > 1 else { return false }
        var visible = view.convert(view.bounds, to: window).intersection(window.bounds)
        var ancestor: UIView? = view
        while let current = ancestor {
            guard !current.isHidden, current.alpha > 0.01 else { return false }
            if current.clipsToBounds {
                visible = visible.intersection(current.convert(current.bounds, to: window))
            }
            ancestor = current.superview
        }
        return !visible.isNull && visible.width > 1 && visible.height > 1
    }
    private static func waitingStatus(in view: UIView) -> UIView? {
        descendants(view).first {
            $0.accessibilityIdentifier == "agent-thinking-status-layout" && $0.window != nil && !$0.isHidden
        }
    }
}

/// Synthetic external session for the production native drop delegate; no
/// replacement receiver or direct store import is used for the workspace check.
@MainActor private final class FileDropCheckSession: NSObject, UIDropSession {
    let items: [UIDragItem]
    let target: UIView
    let localDragSession: UIDragSession? = nil
    let allowsMoveOperation = false
    let isRestrictedToDraggingApplication = false
    let progress = Progress(totalUnitCount: 1)
    var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle = .none

    init(provider: NSItemProvider, target: UIView) {
        items = [UIDragItem(itemProvider: provider)]
        self.target = target
        super.init()
    }

    func location(in view: UIView) -> CGPoint {
        target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: view)
    }

    func hasItemsConforming(toTypeIdentifiers identifiers: [String]) -> Bool {
        items.contains { item in identifiers.contains { item.itemProvider.hasItemConformingToTypeIdentifier($0) } }
    }

    func canLoadObjects(ofClass aClass: NSItemProviderReading.Type) -> Bool {
        items.contains { $0.itemProvider.canLoadObject(ofClass: aClass) }
    }

    func loadObjects(ofClass aClass: NSItemProviderReading.Type,
        completion: @escaping ([NSItemProviderReading]) -> Void) -> Progress {
        // File addresses come from the native drag board. The provider
        // must not be asked to decode content as a file URL.
        preconditionFailure("Unexpected object loading in the file-drop receiver check")
    }
}

#endif
