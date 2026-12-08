import Foundation

struct NativeStateAliases: @unchecked Sendable {
    private struct Table: Sendable { let aliasByID, idByAlias: [String: String] }
    private static let contextRevisionRegex = try! NSRegularExpression(pattern: #"(?m)^本轮 contextRevision 是 `[^`]+`。.*(?:\n|$)"#)
    private static let stateArgumentTools: Set<String> = ["weibei_update_learning_memory", "weibei_course_profile_update", "weibei_note_proposal", "weibei_relation_proposal"]
    private static let stateResultTools = stateArgumentTools.union(["weibei_read_learning_memory"])
    private static let revisionKeys = ["contextRevision", "memoryRevision", "profileRevision", "revisions"]

    private let memory, profile, note: Table
    private let persistedAliases, allAliasesByID: [String: String]
    private let reservedAliasValues: Set<String>
    private let idRegex: NSRegularExpression?
    private let minIDByteCount: Int

    init(request: StudyAgentRequest, persisted: [String: String] = [:], reservedAliases: Set<String> = []) {
        let memIDs = Self.sortedMemories(request.learningContext.memories).map { $0.id.uuidString.lowercased() }
        let noteIDs = request.projectScope.items.filter { $0.role == "note" }.map(\.itemID) + request.courseContext.catalog.filter { $0.role == "note" }.map(\.id) + request.courseContext.items.filter { $0.role == "note" }.map(\.id) + request.confirmedNotes.map(\.itemID)
        memory = Self.buildTable(ids: memIDs, prefix: "m", persisted: persisted, reserved: reservedAliases)
        profile = Self.buildTable(ids: request.courseProfile.entries.map(\.id), prefix: "e", persisted: persisted, reserved: reservedAliases)
        note = Self.buildTable(ids: noteIDs, prefix: "n", persisted: persisted, reserved: reservedAliases)
        persistedAliases = memory.aliasByID.merging(profile.aliasByID) { _, n in n }.merging(note.aliasByID) { _, n in n }
        reservedAliasValues = reservedAliases.union(persistedAliases.values)
        allAliasesByID = memory.aliasByID.merging(profile.aliasByID) { l, _ in l }.merging(note.aliasByID) { l, _ in l }
        let keys = allAliasesByID.keys.filter { !$0.isEmpty }
        minIDByteCount = keys.map(\.utf8.count).min() ?? Int.max
        let pattern = keys.sorted { $0.utf8.count > $1.utf8.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        idRegex = pattern.isEmpty ? nil : (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))
    }

    static func scopeKey(for request: StudyAgentRequest) -> String { request.projectScope.courseID.flatMap { $0.isEmpty ? nil : "course:\($0.lowercased())" } ?? "global" }
    var persistedSnapshot: [String: String] { persistedAliases }
    func refreshed(for request: StudyAgentRequest) -> NativeStateAliases { .init(request: request, persisted: persistedAliases, reservedAliases: reservedAliasValues) }
    func memoryAlias(for id: String) -> String? { memory.aliasByID[id.lowercased()] }
    func profileAlias(for id: String) -> String? { profile.aliasByID[id.lowercased()] }
    func noteAlias(for id: String) -> String? { note.aliasByID[id.lowercased()] }
    func memoryID(for alias: String) -> String? { memory.idByAlias[alias.lowercased()] }
    func profileID(for alias: String) -> String? { profile.idByAlias[alias.lowercased()] }
    func itemID(for alias: String) -> String? { note.idByAlias[alias.lowercased()] }

    func projectedLearningContext(_ request: StudyAgentRequest) -> [String: Any] {
        let memories = Self.sortedMemories(request.learningContext.memories).compactMap { e -> [String: Any]? in
            guard let alias = memoryAlias(for: e.id.uuidString) else { return nil }
            var obj: [String: Any] = ["memoryID": alias, "kind": e.kind.rawValue, "text": e.text, "evidence": e.evidence, "origin": e.origin.rawValue, "status": e.status.rawValue]
            if let res = e.resolutionEvidence, !res.isEmpty { obj["resolutionEvidence"] = res }
            return obj
        }
        let entries = request.courseProfile.entries.compactMap { e in profileAlias(for: e.id).map { ["entryID": $0, "kind": e.kind, "text": e.text] as [String: Any] } }
        var result: [String: Any] = ["memories": memories, "courseProfile": ["entries": entries]]
        if let loc = request.learningContext.lastLocation, let data = try? JSONEncoder().encode(loc), var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let id = obj["itemID"] as? String, let alias = noteAlias(for: id) { obj["itemID"] = alias }
            result["lastLocation"] = obj
        }
        if let s = request.learningContext.session { result["session"] = ["title": s.title, "summary": s.summary, "phase": s.phase, "turnCount": s.turnCount] }
        return result
    }

    func projected(_ result: StudyAgentHostToolResult) -> StudyAgentHostToolResult {
        var r = result
        (r.items, r.coverage) = (r.items.map(projected), r.coverage?.map(projected))
        if let id = r.scopeID, let alias = noteAlias(for: id) { r.scopeID = alias }
        return r
    }

    func resolving(_ source: AgentReplySource) -> AgentReplySource { mapItemID(source, using: itemID(for:)) }
    func projected(_ source: AgentReplySource) -> AgentReplySource { mapItemID(source, using: noteAlias(for:)) }
    private func mapItemID(_ source: AgentReplySource, using lookup: (String) -> String?) -> AgentReplySource {
        var s = source
        if let id = s.itemID, let mapped = lookup(id) { s.itemID = mapped }
        return s
    }

