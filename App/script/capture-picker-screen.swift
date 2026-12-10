import AppKit
import ScreenCaptureKit
import AVFoundation

@available(macOS 15.0, *)
final class Recording: NSObject, SCRecordingOutputDelegate {
    let done = DispatchSemaphore(value: 0)
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { done.signal() }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        print(error); done.signal()
    }
}


@MainActor final class Backdrop: NSView {
    var scene = "texture" { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let base: NSColor = scene == "bright" ? .init(white: 0.96, alpha: 1) :
            scene == "dim" ? .init(white: 0.07, alpha: 1) : .init(srgbRed: 0.15, green: 0.29, blue: 0.40, alpha: 1)
        base.setFill()
        bounds.fill()
        if scene == "texture" {
            for (i, color) in [NSColor.systemTeal, .systemOrange, .systemIndigo].enumerated() {
                color.withAlphaComponent(0.75).setFill()
                let x = CGFloat(i) * bounds.width / 3 - bounds.width / 4
                NSBezierPath(ovalIn: .init(x: x, y: CGFloat(i % 2) * bounds.height / 3 - 100,
                                           width: bounds.width * 0.65, height: bounds.height * 1.22)).fill()
            }
        }
    }
}

@main enum Capture {
    @MainActor static func main() async throws {
        guard #available(macOS 15.0, *), CGPreflightScreenCaptureAccess() else { print("Window capture unavailable"); return }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let request = dir.appendingPathComponent("demo-request.json")
        while !FileManager.default.fileExists(atPath: request.path) { try await Task.sleep(for: .milliseconds(200)) }
        let values = try JSONDecoder().decode([Double].self, from: Data(contentsOf: request))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let display = content.displays.first { $0.displayID == CGMainDisplayID() }!
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let target = content.windows.first { $0.owningApplication?.bundleIdentifier == ProcessInfo.processInfo.environment["WEIBEI_BUNDLE_IDENTIFIER"] && $0.frame.width > 400 }
        let backing = NSWindow(contentRect: NSScreen.main!.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backing.isReleasedWhenClosed = false
        backing.ignoresMouseEvents = true
        backing.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let scene = Backdrop(frame: backing.contentView!.bounds)
        backing.contentView = scene
        if let target { backing.order(.below, relativeTo: Int(target.windowID)) }
        else { backing.level = NSWindow.Level(rawValue: -1); backing.orderBack(nil) }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        config.width = Int(values[2]) / 2 * 2; config.height = Int(values[3]) / 2 * 2
        config.showsCursor = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        let file = SCRecordingOutputConfiguration()
        file.outputURL = dir.appendingPathComponent("demo-full.mp4")
        file.outputFileType = .mp4
        let state = Recording()
        let output = SCRecordingOutput(configuration: file, delegate: state)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        var handled = ""
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("demo-stop").path) {
            if let command = try? String(contentsOf: dir.appendingPathComponent("backdrop-request"), encoding: .utf8), handled != command {
                handled = command
                scene.scene = command.components(separatedBy: "-").last!
                backing.display()
                try await Task.sleep(for: .milliseconds(650))
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
                try png.write(to: dir.appendingPathComponent("theme-" + command + ".png"), options: .atomic)
            } else { try await Task.sleep(for: .milliseconds(80)) }
        }
        backing.orderOut(nil)
        try await stream.stopCapture()
        _ = await Task.detached { state.done.wait(timeout: .now() + 5) == .success }.value
    }
}
