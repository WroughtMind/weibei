import Foundation

@MainActor
extension WorkspaceStore {
    func completeDeferredLaunchHousekeeping(
        restoredCourseProjectRoots: Bool, restoredPortableCourseStates: Bool,
        resolvedImportedFileBookmarks: Bool, migratedImportedItemIdentities: Bool,
        needsPortableCourseStateBootstrap: Bool, recoveredInterruptedAgentReply: Bool,
        needsSelectionAskThreadsWorkspaceMigration: Bool
    ) {
        let housekeepingChanged = [
            silentlyCleanupOrphanCourseTransactions(), refreshStudyLocationReferenceTitles(), sanitizeNoteSourceLinks(),
            sanitizeCourseLibrary(), migrateLegacyStudySessionScopes(), migrateLegacyLearningMemoryScopes(),
            sanitizeCourseResumePoints(), ensureCourseKnowledgeProfiles(),
        ].contains(true)
        courseDocumentSearchIndex.synchronize(allItems)
        if housekeepingChanged || resolvedImportedFileBookmarks || migratedImportedItemIdentities
            || restoredCourseProjectRoots || restoredPortableCourseStates || needsPortableCourseStateBootstrap
            || recoveredInterruptedAgentReply || needsSelectionAskThreadsWorkspaceMigration
            || sessionMessagePersistence.needsWorkspacePersist { save() }
    }
}
