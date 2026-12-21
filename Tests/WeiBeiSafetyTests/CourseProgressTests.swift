import Foundation
@testable import WeiBei
import WeiBeiCore
import XCTest

final class CourseProgressTests: XCTestCase {
    @MainActor
    func testEditingCourseProfileAndGoalPersistsOnlyInSelectedCourse() async throws {
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("Workspace")
        let library = root.appendingPathComponent("Library")
        let store = WorkspaceStore(workspaceDirectory: workspace, startsCourseFileMaintenance: false)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try await store.configureCourseLibraryAsync(at: library)
        let first = try await store.createCourseInLibraryAsync(title: "甲")
        let second = try await store.createCourseInLibraryAsync(title: "乙")
        let created = await store.saveCourseConcept(nil, text: "傅里叶级数", in: first)
        XCTAssertTrue(created)
        let index = try XCTUnwrap(store.courseKnowledgeProfiles.firstIndex { $0.courseID == first })
        let entry = try XCTUnwrap(store.courseKnowledgeProfiles[index].entries.first)
        let revision = store.courseKnowledgeProfiles[index].revision
        let changed = await store.saveCourseConcept(entry, text: "需巩固：傅里叶级数", in: first)
        XCTAssertTrue(changed)
        XCTAssertGreaterThan(store.courseKnowledgeProfiles[index].revision, revision)
        let added = await store.addLearningGoal("解释谐波叠加", in: first)
        XCTAssertTrue(added)
        func savedCourse() throws -> CoursePortableState {
            let url = try XCTUnwrap(store.courseRootURL(for: first)).appendingPathComponent(".weibei/course-state.json")
            return try JSONDecoder().decode(CoursePortableState.self, from: Data(contentsOf: url)).validated(expectedCourseID: first)
        }
        let restored = try savedCourse()
        let saved = try XCTUnwrap(restored.courseKnowledgeProfile?.entries.first)
        XCTAssertEqual(saved.text, "需巩固：傅里叶级数")
        let goal = try XCTUnwrap(restored.learningMemoryState?.entries.first)
        XCTAssertEqual(goal.kind, .goal)
        XCTAssertEqual(goal.text, "解释谐波叠加")
        XCTAssertTrue(store.learningMemoryEntries(in: .course(second)).isEmpty)
        XCTAssertTrue(store.learningMemoryEntries(in: .global).isEmpty)
        let removed = await store.saveCourseConcept(saved, text: nil, in: first)
        XCTAssertTrue(removed)
        XCTAssertEqual(try savedCourse().courseKnowledgeProfile?.entries, [])
    }
}
