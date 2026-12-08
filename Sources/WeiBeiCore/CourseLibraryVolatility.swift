import Foundation

/// Decides whether a course-library root sits on a location the system may delete.
public enum CourseLibraryVolatility {
    public static func isVolatilePersistenceRoot(_ url: URL) -> Bool {
        let candidateComponents = canonicalize(url).pathComponents
        return volatileRoots().contains { hasPrefixPath(root: $0.pathComponents, candidate: candidateComponents) }
    }

    public static func volatileRoots() -> [URL] {
#if targetEnvironment(macCatalyst)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
#else
        let caches = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
#endif
        return [
            URL(fileURLWithPath: "/private/tmp", isDirectory: true),
            URL(fileURLWithPath: "/private/var/folders", isDirectory: true),
            caches, URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
        ].map(canonicalize)
    }

    static func canonicalize(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if FileManager.default.fileExists(atPath: standardized.path) { return standardized.resolvingSymlinksInPath().standardizedFileURL }
        var (existing, missing) = (standardized, [String]())
        while existing.path != "/", !existing.path.isEmpty, !FileManager.default.fileExists(atPath: existing.path) {
            let component = existing.lastPathComponent
            if !component.isEmpty, component != "/" { missing.append(component) }
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in missing.reversed() { resolved.appendPathComponent(component, isDirectory: true) }
        return resolved.standardizedFileURL
    }

    static func isSameOrInside(root: URL, candidate: URL) -> Bool {
        hasPrefixPath(root: canonicalize(root).pathComponents, candidate: canonicalize(candidate).pathComponents)
    }

    private static func hasPrefixPath(root: [String], candidate: [String]) -> Bool {
        candidate.count >= root.count && candidate.prefix(root.count).elementsEqual(root)
    }
}
