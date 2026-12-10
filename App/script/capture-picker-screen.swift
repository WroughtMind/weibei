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

@main enum Capture {
    static func main() async throws {
        guard #available(macOS 15.0, *), CGPreflightScreenCaptureAccess() else { print("Window capture unavailable"); return }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let request = dir.appendingPathComponent("demo-request.json")
        while !FileManager.default.fileExists(atPath: request.path) { try await Task.sleep(for: .milliseconds(200)) }
        let values = try JSONDecoder().decode([Double].self, from: Data(contentsOf: request))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let display = content.displays.first { $0.displayID == CGMainDisplayID() }!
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
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("demo-stop").path) { try await Task.sleep(for: .milliseconds(150)) }
        try await stream.stopCapture()
        _ = await Task.detached { state.done.wait(timeout: .now() + 5) == .success }.value
    }
}
