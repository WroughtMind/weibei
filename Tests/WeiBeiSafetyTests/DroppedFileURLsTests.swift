import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import WeiBei

final class DroppedFileURLsTests: XCTestCase {
    private let source = URL(fileURLWithPath: "/tmp/拖入讲义.pdf")

    func testFileAddressAsStringReachesImport() {
        assertDelivered(NSItemProvider(item: source.absoluteString as NSString, typeIdentifier: UTType.fileURL.identifier))
    }

    func testFileAddressAsURLReachesImport() {
        assertDelivered(NSItemProvider(item: source as NSURL, typeIdentifier: UTType.fileURL.identifier))
    }

    func testFileAddressAsDataReachesImport() {
        assertDelivered(NSItemProvider(item: source.dataRepresentation as NSData, typeIdentifier: UTType.fileURL.identifier))
    }

    func testRejectedFileAddressStillCompletesWithFailure() {
        let provider = NSItemProvider(item: "https://example.com/lecture.pdf" as NSString, typeIdentifier: UTType.fileURL.identifier)
        loadDropped([provider]) { result in
            XCTAssertTrue(result.urls.isEmpty)
            XCTAssertTrue(result.securityScopedURLs.isEmpty)
            XCTAssertEqual(result.failures.count, 1)
        }
    }

