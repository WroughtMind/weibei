import AppKit
import PDFKit
import SwiftUI
import WeiBeiCore
import XCTest
@testable import WeiBei

final class PDFReaderOpenSafetyTests: XCTestCase {
    func testPageInputDoesNotClampInvalidNumbers() {
        XCTAssertEqual(PDFPageJumpPlan.inputIndex(" 1 ", count: 8), 0)
        XCTAssertEqual(PDFPageJumpPlan.inputIndex("8", count: 8), 7)
        for invalid in ["", "-1", "0", "9", "1.5", "三", "999999999999999999999999999999"] {
            XCTAssertNil(PDFPageJumpPlan.inputIndex(invalid, count: 8))
        }
        XCTAssertNil(PDFPageJumpPlan.inputIndex("1", count: 0))
    }

    func testOutlineIncludesNestedDestinationsAndSkipsBrokenLinks() throws {
        let doc = PDFDocument()
        for i in 0..<3 { doc.insert(PDFPage(), at: i) }
        XCTAssertTrue(ReaderPDFChapter.read(doc).isEmpty)
        let root = PDFOutline(), group = PDFOutline(), section = PDFOutline(), next = PDFOutline(), broken = PDFOutline()
        doc.outlineRoot = root
        group.label = "第一部分"
        root.insertChild(group, at: 0)
        section.label = "示例"
        group.insertChild(section, at: 0)
        let target = PDFDestination(page: try XCTUnwrap(doc.page(at: 1)), at: CGPoint(x: 50, y: 220))
        section.action = PDFActionGoTo(destination: target)
        broken.label = "空书签"
        root.insertChild(broken, at: 1)
        next.label = "示例"
        root.insertChild(next, at: 2)
        next.destination = PDFDestination(page: try XCTUnwrap(doc.page(at: 2)), at: .zero)
        let chapters = ReaderPDFChapter.read(doc)
        XCTAssertEqual(chapters.map(\.title), ["第一部分", "示例", "示例"])
        XCTAssertEqual(chapters.map(\.level), [0, 1, 0])
        XCTAssertEqual(chapters.map(\.pageIndex), [1, 1, 2])
        XCTAssertEqual(chapters.first?.point, target.point)
        XCTAssertEqual(Set(chapters.map(\.id)).count, 3)
    }

    @MainActor
    func testPDFSwitchDoesNotWriteReaderStateDuringLayout() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("first.pdf"), second = dir.appendingPathComponent("second.pdf")
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        XCTAssertTrue(document.write(to: first))
        document.insert(PDFPage(), at: 1)
        XCTAssertTrue(document.write(to: second))

