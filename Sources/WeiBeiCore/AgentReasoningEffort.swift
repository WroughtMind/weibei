import Foundation

public enum AgentReasoningMode: String, CaseIterable, Sendable {
    case flash, think
    public var label: String { rawValue.capitalized }
    public var defaultEffort: String { self == .flash ? "low" : "high" }
    public func effort(saved: String?, levels: [String]) -> String? {
        if let saved, levels.contains(saved) { return saved }
        return levels.contains(defaultEffort) ? defaultEffort : (self == .flash ? levels.first : levels.last)
    }
}

/// Codex uses its live catalog; API models use their documented, model-specific levels.
public enum AgentReasoningEffort {
    private static let zh = ["none": "关闭", "minimal": "最低", "low": "低", "medium": "中", "high": "高", "xhigh": "很高", "max": "最高", "ultra": "极致"]
    private static let dateSuffix = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2}|\d{8})$"#)
    private static let std = ["low", "medium", "high"]
    private static let rules: [([AgentProviderID], [([String], [String])])] = [
        ([.openai, .azureOpenAI], [
            (["gpt-6-astra"], std + ["xhigh", "max"]), (["gpt-5.6", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"], ["none"] + std + ["xhigh", "max"]),
            (["gpt-5.2", "gpt-5.4", "gpt-5.4-mini", "gpt-5.4-nano", "gpt-5.5"], ["none"] + std + ["xhigh"]),
            (["gpt-5.2-pro", "gpt-5.5-pro"], ["medium", "high", "xhigh"]), (["gpt-5-pro"], ["high"]),
            (["gpt-5.1"], ["none"] + std), (["gpt-5", "gpt-5-mini", "gpt-5-nano"], ["minimal"] + std),
            (["gpt-5.2-codex"], std + ["xhigh"]), (["o3", "o3-mini", "o4-mini", "o1"], std),
        ]),
        ([.anthropic], [
            (["claude-opus-4-5"], std), (["claude-opus-4-6", "claude-sonnet-4-6", "claude-mythos-preview"], std + ["max"]),
            (["claude-opus-4-7", "claude-opus-4-8", "claude-opus-5", "claude-sonnet-5",
              "claude-fable-5", "claude-fable-5-1", "claude-mythos-5", "claude-mythos-5-1"], std + ["xhigh", "max"]),
        ]),
        ([.google, .googleVertex], [
            (["gemini-3.1-pro-preview", "gemini-3.1-pro", "gemini-3.7-flash", "gemini-3.8-flash"], std),
            (["gemini-3-flash-preview", "gemini-3-flash", "gemini-3.5-flash", "gemini-3.6-flash",
              "gemini-3.1-flash-lite-preview", "gemini-3.1-flash-lite", "gemini-3.5-flash-lite"], ["minimal"] + std),
            (["gemini-3.1-flash-lite-image"], ["minimal", "high"]),
        ]),
    ]

    public static func label(_ effort: String, language: WeiBeiInterfaceLanguage) -> String {
        language == .chinese ? (zh[effort] ?? effort) : effort.capitalized
    }
    public static func selected(_ saved: String?, levels: [String], floating: Bool = false) -> String? {
        if floating { return levels.contains("low") ? "low" : nil }
        if let saved, levels.contains(saved) { return saved }
        return levels.contains("low") ? "low" : levels.first
    }
    public static func levels(provider: AgentProviderID, model: String) -> [String] {
        guard let providerRules = rules.first(where: { $0.0.contains(provider) })?.1 else { return [] }
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return providerRules.first { names, _ in
            names.contains { n in
                if id == n { return true }
                guard id.hasPrefix(n + "-") else { return false }
                let s = String(id.dropFirst(n.count + 1))
                return dateSuffix.firstMatch(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s)) != nil
            }
        }?.1 ?? []
    }
}
