import AppKit
import SwiftUI
import XCTest
@testable import WeiBei
import WeiBeiCore

final class ReaderExperienceSafetyTests: XCTestCase {
    func testPDFPageJumpKeepsBrowseMode() {
        let scroll = PDFPageJumpPlan.resolve(targetPageIndex: 3, pageCount: 10, browseMode: .scroll)
        XCTAssertEqual(scroll.browseMode, .scroll)
        XCTAssertEqual(scroll.pageIndex, 3)
        XCTAssertEqual(scroll.railTargetPageIndex, 3)

        let page = PDFPageJumpPlan.resolve(targetPageIndex: 99, pageCount: 4, browseMode: .page)
        XCTAssertEqual(page.browseMode, .page)
        XCTAssertEqual(page.pageIndex, 3)
        XCTAssertNil(page.railTargetPageIndex)

        let clamped = PDFPageJumpPlan.resolve(targetPageIndex: -2, pageCount: 4, browseMode: .scroll)
        XCTAssertEqual(clamped.browseMode, .scroll)
        XCTAssertEqual(clamped.pageIndex, 0)
    }

    func testPDFRestorationConfirmsOnlyMatchingRequestAtTargetPage() {
        let request = makeRestorationRequest(pageIndex: 89, materialID: "material-a", path: "/tmp/a.pdf")
        XCTAssertEqual(
            PDFPageRestorationEventResolution.resolve(activeRequest: request, requestAtEvent: request, reportedPageIndex: 0, pageCount: 90),
            .retry
        )
        XCTAssertEqual(
            PDFPageRestorationEventResolution.resolve(activeRequest: request, requestAtEvent: request, reportedPageIndex: 89, pageCount: 90),
            .confirm
        )
    }

    func testPDFRestorationIgnoresDelayedOrReplacedRequestEvents() {
        let completed = makeRestorationRequest(pageIndex: 89, materialID: "material-a", path: "/tmp/a.pdf")
        let replacement = makeRestorationRequest(pageIndex: 12, materialID: "material-b", path: "/tmp/b.pdf")

        XCTAssertEqual(
            PDFPageRestorationEventResolution.resolve(activeRequest: nil, requestAtEvent: completed, reportedPageIndex: 0, pageCount: 90),
            .ignore,
            "确认后才送达的第 1 页回报不能覆盖已恢复页"
        )
        XCTAssertEqual(
            PDFPageRestorationEventResolution.resolve(activeRequest: replacement, requestAtEvent: completed, reportedPageIndex: 89, pageCount: 90),
            .ignore,
            "旧请求回报不能确认或覆盖新请求"
        )
    }

    func testPDFPageChangePublishesRealScrollAfterRestorationCompletes() {
        XCTAssertEqual(
            PDFPageRestorationEventResolution.resolve(activeRequest: nil, requestAtEvent: nil, reportedPageIndex: 35, pageCount: 90),
            .publish
        )
    }

    func testMissingPDFPageCannotBecomeTheLastReadingPosition() {
        XCTAssertEqual(PDFPageRestorationEventResolution.resolve(activeRequest: nil, requestAtEvent: nil,
            reportedPageIndex: NSNotFound, pageCount: 65), .ignore)
    }

    func testPDFRestorationAbandonsAfterTwoFailedJumpsAndResetsForNewLoad() {
        let requestID = UUID()
        let document = NSObject()
        let firstLoad = makeLoadIdentity(document, generation: 1, path: "/tmp/a.pdf")
        var state = PDFPageRestorationAttemptState()

        XCTAssertEqual(state.resolve(requestID: requestID, loadIdentity: firstLoad, currentPageIndex: 0, targetPageIndex: 89, userInitiated: false), .jump)
        XCTAssertEqual(state.resolve(requestID: requestID, loadIdentity: firstLoad, currentPageIndex: 0, targetPageIndex: 89, userInitiated: false), .jump)
        XCTAssertEqual(state.resolve(requestID: requestID, loadIdentity: firstLoad, currentPageIndex: 0, targetPageIndex: 89, userInitiated: false), .abandon)
        XCTAssertEqual(state.attemptCount, 2)
        XCTAssertEqual(
            PDFPageRestorationEventResolution.resolve(activeRequest: nil, requestAtEvent: nil, reportedPageIndex: 7, pageCount: 90),
            .publish,
            "失败收口后真实页必须恢复正常发布"
        )

        let reloaded = makeLoadIdentity(document, generation: 2, path: "/tmp/a.pdf")
        XCTAssertEqual(state.resolve(requestID: requestID, loadIdentity: reloaded, currentPageIndex: 0, targetPageIndex: 89, userInitiated: false), .jump)
        XCTAssertEqual(state.attemptCount, 1)
        XCTAssertEqual(state.resolve(requestID: requestID, loadIdentity: reloaded, currentPageIndex: 89, targetPageIndex: 89, userInitiated: false), .confirm)
    }

