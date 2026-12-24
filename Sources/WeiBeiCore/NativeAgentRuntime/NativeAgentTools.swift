import CryptoKit
import Foundation

public enum NativeVisualAssetMagic {
    public static func matches(_ data: Data, mediaType: String) -> Bool {
        let b = [UInt8](data.prefix(12))
        switch mediaType {
        case "image/jpeg": return b.prefix(3).elementsEqual([0xFF, 0xD8, 0xFF])
        case "image/png": return b.prefix(8).elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case "image/webp": return b.count >= 12 && b[0..<4].elementsEqual("RIFF".utf8) && b[8..<12].elementsEqual("WEBP".utf8)
        default: return false
        }
    }
}

public enum NativeToolScope: Hashable, Sendable { case global, session(String) }
public enum NativeAgentMode: String, Sendable { case assistant, tutor }

public struct NativeJSONSchema: @unchecked Sendable {
    public var object: [String: Any]
    public init(_ object: [String: Any]) { self.object = object }
}

public struct NativeToolDefinition: Sendable {
    public var name, description: String
    public var schema: NativeJSONSchema
    public var execute: @Sendable ([String: Any], NativeToolExecutionContext) async throws -> NativeToolExecutionResult
    public init(name: String, description: String, schema: NativeJSONSchema, execute: @escaping @Sendable ([String: Any], NativeToolExecutionContext) async throws -> NativeToolExecutionResult) {
        (self.name, self.description, self.schema, self.execute) = (name, description, schema, execute)
    }
}

public struct NativeToolExecutionResult: @unchecked Sendable {
    public var text: String
    public var details: [String: Any]
    public var isError: Bool
    public var image: NativeImagePart?
    var stateAliases: NativeStateAliases?
    var hostResult: StudyAgentHostToolResult?
    var decodedHostResult: StudyAgentHostToolResult? { hostResult ?? (try? JSONDecoder().decode(StudyAgentHostToolResult.self, from: Data(text.utf8))) }

    public init(text: String, details: [String: Any] = [:], isError: Bool = false, image: NativeImagePart? = nil) {
        (self.text, self.details, self.isError, self.image, stateAliases, hostResult) = (text, details, isError, image, nil, nil)
    }
}

public struct NativeToolExecutionContext: Sendable {
    public var request: StudyAgentRequest
    public var mode: NativeAgentMode
    public var hostToolHandler: StudyAgentHostToolHandler?
    public var persistentAssetIDsByContextID, userEvidence: [String: String]
    public var currentRunSourceURLs: [String]
    public var lastReadMemoryRevision: UInt64?
    public var courseProfileUpdated: Bool
    public var loadedSkillIDs: Set<String>
    public var liveStores: NativeLiveStores
    var stateAliases: NativeStateAliases?
    var aliases: NativeStateAliases { stateAliases ?? NativeStateAliases(request: request) }

    public init(
        request: StudyAgentRequest, mode: NativeAgentMode = .assistant, hostToolHandler: StudyAgentHostToolHandler? = nil,
        persistentAssetIDsByContextID: [String: String] = [:], currentRunSourceURLs: [String] = [],
        lastReadMemoryRevision: UInt64? = nil, courseProfileUpdated: Bool = false, loadedSkillIDs: Set<String> = [], liveStores: NativeLiveStores = .empty
    ) {
        (self.request, self.userEvidence, self.mode, self.hostToolHandler) = (request, request.userEvidence, mode, hostToolHandler)
        (self.persistentAssetIDsByContextID, self.currentRunSourceURLs, self.lastReadMemoryRevision) = (persistentAssetIDsByContextID, currentRunSourceURLs, lastReadMemoryRevision)
        (self.courseProfileUpdated, self.loadedSkillIDs, self.liveStores, stateAliases) = (courseProfileUpdated, loadedSkillIDs, liveStores, nil)
    }
}

public struct NativeToolCallRequest: Sendable {
    public var name, argumentsJSON, callID: String
    public init(name: String, argumentsJSON: String, callID: String) { (self.name, self.argumentsJSON, self.callID) = (name, argumentsJSON, callID) }
}

