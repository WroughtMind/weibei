import SwiftUI
import WeiBeiCore

private func excerptIconButton(_ icon: String, size: CGFloat = 28, label: String, help: String? = nil, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: icon) }.buttonStyle(WeiBeiIconButtonStyle(size: size)).help(help ?? label).accessibilityLabel(Text(label))
}

private func excerptMenu<Content: View>(_ icon: String, label: String, @ViewBuilder content: () -> Content) -> some View {
    Menu(content: content) { Image(systemName: icon).foregroundStyle(WeiBeiTheme.secondaryInk) }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(WeiBeiIconButtonStyle(size: 28)).accessibilityLabel(Text(label))
}

struct ExcerptBookButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    var itemID: String? = nil
    var body: some View {
        excerptIconButton("text.book.closed", label: store.ui("摘抄本", "Excerpts"), help: store.ui(itemID == nil ? "摘抄本" : "本篇摘抄", itemID == nil ? "Excerpts" : "Document excerpts")) {
            let record = itemID.flatMap { store.selectionRemarkRecords(forItemID: $0).first }
            store.openExcerptBook(courseID: record.map(store.excerptCourseID(for:)) ?? store.activeCourseID, at: record?.id)
        }
    }
}

struct ExcerptBookView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var showsDocuments = false
    let courseID: UUID?

    private func sourceTitle(_ record: SelectionRemarkRecord?) -> String { record.map { $0.itemID.flatMap(store.item(withID:)).map(store.displayTitle(for:)) ?? $0.ownerTitle } ?? "" }

    var body: some View {
        let sections = Dictionary(grouping: store.excerpts(in: courseID), by: \.excerptSourceKey)
            .map { (key: $0.key, title: sourceTitle($0.value.first), records: $0.value.sorted(by: SelectionRemarkRecord.inDocumentOrder)) }
            .sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
            }
        let entries = sections.flatMap { $0.records.enumerated().map { ($0.offset == 0, $0.element) } }
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(courseID.flatMap(store.course(withID:))?.title ?? store.ui("通用资料", "Common materials")).weiBeiText(20, weight: .medium, design: .serif).lineLimit(1)
                    Spacer()
                    if !sections.isEmpty {
                        excerptIconButton("list.bullet", label: store.ui("文稿目录", "Documents")) { showsDocuments.toggle() }
                            .accessibilityIdentifier("excerpt-directory")
                            .weiBeiChoicePanel(isPresented: $showsDocuments) {
                                WeiBeiChoiceList(choices: sections.map {
                                    WeiBeiChoice(id: $0.key, title: $0.title, detail: store.ui("\($0.records.count) 条摘抄", "\($0.records.count) excerpts"), icon: "doc.text")
                                }, search: store.ui("搜索文稿", "Search documents")) { key in
                                    showsDocuments = false
                                    if let record = sections.first(where: { $0.key == key })?.records.first {
                                        withAnimation(WeiBeiMotion.layout) { proxy.scrollTo(record.id, anchor: .top) }
                                    }
                                }
                            }
                    }
                    excerptIconButton("xmark", size: 30, label: store.ui("关闭摘抄本", "Close excerpts")) { dismiss() }.keyboardShortcut(showsDocuments ? nil : .cancelAction)
                }.padding(.horizontal, 28).padding(.vertical, 18)
                Divider().opacity(0.55)
                if entries.isEmpty {
                    Text(store.ui("还没有摘抄", "No excerpts yet")).weiBeiText(14).foregroundStyle(WeiBeiTheme.tertiaryInk).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(entries, id: \.1.id) { isFirst, record in
                                HStack(alignment: .top, spacing: 28) {
                                    Group {
                                        if isFirst { Text(sourceTitle(record)).weiBeiText(12.5, weight: .medium).lineSpacing(5).foregroundStyle(WeiBeiTheme.secondaryInk).padding(.top, 7) }
                                        else { Color.clear.frame(height: 1) }
                                    }.frame(width: 126, alignment: .leading)
                                    ExcerptBookRow(record: record, selected: store.excerptBookTargetRecordID == record.id).frame(maxWidth: .infinity, alignment: .leading)
                                }.padding(.top, isFirst ? 36 : 26).id(record.id)
                            }
                        }.padding(.horizontal, 28).padding(.bottom, 40)
                    }.onAppear { if let target = store.excerptBookTargetRecordID { proxy.scrollTo(target, anchor: .center) } }
                }
            }
        }
        .frame(minWidth: 640, idealWidth: 800, maxWidth: 920, minHeight: 440, idealHeight: 640)
        .foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paper)
        .accessibilityLabel(Text(store.ui("摘抄本", "Excerpts"))).accessibilityIdentifier("course-excerpt-book")
    }
}

