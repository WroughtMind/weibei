import Foundation

/// 本轮最小定位：正在看哪份、哪一页。调用方把它随用户消息一并写入账本。
public enum NativeTurnLocation {
    public static func block(for request: StudyAgentRequest) -> String? { block(for: request, aliases: nil) }
    public static func displayPage(_ pageIndex: Int) -> Int { pageIndex + 1 }

    static func block(for request: StudyAgentRequest, aliases: NativeStateAliases?) -> String? {
        let t = request.language.text
        var lines: [String] = []
        if let f = request.focus {
            if let v = f.materialTitle?.trimmedNonEmpty { lines.append(t("材料：\(v)", "Material: \(v)")) }
            if let v = f.materialItemID?.trimmedNonEmpty { lines.append(t("材料 ID：\(v)", "Material ID: \(v)")) }
            if let p = f.pageIndex { lines.append(t("页码：\(displayPage(p))", "Page: \(displayPage(p))")) }
            if let v = f.sectionTitle?.trimmedNonEmpty { lines.append(t("章节：\(v)", "Section: \(v)")) }
        }
        if let id = request.projectScope.courseID { lines.append("课程 ID：" + id) }
        if let id = request.focus?.sectionLocationID { lines.append("章节位置：" + id) }
        if let note = request.courseContext.items.first(where: \.isCurrentNote) {
            if let alias = aliases?.noteAlias(for: note.id) { lines.append("笔记 ID：" + alias) }
            lines.append(t("笔记：\(note.title)", "Note: \(note.title)"))
        }
        lines.append(contentsOf: request.visualAssets.map { t("可观察图像 assetID：\($0.id)", "Visible image assetID: \($0.id)") })
        guard !lines.isEmpty else { return nil }
        return ([t("本轮阅读位置（只给定位，不是正文；需要正文时再读取）：", "Current reading location (position only, not the body; read when needed):")] + lines).joined(separator: "\n")
    }
}