    func testPDFRestorationCancelsOnlyForExplicitUserInput() {
        let document = NSObject()
        let load = makeLoadIdentity(document, generation: 1, path: "/tmp/a.pdf")
        var state = PDFPageRestorationAttemptState()
        let requestID = UUID()

        XCTAssertEqual(
            state.resolve(requestID: requestID, loadIdentity: load, currentPageIndex: 0, targetPageIndex: 89, userInitiated: false),
            .jump,
            "程序跳页产生的页变不能伪装成用户取消"
        )
        XCTAssertEqual(
            state.resolve(requestID: requestID, loadIdentity: load, currentPageIndex: 0, targetPageIndex: 89, userInitiated: true),
            .abandon
        )
    }

    func testPDFRestorationRequestRequiresCurrentMaterialURLAndRequestID() {
        let requestID = UUID()
        let request = makeRestorationRequest(pageIndex: 89, requestID: requestID, materialID: "material-a", path: "/tmp/folder/../a.pdf")

        XCTAssertTrue(request.matches(materialID: "material-a", documentURL: URL(fileURLWithPath: "/tmp/a.pdf"), requestID: requestID))
        XCTAssertFalse(request.matches(materialID: "material-b", documentURL: URL(fileURLWithPath: "/tmp/a.pdf"), requestID: requestID))
        XCTAssertFalse(
            request.matches(materialID: "material-a", documentURL: URL(fileURLWithPath: "/tmp/b.pdf"), requestID: requestID),
            "同一资料编号换了文件也不能确认旧请求"
        )
        XCTAssertFalse(request.matches(materialID: "material-a", documentURL: URL(fileURLWithPath: "/tmp/a.pdf"), requestID: UUID()))
    }

    func testPDFPageEventLoadIdentityRejectsOldDocumentOrGeneration() {
        let documentA = NSObject()
        let documentB = NSObject()
        let event = makeLoadIdentity(documentA, generation: 4, path: "/tmp/a.pdf")

        XCTAssertEqual(event, makeLoadIdentity(documentA, generation: 4, path: "/tmp/a.pdf"))
        XCTAssertNotEqual(event, makeLoadIdentity(documentB, generation: 4, path: "/tmp/a.pdf"))
        XCTAssertNotEqual(event, makeLoadIdentity(documentA, generation: 5, path: "/tmp/a.pdf"))
        XCTAssertNotEqual(event, makeLoadIdentity(documentA, generation: 4, path: "/tmp/b.pdf"))
    }

    func testTextMaterialFallsBackToGB18030() {
        let lecture = "利率讲义：复利"
        let gb18030 = lecture.data(using: ReaderView.gb18030TextEncoding)
        XCTAssertEqual(gb18030.flatMap(ReaderView.decodeTextMaterial), lecture)
        XCTAssertEqual(ReaderView.decodeTextMaterial(Data("UTF-8 讲义".utf8)), "UTF-8 讲义")
    }

    func testCopiedReferenceOmitsSectionLocationID() {
        XCTAssertEqual(
            WorkspaceStore.userFacingReferenceTitle("课件，章节标识：ppt/slides/slide2.xml#p0，章节：第 1 页"),
            "课件，章节：第 1 页"
        )
        XCTAssertEqual(
            WorkspaceStore.userFacingReferenceTitle("Slides, section id: word/document.xml, section: Intro"),
            "Slides, section: Intro"
        )
        XCTAssertEqual(WorkspaceStore.userFacingReferenceTitle("课堂笔记"), "课堂笔记")
    }

    @MainActor
    func testCaptureReaderTabsVisualReview() throws {
        guard let directory = ProcessInfo.processInfo.environment["WEIBEI_READER_TAB_SNAPSHOTS"] else {
            throw XCTSkip("Opt-in visual review of the READ material tabs")
        }
        NSApplication.shared.setActivationPolicy(.prohibited)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let store = WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: true, startsCourseFileMaintenance: false)
        let docs = [
            StudyItem(id: "doc-linalg", title: "Linear Algebra Done Right (4th ed.)", subtitle: "高等代数 · PDF", kind: .pdf, urlPath: nil, isSample: false),
            StudyItem(id: "doc-short", title: "1.pdf", subtitle: "高等代数 · PDF", kind: .pdf, urlPath: nil, isSample: false),
            StudyItem(id: "doc-svd", title: "第二章：奇异值分解讲义", subtitle: "高等代数 · Markdown", kind: .markdown, urlPath: nil, isSample: false),
            StudyItem(id: "doc-slides", title: "Week 06 · Fourier Slides", subtitle: "信号分析 · PPT", kind: .pptx, urlPath: nil, isSample: false)
        ]
        store.importedItems = docs
        store.openContextualItem(docs[0].id, kind: .material)
        store.updateReaderPageIndex(141)
        store.openContextualItem(docs[1].id, kind: .material)
        store.updateReaderPageIndex(0)
        store.openContextualItem(docs[2].id, kind: .material)
        store.updateReaderHTMLLocation(id: "sec-2-3", title: "§2.3 Eckart–Young，章节标识：sec-2-3", reason: "scroll")
        store.openContextualItem(docs[3].id, kind: .material)
        store.updateReaderHTMLLocation(id: "slide-18", title: "第 18 / 32 页，章节标识：slide-18", reason: "scroll")
        store.selectReaderTab(docs[0].id)