        var layingOut = false
        let loaded = expectation(description: "Replacement PDF published its actual page count")
        loaded.assertForOverFulfill = false
        func reader(_ url: URL) -> PDFReaderRepresentable {
            PDFReaderRepresentable(
                url: url, browseMode: .scroll, onRestorationFinished: { _, _, _ in },
                appearanceMode: .paper, adaptsDocumentColors: false,
                pageIndex: Binding(get: { 0 }, set: { _ in XCTAssertFalse(layingOut, "page index written during layout") }),
                pageCount: Binding(get: { 0 }, set: { count in
                    XCTAssertFalse(layingOut, "page count written during layout")
                    if count == 2 { loaded.fulfill() }
                }),
                railTargetPageIndex: .constant(nil),
                onSelectableTextChange: { _ in XCTAssertFalse(layingOut, "text availability written during layout") },
                onSelectionChange: { _, _, _, _ in }
            )
        }
        layingOut = true
        let host = NSHostingView(rootView: reader(first))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        host.layoutSubtreeIfNeeded()
        host.rootView = reader(second)
        host.layoutSubtreeIfNeeded()
        layingOut = false
        await fulfillment(of: [loaded], timeout: 5)
        withExtendedLifetime(host) {}
    }

    @MainActor
    func testCrossPageSelectionRetainsBothPagesAndRemarkGeometryRefreshes() throws {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        text.string = "A complete selected passage on this page."
        let document = try XCTUnwrap(PDFDocument(data: text.dataWithPDF(inside: text.bounds)))
        let first = try XCTUnwrap(document.page(at: 0))
        document.insert(try XCTUnwrap(first.copy() as? PDFPage), at: 1)
        let selection = try XCTUnwrap(document.selectionForEntireDocument)
        let anchor = PDFReaderRepresentable.Coordinator.lineAnchor(for: selection, in: document, pageIndex: 0)
        XCTAssertEqual(Set(anchor.rectsByPage.keys), [0, 1])
        var activatedAsk: String?
        let coordinator = PDFReaderRepresentable.Coordinator(
            pageIndex: .constant(0), pageCount: .constant(2),
            onSelectableTextChange: { _ in }, onSelectionChange: { _, _, _, _ in }, onAskUnderlineActivate: { id, _ in activatedAsk = id }
        )
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        view.document = document
        view.layoutDocumentView()
        coordinator.applyAskUnderlines([(id: "ask", text: selection.string ?? "", anchor: SelectionDocumentAnchor(pdf: anchor))], in: view)
        XCTAssertFalse(first.annotations.isEmpty)
        XCTAssertFalse(document.page(at: 1)!.annotations.isEmpty)
        let line = try XCTUnwrap(anchor.lineRects.first).cgRect
        XCTAssertTrue(coordinator.handleSelectionMarkClick(at: view.convert(CGPoint(x: line.midX, y: line.midY), from: first), in: view))
        XCTAssertEqual(activatedAsk, "ask", "A remark miss must still allow opening a question underline")
        coordinator.applyRemarkMarks([(id: "remark", anchor: SelectionDocumentAnchor(pdf: anchor), text: "")], in: view)
        XCTAssertEqual(coordinator.remarkHits.count, 1)
        XCTAssertEqual(coordinator.remarkHits[0].pageIndex, 1)
        let original = coordinator.remarkHits[0].hitBounds
        let moved = PDFSelectionAnchor(pageIndex: 1, lineRects: [SelectionRect(x: 50, y: 150, width: 120, height: 15)])
        coordinator.applyRemarkMarks([(id: "remark", anchor: SelectionDocumentAnchor(pdf: moved), text: "")], in: view)
        XCTAssertNotEqual(coordinator.remarkHits[0].hitBounds, original)
        let recordID = UUID()
        coordinator.applyRemarkMarks([(id: recordID.uuidString, anchor: SelectionDocumentAnchor(pdf: moved), text: "")], in: view)
        coordinator.setActiveRemark(recordID.uuidString, in: view)
        coordinator.handleRemarkMarkHover(at: .zero, in: view)
        XCTAssertTrue(document.page(at: 1)!.annotations.contains { $0.userName == PDFReaderRepresentable.Coordinator.remarkMarkHoverMarker }, "The active passage must stay highlighted while reading its remark")
        let request = ExcerptRevealRequest(recordID: recordID)
        coordinator.revealRemark(request, in: view)
        XCTAssertTrue(view.currentPage === document.page(at: 1))
        view.go(to: first)
        coordinator.revealRemark(request, in: view)
        XCTAssertTrue(view.currentPage === first, "Refreshing the same reveal must not take over scrolling")
    }

    func testNativeTextScanDoesNotRequireMainThread() {
        let document = PDFDocument()
        for _ in 0..<8 {
            document.insert(PDFPage(), at: document.pageCount)
        }
        let indexes = PDFReaderOpenSafety.nativeTextPageIndexes(in: document)
        XCTAssertTrue(indexes.isEmpty)
        XCTAssertEqual(
            PDFReaderOpenSafety.ocrCandidatePageIndexes(in: document).count,
            8
        )
    }

    @MainActor
    func testReaderPDFViewDoesNotExposeAccessibilityChildren() {
        let view = PDFView()
        PDFReaderOpenSafety.disableAccessibilityTree(on: view)
        XCTAssertFalse(view.isAccessibilityElement())
        XCTAssertNil(view.accessibilityChildren())
    }

    func testPageHasNativeTextMatchesExtractedString() {
        let blank = PDFPage()
        XCTAssertFalse(PDFReaderOpenSafety.pageHasNativeText(blank))
    }

    func testScannedTitleRetainsIdeographMergedIntoNeighbour() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "scanned-autumn-title", withExtension: "pdf"))
        let document = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.numberOfCharacters, 0)
        guard case let .text(recognized) = PDFOCRTextExtractor.supplementalText(from: page, pageIndex: 0) else {
            return XCTFail("Expected selectable text on the scanned page")
        }
        XCTAssertEqual(recognized.lines.first?.text, "秋天的颜色")
    }

    func testImageSelectionUsesTheDisplayedCropAndRotation() {
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 400, height: 600), for: .mediaBox)
        let crop = CGRect(x: 40, y: 80, width: 300, height: 420)
        page.setBounds(crop, for: .cropBox)
        let leftHalf = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        XCTAssertEqual(PDFOCRPageGeometry(page: page).pageRect(for: leftHalf),
                       CGRect(x: 40, y: 80, width: 150, height: 420))
        page.rotation = 90
        let rotated = PDFOCRPageGeometry(page: page).pageRect(for: leftHalf)
        XCTAssertEqual(rotated.minX, crop.minX, accuracy: 0.001)
        XCTAssertEqual(rotated.minY, crop.minY, accuracy: 0.001)
        XCTAssertEqual(rotated.width, crop.width, accuracy: 0.001)
        XCTAssertEqual(rotated.height, crop.height / 2, accuracy: 0.001)
    }
}
