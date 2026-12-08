import Foundation

public struct NativeSubagentCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let parentContext = Self(rawValue: 1 << 0), hostTools = Self(rawValue: 1 << 1), documents = Self(rawValue: 1 << 2), nestedDelegate = Self(rawValue: 1 << 3)
    public static let supported: Self = [.parentContext, .hostTools, .documents]
    private static let byName: [String: Self] = ["parentContext": .parentContext, "hostTools": .hostTools, "documents": .documents, "nestedDelegate": .nestedDelegate]
    public static func parse(_ names: [String]) -> Self { names.reduce(into: []) { if let c = byName[$1] { $0.insert(c) } } }
}

public struct NativeSubagentRequest: Sendable {
    public var task: String
    public var capabilities: NativeSubagentCapabilities
    public var depth: Int
    public init(task: String, capabilities: NativeSubagentCapabilities, depth: Int) { (self.task, self.capabilities, self.depth) = (task, capabilities, depth) }
}

public struct NativeSubagentResult: Sendable {
    public var ok, partial: Bool
    public var text: String
    public var toolTrace: [String]
    public init(ok: Bool, text: String, partial: Bool, toolTrace: [String]) { (self.ok, self.text, self.partial, self.toolTrace) = (ok, text, partial, toolTrace) }
}

public enum NativeSubagentRunner {
    public static let maximumDepth = 2

    public static func start(
        _ request: NativeSubagentRequest, adapter: NativeLLMAdapter, model: String, providerID: String? = nil, contextWindow: Int? = nil,
        systemPrompt: String, ledgerRoot: URL, hostToolHandler: StudyAgentHostToolHandler?, liveStores: NativeLiveStores, reasoningEffort: String? = nil
    ) async -> NativeSubagentResult {
        guard NativeSubagentCapabilities.supported.contains(request.capabilities) else { return .init(ok: false, text: "子智能体请求了不受支持的能力，未静默降级。", partial: false, toolTrace: []) }
        guard request.depth <= maximumDepth else { return .init(ok: false, text: "子智能体深度超过 \(maximumDepth)，已拒绝。", partial: false, toolTrace: []) }
        let runtime = NativeStudyAgentRuntime(
            model: model, adapter: adapter, providerID: providerID, contextWindow: contextWindow,
            ledgerRoot: ledgerRoot.appendingPathComponent("subagents/\(UUID().uuidString.lowercased())", isDirectory: true),
            systemPromptText: systemPrompt, hostToolHandler: request.capabilities.contains(.hostTools) ? hostToolHandler : nil,
            liveStores: liveStores, mode: .tutor, delegateDepth: request.depth
        )
        let question = request.capabilities.contains(.parentContext) ? request.task : "不要使用父会话未授权的上下文。任务：\(request.task)"
        do {
            let reply = try await runtime.respond(to: StudyAgentRequest(question: question, materialTitle: "", materialText: "", noteTitle: "", noteText: "", contextRevision: "delegate-\(request.depth)", reasoningEffort: reasoningEffort), progress: nil)
            let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(ok: true, text: text.isEmpty ? "(子智能体无文字输出，但已结束)" : text, partial: false, toolTrace: reply.toolTrace)
        } catch {
            return .init(ok: false, text: "子智能体失败：\(error.localizedDescription)", partial: true, toolTrace: [])
        }
    }
}
