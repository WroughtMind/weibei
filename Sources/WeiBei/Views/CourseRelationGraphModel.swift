import Foundation
import SwiftUI
import WeiBeiCore

enum CourseRelationPaperScope: Equatable, Identifiable {
    case course(UUID), all, unassigned, unlinked

    var id: String {
        switch self {
        case .course(let id): "course-\(id.uuidString)"
        case .all: "all"
        case .unassigned: "unassigned"
        case .unlinked: "unlinked"
        }
    }
}

struct CourseRelationGraphItem: Hashable {
    enum Kind: String, Hashable { case material, note }

    var itemID: String, kind: Kind, title: String, subtitle: String, kindLabel: String, symbolName: String
    let nodeID: String

    init(itemID: String, kind: Kind, title: String, subtitle: String, kindLabel: String, symbolName: String) {
        (self.itemID, self.kind, self.title, self.subtitle, self.kindLabel, self.symbolName, self.nodeID) =
            (itemID, kind, title, subtitle, kindLabel, symbolName, "\(kind.rawValue):\(itemID)")
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty
            || title.localizedCaseInsensitiveContains(query) || subtitle.localizedCaseInsensitiveContains(query)
            || kindLabel.localizedCaseInsensitiveContains(query) || itemID.localizedCaseInsensitiveContains(query)
    }
}

struct CourseRelationGraphNode: Identifiable, Hashable {
    var item: CourseRelationGraphItem, relationCount: Int, isSelected: Bool, directlyMatchedSearch: Bool
    var id: String { item.nodeID }
    var itemID: String { item.itemID }
    var kind: CourseRelationGraphItem.Kind { item.kind }
}

struct CourseRelationGraphEdge: Identifiable, Hashable {
    var materialID: String, noteID: String, count: Int
    let id: String, materialNodeID: String, noteNodeID: String

    init(materialID: String, noteID: String, count: Int) {
        (self.materialID, self.noteID, self.count, self.id, self.materialNodeID, self.noteNodeID) =
            (materialID, noteID, count, "\(materialID)\u{1F}\(noteID)", "\(CourseRelationGraphItem.Kind.material.rawValue):\(materialID)", "\(CourseRelationGraphItem.Kind.note.rawValue):\(noteID)")
    }

    func touches(_ nodeID: String) -> Bool { materialNodeID == nodeID || noteNodeID == nodeID }
}

enum CourseRelationGraphProminence: Equatable { case focused, related, normal, mist }

struct CourseRelationPlacedNode: Identifiable {
    var node: CourseRelationGraphNode, frame: CGRect
    var id: String { node.id }
}

struct CourseRelationPlacedEdge: Identifiable {
    var edge: CourseRelationGraphEdge, from: CGPoint, to: CGPoint
    var id: String { edge.id }
}

struct CourseRelationGraphLayout { var nodes: [CourseRelationPlacedNode], edges: [CourseRelationPlacedEdge], size: CGSize }

struct CourseRelationGraphModel: Equatable {
    var materials: [CourseRelationGraphNode], notes: [CourseRelationGraphNode], edges: [CourseRelationGraphEdge]
    var hiddenNodeCount: Int, totalNodeCount: Int, totalEdgeCount: Int
    var query: String, selectedNoteID: String?, selectedMaterialID: String?
    let visibleNodeIDs: Set<String>, connectedNodeIDsByNodeID: [String: Set<String>]
    private let visibleMaterialIDs: Set<String>, visibleNoteIDs: Set<String>

    var visibleNodes: [CourseRelationGraphNode] { materials + notes }
    var hasContent: Bool { !materials.isEmpty || !notes.isEmpty }

