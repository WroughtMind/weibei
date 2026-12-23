import ImageIO
import XCTest
import UniformTypeIdentifiers
import WebKit
@testable import WeiBei
@testable import WeiBeiCore

private final class RecordingURLSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    init(request: URLRequest) { self.request = request }
    var received = Data(), callbackCount = 0
    var onFinish: (() -> Void)?
    func didReceive(_ response: URLResponse) { callbackCount += 1 }
    func didReceive(_ data: Data) { callbackCount += 1; received.append(data) }
    func didFinish() { callbackCount += 1; onFinish?() }
    func didFailWithError(_ error: Error) { callbackCount += 1; onFinish?() }
}

final class MarkdownResourceSafetyTests: XCTestCase {
    func testRootedImageReadRejectsOversizeAndSymlinkEscape() throws {
        let fixture = try makeFixtureDirectory()
        let root = fixture.appendingPathComponent("course", isDirectory: true)
        let assets = root.appendingPathComponent("assets", isDirectory: true)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let allowed = assets.appendingPathComponent("allowed.png")
        try Data([1, 2, 3]).write(to: allowed)
        XCTAssertEqual(try CourseProjectFileWorker.readBoundedRegularFile(at: allowed, inside: root, maximumByteCount: 3), Data([1, 2, 3]))
        XCTAssertThrowsError(try CourseProjectFileWorker.readBoundedRegularFile(at: allowed, inside: root, maximumByteCount: 2))

        let secret = outside.appendingPathComponent("secret.png")
        try Data([9]).write(to: secret)
        let leafLink = assets.appendingPathComponent("leaf.png")
        try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: secret)
        XCTAssertThrowsError(try CourseProjectFileWorker.readBoundedRegularFile(at: leafLink, inside: root, maximumByteCount: 3))

