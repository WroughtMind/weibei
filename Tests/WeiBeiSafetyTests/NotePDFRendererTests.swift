import PDFKit
import XCTest
@testable import WeiBei

final class NotePDFRendererTests: XCTestCase {
    @MainActor
    func testExportWaitsForColdMermaidRendering() async throws {
        let source = NotePDFSource(
            title: "Mermaid",
            markdown: """
                ```mermaid
                sequenceDiagram
                    participant Reader
                    participant Editor
                    Reader->>Editor: DiagramReady
                ```
                """,
            baseURL: nil,
            attachments: nil
        )
        let options = NotePDFOptions(theme: .paper, textScale: 1)

        let result = try await NotePDFRenderer().render(source, options: options, language: .english)
        let document = try XCTUnwrap(PDFDocument(data: result.data))
        let page = try XCTUnwrap(document.page(at: 0))
        let text = try XCTUnwrap(page.string)
        // The source block also prints this label. A second occurrence is the diagram.
        XCTAssertEqual(text.components(separatedBy: "DiagramReady").count, 3, text)
        XCTAssertFalse(text.contains("Rendering Mermaid diagram"), text)
    }

    @MainActor
    func testPreviewIdentifiesMissingImagesAndKeepsLongTableCells() async throws {
        let rows = String(repeating: "跨页的内容仍然需要上下文。", count: 72)
        let source = NotePDFSource(title: "A5", markdown: """
            ![图一](missing-image-for-export.png)

            | 项目 | 说明 |
            | --- | --- |
            | 甲 | **\(rows)ENDOFROW** |
            | 乙 | 1000 Hz |

            ![图二](missing-image-for-export-2.png)

            FinalSentence
            """, baseURL: nil, attachments: nil)
        var options = NotePDFOptions(theme: .paper, textScale: 1.5)
        options.paper = .a5
        let result = try await NotePDFRenderer().render(source, options: options, language: .chinese)
        let doc = try XCTUnwrap(PDFDocument(data: result.data))
        let missing = result.issues.filter { $0.kind == .image }.map(\.page)
        XCTAssertEqual(missing.count, 2)
        XCTAssertEqual(missing.first, 0)
        XCTAssertGreaterThan(try XCTUnwrap(missing.last), 0)
        XCTAssertLessThan(try XCTUnwrap(missing.last), doc.pageCount)
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined()
        XCTAssertTrue(text.contains("1000"))
        XCTAssertTrue(text.contains("FinalSentence"))
        XCTAssertGreaterThan(text.components(separatedBy: "说明").count, 2)
    }

    @MainActor
    func testExportPreservesTableAndLongParagraphAcrossPhysicalPages() async throws {
        let rows = (0..<40).map { "| Row\($0)End | 跨页表格 |" }.joined(separator: "\n")
        let paragraph = (0..<30).map {
            "Part\($0)End " + String(repeating: "文字可以从 PDF 中选择。", count: 5)
        }.joined(separator: " ")
        let source = NotePDFSource(
            title: "FileOnlyTitle",
            markdown: """
                ## 导出检查

                | 记录 | 内容 |
                | --- | --- |
                \(rows)

                \(paragraph)

                [来源](https://example.org/)
                """,
            baseURL: nil,
            attachments: nil
        )
        var options = NotePDFOptions(theme: .paper, textScale: 1)
        options.paper = .a5
        options.landscape = true

        let result = try await NotePDFRenderer().render(source, options: options, language: .chinese)
        let document = try XCTUnwrap(PDFDocument(data: result.data))
        XCTAssertGreaterThan(document.pageCount, 1)
        XCTAssertTrue(result.issues.isEmpty)
        let pages = (0..<document.pageCount).compactMap(document.page(at:))
        let text = pages.compactMap(\.string).joined(separator: "\n")
        XCTAssertFalse(text.contains(source.title), "The filename must not become an extra heading")
        for token in (0..<40).map({ "Row\($0)End" }) + (0..<30).map({ "Part\($0)End" }) {
            XCTAssertEqual(text.components(separatedBy: token).count, 2, token)
        }
        for (index, page) in pages.enumerated() {
            if let text = page.string, text.contains("Row") {
                XCTAssertTrue(text.contains("记录") && text.contains("内容"), "Every table page needs its headings")
            }
            XCTAssertEqual(page.bounds(for: .mediaBox).width, options.pageSize.width, accuracy: 0.1)
            XCTAssertEqual(page.bounds(for: .mediaBox).height, options.pageSize.height, accuracy: 0.1)
            XCTAssertTrue(page.string?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("\n\(index + 1)") == true)
        }
        let links = pages.flatMap(\.annotations).compactMap { ($0.action as? PDFActionURL)?.url }
        XCTAssertTrue(links.contains(URL(string: "https://example.org/")!))
    }
}
