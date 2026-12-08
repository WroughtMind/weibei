import Foundation

/// Finds this computer's course library without a hardcoded user path.
public enum CourseLibraryRootRecovery {
    public static func candidates(storedPath: String?, defaultRoot: URL, includePerUserDefault: Bool) -> [URL] {
        var (seen, result) = (Set<String>(), [URL]())
        func add(_ url: URL) {
            let s = url.standardizedFileURL
            if !s.path.isEmpty, seen.insert(s.path).inserted { result.append(s) }
        }
        if let storedPath, !storedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            add(URL(fileURLWithPath: storedPath, isDirectory: true))
        }
        guard includePerUserDefault else { return result }
        add(defaultRoot)
        if let storedPath {
            let name = URL(fileURLWithPath: storedPath, isDirectory: true).lastPathComponent
            if !name.isEmpty, name != ".", name != ".." { add(defaultRoot.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)) }
        }
        return result
    }

    public static func shouldAccept(
        liveIdentity: ImportedFileIdentity?, expectedIdentity: ImportedFileIdentity?, matchingRegisteredCourseCount: Int
    ) -> Bool {
        if let liveIdentity, let expectedIdentity, expectedIdentity.matchesAcrossVolumeDrift(liveIdentity) { return true }
        return matchingRegisteredCourseCount > 0
    }
}
