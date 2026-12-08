import Foundation

public enum CourseLibraryLayout {
    public static let defaultFolderName = "魏碑资料库", commonMaterialsDirectoryName = "通用资料", commonNotesDirectoryName = "通用笔记", courseMaterialsDirectoryName = "文稿", courseNotesDirectoryName = "笔记"

    public static func defaultRootURL(workspaceDirectory: String? = ProcessInfo.processInfo.environment["WEIBEI_WORKSPACE_DIR"]) -> URL {
        let override = workspaceDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !override.isEmpty else { return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(defaultFolderName, isDirectory: true) }
        let workspace = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        return workspace.deletingLastPathComponent().appendingPathComponent("\(workspace.lastPathComponent)-\(defaultFolderName)", isDirectory: true)
    }
}

public struct Course: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var colorIndex: Int
    public var sourceRootRelativePath: String?
    public var sourceRootIdentity: ImportedFileIdentity?
    public var createdAt, updatedAt: Date
    public init(id: UUID = UUID(), title: String, colorIndex: Int = 0, sourceRootRelativePath: String? = nil, sourceRootIdentity: ImportedFileIdentity? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        (self.id, self.title, self.colorIndex, self.sourceRootRelativePath, self.sourceRootIdentity, self.createdAt, self.updatedAt) = (id, title, colorIndex, sourceRootRelativePath, sourceRootIdentity, createdAt, updatedAt)
    }
}

public struct CourseItemMembership: Identifiable, Codable, Hashable, Sendable {
    public var id, courseID: UUID
    public var itemID: String
    public var courseRelativePath: String?
    public var entryIdentity: ImportedFileIdentity?
    public var documentIdentifier: UInt64?
    public var createdAt: Date
    public init(id: UUID = UUID(), courseID: UUID, itemID: String, courseRelativePath: String? = nil, entryIdentity: ImportedFileIdentity? = nil, documentIdentifier: UInt64? = nil, createdAt: Date = Date()) {
        (self.id, self.courseID, self.itemID, self.courseRelativePath, self.entryIdentity, self.documentIdentifier, self.createdAt) = (id, courseID, itemID, courseRelativePath, entryIdentity, documentIdentifier, createdAt)
    }
}

public struct CourseItemMemberships: Sendable {
    private struct PairKey: Hashable {
        let courseID: UUID
        let itemID: String
    }
    public private(set) var values: [CourseItemMembership]
    public init(values: [CourseItemMembership] = []) { self.values = Self.normalized(values) }
    public func courseIDs(for itemID: String) -> [UUID] { values.lazy.filter { $0.itemID == itemID }.map(\.courseID) }
    public func itemIDs(in courseID: UUID) -> [String] { values.lazy.filter { $0.courseID == courseID }.map(\.itemID) }
    public mutating func removeCourse(_ courseID: UUID) { values.removeAll { $0.courseID == courseID } }
    public mutating func removeItem(_ itemID: String) { values.removeAll { $0.itemID == itemID } }

    public mutating func assign(itemIDs: Set<String>, to courseID: UUID) { appendSorted(itemIDs.subtracting(self.itemIDs(in: courseID)).sorted().map { .init(courseID: courseID, itemID: $0) }) }
    public mutating func replaceCourses(for itemID: String, courseIDs: Set<UUID>) {
        values.removeAll { $0.itemID == itemID && !courseIDs.contains($0.courseID) }
        appendSorted(courseIDs.subtracting(self.courseIDs(for: itemID)).sorted { $0.uuidString < $1.uuidString }.map { .init(courseID: $0, itemID: itemID) })
    }
    @discardableResult
    public mutating func sanitize(validCourseIDs: Set<UUID>, validItemIDs: Set<String>) -> Bool {
        let before = values.count
        values.removeAll { !validCourseIDs.contains($0.courseID) || !validItemIDs.contains($0.itemID) }
        return values.count != before
    }

    private mutating func appendSorted(_ additions: [CourseItemMembership]) {
        guard !additions.isEmpty else { return }
        values.append(contentsOf: additions)
        values.sort(by: Self.isOrderedBefore)
    }
    private static func isOrderedBefore(_ lhs: CourseItemMembership, _ rhs: CourseItemMembership) -> Bool { lhs.createdAt != rhs.createdAt ? lhs.createdAt < rhs.createdAt : lhs.id.uuidString < rhs.id.uuidString }
    private static func singleDistinct<T: Equatable>(_ values: [T]) -> (ok: Bool, first: T?) { values.first.map { first in (values.allSatisfy { $0 == first }, first) } ?? (true, nil) }
    private static func normalized(_ values: [CourseItemMembership]) -> [CourseItemMembership] {
        guard values.count > 1 else { return values }
        let sorted = values.sorted(by: isOrderedBefore)
        let groups = Dictionary(grouping: sorted.indices) { PairKey(courseID: sorted[$0].courseID, itemID: sorted[$0].itemID) }
        guard groups.count < sorted.count else { return sorted }
        var (kept, drop) = (sorted, Set<Int>())
        for indices in groups.values where indices.count > 1 {
            let path = singleDistinct(indices.compactMap { sorted[$0].courseRelativePath }), identity = singleDistinct(indices.compactMap { sorted[$0].entryIdentity }), docID = singleDistinct(indices.compactMap { sorted[$0].documentIdentifier })
            guard path.ok, identity.ok, docID.ok else { continue }
            (kept[indices[0]].courseRelativePath, kept[indices[0]].entryIdentity, kept[indices[0]].documentIdentifier) = (path.first, identity.first, docID.first)
            drop.formUnion(indices.dropFirst())
        }
        return kept.enumerated().compactMap { drop.contains($0.offset) ? nil : $0.element }
    }
}
