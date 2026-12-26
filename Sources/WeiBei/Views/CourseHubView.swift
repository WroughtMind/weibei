import Foundation
import SwiftUI
import WeiBeiCore

/// Quiet course landing page: resume reading first, then browse recent course content.
struct CourseHubView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let search: String
    @Binding var selectedMaterialID: String?
    @Binding var selectedNoteID: String?
    @Binding var selectedSessionID: UUID?
    let isCompact: Bool
    let openRecords: () -> Void
    let importMaterials: () -> Void
    let importNotes: () -> Void
    let createNote: () -> Void

    @State private var showsAllContent = false
    @State private var searchResults: [GlobalSearchHit] = []
    @State private var isSearching = false
    @State private var searchAvailability: CourseDocumentIndexAvailability = .ready
    @State private var searchRetryToken = 0
    @State private var currentCourseOnly = false
    @State private var courseEntryPresentation: CourseProjectEntryPresentation?

    private var courseID: UUID? { store.courseWorkspaceCourseID }
    private var materials: [StudyItem] { courseID.map(store.courseMaterials(in:)) ?? [] }
    private var notes: [StudyItem] { courseID.map(store.courseNotes(in:)) ?? [] }
    private var sessions: [StudySession] {
        courseID.map { store.sessionsTouchingCourse($0).sorted { $0.updatedAt > $1.updatedAt } } ?? []
    }
    private var cleanedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchTaskID: String { "\(courseID?.uuidString ?? "")|\(currentCourseOnly)|\(cleanedSearch)|\(searchRetryToken)" }

    private var continueReading: (item: StudyItem, location: StudyLocation?)? {
        guard let courseID else { return nil }
        if let loc = store.courseResumePoint(for: courseID)?.materialLocation,
           let item = materials.first(where: { $0.id == loc.itemID }) { return (item, loc) }
        return materials.max(by: { contentDate(for: $0, courseID: courseID) < contentDate(for: $1, courseID: courseID) }).map { ($0, nil) }
    }

    private var continueConversation: StudySession? {
        guard let courseID, let chatID = store.courseResumePoint(for: courseID)?.chatID else { return nil }
        return sessions.first { $0.id == chatID && $0.relatedCourseIDs.contains(courseID) && $0.hasChatHistory }
    }

    private var recentEntries: [CourseHomeEntry] {
        guard let courseID else { return [] }
        let makeItem: (StudyItem, Bool) -> CourseHomeEntry = { item, isNote in
            let date = contentDate(for: item, courseID: courseID)
            let label = isNote ? store.ui("课程笔记", "Course note") : item.kind.label(language: store.interfaceLanguage)
            return CourseHomeEntry(
                id: "\(isNote ? "note" : "material"):\(item.id)", icon: isNote ? "note.text" : item.kind.systemImage,
                title: store.displayTitle(for: item),
                detail: date == .distantPast ? label : "\(label) · \(courseRelativeDate(date, language: store.interfaceLanguage))",
                date: date, selected: isNote ? item.id == selectedNoteID : item.id == selectedMaterialID,
                highlighted: store.recentlyImportedItemIDs.contains(item.id)
            ) {
                if isNote { selectedNoteID = item.id } else { selectedMaterialID = item.id }
                let opened = isNote ? store.openCourseNote(item.id, in: courseID) : store.openCourseMaterial(item.id, in: courseID)
                if !opened { store.revealCourseFolder(containing: item.id, in: courseID) }
            }
        }
        let entries = materials.map { makeItem($0, false) } + notes.map { makeItem($0, true) } + sessions.map { s in
            CourseHomeEntry(id: "chat:\(s.id.uuidString)", icon: "bubble.left.and.text.bubble.right", title: s.title,
                            detail: chatDetail(s), date: s.updatedAt, selected: s.id == selectedSessionID, highlighted: false) {
                selectedSessionID = s.id
                store.continueCourseSession(s.id, expectedCourseID: courseID, expectedScopeNeedsReview: false)
            }
        }
        return entries.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    var body: some View {
        Group { if courseID == nil { coursePickerEmptyState } else { courseHome } }
            .task(id: searchTaskID) { await refreshSearch(for: searchTaskID) }
            .onAppear {
                if selectedMaterialID == nil { selectedMaterialID = materials.first?.id }
                if WeiBeiPerf.isEnabled { DispatchQueue.main.async { store.finishCourseHomePerformanceNavigation() } }
            }
            .onChange(of: courseID) { _, _ in
                (showsAllContent, selectedMaterialID, selectedNoteID, selectedSessionID) = (false, materials.first?.id, nil, nil)
            }
            .onChange(of: materials.map(\.id)) { _, ids in
                if selectedMaterialID == nil || selectedMaterialID.map({ !ids.contains($0) }) == true { selectedMaterialID = ids.first }
            }
            .sheet(item: $courseEntryPresentation) { _ in
                CourseProjectEntrySheet(cancel: { courseEntryPresentation = nil }, openCourse: {
                    courseEntryPresentation = nil
                    store.openCourseSpace($0)
                }).environmentObject(store)
            }
    }

    private var coursePickerEmptyState: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.ui("选择一门课程", "Choose a course")).weiBeiBrandFont(language: store.interfaceLanguage, size: 22, weight: .semibold)
                    Text(store.ui("进入课程后，可以继续阅读并打开这门课里的文稿、笔记与对话。", "Open a course to resume reading and browse its materials, notes, and chats."))
                        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
                if store.courses.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(store.ui("还没有课程", "No courses yet")).weiBeiText(15, weight: .semibold)
                        Text(store.ui("每门课程都有自己的本地项目文件夹，可以容纳多份文稿与笔记。", "Each course has a local project folder for multiple materials and notes."))
                            .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                        createCourseButton
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading).background(WeiBeiTheme.paperRaised.opacity(0.34), in: shape)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.courses) { course in
                            Button { store.openCourseSpace(course.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "book.closed").weiBeiText(15, weight: .medium).foregroundStyle(courseWorkspaceAccent(colorIndex: course.colorIndex)).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(course.title).font(courseTitleDisplayFont(course.title, size: 14, weight: .semibold)).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                                        Text(courseContentCount(for: course.id)).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right").weiBeiText(10.5, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk)
                                }
                                .padding(.horizontal, 14).frame(height: 56).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if course.id != store.courses.last?.id { CourseHairline().padding(.leading, 48) }
                        }
                    }
                    .background(WeiBeiTheme.paperRaised.opacity(0.28), in: shape)
                    .overlay { shape.stroke(WeiBeiTheme.hairline.opacity(0.55), lineWidth: 1) }
                    createCourseButton
                }
            }
            .frame(maxWidth: 560, alignment: .leading).padding(.horizontal, 36).padding(.vertical, 40).frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(WeiBeiTheme.paper)
    }

    private var createCourseButton: some View {
        Button(store.ui("新建课程", "Create course")) { courseEntryPresentation = CourseProjectEntryPresentation() }
            .buttonStyle(WeiBeiTextActionButtonStyle(active: store.courses.isEmpty))
    }

    private var courseHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompact ? 28 : 34) {
                if let courseID, let reason = store.courseRootUnavailableReason(for: courseID) { unavailableCourseRootBanner(reason: reason) }
                continueReadingSection
                courseContentSection
            }
            .frame(maxWidth: isCompact ? .infinity : 1_000, alignment: .leading)
            .padding(.horizontal, isCompact ? 24 : 44).padding(.top, isCompact ? 28 : 42).padding(.bottom, 48)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(WeiBeiTheme.paper)
    }

    private var continueReadingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.ui("继续上次", "Continue where you left off")).weiBeiBrandFont(language: store.interfaceLanguage, size: 22, weight: .semibold).foregroundStyle(WeiBeiTheme.ink)
            if let courseID, let reading = continueReading {
                let available = store.courseMaterialIsAvailable(reading.item.id)
                continueCard(
                    icon: reading.item.kind.systemImage, title: store.displayTitle(for: reading.item),
                    detail: continueReadingDetail(item: reading.item, location: reading.location, available: available),
                    primaryTitle: available ? (reading.location == nil ? store.ui("打开文稿", "Open material") : store.ui("继续阅读", "Continue reading")) : store.ui("找回文稿…", "Find material…"),
                    secondaryTitle: continueConversation == nil ? nil : store.ui("继续对话", "Continue Chat"),
                    secondaryAction: continueConversation == nil ? nil : { _ = store.resumeCourseConversation(courseID) }
                ) {
                    selectedMaterialID = reading.item.id
                    if available, reading.location != nil && store.resumeCourseReading(courseID) { return }
                    if !available || !store.openCourseMaterial(reading.item.id, in: courseID) { store.revealCourseFolder(containing: reading.item.id, in: courseID) }
                }
            } else if let courseID, let conv = continueConversation {
                continueCard(icon: "bubble.left.and.text.bubble.right", title: conv.title, detail: chatDetail(conv), primaryTitle: store.ui("继续对话", "Continue Chat")) {
                    _ = store.resumeCourseConversation(courseID)
                }
            } else {
                continueCard(
                    icon: "doc.badge.plus", title: store.ui("还没有可继续阅读的文稿", "No material to continue yet"),
                    detail: store.ui("把 Word、PPT、PDF、HTML、Markdown 或文本加入这门课。", "Add Word, PowerPoint, PDF, HTML, Markdown, or text to this course."),
                    primaryTitle: store.ui("导入文稿", "Import materials"), compactEmpty: true, action: importMaterials
                )
            }
        }
    }

    private func continueCard(
        icon: String, title: String, detail: String, primaryTitle: String,
        secondaryTitle: String? = nil, secondaryAction: (() -> Void)? = nil, compactEmpty: Bool = false, action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 18) {
            Image(systemName: icon).weiBeiText(22, weight: .regular).foregroundStyle(WeiBeiTheme.accent).frame(width: 46)
            VStack(alignment: .leading, spacing: compactEmpty ? 5 : 6) {
                Text(title).weiBeiText(compactEmpty ? 15 : 18, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).lineLimit(compactEmpty ? nil : 1)
                Text(detail).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(compactEmpty ? nil : 2)
            }
            Spacer(minLength: 18)
            if compactEmpty {
                Button(primaryTitle, action: action).buttonStyle(WeiBeiTextActionButtonStyle(active: true))
            } else {
                HStack(spacing: 10) {
                    Button(primaryTitle, action: action).buttonStyle(CourseHubContinueActionButtonStyle(primary: true)).fixedSize()
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction).buttonStyle(CourseHubContinueActionButtonStyle(primary: false)).fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, compactEmpty ? 20 : 22)
        .frame(maxWidth: .infinity, minHeight: compactEmpty ? 104 : 112, alignment: .leading)
        .background(WeiBeiTheme.paperRaised.opacity(compactEmpty ? 0.32 : 0.36), in: shape)
        .overlay { if !compactEmpty { shape.stroke(WeiBeiTheme.accent.opacity(0.12), lineWidth: 1) } }
    }

    private var courseContentSection: some View {
        let entries = recentEntries
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(cleanedSearch.isEmpty ? store.ui("最近内容", "Recent content") : store.ui("搜索结果", "Search results"))
                    .weiBeiBrandFont(language: store.interfaceLanguage, size: 18, weight: .semibold).foregroundStyle(WeiBeiTheme.ink)
                if !cleanedSearch.isEmpty, !isSearching {
                    Text(store.ui("\(searchResults.count) 项", "\(searchResults.count) results")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
                Spacer(minLength: 0)
                if !cleanedSearch.isEmpty {
                    ForEach([true, false], id: \.self) { scoped in
                        Button(scoped ? store.ui("本课", "This course") : store.ui("全部", "All")) { currentCourseOnly = scoped }
                            .buttonStyle(WeiBeiTextActionButtonStyle(active: currentCourseOnly == scoped))
                            .accessibilityAddTraits(currentCourseOnly == scoped ? .isSelected : [])
                    }
                }
            }
            .padding(.bottom, 12)
            CourseHairline()
            if cleanedSearch.isEmpty {
                recentContent(entries)
                CourseHairline()
                courseLearningOverview
            } else { searchContent }
            CourseHairline()
            if cleanedSearch.isEmpty, entries.count > 3 {
                Button { withAnimation(WeiBeiMotion.visibility(!showsAllContent)) { showsAllContent.toggle() } } label: {
                    HStack(spacing: 8) {
                        Text(showsAllContent ? store.ui("收起全部内容", "Show less") : store.ui("查看全部文稿、笔记与对话记录", "View all materials, notes, and chats"))
                        Image(systemName: showsAllContent ? "chevron.up" : "chevron.down").weiBeiText(9.5, weight: .semibold)
                    }
                    .weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.accent).frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if cleanedSearch.isEmpty {
                importAndCreateActions.padding(.top, 14)
            }
        }
    }

    private var courseLearningOverview: some View {
        let highlights = courseID.map { CourseHomeLearningHighlights(courseID: $0, learningMemoryEntries: store.orderedLearningMemoryEntries(in: .course($0)), studySessions: sessions) }
        let nextAction: (() -> Void)? = courseID.flatMap { id in
            highlights?.nextStepSessionID.map { sid in {
                selectedSessionID = sid
                store.continueCourseSession(sid, expectedCourseID: id, expectedScopeNeedsReview: false)
            } }
        }
        return VStack(spacing: 0) {
            memoryLine(icon: "bookmark", title: store.ui("学习小结", "Learning summary"),
                       text: highlights?.summary?.text ?? store.ui("产生实质学习变化后生成", "Generated after meaningful learning progress"),
                       placeholder: highlights?.summary == nil, id: "course-home-learning-summary", action: highlights?.summary == nil ? nil : openRecords)
            CourseHairline().padding(.leading, 42)
            memoryLine(icon: "flag", title: store.ui("下一步", "Next step"),
                       text: highlights?.nextStepText ?? store.ui("尚无学习建议", "No learning suggestion yet"),
                       placeholder: highlights?.nextStepText == nil, id: "course-home-next-step", action: nextAction)
        }
    }

    private func memoryLine(icon: String, title: String, text: String, placeholder: Bool, id: String, action: (() -> Void)?) -> some View {
        CourseHubRowShell(minHeight: 62, action: action) {
            Image(systemName: icon).weiBeiText(15, weight: .regular).foregroundStyle(WeiBeiTheme.accent).frame(width: 24)
            Text(title).weiBeiText(13, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).frame(width: 104, alignment: .leading)
            Text(text).weiBeiText(12).foregroundStyle(placeholder ? WeiBeiTheme.tertiaryInk : WeiBeiTheme.secondaryInk).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if action != nil { Image(systemName: "chevron.right").weiBeiText(9.5, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk) }
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func recentContent(_ entries: [CourseHomeEntry]) -> some View {
        if entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(store.ui("这门课还没有文稿、笔记或对话。", "This course has no materials, notes, or chats yet.")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                importAndCreateActions
            }
            .padding(.vertical, 18)
        } else {
            let visible = entries.prefix(showsAllContent ? entries.count : 3)
            VStack(spacing: 0) {
                ForEach(visible) { entry in
                    contentRow(icon: entry.icon, title: entry.title, detail: entry.detail, selected: entry.selected, highlighted: entry.highlighted, action: entry.open)
                    if entry.id != visible.last?.id { CourseHairline().padding(.leading, 42) }
                }
            }
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        if isSearching {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(store.ui("正在搜索课程内容…", "Searching course content…")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
            }
            .frame(minHeight: 62)
        } else {
            LazyVStack(spacing: 0) {
                if searchAvailability != .ready {
                    HStack(spacing: 10) {
                        Text(searchAvailability == .indexing
                            ? store.ui("课程资料仍在建立搜索索引，结果可能尚未完整。", "Course materials are still being indexed, so results may be incomplete.")
                            : store.ui("部分资料或对话无法搜索，当前只显示能读取的结果。", "Some materials or chats could not be searched. Showing available results."))
                            .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                        Spacer(minLength: 8)
                        Button(store.ui("重试", "Retry")) { searchRetryToken += 1 }.buttonStyle(WeiBeiTextActionButtonStyle())
                    }
                    .frame(minHeight: 62)
                    if !searchResults.isEmpty { CourseHairline() }
                } else if searchResults.isEmpty {
                    Text(store.ui("没有找到与“\(cleanedSearch)”相关的内容。", "Nothing matched “\(cleanedSearch)”."))
                        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                }
                ForEach(searchResults) { hit in
                    let meta = searchResultMeta(hit.result)
                    contentRow(icon: meta.icon, title: hit.result.title, detail: hit.result.detail, snippet: hit.result.matchedText,
                               courseBadge: hit.isCurrentCourse ? nil : hit.courseTitle, selected: meta.selected) { open(hit) }
                    if hit.id != searchResults.last?.id { CourseHairline().padding(.leading, 42) }
                }
            }
        }
    }

    private func contentRow(
        icon: String, title: String, detail: String, snippet: String? = nil,
        courseBadge: String? = nil, selected: Bool, highlighted: Bool = false, action: @escaping () -> Void
    ) -> some View {
        CourseHubRowShell(verticalPadding: snippet == nil ? 12 : 10, minHeight: snippet == nil ? 58 : 72, selected: selected, highlighted: highlighted, action: action) {
            Image(systemName: icon).weiBeiText(15, weight: .medium).foregroundStyle(selected ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).weiBeiText(13, weight: selected ? .semibold : .medium).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                Text(detail).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1)
                if let snippet, !snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(snippet).weiBeiText(12).foregroundStyle(WeiBeiTheme.tertiaryInk).lineLimit(2)
                }
            }
            Spacer(minLength: 10)
            if let courseBadge {
                Text(courseBadge).weiBeiText(10).foregroundStyle(WeiBeiTheme.tertiaryInk).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(WeiBeiTheme.paperInset.opacity(0.4), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            Image(systemName: "chevron.right").weiBeiText(9.5, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk)
        }
    }

    private var importAndCreateActions: some View {
        HStack(spacing: 10) {
            Button(store.ui("导入文稿", "Import materials"), action: importMaterials).buttonStyle(WeiBeiTextActionButtonStyle(active: materials.isEmpty))
            Button(store.ui("导入笔记", "Import notes"), action: importNotes).buttonStyle(WeiBeiTextActionButtonStyle())
            Button(store.ui("新建笔记", "New note"), action: createNote).buttonStyle(WeiBeiTextActionButtonStyle())
            Spacer(minLength: 0)
        }
    }

    private func unavailableCourseRootBanner(reason: String) -> some View {
        let hasRoot = store.courseLibraryRootURL != nil
        return HStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark").weiBeiText(15, weight: .medium).foregroundStyle(WeiBeiTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.ui("课程文件夹暂时不可用", "Course folder unavailable")).weiBeiText(12, weight: .semibold)
                Text(reason).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(hasRoot ? store.ui("在访达中显示", "Reveal in Finder") : store.ui("重新选择资料库…", "Re-select Library…")) {
                if hasRoot { store.revealCourseLibraryRootInFinder() } else { store.presentCourseLibraryMigrationPicker() }
            }
            .buttonStyle(WeiBeiTextActionButtonStyle(active: true))
        }
        .padding(14).background(WeiBeiTheme.accentSoft.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func refreshSearch(for request: String) async {
        (searchResults, isSearching, searchAvailability) = ([], false, .ready)
        let query = cleanedSearch
        guard let courseID, !query.isEmpty else { return }
        let span = WeiBeiPerf.begin("course.search_to_next_main_queue_proxy")
        isSearching = true
        let outcome = await store.searchAllCourses(currentCourseID: courseID, query: query, currentOnly: currentCourseOnly) { partial in
            guard !Task.isCancelled, request == searchTaskID, store.courseWorkspaceCourseID == courseID else { return }
            (searchResults, searchAvailability, isSearching) = (partial.hits, partial.availability, false)
        }
        guard !Task.isCancelled, request == searchTaskID, store.courseWorkspaceCourseID == courseID else {
            return WeiBeiPerf.end(span, extra: "outcome=superseded scope=global")
        }
        (searchResults, searchAvailability, isSearching) = (outcome.hits, outcome.availability, false)
        guard let span else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                WeiBeiPerf.end(span, extra: "outcome=completed endpoint=next_main_queue_proxy input=manual_ui scope=global results=\(outcome.hits.count)")
                cont.resume()
            }
        }
    }

    private func open(_ hit: GlobalSearchHit) {
        switch hit.result.kind {
        case .material: selectedMaterialID = hit.result.itemID
        case .note: selectedNoteID = hit.result.itemID
        case .chat: selectedSessionID = hit.result.sessionID
        }
        store.openGlobalSearchHit(hit, query: cleanedSearch)
    }

    private func courseContentCount(for courseID: UUID) -> String {
        let m = store.courseMaterials(in: courseID).count, n = store.courseNotes(in: courseID).count, s = store.sessionsTouchingCourse(courseID).count
        return store.ui("文稿 \(m) · 笔记 \(n) · 对话 \(s)", "\(m) materials · \(n) notes · \(s) chats")
    }

    private func chatDetail(_ session: StudySession) -> String {
        if store.isAgentRunning(in: session.id) { return store.ui("处理中", "Working") }
        let rel = courseRelativeDate(session.updatedAt, language: store.interfaceLanguage)
        return store.ui("\(session.displayedMessageCount) 条消息 · \(rel)", "\(session.displayedMessageCount) messages · \(rel)")
    }

    private func continueReadingDetail(item: StudyItem, location: StudyLocation?, available: Bool) -> String {
        guard available else { return store.ui("文稿暂不可用 · 原阅读位置仍已保留", "Material unavailable · Your reading position is preserved") }
        guard let location else { return item.kind.label(language: store.interfaceLanguage) }
        return "\(courseLocationLabel(location, store: store)) · \(courseRelativeDate(location.lastStudiedAt, language: store.interfaceLanguage))"
    }

    private func contentDate(for item: StudyItem, courseID: UUID) -> Date {
        if let loc = store.studyLocation(for: item.id, in: courseID) { return loc.lastStudiedAt }
        if let point = store.courseResumePoint(for: courseID), point.noteItemID == item.id { return point.savedAt }
        guard let ns = item.fileModificationTimeNanoseconds, ns > 0 else { return .distantPast }
        return Date(timeIntervalSince1970: Double(ns) / 1_000_000_000)
    }

    private func searchResultMeta(_ result: CourseHomeSearchResult) -> (icon: String, selected: Bool) {
        switch result.kind {
        case .material: (result.itemID.flatMap { id in materials.first(where: { $0.id == id })?.kind.systemImage } ?? "doc.text", result.itemID == selectedMaterialID)
        case .note: ("note.text", result.itemID == selectedNoteID)
        case .chat: ("bubble.left.and.text.bubble.right", result.sessionID == selectedSessionID)
        }
    }
}

