import XCTest
@testable import WeiBei
@testable import WeiBeiCore

final class MarkdownAttachmentGCTests: XCTestCase {
    private let gracePeriod: TimeInterval = 24 * 60 * 60

    func testSweepPreservesDraftAndDiskReferencesAndNeverDeletesAfterTrashFailure() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let assets = root.appendingPathComponent(".weibei-assets")
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        let diskNote = root.appendingPathComponent("other.md")
        try "<img src='.weibei-assets/disk.png'>".write(to: diskNote, atomically: true, encoding: .utf8)
        let draft = assets.appendingPathComponent("图 1.png"), disk = assets.appendingPathComponent("disk.png")
        let orphan = assets.appendingPathComponent("orphan.png"), blocked = assets.appendingPathComponent("blocked.png")
        let trash = root.appendingPathComponent("trashed.png")
        for url in [draft, disk, orphan, blocked] { try Data(url.lastPathComponent.utf8).write(to: url) }

        var attempted = Set<String>()
        sweepOrphanMarkdownAttachments(
            markdownBodies: ["![[.weibei-assets/图%201.png|560]]"], notebookURLsToRead: [diskNote],
            roots: [(assets, ".weibei-assets", false)], now: Date().addingTimeInterval(gracePeriod + 60)
        ) { url in
            attempted.insert(url.lastPathComponent)
            if url.lastPathComponent == blocked.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try fm.moveItem(at: url, to: trash)
            return trash
        }

        XCTAssertEqual(attempted, ["orphan.png", "blocked.png"])
        for url in [draft, disk, blocked] { XCTAssertEqual(try Data(contentsOf: url), Data(url.lastPathComponent.utf8)) }
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
        XCTAssertEqual(try Data(contentsOf: trash), Data(orphan.lastPathComponent.utf8))
    }

    func testEmbeddedImagesKeepLocalFilesButNotRemoteNamesOrUnrelatedLinks() {
        let markdown = """
        ![[ .weibei-assets/图%201.png |560]] ![[b.png#detail|图注]] ![[c.png\\|320]]
        ![[d.png]] [文档](unrelated.png) ![[图#1.png|480]]
        <img data-src="wrong.png" alt="figure src='unrelated.png'"
             src='Attachments/a&amp;b.png'>
        <IMG SRC=".weibei-assets/E.png"> <img src=F.png>
        <img src="https://example.org/remote.png"> ![[//example.org/remote.png]]
        <img src="data:image/png;base64,AAAA"> ![网页](https://example.org/other.png)
        """
        XCTAssertEqual(MarkdownAttachmentGC.referencedRelativePaths(in: markdown),
                       [".weibei-assets/图 1.png", "b.png", "c.png", "d.png", "图#1.png",
                        "attachments/a&b.png", ".weibei-assets/e.png", "f.png"])
    }

    func testUnfinishedMarkupDoesNotStealAnotherImagesPath() {
        let markdown = """
        ![unfinished
        [普通链接](not-an-image.png)
        ![多行说明](
        .weibei-assets/图#2.png)
        ![[unfinished
        ![[keep.png]] ![图](<.weibei-assets/图 1.png> "说明") ![图](a(2).png)
        <img src="Attachments/photo.png?v=1#top">
        """
        XCTAssertEqual(MarkdownAttachmentGC.referencedRelativePaths(in: markdown),
                       ["keep.png", ".weibei-assets/图 1.png", ".weibei-assets/图#2.png", "a(2).png", "attachments/photo.png"])
    }

    /// 正文仍引用的图片不删，包括实际写入的转义路径。
    func testReferencedAttachmentIsNotCollected() {
        let now = Date()
        let attachment = MarkdownAttachment(src: ".weibei-assets/图 1).png", alt: "图 1)")
        let markdown = """
        前文

        \(MarkdownAttachmentStore.markdownImage(for: attachment))

        后文
        """
        let file = MarkdownAttachmentFile(
            url: URL(fileURLWithPath: "/tmp/.weibei-assets/图 1).png"),
            relativePath: ".weibei-assets/图 1).png",
            timestamp: now.addingTimeInterval(-48 * 60 * 60)
        )
        let doomed = MarkdownAttachmentGC.urlsEligibleForDeletion(
            files: [file],
            referencedRelativePaths: MarkdownAttachmentGC.referencedRelativePaths(
                inMarkdownBodies: [markdown]
            ),
            now: now,
            gracePeriod: gracePeriod
        )
        XCTAssertTrue(doomed.isEmpty)
    }

    /// 全库无引用且超过宽限期的附件才可删。
    func testUnreferencedAttachmentPastGracePeriodIsCollected() {
        let now = Date()
        let orphan = MarkdownAttachmentFile(
            url: URL(fileURLWithPath: "/tmp/.weibei-assets/orphan.png"),
            relativePath: ".weibei-assets/orphan.png",
            timestamp: now.addingTimeInterval(-48 * 60 * 60)
        )
        let kept = MarkdownAttachmentFile(
            url: URL(fileURLWithPath: "/tmp/.weibei-assets/kept.png"),
            relativePath: ".weibei-assets/kept.png",
            timestamp: now.addingTimeInterval(-48 * 60 * 60)
        )
        let markdown = MarkdownAttachmentStore.markdownImage(
            for: MarkdownAttachment(src: ".weibei-assets/kept.png", alt: "kept")
        )
        let doomed = MarkdownAttachmentGC.urlsEligibleForDeletion(
            files: [orphan, kept],
            referencedRelativePaths: MarkdownAttachmentGC.referencedRelativePaths(
                inMarkdownBodies: [markdown]
            ),
            now: now,
            gracePeriod: gracePeriod
        )
        XCTAssertEqual(doomed, [orphan.url])
    }

    /// 无引用但未过宽限期的新图不删，避免编辑中途回收。
    func testUnreferencedAttachmentWithinGracePeriodIsKept() {
        let now = Date()
        let file = MarkdownAttachmentFile(
            url: URL(fileURLWithPath: "/tmp/Attachments/fresh.png"),
            relativePath: "Attachments/fresh.png",
            timestamp: now.addingTimeInterval(-60 * 60)
        )
        let doomed = MarkdownAttachmentGC.urlsEligibleForDeletion(
            files: [file],
            referencedRelativePaths: [],
            now: now,
            gracePeriod: gracePeriod
        )
        XCTAssertTrue(doomed.isEmpty)
    }
}
