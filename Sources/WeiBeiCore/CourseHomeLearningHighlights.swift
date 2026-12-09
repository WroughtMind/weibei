import Foundation

/// The two persisted learning signals shown on one course home.
public struct CourseHomeLearningHighlights: Equatable, Sendable {
    public let summary: LearningMemoryEntry?
    public let nextStepText: String?
    public let nextStepSessionID: UUID?

    public init(courseID: UUID, learningMemoryEntries: [LearningMemoryEntry], studySessions: [StudySession]) {
        func isPreferred(_ lhs: LearningMemoryEntry, over rhs: LearningMemoryEntry?) -> Bool {
            guard let rhs else { return true }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        var bestSummary: LearningMemoryEntry?
        var bestUnderstood: LearningMemoryEntry?
        var bestNextStep: LearningMemoryEntry?
        for entry in learningMemoryEntries where entry.status == .active
            && !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            switch entry.kind {
            case .summary where isPreferred(entry, over: bestSummary): bestSummary = entry
            case .understood where isPreferred(entry, over: bestUnderstood): bestUnderstood = entry
            case .nextStep where isPreferred(entry, over: bestNextStep): bestNextStep = entry
            default: break
            }
        }
        summary = bestSummary ?? bestUnderstood
        nextStepText = bestNextStep?.text
        nextStepSessionID = bestNextStep?.sessionID.flatMap { sessionID in
            studySessions.contains {
                $0.id == sessionID && $0.relatedCourseIDs.contains(courseID) && $0.scopeNeedsReview != true && $0.hasChatHistory
            } ? sessionID : nil
        }
    }
}