    func testProviderFailureIsReportedInsteadOfBeingSwallowed() {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(nil, NSError(domain: "DroppedFileURLsTests", code: 1))
            return nil
        }
        loadDropped([provider]) { result in
            XCTAssertTrue(result.urls.isEmpty)
            XCTAssertEqual(result.failures.count, 1)
        }
    }

    func testMixedDropKeepsValidFilesAndReportsRejectedItem() {
        loadDropped([
            NSItemProvider(item: source.absoluteString as NSString, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: "https://example.com" as NSString, typeIdentifier: UTType.fileURL.identifier)
        ]) { result in
            defer { result.securityScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
            XCTAssertEqual(result.urls, [self.source])
            XCTAssertEqual(result.failures.count, 1)
        }
    }

    func testTextReorderingIsNotClaimedAsAFileDrop() {
        XCTAssertFalse(WeiBeiDroppedFileURLs.load([NSItemProvider(object: "pane-id" as NSString)]) { _ in
            XCTFail("Plain text must not enter the file import flow")
        })
    }

    func testInternalWorkspaceDragDoesNotClaimAnExternalTextFile() {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            completion(Data("讲义正文".utf8), nil)
            return nil
        }
        // This is the overlap that made generic String destinations eligible.
        XCTAssertTrue(provider.canLoadObject(ofClass: NSString.self))
        XCTAssertFalse(provider.hasItemConformingToTypeIdentifier(WeiBeiWorkspaceDrag.contentType.identifier))
    }

    func testInternalWorkspaceDragKeepsItsIdentityThroughSystemTransfer() async throws {
        for payload in [WeiBeiWorkspaceDrag.course(UUID()), .item("note-id"), .relationMaterial("material-id")] {
            let provider = NSItemProvider()
            provider.register(payload)
            let received: WeiBeiWorkspaceDrag = try await withCheckedThrowingContinuation { continuation in
                provider.loadTransferable(type: WeiBeiWorkspaceDrag.self) { continuation.resume(with: $0) }
            }
            XCTAssertEqual(received, payload)
        }
    }

    func testTransferredFileUsesExportedBytesInsteadOfProtectedSourceAddress() throws {
        let root = try makeTempDir()
        let (exported, bytes) = try writeTempFile(in: root, name: "传输副本.txt", text: "微信传输的原始内容")
        let metadata = root.appendingPathComponent("无法直接访问/原始讲义.txt")
        let provider = makeFileProvider(type: .plainText) { $0(exported, false, nil) }

        loadTransferred([provider], sourceURLs: [metadata]) { result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertEqual(result.urls.first?.lastPathComponent, metadata.lastPathComponent)
            XCTAssertEqual(result.temporaryDirectories.count, 1)
            if let received = result.urls.first {
                XCTAssertEqual(try? Data(contentsOf: received), bytes)
                XCTAssertEqual(received.deletingLastPathComponent(), result.temporaryDirectories.first)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: metadata.path))
            XCTAssertEqual(try? Data(contentsOf: exported), bytes)
        }
    }

    func testProviderTemporaryFileCanDisappearAfterCallbackWithoutLosingReviewCopy() throws {
        let root = try makeTempDir()
        let (source, bytes) = try writeTempFile(in: root, name: "临时传输.txt", text: "必须在提供器回调内保留")
        let provider = EphemeralFileProvider(source: source)

        loadTransferred([provider], sourceURLs: [source], autoRelease: false) { result in
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            XCTAssertEqual(result.urls.first.flatMap { try? Data(contentsOf: $0) }, bytes)
            let directories = result.temporaryDirectories
            result.release()
            XCTAssertTrue(directories.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        }
    }

    func testTransferredProviderFailureCompletesWithoutStaging() {
        let provider = makeFileProvider(type: .plainText) { $0(nil, false, NSError(domain: "DroppedFileURLsTests", code: 2)) }
        loadTransferred([provider], sourceURLs: [source], autoRelease: false) { result in
            XCTAssertTrue(result.urls.isEmpty)
            XCTAssertTrue(result.temporaryDirectories.isEmpty)
            XCTAssertEqual(result.failures.count, 1)
        }
    }

    func testTransferredFolderPreservesFilesAndOriginalDirectory() throws {
        let root = try makeTempDir()
        let (sourceFile, bytes) = try writeTempFile(in: root, name: "讲义.txt", text: "文件夹中的内容")
        let provider = makeFileProvider(type: .folder, options: .openInPlace) { $0(root, true, nil) }
        let metadata = URL(fileURLWithPath: "/protected/课程文件夹", isDirectory: true)

        loadTransferred([provider], sourceURLs: [metadata]) { result in
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertEqual(result.urls.first?.lastPathComponent, metadata.lastPathComponent)
            XCTAssertEqual(result.urls.first.flatMap { try? Data(contentsOf: $0.appendingPathComponent("讲义.txt")) }, bytes)
            XCTAssertEqual(try? Data(contentsOf: sourceFile), bytes)
        }
    }

    func testTransferredHTMLRetainsLocalImageBeforeLeavingProviderContext() throws {
        let root = try makeTempDir()
        let original = "<html><body><img src=\"asset.png\"></body></html>"
        let (page, _) = try writeTempFile(in: root, name: "网页.html", text: original)
        try Data([1, 2, 3]).write(to: root.appendingPathComponent("asset.png"))
        let provider = makeFileProvider(type: .html, options: .openInPlace) { $0(page, true, nil) }

        loadTransferred([provider], sourceURLs: [page]) { result in
            XCTAssertTrue(result.failures.isEmpty)
            let received = result.urls.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            XCTAssertTrue(received?.contains("data:image/png;base64,") == true)
            XCTAssertEqual(try? String(contentsOf: page, encoding: .utf8), original)
        }
    }

    func testAddressOnlyProviderReceivesAccessibleLocalFile() throws {
        let root = try makeTempDir()
        let (source, bytes) = try writeTempFile(in: root, name: "桌面讲义.txt", text: "本地文件地址来源")
        let provider = NSItemProvider(item: source as NSURL, typeIdentifier: UTType.fileURL.identifier)

        loadTransferred([provider], sourceURLs: [source]) { result in
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertEqual(result.urls.first.flatMap { try? Data(contentsOf: $0) }, bytes)
            XCTAssertEqual(try? Data(contentsOf: source), bytes)
        }
    }

    func testAddressOnlyFolderPreservesTreeAndCleansReviewCopy() throws {
        let root = try makeTempDir()
        let (file, bytes) = try writeTempFile(in: root, name: "讲义.txt", text: "文件夹资料")
        let provider = NSItemProvider(item: root.absoluteString as NSString, typeIdentifier: UTType.fileURL.identifier)

        loadTransferred([provider], sourceURLs: [root], autoRelease: false) { result in
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertEqual(result.urls.first.flatMap { try? Data(contentsOf: $0.appendingPathComponent("讲义.txt")) }, bytes)
            let directories = result.temporaryDirectories
            result.release()
            XCTAssertTrue(directories.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
            XCTAssertEqual(try? Data(contentsOf: file), bytes)
        }
    }

    func testFailedExportDoesNotReadAnAddressRepresentationInstead() throws {
        let root = try makeTempDir()
        let (file, _) = try writeTempFile(in: root, name: "未交出的讲义.txt", text: "不能使用来源信息代替失败的传输")
        let provider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        provider.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [], visibility: .all) { completion in
            completion(nil, false, CocoaError(.fileReadNoPermission))
            return nil
        }

        loadTransferred([provider], sourceURLs: [file], autoRelease: false) { result in
            XCTAssertTrue(result.urls.isEmpty)
            XCTAssertTrue(result.temporaryDirectories.isEmpty)
            XCTAssertEqual(result.failures.count, 1)
        }
    }

    func testDelayedFileRepresentationDoesNotRequireAnExistingSourceAddress() throws {
        let root = try makeTempDir()
        let file = root.appendingPathComponent("松手后生成.txt")
        let bytes = Data("拖放时尚不存在的文件".utf8)
        let provider = makeFileProvider(type: .plainText, suggestedName: file.lastPathComponent) { completion in
            do { try bytes.write(to: file); completion(file, false, nil) }
            catch { completion(nil, false, error) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        loadTransferred([provider], sourceURLs: []) { result in
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertEqual(result.urls.first?.lastPathComponent, file.lastPathComponent)
            XCTAssertEqual(result.urls.first.flatMap { try? Data(contentsOf: $0) }, bytes)
        }
    }

    func testMixedDelayedAndAddressFilesKeepTheirOwnNamesAndBytes() throws {
        let root = try makeTempDir()
        let (exported, bytes) = try writeTempFile(in: root, name: "系统导出临时副本", text: "延迟导出的文本讲义")
        let (address, addressBytes) = try writeTempFile(in: root, name: "现有资料.pdf", text: "独立地址来源内容")
        let delayed = makeFileProvider(type: .plainText, suggestedName: "延迟讲义.txt") { $0(exported, false, nil) }
        let local = NSItemProvider(item: address as NSURL, typeIdentifier: UTType.fileURL.identifier)

        loadTransferred([delayed, local], sourceURLs: [address]) { result in
            XCTAssertTrue(result.failures.isEmpty)
            XCTAssertEqual(result.urls.map(\.lastPathComponent), ["延迟讲义.txt", "现有资料.pdf"])
            XCTAssertEqual(result.urls.map { try? Data(contentsOf: $0) }, [bytes, addressBytes])
        }
    }

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func writeTempFile(in dir: URL, name: String, text: String) throws -> (URL, Data) {
        let url = dir.appendingPathComponent(name)
        let data = Data(text.utf8)
        try data.write(to: url)
        return (url, data)
    }

    private func makeFileProvider(
        type: UTType,
        options: NSItemProviderFileOptions = [],
        suggestedName: String? = nil,
        deliver: @escaping (@escaping (URL?, Bool, Error?) -> Void) -> Void
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = suggestedName
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: options, visibility: .all) { completion in
            deliver(completion)
            return nil
        }
        return provider
    }

    private func loadDropped(
        _ providers: [NSItemProvider],
        file: StaticString = #filePath,
        line: UInt = #line,
        verify: @escaping (WeiBeiDroppedFileResult) -> Void
    ) {
        let completed = expectation(description: "Dropped files loaded")
        XCTAssertTrue(WeiBeiDroppedFileURLs.load(providers) { result in
            verify(result)
            completed.fulfill()
        }, file: file, line: line)
        wait(for: [completed], timeout: 3)
    }

    private func loadTransferred(
        _ providers: [NSItemProvider],
        sourceURLs: [URL],
        autoRelease: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line,
        verify: @escaping (WeiBeiDroppedFileResult) -> Void
    ) {
        let completed = expectation(description: "Transferred files loaded")
        XCTAssertTrue(WeiBeiDroppedFileURLs.loadTransferredFiles(providers, sourceURLs: sourceURLs) { result in
            defer { if autoRelease { result.release() } }
            verify(result)
            completed.fulfill()
        }, file: file, line: line)
        wait(for: [completed], timeout: 5)
    }

    private func assertDelivered(_ provider: NSItemProvider, file: StaticString = #filePath, line: UInt = #line) {
        loadDropped([provider], file: file, line: line) { result in
            defer { result.securityScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
            XCTAssertEqual(result.urls, [self.source], file: file, line: line)
            XCTAssertTrue(result.failures.isEmpty, file: file, line: line)
        }
    }
}

private final class EphemeralFileProvider: NSItemProvider, @unchecked Sendable {
    let source: URL
    init(source: URL) {
        self.source = source
        super.init()
        registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            completion(Data(), nil)
            return nil
        }
    }
    override func loadInPlaceFileRepresentation(
        forTypeIdentifier typeIdentifier: String,
        completionHandler: @escaping (URL?, Bool, Error?) -> Void
    ) -> Progress {
        completionHandler(source, false, nil)
        try? FileManager.default.removeItem(at: source)
        return Progress(totalUnitCount: 1)
    }
}
