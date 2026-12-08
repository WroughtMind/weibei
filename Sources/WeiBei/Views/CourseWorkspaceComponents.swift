#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WeiBeiCore

struct CourseProjectEntryPresentation: Identifiable, Equatable { let id = UUID() }

struct CourseManagementPresentation: Identifiable, Equatable {
    let courseID: UUID
    var id: UUID { courseID }
}

private struct CourseSheetChrome: ViewModifier {
    let width: CGFloat
    let isWorking: Bool
    let riskChoices: UserOperationRiskCenter
    let riskContext: UserOperationRiskCenter.Context
    var fitted = false

    func body(content: Content) -> some View {
        let base = content.padding(22).frame(width: width).fixedSize(horizontal: false, vertical: fitted)
        Group { if fitted { base.modifier(WeiBeiFittedSheetPresentation()) } else { base } }
#if targetEnvironment(macCatalyst)
            .modifier(CatalystIndependentSheetFitting(color: WeiBeiNativePalette.paper()))
#endif
            .background(WeiBeiTheme.paper).foregroundStyle(WeiBeiTheme.ink).weiBeiFittedSheet()
            .interactiveDismissDisabled(isWorking).modifier(UserOperationRiskPresenter(choices: riskChoices, context: riskContext))
    }
}

private func courseSheetHeader(title: String, subtitle: String?, size: CGFloat, language: WeiBeiInterfaceLanguage) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text(title).weiBeiBrandFont(language: language, size: size, weight: .semibold)
        if let subtitle { Text(subtitle).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true) }
    }
}

private func courseSheetErrorLabel(_ message: String, accessibilityText: String? = nil) -> some View {
    Label(message, systemImage: "exclamationmark.triangle").weiBeiText(12).foregroundStyle(WeiBeiTheme.failure)
        .fixedSize(horizontal: false, vertical: true).accessibilityLabel(Text(accessibilityText ?? message))
}

@MainActor
private func runCourseSheetTask(
    store: WorkspaceStore, operation: String, path: URL?, yieldFirst: Bool = false, announceError: Bool = false,
    setWorking: @escaping @MainActor (Bool) -> Void, setError: @escaping @MainActor (String?) -> Void,
    failureMessage: @escaping (Error) -> String, work: @escaping @MainActor () async throws -> Void
) {
    setWorking(true)
    setError(nil)
    Task { @MainActor in
        if yieldFirst { await Task.yield() }
        do {
            try await work()
        } catch is CancellationError {}
        catch {
            store.recordCourseLibraryUIFailure(error, operation: operation, path: path)
            let message = failureMessage(error)
            setError(message)
            if announceError {
                let text = store.ui("错误：\(message)", "Error: \(message)")
#if targetEnvironment(macCatalyst)
                UIAccessibility.post(notification: .announcement, argument: text)
#else
                NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                     userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
#endif
            }
        }
        setWorking(false)
    }
}