    init(
        materials rawMaterials: [CourseRelationGraphItem], notes rawNotes: [CourseRelationGraphItem],
        links: [NoteSourceLink], query: String, selectedNoteID: String?, selectedMaterialID: String?,
        showsOnlyUnlinked: Bool, maxVisibleNodes: Int
    ) {
        let cleanedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        (self.query, self.selectedNoteID, self.selectedMaterialID) = (cleanedQuery, selectedNoteID, selectedMaterialID)

        let materialIDs = Set(rawMaterials.map(\.itemID)), noteIDs = Set(rawNotes.map(\.itemID))
        var edgeCounts: [String: (materialID: String, noteID: String, count: Int)] = [:]
        for link in links where materialIDs.contains(link.sourceItemID) && noteIDs.contains(link.noteItemID) && link.sourceItemID != link.noteItemID {
            edgeCounts["\(link.sourceItemID)\u{1F}\(link.noteItemID)", default: (link.sourceItemID, link.noteItemID, 0)].count += 1
        }
        let allEdges: [CourseRelationGraphEdge] = edgeCounts.values
            .map { CourseRelationGraphEdge(materialID: $0.materialID, noteID: $0.noteID, count: $0.count) }
            .sorted { ($0.materialID, $0.noteID) < ($1.materialID, $1.noteID) }

        var materialDegree: [String: Int] = [:], noteDegree: [String: Int] = [:]
        for edge in allEdges {
            materialDegree[edge.materialID, default: 0] += edge.count
            noteDegree[edge.noteID, default: 0] += edge.count
        }

        let matchedMaterialIDs = Set(rawMaterials.lazy.filter { $0.matches(cleanedQuery) }.map(\.itemID))
        let matchedNoteIDs = Set(rawNotes.lazy.filter { $0.matches(cleanedQuery) }.map(\.itemID))
        var neighborMaterials = matchedMaterialIDs, neighborNotes = matchedNoteIDs
        if !cleanedQuery.isEmpty {
            for edge in allEdges {
                if matchedMaterialIDs.contains(edge.materialID) { neighborNotes.insert(edge.noteID) }
                if matchedNoteIDs.contains(edge.noteID) { neighborMaterials.insert(edge.materialID) }
            }
        }

        var candidateMaterials = rawMaterials.filter { (!showsOnlyUnlinked || materialDegree[$0.itemID, default: 0] == 0) && (cleanedQuery.isEmpty || neighborMaterials.contains($0.itemID)) }
        var candidateNotes = rawNotes.filter { (!showsOnlyUnlinked || noteDegree[$0.itemID, default: 0] == 0) && (cleanedQuery.isEmpty || neighborNotes.contains($0.itemID)) }

        let allCandidateCount = candidateMaterials.count + candidateNotes.count
        if allCandidateCount > maxVisibleNodes {
            let oneHopMaterials: Set<String> = selectedNoteID.map { id in Set(allEdges.compactMap { $0.noteID == id ? $0.materialID : nil }) } ?? []
            let oneHopNotes: Set<String> = selectedMaterialID.map { id in Set(allEdges.compactMap { $0.materialID == id ? $0.noteID : nil }) } ?? []
            // Preserve the anchor and its direct neighbors. Share the remaining
            // space, handing unused slots back to the side with more items.
            let requiredMaterials = candidateMaterials.filter { $0.itemID == selectedMaterialID || oneHopMaterials.contains($0.itemID) }.count
            let requiredNotes = candidateNotes.filter { $0.itemID == selectedNoteID || oneHopNotes.contains($0.itemID) }.count
            let capacity = max(maxVisibleNodes, requiredMaterials + requiredNotes)
            let materialBudget = min(candidateMaterials.count, capacity - requiredNotes,
                                     max(requiredMaterials, capacity / 2, capacity - candidateNotes.count))
            let noteBudget = capacity - materialBudget
            candidateMaterials = Self.prioritizedItems(candidateMaterials, degree: materialDegree, matchedIDs: matchedMaterialIDs, focusID: selectedMaterialID, oneHopIDs: oneHopMaterials, limit: min(materialBudget, candidateMaterials.count))
            candidateNotes = Self.prioritizedItems(candidateNotes, degree: noteDegree, matchedIDs: matchedNoteIDs, focusID: selectedNoteID, oneHopIDs: oneHopNotes, limit: min(noteBudget, candidateNotes.count))
        }

        let visMaterials = Set(candidateMaterials.map(\.itemID)), visNotes = Set(candidateNotes.map(\.itemID))
        let visibleEdges = showsOnlyUnlinked ? [] : allEdges.filter { visMaterials.contains($0.materialID) && visNotes.contains($0.noteID) }
        let buildNodes: ([CourseRelationGraphItem], [String: Int], String?, Set<String>) -> [CourseRelationGraphNode] = { items, degree, selectedID, matched in
            items.map { CourseRelationGraphNode(item: $0, relationCount: degree[$0.itemID, default: 0], isSelected: $0.itemID == selectedID, directlyMatchedSearch: matched.contains($0.itemID)) }
        }
        materials = buildNodes(candidateMaterials, materialDegree, selectedMaterialID, matchedMaterialIDs)
        notes = buildNodes(candidateNotes, noteDegree, selectedNoteID, matchedNoteIDs)
        (edges, visibleMaterialIDs, visibleNoteIDs) = (visibleEdges, visMaterials, visNotes)

        var allNodeIDs = Set<String>(minimumCapacity: materials.count + notes.count)
        for node in materials { allNodeIDs.insert(node.id) }
        for node in notes { allNodeIDs.insert(node.id) }
        visibleNodeIDs = allNodeIDs

        var adjacency: [String: Set<String>] = [:]
        adjacency.reserveCapacity(visibleEdges.count * 2)
        for edge in visibleEdges {
            adjacency[edge.materialNodeID, default: []].insert(edge.noteNodeID)
            adjacency[edge.noteNodeID, default: []].insert(edge.materialNodeID)
        }
        (connectedNodeIDsByNodeID, hiddenNodeCount, totalNodeCount, totalEdgeCount) =
            (adjacency, max(0, allCandidateCount - materials.count - notes.count), allCandidateCount, allEdges.count)
    }

