import Foundation
import WeiBeiCore

@MainActor
extension WorkspaceStore {
    func backUpUnsavedNoteContentBeforeAdopting(itemID: String) {
        guard let unsaved = pendingNotePersistenceByItemID[itemID]?.markdown ?? notesByItemID[itemID] else { return }
        _ = try? NoteBackupRing.capture(content: Data(unsaved.utf8), itemID: itemID, rootURL: noteBackupRootURL)
    }

    @discardableResult
    func forgetGoneImportedItem(at index: Int) -> (url: URL?, changed: Bool) {
        guard importedItems.indices.contains(index) else { return (nil, false) }
        let item = importedItems[index]
        if item.isSample { return (item.url, false) }
        if let libraryRoot = courseLibraryRootURL {
            switch CourseProjectFileWorker.entryPresence(at: libraryRoot) {
            case .absent, .inaccessible: return keepUnavailableImportedItem(at: index)
            case .present, .presentUnmaterialized: break
            }
        }
        guard let candidate = resolvedLibraryURL(for: item) else { return keepUnavailableImportedItem(at: index) }
        switch CourseProjectFileWorker.entryPresence(at: candidate) {
        case .present, .presentUnmaterialized:
            fileMissingSinceByItemID.removeValue(forKey: item.id)
            return (candidate.standardizedFileURL, false)
        case .inaccessible: return keepUnavailableImportedItem(at: index)
        case .absent:
            switch CourseProjectFileWorker.entryPresence(at: candidate.deletingLastPathComponent()) {
            case .present, .presentUnmaterialized:
                if let missingSince = fileMissingSinceByItemID[item.id] {
                    if Date().timeIntervalSince(missingSince) >= 6.0 {
                        backUpUnsavedNoteContentBeforeAdopting(itemID: item.id)
                        removeItemRegistration(item.id)
                        fileMissingSinceByItemID.removeValue(forKey: item.id)
                        return (nil, true)
                    }
                } else { fileMissingSinceByItemID[item.id] = Date() }
                return keepUnavailableImportedItem(at: index)
            case .absent, .inaccessible: return keepUnavailableImportedItem(at: index)
            }
        }
    }

    func forgetGoneImportedItems(ids: [String]) -> Bool {
        var changed = false
        for itemID in ids {
            if let index = importedItems.firstIndex(where: { $0.id == itemID }), forgetGoneImportedItem(at: index).changed { changed = true }
        }
        return changed
    }

    func keepUnavailableImportedItem(at index: Int) -> (url: URL?, changed: Bool) {
        guard importedItems.indices.contains(index), importedItems[index].urlPath != nil else { return (nil, false) }
        importedItems[index].urlPath = nil
        return (nil, true)
    }

    func resolvedLibraryURL(for item: StudyItem) -> URL? {
        switch item.storage {
        case .bundledSample: return item.url
        case .common(let relativePath): return courseLibraryRootURL.flatMap { CourseProjectPathPolicy.resolvedRelativePath(relativePath, inside: $0) }
        case .courseOwned(let courseID, let relativePath):
            guard let libraryRoot = courseLibraryRootURL, let courseRoot = courseRootURL(for: courseID),
                  let courseRelative = CourseProjectPathPolicy.relativePath(of: courseRoot, inside: libraryRoot) else { return nil }
            return CourseProjectPathPolicy.resolvedRelativePath("\(courseRelative)/\(relativePath)", inside: libraryRoot)
        }
    }
}