struct CourseManagementSheet: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    let courseID: UUID
    @State private var trashConfirmationPresented = false
    @State private var unregisterConfirmationPresented = false
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var rootURL: URL? { store.courseRootURL(for: courseID) }
    private var rootUnavailableReason: String? { store.courseRootUnavailableReason(for: courseID) }
    private var canUseCourseFolder: Bool { rootURL != nil && !isWorking }

    var body: some View {
        let shouldUnregister = UnavailableCourseUnregister.shouldOfferUnregister(rootURL: rootURL, unavailableReason: rootUnavailableReason)
        let unregisterMessage = store.ui(UnavailableCourseUnregister.confirmationMessage(chinese: true), UnavailableCourseUnregister.confirmationMessage(chinese: false))
        VStack(alignment: .leading, spacing: 18) {
            courseSheetHeader(title: store.ui("课程设置", "Course Settings"), subtitle: store.course(withID: courseID)?.title, size: 22, language: store.interfaceLanguage)
            if let rootURL {
                VStack(alignment: .leading, spacing: 7) {
                    Text(store.ui("课程文件夹", "Course Folder")).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk)
                    Text(rootURL.path).weiBeiText(12, design: .monospaced).foregroundStyle(WeiBeiTheme.secondaryInk)
                        .textSelection(.enabled).lineLimit(3).truncationMode(.middle).help(rootURL.path)
                    Button(store.ui("在 Finder 中显示", "Show in Finder")) { store.revealCourseRoot(courseID) }
                        .buttonStyle(WeiBeiTextActionButtonStyle()).disabled(!canUseCourseFolder)
                }
            }
            if let reason = rootUnavailableReason ?? (rootURL == nil ? store.ui("课程文件夹当前不可用。", "The course folder is unavailable.") : nil) {
                Label(reason, systemImage: "folder.badge.questionmark").weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text(store.ui("危险操作", "Danger Zone")).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.failure)
                Text(shouldUnregister ? unregisterMessage : store.ui(
                    "这会把整个真实课程文件夹及其中内容移到 macOS 废纸篓。只有移动成功后，课程才会从魏碑移除。",
                    "This moves the entire real course folder to the macOS Trash. WeiBei removes the course only after the move succeeds."
                ))
                .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                Button(shouldUnregister ? store.ui("只从魏碑移除…", "Remove from WeiBei Only…") : store.ui("将课程文件夹移到废纸篓…", "Move Course Folder to Trash…"), role: .destructive) {
                    if shouldUnregister { unregisterConfirmationPresented = true } else { trashConfirmationPresented = true }
                }
                .disabled(shouldUnregister ? isWorking : !canUseCourseFolder)
            }
            if isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.ui("正在安全移动课程文件夹…", "Moving the course folder safely…")).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
            if let errorMessage { courseSheetErrorLabel(errorMessage) }
            HStack {
                Spacer()
                Button(store.ui("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(isWorking)
            }
        }
        .modifier(CourseSheetChrome(width: 460, isWorking: isWorking, riskChoices: store.userOperationRisks, riskContext: .courseManagement))
        .confirmationDialog(store.ui("将真实课程文件夹移到废纸篓？", "Move the real course folder to Trash?"), isPresented: $trashConfirmationPresented, titleVisibility: .visible, presenting: rootURL) { _ in
            Button(store.ui("移到废纸篓", "Move to Trash"), role: .destructive, action: moveToTrash).disabled(!canUseCourseFolder)
            Button(store.ui("取消", "Cancel"), role: .cancel) {}
        } message: { rootURL in
            Text(store.ui("将移动整个文件夹：\n\(rootURL.path)\n\n执行前魏碑会再次核验课程身份和路径。",
                          "The entire folder will be moved:\n\(rootURL.path)\n\nWeiBei will verify its identity and path again before moving it."))
        }
        .confirmationDialog(store.ui(UnavailableCourseUnregister.confirmationTitle(chinese: true), UnavailableCourseUnregister.confirmationTitle(chinese: false)),
                            isPresented: $unregisterConfirmationPresented, titleVisibility: .visible) {
            Button(store.ui("只从魏碑移除", "Remove from WeiBei Only"), role: .destructive, action: unregisterFromWeiBei).disabled(isWorking)
            Button(store.ui("取消", "Cancel"), role: .cancel) {}
        } message: { Text(unregisterMessage) }
    }

    private func moveToTrash() {
        guard canUseCourseFolder else { return }
        runAction("move_course_to_trash", failure: store.ui(
            "没有确认移动完成。请先检查课程列表和废纸篓；如果课程仍在魏碑，确认资料库可访问后再重试。",
            "The move was not confirmed. Check the course list and Trash first. If the course is still in WeiBei, make sure the library is accessible before trying again."
        )) { _ = try await store.moveCourseFolderToTrash(courseID, riskContext: .courseManagement) }
    }

    private func unregisterFromWeiBei() {
        runAction("unregister_course", failure: store.ui(
            "没有从魏碑移除这门课程；课程登记和文件夹内容保持不变。请稍后重试。",
            "The course was not removed from WeiBei. Its registration and folder contents remain unchanged. Try again later."
        )) { try await store.removeCourseFromWeiBei(courseID, riskContext: .courseManagement) }
    }

    private func runAction(_ operation: String, failure: String, _ work: @escaping @MainActor () async throws -> Void) {
        runCourseSheetTask(store: store, operation: operation, path: store.courseRootURL(for: courseID),
                           setWorking: { isWorking = $0 }, setError: { errorMessage = $0 }, failureMessage: { _ in failure }) {
            try await work()
            dismiss()
        }
    }
}

