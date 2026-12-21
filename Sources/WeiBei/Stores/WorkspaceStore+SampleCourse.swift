import Foundation
import PDFKit
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    static let sampleCourseTitle = "魏碑导览（示例）"
    private static let sampleDocumentName = "魏碑导览-读问记在同一张纸上.pdf"
    private static let sampleNoteName = "导览笔记-傅里叶与精读方法.md"

    var registeredSampleCourse: Course? {
        courses.first { $0.sourceRootRelativePath == Self.sampleCourseTitle }
    }

    @discardableResult
    func openSampleCourse() async throws -> UUID {
        guard let library = courseLibraryRootURL else { throw CourseProjectRootError.unavailableLibrary }
        pauseCourseFileWatchingForMutation()
        defer { resumeCourseFileWatchingForMutation() }
        let root = library.appendingPathComponent(Self.sampleCourseTitle, isDirectory: true)
        let manager = FileManager.default
        let marker = ".weibei-reading-tour"
        let isNew = !manager.fileExists(atPath: root.path)
        if !isNew {
            guard CourseProjectPathPolicy.isSame(root, root.resolvingSymlinksInPath()),
                  (try? root.appendingPathComponent(marker).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { throw CourseProjectRootError.rootMustNotExist }
        }
        let pdf = root.appendingPathComponent(CourseOwnedFileRole.material.directoryName)
            .appendingPathComponent(Self.sampleDocumentName)
        let note = root.appendingPathComponent(CourseOwnedFileRole.note.directoryName)
            .appendingPathComponent(Self.sampleNoteName)
        if isNew {
            let staging = library.appendingPathComponent(".weibei-tour-\(UUID().uuidString)")
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: staging) }
            let files = [(Self.sampleDocumentName, CourseOwnedFileRole.material.directoryName),
                         (Self.sampleNoteName, CourseOwnedFileRole.note.directoryName),
                         ("harmonic-wave-plate.png", CourseOwnedFileRole.note.directoryName + "/.weibei-assets")]
            for (name, directory) in files {
                guard let source = WeiBeiResources.bundle.url(forResource: name, withExtension: nil, subdirectory: "SampleCourse")
                else { throw CocoaError(.fileNoSuchFile) }
                let parent = staging.appendingPathComponent(directory)
                try manager.createDirectory(at: parent, withIntermediateDirectories: true)
                try manager.copyItem(at: source, to: parent.appendingPathComponent(name))
            }
            try Data().write(to: staging.appendingPathComponent(marker), options: .withoutOverwriting)
            try manager.moveItem(at: staging, to: root)
        }
        let id = try await adoptCourseFolderAsync(at: root, title: Self.sampleCourseTitle)
        // Folder adoption also schedules a scan. Wait for its real result before looking up the two files.
        while courseReconciliationInFlight {
            await withCheckedContinuation { courseReconciliationWaiters.append($0) }
            try Task.checkCancellation()
        }
        if courseMaterials(in: id).isEmpty || courseNotes(in: id).isEmpty {
            guard await reconcileCourseFilesNow(courseID: id) else { throw CourseProjectRootError.workspaceSaveFailed }
        }
        guard let material = courseMaterials(in: id).first(where: { $0.url?.lastPathComponent == pdf.lastPathComponent }),
              let notebook = courseNotes(in: id).first(where: { $0.url?.lastPathComponent == note.lastPathComponent }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if isNew {
            setLinkedSourceIDs([material.id], for: notebook.id)
            guard let document = PDFDocument(url: pdf) else { throw CocoaError(.fileReadCorruptFile) }
            for (index, quote, remark) in [
                (0, "Fourier's Remarkable Insight (1807).", "试着用自己的话复述傅里叶的洞见。"),
                (1, "Gibbs Phenomenon", "对照图 2.1，观察方波跳变处的过冲。")
            ] {
                guard let page = document.page(at: index), let body = page.string,
                      let range = body.range(of: quote), let selection = page.selection(for: NSRange(range, in: body))
                else { throw CocoaError(.fileReadCorruptFile) }
                let anchor = PDFSelectionAnchor(pageIndex: index, lineRects: [SelectionRect(selection.bounds(for: page))])
                selectionRemarkRecords.append(SelectionRemarkRecord(selectionText: quote, remarkText: remark,
                    courseID: id, source: .document, ownerTitle: material.title, itemID: material.id,
                    documentAnchor: SelectionDocumentAnchor(pdf: anchor)))
            }
            dirtyPortableCourseIDs.insert(id)
            guard await persistWorkspaceNow() else { throw CocoaError(.fileWriteUnknown) }
        }
        guard openCourseMaterial(material.id, in: id), openCourseNote(notebook.id, in: id) else {
            throw CocoaError(.fileReadUnknown)
        }
        showReader = true
        showNotes = true
        showAgent = false
        return id
    }
}