public actor NativeToolRegistry {
    private var global: [String: NativeToolDefinition] = [:], sessionLayers: [String: [String: NativeToolDefinition]] = [:], sessionHidden: [String: Set<String>] = [:]
    public init() {}

    @discardableResult
    public func register(_ definition: NativeToolDefinition, scope: NativeToolScope = .global) -> NativeRegistration {
        if case let .session(id) = scope { sessionLayers[id, default: [:]][definition.name] = definition } else { global[definition.name] = definition }
        return NativeRegistration { [weak self] in Task { await self?.remove(name: definition.name, scope: scope) } }
    }

    public func hide(_ name: String, scope: NativeToolScope) { if case let .session(id) = scope { sessionHidden[id, default: []].insert(name) } }
    private func remove(name: String, scope: NativeToolScope) { if case let .session(id) = scope { sessionLayers[id]?[name] = nil } else { global[name] = nil } }

    public func resolved(scope: NativeToolScope) -> [NativeToolDefinition] {
        var merged = global
        if case let .session(id) = scope {
            if let layer = sessionLayers[id] { merged.merge(layer) { _, new in new } }
            for name in sessionHidden[id] ?? [] { merged[name] = nil }
        }
        return merged.values.sorted { $0.name < $1.name }
    }

    public func execute(_ request: NativeToolCallRequest, context: NativeToolExecutionContext, scope: NativeToolScope) async throws -> NativeToolExecutionResult {
        try await execute(request, parsedArguments: nil, context: context, scope: scope)
    }

    func execute(_ request: NativeToolCallRequest, parsedArguments: [String: Any]?, context: NativeToolExecutionContext, scope: NativeToolScope) async throws -> NativeToolExecutionResult {
        try Task.checkCancellation()
        var ctx = context
        await refresh(&ctx)
        ctx.stateAliases = ctx.aliases.refreshed(for: ctx.request)
        let tool: NativeToolDefinition? = if case let .session(id) = scope {
            sessionHidden[id]?.contains(request.name) == true ? nil : (sessionLayers[id]?[request.name] ?? global[request.name])
        } else { global[request.name] }
        guard let tool else { throw NativeLLMFailure(code: "unknown_tool", message: "tool \(request.name) is not registered") }
        let trimmed = request.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let arguments = parsedArguments ?? (trimmed.isEmpty ? [:] : NativeToolCallAssembler.parseJSONObject(trimmed)) else {
            throw NativeLLMFailure(code: "incomplete_tool_arguments", message: "refusing to execute a tool call with incomplete JSON arguments")
        }
        try NativeToolSchemaValidation.validate(arguments: arguments, schema: tool.schema)
        if tool.name == "weibei_web_open", !WeiBeiWebResearchURLPolicy.isAvailableInCurrentRun(arguments["url"] as? String ?? "", in: ctx.request.question, currentRunSourceURLs: ctx.currentRunSourceURLs) {
            throw NativeLLMFailure(code: "guard_denied", message: "该网页地址不在本轮可访问来源中")
        }
        var result = try await tool.execute(arguments, ctx)
        if let note = result.details["persistedNote"] as? StudyAgentPersistedNoteRef { ctx.request.confirmedNotes.append(note) }
        await refresh(&ctx)
        ctx.stateAliases = ctx.stateAliases?.refreshed(for: ctx.request)
        result.stateAliases = ctx.stateAliases
        if let sanitized = ctx.stateAliases?.sanitizedToolResult(result.text, toolName: request.name), sanitized != result.text { (result.text, result.hostResult) = (sanitized, nil) }
        return result
    }

    private func refresh(_ ctx: inout NativeToolExecutionContext) async {
        if let f = ctx.liveStores.learning { ctx.request.learningContext = await f() }
        if let f = ctx.liveStores.profile { ctx.request.courseProfile = await f() }
    }
}

public enum NativeBuiltinTools {
    private static let genuiIDRegex = try! NSRegularExpression(pattern: "^[a-z0-9]+(?:-[a-z0-9]+)*$")
    private static let boolSchema: [String: Any] = ["type": "boolean"]
    private static let sourceScopeProps: [String: Any] = ["scope": str(enum: ["material", "course", "library"]), "scopeID": str(), "cursor": str(), "limit": intSchema(min: 1, max: 100)]

    public static func registerAll(into registry: NativeToolRegistry, skillRoot: URL?) async {
        _ = skillRoot
        for t in allTools { await registry.register(t) }
    }

