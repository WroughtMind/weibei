import Darwin
import Foundation

/// Silent per-note backup ring used before overwriting external Markdown.
public enum NoteBackupRing {
    public static let maxBackupsPerNote = 20, maxTotalBytes: Int64 = 50 * 1_024 * 1_024, subdirectoryName = "Backups"

    public struct Entry: Equatable, Sendable {
        public var url: URL
        public var itemID: String
        public var timestamp: Date
        public var byteCount: Int64
        public init(url: URL, itemID: String, timestamp: Date, byteCount: Int64) { (self.url, self.itemID, self.timestamp, self.byteCount) = (url, itemID, timestamp, byteCount) }
    }

    private static let allowedIDScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
    private static let trimIDSet = CharacterSet(charactersIn: "._"), lock = NSLock()
    private static var trackedBytesByRoot: [String: Int64] = [:]
    private static let fallbackISOFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let fallbackISOPlain = ISO8601DateFormatter()
    private static let emptyIDError = NSError(domain: "WeiBei.NoteBackupRing", code: 1, userInfo: [NSLocalizedDescriptionKey: "备份环需要非空笔记 ID"])

    public static func defaultRootURL(fileManager: FileManager = .default) -> URL {
        (fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)).appendingPathComponent("WeiBei/\(subdirectoryName)", isDirectory: true)
    }

    @discardableResult
    public static func capture(sourceURL: URL, itemID: String, rootURL: URL, now: Date = Date(), fileManager: FileManager = .default) throws -> Entry? {
        guard !sanitizeItemID(itemID).isEmpty else { throw emptyIDError }
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
        return try capture(content: Data(contentsOf: sourceURL, options: [.mappedIfSafe]), itemID: itemID, rootURL: rootURL, now: now, fileManager: fileManager)
    }

    @discardableResult
    public static func capture(content: Data, itemID: String, rootURL: URL, now: Date = Date(), fileManager: FileManager = .default) throws -> Entry {
        let sanitizedID = sanitizeItemID(itemID)
        guard !sanitizedID.isEmpty else { throw emptyIDError }
        let noteDirectory = rootURL.appendingPathComponent(sanitizedID, isDirectory: true)
        try fileManager.createDirectory(at: noteDirectory, withIntermediateDirectories: true)
        let existing = Set(((try? fileManager.contentsOfDirectory(atPath: noteDirectory.path)) ?? []).filter { !$0.hasPrefix(".") })
        let targetURL = noteDirectory.appendingPathComponent(backupFileName(for: now, existing: existing))
        try content.write(to: targetURL, options: [.atomic])
        let entry = Entry(url: targetURL, itemID: sanitizedID, timestamp: now, byteCount: Int64(content.count))

        let noteEntries = try entries(in: noteDirectory, itemID: sanitizedID, fileManager: fileManager).sorted { $0.timestamp > $1.timestamp }
        let kept = noteEntries.prefix(maxBackupsPerNote), dropped = noteEntries.dropFirst(maxBackupsPerNote)
        dropped.forEach { try? fileManager.removeItem(at: $0.url) }
        let noteBytes = kept.reduce(Int64(0)) { $0 + $1.byteCount }, removedBytes = dropped.reduce(Int64(0)) { $0 + $1.byteCount }
        let rootKey = rootURL.standardizedFileURL.path
        let estimated = lock.withLock { trackedBytesByRoot[rootKey] }.map { max(noteBytes, $0 + entry.byteCount - removedBytes) } ?? totalRingBytes(rootURL: rootURL, skipNoteID: sanitizedID, seedBytes: noteBytes, fileManager: fileManager)
        lock.withLock { trackedBytesByRoot[rootKey] = estimated }
        if estimated > maxTotalBytes { try prune(rootURL: rootURL, fileManager: fileManager) }
        return entry
    }

    public static func list(itemID: String, rootURL: URL, fileManager: FileManager = .default) throws -> [Entry] {
        let sanitizedID = sanitizeItemID(itemID), dir = rootURL.appendingPathComponent(sanitizedID, isDirectory: true)
        return fileManager.fileExists(atPath: dir.path) ? try entries(in: dir, itemID: sanitizedID, fileManager: fileManager).sorted { $0.timestamp > $1.timestamp } : []
    }

    public static func listAll(rootURL: URL, fileManager: FileManager = .default) throws -> [Entry] {
        try noteDirectories(in: rootURL, fileManager: fileManager).flatMap { try entries(in: $0, itemID: $0.lastPathComponent, fileManager: fileManager) }.sorted { $0.timestamp > $1.timestamp }
    }

    public static func prune(rootURL: URL, fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: rootURL.path) else { return }
        var kept: [Entry] = [], countByNote: [String: Int] = [:]
        for entry in try listAll(rootURL: rootURL, fileManager: fileManager) {
            if countByNote[entry.itemID, default: 0] < maxBackupsPerNote {
                countByNote[entry.itemID, default: 0] += 1
                kept.append(entry)
            } else { try? fileManager.removeItem(at: entry.url) }
        }
        var total = kept.reduce(Int64(0)) { $0 + $1.byteCount }
        for entry in kept.reversed() where total > maxTotalBytes {
            try? fileManager.removeItem(at: entry.url)
            total -= entry.byteCount
        }
        for dir in (try? noteDirectories(in: rootURL, fileManager: fileManager)) ?? [] where ((try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty { try? fileManager.removeItem(at: dir) }
        lock.withLock { trackedBytesByRoot[rootURL.standardizedFileURL.path] = total }
    }

    public static func sanitizeItemID(_ raw: String) -> String {
        var result = "", prevUnderscore = false
        for scalar in raw.unicodeScalars {
            if allowedIDScalars.contains(scalar) && scalar != "_" {
                result.unicodeScalars.append(scalar)
                prevUnderscore = false
            } else if !prevUnderscore {
                result.append("_")
                prevUnderscore = true
            }
        }
        let trimmed = result.trimmingCharacters(in: trimIDSet)
        return trimmed.isEmpty ? "item" : String(trimmed.prefix(120))
    }

    private static func noteDirectories(in rootURL: URL, fileManager: FileManager) throws -> [URL] {
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private static func totalRingBytes(rootURL: URL, skipNoteID: String, seedBytes: Int64, fileManager: FileManager) -> Int64 {
        ((try? noteDirectories(in: rootURL, fileManager: fileManager)) ?? []).filter { $0.lastPathComponent != skipNoteID }.reduce(seedBytes) { total, dir in
            total + ((try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []).filter { $0.pathExtension.lowercased() == "md" }.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
    }

    private static func backupFileName(for date: Date, existing: Set<String>) -> String {
        let (q, r) = Int64((date.timeIntervalSince1970 * 1000).rounded()).quotientAndRemainder(dividingBy: 1000)
        var secs = time_t(r < 0 ? q - 1 : q), t = Darwin.tm()
        gmtime_r(&secs, &t)
        let stamp = String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", Int(t.tm_year) + 1900, Int(t.tm_mon) + 1, Int(t.tm_mday), Int(t.tm_hour), Int(t.tm_min), Int(t.tm_sec), Int(r < 0 ? r + 1000 : r))
        if !existing.contains("\(stamp).md") { return "\(stamp).md" }
        var index = 2
        while existing.contains("\(stamp)-\(index).md") { index += 1 }
        return "\(stamp)-\(index).md"
    }

    private static func entries(in dir: URL, itemID: String, fileManager: FileManager) throws -> [Entry] {
        try fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]).compactMap { url in
            guard url.pathExtension.lowercased() == "md" else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return Entry(url: url, itemID: itemID, timestamp: parseTimestamp(fromFileName: url.lastPathComponent) ?? values?.contentModificationDate ?? .distantPast, byteCount: Int64(values?.fileSize ?? 0))
        }
    }

    private static func parseTimestamp(fromFileName name: String) -> Date? {
        var core = name.lastIndex(of: ".").map { name[..<$0] } ?? name[...]
        if let dash = core.lastIndex(of: "-"), dash > core.startIndex, !core[core.index(after: dash)...].isEmpty, core[core.index(after: dash)...].allSatisfy({ $0.isASCII && $0.isNumber }) { core = core[..<dash] }
        let b = Array(core.utf8)
        func digits(_ start: Int, _ count: Int) -> Int? {
            guard (1...9).contains(count) else { return nil }
            var acc = 0
            for i in start..<(start + count) {
                let d = Int(b[i]) - 48
                guard (0...9).contains(d) else { return nil }
                acc = acc * 10 + d
            }
            return acc
        }
        if b.count >= 20, b[4] == 45, b[7] == 45, b[10] == 84, (b[13] == 58 || b[13] == 45), (b[16] == 58 || b[16] == 45), (b[b.count - 1] == 90 || b[b.count - 1] == 122),
           let yr = digits(0, 4), let mo = digits(5, 2), let dy = digits(8, 2), let hr = digits(11, 2), let mn = digits(14, 2), let sc = digits(17, 2),
           (1...12).contains(mo), (1...31).contains(dy), (0...23).contains(hr), (0...59).contains(mn), (0...60).contains(sc),
           let frac: Double = b.count == 20 ? Double?(0) : (b[19] == 46 ? digits(20, b.count - 21).map { Double($0) / pow(10.0, Double(b.count - 21)) } : nil) {
            let y = mo <= 2 ? yr - 1 : yr, era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
            let days = Int64(era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + dy - 719_469)
            return Date(timeIntervalSince1970: Double(days * 86_400 + Int64(hr * 3600 + mn * 60 + sc)) + frac)
        }
        let str = String(core)
        return lock.withLock { fallbackISOFractional.date(from: str) ?? fallbackISOPlain.date(from: str) }
    }
}