    func focusNodeID(hoveredNodeID: String?) -> String? {
        if let hoveredNodeID, visibleNodeIDs.contains(hoveredNodeID) { return hoveredNodeID }
        if let selectedMaterialID, visibleMaterialIDs.contains(selectedMaterialID) { return "\(CourseRelationGraphItem.Kind.material.rawValue):\(selectedMaterialID)" }
        if let selectedNoteID, visibleNoteIDs.contains(selectedNoteID) { return "\(CourseRelationGraphItem.Kind.note.rawValue):\(selectedNoteID)" }
        return nil
    }

    func nodeProminence(_ node: CourseRelationGraphNode, focusNodeID: String?) -> CourseRelationGraphProminence {
        guard let focusNodeID else { return node.isSelected ? .focused : .normal }
        if node.id == focusNodeID { return .focused }
        return connectedNodeIDsByNodeID[focusNodeID]?.contains(node.id) == true ? .related : .mist
    }

    func nodeProminence(_ node: CourseRelationGraphNode, hoveredNodeID: String?) -> CourseRelationGraphProminence { nodeProminence(node, focusNodeID: focusNodeID(hoveredNodeID: hoveredNodeID)) }

    func edgeProminence(_ edge: CourseRelationGraphEdge, focusNodeID: String?) -> CourseRelationGraphProminence {
        guard let focusNodeID else { return .normal }
        return edge.touches(focusNodeID) ? .focused : .mist
    }

    func edgeProminence(_ edge: CourseRelationGraphEdge, hoveredNodeID: String?) -> CourseRelationGraphProminence { edgeProminence(edge, focusNodeID: focusNodeID(hoveredNodeID: hoveredNodeID)) }

    func paperSize(forWidth width: CGFloat, compact: Bool) -> CGSize {
        let rows = compact ? max(materials.count + notes.count, 1) : max(materials.count, notes.count, 1)
        return CGSize(width: max(width, compact ? 360 : 760), height: max(compact ? 360 : 420, (compact ? 112 : 102) + CGFloat(rows) * 66))
    }

