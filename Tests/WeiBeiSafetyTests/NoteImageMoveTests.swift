import Foundation
import XCTest
@testable import WeiBei
import WeiBeiCore

@MainActor
final class NoteImageMoveTests: XCTestCase {
    private func fixture(_ root: URL) async throws -> (WorkspaceStore, UUID, UUID) {
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
        let store = WorkspaceStore(workspaceDirectory: root.appendingPathComponent("Workspace"), courseProjectMutationHook: { stage in
            if stage == .beforeCourseFileWorkspaceSave, FileManager.default.fileExists(atPath: root.appendingPathComponent("block-save").path) {
                throw CocoaError(.fileWriteUnknown)
            }
        }, contentSourceTrashMover: { source in
            let target = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: source, to: target)
            return target
        }, startsCourseFileMaintenance: false)
        let library = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try await store.configureCourseLibraryAsync(at: library)
        let a = try await store.createCourseInLibraryAsync(title: "甲")
        let b = try await store.createCourseInLibraryAsync(title: "乙")
        return (store, a, b)
    }

    private func image(_ name: String, _ byte: UInt8, in base: URL) throws -> URL {
        let target = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([byte]).write(to: target)
        return target
    }

    func testMoveThenPromoteAndReturnPreservesReferencesAndSharedFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, a, b) = try await fixture(root)
        let text = """
        ![配图](.weibei-assets/plot.png "说明")
        ![[.weibei-assets/plot.png|240]]
        <img width="320" src=".weibei-assets/plot.png">
        ![远程](https://example.org/plot.png)
        """
        let result = await store.createCourseNotebookNote(courseID: a, title: "观察", markdown: text, revealInWorkspace: false)
        let id = try XCTUnwrap(result)
        let old = try XCTUnwrap(store.item(withID: id)?.url)
        let original = try image(".weibei-assets/plot.png", 1, in: old.deletingLastPathComponent())
        let sibling = await store.createCourseNotebookNote(courseID: a, title: "共用", markdown: text, revealInWorkspace: false)
        let other = try XCTUnwrap(sibling)
        let destination = try XCTUnwrap(store.courseRootURL(for: b)).appendingPathComponent(CourseOwnedFileRole.note.directoryName)
        let existing = try image(".weibei-assets/plot.png", 2, in: destination)
        let moved = try await store.moveCourseOwnedItem(itemID: id, toCourseID: b)
        let movedURL = try XCTUnwrap(moved.item.url)
        let rewritten = text.replacingOccurrences(of: ".weibei-assets/plot.png", with: ".weibei-assets/plot%202.png")
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), rewritten)
        XCTAssertEqual(try Data(contentsOf: original), Data([1]))
        XCTAssertEqual(try Data(contentsOf: existing), Data([2]))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(".weibei-assets/plot 2.png")), Data([1]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(store.item(withID: other)?.url), encoding: .utf8), text)
        let common = try XCTUnwrap(store.courseLibraryRootURL).appendingPathComponent(CourseOwnedFileRole.note.commonDirectoryName)
        _ = try image(".weibei-assets/plot 2.png", 3, in: common)
        try await store.promoteCourseOwnedItemToCommon(itemID: id, conflictResolution: .cancel)
        let shared = try XCTUnwrap(store.item(withID: id)?.url)
        XCTAssertTrue(try String(contentsOf: shared, encoding: .utf8).contains("plot%202%202.png"))
        XCTAssertEqual(try Data(contentsOf: common.appendingPathComponent(".weibei-assets/plot 2 2.png")), Data([1]))
        let returned = try await store.moveCommonItemIntoCourse(itemID: id, courseID: a)
        let final = try XCTUnwrap(returned.item.url)
        XCTAssertEqual(try Data(contentsOf: final.deletingLastPathComponent().appendingPathComponent(".weibei-assets/plot 2 2.png")), Data([1]))
        XCTAssertEqual(store.courseIDs(for: id), [a])
    }

    func testUnsafeOrMissingImageLeavesOriginalNoteInPlace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, a, b) = try await fixture(root)
        let text = "![图](.weibei-assets/photo.png)"
        let result = await store.createCourseNotebookNote(courseID: a, title: "测试", markdown: text, revealInWorkspace: false)
        let id = try XCTUnwrap(result)
        let old = try XCTUnwrap(store.item(withID: id)?.url)
        let folder = old.deletingLastPathComponent().appendingPathComponent(".weibei-assets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for link in [false, true] {
            if link {
                let external = try image("external.png", 8, in: root)
                try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("photo.png"), withDestinationURL: external)
            }
            do {
                _ = try await store.moveCourseOwnedItem(itemID: id, toCourseID: b)
                XCTFail("引用的本地图片不可用时应停止移动")
            } catch {}
            XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), text)
            XCTAssertEqual(store.courseIDs(for: id), [a])
        }
    }

    func testInterruptedMoveDoesNotRemoveOriginalOrCommitNewPath() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, a, b) = try await fixture(root)
        let text = "![图片](.weibei-assets/figure.png)"
        let result = await store.createCourseNotebookNote(courseID: a, title: "图片", markdown: text, revealInWorkspace: false)
        let id = try XCTUnwrap(result)
        let original = try XCTUnwrap(store.item(withID: id)?.url)
        let image = try image(".weibei-assets/figure.png", 5, in: original.deletingLastPathComponent())
        try Data().write(to: root.appendingPathComponent("block-save"))
        do {
            _ = try await store.moveCourseOwnedItem(itemID: id, toCourseID: b)
            XCTFail("提交被中断时不应报告成功")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteUnknown) }
        XCTAssertEqual(store.item(withID: id)?.url, original)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), text)
        XCTAssertEqual(try Data(contentsOf: image), Data([5]))
        XCTAssertEqual(store.courseIDs(for: id), [a])
    }

    func testSharingKeepsTheCommonImageNextToTheNote() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, a, b) = try await fixture(root)
        let text = MarkdownAttachmentStore.markdownImage(for: MarkdownAttachment(src: ".weibei-assets/graph (1).png", alt: "曲线"))
        let result = await store.createCourseNotebookNote(courseID: a, title: "共享笔记", markdown: text, revealInWorkspace: false)
        let id = try XCTUnwrap(result)
        let original = try XCTUnwrap(store.item(withID: id)?.url)
        let source = try image(".weibei-assets/graph (1).png", 9, in: original.deletingLastPathComponent())
        try await store.shareCourseOwnedItem(itemID: id, withCourseID: b)
        let shared = try XCTUnwrap(store.item(withID: id)?.url)
        XCTAssertEqual(Set(store.courseIDs(for: id)), [a, b])
        XCTAssertEqual(try Data(contentsOf: source), Data([9]))
        let sharedImage = shared.deletingLastPathComponent().appendingPathComponent(".weibei-assets/graph (1).png")
        XCTAssertEqual(try Data(contentsOf: sharedImage), Data([9]))
        XCTAssertEqual(try String(contentsOf: shared, encoding: .utf8), "![曲线](.weibei-assets/graph%20%281%29.png)")
    }

    func testWorkspaceDraftMovesIntoCourseWithoutOverwritingImage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, a, _) = try await fixture(root)
        let original = try image("Files/Attachments/a b.png", 7, in: store.workspaceDirectory)
        let dest = try XCTUnwrap(store.courseRootURL(for: a)).appendingPathComponent(CourseOwnedFileRole.note.directoryName)
        _ = try image(".weibei-assets/a b.png", 7, in: dest)
        let result = try await store.courseProjectFileWorker.relocatingImages(in: "![图](Attachments/a%20b.png)", from: nil, to: dest, workspace: store.workspaceDirectory)
        XCTAssertEqual(result, "![图](.weibei-assets/a%20b.png)")
        XCTAssertEqual(try Data(contentsOf: original), Data([7]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.appendingPathComponent(".weibei-assets").path), ["a b.png"])
    }
}
