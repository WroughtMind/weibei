import AppKit
import AVFoundation
import ScreenCaptureKit

@available(macOS 15.0, *)
final class Recording: NSObject, SCRecordingOutputDelegate {
    let done = DispatchSemaphore(value: 0)
    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) { done.signal() }
    func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) { print(error); done.signal() }
}

@main enum Capture {
    @MainActor static func main() async throws {
        guard #available(macOS 15, *), CGPreflightScreenCaptureAccess() else { print("No capture permission"); return }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        while !FileManager.default.fileExists(atPath: file("demo-start").path) { try await Task.sleep(for: .milliseconds(100)) }
        let bundleID = ProcessInfo.processInfo.environment["WEIBEI_BUNDLE_IDENTIFIER"]
        var target: (SCWindow, SCDisplay)?
        while target == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            if let window = content.windows.first(where: { $0.owningApplication?.bundleIdentifier == bundleID && $0.frame.width > 400 }),
               let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) {
                target = (window, display)
            } else { try await Task.sleep(for: .milliseconds(150)) }
        }
        let (window, display) = target!
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = window.frame.intersection(display.frame)
        cfg.width = Int(cfg.sourceRect.width)/2*2
        cfg.height = Int(cfg.sourceRect.height)/2*2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = true
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: nil)
        let opts = SCRecordingOutputConfiguration()
        opts.outputURL = file("demo-clip.mp4")
        opts.outputFileType = .mp4
        let delegate = Recording()
        let recorder = SCRecordingOutput(configuration: opts, delegate: delegate)
        try stream.addRecordingOutput(recorder)
        try await stream.startCapture()
        try Data(String(Date().timeIntervalSince1970).utf8).write(to: file("demo-running"), options: .atomic)
        while !FileManager.default.fileExists(atPath: file("demo-stop").path) { try await Task.sleep(for: .milliseconds(100)) }
        try await stream.stopCapture()
        _ = await Task.detached { delegate.done.wait(timeout: .now()+5) }.value
        try Data().write(to: file("demo-done"))
    }
}