struct CourseProjectEntrySheet: View {
    @EnvironmentObject private var store: WorkspaceStore
    let cancel: () -> Void
    let openCourse: (UUID) -> Void
    let allowsInitialImport: Bool
    @State private var title = ""
    @State private var selectedImportURLs: [URL] = []
    @State private var configuredLibraryThisTime = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @FocusState private var titleFocused: Bool

    init(cancel: @escaping () -> Void, openCourse: @escaping (UUID) -> Void, allowsInitialImport: Bool = true) {
        (self.cancel, self.openCourse, self.allowsInitialImport) = (cancel, openCourse, allowsInitialImport)
    }

    private var needsLibrary: Bool { store.courseLibraryRootURL == nil && !configuredLibraryThisTime }
    private var libraryNeedsReauthorization: Bool { needsLibrary && store.courseLibraryRootPath != nil }
    private var cleanedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            courseSheetHeader(title: heading, subtitle: detail, size: 20, language: store.interfaceLanguage)
            if needsLibrary {
                libraryPicker
            } else {
                TextField(store.ui("课程名", "Course title"), text: $title).textFieldStyle(.plain).focused($titleFocused)
                    .weiBeiText(13).foregroundColor(WeiBeiTheme.ink).weibeiInputSurface(active: titleFocused, height: 32)
                    .onSubmit { if !needsLibrary && !cleanedTitle.isEmpty && !isWorking { createCourse() } }
                    .disabled(isWorking).accessibilityLabel(Text(store.ui("课程名称", "Course title")))
                if allowsInitialImport { importPicker }
            }
            if let errorMessage { courseSheetErrorLabel(errorMessage, accessibilityText: store.ui("错误：\(errorMessage)", "Error: \(errorMessage)")) }
            HStack(spacing: 8) {
                Spacer()
                if isWorking { ProgressView().controlSize(.small).accessibilityLabel(Text(store.ui("正在处理课程", "Working on course"))) }
                Button(store.ui("取消", "Cancel"), action: cancel)
                    .buttonStyle(WeiBeiDialogButtonStyle(prominence: .secondary)).keyboardShortcut(.cancelAction).disabled(isWorking)
                if !needsLibrary {
                    Button(selectedImportURLs.isEmpty ? store.ui("创建课程", "Create Course") : store.ui("创建并导入", "Create and Import"), action: createCourse)
                        .buttonStyle(WeiBeiDialogButtonStyle(prominence: .primary)).keyboardShortcut(.defaultAction).disabled(cleanedTitle.isEmpty || isWorking)
                }
            }
        }
        .modifier(CourseSheetChrome(width: 440, isWorking: isWorking, riskChoices: store.userOperationRisks, riskContext: .courseEntry, fitted: true))
        .onAppear { titleFocused = !needsLibrary }
    }

    private var heading: String {
        guard needsLibrary else { return store.ui("新建课程", "Create Course") }
        return libraryNeedsReauthorization ? store.ui("重新选择资料库", "Re-select Library") : store.ui("选择魏碑资料库", "Choose WeiBei Library")
    }

    private var detail: String? {
        guard needsLibrary else { return nil }
        return libraryNeedsReauthorization
            ? store.ui("原资料库无法访问。选回原文件夹可恢复课程；选择其他文件夹会切换资料库，不移动文件。",
                       "The original library is unavailable. Choose it again to restore courses, or choose another folder to switch libraries without moving files.")
            : store.ui("先选择一个本地文件夹作为魏碑资料库。之后每门新课程都会在其中拥有自己的真实文件夹。",
                       "Choose a local WeiBei Library. Each new course will get its own real folder inside it.")
    }

    private func etchedCard<Content: View>(padding: CGFloat = 12, fill: Double = 0.30, stroke: Double = 0.28, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: padding == 14 ? 10 : 8, content: content)
            .padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(fill), stroke: WeiBeiTheme.hairline.opacity(stroke), cornerRadius: 12)
    }

    private var libraryPicker: some View {
        etchedCard(padding: 14, fill: 0.34, stroke: 0.30) {
            if libraryNeedsReauthorization, let path = store.courseLibraryRootPath {
                etchedCard {
                    Text(store.ui("原魏碑资料库", "Original WeiBei Library")).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk)
                    Text(path).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(2).truncationMode(.middle).help(path)
                        .accessibilityLabel(Text("\(store.ui("原魏碑资料库", "Original WeiBei Library"))：\(path)"))
                }
            }
            Button(libraryNeedsReauthorization ? store.ui("重新选择资料库…", "Re-select Library…") : store.ui("选择魏碑资料库…", "Choose WeiBei Library…")) {
                Task { await chooseLibraryWithPicker() }
            }
            .buttonStyle(WeiBeiTextActionButtonStyle(active: true)).keyboardShortcut(.defaultAction).disabled(isWorking)
        }
    }

    private var importPicker: some View {
        let includesMarkdown = selectedImportURLs.contains { StudyItemKind.detect(from: $0) == .markdown }
        return etchedCard {
            Button(selectedImportURLs.isEmpty ? store.ui("添加初始资料…", "Add Initial Materials…") : store.ui("重新选择导入内容…", "Choose Different Content…")) {
                Task { await chooseImportContentWithPicker() }
            }
            .buttonStyle(WeiBeiTextActionButtonStyle(active: selectedImportURLs.isEmpty)).disabled(isWorking)
            if !selectedImportURLs.isEmpty {
                Text(includesMarkdown
                    ? store.ui("已选 \(selectedImportURLs.count) 项；Markdown 作为课程文稿导入。", "\(selectedImportURLs.count) selected; Markdown will be imported as course materials.")
                    : store.ui("已选 \(selectedImportURLs.count) 项", "\(selectedImportURLs.count) selected"))
                    .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

#if !targetEnvironment(macCatalyst)
    private func pickURLs(title: String, message: String, prompt: String, multiple: Bool, files: Bool, createDirs: Bool = false, types: [UTType] = []) -> [URL]? {
        let panel = NSOpenPanel()
        (panel.title, panel.message, panel.prompt) = (title, message, prompt)
        (panel.allowsMultipleSelection, panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (multiple, true, files, createDirs)
        if !types.isEmpty { panel.allowedContentTypes = types }
        return panel.runModal() == .OK ? panel.urls : nil
    }
#endif

    private func chooseLibraryWithPicker() async {
#if targetEnvironment(macCatalyst)
        guard let url = await WorkspaceFileDialog.pick(title: store.ui("选择魏碑资料库", "Choose WeiBei Library"), types: [.folder], multiple: false).first else { return }
#else
        guard let url = pickURLs(
            title: heading,
            message: libraryNeedsReauthorization
                ? store.ui("选择别的文件夹会改用那个文件夹，课程文件不会被移动。要找回原课程，请选回原来的资料库。", "Choosing another folder switches to that folder; course files are not moved. To find your original courses, pick the original library.")
                : store.ui("选择或新建一个总文件夹；每门课程会在其中建立独立项目目录。", "Choose or create a parent folder for independent course projects."),
            prompt: libraryNeedsReauthorization ? store.ui("重新选择资料库", "Re-select Library") : store.ui("设为魏碑资料库", "Use as WeiBei Library"),
            multiple: false, files: false, createDirs: true
        )?.first else { return }
#endif
        perform(operation: "course_entry_configure_library", path: url, failureMessageFor: { [store] error in
            let reason = (error as? CourseProjectRootError)?.errorDescription ?? error.localizedDescription
            return store.ui("资料库没有更改，原课程记录和文件未被移动。原因：\(reason)", "The library was not changed. Existing course records and files were not moved. Reason: \(error.localizedDescription)")
        }) {
            try await store.confirmAndConfigureCourseLibrary(at: url)
            if store.courseLibraryRootURL != nil {
                configuredLibraryThisTime = true
                titleFocused = !needsLibrary
            }
        }
    }

    private func chooseImportContentWithPicker() async {
        let allowed: [UTType] = [UTType(importedAs: "org.openxmlformats.wordprocessingml.document"), UTType(importedAs: "org.openxmlformats.presentationml.presentation"), .pdf, .html, .plainText]
#if targetEnvironment(macCatalyst)
        selectedImportURLs = await WorkspaceFileDialog.pick(title: store.ui("选择课程内容", "Choose Course Content"), types: [.folder] + allowed, multiple: true)
#else
        if let urls = pickURLs(title: store.ui("选择课程内容", "Choose Course Content"),
                               message: store.ui("可以选择多个文件或一个文件夹。Markdown 作为课程文稿导入。", "Choose files or a folder. Markdown will be imported as course materials."),
                               prompt: store.ui("选择", "Choose"), multiple: true, files: true, types: allowed) { selectedImportURLs = urls }
#endif
    }

    private func createCourse() {
        perform(operation: "create_course", path: store.courseLibraryRootURL, failureMessageFor: { error in
            (error as? CourseProjectRootError)?.userFacingDescription(language: store.interfaceLanguage)
                ?? store.ui("课程没有创建完成。原因：\(error.localizedDescription)", "The course was not created. Reason: \(error.localizedDescription)")
        }) {
            let courseID = try await store.createCourseInLibraryAsync(title: cleanedTitle), urls = selectedImportURLs
            openCourse(courseID)
            if !urls.isEmpty { store.prepareInitialCourseImportAfterEntryDismissal(urls, courseID: courseID) }
        }
    }

    private func perform(operation: String, path: URL? = nil, failureMessageFor makeFailureMessage: @escaping (Error) -> String, _ action: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        runCourseSheetTask(store: store, operation: operation, path: path, yieldFirst: true, announceError: true,
                           setWorking: { isWorking = $0 }, setError: { errorMessage = $0 }, failureMessage: makeFailureMessage, work: action)
    }
}

enum CourseHubRowProminence { case normal, linked, dimmed }

struct CourseWorkspaceRow: View {
    let icon, title, detail, status: String
    let selected: Bool
    var prominence: CourseHubRowProminence = .normal
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let emphasized = selected || prominence == .linked, dimmed = prominence == .dimmed
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).weiBeiText(13, weight: .medium)
                    .foregroundStyle(emphasized ? WeiBeiTheme.accent : (dimmed ? WeiBeiTheme.tertiaryInk : WeiBeiTheme.secondaryInk)).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).weiBeiText(13, weight: emphasized ? .semibold : .medium).foregroundStyle(WeiBeiTheme.ink.opacity(dimmed ? 0.55 : 1)).lineLimit(1)
                    Text(detail).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk.opacity(dimmed ? 0.7 : 1)).lineLimit(1)
                }
                Spacer(minLength: 10)
                if !status.isEmpty {
                    Text(status).weiBeiText(10.5, weight: .medium).foregroundStyle(emphasized ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk)
                        .multilineTextAlignment(.trailing).lineLimit(2)
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 58).contentShape(Rectangle())
            .background(selected ? WeiBeiTheme.paperInset.opacity(0.38) : prominence == .linked ? WeiBeiTheme.accentSoft.opacity(0.28) : hovering ? WeiBeiTheme.paperInset.opacity(0.18) : .clear)
            .overlay(alignment: .leading) {
                if emphasized {
                    Capsule().fill(prominence == .linked && !selected ? WeiBeiTheme.accent.opacity(0.55) : WeiBeiTheme.secondaryInk.opacity(0.42))
                        .frame(width: 2, height: 24).padding(.leading, 3)
                }
            }
            .opacity(dimmed ? 0.72 : 1)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.animation(WeiBeiMotion.hover, value: hovering).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CourseEmptyState: View {
    let title, detail, systemImage: String
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        let frameAlign = Alignment(horizontal: alignment, vertical: .center)
        VStack(alignment: alignment, spacing: 8) {
            Image(systemName: systemImage).weiBeiText(18, weight: .regular).foregroundStyle(WeiBeiTheme.accent.opacity(0.58)).frame(width: 28, height: 28)
            Text(title).weiBeiText(13, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
            Text(detail).weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(2)
                .frame(minHeight: 32, alignment: alignment == .leading ? .topLeading : .top)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
        }
        .frame(maxWidth: alignment == .center ? 360 : .infinity, alignment: frameAlign).frame(maxWidth: .infinity, alignment: frameAlign).padding(.vertical, 8)
    }
}

