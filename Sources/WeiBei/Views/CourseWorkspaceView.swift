import Foundation
import SwiftUI
import WeiBeiCore

enum CourseWorkspacePage: String, CaseIterable, Identifiable {
    case hub, map, records, memory
    var id: String { rawValue }
    func label(language: WeiBeiInterfaceLanguage) -> String { copy(language).0 }
    func searchPrompt(language: WeiBeiInterfaceLanguage) -> String { copy(language).1 }
    private func copy(_ lang: WeiBeiInterfaceLanguage) -> (String, String) {
        switch self {
        case .hub: (lang.text("概览", "Overview"), lang.text("搜索全部课程", "Search all courses"))
        case .map: (lang.text("文稿与笔记", "Docs & Notes"), lang.text("搜索本课文稿与笔记", "Search Docs and Notes in this course"))
        case .records: (lang.text("对话", "Conversations"), lang.text("搜索本课对话", "Search Chats in this course"))
        case .memory: (lang.text("学习记忆", "Study memory"), lang.text("搜索学习记忆", "Search study memory"))
        }
    }
}

enum CourseRelationLens: String, CaseIterable, Identifiable {
    case notes, materials
    var id: String { rawValue }
    func label(language: WeiBeiInterfaceLanguage) -> String { self == .notes ? language.text("笔记", "Notes") : language.text("文稿", "Docs") }
}