    private static let allTools: [NativeToolDefinition] = [
        tool("load_skill", "按 id 读取技能核心流程；需要其中链接的场景细节时，再传 resource（如 references/comparison.md）仅读取该参考指引。当前执行在上次上下文压缩后加载的同一文件不重复注入；正文和各参考分别记录。仅能读取随 App 打包的技能，不改变工具权限。",
             obj(["id": str(), "resource": str("可选，技能正文中给出的 references/…md 相对路径；省略时读取核心流程。")], required: ["id"])) { args, ctx in
            let id = args["id"] as? String ?? ""
            guard var pack = ctx.liveStores.skillRegistry.pack(named: id) else { throw NativeLLMFailure(code: "skill_missing", message: "未找到技能 \(id)") }
            if let resource = args["resource"] as? String { pack = try pack.reference(named: resource) }
            var details: [String: Any] = ["kind": "weibei_skill_read", "declaredTools": pack.manifest.tools, "jscHookPresent": pack.manifest.jscHook != nil, "loaded": ["id": pack.manifest.id, "name": pack.manifest.name, "version": pack.manifest.version, "relativePath": pack.relativePath, "sha256": pack.sha256, "byteCount": pack.byteCount]]
            if ctx.loadedSkillIDs.contains(pack.manifest.id) {
                details["alreadyLoaded"] = true
                return .init(text: "技能 \(pack.manifest.id) 已加载。", details: details)
            }
            return .init(text: pack.body, details: details)
        },
        tool("create_document", "按用户要求把 HTML、Markdown 或 SVG 保存为新的工作区文稿，并生成沙箱查看页。每次创建独立文件，不覆盖已有文稿。",
             obj(["title": str(), "format": str(enum: ["html", "markdown", "svg"]), "content": str()], required: ["title", "format", "content"])) { args, ctx in
            guard let root = ctx.liveStores.documentsRoot else { throw NativeLLMFailure(code: "invalid_document", message: "工作区文稿目录未配置") }
            guard let format = NativeDocumentFormat(rawValue: args["format"] as? String ?? "markdown") else { throw NativeLLMFailure(code: "invalid_document", message: "format 必须是 html、markdown 或 svg") }
            let doc = try NativeDocumentSandbox.write(title: args["title"] as? String ?? "", format: format, content: args["content"] as? String ?? "", documentsRoot: root)
            return .init(text: "已写入文稿 \(doc.title)，查看页 \(doc.viewerURL.lastPathComponent)。", details: ["kind": "weibei_document", "title": doc.title, "format": doc.format.rawValue, "path": doc.fileURL.path, "viewer": doc.viewerURL.path, "byteCount": doc.byteCount])
        },
        tool("delegate", "把一项子任务交给子智能体。子智能体有独立账本和工具子集。",
             obj(["task": str(), "capabilities": arr(str())], required: ["task"])) { args, ctx in
            guard let start = ctx.liveStores.startSubagent else { throw NativeLLMFailure(code: "delegate_unavailable", message: "子智能体未接线") }
            let r = await start(.init(task: args["task"] as? String ?? "", capabilities: .parse(args["capabilities"] as? [String] ?? ["hostTools"]), depth: 1))
            return .init(text: r.text, details: ["kind": "weibei_delegate", "ok": r.ok, "partial": r.partial, "toolTrace": r.toolTrace], isError: !r.ok)
        },
        tool("render_ui", "把一个 dshGenUI 互动片段立即穿插显示在当前回答中。",
             obj(["id": str(), "spec": ["type": "object"]], required: ["id", "spec"])) { args, _ in
            let req = (args["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), id: String
            if genuiIDRegex.firstMatch(in: req, range: NSRange(location: 0, length: (req as NSString).length)) != nil { id = req } else {
                id = req.isEmpty ? "view-\(UUID().uuidString.lowercased())" : "view-" + String(sha256Hex(Data(req.utf8)).prefix(16))
                WeiBeiLog.workspace.info("code=genui_id_normalized render_continued")
            }
            guard var spec = args["spec"] as? [String: Any] else { throw NativeLLMFailure(code: "invalid_genui", message: "互动界面缺少可显示的组件内容") }
            if spec["items"] == nil, spec["type"] is String { spec = ["items": [spec]] }
            guard let items = spec["items"] as? [Any], !items.isEmpty else { throw NativeLLMFailure(code: "invalid_genui", message: "互动界面没有可显示的组件") }
            if try JSONSerialization.data(withJSONObject: spec).count > 1_000_000 { WeiBeiLog.workspace.info("code=large_genui_spec render_continued") }
            return .init(text: "互动界面 \(id) 已接收，等待显示结果。", details: ["kind": "weibei_visualization", "id": id, "spec": spec])
        },
        tool("weibei_visual_asset", "按当前材料 assetID 读取本轮受控图像像素。",
             obj(["assetID": str()], required: ["assetID"])) { args, ctx in
            let assetID = args["assetID"] as? String ?? ""
            guard let asset = ctx.request.visualAssets.first(where: { $0.id == assetID }) else { throw NativeLLMFailure(code: "unknown_asset", message: "该 assetID 不是本轮可观察的当前材料图像") }
            let data = try Data(contentsOf: URL(fileURLWithPath: asset.filePath))
            guard !data.isEmpty, data.count <= 6_000_000 else { throw NativeLLMFailure(code: "asset_size", message: "当前材料图像必须是 1 到 6000000 字节的普通文件") }
            guard NativeVisualAssetMagic.matches(data, mediaType: asset.mediaType) else { throw NativeLLMFailure(code: "asset_format", message: "当前材料图像的真实格式与声明不一致") }
            return .init(text: "已读取当前材料图像 \(asset.id)；请只依据可见像素和本轮来源判断，不能把近似观察说成精确测量。", details: ["kind": "visual_asset_read", "assetID": asset.id, "mediaType": asset.mediaType, "sha256": sha256Hex(data), "byteCount": data.count], image: .init(mediaType: asset.mediaType, data: data))
        },
        hostTool("weibei_course_map", "列出材料与编号；scope=material 时列出该材料的页/章节位置。scopeID 省略时使用当前材料或课程。name 仅筛选材料名称。nextCursor 表示还有目录，可按需要续页。目录没有正文引用标签。",
                 obj(sourceScopeProps.merging(["name": str()]) { _, n in n }, required: ["scope"])) { args, ctx in
            let (scope, id) = try sourceScope(args, ctx)
            return .courseMap(scope: scope, scopeID: id, name: string(args["name"]), cursor: string(args["cursor"]), limit: try positiveCount(args["limit"], default: 40, maximum: 100))
        },
        hostTool("weibei_search_workspace", "在指定材料、课程或整个资料库的原文中查找连续文字，不区分大小写，不拆词。结果带命中页/章节、附近原文和引用标签。可换词或改变范围再查；nextCursor 表示还有结果，按需要续页。",
                 obj(sourceScopeProps.merging(["query": str(minLength: 1)]) { _, n in n }, required: ["query", "scope"])) { args, ctx in
            let (scope, id) = try sourceScope(args, ctx)
            guard let query = args["query"] as? String, !query.isEmpty else { throw NativeLLMFailure(code: "invalid_arguments", message: "查询文字不能为空") }
            return .workspaceSearch(query: query, scope: scope, scopeID: id, cursor: string(args["cursor"]), limit: try positiveCount(args["limit"], default: 20, maximum: 100))
        },
        hostTool("weibei_course_read", "按 itemID 读取连续原文。编号可来自当前位置、选区、目录或搜索。PDF 使用结果条目的 page（从1开始）；章节 location 使用返回的完整标识，同时传入时以 page 为准。未指定位置时从开头读。maximumCharacters 是本次正文额度，nextCursor 可用于按需续读。覆盖信息说明哪些页尚未取得正文。",
                 obj(["itemID": str(), "page": intSchema(min: 1), "location": str(), "cursor": str(), "maximumCharacters": intSchema(min: 1, max: 12_000)], required: ["itemID"])) { args, ctx in
            guard let id = string(args["itemID"]) else { throw NativeLLMFailure(code: "invalid_arguments", message: "读取需要材料编号") }
            let page = try args["page"].map { try positiveCount($0, default: 1, maximum: Int.max) }
            return .courseRead(itemID: resolveItemID(id, in: ctx), page: page, location: page == nil ? string(args["location"]) : nil, cursor: string(args["cursor"]), maximumCharacters: try positiveCount(args["maximumCharacters"], default: 12_000, maximum: 12_000))
        },
        hostTool("weibei_find_discussions", "查找历史聊天和原文旁的问答。当前对话能回答的追问直接承接上文。需要补齐缺失内容、回顾其他会话或核对原话时使用。省略 query 列出当前主会话及当前资料的相关讨论，按用户提问时间倒序。query 按文字查找，itemID 指定资料，allChats=true 查找其他会话。用返回的 id 读取实际问答。",
                 obj(["query": str(), "itemID": str(), "allChats": boolSchema])) { args, ctx in
            .discussionSearch(query: string(args["query"]), itemID: string(args["itemID"]).flatMap { ctx.aliases.itemID(for: $0) ?? $0 }, allChats: args["allChats"] as? Bool ?? false)
        },
        hostTool("weibei_read_discussion", "按聊天 id 读取真实问答，包括追问、修正和回答状态。返回的讨论引用标签可以用于回答，让用户点回具体问答；原资料仍可通过资料读取工具查看。",
                 obj(["chatID": str()], required: ["chatID"])) { args, _ in
            guard let raw = string(args["chatID"]), let id = UUID(uuidString: raw) else { throw NativeLLMFailure(code: "invalid_arguments", message: "需要返回结果中的聊天编号") }
            return .discussionRead(chatID: id)
        },
        hostTool("weibei_course_retry_failed_pdf_pages", "用户本轮明确要求重试或重新索引 PDF 失败页时使用。itemID 可来自当前位置、目录或搜索。后端仅在当前文件确有失败页时重建这些页的索引，不改原文件；普通搜索和普通问答不得调用。",
                 obj(["itemID": str()], required: ["itemID"])) { args, ctx in
            guard let id = string(args["itemID"]) else { throw NativeLLMFailure(code: "invalid_arguments", message: "重新索引失败页需要材料编号") }
            return .retryFailedPDFPages(itemID: resolveItemID(id, in: ctx))
        },
        hostTool("weibei_web_open", "读取用户本轮明确贴出、原生网页搜索返回，或已成功读取页面中真实链接指向的 HTTPS 网页。单次读取有字符预算；返回 nextCursor 时，必须原样传回 cursor 继续读取，直到 nextCursor 为空。",
                 obj(["url": str(), "cursor": str(), "maximumCharacters": intSchema()], required: ["url"])) { args, _ in
            let raw = (args["maximumCharacters"] as? Int) ?? (!(args["maximumCharacters"] is Bool) ? (args["maximumCharacters"] as? NSNumber)?.intValue : nil) ?? 12_000
            return .webOpen(url: string(args["url"]) ?? "", cursor: string(args["cursor"]), maximumCharacters: min(max(raw, 1_000), 20_000))
        },
        tool("weibei_read_learning_memory", "读取当前可用的全局或课程学习记忆、上次位置和课程知识档案。更新已有条目使用读取结果中的短别名，新建省略别名。", obj([:])) { _, ctx in
            var object = ctx.aliases.projectedLearningContext(ctx.request)
            object["availableUserEvidence"] = userEvidence(for: ctx)
            return .init(text: try sortedJSON(object), details: ["kind": "learning_memory", "memoryRevision": NSNumber(value: ctx.request.learningContext.memoryRevision)])
        },
        tool("weibei_update_learning_memory", "记录或更新学习记忆。未选课程时保存到全局，已选课程时保存到该课程。先读取记忆再更新，已有条目使用读取结果中的 memoryID 短别名，新建省略。每条含 kind、text、origin 和 evidence。origin 区分 userStatement（用户自述）、observed（用户实际作答）和 agentInference（推断）。evidence 必须是可用来源标签加逐字引用；用户证据标签见读取结果，当前提问可用 [用户：本轮]。助手讲解不能证明用户已掌握。",
             obj(["entries": arr(obj(["memoryID": str("读取结果中的 memoryID 短别名；新建时省略。"), "kind": str(enum: ["goal", "progress", "understood", "confusion", "nextStep", "summary", "preference"]), "text": str(), "origin": str(enum: ["userStatement", "observed", "agentInference"]), "evidence": str("真实来源标签加原文摘录，不得自行生成引文")], required: ["kind", "text", "origin", "evidence"]).object),
                  "resolutions": arr(obj(["memoryID": str("读取结果中的现有 memoryID 短别名。"), "text": str(), "evidence": str()], required: ["memoryID", "evidence"]).object)], required: ["entries"])) { args, ctx in
            let rawRes = args["resolutions"] as? [Any] ?? []
            for (i, raw) in rawRes.enumerated() where (raw as? [String: Any]).map({ string($0["memoryID"]) == nil }) == true {
                throw NativeLLMFailure(code: "invalid_arguments", message: "resolutions[\(i)].memoryID 必须是 weibei_read_learning_memory 返回的现有 id，不能为空，也不能自己编。")
            }
            guard let rev = ctx.lastReadMemoryRevision else { throw NativeLLMFailure(code: "read_required", message: "请先读取学习记忆，再提交更新。") }
            guard rev == ctx.request.learningContext.memoryRevision else { throw NativeLLMFailure(code: "revision_mismatch", message: "学习记忆已变化，请重新读取后更新。") }
            let details: [String: Any] = ["kind": "learning_update", "contextRevision": ctx.request.contextRevision, "memoryRevision": NSNumber(value: rev), "suggestedNext": [] as [String],
                                          "entries": try resolveAliases(in: args["entries"] as? [Any] ?? [], key: "memoryID", resolve: ctx.aliases.memoryID(for:)),
                                          "resolutions": try resolveAliases(in: rawRes, key: "memoryID", resolve: ctx.aliases.memoryID(for:))]
            guard let update = StudyAgentProposalDecoding.learningUpdate(from: details) else {
                throw NativeLLMFailure(code: "invalid_arguments", message: updateShapeError(details, label: "学习记忆", validKind: { LearningMemoryKind(rawValue: $0) != nil }, kindRule: "goal/progress/understood/confusion/nextStep/summary/preference", fallback: "学习记忆写入无法解析。期望 entries 每条含 kind 和 text；更新已有记忆时使用 weibei_read_learning_memory 返回的短别名。"))
            }
            for e in update.entries { try validateMemoryEvidence(e.evidence, origin: e.origin, kind: e.kind, context: ctx) }
            for r in update.resolutions { try validateMemoryEvidence(r.evidence, origin: .observed, kind: .progress, context: ctx) }
            return try await persistUpdate(update, details: details, persist: ctx.liveStores.persistLearningUpdate, unavailable: "当前无法保存学习记忆。", appliedKey: "appliedMemoryUpdate") {
                $0.memoryUpdate.map { appliedDict("memoryIDs", ids: $0.memoryIDs, summary: $0.summary, texts: $0.texts) }
            }
        },
        tool("weibei_course_profile_update", "把用户自述掌握状态写入课程知识档案。更新已有条目时使用读取结果中的 entryID 短别名；新建时省略 entryID。kind=concept，text 以「用户自述：」开头，checkpoint 用 userRequested。",
             obj(["checkpoint": str(enum: ["sectionCompleted", "topicCompleted", "crossSourceConnection", "beforeContextSwitch", "userRequested"]),
                  "entries": arr(obj(["entryID": str("读取结果中的 entryID 短别名；新建时省略。"), "kind": str(enum: ["concept"]), "text": str()], required: ["kind", "text"]).object), "removedEntryIDs": arr(str())], required: ["checkpoint"])) { args, ctx in
            guard ctx.request.projectScope.courseID != nil else { throw NativeLLMFailure(code: "missing_course", message: "当前没有课程，不能更新课程档案。") }
            guard let checkpoint = args["checkpoint"] as? String else { throw NativeLLMFailure(code: "invalid_arguments", message: "缺少参数 checkpoint") }
            let rawRemoved = (args["removedEntryIDs"] as? [String]) ?? (args["removedEntryIDs"] as? [Any])?.compactMap { $0 as? String } ?? []
            let removed = try rawRemoved.map { alias -> String in
                guard let id = ctx.aliases.profileID(for: alias) else { throw NativeLLMFailure(code: "invalid_arguments", message: "entryID 不属于当前课程档案") }
                return id
            }
            let details: [String: Any] = ["kind": "course_profile_update", "contextRevision": ctx.request.contextRevision, "profileRevision": NSNumber(value: ctx.request.courseProfile.revision),
                                          "checkpoint": checkpoint, "entries": try resolveAliases(in: args["entries"] as? [Any] ?? [], key: "entryID", resolve: ctx.aliases.profileID(for:)), "removedEntryIDs": removed]
            guard let update = StudyAgentProposalDecoding.courseProfileUpdate(from: details) else {
                throw NativeLLMFailure(code: "invalid_arguments", message: updateShapeError(details, label: "课程知识档案", validKind: { CourseKnowledgeProfileEntryKind(rawValue: $0) != nil }, kindRule: "concept，不要用 userStatement", fallback: "课程知识档案写入无法解析。期望 entries 每条含 kind=concept 和 text（以「用户自述：」开头）。"))
            }
            return try await persistUpdate(update, details: details, persist: ctx.liveStores.persistCourseProfileUpdate, unavailable: "当前无法保存课程档案。", appliedKey: "appliedProfileUpdate") {
                $0.profileUpdate.map { appliedDict("entryIDs", ids: $0.entryIDs, summary: $0.summary, texts: $0.texts) }
            }
        },
        tool("weibei_note_proposal", "整理笔记内容并交给魏碑执行。evidence 是字符串数组，每条须以当前材料、笔记或选区的真实来源标签开头。用户明确要求写进笔记时 userRequested=true；否则传 false，作为待确认建议。",
             obj(["markdown": str(), "evidence": arr(str()), "userRequested": boolSchema], required: ["markdown", "evidence", "userRequested"])) { args, ctx in
            let markdown = args["markdown"] as? String ?? "", evidence = (args["evidence"] as? [String])?.compactMap(\.trimmedNonEmpty) ?? (string(args["evidence"]).map { [$0] } ?? [])
            guard markdown.trimmedNonEmpty != nil, !evidence.isEmpty else { throw NativeLLMFailure(code: "empty_proposal", message: "笔记建议必须包含非空 Markdown 和至少一条证据") }
            return try await performProposal(.init(markdown: markdown, evidence: evidence, contextRevision: ctx.request.contextRevision, userRequested: args["userRequested"] as? Bool == true), perform: ctx.liveStores.performNoteProposal, unavailable: "当前无法提交笔记内容，尚未保存。", recordPersistedNote: true)
        },
        tool("weibei_relation_proposal", "关联本次提问所属课程内已保存的笔记与材料。noteItemID 使用读取结果或当前笔记提示中的短别名。用户明确要求关联时 userRequested=true，实际建立后返回结果；否则传 false，只保留待采用建议。笔记尚未落库时不要调用。",
             obj(["noteItemID": str(), "sourceItemID": str(), "userRequested": boolSchema], required: ["noteItemID", "sourceItemID", "userRequested"])) { args, ctx in
            guard let noteAlias = string(args["noteItemID"]), let noteID = ctx.aliases.itemID(for: noteAlias), let sourceAlias = string(args["sourceItemID"]) else {
                throw NativeLLMFailure(code: "invalid_arguments", message: "关联需要当前课程内已保存的笔记别名和材料编号。")
            }
            return try await performProposal(.init(noteItemID: noteID, sourceItemID: ctx.aliases.itemID(for: sourceAlias) ?? sourceAlias, contextRevision: ctx.request.contextRevision, userRequested: args["userRequested"] as? Bool == true), perform: ctx.liveStores.performRelationProposal, unavailable: "当前无法提交关联，尚未建立。", recordPersistedNote: false)
        },
    ]

    static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func sortedJSON(_ object: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self) }
    private static func appliedDict(_ idKey: String, ids: [UUID], summary: String, texts: [String]) -> [String: Any] { [idKey: ids.map { $0.uuidString.lowercased() }, "summary": summary, "texts": texts] }
    private static func userEvidence(for ctx: NativeToolExecutionContext) -> [String: String] { ctx.userEvidence.merging(["[用户：本轮]": ctx.request.question]) { _, new in new } }
    private static func tool(_ name: String, _ desc: String, _ schema: NativeJSONSchema, _ execute: @escaping @Sendable ([String: Any], NativeToolExecutionContext) async throws -> NativeToolExecutionResult) -> NativeToolDefinition { .init(name: name, description: desc, schema: schema, execute: execute) }
    private static func obj(_ props: [String: Any], required: [String] = []) -> NativeJSONSchema { .init(schema("object", ("properties", props), ("required", required.isEmpty ? nil : required))) }
    private static func arr(_ items: [String: Any]) -> [String: Any] { ["type": "array", "items": items] }
    private static func str(_ desc: String? = nil, enum values: [String]? = nil, minLength: Int? = nil) -> [String: Any] { schema("string", ("description", desc), ("enum", values), ("minLength", minLength)) }
    private static func intSchema(min: Int? = nil, max: Int? = nil) -> [String: Any] { schema("integer", ("minimum", min), ("maximum", max)) }
    private static func schema(_ type: String, _ extra: (String, Any?)...) -> [String: Any] { extra.reduce(into: ["type": type] as [String: Any]) { if let v = $1.1 { $0[$1.0] = v } } }
    private static func resolveItemID(_ id: String, in ctx: NativeToolExecutionContext) -> String { ctx.stateAliases?.itemID(for: id) ?? ctx.persistentAssetIDsByContextID[id] ?? id }
    private static func string(_ raw: Any?) -> String? { (raw as? String)?.trimmedNonEmpty }

    private static func persistUpdate<T>(_ update: T, details: [String: Any], persist: (@Sendable (T) async -> NativeStorePersistReceipt)?, unavailable: String, appliedKey: String, extract: (NativeStorePersistReceipt) -> [String: Any]?) async throws -> NativeToolExecutionResult {
        guard let persist else { throw NativeLLMFailure(code: "store_unavailable", message: unavailable) }
        let receipt = await persist(update)
        guard receipt.accepted, let applied = extract(receipt) else { return .init(text: try receiptText(receipt), isError: true) }
        var out = details
        out[appliedKey] = applied
        return .init(text: try receiptText(receipt), details: out)
    }

    private static func performProposal<T>(_ proposal: T, perform: (@Sendable (T) async -> NativeStorePersistReceipt)?, unavailable: String, recordPersistedNote: Bool) async throws -> NativeToolExecutionResult {
        guard let perform else { throw NativeLLMFailure(code: "store_unavailable", message: unavailable) }
        let receipt = await perform(proposal)
        var result = NativeToolExecutionResult(text: try receiptText(receipt), isError: !receipt.accepted)
        if recordPersistedNote, receipt.action?.state == .executed, let noteID = receipt.action?.targetItemID { result.details["persistedNote"] = StudyAgentPersistedNoteRef(itemID: noteID, title: receipt.message) }
        return result
    }

    private static func hostTool(_ name: String, _ desc: String, _ schema: NativeJSONSchema, _ makeRequest: @escaping @Sendable ([String: Any], NativeToolExecutionContext) throws -> StudyAgentHostToolRequest) -> NativeToolDefinition {
        tool(name, desc, schema) { args, ctx in
            guard let handler = ctx.hostToolHandler else { throw NativeLLMFailure(code: "no_host", message: "当前 Chat 没有可用的课程查询宿主") }
            let projected = ctx.aliases.projected(try await handler(try makeRequest(args, ctx)))
            var result = NativeToolExecutionResult(text: String(decoding: try JSONEncoder().encode(projected), as: UTF8.self), details: ["kind": name.replacingOccurrences(of: "weibei_", with: ""), "contextRevision": ctx.request.contextRevision])
            result.hostResult = projected
            return result
        }
    }

    private static func sourceScope(_ arguments: [String: Any], _ ctx: NativeToolExecutionContext) throws -> (StudyAgentSourceScope, String?) {
        guard let raw = string(arguments["scope"]), let scope = StudyAgentSourceScope(rawValue: raw) else { throw NativeLLMFailure(code: "invalid_arguments", message: "选择材料、课程或整个资料库的查询范围") }
        let current = scope == .material ? (ctx.request.selectionSources.first?.itemID ?? ctx.request.focus?.materialItemID ?? ctx.request.courseContext.items.first(where: \.isCurrentNote)?.id) : ctx.request.projectScope.courseID
        let id = string(arguments["scopeID"]).flatMap { ctx.aliases.itemID(for: $0) ?? $0 } ?? current
        guard scope == .library || id != nil else { throw NativeLLMFailure(code: "invalid_arguments", message: "当前没有这个范围的资料，请提供范围编号") }
        return (scope, scope == .library ? nil : id)
    }

    private static func positiveCount(_ raw: Any?, default fallback: Int, maximum: Int) throws -> Int {
        guard let raw else { return fallback }
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue > 0, n.doubleValue.rounded() == n.doubleValue, let v = Int(exactly: n.doubleValue) else { throw NativeLLMFailure(code: "invalid_arguments", message: "数量需要是正整数") }
        return min(v, maximum)
    }

    private static func receiptText(_ receipt: NativeStorePersistReceipt) throws -> String {
        var obj: [String: Any] = ["status": receipt.status.rawValue, "message": receipt.message]
        if let m = receipt.memoryUpdate { obj["memoryUpdate"] = ["summary": m.summary, "texts": m.texts] }
        if let p = receipt.profileUpdate { obj["profileUpdate"] = ["summary": p.summary, "texts": p.texts] }
        if let a = receipt.action {
            var action: [String: Any] = ["state": a.state.rawValue]
            if let t = a.targetItemID { action["targetItemID"] = t }
            if let s = a.sourceItemID { action["sourceItemID"] = s }
            obj["action"] = action
        }
        return try sortedJSON(obj)
    }

    private static func validateMemoryEvidence(_ evidence: String, origin: LearningMemoryOrigin, kind: LearningMemoryKind, context: NativeToolExecutionContext) throws {
        func quotes(_ label: String, _ text: String) -> Bool { evidence.hasPrefix(label) && (String(evidence.dropFirst(label.count)).trimmedNonEmpty.map(text.contains) ?? false) }
        if userEvidence(for: context).contains(where: { quotes($0.key, $0.value) }) { return }
        if origin == .agentInference, kind != .understood, context.request.knownSources.contains(where: { quotes($0.label, $0.excerpt) }) { return }
        throw NativeLLMFailure(code: "invalid_evidence", message: "证据必须逐字引用实际用户消息或已读取来源。自述、作答表现和已经掌握必须有用户原话，不能用助手讲解代替。")
    }

    private static func resolveAliases(in entries: [Any], key: String, resolve: (String) -> String?) throws -> [Any] {
        try entries.map { raw in
            guard var entry = raw as? [String: Any], let value = entry[key] as? String else { return raw }
            guard let trimmed = value.trimmedNonEmpty else {
                entry[key] = nil
                return entry
            }
            guard let id = resolve(trimmed) else { throw NativeLLMFailure(code: "invalid_arguments", message: "\(key) 不属于当前范围") }
            entry[key] = id
            return entry
        }
    }

    private static func updateShapeError(_ details: [String: Any], label: String, validKind: (String) -> Bool, kindRule: String, fallback: String) -> String {
        guard let rawEntries = details["entries"] as? [Any] else { return "\(label)写入无法解析：entries 必须是数组。" }
        let problems = rawEntries.enumerated().flatMap { i, raw -> [String] in
            guard let e = raw as? [String: Any] else { return ["entries[\(i)] 必须是对象"] }
            return (!validKind(e["kind"] as? String ?? "") ? ["entries[\(i)].kind 必须是 \(kindRule)"] : []) + (e["text"] as? String == nil ? ["entries[\(i)].text 必须是字符串"] : [])
        }
        return problems.isEmpty ? fallback : "\(label)写入无法解析：\(problems.joined(separator: "；"))。"
    }
}

/// User-facing activity details use selected fields, never whole tool payloads.
public enum NativeToolActivityPresentation {
    private static let staticDetails: [String: (String, String)] = ["render_ui": ("当前回答中的互动内容", "Interactive content in this answer"), "weibei_read_discussion": ("读取选定讨论中的真实问答", "Reading the selected discussion")]
    private static let staticSummaries: [String: (String, String)] = ["weibei_relation_proposal": ("关联建议已准备，尚未建立关系", "Link suggestion is ready and not applied yet"), "render_ui": ("互动内容已提交到当前回答", "Interactive content added to this answer"), "$web_search": ("搜索参数已回传，等待服务端结果", "Search sent, waiting for the service")]

