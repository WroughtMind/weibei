import Foundation

/// Shared proposal-details decoders used by Agent side effects.
public enum StudyAgentProposalDecoding {
    private struct LearningPayload: Decodable {
        struct Resolution: Decodable {
            let memoryID, evidence: String
            let text: String?
        }
        let kind, contextRevision: String
        let memoryRevision: UInt64
        let sessionSummary: String?
        let suggestedPhase: StudyPhase?
        let suggestedNext: [String]
        let entries: [StudyAgentMemoryUpdateEntry]
        let resolutions: [Resolution]
    }

    private struct ProfilePayload: Decodable {
        let kind, contextRevision, checkpoint: String
        let profileRevision: UInt64
        let entries: [StudyAgentCourseProfileUpdateEntry]?
        let removedEntryIDs: [String]?
    }

    private static let decoder = JSONDecoder()
    private static func decode<T: Decodable>(_ type: T.Type, from details: [String: Any]) -> T? {
        guard JSONSerialization.isValidJSONObject(details),
              let data = try? JSONSerialization.data(withJSONObject: details) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    public static func learningUpdate(from details: [String: Any]) -> StudyAgentLearningUpdate? {
        guard !(details["sessionSummary"] is NSNull), !(details["suggestedPhase"] is NSNull),
              !(details["entries"] as? [[String: Any]] ?? []).contains(where: { $0["memoryID"] is NSNull }),
              let p = decode(LearningPayload.self, from: details), p.kind == "learning_update" else { return nil }
        return StudyAgentLearningUpdate(
            contextRevision: p.contextRevision, memoryRevision: p.memoryRevision,
            sessionSummary: p.sessionSummary, suggestedPhase: p.suggestedPhase,
            suggestedNext: p.suggestedNext, entries: p.entries,
            resolutions: p.resolutions.map { .init(memoryID: $0.memoryID, text: $0.text ?? $0.evidence, evidence: $0.evidence) }
        )
    }

    public static func courseProfileUpdate(from details: [String: Any]) -> StudyAgentCourseProfileUpdate? {
        guard !(details["entries"] is NSNull), !(details["removedEntryIDs"] is NSNull),
              let p = decode(ProfilePayload.self, from: details), p.kind == "course_profile_update" else { return nil }
        return StudyAgentCourseProfileUpdate(
            contextRevision: p.contextRevision, profileRevision: p.profileRevision,
            checkpoint: p.checkpoint, entries: p.entries ?? [], removedEntryIDs: p.removedEntryIDs ?? []
        )
    }
}