    func projectedHistory(_ projection: NativeLedgerProjection) -> NativeLedgerProjection {
        var toolNames: [String: String] = [:], p = projection
        for r in p.records { for c in r.message.toolCalls ?? [] { toolNames[c.id] = c.name } }
        if var summary = p.summaryMessage {
            summary.content = sanitizedText(summary.content)
            p.summaryMessage = summary
        }
        p.records = p.records.map { record in
            var rec = record, msg = record.message
            if msg.role == .user || msg.role == .assistant { msg.content = sanitizedText(msg.content) }
            if msg.role == .assistant { msg.replay = msg.replay.flatMap(projectedReplay) }
            msg.toolCalls = msg.toolCalls?.map { .init(id: $0.id, name: $0.name, arguments: sanitizedJSON($0.arguments, when: Self.stateArgumentTools.contains($0.name), requireObject: true)) }
            if msg.role == .tool, let id = msg.toolCallID, let name = toolNames[id] { msg.content = sanitizedToolResult(msg.content, toolName: name) }
            rec.message = msg
            return rec
        }
        return p
    }

    func sanitizedToolResult(_ text: String, toolName: String) -> String { sanitizedJSON(text, when: Self.stateResultTools.contains(toolName), requireObject: false) }

    private func projectedReplay(_ replay: NativeReplayRecord) -> NativeReplayRecord? {
        guard var items = try? JSONSerialization.jsonObject(with: replay.items) as? [[String: Any]] else { return nil }
        for i in items.indices {
            if items[i]["type"] as? String == "message", var content = items[i]["content"] as? [[String: Any]] {
                for j in content.indices {
                    if let text = content[j]["text"] as? String { content[j]["text"] = sanitizedText(text) }
                    if content[j]["annotations"] != nil { content[j]["annotations"] = [] as [Any] }
                }
                items[i]["content"] = content
            } else if items[i]["type"] as? String == "function_call", let args = items[i]["arguments"] as? String, let name = items[i]["name"] as? String {
                items[i]["arguments"] = sanitizedJSON(args, when: Self.stateArgumentTools.contains(name), requireObject: true)
            }
        }
        return (try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])).map { .init(provider: replay.provider, family: replay.family, model: replay.model, items: $0) }
    }

    private func projected(_ item: StudyAgentHostToolItem) -> StudyAgentHostToolItem {
        var i = item
        if let alias = noteAlias(for: i.item.id) { i.item.id = alias }
        (i.item.linkedItemIDs, i.source) = (i.item.linkedItemIDs.map { noteAlias(for: $0) ?? $0 }, i.source.map(projected))
        return i
    }

    private func sanitizedJSON(_ text: String, when enabled: Bool, requireObject: Bool) -> String {
        guard enabled, let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)), !requireObject || parsed is [String: Any] else { return sanitizedText(text) }
        let sanitized = replacingStateIDs(in: parsed)
        guard !requireObject || sanitized is [String: Any], let encoded = try? NativeBuiltinTools.sortedJSON(sanitized) else { return requireObject ? "{}" : sanitizedText(text) }
        return encoded
    }

    private func replacingStateIDs(in value: Any) -> Any {
        if var obj = value as? [String: Any] {
            for key in Self.revisionKeys { obj[key] = nil }
            if let id = obj["id"] as? String, let (k, alias) = memoryAlias(for: id).map({ ("memoryID", $0) }) ?? profileAlias(for: id).map({ ("entryID", $0) }) ?? noteAlias(for: id).map({ ("noteItemID", $0) }) {
                (obj["id"], obj[k]) = (nil, alias)
            }
            for (k, lookup) in [("memoryID", memoryAlias), ("entryID", profileAlias), ("noteItemID", noteAlias)] {
                if let id = obj[k] as? String { obj[k] = lookup(id) ?? (UUID(uuidString: id) != nil ? "已隐藏" : id) }
            }
            return obj.mapValues(replacingStateIDs)
        }
        return (value as? [Any]).map { $0.map(replacingStateIDs) } ?? (value as? String).map(sanitizedText) ?? value
    }

    private func sanitizedText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        if let regex = idRegex, result.utf8.count >= minIDByteCount {
            let ns = result as NSString, matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = "", cursor = 0
                rebuilt.reserveCapacity(result.utf8.count)
                for m in matches {
                    if m.range.location > cursor { rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)) }
                    let token = ns.substring(with: m.range)
                    rebuilt += allAliasesByID[token.lowercased()] ?? token
                    cursor = m.range.location + m.range.length
                }
                result = cursor < ns.length ? rebuilt + ns.substring(from: cursor) : rebuilt
            }
        }
        return result.contains("contextRevision") ? Self.contextRevisionRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "") : result
    }

    private static func sortedMemories(_ m: [LearningMemoryEntry]) -> [LearningMemoryEntry] { m.sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt } }

    private static func buildTable(ids: [String], prefix: String, persisted: [String: String], reserved: Set<String>) -> Table {
        func matches(_ a: String) -> Bool { a.hasPrefix(prefix) && (Int(a.dropFirst(prefix.count)) ?? 0) > 0 }
        var active = Set<String>(), idsByAlias: [String: String] = [:], byID: [String: String] = [:], seen = Set<String>(), used = Set(reserved.filter(matches)), next = 1
        for (id, alias) in persisted.sorted(by: { $0.key < $1.key }) where matches(alias) && seen.insert(alias).inserted {
            byID[id.lowercased()] = alias
            used.insert(alias)
        }
        for id in ids where active.insert(id.lowercased()).inserted {
            let key = id.lowercased(), alias: String
            if let existing = byID[key] { alias = existing } else {
                while used.contains("\(prefix)\(next)") { next += 1 }
                alias = "\(prefix)\(next)"
                byID[key] = alias
                used.insert(alias)
                next += 1
            }
            idsByAlias[alias] = id
        }
        return Table(aliasByID: byID, idByAlias: idsByAlias)
    }
}
