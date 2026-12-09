import Foundation

public struct AgentResources: Sendable {
    public static let requiredSkillIDs = [
        "genui", "genui-advanced", "socratic-questioning", "web-research", "web-reading", "course-search",
        "close-reading", "source-synthesis", "note-writing", "discussion-recall", "learning-memory", "practice-feedback",
    ]
    public var rootURL, skillsURL: URL
    public var systemPrompt: String

    static var resourceRootURL: URL? {
#if targetEnvironment(macCatalyst)
        return Bundle.main.url(forResource: "AgentResources", withExtension: nil)
#else
        let name = "WeiBei_WeiBeiCore.bundle"
        let bundle = Bundle.main.resourceURL.map { $0.appendingPathComponent(name) }.flatMap(Bundle.init(url:))
            ?? Bundle(url: Bundle.main.bundleURL.appendingPathComponent(name)) ?? Bundle.module
        return bundle.url(forResource: "AgentResources", withExtension: nil) ?? Bundle.main.url(forResource: "AgentResources", withExtension: nil)
#endif
    }

    public static func bundled() throws -> AgentResources {
        guard let rootURL = resourceRootURL else { throw NativeAgentResourcesError.incomplete(resource: "agent_resources", cause: "missing") }
        let skillsURL = rootURL.appendingPathComponent("skills", isDirectory: true)
        for skill in requiredSkillIDs {
            let path = skillsURL.appendingPathComponent(skill, isDirectory: true).appendingPathComponent("SKILL.md").path
            guard FileManager.default.fileExists(atPath: path) else { throw NativeAgentResourcesError.incomplete(resource: "skill:\(skill)", cause: "missing") }
        }
        let systemPrompt: String
        do { systemPrompt = try String(contentsOf: rootURL.appendingPathComponent("system.md"), encoding: .utf8) }
        catch { throw NativeAgentResourcesError.incomplete(resource: "system_prompt", cause: WeiBeiLog.code(error)) }
        guard !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeAgentResourcesError.incomplete(resource: "system_prompt", cause: "empty")
        }
        return AgentResources(rootURL: rootURL, skillsURL: skillsURL, systemPrompt: systemPrompt)
    }
}

public enum NativeAgentResourcesError: LocalizedError, Equatable {
    public static let agentComponentsIncompleteMessage = "Agent 组件不完整，无法启动；请修复或重装魏碑"
    case missing(String)
    static func incomplete(resource: String, cause: String) -> NativeAgentResourcesError {
        WeiBeiLog.workspace.error("agent_resource_load_failed code=agent_components_incomplete resource=\(resource, privacy: .public) cause=\(cause, privacy: .public)")
        return .missing(resource)
    }
    public var errorDescription: String? {
        switch self { case .missing: Self.agentComponentsIncompleteMessage }
    }
}