func courseTitleDisplayFont(_ title: String, size: CGFloat, weight: Font.Weight = .semibold) -> Font {
    courseTitlePrefersEnglishBrandFont(title) ? WeiBeiTypography.englishBrandFont(size: size, weight: weight) : WeiBeiTypography.brandFont(language: .chinese, size: size, weight: weight)
}

func courseTitlePrefersEnglishBrandFont(_ title: String) -> Bool {
    let scalars = title.unicodeScalars.filter { CharacterSet.letters.contains($0) }
    guard !scalars.isEmpty else { return false }
    let hasCJK = scalars.contains {
        let v = $0.value
        return (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v)
    }
    return !hasCJK && scalars.contains { $0.isASCII }
}

struct CourseHairline: View {
    var axis: Axis = .horizontal
    var body: some View {
        Rectangle().fill(WeiBeiTheme.hairline.opacity(0.62))
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .frame(maxWidth: axis == .vertical ? 1 : .infinity, maxHeight: axis == .horizontal ? 1 : .infinity)
    }
}

func toggled(_ itemID: String, in values: Set<String>) -> Set<String> {
    var result = values
    if result.contains(itemID) { result.remove(itemID) } else { result.insert(itemID) }
    return result
}

@MainActor
func courseLocationLabel(_ location: StudyLocation, store: WorkspaceStore) -> String {
    if let title = location.locationTitle, !title.isEmpty { return title }
    return location.pageIndex.map { store.ui("第 \($0 + 1) 页", "Page \($0 + 1)") } ?? store.ui("已有阅读位置", "Reading position saved")
}