        let cases: [(name: String, mode: WeiBeiAppearanceMode, pinReadBar: Bool)] = [
            ("read-resting", .paper, false),
            ("read-tabs-paper", .paper, true),
            ("read-tabs-inkstone", .inkstone, true)
        ]
        for testCase in cases {
            WeiBeiThemeRuntime.mode = testCase.mode
            store.appearanceMode = testCase.mode
            let host = NSHostingView(rootView: TwoPaneTabReviewFixture(
                store: store, readWidth: 540, totalWidth: 860, pinReadBar: testCase.pinReadBar
            ))
            host.frame = NSRect(x: 0, y: 0, width: 860, height: 260)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let outURL = URL(fileURLWithPath: directory).appendingPathComponent(testCase.name + ".png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: outURL)
            XCTAssertFalse(window.isVisible)
            window.contentView = nil
        }
    }

    // MARK: - Helpers

    private func makeRestorationRequest(
        pageIndex: Int,
        requestID: UUID = UUID(),
        materialID: String,
        path: String
    ) -> PDFPageRestorationRequest {
        PDFPageRestorationRequest(
            pageIndex: pageIndex, requestID: requestID, materialID: materialID, documentURL: URL(fileURLWithPath: path)
        )
    }

    private func makeLoadIdentity(_ document: NSObject, generation: Int, path: String) -> PDFDocumentLoadIdentity {
        PDFDocumentLoadIdentity(
            documentIdentifier: ObjectIdentifier(document), generation: generation, documentURL: URL(fileURLWithPath: path)
        )
    }
}

private struct TwoPaneTabReviewFixture: View {
    @ObservedObject var store: WorkspaceStore
    let readWidth: CGFloat
    let totalWidth: CGFloat
    let pinReadBar: Bool

    var body: some View {
        let mode = store.appearanceMode
        let secondary = Color(weiBeiNativeColor: WeiBeiNativePalette.secondaryInk(for: mode))
        let accent = Color(weiBeiNativeColor: WeiBeiNativePalette.accent(for: mode))
        let hairline = Color(weiBeiNativeColor: WeiBeiNativePalette.hairline(for: mode))

        HStack(spacing: 0) {
            paneColumn(
                tag: "READ PANE · \(store.selectedMaterialItem?.kind.label(language: .chinese) ?? "")",
                heading: store.selectedMaterialItem?.id == "doc-short"
                    ? "1.pdf"
                    : "7.14 The Real Spectral Theorem",
                body: "Suppose V is a finite-dimensional real inner product space and T is a self-adjoint operator on V. Then V has an orthonormal basis consisting of eigenvectors of T.",
                width: readWidth,
                horizontalPadding: 26
            )
            .overlay(alignment: .top) {
                ImmersiveHoverTitleView(
                    mark: "READ", title: store.currentReferenceTitle,
                    appearanceMode: mode, isPinned: pinReadBar, readerTabs: store.readerTabMaterials
                ) {
                    HStack(spacing: 8) {
                        ContextualContentListButton(kind: .material)
                        Text("已问 · 2")
                            .weiBeiText(11, weight: .semibold).foregroundStyle(accent.opacity(0.9))
                            .padding(.horizontal, 8).frame(height: 22)
                            .background(Color(weiBeiNativeColor: WeiBeiNativePalette.accentSoft(for: mode)), in: Capsule())
                        Image(systemName: "eyeglasses")
                            .weiBeiText(12).foregroundStyle(secondary).frame(width: 22, height: 22)
                    }
                }
            }

            Rectangle().fill(hairline).frame(width: 1)

            paneColumn(
                tag: "NOTE PANE · 顶部基准对照",
                heading: "谱定理的几何直觉与正交投影分解",
                body: "自伴算子的特征值都是实数，属于不同特征值的特征向量相互正交。",
                width: max(180, totalWidth - readWidth - 1),
                horizontalPadding: 24
            )
        }
        .frame(width: totalWidth, height: 260)
        .overlay(alignment: .top) { Rectangle().fill(hairline).frame(height: 1) }
        .environmentObject(store)
        .environment(\.weiBeiTextScale, 1.0)
        .preferredColorScheme(mode.colorScheme)
    }

    private func paneColumn(tag: String, heading: String, body: String, width: CGFloat, horizontalPadding: CGFloat) -> some View {
        let mode = store.appearanceMode
        return VStack(alignment: .leading, spacing: 10) {
            Text(tag).weiBeiText(10, weight: .semibold).foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.tertiaryInk(for: mode)))
            Text(heading).font(.system(size: 17, weight: .semibold, design: .serif)).foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.ink(for: mode)))
            Rectangle().fill(Color(weiBeiNativeColor: WeiBeiNativePalette.accent(for: mode)).opacity(0.55)).frame(width: 48, height: 1)
            Text(body).weiBeiText(13).lineSpacing(5).foregroundStyle(Color(weiBeiNativeColor: WeiBeiNativePalette.secondaryInk(for: mode)))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalPadding).padding(.top, 28)
        .frame(width: width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: mode)))
    }
}