    func layout(in size: CGSize) -> CourseRelationGraphLayout {
        let nodeSize = CGSize(width: min(220, max(176, size.width * 0.22)), height: 56)
        let materialX = min(max(140, size.width * 0.26), size.width * 0.40), noteX = max(min(size.width - 140, size.width * 0.74), size.width * 0.60)
        let placedNodes = Self.placeColumn(materials, centerX: materialX, nodeSize: nodeSize) + Self.placeColumn(notes, centerX: noteX, nodeSize: nodeSize)
        let framesByID = Dictionary(uniqueKeysWithValues: placedNodes.map { ($0.id, $0.frame) })
        let materialFan = Self.fanOffsets(groupedEdges: Dictionary(grouping: edges, by: \.materialID), oppositeNodeID: \.noteNodeID, framesByID: framesByID)
        let noteFan = Self.fanOffsets(groupedEdges: Dictionary(grouping: edges, by: \.noteID), oppositeNodeID: \.materialNodeID, framesByID: framesByID)
        let placedEdges = edges.compactMap { edge -> CourseRelationPlacedEdge? in
            guard let mFrame = framesByID[edge.materialNodeID], let nFrame = framesByID[edge.noteNodeID] else { return nil }
            return CourseRelationPlacedEdge(edge: edge, from: CGPoint(x: mFrame.maxX - 2, y: mFrame.midY + materialFan[edge.id, default: 0]),
                                            to: CGPoint(x: nFrame.minX + 2, y: nFrame.midY + noteFan[edge.id, default: 0]))
        }
        return CourseRelationGraphLayout(nodes: placedNodes, edges: placedEdges, size: size)
    }

    private static func placeColumn(_ nodes: [CourseRelationGraphNode], centerX: CGFloat, nodeSize: CGSize) -> [CourseRelationPlacedNode] {
        nodes.enumerated().map { CourseRelationPlacedNode(node: $1, frame: CGRect(x: centerX - nodeSize.width / 2, y: 64 + CGFloat($0) * (nodeSize.height + 10), width: nodeSize.width, height: nodeSize.height)) }
    }

    private static func fanOffsets(groupedEdges: [String: [CourseRelationGraphEdge]], oppositeNodeID: (CourseRelationGraphEdge) -> String, framesByID: [String: CGRect]) -> [String: CGFloat] {
        var offsets: [String: CGFloat] = [:]
        for group in groupedEdges.values {
            let sorted = group.sorted { lhs, rhs in
                let lhsY = framesByID[oppositeNodeID(lhs)]?.midY ?? 0, rhsY = framesByID[oppositeNodeID(rhs)]?.midY ?? 0
                return lhsY == rhsY ? lhs.id < rhs.id : lhsY < rhsY
            }
            let step: CGFloat = sorted.count > 1 ? min(11, 40 / CGFloat(sorted.count - 1)) : 0, start = -step * CGFloat(sorted.count - 1) / 2
            for (index, edge) in sorted.enumerated() { offsets[edge.id] = start + CGFloat(index) * step }
        }
        return offsets
    }

    private static func prioritizedItems(
        _ items: [CourseRelationGraphItem], degree: [String: Int], matchedIDs: Set<String>,
        focusID: String?, oneHopIDs: Set<String>, limit: Int
    ) -> [CourseRelationGraphItem] {
        func priority(_ item: CourseRelationGraphItem) -> Int {
            if item.itemID == focusID { return 0 }
            if oneHopIDs.contains(item.itemID) { return 1 }
            if matchedIDs.contains(item.itemID) { return 2 }
            return 3
        }
        return Array(items.sorted { lhs, rhs in
            let left = (priority(lhs), -degree[lhs.itemID, default: 0])
            let right = (priority(rhs), -degree[rhs.itemID, default: 0])
            if left != right { return left < right }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }.prefix(limit))
    }
}
