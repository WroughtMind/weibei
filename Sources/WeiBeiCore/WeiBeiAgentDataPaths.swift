import Foundation

public enum WeiBeiAgentDataPathError: Error, Equatable { case outsideWorkspace }

/// On-disk locations owned by WeiBei for Agent credentials.
public enum WeiBeiAgentDataPaths {
    public static var applicationSupportRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
#if targetEnvironment(macCatalyst)
        return base.appendingPathComponent(Bundle.main.bundleIdentifier!, isDirectory: true)
#else
        return base.appendingPathComponent("com.changfenhuang.weibei", isDirectory: true)
#endif
    }
    public static var nativeAgentDirectory: URL { applicationSupportRoot.appendingPathComponent("NativeAgent", isDirectory: true) }

    @discardableResult
    public static func ensureNativeAgentDirectory() throws -> URL {
        let dir = nativeAgentDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    /// Creates an Agent-owned directory only when its real path remains inside `workspaceRoot`.
    @discardableResult
    public static func ensureOwnedDirectory(_ directory: URL, inside workspaceRoot: URL) throws -> URL {
        let (declaredRoot, declaredDir) = (workspaceRoot.standardizedFileURL, directory.standardizedFileURL)
        let resolvedRoot = resolved(declaredRoot)
        guard contains(declaredDir, inside: declaredRoot), contains(resolved(declaredDir), inside: resolvedRoot) else {
            throw WeiBeiAgentDataPathError.outsideWorkspace
        }
        var ancestor = declaredDir
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.pathComponents.count > declaredRoot.pathComponents.count {
            ancestor = ancestor.deletingLastPathComponent()
        }
        let resolvedAncestor = resolved(ancestor)
        guard resolvedAncestor == resolvedRoot || contains(resolvedAncestor, inside: resolvedRoot) else {
            throw WeiBeiAgentDataPathError.outsideWorkspace
        }
        try FileManager.default.createDirectory(at: declaredDir, withIntermediateDirectories: true)
        guard contains(resolved(declaredDir), inside: resolvedRoot) else { throw WeiBeiAgentDataPathError.outsideWorkspace }
        return declaredDir
    }

    private static func resolved(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }
    private static func contains(_ child: URL, inside root: URL) -> Bool {
        let (rc, cc) = (root.pathComponents, child.pathComponents)
        return cc.count > rc.count && cc.prefix(rc.count).elementsEqual(rc)
    }
}
