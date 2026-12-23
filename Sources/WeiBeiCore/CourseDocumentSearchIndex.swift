import CryptoKit
import Darwin
import Foundation
import PDFKit
import SQLite3
import SwiftSoup

private enum SQLValue {
    case text(String), int64(Int64)
    static func int(_ v: Int) -> SQLValue { .int64(Int64(v)) }
}

private final class SQLiteDB {
    let handle: OpaquePointer
    let lock = NSRecursiveLock()
    private var cache: [String: OpaquePointer] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(handle: OpaquePointer) { self.handle = handle }
    deinit {
        cache.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(handle)
    }

    func withTransaction(_ mode: String = "IMMEDIATE", _ body: () -> Bool) -> Bool {
        lock.withLock {
            guard exec("BEGIN \(mode)") else { return false }
            if body(), exec("COMMIT") { return true }
            _ = exec("ROLLBACK")
            return false
        }
    }

    func withCancellationProgress(_ body: () -> Void) {
        lock.withLock {
            sqlite3_progress_handler(handle, 1_000, { _ in withUnsafeCurrentTask { $0?.isCancelled == true ? Int32(1) : 0 } }, nil)
            defer { sqlite3_progress_handler(handle, 0, nil, nil) }
            body()
        }
    }

    @discardableResult func exec(_ sql: String) -> Bool { lock.withLock { sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK } }
    func run(_ sql: String, _ params: [SQLValue] = [], cache: Bool = true) -> Bool { withStatement(sql, params, cache: cache) { sqlite3_step($0) == SQLITE_DONE } ?? false }
    func scalarInt64(_ sql: String, _ params: [SQLValue] = []) -> Int64? { withStatement(sql, params, cache: true) { sqlite3_step($0) == SQLITE_ROW ? sqlite3_column_int64($0, 0) : nil } }
    func scalarText(_ sql: String, _ params: [SQLValue] = []) -> String? { withStatement(sql, params, cache: true) { sqlite3_step($0) == SQLITE_ROW ? Self.text($0, 0) : nil } }
    func lastInsertRowID() -> Int64 { lock.withLock { sqlite3_last_insert_rowid(handle) } }

    @discardableResult func query(_ sql: String, _ params: [SQLValue] = [], cache: Bool = true, row: (OpaquePointer) -> Bool) -> Bool {
        withStatement(sql, params, cache: cache) { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW, row(stmt) {}
            return true
        } ?? false
    }
    func each(_ sql: String, _ params: [SQLValue] = [], cache: Bool = true, _ row: (OpaquePointer) -> Void) {
        _ = withStatement(sql, params, cache: cache) { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
            return true
        }
    }
    func collect<T>(_ sql: String, _ params: [SQLValue] = [], cache: Bool = true, _ map: (OpaquePointer) -> T?) -> [T] {
        var out: [T] = []
        each(sql, params, cache: cache) { if let v = map($0) { out.append(v) } }
        return out
    }

    private func withStatement<T>(_ sql: String, _ params: [SQLValue], cache cacheable: Bool, _ body: (OpaquePointer) -> T?) -> T? {
        lock.withLock {
            var prepared: OpaquePointer?
            let stmt: OpaquePointer
            if cacheable, let cached = cache.removeValue(forKey: sql) { stmt = cached }
            else if sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let p = prepared { stmt = p }
            else { return nil }
            defer {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                if cacheable, cache[sql] == nil, cache.count < 64 { cache[sql] = stmt } else { sqlite3_finalize(stmt) }
            }
            for (i, param) in params.enumerated() {
                switch param {
                case .text(let v): sqlite3_bind_text(stmt, Int32(i + 1), v, -1, Self.transient)
                case .int64(let v): sqlite3_bind_int64(stmt, Int32(i + 1), v)
                }
            }
            return body(stmt)
        }
    }

    static func text(_ s: OpaquePointer, _ col: Int32) -> String? { sqlite3_column_text(s, col).map { String(cString: $0) } }
    static func str(_ s: OpaquePointer, _ col: Int32) -> String { text(s, col) ?? "" }
    static func int(_ s: OpaquePointer, _ col: Int32) -> Int { Int(sqlite3_column_int64(s, col)) }
    static func double(_ s: OpaquePointer, _ col: Int32) -> Double { sqlite3_column_double(s, col) }
    static func isNull(_ s: OpaquePointer, _ col: Int32) -> Bool { sqlite3_column_type(s, col) == SQLITE_NULL }
}

public struct CourseDocumentIndexResult: Sendable {
    public var text, nextCursor, sourceRevision: String?
    public var passages: [CourseDocumentPassage]
    public var isTruncated: Bool
    public var rank: Double?
    public var availability: CourseDocumentIndexAvailability
    public var indexedPageCount, totalPageCount: Int?
    public var uncoveredPageIndexes, failedPageIndexes: [Int]
    public var failedPageReasons: [Int: String]

    public init(text: String?, isTruncated: Bool, rank: Double? = nil, availability: CourseDocumentIndexAvailability = .ready, nextCursor: String? = nil, sourceRevision: String? = nil, indexedPageCount: Int? = nil, totalPageCount: Int? = nil, uncoveredPageIndexes: [Int] = [], failedPageIndexes: [Int] = [], failedPageReasons: [Int: String] = [:], passages: [CourseDocumentPassage] = []) {
        (self.text, self.passages, self.isTruncated, self.rank, self.availability, self.nextCursor) = (text, passages, isTruncated, rank, availability, nextCursor)
        (self.sourceRevision, self.indexedPageCount, self.totalPageCount, self.uncoveredPageIndexes, self.failedPageIndexes, self.failedPageReasons) = (sourceRevision, indexedPageCount, totalPageCount, uncoveredPageIndexes, failedPageIndexes, failedPageReasons)
    }
}

public enum CourseDocumentIndexAvailability: Sendable, Equatable { case ready, indexing, unavailable }

public typealias CourseNativePDFTextLoader = @Sendable (_ url: URL, _ pageIndexes: [Int], _ maximumCharactersPerPage: Int, _ timeout: TimeInterval) -> [Int: BoundedPDFTextPage]?
public typealias CoursePDFOCRPageLoader = (_ document: PDFDocument, _ pageIndex: Int) -> PDFOCRPageOutcome

public final class CourseDocumentSearchIndex: @unchecked Sendable {
    private final class PDFExtraction: Sendable {
        let text: String, kind: String
        init(_ text: String, _ kind: String) { (self.text, self.kind) = (text, kind) }
    }

    // A read can finish before Vision has finished with its private copy.
    private final class PDFSnapshot: @unchecked Sendable {
        let url: URL, document: PDFDocument
        init?(url: URL) {
            guard let document = PDFDocument(url: url) else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            (self.url, self.document) = (url, document)
        }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    // Requested pages should not sit behind a whole course's background indexing.
    private let requestedOCRQueue = DispatchQueue(label: "com.changfenhuang.weibei.course-index.requested-ocr", qos: .userInitiated)
    private var pendingOCR: [String: PDFExtraction] = [:]
    private let unstoredPages = NSCache<NSString, PDFExtraction>()