struct CourseWorkspaceView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Namespace private var tabUnderlineNamespace
    @State private var page: CourseWorkspacePage = .hub
    @State private var relationLens: CourseRelationLens = .notes
    @State private var selectedNoteID: String?
    @State private var selectedMaterialID: String?
    @State private var selectedSessionID: UUID?
    @State private var search = ""
    @State private var newNoteTitle = ""
    @State private var newNoteError: String?
    @State private var showsNewNotePrompt = false
    @State private var courseManagementPresentation: CourseManagementPresentation?
    @State private var coursePendingDeletion: Course?
    @State private var checkedCourse: (id: UUID, available: Bool)?
    @State private var courseToReconnect: Course?
    @State private var reconnecting = false
    @State private var courseDeletionError: String?
    @State private var searchFocused = false
    @State private var showsCourses = false
    @State private var hoveringCourse = false

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header(isCompact: geometry.size.width < 980)
                if store.isCourseLibraryRootVolatile { CourseLibraryVolatilityBanner() }
                if store.courseWorkspaceHistoryIsUnreadable {
                    Text(store.ui("部分历史问答和学习进度暂时无法读取。课程资料仍可使用，原记录已保留。",
                                  "Some past conversations and learning progress could not be loaded. Course materials are available and the original records are preserved."))
                        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
                }
                Rectangle().fill(WeiBeiTheme.hairline.opacity(0.72)).frame(height: 1)
                pageContent(size: geometry.size).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(WeiBeiTheme.paper).foregroundStyle(WeiBeiTheme.ink)
            .background { EscapeKeyBridge(isEnabled: !showsNewNotePrompt && !showsCourses) { if !search.isEmpty { search = "" } else { store.dismissCourseWorkspace() } } }
        }
        .onAppear(perform: prepareInitialRoute)
        .onChange(of: page) { _, page in
            search = page == .memory ? store.courseMemoryLocation?.search ?? "" : ""
            if page != .memory { store.courseMemoryLocation = nil }
        }
        .onChange(of: store.courseWorkspaceCourseID) { _, newID in
            (selectedMaterialID, selectedNoteID, selectedSessionID) = (newID.flatMap { store.courseMaterials(in: $0).first?.id }, nil, nil)
        }
        .sheet(isPresented: $showsNewNotePrompt) { newNoteSheet }
        .sheet(item: $courseManagementPresentation) { CourseManagementSheet(courseID: $0.courseID).environmentObject(store) }
        .confirmationDialog(store.ui("删除这门课程？", "Delete this course?"), isPresented: isPresent($coursePendingDeletion), titleVisibility: .visible, presenting: coursePendingDeletion) { course in
            if store.courseHasNeverHadFolder(course.id) || (store.courseRootURL(for: course.id) != nil && store.courseRootUnavailableReasons[course.id] == nil) {
                Button(role: .destructive) { deleteCourse(course) } label: { Text(store.ui("删除“\(course.title)”", "Delete “\(course.title)”")) }
            }
            Button(store.ui("取消", "Cancel"), role: .cancel) { coursePendingDeletion = nil }
        } message: { Text(courseDeletionMessage(for: $0)) }
        .alert(store.ui("课程文件夹暂时离线", "Course folder unavailable"), isPresented: isPresent($courseToReconnect), presenting: courseToReconnect) { course in
            Button(store.ui("重新连接", "Reconnect")) { reconnect(course) }
            if let root = store.courseLibraryRootURL {
                Button(store.ui("在访达中查看资料库", "Show library in Finder")) { store.revealMaterialFileInFinder(root) }
            }
            Button(store.ui("取消", "Cancel"), role: .cancel) {}
        } message: { course in Text(reconnectMessage(course)) }
        .alert(store.ui("无法删除课程", "Could Not Delete Course"), isPresented: isPresent($courseDeletionError)) {
            Button(store.ui("好", "OK"), role: .cancel) {}
        } message: { Text(courseDeletionError ?? "") }
    }

    private func isPresent<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func header(isCompact: Bool) -> some View {
        HStack(spacing: 14) {
            Button(action: store.dismissCourseWorkspace) {
                Label(store.ui("返回工作台", "Back to workspace"), systemImage: "chevron.left")
                    .weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.secondaryInk).frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(Text(store.ui("关闭课程空间并返回工作台", "Close course space")))
            WeiBeiUpdateControl()
            HStack(spacing: 8) {
                courseMenu
                if isCompact {
                    Menu { ForEach(CourseWorkspacePage.allCases) { p in Button(p.label(language: store.interfaceLanguage)) { page = p } } } label: {
                        Label(page.label(language: store.interfaceLanguage), systemImage: "chevron.down").weiBeiText(12, weight: .semibold)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                } else {
                    HStack(spacing: 22) {
                        ForEach(CourseWorkspacePage.allCases) { p in
                            let active = p == page
                            Button { page = p } label: {
                                Text(p.label(language: store.interfaceLanguage))
                                    .weiBeiBrandFont(language: store.interfaceLanguage, size: 12, weight: active ? .semibold : .medium)
                                    .foregroundStyle(active ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk).padding(.horizontal, 8).frame(height: 40)
                                    .overlay(alignment: .bottom) {
                                        if active { Rectangle().fill(WeiBeiTheme.accent).frame(height: 2).matchedGeometryEffect(id: "course-workspace-tab-underline", in: tabUnderlineNamespace) }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .animation(reduceMotion ? nil : WeiBeiMotion.tabUnderline, value: page)
                }
            }
            Spacer(minLength: 12)
            WorkspacePersistStatusDot()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(searchFocused ? WeiBeiTheme.accent : WeiBeiTheme.tertiaryInk)
                WeiBeiSearchField(text: $search, prompt: page.searchPrompt(language: store.interfaceLanguage), isFocused: $searchFocused, drawsChrome: false, chromeHeight: 30)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .weibeiInputSurface(active: searchFocused, height: 30).frame(width: isCompact ? 160 : 220)
        }
        .padding(.horizontal, 16).frame(height: 52).background(WeiBeiGlassHeaderBackground(paperOpacity: 0.88, materialOpacity: 0.05))
    }

    private var courseMenu: some View {
        let title = store.courseWorkspaceCourse?.title ?? store.ui("选择课程", "Select course")
        let shape = RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous)
        return Button { showsCourses.toggle() } label: {
            Text(title).font(courseTitleDisplayFont(title, size: 12, weight: .semibold)).foregroundStyle(WeiBeiTheme.ink)
                .lineLimit(1).padding(.horizontal, 10).frame(height: WeiBeiMetric.inputHeight)
                .background(WeiBeiTheme.paperRaised.opacity(hoveringCourse ? 0.90 : 0.68), in: shape)
                .overlay { shape.stroke(WeiBeiTheme.hairline.opacity(hoveringCourse ? 0.80 : 0.48), lineWidth: 1) }
                .contentShape(shape).onHover { hoveringCourse = $0 }
        }
        .buttonStyle(.plain).fixedSize().accessibilityIdentifier("course-switcher")
        .weiBeiChoicePanel(isPresented: $showsCourses) {
            VStack(spacing: 0) {
                CourseChoiceList(selected: store.courseWorkspaceCourseID) { id in
                    showsCourses = false
                    if let id { store.selectCourseWorkspaceCourse(id) }
                }
                if let course = store.courseWorkspaceCourse {
                    Divider()
                    HStack {
                        Button(store.ui("课程设置…", "Course settings…")) {
                            showsCourses = false
                            courseManagementPresentation = CourseManagementPresentation(courseID: course.id)
                        }
                        Spacer()
                        if let checkedCourse, checkedCourse.id == course.id, !reconnecting {
                            if checkedCourse.available {
                                Button(store.ui("删除课程…", "Delete course…"), role: .destructive) {
                                    showsCourses = false
                                    coursePendingDeletion = course
                                }.foregroundStyle(WeiBeiTheme.failure)
                            } else {
                                Button(store.ui("重新连接…", "Reconnect…")) {
                                    showsCourses = false
                                    courseToReconnect = course
                                }
                            }
                        } else { ProgressView().controlSize(.small) }
                    }.buttonStyle(WeiBeiTextActionButtonStyle()).padding(8)
                    .task(id: course.id) {
                        checkedCourse = nil
                        let available = await store.canOfferCourseDeletion(course)
                        if !Task.isCancelled { checkedCourse = (course.id, available) }
                    }
                }
            }
        }.help(store.ui("选择课程", "Choose a course"))
        .accessibilityLabel(Text(store.ui("当前课程 \(title)，点按以切换", "Current course \(title), click to switch")))
    }

    @ViewBuilder
    private func pageContent(size: CGSize) -> some View {
        switch page {
        case .hub:
            CourseHubView(search: search, selectedMaterialID: $selectedMaterialID, selectedNoteID: $selectedNoteID, selectedSessionID: $selectedSessionID,
                          isCompact: size.width < 960, openRecords: { page = .records },
                          importMaterials: { store.importCourseMaterialsFromPanel(courseID: store.courseWorkspaceCourseID) },
                          importNotes: { store.importCourseNotesFromPanel(courseID: store.courseWorkspaceCourseID) }, createNote: promptForNewNote)
        case .map:
            CourseRelationsView(lens: $relationLens, search: search, selectedNoteID: $selectedNoteID, selectedMaterialID: $selectedMaterialID,
                                showsGraph: true, isCompact: size.width < 900, createNote: promptForNewNote)
        case .records: CourseRecordsView(search: search, selectedSessionID: $selectedSessionID, isCompact: size.width < 900)
        case .memory: CourseMemoryWorkspaceView(search: search, location: store.courseMemoryLocation)
        }
    }

    private var newNoteSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.ui("新建课程笔记", "New course note")).weiBeiBrandFont(language: store.interfaceLanguage, size: 22, weight: .semibold)
                Text(store.ui("新笔记会写入当前课程文件夹里的“笔记”目录。", "The note will be written to the Notes folder inside this course.")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
            }
            TextField(store.ui("笔记名称", "Note name"), text: $newNoteTitle).textFieldStyle(.roundedBorder)
            if let newNoteError, !newNoteError.isEmpty { Text(newNoteError).weiBeiText(12).foregroundStyle(WeiBeiTheme.failure) }
            HStack {
                Spacer()
                Button(store.ui("取消", "Cancel")) { showsNewNotePrompt = false }.keyboardShortcut(.cancelAction)
                Button(store.ui("新建", "Create"), action: createNewNote).keyboardShortcut(.defaultAction).disabled(newNoteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24).frame(width: 440).background(WeiBeiTheme.paper).weiBeiFittedSheet().environmentObject(store)
    }

    private func promptForNewNote() {
        (newNoteTitle, newNoteError, showsNewNotePrompt) = (store.ui("新笔记", "New Note"), nil, true)
    }

    private func reconnectMessage(_ course: Course) -> String {
        // Finder can reveal an available library. Keep the stored path when the
        // volume itself is unavailable, so it can still be identified.
        let library = store.courseLibraryRootURL?.lastPathComponent ?? store.courseLibraryRootPath
        let folder = course.sourceRootRelativePath ?? course.title
        let location = [library, folder].compactMap { $0 }.joined(separator: " › ")
        return store.ui("课程记录已保留。请接回磁盘，或把原文件夹放回下方位置，再点「重新连接」。\n\n\(location)",
                        "Your course record is safe. Reconnect the drive or return the original folder to this location, then choose Reconnect.\n\n\(location)")
    }

    private func reconnect(_ course: Course) {
        reconnecting = true
        Task { @MainActor in
            defer { reconnecting = false }
            do {
                try await store.reconnectCourseFolder(course.id)
                checkedCourse = (course.id, true)
                store.showTransientNoteStatus(store.ui("已重新连接「\(course.title)」", "Reconnected “\(course.title)”"))
            } catch {
                store.recordCourseLibraryUIFailure(error, operation: "reconnect_course", path: store.courseRootURL(for: course.id))
                store.showImportantOperationError(reconnectMessage(course))
            }
        }
    }

    private func deleteCourse(_ course: Course) {
        coursePendingDeletion = nil
        Task { @MainActor in
            do { try await store.deleteCourse(course.id) }
            catch is CancellationError {}
            catch {
                store.recordCourseLibraryUIFailure(error, operation: "delete_course", path: store.courseRootURL(for: course.id))
                courseDeletionError = store.ui(
                    "没有确认删除完成。请先检查课程列表和废纸篓；如果课程仍在魏碑，确认资料库可访问后再重试。",
                    "The deletion was not confirmed. Check the course list and Trash first. If the course is still in WeiBei, make sure the library is accessible before trying again."
                )
            }
        }
    }

    private func courseDeletionMessage(for course: Course) -> String {
        if let root = store.courseRootURL(for: course.id) {
            return store.ui("会把整个课程文件夹及其中内容移到 macOS 废纸篓，并从魏碑删除：\n\(root.path)",
                            "The entire course folder and its contents will be moved to the macOS Trash and deleted from WeiBei:\n\(root.path)")
        }
        return store.courseHasNeverHadFolder(course.id)
            ? store.ui("这门旧课程从未有课程文件夹。删除会移除课程和全部关系；外部原文件会留在通用资料或笔记中，可从侧边栏分别删除。",
                       "This legacy course never had a course folder. Deleting removes the course and all relations; external source files remain as independent materials or notes and can be deleted from the sidebar.")
            : reconnectMessage(course)
    }

    private func createNewNote() {
        guard let courseID = store.courseWorkspaceCourseID else {
            newNoteError = store.ui("无法新建笔记。", "Could not create the note.")
            return
        }
        Task { @MainActor in
            guard let noteID = await store.createCourseNotebookNote(courseID: courseID, title: newNoteTitle) else {
                newNoteError = store.transientNoteStatus ?? store.ui("无法新建笔记。", "Could not create the note.")
                return
            }
            (selectedMaterialID, selectedNoteID, relationLens, page, showsNewNotePrompt) = (nil, noteID, .notes, .map, false)
        }
    }

    private func prepareInitialRoute() {
        let courseID = store.courseWorkspaceCourseID, target = store.courseWorkspaceTargetItemID
        switch store.courseWorkspaceDestination {
        case .hub:
            page = .hub
            selectedMaterialID = target ?? courseID.flatMap { store.courseMaterials(in: $0).first?.id }
        case .relations: page = .map
        case .materials:
            relationLens = .materials
            selectedMaterialID = target ?? courseID.flatMap { store.courseMaterials(in: $0).first?.id }
            page = .map
        case .notes:
            relationLens = .notes
            selectedNoteID = target ?? courseID.flatMap { store.courseNotes(in: $0).first?.id }
            page = .map
        case .sessions:
            selectedSessionID = target.flatMap(UUID.init) ?? selectedSessionID ?? courseID.flatMap { store.sessionsTouchingCourse($0).first?.id }
            page = .records
        case .memory:
            search = store.courseMemoryLocation?.search ?? ""
            page = .memory
        }
    }
}