        let directoryLink = root.appendingPathComponent("linked-assets")
        try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: outside)
        XCTAssertThrowsError(
            try CourseProjectFileWorker.readBoundedRegularFile(at: directoryLink.appendingPathComponent("secret.png"), inside: root, maximumByteCount: 3)
        )
    }

    func testCourseMarkdownReadRejectsFilePastExistingTextBudget() async throws {
        let fixture = try makeFixtureDirectory()
        let markdownURL = fixture.appendingPathComponent("oversized.md")
        XCTAssertTrue(FileManager.default.createFile(atPath: markdownURL.path, contents: nil))
        let handle = try FileHandle(forWritingTo: markdownURL)
        try handle.truncate(atOffset: UInt64(CourseProjectFileWorker.markdownMaximumByteCount + 1))
        try handle.close()
        let identity = try XCTUnwrap(CourseProjectFileWorker.identity(at: markdownURL))

        do {
            _ = try await CourseProjectFileWorker().readMarkdown(at: markdownURL, expectedIdentity: identity)
            XCTFail("oversized Markdown should not be loaded")
        } catch CourseProjectFileWorkerError.fileTooLarge {
            // Expected: the bounded reader rejects before allocating the file.
        }
    }

    func testRemoteImageRequestAllowsPublicHTTPSWithoutAmbientCredentials() throws {
        let request = try XCTUnwrap(MarkdownImageSchemeHandler.sanitizedRemoteRequest(for: try XCTUnwrap(URL(string: "https://8.8.8.8/image.png"))))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/*")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
        XCTAssertFalse(request.httpShouldHandleCookies)

        for value in [
            "http://8.8.8.8/image.png",
            "https://127.0.0.1/image.png",
            "https://10.0.0.1/image.png",
            "https://169.254.169.254/latest/meta-data",
            "https://[::1]/image.png",
            "https://user:password@8.8.8.8/image.png"
        ] {
            XCTAssertNil(MarkdownImageSchemeHandler.sanitizedRemoteRequest(for: try XCTUnwrap(URL(string: value))), value)
        }
    }

    @MainActor
    func testChangingDocumentDuringAnImageReadKeepsOriginalRootsAndHonorsStop() async throws {
        let root = try makeFixtureDirectory(), next = try makeFixtureDirectory()
        let data = try encodeFrames(type: .png, images: [makeImage(width: 8, height: 6)])
        let source = root.appendingPathComponent("illustration.png")
        try data.write(to: source)
        let handler = MarkdownImageSchemeHandler(), web = WKWebView()
        func open(_ directory: URL) {
            handler.update(markdownBaseURLString: directory.absoluteString, attachmentDirectory: nil, appearanceMode: .paper, interfaceLanguage: .chinese)
        }
        open(root)
        var parts = try XCTUnwrap(URLComponents(string: "weibeiimage://resource"))
        parts.queryItems = [URLQueryItem(name: "src", value: source.absoluteString)]
        let request = URLRequest(url: try XCTUnwrap(parts.url))
        let stopped = RecordingURLSchemeTask(request: request), kept = RecordingURLSchemeTask(request: request)
        let finished = expectation(description: "pending image completes")
        kept.onFinish = { finished.fulfill() }
        handler.webView(web, start: stopped)
        handler.webView(web, stop: stopped)
        handler.webView(web, start: kept)
        open(next)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(kept.received, data)
        let outside = await handler.validatedLocalImageURL(source: source.absoluteString)
        XCTAssertNil(outside)
        XCTAssertEqual(stopped.callbackCount, 0)
    }

    @MainActor
    func testRemoteImageSessionInvalidationBreaksDelegateRetention() async throws {
        var components = URLComponents()
        components.scheme = "weibeiimage"
        components.host = "resource"
        components.queryItems = [URLQueryItem(name: "src", value: "https://8.8.8.8:65535/image.png")]
        let task = RecordingURLSchemeTask(request: URLRequest(url: try XCTUnwrap(components.url)))
        var handler: MarkdownImageSchemeHandler? = MarkdownImageSchemeHandler()
        weak var weakHandler = handler
        handler?.webView(WKWebView(), start: task)

        for _ in 0..<100 {
            if handler?.hasActiveRemoteSession == true { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(handler?.hasActiveRemoteSession == true)

        handler?.invalidate()
        handler?.invalidate()
        handler = nil
        for _ in 0..<100 {
            if weakHandler == nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(weakHandler)
    }

    func testClipboardImagesPreservePNGAndConvertTIFFWithoutOverwriting() throws {
        let root = try makeFixtureDirectory()
        let frame = try makeImage(width: 80, height: 50)
        let png = try encodeFrames(type: .png, images: [frame])
        let tiff = try encodeFrames(type: .tiff, images: [frame])
        func paste(_ data: Data) throws -> URL {
            let a = try MarkdownAttachmentStore.saveClipboardImage(data, attachmentDirectory: root, markdownBaseURLString: root.absoluteString)
            return root.appendingPathComponent(a.src)
        }
        let first = try paste(png), second = try paste(tiff)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), png)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(second as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        XCTAssertThrowsError(try paste(Data([0, 1, 2])))
    }

    @MainActor
    func testImageSaveFollowsMovedNoteButNeverAnotherDocument() async throws {
        let root = try makeFixtureDirectory()
        let source = root.appendingPathComponent("a"), target = root.appendingPathComponent("b")
        let dest = target.appendingPathComponent(".weibei-assets")
        let png = try encodeFrames(type: .png, images: [try makeImage(width: 9, height: 6)])
        let other = try encodeFrames(type: .png, images: [try makeImage(width: 2, height: 3)])
        let existing = try MarkdownAttachmentStore.saveClipboardImage(other, attachmentDirectory: dest, markdownBaseURLString: target.absoluteString)
        let session = NoteEditingSession(documentID: "note")
        let editor = RichMarkdownEditorView(
            documentID: "note", markdown: "", command: .constant(nil), editingSession: session,
            markdownBaseURL: source, attachmentDirectory: source.appendingPathComponent(".weibei-assets"),
            onSelectionChange: { _, _ in }, onAskAgentWithSelection: { _, _ in }
        )
        for switched in [false, true] {
            let coordinator = editor.makeCoordinator()
            let written = expectation(description: "Original folder received the image")
            let resume = DispatchSemaphore(value: 0)
            let saving = Task {
                await coordinator.saveImageForCurrentNote { directory, base in
                    let image = try MarkdownAttachmentStore.saveClipboardImage(png, attachmentDirectory: directory, markdownBaseURLString: base)
                    if base == source.absoluteString {
                        written.fulfill()
                        guard resume.wait(timeout: .now() + 3) == .success else { throw CocoaError(.fileWriteUnknown) }
                    }
                    return image
                }
            }
            await fulfillment(of: [written], timeout: 3)
            if switched { session.replaceDocument(with: "other") }
            coordinator.parent.markdownBaseURL = target
            coordinator.parent.attachmentDirectory = dest
            resume.signal()
            let result = await saving.value
            if switched {
                XCTAssertNil(result)
            } else {
                let saved = try XCTUnwrap(result).get()
                XCTAssertNotEqual(saved.src, existing.src)
                XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(saved.src)), png)
            }
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(existing.src)), other)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path).count, 2)
        }
    }

    func testAttachmentStoreRejectsOversizedImageBeforeWriting() throws {
        let fixture = try makeFixtureDirectory()
        XCTAssertThrowsError(
            try saveAttachment(in: fixture, data: Data(count: MarkdownAttachmentStore.maximumImageByteCount + 1), name: "large.png", mime: "image/png")
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.appendingPathComponent("attachments").path))
    }

    func testAttachmentStoreCountsEveryFrameAtItsActualSize() throws {
        let data = try encodeFrames(type: .tiff, images: [try makeImage(width: 1, height: 1), try makeImage(width: 4, height: 4)])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(MarkdownAttachmentStore.largestFramePixelCount(source), 16)
    }

    func testAttachmentStoreDownscalesOversizedStillImage() throws {
        let fixture = try makeFixtureDirectory()
        let pixels = try encodeFrames(
            type: .jpeg,
            images: [try makeImage(width: 8_064, height: 6_048)],
            frameProperties: [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        let saved = try saveAttachment(in: fixture, data: pixels, name: "iphone.heic", mime: "image/jpeg")
        let stored = try Data(contentsOf: fixture.appendingPathComponent(saved.src))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(stored as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try XCTUnwrap((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue)
        let height = try XCTUnwrap((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue)
        XCTAssertLessThanOrEqual(max(width, height), MarkdownAttachmentStore.downscaledImageLongEdge)
        XCTAssertTrue(saved.src.hasSuffix(".jpg"))
        XCTAssertLessThanOrEqual(stored.count, MarkdownAttachmentStore.maximumImageByteCount)
    }

    func testAttachmentStoreKeepsLongAnimationWhenEachFrameFits() async throws {
        let fixture = try makeFixtureDirectory()
        let frame = try makeImage(width: 2_000, height: 2_000)
        let data = try encodeFrames(type: .gif, images: Array(repeating: frame, count: 11))
        let saved = try saveAttachment(in: fixture, data: data, name: "long.gif", mime: "image/gif")
        XCTAssertTrue(saved.src.hasSuffix(".gif"))
        let stored = try Data(contentsOf: fixture.appendingPathComponent(saved.src))
        XCTAssertEqual(stored, data)
        XCTAssertEqual(
            MarkdownAttachmentStore.validatedImageMIMEType(data: stored, suggestedMIMEType: "image/gif", allowsSVG: false),
            "image/gif"
        )
        let loaded = await loadViaSchemeHandler(source: saved.src, in: fixture)
        XCTAssertEqual(loaded, stored)
    }

    func testStoredMultiFrameImageAboveStillImageBudgetLoadsThroughSchemeHandler() async throws {
        let fixture = try makeFixtureDirectory()
        let frame = try makeImage(width: 3_000, height: 1_000)
        let data = try encodeFrames(
            type: .tiff,
            images: [frame, frame],
            frameProperties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]] as CFDictionary
        )
        XCTAssertGreaterThan(data.count, MarkdownAttachmentStore.maximumImageByteCount)
        let saved = try saveAttachment(in: fixture, data: data, name: "pages.tiff", mime: "image/tiff")
        let loaded = await loadViaSchemeHandler(source: saved.src, in: fixture)
        XCTAssertEqual(loaded, data)
    }

    func testAttachmentStoreRasterizesSVGToPNG() throws {
        let fixture = try makeFixtureDirectory()
        let svg = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="24" height="12">\
        <rect width="24" height="12" fill="red"/></svg>
        """.utf8)
        let saved = try saveAttachment(in: fixture, data: svg, name: "diagram.svg", mime: "image/svg+xml")
        XCTAssertTrue(saved.src.hasSuffix(".png"))
        let stored = try Data(contentsOf: fixture.appendingPathComponent(saved.src))
        XCTAssertEqual(Array(stored.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    func testAttachmentStoreRejectsUndecodableImage() throws {
        let fixture = try makeFixtureDirectory()
        XCTAssertThrowsError(try saveAttachment(in: fixture, data: Data([0x00, 0x01, 0x02, 0x03]), name: "broken.png", mime: "image/png"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.appendingPathComponent("attachments").path))
    }

    // MARK: - Helpers

    private func saveAttachment(in fixture: URL, data: Data, name: String, mime: String) throws -> MarkdownAttachment {
        try MarkdownAttachmentStore.save(
            data: data, originalName: name, mime: mime,
            attachmentDirectory: fixture.appendingPathComponent("attachments"),
            markdownBaseURLString: fixture.absoluteString
        )
    }

    private func loadViaSchemeHandler(source: String, in fixture: URL) async -> Data? {
        let handler = MarkdownImageSchemeHandler()
        handler.update(
            markdownBaseURLString: URL(fileURLWithPath: fixture.path, isDirectory: true).absoluteString,
            attachmentDirectory: fixture.appendingPathComponent("attachments"),
            appearanceMode: .paper, interfaceLanguage: .chinese
        )
        return await withCheckedContinuation { continuation in
            handler.loadImage(source: source) { continuation.resume(returning: $0) }
        }
    }

    private func encodeFrames(type: UTType, images: [CGImage], frameProperties: CFDictionary? = nil) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil))
        for image in images { CGImageDestinationAddImage(destination, image, frameProperties) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    private func makeFixtureDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("weibei-markdown-resource-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
