import Foundation

public enum ImportFileCollision: Equatable, Sendable {
    case available, duplicate, conflict(suggestedFileName: String)
}

/// Kernel-side import copying: byte-identical deduplicates; conflicts copy to a unique name; HTML embeds local assets.
public enum ImportFileCopy {
    static let comparisonChunkSize = 1 << 20

    public static func copyPreservingOriginal(from sourceURL: URL, into directory: URL) throws -> URL {
        let html = try HTMLResourceImport.dataIfHTML(at: sourceURL)
        let preferred = directory.appendingPathComponent(sourceURL.lastPathComponent)
        let target: URL
        switch try collision(from: sourceURL, into: directory, preparedHTML: html) {
        case .duplicate: return preferred
        case .available: target = preferred
        case .conflict(let suggested): target = directory.appendingPathComponent(suggested)
        }
        if let html { try html.write(to: target, options: .withoutOverwriting) }
        else { try FileManager.default.copyItem(at: sourceURL, to: target) }
        return target
    }

    public static func collision(from sourceURL: URL, into directory: URL) throws -> ImportFileCollision {
        try collision(from: sourceURL, into: directory, preparedHTML: HTMLResourceImport.dataIfHTML(at: sourceURL))
    }

    public static func sourcesHaveIdenticalImportedContents(_ lhs: URL, _ rhs: URL) throws -> Bool {
        switch (try HTMLResourceImport.dataIfHTML(at: lhs), try HTMLResourceImport.dataIfHTML(at: rhs)) {
        case let (.some(a), .some(b)): return a == b
        case (.none, .none): return try filesHaveIdenticalContents(lhs, rhs)
        default: return false
        }
    }

    public static func sourceHasIdenticalImportedContents(_ sourceURL: URL, at importedURL: URL) throws -> Bool {
        try importedContentsMatch(from: sourceURL, at: importedURL, preparedHTML: HTMLResourceImport.dataIfHTML(at: sourceURL))
    }

    private static func collision(from sourceURL: URL, into directory: URL, preparedHTML: Data?) throws -> ImportFileCollision {
        let preferred = directory.appendingPathComponent(sourceURL.lastPathComponent)
        guard FileManager.default.fileExists(atPath: preferred.path) else { return .available }
        do {
            if try importedContentsMatch(from: sourceURL, at: preferred, preparedHTML: preparedHTML) { return .duplicate }
        } catch {
            WeiBeiLog.workspace.info("code=import_comparison_unavailable using_unique_name underlying=\(WeiBeiLog.code(error), privacy: .public)")
        }
        return .conflict(suggestedFileName: uniqueCopyURL(in: directory, preferred: preferred).lastPathComponent)
    }

    private static func importedContentsMatch(from sourceURL: URL, at importedURL: URL, preparedHTML: Data?) throws -> Bool {
        if let html = preparedHTML {
            guard try importedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == html.count else { return false }
            return try Data(contentsOf: importedURL) == html
        }
        return try filesHaveIdenticalContents(sourceURL, importedURL)
    }

    static func filesHaveIdenticalContents(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let lhsSize = try lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        let rhsSize = try rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        guard lhsSize == rhsSize else { return false }
        guard let lhsHandle = try? FileHandle(forReadingFrom: lhs),
              let rhsHandle = try? FileHandle(forReadingFrom: rhs) else { throw CocoaError(.fileReadUnknown) }
        defer {
            try? lhsHandle.close()
            try? rhsHandle.close()
        }
        while true {
            let a = try lhsHandle.read(upToCount: comparisonChunkSize) ?? Data()
            let b = try rhsHandle.read(upToCount: comparisonChunkSize) ?? Data()
            if a != b { return false }
            if a.isEmpty { return true }
        }
    }

    public static func uniqueCopyURL(in directory: URL, preferred: URL) -> URL {
        let stem = preferred.deletingPathExtension().lastPathComponent
        let ext = preferred.pathExtension
        var index = 2
        while true {
            let candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }
}