    private struct ReadCursor: Codable {
        var version = 1
        var itemID, sourceRevision: String
        var location: String?
        var sortOrder, characterOffset: Int
    }
    private struct FileState {
        var signature: String
        var isComplete, hasPartialExtraction: Bool
        var chunkCount: Int
    }
    private struct PDFIndexStatus {
        var pageCount: Int
        var indexedPageIndexes: Set<Int> = []
        var failedPageReasons: [Int: String] = [:]
        var uncoveredPageIndexes: [Int] { pageCount > 0 ? Set(0..<pageCount).subtracting(indexedPageIndexes).sorted() : [] }
    }
    private struct FileMetadata: Equatable {
        var modified: TimeInterval
        var size: UInt64
        init(_ st: Darwin.stat) { (modified, size) = (TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000, UInt64(max(st.st_size, 0))) }
        func isCurrent(_ fd: Int32) -> Bool {
            var st = Darwin.stat()
            return Darwin.fstat(fd, &st) == 0 && FileMetadata(st) == self
        }
    }
    private final class VerifiedRegularFile {
        let descriptor: Int32
        let metadata: FileMetadata
        init?(item: StudyItem) {
            guard let url = item.url else { return nil }
            let fd = url.withUnsafeFileSystemRepresentation { $0.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW) } ?? -1 }
            guard fd >= 0 else { return nil }
            var st = Darwin.stat()
            guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                Darwin.close(fd)
                return nil
            }
            if let expected = item.importedFileIdentity,
               ImportedFileIdentity(volumeID: UInt64(st.st_dev), fileID: UInt64(st.st_ino), birthTimeSeconds: Int64(st.st_birthtimespec.tv_sec), birthTimeNanoseconds: Int64(st.st_birthtimespec.tv_nsec)) != expected {
                WeiBeiLog.workspace.notice("search_index_identity_refreshed")
            }
            (descriptor, metadata) = (fd, FileMetadata(st))
        }
        deinit { Darwin.close(descriptor) }
        func readData(afterOpen: (() -> Void)?) -> Data? {
            afterOpen?()
            guard Darwin.lseek(descriptor, 0, SEEK_SET) >= 0, let data = try? FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd(),
                  metadata.isCurrent(descriptor), UInt64(data.count) == metadata.size else { return nil }
            return data
        }
    }
    private struct PassageCollector {
        let decoded: ReadCursor?
        let cursorID: String
        let revision, scope: String?
        let continueWhenZero: Bool
        var remaining: Int
        var output: [CourseDocumentPassage] = []
        var nextCursor: String?
        var invalidOffset = false
        var joinedText: String? { output.isEmpty ? nil : output.map(\.text).joined() }

        mutating func visit(_ passage: CourseDocumentPassage, order: Int, page: Int? = nil, location: String? = nil) -> Bool {
            guard passage.matches(page: page, location: location), order >= (decoded?.sortOrder ?? 0) else { return true }
            let offset = order == decoded?.sortOrder ? decoded!.characterOffset : 0
            guard offset <= passage.text.count else {
                invalidOffset = true
                return false
            }
            let unread = passage.text.dropFirst(offset), consumed = min(unread.count, max(remaining, 0))
            if consumed > 0 {
                var part = passage
                part.text = String(unread.prefix(consumed))
                output.append(part)
                remaining -= consumed
            }
            if consumed < unread.count, let revision {
                nextCursor = CourseDocumentSearchIndex.encodeCursor(itemID: cursorID, revision: revision, location: scope, sortOrder: order, offset: offset + consumed)
                return false
            }
            return remaining > 0 || continueWhenZero
        }
    }
    private typealias TextSection = (location: String, heading: String?, text: String)
    private typealias ScheduledItem = (item: StudyItem, storageID: String, signature: String)

    private static let maximumDatabaseBytes: UInt64 = 1_024 * 1_024 * 1_024, maximumSQLiteBytes: UInt64 = 768 * 1_024 * 1_024
    private static let maximumPDFPageCharacters = 128_000, chunkJoin = "FROM chunk_index ci JOIN chunks ON chunks.rowid = ci.chunk_rowid WHERE ci.item_id = ?"
    private static let nonLetterOrNumberRegex = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}]"#)
    private static let termWordScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
    private static let htmlBlockWhitespace = CharacterSet(charactersIn: "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
    private static let htmlIgnoredTags: Set<String> = ["script", "style", "noscript", "template", "title"], htmlHeadingTags: Set<String> = ["h1", "h2", "h3", "h4"], htmlLeafBlockTags: Set<String> = ["p", "li", "figcaption", "pre"]
    private static let htmlBlockTags: Set<String> = ["p", "div", "li", "tr", "td", "th", "blockquote", "pre", "section", "article", "header", "footer", "nav", "main", "aside", "figure", "figcaption", "h5", "h6", "dt", "dd", "hr", "table", "ul", "ol"]

    private let databaseURL: URL
    private let nativePDFTextLoader: CourseNativePDFTextLoader
    private let pdfOCRPageLoader: CoursePDFOCRPageLoader
    private let verifiedFileDidOpen: (@Sendable () -> Void)?
    private let indexingQueue = DispatchQueue(label: "com.changfenhuang.weibei.course-index", qos: .utility), metadataQueue = DispatchQueue(label: "com.changfenhuang.weibei.course-index.metadata", qos: .utility), ocrQueue = DispatchQueue(label: "com.changfenhuang.weibei.course-index.ocr", qos: .utility)
    private let schedulingLock = NSLock(), itemIndexLockRegistryLock = NSLock(), databaseCondition = NSCondition()
    private var persistentDatabase: SQLiteDB?
    private var databaseLeaseCount = 0, isDatabaseInvalidated = false
    private var scheduledSignatures: Set<String> = []
    private var initialIndexCompletions: [String: DispatchGroup] = [:]
    private var expectedSignaturesByStorageID: [String: String] = [:]
    private var itemIndexLocks: [String: NSLock] = [:]

    public init(
        databaseURL: URL, verifiedFileDidOpen: (@Sendable () -> Void)? = nil,
        nativePDFTextLoader: @escaping CourseNativePDFTextLoader = { BoundedPDFTextExtractor.pages(from: $0, pageIndexes: $1, maximumCharactersPerPage: $2, timeout: $3) },
        pdfOCRPageLoader: @escaping CoursePDFOCRPageLoader = { PDFOCRTextExtractor.pageOutcome(from: $0, pageIndex: $1) }
    ) {
        (self.databaseURL, self.verifiedFileDidOpen, self.nativePDFTextLoader, self.pdfOCRPageLoader) = (databaseURL, verifiedFileDidOpen, nativePDFTextLoader, pdfOCRPageLoader)
        let dir = databaseURL.deletingLastPathComponent()
        Self.ensurePrivateDir(dir)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("ReadSnapshots", isDirectory: true))
        _ = withDatabase { db in
            db.exec("PRAGMA auto_vacuum=INCREMENTAL; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; CREATE TABLE IF NOT EXISTS files (item_id TEXT PRIMARY KEY, signature TEXT NOT NULL, kind TEXT NOT NULL, page_count INTEGER NOT NULL DEFAULT 0, processed_count INTEGER NOT NULL DEFAULT 0, is_complete INTEGER NOT NULL DEFAULT 0, chunk_count INTEGER NOT NULL DEFAULT 0)")
            db.exec("ALTER TABLE files ADD COLUMN chunk_count INTEGER NOT NULL DEFAULT 0")
            db.exec("CREATE TABLE IF NOT EXISTS processed_pages (item_id TEXT NOT NULL, page_index INTEGER NOT NULL, extraction_kind TEXT NOT NULL, PRIMARY KEY (item_id, page_index)); UPDATE processed_pages SET extraction_kind = 'ocr-failed-unknown' WHERE extraction_kind = 'failed'; CREATE TABLE IF NOT EXISTS native_attempted_pages (item_id TEXT NOT NULL, page_index INTEGER NOT NULL, PRIMARY KEY (item_id, page_index)); CREATE VIRTUAL TABLE IF NOT EXISTS chunks USING fts5(item_id UNINDEXED, sort_order UNINDEXED, location UNINDEXED, text UNINDEXED, terms, tokenize = 'unicode61 remove_diacritics 2'); CREATE TABLE IF NOT EXISTS chunk_index (chunk_rowid INTEGER PRIMARY KEY, item_id TEXT NOT NULL, sort_order INTEGER NOT NULL); CREATE INDEX IF NOT EXISTS chunk_index_item_sort ON chunk_index(item_id, sort_order)")
        }
    }

    deinit {
        databaseCondition.withLock {
            isDatabaseInvalidated = true
            while databaseLeaseCount > 0 { databaseCondition.wait() }
            persistentDatabase = nil
        }
    }

    private static func emptyResult(_ availability: CourseDocumentIndexAvailability, truncated: Bool = false) -> CourseDocumentIndexResult { .init(text: nil, isTruncated: truncated, availability: availability) }

    private static func makeResult(
        text: String? = nil, isTruncated: Bool, rank: Double? = nil, availability: CourseDocumentIndexAvailability, nextCursor: String? = nil,
        revision: String? = nil, pdf: PDFIndexStatus? = nil, totalPages: Int? = nil, extraFailures: [Int: String] = [:], passages: [CourseDocumentPassage] = []
    ) -> CourseDocumentIndexResult {
        let reasons = (pdf?.failedPageReasons ?? [:]).merging(extraFailures) { _, current in current }
        return .init(text: text, isTruncated: isTruncated, rank: rank, availability: availability, nextCursor: nextCursor, sourceRevision: revision, indexedPageCount: pdf?.indexedPageIndexes.count, totalPageCount: totalPages ?? pdf?.pageCount, uncoveredPageIndexes: pdf?.uncoveredPageIndexes ?? [], failedPageIndexes: reasons.keys.sorted(), failedPageReasons: reasons, passages: passages)
    }

    public func schedule(_ items: [StudyItem]) { enqueue(items, replaceAll: false) }
    public func synchronize(_ items: [StudyItem]) { enqueue(items, replaceAll: true) }

    private func enqueue(_ items: [StudyItem], replaceAll: Bool) {
        metadataQueue.async { [weak self] in
            guard let self else { return }
            let scheduled = items.compactMap { Self.scheduledItem($0) }
            self.schedulingLock.withLock {
                if replaceAll { self.expectedSignaturesByStorageID = Dictionary(uniqueKeysWithValues: scheduled.map { ($0.storageID, $0.signature) }) }
                else { for s in scheduled { self.expectedSignaturesByStorageID[s.storageID] = s.signature } }
            }
            if replaceAll { self.schedulePrune(Set(scheduled.map(\.storageID))) }
            scheduled.forEach(self.schedule)
        }
    }

    @discardableResult
    public func retryFailedPDFPages(in item: StudyItem) -> Bool {
        guard item.kind == .pdf, let s = Self.scheduledItem(item) else { return false }
        let reset = withItemLock(for: s.storageID) { () -> Bool in
            guard matchesCurrent(item, s.storageID, s.signature) else { return false }
            return withDatabase { db in
                db.withTransaction {
                    let id = SQLValue.text(s.storageID), pred = "item_id = ? AND extraction_kind LIKE 'ocr-failed-%'"
                    guard isExpected(s.signature, for: s.storageID), storedSignatureMatches(s.storageID, s.signature, in: db),
                          (db.scalarInt64("SELECT COUNT(*) FROM processed_pages WHERE \(pred)", [id]) ?? 0) > 0 else { return false }
                    return db.run("DELETE FROM native_attempted_pages WHERE item_id = ? AND page_index IN (SELECT page_index FROM processed_pages WHERE \(pred))", [id, id])
                        && db.run("DELETE FROM processed_pages WHERE \(pred)", [id])
                        && db.run("UPDATE files SET processed_count = (SELECT COUNT(*) FROM processed_pages WHERE item_id = ?), is_complete = 0 WHERE item_id = ? AND signature = ?", [id, id, .text(s.signature)])
                }
            } ?? false
        } ?? false
        if reset { schedule(s) }
        return reset
    }

    public func verifiedSnapshot(of item: StudyItem, maximumBytes: UInt64) -> URL? {
        guard let file = VerifiedRegularFile(item: item), file.metadata.size > 0, file.metadata.size <= maximumBytes else { return nil }
        return temporarySnapshot(of: file)
    }

    public func lookup(items: [StudyItem], query: String, maximumCharactersPerItem: Int = 24_000, waitForInitialResults: Bool = true) -> [String: CourseDocumentIndexResult] {
        var mappings: [(item: StudyItem, itemID: String, storageID: String)] = [], scheduledItems: [ScheduledItem] = [], seenIDs = Set<String>()
        for item in items where item.url != nil {
            let sid = Self.sha256Hex(item.id)
            mappings.append((item, item.id, sid))
            if seenIDs.insert(sid).inserted, let s = Self.scheduledItem(item, storageID: sid) { scheduledItems.append(s) }
        }
        refreshChangedItemsForLookup(requestedStorageIDs: seenIDs, scheduledItems: scheduledItems)
        if waitForInitialResults { waitForInitialIndexing(scheduledItems) }
        guard !Task.isCancelled else { return [:] }

        return withLockedDatabase { db -> [String: CourseDocumentIndexResult] in
            guard db.exec("BEGIN DEFERRED") else { return [:] }
            defer { db.exec("COMMIT") }
            var output: [String: CourseDocumentIndexResult] = [:]
            db.withCancellationProgress {
                let requestedIDs = Array(seenIDs), (expected, activeKeys) = schedulingLock.withLock { (expectedSignaturesByStorageID, scheduledSignatures) }
                let states = fileStates(for: requestedIDs, in: db), pdfStatuses = pdfIndexStatuses(for: requestedIDs, in: db)
                var liveStates: [String: FileState] = [:], rankedBySID: [String: [(sortOrder: Int, text: String, rank: Double)]] = [:]
                for m in mappings where liveStates[m.storageID] == nil {
                    guard let sig = expected[m.storageID], let state = states[m.storageID], state.signature == sig else { continue }
                    let current = Self.fileSignature(for: m.item)
                    if current == sig { liveStates[m.storageID] = state }
                    else if current != nil { schedule([m.item]) }
                    else {
                        schedulePrune(schedulingLock.withLock {
                            expectedSignaturesByStorageID.removeValue(forKey: m.storageID)
                            return Set(expectedSignaturesByStorageID.keys)
                        })
                    }
                }
                let terms = Array(Self.searchTerms(in: query).prefix(32))
                if !terms.isEmpty, !liveStates.isEmpty {
                    let ids = Array(liveStates.keys), filter = ids.count <= 400 ? " AND item_id IN (\(Array(repeating: "?", count: ids.count).joined(separator: ",")))" : ""
                    let sql = "WITH m AS (SELECT item_id, sort_order, text, bm25(chunks) AS r FROM chunks WHERE terms MATCH ?\(filter)), k AS (SELECT item_id, sort_order, text, r, ROW_NUMBER() OVER (PARTITION BY item_id ORDER BY r) AS rn FROM m) SELECT item_id, sort_order, text, r FROM k WHERE rn <= 12 ORDER BY r LIMIT 6000"
                    let params: [SQLValue] = [.text(Self.ftsExpression(terms, op: "OR"))] + (ids.count <= 400 ? ids.map(SQLValue.text) : [])
                    db.query(sql, params, cache: filter.isEmpty) { stmt in
                        guard !Task.isCancelled else { return false }
                        guard let sid = SQLiteDB.text(stmt, 0), liveStates[sid] != nil, let text = SQLiteDB.text(stmt, 2), !text.isEmpty else { return true }
                        if rankedBySID[sid, default: []].count < 12 { rankedBySID[sid, default: []].append((SQLiteDB.int(stmt, 1), text, SQLiteDB.double(stmt, 3))) }
                        return true
                    }
                }
                let limit = max(maximumCharactersPerItem, 1)
                for m in mappings {
                    let state = liveStates[m.storageID], chunks = state == nil ? [] : (rankedBySID[m.storageID] ?? []).sorted { $0.sortOrder < $1.sortOrder }
                    let joined = chunks.map(\.text).joined(separator: "\n\n"), sig = expected[m.storageID], isIndexing = sig.map { activeKeys.contains("\(m.storageID)#\($0)") } == true
                    output[m.itemID] = Self.makeResult(text: joined.isEmpty ? nil : String(joined.prefix(limit)), isTruncated: state?.isComplete != true || state?.hasPartialExtraction == true || (state?.chunkCount ?? 0) > chunks.count || joined.count > limit, rank: chunks.map(\.rank).min(), availability: state?.isComplete == true ? .ready : (isIndexing ? .indexing : .unavailable), revision: state == nil ? nil : sig, pdf: state == nil ? nil : pdfStatuses[m.storageID])
                }
            }
            return output
        } ?? [:]
    }

    private func withPreparedIndexedItem(_ item: StudyItem, body: (SQLiteDB, ScheduledItem) -> ([CourseDocumentPassage], String?)) -> CourseDocumentIndexResult {
        guard let s = Self.scheduledItem(item) else { return Self.emptyResult(.unavailable) }
        refreshChangedItemsForLookup(requestedStorageIDs: [s.storageID], scheduledItems: [s])
        waitForInitialIndexing([s])
        guard !Task.isCancelled else { return Self.emptyResult(.unavailable) }
        return withLockedDatabase { db -> CourseDocumentIndexResult in
            guard Self.fileSignature(for: item) == s.signature, let state = fileStates(for: [s.storageID], in: db)[s.storageID], state.signature == s.signature else { return Self.emptyResult(.indexing) }
            let (passages, nextCursor) = body(db, s)
            return Self.makeResult(isTruncated: !state.isComplete || state.hasPartialExtraction, availability: state.isComplete ? .ready : .indexing, nextCursor: nextCursor, revision: s.signature, pdf: pdfIndexStatuses(for: [s.storageID], in: db)[s.storageID], passages: passages)
        } ?? Self.emptyResult(.unavailable)
    }

    private static func appendChunkBody(_ raw: String, location: String, kind: StudyItemKind, to text: inout String) {
        if kind == .pdf, raw.hasPrefix(location + "\n") { text += raw.dropFirst(location.count + 1) }
        else if kind == .html, !text.isEmpty, let nl = raw.firstIndex(of: "\n") { text += raw[raw.index(after: nl)...] }
        else { text += raw }
    }

    public func searchPassages(item: StudyItem, query: String) -> CourseDocumentIndexResult {
        withPreparedIndexedItem(item) { db, s in
            guard !query.isEmpty else { return ([], nil) }
            var passages: [CourseDocumentPassage] = [], ftsHits: [(sortOrder: Int, location: String)] = []
            func emit(_ loc: String, _ text: String) {
                if let excerpt = CourseDocumentPassage(storedLocation: loc, text: text).excerpt(matching: query) { passages.append(excerpt) }
            }
            let terms = Array(Self.searchTerms(in: query).prefix(16))
            if !terms.isEmpty {
                db.query("SELECT ci.sort_order, chunks.location FROM chunks JOIN chunk_index ci ON ci.chunk_rowid = chunks.rowid WHERE terms MATCH ? AND ci.item_id = ? ORDER BY ci.sort_order", [.text(Self.ftsExpression(terms, op: "AND", prefix: true)), .text(s.storageID)]) { stmt in
                    guard !Task.isCancelled else { return false }
                    ftsHits.append((SQLiteDB.int(stmt, 0), SQLiteDB.str(stmt, 1)))
                    return true
                }
            }
            if !ftsHits.isEmpty {
                var covered = -1
                for hit in ftsHits where hit.sortOrder > covered {
                    guard !Task.isCancelled else { break }
                    var leading: [String] = [], trailing: [String] = [], text = ""
                    db.query("SELECT chunks.location, chunks.text \(Self.chunkJoin) AND ci.sort_order < ? ORDER BY ci.sort_order DESC", [.text(s.storageID), .int(hit.sortOrder)]) { stmt in
                        guard SQLiteDB.str(stmt, 0) == hit.location else { return false }
                        leading.append(SQLiteDB.str(stmt, 1))
                        return true
                    }
                    db.query("SELECT ci.sort_order, chunks.location, chunks.text \(Self.chunkJoin) AND ci.sort_order >= ? ORDER BY ci.sort_order ASC", [.text(s.storageID), .int(hit.sortOrder)]) { stmt in
                        guard SQLiteDB.str(stmt, 1) == hit.location else { return false }
                        covered = SQLiteDB.int(stmt, 0)
                        trailing.append(SQLiteDB.str(stmt, 2))
                        return true
                    }
                    for raw in leading.reversed() + trailing { Self.appendChunkBody(raw, location: hit.location, kind: item.kind, to: &text) }
                    emit(hit.location, text)
                }
                return (passages, nil)
            }
            var loc: String?, text = ""
            db.query("SELECT chunks.location, chunks.text \(Self.chunkJoin) ORDER BY ci.sort_order", [.text(s.storageID)]) { stmt in
                guard !Task.isCancelled else { return false }
                let nextLoc = SQLiteDB.str(stmt, 0)
                if let prev = loc, prev != nextLoc {
                    emit(prev, text)
                    text = ""
                }
                loc = nextLoc
                Self.appendChunkBody(SQLiteDB.str(stmt, 1), location: nextLoc, kind: item.kind, to: &text)
                return true
            }
            if let loc { emit(loc, text) }
            return (passages, nil)
        }
    }

    public func outlinePassages(item: StudyItem, offset: Int, limit: Int) -> CourseDocumentIndexResult {
        withPreparedIndexedItem(item) { db, s in
            var lastLoc: String?, count = 0, entries: [CourseDocumentPassage] = [], more = false
            db.query("SELECT chunks.location \(Self.chunkJoin) ORDER BY ci.sort_order", [.text(s.storageID)]) { stmt in
                guard !Task.isCancelled else { return false }
                let loc = SQLiteDB.str(stmt, 0)
                guard loc != lastLoc else { return true }
                lastLoc = loc
                let passage = CourseDocumentPassage(storedLocation: loc, text: "")
                guard !passage.location.isEmpty else { return true }
                count += 1
                if count <= offset { return true }
                guard entries.count < limit else {
                    more = true
                    return false
                }
                entries.append(passage)
                return true
            }
            return (entries, more ? String(offset + entries.count) : nil)
        }
    }

    public func outline(item: StudyItem, maximumEntries: Int = 24) -> [String] {
        outlinePassages(item: item, offset: 0, limit: maximumEntries).passages.map { [$0.location, $0.title].compactMap { $0 }.joined(separator: " ") }
    }

    private func readPDFPassages(item: StudyItem, scheduled s: ScheduledItem, page: Int?, location: String?, startingOrder: Int, visit: (CourseDocumentPassage, Int) -> Bool) -> CourseDocumentIndexResult {
        var snapshot: PDFSnapshot?
        func loadDocument() -> PDFSnapshot? {
            if snapshot == nil { snapshot = pdfSnapshot(for: item, signature: s.signature) }
            return snapshot
        }
        guard Self.fileSignature(for: item) == s.signature else { return Self.emptyResult(.unavailable) }
        schedulingLock.withLock { expectedSignaturesByStorageID[s.storageID] = s.signature }

        return withOptionalDatabase { db -> CourseDocumentIndexResult in
            let cachedCount = db.flatMap { storedPageCount(for: s.storageID, signature: s.signature, in: $0) }
            guard let pageCount = cachedCount ?? loadDocument()?.document.pageCount else { return Self.emptyResult(.unavailable) }
            let reqPage = page ?? location.flatMap { $0.hasPrefix("page-") ? Int($0.dropFirst(5)) : nil }
            if (location != nil && page == nil && reqPage == nil) || reqPage.map({ $0 < 1 || $0 > pageCount }) == true { return Self.emptyResult(.unavailable) }
            if let db, cachedCount == nil { _ = preparePDFRecord(item: item, storageID: s.storageID, signature: s.signature, pageCount: pageCount, in: db) }
            let firstPage = reqPage.map { $0 - 1 } ?? startingOrder / 1_000, endPage = reqPage ?? pageCount
            var partial = false, pending = false, failed: [Int: String] = [:], nextCursor: String?
            for pageIndex in firstPage..<max(firstPage, endPage) {
                guard !Task.isCancelled, Self.fileSignature(for: item) == s.signature else { return Self.emptyResult(.unavailable, truncated: true) }
                let cached = db.flatMap { cachedPDFPage(storageID: s.storageID, signature: s.signature, pageIndex: pageIndex, in: $0) }
                guard let ext = cached ?? pdfPageText(item: item, storageID: s.storageID, signature: s.signature, snapshot: loadDocument, pageIndex: pageIndex, in: db) else {
                    return Self.emptyResult(.unavailable, truncated: true)
                }
                pending = ext.kind == "ocr-pending"
                partial = partial || pending || ext.kind.hasSuffix("-partial")
                if ext.kind.hasPrefix("ocr-failed-") { failed[pageIndex] = String(ext.kind.dropFirst("ocr-failed-".count)) }
                let needsMore = visit(.init(storedLocation: "第 \(pageIndex + 1) 页", text: ext.text), pageIndex * 1_000)
                if pending || !needsMore {
                    if pageIndex + 1 < endPage { nextCursor = Self.encodeCursor(itemID: s.storageID, revision: s.signature, location: page.map { "page-\($0)" } ?? location, sortOrder: (pageIndex + 1) * 1_000, offset: 0) }
                    break
                }
            }
            return Self.makeResult(isTruncated: partial || !failed.isEmpty, availability: pending ? .indexing : (failed.isEmpty ? .ready : .unavailable), nextCursor: nextCursor, revision: s.signature, pdf: db.flatMap { pdfIndexStatuses(for: [s.storageID], in: $0)[s.storageID] }, totalPages: pageCount, extraFailures: failed)
        }
    }

    private func preparePDFRecord(item: StudyItem, storageID: String, signature: String, pageCount: Int, in db: SQLiteDB) -> Bool {
        db.withTransaction {
            guard matchesCurrent(item, storageID, signature) else { return false }
            if storedPageCount(for: storageID, signature: signature, in: db) == pageCount { return true }
            return deleteIndexedContent(for: storageID, in: db) && upsertFile(itemID: storageID, signature: signature, kind: item.kind, pageCount: pageCount, processedCount: 0, isComplete: pageCount == 0, chunkCount: 0, in: db)
        }
    }

    private func cachedPDFPage(storageID: String, signature: String, pageIndex: Int, in db: SQLiteDB) -> PDFExtraction? {
        db.lock.withLock {
            guard storedSignatureMatches(storageID, signature, in: db),
                  let kind = db.scalarText("SELECT extraction_kind FROM processed_pages WHERE item_id = ? AND page_index = ?", [.text(storageID), .int(pageIndex)]) else { return nil }
            var text = ""
            db.each("SELECT chunks.location, chunks.text \(Self.chunkJoin) AND ci.sort_order >= ? AND ci.sort_order < ? ORDER BY ci.sort_order", [.text(storageID), .int(pageIndex * 1_000), .int((pageIndex + 1) * 1_000)]) {
                Self.appendChunkBody(SQLiteDB.str($0, 1), location: SQLiteDB.str($0, 0), kind: .pdf, to: &text)
            }
            return PDFExtraction(text, kind)
        }
    }

    private func pdfPageText(item: StudyItem, storageID: String, signature: String, snapshot: () -> PDFSnapshot?, pageIndex: Int, backgroundIndexing: Bool = false, in db: SQLiteDB?) -> PDFExtraction? {
        let key = "\(storageID)#\(signature)#page-\(pageIndex)"
        var recognize: (@Sendable () -> Void)?
        let immediate = withItemLock(for: "\(storageID)#page-\(pageIndex)") { () -> PDFExtraction? in
            guard !Task.isCancelled, matchesCurrent(item, storageID, signature) else { return nil }
            if let pending = schedulingLock.withLock({ pendingOCR[key] }) { return pending }
            if let db, let cached = cachedPDFPage(storageID: storageID, signature: signature, pageIndex: pageIndex, in: db) { return cached }
            if let page = unstoredPages.object(forKey: key as NSString) { return page }
            guard let snapshot = snapshot() else { return nil }

            let hasImages = PDFOCRTextExtractor.containsImages(on: snapshot.document.page(at: pageIndex))
            let native = (!backgroundIndexing || hasImages) ? nativePDFTextLoader(snapshot.url, [pageIndex], Self.maximumPDFPageCharacters, 2)?[pageIndex] : nil
            guard !Task.isCancelled, matchesCurrent(item, storageID, signature) else { return nil }
            let text = native?.text ?? "", partial = native?.isPartial == true
            if Self.hasMeaningfulText(text), !hasImages {
                return storePDFPage(PDFExtraction(text, partial ? "text-partial" : "text"), item: item, storageID: storageID, signature: signature, pageIndex: pageIndex, in: db)
            }
            if !backgroundIndexing, Self.hasMeaningfulText(text), let db,
               replacePDFPage(itemID: storageID, signature: signature, pageIndex: pageIndex, pageText: text, kind: "text", awaitingOCR: true, in: db) {
                _ = markNativeAttempted(itemID: storageID, signature: signature, pageIndex: pageIndex, in: db)
            }
            let pending = PDFExtraction(text, "ocr-pending")
            schedulingLock.withLock { pendingOCR[key] = pending }
            recognize = { [self] in
                defer { schedulingLock.withLock { pendingOCR[key] = nil } }
                guard matchesCurrent(item, storageID, signature) else { return }
                let outcome = pdfOCRPageLoader(snapshot.document, pageIndex)
                let extraction = Self.combinePDFText(text, partial: partial, outcome: outcome)
                _ = withOptionalDatabase { db in
                    storePDFPage(extraction, item: item, storageID: storageID, signature: signature, pageIndex: pageIndex, in: db)
                }
            }
            return pending
        } ?? nil
        // Only the indexer runs recognition inline. Neither a first read nor a repeat joins it.
        if let recognize {
            if backgroundIndexing { recognize() }
            else { requestedOCRQueue.async(execute: recognize) }
        }
        return immediate
    }

    private static func combinePDFText(_ nativeText: String, partial: Bool, outcome: PDFOCRPageOutcome) -> PDFExtraction {
        switch outcome {
        case let .text(page):
            let seen = Set(page.lines.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
            let extras = nativeText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && !seen.contains($0) }
            let combined = ([page.text] + extras).joined(separator: "\n"), text = String(combined.prefix(maximumPDFPageCharacters))
            return PDFExtraction(text, text.count < combined.count || partial ? "ocr-partial" : "ocr")
        case .empty: return PDFExtraction(nativeText, partial ? "text-partial" : (nativeText.isEmpty ? "empty" : "text"))
        case let .failed(_, reason): return PDFExtraction(nativeText, "ocr-failed-\(reason.rawValue)")
        }
    }

    private func storePDFPage(_ extraction: PDFExtraction, item: StudyItem, storageID: String, signature: String, pageIndex: Int, in db: SQLiteDB?) -> PDFExtraction? {
        guard !Task.isCancelled, matchesCurrent(item, storageID, signature) else { return nil }
        if let db {
            if let cached = cachedPDFPage(storageID: storageID, signature: signature, pageIndex: pageIndex, in: db) { return cached }
            if replacePDFPage(itemID: storageID, signature: signature, pageIndex: pageIndex, pageText: extraction.text, kind: extraction.kind, in: db) {
                _ = markNativeAttempted(itemID: storageID, signature: signature, pageIndex: pageIndex, in: db)
                _ = updateFileProgress(itemID: storageID, signature: signature, in: db)
                return extraction
            }
        }
        // An unavailable or full index must not cause the next read to start OCR all over again.
        unstoredPages.setObject(extraction, forKey: "\(storageID)#\(signature)#page-\(pageIndex)" as NSString)
        return extraction
    }

    public func read(item: StudyItem, page: Int? = nil, location: String?, cursor: String? = nil, maximumCharacters: Int = 24_000) -> CourseDocumentIndexResult {
        let scope = page.map { "page-\($0)" } ?? location, revision = Self.fileSignature(for: item), storageID = Self.sha256Hex(item.id)
        let decoded = Self.validatedCursor(cursor, itemID: storageID, revision: revision, location: scope)
        if cursor != nil, decoded == nil { return Self.emptyResult(.unavailable) }
        guard let s = Self.scheduledItem(item, storageID: storageID) else { return Self.emptyResult(.unavailable) }

        var collector = PassageCollector(decoded: decoded, cursorID: storageID, revision: revision, scope: scope, continueWhenZero: item.kind != .pdf, remaining: maximumCharacters)
        var result: CourseDocumentIndexResult
        if item.kind == .pdf {
            result = readPDFPassages(item: item, scheduled: s, page: page, location: location, startingOrder: decoded?.sortOrder ?? 0) { collector.visit($0, order: $1, page: page, location: location) }
        } else if let sections = textSections(for: item, expectedSignature: s.signature, includeHTMLBlockAliases: item.kind == .html && location?.hasPrefix("html-block-") == true) {
            for (order, section) in sections.enumerated() {
                guard !Task.isCancelled else { return Self.emptyResult(.unavailable) }
                if !collector.visit(.init(storedLocation: section.location, text: section.text), order: order, page: page, location: location) { break }
            }
            result = .init(text: nil, isTruncated: false, sourceRevision: s.signature)
        } else { return Self.emptyResult(.unavailable) }
        if collector.invalidOffset || Self.fileSignature(for: item) != revision { return Self.emptyResult(.unavailable) }
        (result.passages, result.text) = (collector.output, collector.joinedText)
        // OCR can prepend lines. An offset into provisional native text would skip them.
        if let next = collector.nextCursor { result.nextCursor = result.availability == .indexing ? nil : next }
        result.isTruncated = result.isTruncated || result.nextCursor != nil
        return result
    }

    private static func validatedCursor(_ cursor: String?, itemID: String, revision: String?, location: String?) -> ReadCursor? {
        guard let cursor, cursor.utf8.count <= 1_024, let data = Data(base64Encoded: cursor), let d = try? JSONDecoder().decode(ReadCursor.self, from: data),
              d.version == 1, d.itemID == itemID, d.sourceRevision == revision, d.location == location, d.sortOrder >= 0, d.characterOffset >= 0 else { return nil }
        return d
    }

    private static func encodeCursor(itemID: String, revision: String, location: String?, sortOrder: Int, offset: Int) -> String? {
        try? JSONEncoder().encode(ReadCursor(itemID: itemID, sourceRevision: revision, location: location, sortOrder: sortOrder, characterOffset: offset)).base64EncodedString()
    }

    private func schedule(_ s: ScheduledItem) {
        let key = "\(s.storageID)#\(s.signature)"
        guard schedulingLock.withLock({ () -> Bool in
            guard scheduledSignatures.insert(key).inserted else { return false }
            let group = DispatchGroup()
            group.enter()
            initialIndexCompletions[key] = group
            return true
        }) else { return }
        indexingQueue.async { [weak self] in
            guard let self else { return }
            let needsOCR = self.index(s.item, storageID: s.storageID, signature: s.signature)
            self.schedulingLock.withLock {
                if !needsOCR { _ = self.scheduledSignatures.remove(key) }
                self.initialIndexCompletions.removeValue(forKey: key)?.leave()
            }
            guard needsOCR else { return }
            self.ocrQueue.async { [weak self] in
                guard let self else { return }
                self.finishPDFOCR(item: s.item, storageID: s.storageID, signature: s.signature)
                let more = self.hasPendingNativePDFPages(item: s.item, storageID: s.storageID, signature: s.signature)
                self.schedulingLock.withLock { _ = self.scheduledSignatures.remove(key) }
                if more { self.schedule(s) }
            }
        }
    }

    private func waitForInitialIndexing(_ items: [ScheduledItem]) {
        let deadline = Date().addingTimeInterval(4)
        for item in items where deadline.timeIntervalSinceNow > 0 {
            while !Task.isCancelled, deadline.timeIntervalSinceNow > 0,
                  let group = schedulingLock.withLock({ initialIndexCompletions["\(item.storageID)#\(item.signature)"] }),
                  group.wait(timeout: .now() + min(0.05, max(0, deadline.timeIntervalSinceNow))) != .success {}
        }
    }

    private func refreshChangedItemsForLookup(requestedStorageIDs: Set<String>, scheduledItems: [ScheduledItem]) {
        let currentIDs = Set(scheduledItems.map(\.storageID))
        let validIDs = schedulingLock.withLock { () -> Set<String> in
            for sid in requestedStorageIDs.subtracting(currentIDs) { expectedSignaturesByStorageID.removeValue(forKey: sid) }
            for s in scheduledItems { expectedSignaturesByStorageID[s.storageID] = s.signature }
            return Set(expectedSignaturesByStorageID.keys)
        }
        if requestedStorageIDs != currentIDs { schedulePrune(validIDs) }
        let persisted = withDatabase { fileStates(for: Array(currentIDs), in: $0) } ?? [:], deadline = Date().addingTimeInterval(4)
        var immediateCount = 0
        for s in scheduledItems {
            guard !Task.isCancelled else { return }
            let state = persisted[s.storageID], needsRefresh = state?.signature != s.signature
            if needsRefresh, immediateCount < 24, deadline.timeIntervalSinceNow > 0 {
                immediateCount += 1
                if index(s.item, storageID: s.storageID, signature: s.signature, maximumNativePDFPages: 32, maximumNativePDFSeconds: min(2, deadline.timeIntervalSinceNow)) { schedule(s) }
            } else if needsRefresh || state == nil || (state?.isComplete == false && s.item.kind == .pdf) { schedule(s) }
        }
    }

    private func pdfSnapshot(for item: StudyItem, signature: String) -> PDFSnapshot? {
        guard let file = VerifiedRegularFile(item: item), Self.signature(for: item.kind, metadata: file.metadata) == signature, let url = temporarySnapshot(of: file) else { return nil }
        return PDFSnapshot(url: url)
    }

    private func index(_ item: StudyItem, storageID: String, signature: String, maximumNativePDFPages: Int? = nil, maximumNativePDFSeconds: TimeInterval? = nil) -> Bool {
        withItemLock(for: storageID) { () -> Bool in
            guard isExpected(signature, for: storageID) else { return false }
            return withDatabase { db -> Bool in
                if let complete = db.scalarInt64("SELECT is_complete FROM files WHERE item_id = ? AND signature = ?", [.text(storageID), .text(signature)]), complete != 0 || item.kind != .pdf { return false }
                if item.kind == .pdf {
                    return pdfSnapshot(for: item, signature: signature).map {
                        indexPDFTextLayer(item: item, storageID: storageID, url: $0.url, document: $0.document, signature: signature, maximumPages: maximumNativePDFPages, maximumSeconds: maximumNativePDFSeconds, in: db)
                    } ?? false
                }
                indexTextFile(item: item, storageID: storageID, signature: signature, in: db)
                return false
            } ?? false
        } ?? false
    }

    private func withItemLock<T>(for storageID: String, _ body: () -> T) -> T? {
        let lock = itemIndexLockRegistryLock.withLock { () -> NSLock in
            if let existing = itemIndexLocks[storageID] { return existing }
            let created = NSLock()
            itemIndexLocks[storageID] = created
            return created
        }
        while !lock.try() {
            guard !Task.isCancelled else { return nil }
            Thread.sleep(forTimeInterval: 0.01)
        }
        defer { lock.unlock() }
        return body()
    }

    private func indexTextFile(item: StudyItem, storageID: String, signature: String, in db: SQLiteDB) {
        guard let sections = textSections(for: item, expectedSignature: signature) else { return }
        var indexedAll = true, chunkCount = 0
        _ = db.withTransaction {
            guard isExpected(signature, for: storageID), deleteIndexedContent(for: storageID, in: db) else { return false }
            var hasCap = hasDatabaseCapacity()
            outer: for section in sections {
                for body in Self.chunked(section.text, maximumCharacters: 2_000) {
                    guard !Task.isCancelled, isExpected(signature, for: storageID) else { return false }
                    if chunkCount > 0, chunkCount % 256 == 0 { hasCap = hasDatabaseCapacity() }
                    guard hasCap else {
                        indexedAll = false
                        break outer
                    }
                    let chunk = item.kind == .markdown ? body : (section.heading.map { "# \($0)\n\(body)" } ?? body)
                    guard insertChunk(itemID: storageID, sortOrder: chunkCount, location: section.location, text: chunk, in: db) else { return false }
                    chunkCount += 1
                }
            }
            guard isExpected(signature, for: storageID) else { return false }
            return upsertFile(itemID: storageID, signature: signature, kind: item.kind, pageCount: 1, processedCount: indexedAll ? 1 : 0, isComplete: indexedAll, chunkCount: chunkCount, in: db)
        }
    }

    private func indexPDFTextLayer(item: StudyItem, storageID: String, url: URL, document: PDFDocument, signature: String, maximumPages: Int?, maximumSeconds: TimeInterval?, in db: SQLiteDB) -> Bool {
        let pageCount = max(document.pageCount, 0)
        guard preparePDFRecord(item: item, storageID: storageID, signature: signature, pageCount: pageCount, in: db) else { return false }
        var attempted = pageIndexes(in: "native_attempted_pages", for: storageID, in: db)
        let pageLimit = min(pageCount, maximumPages.map { max($0, 0) } ?? pageCount), deadline = Date().addingTimeInterval(maximumSeconds ?? (maximumPages == nil ? 20 : 2))
        let pending = (0..<pageLimit).filter { !attempted.contains($0) }
        var batches = stride(from: 0, to: pending.count, by: 8).map { Array(pending[$0..<min($0 + 8, pending.count)]) }.reversed() as [[Int]]
        while let batch = batches.popLast() {
            guard !Task.isCancelled else { return true }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, hasDatabaseCapacity() else { break }
            guard matchesCurrent(item, storageID, signature) else { return false }
            guard let extractions = nativePDFTextLoader(url, batch, Self.maximumPDFPageCharacters, remaining) else {
                guard !Task.isCancelled else { return true }
                guard deadline.timeIntervalSinceNow > 0 else { break }
                if batch.count > 1 {
                    let mid = batch.count / 2
                    batches.append(contentsOf: [Array(batch[mid...]), Array(batch[..<mid])])
                } else if let idx = batch.first, markNativeAttempted(itemID: storageID, signature: signature, pageIndex: idx, in: db) { attempted.insert(idx) }
                continue
            }
            guard !Task.isCancelled else { return true }
            for idx in batch {
                guard matchesCurrent(item, storageID, signature) else { return false }
                if let ext = extractions[idx], Self.hasMeaningfulText(ext.text) {
                    let mixed = PDFOCRTextExtractor.containsImages(on: document.page(at: idx))
                    guard replacePDFPage(itemID: storageID, signature: signature, pageIndex: idx, pageText: ext.text,
                                         kind: ext.isPartial ? "text-partial" : "text", awaitingOCR: mixed, in: db) else { continue }
                }
                if markNativeAttempted(itemID: storageID, signature: signature, pageIndex: idx, in: db) { attempted.insert(idx) }
            }
        }
        _ = updateFileProgress(itemID: storageID, signature: signature, in: db)
        return pageIndexes(in: "processed_pages", for: storageID, in: db).count < pageCount
    }

    private func finishPDFOCR(item: StudyItem, storageID: String, signature: String) {
        guard matchesCurrent(item, storageID, signature), let snapshot = pdfSnapshot(for: item, signature: signature) else { return }
        _ = withDatabase { db in
            guard storedSignatureMatches(storageID, signature, in: db) else { return }
            let missing = pageIndexes(in: "native_attempted_pages", for: storageID, in: db).subtracting(pageIndexes(in: "processed_pages", for: storageID, in: db))
            for idx in missing.sorted() where hasDatabaseCapacity() && isExpected(signature, for: storageID) {
                _ = pdfPageText(item: item, storageID: storageID, signature: signature, snapshot: { snapshot }, pageIndex: idx, backgroundIndexing: true, in: db)
            }
        }
    }

    private func hasPendingNativePDFPages(item: StudyItem, storageID: String, signature: String) -> Bool {
        guard matchesCurrent(item, storageID, signature), hasDatabaseCapacity() else { return false }
        return withLockedDatabase { db -> Bool in
            guard let count = db.scalarInt64("SELECT page_count FROM files WHERE item_id = ? AND signature = ? AND is_complete = 0", [.text(storageID), .text(signature)]).map(Int.init), count > 0 else { return false }
            return pageIndexes(in: "native_attempted_pages", for: storageID, in: db).union(pageIndexes(in: "processed_pages", for: storageID, in: db)).count < count
        } ?? false
    }

    private func replacePDFPage(itemID: String, signature: String, pageIndex: Int, pageText: String, kind: String, awaitingOCR: Bool = false, in db: SQLiteDB) -> Bool {
        db.withTransaction {
            guard isExpected(signature, for: itemID), storedSignatureMatches(itemID, signature, in: db) else { return false }
            // Search can use the text layer immediately. A concurrent direct read may already
            // have stored a complete page, which must never be replaced by the text layer.
            if awaitingOCR, db.scalarInt64("SELECT 1 FROM processed_pages WHERE item_id = ? AND page_index = ?", [.text(itemID), .int(pageIndex)]) != nil { return true }
            guard deleteChunks(for: itemID, sortOrderRange: (pageIndex * 1_000)...(pageIndex * 1_000 + 999), in: db),
                  pageText.isEmpty || hasDatabaseCapacity() else { return false }
            let loc = "第 \(pageIndex + 1) 页\(kind.hasPrefix("ocr") ? "（OCR）" : "")"
            for (idx, body) in Self.chunked(pageText, maximumCharacters: 1_900).enumerated() {
                guard !Task.isCancelled, insertChunk(itemID: itemID, sortOrder: pageIndex * 1_000 + idx, location: loc, text: "\(loc)\n\(body)", in: db) else { return false }
            }
            return awaitingOCR || db.run("INSERT OR REPLACE INTO processed_pages (item_id, page_index, extraction_kind) VALUES (?, ?, ?)", [.text(itemID), .int(pageIndex), .text(kind)])
        }
    }

    private func insertChunk(itemID: String, sortOrder: Int, location: String, text: String, in db: SQLiteDB) -> Bool {
        db.run("INSERT INTO chunks (item_id, sort_order, location, text, terms) VALUES (?, ?, ?, ?, ?)", [.text(itemID), .int(sortOrder), .text(location), .text(text), .text(Self.searchTerms(in: text, indexSingleCharacters: true).joined(separator: " "))])
            && db.run("INSERT INTO chunk_index (chunk_rowid, item_id, sort_order) VALUES (?, ?, ?)", [.int64(db.lastInsertRowID()), .text(itemID), .int(sortOrder)])
    }

    private func deleteIndexedContent(for itemID: String, in db: SQLiteDB) -> Bool {
        deleteChunks(for: itemID, sortOrderRange: nil, in: db) && ["processed_pages", "native_attempted_pages", "files"].allSatisfy { db.run("DELETE FROM \($0) WHERE item_id = ?", [.text(itemID)]) }
    }

    private func deleteChunks(for itemID: String, sortOrderRange: ClosedRange<Int>?, in db: SQLiteDB) -> Bool {
        let (pred, params): (String, [SQLValue]) = sortOrderRange.map { ("item_id = ? AND sort_order BETWEEN ? AND ?", [.text(itemID), .int($0.lowerBound), .int($0.upperBound)]) } ?? ("item_id = ?", [.text(itemID)])
        return db.run("DELETE FROM chunks WHERE rowid IN (SELECT chunk_rowid FROM chunk_index WHERE \(pred))", params) && db.run("DELETE FROM chunk_index WHERE \(pred)", params)
    }

    private func updateFileProgress(itemID: String, signature: String, in db: SQLiteDB) -> Bool {
        db.run("UPDATE files SET processed_count = (SELECT COUNT(*) FROM processed_pages WHERE item_id = files.item_id), is_complete = (page_count = (SELECT COUNT(*) FROM processed_pages WHERE item_id = files.item_id)), chunk_count = (SELECT COUNT(*) FROM chunk_index WHERE item_id = files.item_id) WHERE item_id = ? AND signature = ?", [.text(itemID), .text(signature)])
    }

    private func markNativeAttempted(itemID: String, signature: String, pageIndex: Int, in db: SQLiteDB) -> Bool {
        db.lock.withLock { isExpected(signature, for: itemID) && storedSignatureMatches(itemID, signature, in: db) && db.run("INSERT OR IGNORE INTO native_attempted_pages (item_id, page_index) VALUES (?, ?)", [.text(itemID), .int(pageIndex)]) }
    }

    private func upsertFile(itemID: String, signature: String, kind: StudyItemKind, pageCount: Int, processedCount: Int, isComplete: Bool, chunkCount: Int, in db: SQLiteDB) -> Bool {
        db.run("INSERT OR REPLACE INTO files (item_id, signature, kind, page_count, processed_count, is_complete, chunk_count) VALUES (?, ?, ?, ?, ?, ?, ?)", [.text(itemID), .text(signature), .text(kind.rawValue), .int(pageCount), .int(processedCount), .int(isComplete ? 1 : 0), .int(chunkCount)])
    }

    private func schedulePrune(_ validIDs: Set<String>) { indexingQueue.async { [weak self] in self?.pruneMissingItems(validStorageIDs: validIDs) } }

    private func pruneMissingItems(validStorageIDs: Set<String>) {
        _ = withDatabase { db in
            let stale = Set(["files", "processed_pages", "native_attempted_pages", "chunk_index"].flatMap { db.collect("SELECT DISTINCT item_id FROM \($0)") { SQLiteDB.text($0, 0) } }).subtracting(validStorageIDs)
            guard !stale.isEmpty, db.withTransaction("IMMEDIATE", { stale.allSatisfy { deleteIndexedContent(for: $0, in: db) } }) else { return }
            db.lock.withLock {
                db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
                if hasDatabaseCapacity(reserving: 16 * 1_024 * 1_024) { db.exec("PRAGMA incremental_vacuum(2000); PRAGMA wal_checkpoint(TRUNCATE)") }
                if hasDatabaseCapacity(reserving: 4 * 1_024 * 1_024) { db.exec("INSERT INTO chunks(chunks, rank) VALUES('merge', 64); PRAGMA wal_checkpoint(TRUNCATE)") }
            }
        }
    }

    private func isExpected(_ signature: String, for storageID: String) -> Bool { schedulingLock.withLock { expectedSignaturesByStorageID[storageID] == signature } }
    private func matchesCurrent(_ item: StudyItem, _ storageID: String, _ signature: String) -> Bool { isExpected(signature, for: storageID) && Self.fileSignature(for: item) == signature }
    private func storedSignatureMatches(_ id: String, _ signature: String, in db: SQLiteDB) -> Bool { db.scalarText("SELECT signature FROM files WHERE item_id = ?", [.text(id)]) == signature }
    private func storedPageCount(for id: String, signature: String, in db: SQLiteDB) -> Int? { db.scalarInt64("SELECT page_count FROM files WHERE item_id = ? AND signature = ?", [.text(id), .text(signature)]).map(Int.init) }
    private func pageIndexes(in table: String, for itemID: String, in db: SQLiteDB) -> Set<Int> { Set(db.collect("SELECT page_index FROM \(table) WHERE item_id = ?", [.text(itemID)]) { SQLiteDB.int($0, 0) }) }

    private func batchedQuery(ids: [String], sqlPrefix: String, in db: SQLiteDB, row: (OpaquePointer) -> Void) {
        for start in stride(from: 0, to: ids.count, by: 400) {
            let slice = Array(ids[start..<min(start + 400, ids.count)])
            db.each("\(sqlPrefix) (\(Array(repeating: "?", count: slice.count).joined(separator: ",")))", slice.map(SQLValue.text), cache: slice.count == 1, row)
        }
    }

    private func pdfIndexStatuses(for ids: [String], in db: SQLiteDB) -> [String: PDFIndexStatus] {
        var statuses: [String: PDFIndexStatus] = [:]
        batchedQuery(ids: ids, sqlPrefix: "SELECT files.item_id, files.page_count, processed_pages.page_index, processed_pages.extraction_kind FROM files LEFT JOIN processed_pages ON processed_pages.item_id = files.item_id WHERE files.kind = 'pdf' AND files.item_id IN", in: db) { stmt in
            guard let id = SQLiteDB.text(stmt, 0) else { return }
            var status = statuses[id] ?? PDFIndexStatus(pageCount: SQLiteDB.int(stmt, 1))
            if !SQLiteDB.isNull(stmt, 2), let kind = SQLiteDB.text(stmt, 3) {
                let idx = SQLiteDB.int(stmt, 2)
                if kind.hasPrefix("ocr-failed-") { status.failedPageReasons[idx] = String(kind.dropFirst("ocr-failed-".count)) }
                else if !kind.hasSuffix("-partial") { status.indexedPageIndexes.insert(idx) }
            }
            statuses[id] = status
        }
        return statuses
    }

    private func fileStates(for ids: [String], in db: SQLiteDB) -> [String: FileState] {
        var states: [String: FileState] = [:]
        batchedQuery(ids: ids, sqlPrefix: "SELECT item_id, signature, is_complete, chunk_count, EXISTS(SELECT 1 FROM processed_pages WHERE processed_pages.item_id = files.item_id AND (extraction_kind LIKE '%-partial' OR extraction_kind LIKE '%failed%')) FROM files WHERE item_id IN", in: db) { stmt in
            guard let id = SQLiteDB.text(stmt, 0), let sig = SQLiteDB.text(stmt, 1) else { return }
            states[id] = FileState(signature: sig, isComplete: SQLiteDB.int(stmt, 2) != 0, hasPartialExtraction: SQLiteDB.int(stmt, 4) != 0, chunkCount: SQLiteDB.int(stmt, 3))
        }
        return states
    }

    private func withDatabase<T>(_ body: (SQLiteDB) -> T) -> T? { withOptionalDatabase { $0.map(body) } }
    private func withLockedDatabase<T>(_ body: (SQLiteDB) -> T) -> T? { withDatabase { db in db.lock.withLock { body(db) } } }

    private func withOptionalDatabase<T>(_ body: (SQLiteDB?) -> T) -> T {
        let db: SQLiteDB? = databaseCondition.withLock { () -> SQLiteDB? in
            guard !isDatabaseInvalidated else { return nil }
            persistentDatabase = persistentDatabase ?? openDatabase()
            if persistentDatabase != nil { databaseLeaseCount += 1 }
            return persistentDatabase
        }
        defer {
            if db != nil {
                databaseCondition.withLock {
                    databaseLeaseCount -= 1
                    if databaseLeaseCount == 0 { databaseCondition.broadcast() }
                }
            }
        }
        return body(db)
    }

    private var databasePaths: [String] { ["", "-wal", "-shm"].map { databaseURL.path + $0 } }

    private func openDatabase() -> SQLiteDB? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(handle, 2_000)
        let db = SQLiteDB(handle: handle), maxPages = Int64(Self.maximumSQLiteBytes / 4_096)
        guard db.exec("PRAGMA page_size=4096"), db.scalarInt64("PRAGMA page_size") == 4_096,
              db.exec("PRAGMA max_page_count=\(maxPages)"), db.scalarInt64("PRAGMA max_page_count") == maxPages else { return nil }
        db.exec("PRAGMA journal_size_limit=67108864; PRAGMA wal_autocheckpoint=256")
        for path in databasePaths where FileManager.default.fileExists(atPath: path) { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        return db
    }

    @discardableResult
    private static func ensurePrivateDir(_ dir: URL) -> Bool {
        (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil && (try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)) != nil
    }

    private func hasDatabaseCapacity(reserving reserveBytes: UInt64 = 1 * 1_024 * 1_024) -> Bool {
        let total: UInt64 = databasePaths.reduce(0) { acc, path in
            var st = stat()
            return acc + (path.withCString { stat($0, &st) } == 0 && st.st_size > 0 ? UInt64(st.st_size) : 0)
        }
        return total <= Self.maximumDatabaseBytes - min(reserveBytes, Self.maximumDatabaseBytes)
    }

    private func temporarySnapshot(of file: VerifiedRegularFile) -> URL? {
        let dir = databaseURL.deletingLastPathComponent().appendingPathComponent("ReadSnapshots", isDirectory: true)
        guard Self.ensurePrivateDir(dir) else { return nil }
        var template = Array(dir.appendingPathComponent("snapshot-XXXXXX").path.utf8CString)
        let outFD = template.withUnsafeMutableBufferPointer { Darwin.mkstemp($0.baseAddress) }
        guard outFD >= 0 else { return nil }
        let url = URL(fileURLWithPath: String(cString: template))
        var succeeded = false
        defer {
            Darwin.close(outFD)
            if !succeeded { try? FileManager.default.removeItem(at: url) }
        }
        guard Darwin.fchmod(outFD, 0o600) == 0, Darwin.lseek(file.descriptor, 0, SEEK_SET) >= 0 else { return nil }
        verifiedFileDidOpen?()
        var outStat = Darwin.stat()
        guard fcopyfile(file.descriptor, outFD, nil, copyfile_flags_t(COPYFILE_DATA)) == 0, file.metadata.isCurrent(file.descriptor),
              Darwin.fstat(outFD, &outStat) == 0, UInt64(max(outStat.st_size, 0)) == file.metadata.size else { return nil }
        succeeded = true
        return url
    }

    private static func signature(for kind: StudyItemKind, metadata: FileMetadata) -> String {
        "\(([StudyItemKind.markdown: "md9", .html: "html9", .pdf: "pdf8"][kind] ?? "v7"))#\(kind.rawValue)#\(metadata.modified)#\(metadata.size)"
    }
    private static func fileSignature(for item: StudyItem) -> String? { VerifiedRegularFile(item: item).map { signature(for: item.kind, metadata: $0.metadata) } }
    private static func sha256Hex(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }

    private static func scheduledItem(_ item: StudyItem, storageID precomputedID: String? = nil) -> ScheduledItem? {
        guard item.url != nil, let meta = VerifiedRegularFile(item: item)?.metadata else { return nil }
        let maxBytes: UInt64 = item.kind.isOffice ? UInt64(OfficeDocumentText.maximumFileBytes) : 32 * 1_024 * 1_024
        guard item.kind == .pdf || meta.size <= maxBytes else { return nil }
        return (item, precomputedID ?? sha256Hex(item.id), signature(for: item.kind, metadata: meta))
    }

    private func textSections(for item: StudyItem, expectedSignature: String, includeHTMLBlockAliases: Bool = false) -> [TextSection]? {
        guard let file = VerifiedRegularFile(item: item), Self.signature(for: item.kind, metadata: file.metadata) == expectedSignature,
              let data = file.readData(afterOpen: verifiedFileDidOpen) else { return nil }
        switch item.kind {
        case .html: return Self.htmlSections(in: data, includeBlockAliases: includeHTMLBlockAliases)
        case .docx, .pptx: return try? OfficeDocumentText.sections(in: data, kind: item.kind).map { ($0.location, $0.heading, $0.text) }
        case .markdown: return String(data: data, encoding: .utf8).map { CourseMarkdownSections.parse($0).map { ([$0.location, $0.title].compactMap { $0 }.joined(separator: " "), $0.title, $0.text) } }
        case .text: return String(data: data, encoding: .utf8).map { [("", nil, $0)] }
        case .pdf: return nil
        }
    }

    private static func deduplicatedLocationID(_ base: String, counts: inout [String: Int]) -> String {
        let count = counts[base, default: 0] + 1
        counts[base] = count
        return count == 1 ? base : "\(base)-dup-\(count)"
    }

    private static func htmlSections(in data: Data, includeBlockAliases: Bool = false) -> [TextSection] {
        guard let html = String(data: data, encoding: .utf8), let doc = try? SwiftSoup.parseHTML(html) else { return [] }
        var preamble = "", headings: [(title: String, body: String)] = [], headingDepth = 0
        func append(_ chunk: String) {
            if headingDepth > 0 { headings[headings.count - 1].title.append(chunk) }
            else if !headings.isEmpty { headings[headings.count - 1].body.append(chunk) }
            else { preamble.append(chunk) }
        }
        enum Step { case enter(SwiftSoup.Node), exitHeading, breakLine }
        var stack: [Step] = [.enter(doc.body() ?? doc)]
        while let step = stack.popLast() {
            switch step {
            case .exitHeading: headingDepth -= 1
            case .breakLine: append("\n")
            case .enter(let node):
                if let el = node as? SwiftSoup.Element {
                    let tag = el.tagName().lowercased()
                    if htmlIgnoredTags.contains(tag) { continue }
                    if tag == "br" { append("\n") }
                    else {
                        if htmlHeadingTags.contains(tag), headingDepth == 0 {
                            headings.append(("", ""))
                            headingDepth += 1
                            stack.append(.exitHeading)
                        } else if htmlBlockTags.contains(tag) {
                            append("\n")
                            stack.append(.breakLine)
                        }
                        stack.append(contentsOf: el.getChildNodes().reversed().map(Step.enter))
                    }
                } else if let text = node as? SwiftSoup.TextNode { append(text.getWholeText()) }
            }
        }
        func cleanPlain(_ raw: String) -> String { raw.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "\n") }
        let cleanPreamble = cleanPlain(preamble)
        var sections: [TextSection] = cleanPreamble.isEmpty ? [] : [("", nil, cleanPreamble)], idCounts: [String: Int] = [:]
        for (index, entry) in headings.enumerated() {
            let title = cleanPlain(entry.title).replacingOccurrences(of: "\n", with: " ")
            guard !title.isEmpty else { continue }
            let body = cleanPlain(entry.body), locID = deduplicatedLocationID(htmlSectionLocationID(title: title, body: body), counts: &idCounts)
            sections.append(("\(locID) html-heading-\(index) \(title.prefix(300))", "[\(locID)][html-heading-\(index)] \(title.prefix(300))", body.isEmpty ? title : body))
        }
        if includeBlockAliases { sections.append(contentsOf: htmlBlockSections(in: doc)) }
        return sections
    }

    private static func htmlBlockSections(in document: SwiftSoup.Document) -> [TextSection] {
        var candidates: [(parts: [String], hasBlockDescendant: Bool)] = [], stack: [(node: SwiftSoup.Node, owner: Int?)] = [(document, nil)]
        while let entry = stack.popLast() {
            var owner = entry.owner
            if let el = entry.node as? SwiftSoup.Element {
                let tag = el.tagName().lowercased()
                if tag == "template" { continue }
                if htmlLeafBlockTags.contains(tag) {
                    if let owner { candidates[owner].hasBlockDescendant = true }
                    owner = candidates.count
                    candidates.append(([], false))
                }
            }
            if let owner {
                if let text = entry.node as? SwiftSoup.TextNode { candidates[owner].parts.append(text.getWholeText()) }
                else if let data = entry.node as? SwiftSoup.DataNode { candidates[owner].parts.append(data.getWholeData()) }
            }
            stack.append(contentsOf: entry.node.getChildNodes().reversed().map { ($0, owner) })
        }
        var idCounts: [String: Int] = [:]
        return candidates.compactMap { c -> TextSection? in
            guard !c.hasBlockDescendant else { return nil }
            let text = c.parts.joined().components(separatedBy: htmlBlockWhitespace).filter { !$0.isEmpty }.joined(separator: " ")
            guard !text.isEmpty else { return nil }
            let locID = deduplicatedLocationID(htmlSectionLocationID(title: "", body: text, prefix: "html-block"), counts: &idCounts)
            return ("\(locID) \(text.prefix(300))", nil, text)
        }
    }

    private static func htmlSectionLocationID(title: String, body: String, prefix: String = "html-section") -> String {
        let source = "\(title)|\(body)".lowercased()
        let clean = nonLetterOrNumberRegex.stringByReplacingMatches(in: source, range: NSRange(location: 0, length: source.utf16.count), withTemplate: "")
        let hash = String(decoding: clean.utf16.prefix(500), as: UTF16.self).utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return String(format: "\(prefix)-%08x", hash)
    }

    private static func hasMeaningfulText(_ text: String) -> Bool { text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } }

    private static func chunked(_ text: String, maximumCharacters: Int) -> [String] {
        guard text.count > maximumCharacters else { return text.isEmpty ? [] : [text] }
        var chunks: [String] = [], start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: maximumCharacters, limitedBy: text.endIndex) ?? text.endIndex
            chunks.append(String(text[start..<end]))
            start = end
        }
        return chunks
    }

    private static func ftsExpression(_ terms: [String], op: String, prefix: Bool = false) -> String {
        terms.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"\(prefix ? "*" : "")" }.joined(separator: " \(op) ")
    }

    static func scanSearchTerms(in text: String, indexSingleCharacters: Bool = true, _ emit: (String, Bool) -> Bool) {
        let lower = text.lowercased(), scalars = lower.unicodeScalars
        var wordStart: String.UnicodeScalarView.Index?, cjk: [Character] = [], idx = scalars.startIndex
        func flushWord(_ end: String.UnicodeScalarView.Index) -> Bool {
            guard let start = wordStart else { return true }
            wordStart = nil
            let token = String(scalars[start..<end])
            return token.count < 2 || emit(token, false)
        }
        func flushCJK() -> Bool {
            guard !cjk.isEmpty else { return true }
            defer { cjk.removeAll(keepingCapacity: true) }
            if cjk.count <= 20, !emit(String(cjk), true) { return false }
            // 建索引时补齐单字。多字查询保留原有词组，避免仅同一个字也命中。
            if indexSingleCharacters, cjk.count > 1 {
                for ch in cjk where !emit(String(ch), true) { return false }
            }
            for i in 0..<max(0, cjk.count - 1) where !emit(String(cjk[i...i + 1]), true) { return false }
            return true
        }
        while idx < scalars.endIndex {
            let s = scalars[idx]
            if termWordScalars.contains(s) {
                if wordStart == nil { wordStart = idx }
            } else if !flushWord(idx) { return }
            if s.properties.isIdeographic || (0xF900...0xFAFF).contains(s.value) || (0x2F800...0x2FA1F).contains(s.value) { cjk.append(Character(s)) } else if !flushCJK() { return }
            idx = scalars.index(after: idx)
        }
        if flushWord(scalars.endIndex) { _ = flushCJK() }
    }

    static func searchTerms(in text: String, indexSingleCharacters: Bool = false) -> [String] {
        var words: [String] = [], cjk: [String] = [], seen = Set<String>()
        scanSearchTerms(in: text, indexSingleCharacters: indexSingleCharacters) { term, isCJK in
            if isCJK { cjk.append(term) } else { words.append(term) }
            return true
        }
        return (words + cjk).filter { seen.insert($0).inserted }
    }

    public static func text(_ text: String, matchesAnyTermIn query: String) -> Bool { searchTerms(in: query).contains { text.localizedCaseInsensitiveContains($0) } }
    public static func markdownPassages(_ markdown: String) -> [CourseDocumentPassage] { CourseMarkdownSections.parse(markdown).map { .init(storedLocation: [$0.location, $0.title].compactMap { $0 }.joined(separator: " "), text: $0.text) } }
    public static func htmlPassages(_ html: String) -> [CourseDocumentPassage] { htmlSections(in: Data(html.utf8), includeBlockAliases: true).map { .init(storedLocation: $0.location, text: $0.text) } }

    public static func readMarkdown(_ markdown: String, location: String?, cursor: String? = nil, sourceID: String = "markdown", maximumCharacters: Int = 24_000) -> CourseDocumentIndexResult {
        let revision = sourceRevision(forMarkdown: markdown), decoded = validatedCursor(cursor, itemID: sourceID, revision: revision, location: location)
        if cursor != nil, decoded == nil { return emptyResult(.unavailable) }
        var collector = PassageCollector(decoded: decoded, cursorID: sourceID, revision: revision, scope: location, continueWhenZero: true, remaining: maximumCharacters)
        for (order, passage) in markdownPassages(markdown).enumerated() where !collector.visit(passage, order: order, location: location) { break }
        if collector.invalidOffset { return emptyResult(.unavailable) }
        return .init(text: collector.joinedText, isTruncated: collector.nextCursor != nil, nextCursor: collector.nextCursor, sourceRevision: revision, passages: collector.output)
    }

    public static func sourceRevision(for item: StudyItem) -> String? { fileSignature(for: item) }
    public static func sourceRevision(forMarkdown markdown: String) -> String { sha256Hex(markdown) }
}
