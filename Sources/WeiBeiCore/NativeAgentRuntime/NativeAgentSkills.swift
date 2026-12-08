import Foundation

public struct NativeSkillManifest: Codable, Equatable, Sendable {
    public var id, name, version, description: String
    public var modelInvocable, userInvocable: Bool
    public var tools: [String]
    public var jscHook: String?

    public init(id: String, name: String, version: String, description: String, modelInvocable: Bool = true, userInvocable: Bool = true, tools: [String] = [], jscHook: String? = nil) {
        (self.id, self.name, self.version, self.description, self.modelInvocable, self.userInvocable, self.tools, self.jscHook) = (id, name, version, description, modelInvocable, userInvocable, tools, jscHook)
    }
}

public struct NativeSkillPack: Equatable, Sendable {
    public var manifest: NativeSkillManifest
    public var body, relativePath, sha256: String
    var directoryURL: URL?
    public var id: String { manifest.id }
    public var byteCount: Int { body.utf8.count }

    /// Only bundled Markdown references inside this skill can be disclosed.
    public func reference(named path: String) throws -> NativeSkillPack {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let directoryURL, parts.count >= 2, parts.first == "references", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !path.contains("\\"), !path.contains("\0"), path.hasSuffix(".md") else {
            throw NativeLLMFailure(code: "skill_resource_invalid", message: "只能读取该技能 references 目录内的 Markdown 指引")
        }
        let root = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(root.appendingPathComponent("references").path + "/") else { throw NativeLLMFailure(code: "skill_resource_invalid", message: "参考指引不能越出该技能的 references 目录") }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeLLMFailure(code: "skill_resource_missing", message: "未找到可读取的技能参考指引：\(path)")
        }
        var m = manifest
        (m.id, m.name) = ("\(id)/\(path)", "\(manifest.name) · \(text.split(separator: "\n").first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) } ?? "参考指引")")
        return .init(manifest: m, body: text, relativePath: "skills/\(id)/\(path)", sha256: NativeBuiltinTools.sha256Hex(Data(text.utf8)))
    }

    public func asLoadedSkill(contextRevision: String) -> StudyAgentLoadedSkill {
        .init(id: manifest.id, name: manifest.name, version: manifest.version, sha256: sha256, byteCount: byteCount, relativePath: relativePath, loadedAtContextRevision: contextRevision)
    }
}

public struct NativeSkillRegistry: Sendable {
    public var packs: [NativeSkillPack]
    public init(packs: [NativeSkillPack] = []) { self.packs = packs }

    public static func load(from root: URL) throws -> NativeSkillRegistry {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { throw NativeAgentResourcesError.incomplete(resource: "skills", cause: "missing") }
        let children: [URL]
        do { children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) }
        catch { throw NativeAgentResourcesError.incomplete(resource: "skills", cause: WeiBeiLog.code(error)) }
        var packs: [NativeSkillPack] = []
        for dir in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            do { packs.append(try loadPack(at: dir)) } catch { throw NativeAgentResourcesError.incomplete(resource: "skill:\(dir.lastPathComponent)", cause: WeiBeiLog.code(error)) }
        }
        let loaded = Set(packs.map(\.id))
        if let missing = AgentResources.requiredSkillIDs.first(where: { !loaded.contains($0) }) { throw NativeAgentResourcesError.incomplete(resource: "skill:\(missing)", cause: "missing") }
        return .init(packs: packs)
    }

    public func catalogSummary() -> String {
        guard !packs.isEmpty else { return "" }
        let lines = packs.map { "- \($0.manifest.id): \($0.manifest.description)" }.joined(separator: "\n")
        return "技能目录（这里只提供用途摘要。匹配任务先用 load_skill(id) 读取核心流程；流程指向的场景细节再用 load_skill(id, resource: \"references/文件名.md\") 按需读取。不要一次加载全部技能或参考文件；加载不改变工具权限）：\n\(lines)"
    }

    public func pack(named raw: String) -> NativeSkillPack? {
        let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = packs.first(where: { $0.id == needle || $0.relativePath == needle }) { return exact }
        if needle.hasPrefix("skill://") { return packs.first { $0.id == String(needle.dropFirst("skill://".count)) } }
        return packs.first { needle.contains("/skills/\($0.id)/SKILL.md") }
    }

    public static func isSignedBuiltin(_ id: String) -> Bool { AgentResources.requiredSkillIDs.contains(id) }

    private static func loadPack(at dir: URL) throws -> NativeSkillPack {
        let body = try String(contentsOf: dir.appendingPathComponent("SKILL.md"), encoding: .utf8), id = dir.lastPathComponent
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let manifest = FileManager.default.fileExists(atPath: manifestURL.path)
            ? try JSONDecoder().decode(NativeSkillManifest.self, from: Data(contentsOf: manifestURL))
            : NativeSkillManifest(id: id, name: id, version: "1.0.0", description: frontmatterDescription(in: body) ?? id)
        return .init(manifest: manifest, body: body, relativePath: "skills/\(id)/SKILL.md", sha256: NativeBuiltinTools.sha256Hex(Data(body.utf8)), directoryURL: dir)
    }

    private static func frontmatterDescription(in body: String) -> String? {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first == "---" else { return nil }
        for line in lines.dropFirst() {
            if line == "---" { break }
            if line.hasPrefix("description:") { return line.dropFirst("description:".count).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return nil
    }
}