func courseWorkspaceAccent(colorIndex: Int) -> Color {
    [WeiBeiTheme.accent, WeiBeiTheme.moss, WeiBeiTheme.link, WeiBeiTheme.secondaryInk][((colorIndex % 4) + 4) % 4]
}

private enum CourseRelativeDateFormatters {
    private static let lock = NSLock(), zh = make("zh-Hans"), en = make("en")
    private static func make(_ id: String) -> RelativeDateTimeFormatter {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: id)
        f.unitsStyle = .short
        return f
    }
    static func string(for date: Date, language: WeiBeiInterfaceLanguage) -> String {
        lock.withLock { (language == .chinese ? zh : en).localizedString(for: date, relativeTo: Date()) }
    }
}

func courseRelativeDate(_ date: Date, language: WeiBeiInterfaceLanguage) -> String {
    abs(date.timeIntervalSinceNow) < 60 ? language.text("刚刚", "Now") : CourseRelativeDateFormatters.string(for: date, language: language)
}

@MainActor
func coursePhaseLabel(_ phase: StudyPhase, store: WorkspaceStore) -> String {
    switch phase {
    case .orient: store.ui("定位", "Orient")
    case .explore: store.ui("探索", "Explore")
    case .closeRead: store.ui("细读", "Close read")
    case .note: store.ui("记笔记", "Note")
    case .recall: store.ui("回忆", "Recall")
    case .consolidate: store.ui("巩固", "Consolidate")
    case .plan: store.ui("计划", "Plan")
    }
}
