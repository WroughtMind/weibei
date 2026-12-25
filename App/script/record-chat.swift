import AppKit
import AVFoundation
import ScreenCaptureKit

@available(macOS 15.0, *)
final class Recording: NSObject, SCRecordingOutputDelegate {
    let completion = AsyncThrowingStream<Void, Error>.makeStream()
    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) { completion.continuation.finish() }
    func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) { completion.continuation.finish(throwing: error) }
}

@main enum Capture {
    @MainActor static func main() async throws {
        guard #available(macOS 15, *), CGPreflightScreenCaptureAccess() else { print("No capture permission"); return }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        while !FileManager.default.fileExists(atPath: file("demo-start").path) { try await Task.sleep(for: .milliseconds(100)) }
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
              ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted",
              let bundleID = ProcessInfo.processInfo.environment["WEIBEI_BUNDLE_IDENTIFIER"], !bundleID.isEmpty else { return }
        var target: (SCWindow, SCDisplay)?
        while target == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            if let window = content.windows.first(where: { $0.owningApplication?.bundleIdentifier == bundleID && $0.frame.width > 400 }),
               let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) {
                target = (window, display)
            } else { try await Task.sleep(for: .milliseconds(150)) }
        }
        let (window, display) = target!
        guard let owner = window.owningApplication, owner.bundleIdentifier == bundleID else { return }
        // Record just the test application, framed to its window. With desktopIndependentWindow
        // the system adds a window-sharing dialog that XCTest mistakes for a modal over each click.
        let filter = SCContentFilter(display: display, including: [owner], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let fullScreen = ProcessInfo.processInfo.environment["WEIBEI_ACCEPTANCE_SCENARIO"] == "reading"
        cfg.sourceRect = (fullScreen ? display.frame : window.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        cfg.width = Int(cfg.sourceRect.width)/2*2
        cfg.height = Int(cfg.sourceRect.height)/2*2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 24)
        cfg.showsCursor = true
        cfg.showMouseClicks = true
        let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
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
        for try await _ in delegate.completion.stream {}
        try Data().write(to: file("demo-done"))
    }
}