private struct CourseHomeEntry: Identifiable {
    let id, icon, title, detail: String
    let date: Date
    let selected, highlighted: Bool
    let open: () -> Void
}

private struct CourseHubContinueActionButtonStyle: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label.weiBeiText(13, weight: .semibold).foregroundStyle(primary ? WeiBeiTheme.onAccent : WeiBeiTheme.accent)
            .padding(.horizontal, 20).frame(minWidth: 132, minHeight: 42)
            .background(shape.fill(primary ? WeiBeiTheme.accent.opacity(configuration.isPressed ? 0.82 : 0.94)
                                           : WeiBeiTheme.paperRaised.opacity(configuration.isPressed ? 0.74 : 0.42)))
            .overlay { if !primary { shape.stroke(WeiBeiTheme.accent.opacity(0.72), lineWidth: 1) } }
            .scaleEffect(configuration.isPressed ? 0.985 : 1).animation(WeiBeiMotion.press, value: configuration.isPressed)
    }
}

private struct CourseHubRowShell<Content: View>: View {
    var verticalPadding: CGFloat = 0
    let minHeight: CGFloat
    var selected = false, highlighted = false
    let action: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        let row = HStack(spacing: 14, content: content).padding(.horizontal, 12).padding(.vertical, verticalPadding)
            .frame(minHeight: minHeight).contentShape(Rectangle())
            .background(highlighted ? WeiBeiTheme.accentSoft.opacity(0.24) : selected ? WeiBeiTheme.paperInset.opacity(0.34) : hovering ? WeiBeiTheme.paperInset.opacity(0.16) : .clear)
        if let action {
            Button(action: action) { row }.buttonStyle(.plain).onHover { hovering = $0 }.animation(WeiBeiMotion.hover, value: hovering).accessibilityAddTraits(selected ? .isSelected : [])
        } else { row }
    }
}