private struct ExcerptBookRow: View {
    @EnvironmentObject private var store: WorkspaceStore
    let record: SelectionRemarkRecord, selected: Bool
    @State private var ui = (editing: false, hovering: false)
    @FocusState private var menuFocused: Bool

    var body: some View {
        let missingSource = record.itemID.flatMap(store.item(withID:)).map { store.fileMissingSinceByItemID[$0.id] != nil } ?? true
        let actions = Group {
            Button(store.ui("回到原文", "View source")) { store.openExcerptSource(record) }.disabled(missingSource)
            Button(store.ui("插入到当前笔记", "Insert into current note")) { store.insertExcerptIntoCurrentNote(record) }
            Button(store.ui("编辑批注", "Edit remark")) { ui.editing = true }
            Button(role: .destructive) { store.deleteExcerpt(record.id) } label: { Text(store.ui("删除", "Delete")) }
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                Text(record.selectionText).weiBeiText(18, design: .serif).lineSpacing(7).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                excerptMenu("ellipsis", label: store.ui("摘抄操作", "Excerpt actions")) { actions }.focused($menuFocused).opacity(ui.hovering || menuFocused ? 1 : 0)
            }
            if ui.editing { ExcerptRemarkEditor(record: record) { ui.editing = false } }
            else if !record.remarkText.isEmpty {
                Text(record.remarkText).weiBeiText(13.5).lineSpacing(5).foregroundStyle(WeiBeiTheme.secondaryInk).textSelection(.enabled)
                    .padding(.leading, 13).overlay(alignment: .leading) { Rectangle().fill(WeiBeiTheme.accent.opacity(0.55)).frame(width: 1) }
            }
            if let page = record.documentAnchor?.pdf?.pageIndex {
                Button(store.ui("第 \(page + 1) 页", "Page \(page + 1)")) { store.openExcerptSource(record) }.buttonStyle(.plain).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.tertiaryInk).disabled(missingSource)
            }
        }
        .padding(.vertical, 4).overlay(alignment: .leading) { if selected { Circle().fill(WeiBeiTheme.accent).frame(width: 5, height: 5).offset(x: -18) } }
        .contentShape(Rectangle()).onHover { ui.hovering = $0 }.contextMenu { actions }
    }
}

struct ExcerptRemarkPopover: View {
    @EnvironmentObject private var store: WorkspaceStore
    let record: SelectionRemarkRecord, close: () -> Void
    @State private var ui = (editing: false, textHeight: CGFloat(24))

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if ui.editing { ExcerptRemarkEditor(record: record) { ui.editing = false } }
            else {
                ScrollView {
                    Text(record.remarkText.isEmpty ? store.ui("已摘抄", "Excerpt saved") : record.remarkText)
                        .weiBeiText(14).lineSpacing(5).foregroundStyle(record.remarkText.isEmpty ? WeiBeiTheme.secondaryInk : WeiBeiTheme.ink)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.textHeight = $0 }
                }.frame(height: min(max(ui.textHeight, 24), 240))
            }
            HStack(spacing: 3) {
                excerptIconButton("text.book.closed", label: store.ui("在摘抄本中查看", "Show in excerpts")) { store.openExcerptBook(courseID: store.excerptCourseID(for: record), at: record.id) }
                Spacer()
                if !ui.editing { excerptIconButton("pencil", label: store.ui("编辑批注", "Edit remark")) { ui.editing = true } }
                excerptIconButton("xmark", label: store.ui("关闭", "Close"), action: close)
            }
        }.padding(14).frame(width: 340).accessibilityIdentifier("excerpt-remark-preview")
    }
}

private struct ExcerptRemarkEditor: View {
    @EnvironmentObject private var store: WorkspaceStore
    let record: SelectionRemarkRecord, finish: () -> Void
    @State private var draft: String
    @State private var status = (saving: false, failed: false)

    init(record: SelectionRemarkRecord, finish: @escaping () -> Void) { (self.record, self.finish, _draft) = (record, finish, State(initialValue: record.remarkText)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SelectionRemarkField(text: $draft) {
                guard !status.saving else { return }
                status.saving = true
                Task { @MainActor in
                    let saved = await store.updateExcerptRemark(record.id, text: draft)
                    status = (false, !saved)
                    if saved { finish() }
                }
            }.disabled(status.saving)
            HStack {
                Button(store.ui("取消", "Cancel"), action: finish).disabled(status.saving).buttonStyle(.plain)
                if status.failed { Text(store.ui("尚未保存，请重试", "Not saved; retry")).foregroundStyle(WeiBeiTheme.failure) }
            }.weiBeiText(11).foregroundStyle(WeiBeiTheme.secondaryInk)
        }.weiBeiOnExitCommand(perform: finish)
    }
}