    public static func activity(id: String, name: String, arguments: [String: Any], context: NativeToolExecutionContext, result: NativeToolExecutionResult? = nil, textOffset: Int? = nil) -> AgentToolActivity {
        let ui = context.request.language.text
        func text(_ k: String) -> String? { arguments[k] as? String }
        func short(_ v: String) -> String { String(v.prefix(240)) }
        func item(_ k: String) -> String {
            guard let id = text(k) else { return context.request.materialTitle.isEmpty ? ui("当前文稿", "Current document") : context.request.materialTitle }
            let p = context.persistentAssetIDsByContextID[id] ?? id
            return context.request.courseContext.items.first { $0.id == id || $0.id == p }?.title ?? context.request.projectScope.items.first { $0.itemID == p }?.title ?? ui("指定文稿", "Chosen document")
        }
        let scope = text("scope") == "library" ? ui("整个资料库", "Whole library") : text("scope") == "material" ? item("scopeID") : (context.request.projectScope.courseTitle ?? ui("当前课程", "Current course"))
        let entryText = (arguments["entries"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "；")
        let detail: String = if let pair = staticDetails[name] { ui(pair.0, pair.1) } else {
            switch name {
            case "load_skill": (text("id").flatMap { context.liveStores.skillRegistry.pack(named: $0)?.manifest.name } ?? ui("指定技能", "Chosen skill")) + (text("resource") == nil ? "" : ui(" · 参考指引", " · reference"))
            case "create_document": (text("title") ?? ui("新文稿", "New document")) + " · " + (text("format") ?? "markdown")
            case "delegate": text("task") ?? ui("子任务", "Subtask")
            case "weibei_visual_asset": context.request.materialTitle.isEmpty ? ui("当前文稿图像", "Current document image") : context.request.materialTitle + ui(" · 图像", " · image")
            case "weibei_course_map": scope + (text("name").map { " · " + $0 } ?? ui(" · 文稿目录", " · document list"))
            case "weibei_search_workspace": scope + " · “" + (text("query") ?? "") + "”"
            case "weibei_course_read": item("itemID") + ((arguments["page"] as? Int).map { ui(" · 第 \($0) 页", " · page \($0)") } ?? text("location").map { " · " + $0 } ?? (text("cursor") == nil ? ui(" · 从开头读取", " · from the start") : ui(" · 继续读取", " · continue reading")))
            case "weibei_find_discussions": (arguments["allChats"] as? Bool == true ? ui("全部对话", "All chats") : ui("当前相关讨论", "Related discussion")) + (text("query").map { " · “" + $0 + "”" } ?? "")
            case "weibei_web_open": text("url") ?? ui("指定网页", "Chosen page")
            case "weibei_course_retry_failed_pdf_pages": item("itemID") + ui(" · 识别失败的页面", " · pages that failed to read")
            case "weibei_read_learning_memory": (context.request.projectScope.courseTitle ?? ui("当前课程", "Current course")) + ui(" · 学习记忆与上次位置", " · study memory and last position")
            case "weibei_update_learning_memory", "weibei_course_profile_update": entryText.isEmpty ? ui("更新已记录的学习状态", "Updating recorded study status") : entryText
            case "weibei_note_proposal": (context.request.noteTitle.isEmpty ? ui("目标笔记", "Target note") : context.request.noteTitle) + " · " + (text("markdown") ?? "")
            case "weibei_relation_proposal": item("noteItemID") + " ↔ " + item("sourceItemID")
            case "$web_search": text("query") ?? ui("模型请求的网络搜索", "Web search requested by the model")
            default: ui("工具请求", "Tool request")
            }
        }
        var activity = AgentToolActivity(id: id, name: name, state: .running, detail: short(detail), textOffset: textOffset)
        guard let result else { return activity }
        activity.state = result.isError ? .failed : result.details["cancelled"] as? Bool == true ? .cancelled : .completed
        if result.isError || activity.state == .cancelled {
            if result.isError { WeiBeiLog.workspace.error("code=tool_failed name=\(name, privacy: .public) detail=\(WeiBeiLog.truncated(result.text), privacy: .public)") }
            activity.resultSummary = result.isError ? ui("未能完成", "Could not finish") : short(result.text)
            return activity
        }
        if let host = result.decodedHostResult {
            if name == "weibei_course_read", host.coverage?.first?.availability == "indexing" {
                activity.resultSummary = host.items.isEmpty
                    ? ui("图片文字仍在识别，暂未读到正文。可稍后重试。", "Image text recognition is still in progress. No text yet. Try again shortly.")
                    : ui("已读取部分正文，图片文字仍在后台识别。", "Read the available text. Image text recognition continues in the background.")
                return activity
            }
            let more = host.nextCursor == nil ? "" : ui(" · 还有内容可继续读取", " · more remains"), titles = host.items.map(\.item.title).filter { !$0.isEmpty }.prefix(3).joined(separator: "、")
            if name == "weibei_read_discussion" { activity.detail = short((host.discussions ?? []).map(\.title).joined(separator: "、")) }
            if name == "weibei_web_open" { activity.sourceURLs = host.webPages.map(\.url) }
            let hostSummary: String = switch name {
            case "weibei_course_map": ui("返回 \(host.items.count) 项", "Returned \(host.items.count) items") + more
            case "weibei_search_workspace": ui("本次返回 \(host.items.count) 条", "Returned \(host.items.count) matches") + more
            case "weibei_find_discussions": ui("找到 \(host.discussions?.count ?? 0) 段讨论", "Found \(host.discussions?.count ?? 0) discussions")
            case "weibei_read_discussion": ui("读取 \((host.discussions ?? []).reduce(0) { $0 + ($1.messages?.count ?? 0) }) 条消息", "Read \((host.discussions ?? []).reduce(0) { $0 + ($1.messages?.count ?? 0) }) messages")
            case "weibei_web_open": short(host.webPages.map(\.title).joined(separator: "、")) + " · 返回 \(host.webPages.reduce(0) { $0 + $1.text.count }) 字" + more
            case "weibei_course_retry_failed_pdf_pages": short(host.query)
            default: ui("返回 \(host.items.count) 段文稿", "Returned \(host.items.count) documents") + more
            }
            activity.resultSummary = titles.isEmpty ? hostSummary : hostSummary + " · " + short(titles)
            return activity
        }
        let bytes = result.details["byteCount"] as? Int ?? 0
        func visible(_ fallback: String) -> String { result.text.contains("{") ? fallback : short(result.text) }
        func remembered(_ key: String, waiting: String) -> String {
            guard let a = result.details[key] as? [String: Any] else { return waiting }
            if let s = (a["summary"] as? String)?.trimmedNonEmpty, !s.contains("{") { return short(s) }
            let n = (a["memoryIDs"] as? [String])?.count ?? (a["texts"] as? [String])?.count ?? (a["entryIDs"] as? [String])?.count ?? 0
            return n > 0 ? "已记住 \(n) 条" : waiting
        }
        let summary: String = if let pair = staticSummaries[name] { ui(pair.0, pair.1) } else {
            switch name {
            case "load_skill": result.details["alreadyLoaded"] as? Bool == true ? ui("本对话已加载，无需重复读取", "Already loaded in this chat") : ui("技能指引已加载", "Skill guidance loaded")
            case "weibei_read_learning_memory": ui("读取 \(context.request.learningContext.memories.count) 条学习记忆", "Read \(context.request.learningContext.memories.count) study memories")
            case "weibei_update_learning_memory": remembered("appliedMemoryUpdate", waiting: ui("更新已校验，等待保存", "Update checked, waiting to save"))
            case "weibei_course_profile_update": remembered("appliedProfileUpdate", waiting: ui("档案更新已校验，等待保存", "Profile update checked, waiting to save"))
            case "weibei_note_proposal": arguments["userRequested"] as? Bool == true ? ui("写入请求已登记，等待笔记保存回执", "Write requested, waiting for the note to save") : ui("建议已准备，尚未写入笔记", "Suggestion is ready and not in the note yet")
            case "create_document": ui("文稿已创建 · \(bytes) 字节", "Document created · \(bytes) bytes")
            case "delegate": (result.details["partial"] as? Bool == true ? ui("子任务部分完成 · ", "Subtask partly done · ") : ui("子任务已返回 · ", "Subtask returned · ")) + visible(ui("已返回", "Returned"))
            case "weibei_visual_asset": ui("文稿图像已读取 · \(bytes) 字节", "Document image read · \(bytes) bytes")
            default: visible(ui("已完成", "Done"))
            }
        }
        activity.resultSummary = summary
        return activity
    }
}
