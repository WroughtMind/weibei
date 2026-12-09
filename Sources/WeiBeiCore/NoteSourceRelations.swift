import Foundation

public struct NoteSourceRelations: Sendable {
    private struct PairKey: Hashable {
        let noteItemID, sourceItemID: String
    }

    public private(set) var links: [NoteSourceLink]
    public init(links: [NoteSourceLink]) { self.links = Self.deduplicated(links) }
    public func sourceIDs(for noteItemID: String) -> [String] {
        links.filter { $0.noteItemID == noteItemID }
            .sorted { $0.createdAt == $1.createdAt ? $0.sourceItemID < $1.sourceItemID : $0.createdAt < $1.createdAt }
            .map(\.sourceItemID)
    }
    public func noteIDs(for sourceItemID: String) -> [String] {
        links.filter { $0.sourceItemID == sourceItemID }
            .sorted { $0.createdAt == $1.createdAt ? $0.noteItemID < $1.noteItemID : $0.createdAt < $1.createdAt }
            .map(\.noteItemID)
    }
    public func isLinked(noteItemID: String, sourceItemID: String) -> Bool {
        links.contains { $0.noteItemID == noteItemID && $0.sourceItemID == sourceItemID }
    }
    public mutating func replaceSources(for noteItemID: String, sourceItemIDs: Set<String>) {
        links.removeAll { $0.noteItemID == noteItemID && !sourceItemIDs.contains($0.sourceItemID) }
        let additions = sourceItemIDs.subtracting(links.lazy.filter { $0.noteItemID == noteItemID }.map(\.sourceItemID)).sorted()
        guard !additions.isEmpty else { return }
        links.append(contentsOf: additions.map { NoteSourceLink(noteItemID: noteItemID, sourceItemID: $0) })
        links.sort(by: Self.isOrderedBefore)
    }
    public mutating func replaceNotes(for sourceItemID: String, noteItemIDs: Set<String>) {
        links.removeAll { $0.sourceItemID == sourceItemID && !noteItemIDs.contains($0.noteItemID) }
        let additions = noteItemIDs.subtracting(links.lazy.filter { $0.sourceItemID == sourceItemID }.map(\.noteItemID)).sorted()
        guard !additions.isEmpty else { return }
        links.append(contentsOf: additions.map { NoteSourceLink(noteItemID: $0, sourceItemID: sourceItemID) })
        links.sort(by: Self.isOrderedBefore)
    }
    public mutating func removeLinks(involving itemID: String) { links.removeAll { $0.noteItemID == itemID || $0.sourceItemID == itemID } }
    public mutating func sanitize(validNoteItemIDs: Set<String>, validSourceItemIDs: Set<String>) {
        links.removeAll { !validNoteItemIDs.contains($0.noteItemID) || !validSourceItemIDs.contains($0.sourceItemID) || $0.noteItemID == $0.sourceItemID }
    }
    private static func isOrderedBefore(_ lhs: NoteSourceLink, _ rhs: NoteSourceLink) -> Bool {
        lhs.createdAt == rhs.createdAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.createdAt < rhs.createdAt
    }
    fileprivate static func deduplicated(_ links: [NoteSourceLink]) -> [NoteSourceLink] {
        var seen = Set<PairKey>()
        seen.reserveCapacity(links.count)
        return links.sorted(by: isOrderedBefore).filter { seen.insert(PairKey(noteItemID: $0.noteItemID, sourceItemID: $0.sourceItemID)).inserted }
    }
}

public struct NoteSourceRelationIndex: Sendable {
    private let sourceIDsByNoteID, noteIDsBySourceID: [String: [String]]
    public init(links: [NoteSourceLink]) {
        var (sources, notes) = ([String: [String]](), [String: [String]]())
        for link in NoteSourceRelations.deduplicated(links) {
            sources[link.noteItemID, default: []].append(link.sourceItemID)
            notes[link.sourceItemID, default: []].append(link.noteItemID)
        }
        (sourceIDsByNoteID, noteIDsBySourceID) = (sources, notes)
    }
    public func sourceIDs(for noteItemID: String) -> [String] { sourceIDsByNoteID[noteItemID] ?? [] }
    public func noteIDs(for sourceItemID: String) -> [String] { noteIDsBySourceID[sourceItemID] ?? [] }
    public func sourceCount(for noteItemID: String) -> Int { sourceIDsByNoteID[noteItemID]?.count ?? 0 }
    public func noteCount(for sourceItemID: String) -> Int { noteIDsBySourceID[sourceItemID]?.count ?? 0 }
}
