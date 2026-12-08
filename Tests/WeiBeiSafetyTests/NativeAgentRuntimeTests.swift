import Foundation
import XCTest
@testable import WeiBeiCore

final class NativeAgentRuntimeTests: XCTestCase {
    func testLearningMemoryUpdateIsNotLimitedToTwelveEntries() async throws {
        let capture = StateUpdateCapture()
        let stores = NativeLiveStores(persistLearningUpdate: { update in
            await capture.record(update)
            return NativeStorePersistReceipt(
                status: .saved,
                message: "ok",
                memoryUpdate: AgentReplyMemoryUpdate(memoryIDs: [], summary: "已保存")
            )
        })
        var context = NativeToolExecutionContext(request: testRequest(), liveStores: stores)
        context.lastReadMemoryRevision = context.request.learningContext.memoryRevision
        let entries = (1...13).map { index in
            ["kind": "goal", "text": "目标 \(index)", "origin": "userStatement", "evidence": "[用户：本轮] 测试工具恢复"]
        }
        let data = try JSONSerialization.data(withJSONObject: ["entries": entries])
        let result = try await executeTool(
            "weibei_update_learning_memory",
            arguments: String(decoding: data, as: UTF8.self),
            callID: "memory",
            context: context
        )
        XCTAssertFalse(result.isError, result.text)
        let update = await capture.learningUpdate
        XCTAssertEqual(update?.entries.count, entries.count)
    }

    func testDamagedLedgerRetainsCompletedTurnsForTheNextQuestion() async throws {
        try await withTempDir("WeiBeiContinuingChat") { root in
            let ledgerRoot = root.appendingPathComponent("NativeAgent/Ledgers")
            let (file, damaged) = try writeDamagedLedger(under: ledgerRoot, chatID: "same-chat")
            let adapter = ScriptedLLMAdapter(chunks: stopChunks("第一轮回答"))
            let runtime = NativeStudyAgentRuntime(model: "mock", adapter: adapter, ledgerRoot: ledgerRoot, systemPromptText: "Answer.")
            var request = testRequest(question: "请记住这次的问题")
            request.projectScope.chatID = "same-chat"
            _ = try await runtime.respond(to: request, progress: nil)
            request.id = UUID()
            request.question = "接着刚才的问题"
            _ = try await runtime.respond(to: request, progress: nil)
            let messages = try XCTUnwrap(adapter.lastRequest).messages
            XCTAssertTrue(messages.contains { $0.role == .user && $0.content == "请记住这次的问题" })
            XCTAssertTrue(messages.contains { $0.role == .assistant && $0.content == "第一轮回答" })
            XCTAssertEqual(try Data(contentsOf: file), damaged)
        }
    }

    func testRuntimeAnswersWithDamagedHistoryWithoutOverwritingIt() async throws {
        try await withTempDir("WeiBeiDamagedLedger") { root in
            let request = testRequest()
            let ledgerRoot = root.appendingPathComponent("NativeAgent/Ledgers")
            let (file, damaged) = try writeDamagedLedger(under: ledgerRoot, chatID: request.id.uuidString.lowercased())
            let runtime = NativeStudyAgentRuntime(
                model: "mock",
                adapter: ScriptedLLMAdapter(chunks: stopChunks("当前问题的回答")),
                ledgerRoot: ledgerRoot,
                systemPromptText: "Answer the current question."
            )
            let reply = try await runtime.respond(to: request, progress: nil)
            XCTAssertEqual(reply.text, "当前问题的回答")
            XCTAssertEqual(try Data(contentsOf: file), damaged)
        }
    }

    func testLedgerWriteFailureKeepsProtocolHistoryInMemory() async throws {
        try await withTempDir("WeiBeiMemoryLedger") { root in
            let file = root.appendingPathComponent("NativeAgent/Ledgers/chat/ledger.jsonl")
            let ledger = try NativeAgentLedger(fileURL: file, allowsPersistenceFailure: true)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            try await appendEvent(to: ledger, type: .userMessage, turn: 1, text: "问题")
            try await appendEvent(to: ledger, type: .assistantMessage, turn: 1, text: "回答")
            let events = await ledger.allEvents()
            let messages = await ledger.deriveMessages()
            XCTAssertEqual(events.map(\.seq), [1, 2])
            XCTAssertEqual(messages.map(\.content), ["问题", "回答"])
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory))
            XCTAssertTrue(isDirectory.boolValue)
        }
    }

    func testAssistantAdvertisesDocumentCreationAndDelegationWhenAvailable() async throws {
        try await withTempDir("WeiBeiAssistantTools") { root in
            let adapter = ScriptedLLMAdapter(chunks: stopChunks())
            let runtime = NativeStudyAgentRuntime(
                model: "mock",
                adapter: adapter,
                ledgerRoot: root.appendingPathComponent("Ledgers"),
                systemPromptText: "Complete the user's task.",
                liveStores: NativeLiveStores(documentsRoot: root.appendingPathComponent("NativeAgent/Documents"))
            )
            _ = try await runtime.respond(to: testRequest(), progress: nil)
            let tools = try XCTUnwrap(adapter.lastRequest).tools.map(\.name)
            XCTAssertTrue(tools.contains("create_document"))
            XCTAssertTrue(tools.contains("delegate"))
        }
    }

    func testHeadinglessMarkdownUsesReadableBlocksForExactCourseRead() {
        let markdown = """
        第一段解释风险溢价和无风险收益之间的关系。

        第二段讨论投资组合分散化为什么不能消除系统风险。

        - 第三个块是一个独立列表
        - 它仍应作为同一阅读位置读取
        """

        let passages = CourseDocumentSearchIndex.markdownPassages(markdown)
        XCTAssertEqual(passages.map(\.location), ["markdown-block-0", "markdown-block-1", "markdown-block-2"])
        XCTAssertTrue(passages[1].title?.contains("第二段讨论") == true)

        let result = CourseDocumentSearchIndex.readMarkdown(markdown, location: "markdown-block-1")
        XCTAssertEqual(result.passages.map(\.location), ["markdown-block-1"])
        XCTAssertTrue(result.text?.contains("第二段讨论") == true)
        XCTAssertFalse(result.text?.contains("第一段解释") == true)

        let complex = """
        ---
        course: 投资学
        ---

        公式前的普通段落。

        $$
        ## 公式里的井号不是标题

        x + y = z
        $$

        - 列表第一项
        - 列表第二项

        > 引用块正文

        ```text
        $$ 代码围栏里的符号不是公式块
        ```

        $$a+b$$

        公式后的普通段落。
        """
        let complexPassages = CourseDocumentSearchIndex.markdownPassages(complex)
        XCTAssertEqual(complexPassages.map(\.location), (0..<7).map { "markdown-block-\($0)" })
        XCTAssertTrue(complexPassages[1].text.contains("公式里的井号不是标题"))
        XCTAssertTrue(complexPassages[4].text.contains("代码围栏里的符号"))
        XCTAssertEqual(complexPassages[5].text, "$$a+b$$\n\n")
        XCTAssertTrue(complexPassages[6].text.contains("公式后的普通段落"))
    }

    func testHeadinglessHTMLBlockLocationMapsToOnlyThatBody() {
        let html = """
        <html><body><main>
        <p>第一段正文足够长，用来验证网页阅读位置和后端正文索引保持一致。</p>
        <p>第二段正文也足够长，助手应只读取当前段而不是整篇网页。</p>
        </main></body></html>
        """

        let passages = CourseDocumentSearchIndex.htmlPassages(html).filter { $0.location.hasPrefix("html-block-") }
        XCTAssertEqual(passages.count, 2)
        XCTAssertTrue(passages.allSatisfy { $0.location.hasPrefix("html-block-") })
        XCTAssertTrue(passages[1].text.contains("第二段正文"))
        XCTAssertFalse(passages[1].text.contains("第一段正文"))
    }

    func testCourseReadUsesExplicitPageWithRedundantLocation() async throws {
        let recorder = ValueRecorder<StudyAgentHostToolRequest>()
        let context = NativeToolExecutionContext(request: testRequest(), hostToolHandler: { request in
            await recorder.set(request)
            return StudyAgentHostToolResult(query: "", items: [])
        })
        let result = try await executeTool(
            "weibei_course_read",
            arguments: #"{"itemID":"voting","page":4,"location":"page:4","maximumCharacters":10000}"#,
            callID: "read",
            context: context
        )
        XCTAssertFalse(result.isError, result.text)
        guard case let .courseRead(itemID, page, location, _, allowance) = await recorder.latest else {
            return XCTFail("没有把已知页码传给材料读取工具")
        }
        XCTAssertEqual(itemID, "voting")
        XCTAssertEqual(page, 4)
        XCTAssertNil(location)
        XCTAssertEqual(allowance, 10_000)
    }

    func testSelectionHistoryIncludesCompletedTurnsAndDiscussionCitationsReachTheModel() async throws {
        let root = tempURL("discussion-citations")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledgerRoot = root.appendingPathComponent("NativeAgent/Ledgers")
        let parentURL = ledgerRoot.appendingPathComponent("parent/ledger.jsonl")
        let parent = try NativeAgentLedger(fileURL: parentURL)
        for turn in 1...2 {
            try await appendCompletedTurn(to: parent, turn: turn, user: "主问题\(turn)", assistant: "主回答\(turn)")
            let prefixURL = ledgerRoot.appendingPathComponent("prefix-\(turn)/ledger.jsonl")
            try NativeAgentLedger.forkCompletedHistory(from: parentURL, to: prefixURL)
            let prefix = try NativeAgentLedger(fileURL: prefixURL)
            let inherited = await prefix.deriveMessages()
            XCTAssertEqual(inherited.map(\.content), (1...turn).flatMap { ["主问题\($0)", "主回答\($0)"] })
        }
        _ = try await parent.append { NativeSessionEvent(type: .turnStart, seq: $0, timeMS: $1, turn: 3) }
        _ = try await parent.append { NativeSessionEvent(type: .userMessage, seq: $0, timeMS: $1, turn: 3, text: "尚未完成的问题") }
        let childID = UUID()
        let discussionID = UUID()
        let messageID = UUID()
        try NativeAgentLedger.forkCompletedHistory(
            from: parentURL,
            to: ledgerRoot.appendingPathComponent("\(childID.uuidString.lowercased())/ledger.jsonl")
        )
        var source = AgentReplySource(itemID: nil, kind: .discussion, title: "公式的讨论", label: "", excerpt: "此前公式的实际解释")
        source.discussionID = discussionID
        source.messageID = messageID
        let discussionSource = source
        let adapter = ScriptedLLMAdapter { request, call in
            switch call {
            case 1:
                return .success(toolChunks(id: "find", name: "weibei_find_discussions"))
            case 2:
                return .success(toolChunks(
                    id: "read",
                    name: "weibei_read_discussion",
                    arguments: "{\"chatID\":\"\(discussionID.uuidString)\"}"
                ))
            default:
                let cited = request.messages.filter { $0.role == .tool }
                    .flatMap { NativeAgentSources.fromToolText($0.content) }.first
                return .success(stopChunks("结合刚才的解释继续：" + (cited?.label ?? "")))
            }
        }
        let runtime = NativeStudyAgentRuntime(
            model: "mock",
            adapter: adapter,
            ledgerRoot: ledgerRoot,
            systemPromptText: "学习助手",
            hostToolHandler: { request in
                switch request {
                case .discussionSearch:
                    return StudyAgentHostToolResult(query: "", items: [], discussions: [StudyAgentDiscussion(id: discussionID, title: "公式的讨论")])
                case let .discussionRead(id):
                    XCTAssertEqual(id, discussionID)
                    return StudyAgentHostToolResult(query: "", items: [], discussions: [
                        StudyAgentDiscussion(
                            id: id,
                            title: "公式的讨论",
                            messages: [StudyAgentDiscussionMessage(role: .assistant, completionState: .completed, source: discussionSource)]
                        ),
                    ])
                default:
                    return StudyAgentHostToolResult(query: "", items: [])
                }
            }
        )
        let request = testRequest(projectScope: StudyAgentProjectScope(kind: .global, chatID: childID.uuidString.lowercased()))
        let reply = try await runtime.respond(to: request)
        let firstMessages = try XCTUnwrap(adapter.firstRequest).messages
        XCTAssertEqual(Array(firstMessages.dropFirst(2).prefix(4)).map(\.content), ["主问题1", "主回答1", "主问题2", "主回答2"])
        XCTAssertFalse(firstMessages.contains { $0.content.contains("尚未完成的问题") })
        XCTAssertTrue(adapter.lastRequest?.messages.contains { $0.content.contains("此前公式的实际解释") } == true)
        XCTAssertEqual(reply.sources.first?.discussionID, discussionID)
        XCTAssertEqual(reply.sources.first?.messageID, messageID)
        let stillParent = await parent.deriveMessages()
        XCTAssertEqual(stillParent.last?.content, "尚未完成的问题")
    }

    func testReadAllowanceAndOnlyCitedLocationsSurvivePersistence() async throws {
        let headings = CourseDocumentSearchIndex.markdownPassages(
            "---\n# 文件头\n---\n\n```\n# 代码\n```\n\n$$\n# 公式\n$$\n\n#\n\n章节\n====\n\n## **末节**\n正文"
        ).filter { !$0.location.isEmpty }
        XCTAssertTrue(headings[0].text.contains("# 代码"))
        XCTAssertTrue(headings[0].text.contains("# 公式"))
        XCTAssertEqual(Array(headings.dropFirst()).map { $0.title ?? "" }, ["", "章节", "末节"])
        XCTAssertEqual(headings.map(\.location), ["markdown-preamble", "markdown-heading-0", "markdown-heading-1", "markdown-heading-2"])
        let registry = await makeBuiltinRegistry()
        let recorder = ValueRecorder<StudyAgentHostToolRequest>()
        let context = NativeToolExecutionContext(
            request: testRequest(question: "读取", contextRevision: "read"),
            hostToolHandler: { request in
                await recorder.set(request)
                return StudyAgentHostToolResult(query: "", items: [])
            }
        )
        _ = try await executeTool(
            "weibei_course_read",
            arguments: #"{"itemID":"note","location":"markdown-heading-91","maximumCharacters":37}"#,
            callID: "read",
            context: context,
            registry: registry
        )
        guard case let .courseRead(itemID, _, location, _, allowance) = await recorder.latest else {
            return XCTFail("没有读取原文")
        }
        XCTAssertEqual(itemID, "note")
        XCTAssertEqual(location, "markdown-heading-91")
        XCTAssertEqual(allowance, 37)

        var selectionContext = context
        selectionContext.request.focus = StudyAgentFocus(
            chatID: "chat", courseID: nil, materialItemID: "reader-material", materialTitle: "旁边材料",
            pageIndex: 16, sectionTitle: nil, sectionLocationID: nil, sectionOrdinal: nil,
            selectionText: nil, actionSource: "note"
        )
        selectionContext.request.selectionSources = [
            AgentReplySource(itemID: "selected-note", kind: .selection, title: "笔记选区", label: "", excerpt: "选区"),
        ]
        _ = try await executeTool("weibei_course_map", arguments: #"{"scope":"material"}"#, callID: "map", context: selectionContext, registry: registry)
        guard case let .courseMap(_, selectedID, _, _, _) = await recorder.latest else {
            return XCTFail("没有查看选区目录")
        }
        XCTAssertEqual(selectedID, "selected-note")

        let source = AgentReplySource(
            itemID: itemID, kind: .note, title: "长笔记", label: "", excerpt: "末节原文",
            sectionLocationID: location, sectionOrdinal: 92
        )
        let item = StudyAgentCourseItem(id: itemID, title: source.title, subtitle: "", kind: "markdown", role: "note", searchText: source.excerpt)
        let payload = StudyAgentHostToolResult(query: "", items: [
            StudyAgentHostToolItem(item: item, source: source),
            StudyAgentHostToolItem(
                item: item,
                source: AgentReplySource(itemID: "unrelated", kind: .material, title: "无关材料", label: "", excerpt: "无关片段", pageIndex: 16)
            ),
        ])
        XCTAssertEqual(payload.items.last?.page, 17)
        var result = NativeToolExecutionResult(text: String(decoding: try JSONEncoder().encode(payload), as: UTF8.self))
        var index = 0
        NativeAgentSources.attach(to: &result, name: "weibei_course_read", turn: 1, index: &index)
        let available = NativeAgentSources.fromToolText(result.text)
        XCTAssertTrue(NativeAgentSources.used(in: "尚未引用", available: available).isEmpty)
        let used = NativeAgentSources.used(in: "回答" + available[0].label, available: available)
        XCTAssertEqual(used.count, 1)
        let reopened = try JSONDecoder().decode([AgentReplySource].self, from: JSONEncoder().encode(used))
        XCTAssertEqual(reopened.first?.sectionLocationID, "markdown-heading-91")
        XCTAssertEqual(reopened.first?.sectionOrdinal, 92)
    }

    func testSSEFramingAndToolAssembly() throws {
        var framer = NativeSSEFramer()
        let lines = try framer.append(Data("data: {\"a\":1}\r\ndata: {\"b\":2}\n".utf8))
        XCTAssertEqual(lines, ["{\"a\":1}", "{\"b\":2}"])

        var assembler = NativeToolCallAssembler()
        assembler.apply(.toolCallDelta(index: 0, id: "c1", name: "weibei_search_workspace", argumentsDelta: "{\"query\":\"利率\",\"scope\":\"library\"}"))
        let calls = try assembler.completedCalls()
        XCTAssertEqual(calls.first?.name, "weibei_search_workspace")

        var incomplete = NativeToolCallAssembler()
        incomplete.apply(.toolCallDelta(index: 0, id: "c1", name: "weibei_search_workspace", argumentsDelta: "{\"query\":"))
        XCTAssertThrowsError(try incomplete.completedCalls())
    }

    func testLedgerRoundTripAndCloser() async throws {
        try await withTempLedger("native-test") { url, ledger in
            try await appendEvent(to: ledger, type: .userMessage, turn: 1, text: "hi")
            try await ledger.synthesizeCloserIfNeeded()
            let reloaded = try NativeAgentLedger(fileURL: url)
            let events = await reloaded.allEvents()
            let messages = await reloaded.deriveMessages()
            XCTAssertEqual(events.last?.type, .closer)
            XCTAssertEqual(messages.first?.content, "hi")
        }
    }

    func testLoopContinuesLedgerWithNextTurn() async throws {
        try await withTempLedger("native-multi-turn") { url, ledger in
            try await appendCompletedTurn(to: ledger, turn: 1, user: "第一问", assistant: "第一答")
            let lastSeq = (await ledger.allEvents()).last?.seq
            let previousSeq = try XCTUnwrap(lastSeq)

            let result = try await runLoop(
                request: testRequest(question: "第二问", contextRevision: "r2"),
                ledger: ledger,
                adapter: ScriptedLLMAdapter(chunks: stopChunks("第二答"))
            )

            let reloaded = try NativeAgentLedger(fileURL: url)
            let events = await reloaded.allEvents()
            let messages = await reloaded.deriveMessages()
            XCTAssertTrue(events.filter { $0.seq > previousSeq }.allSatisfy {
                $0.type == .environmentContext || $0.turn == 2
            })
            XCTAssertEqual(messages, [
                NativeModelMessage(role: .user, content: "第一问"),
                NativeModelMessage(role: .assistant, content: "第一答"),
                NativeModelMessage(role: .user, content: "第二问"),
                NativeModelMessage(role: .assistant, content: "第二答"),
            ])
            XCTAssertTrue(result.contentBlocks.isEmpty)
        }
    }

    func testSessionEnvironmentUpdatesOnlyWhenDateOrTimeZoneChangesAndSurvivesReload() async throws {
        try await withTempLedger("native-environment") { url, ledger in
            let adapter = ScriptedLLMAdapter(chunks: stopChunks())
            let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
            let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
            var utcCalendar = Calendar(identifier: .gregorian)
            utcCalendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
            let firstDate = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 9, day: 29, hour: 12)))
            let nextDate = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 12)))
            let first = NativeSessionEnvironment(now: firstDate, timeZone: shanghai)
            let nextDay = NativeSessionEnvironment(now: nextDate, timeZone: shanghai)
            let changedTimeZone = NativeSessionEnvironment(now: nextDate, timeZone: losAngeles)
            XCTAssertEqual(first.text, "当前日期：2026-09-29；本地时区：Asia/Shanghai（UTC+08:00）。")

            func run(_ question: String, environment: NativeSessionEnvironment, ledger: NativeAgentLedger) async throws {
                _ = try await runLoop(
                    request: testRequest(question: question),
                    ledger: ledger,
                    adapter: adapter,
                    systemPrompt: "固定系统提示",
                    environment: environment
                )
            }

            try await run("新会话", environment: first, ledger: ledger)
            try await run("同日继续", environment: first, ledger: ledger)
            let sameDayEvents = await ledger.allEvents()
            XCTAssertEqual(sameDayEvents.filter { $0.type == .environmentContext }.count, 1)

            try await run("跨天继续", environment: nextDay, ledger: ledger)
            try await run("切换时区", environment: changedTimeZone, ledger: ledger)
            let changedEvents = await ledger.allEvents()
            XCTAssertEqual(changedEvents.filter { $0.type == .environmentContext }.count, 3)

            let reopened = try NativeAgentLedger(fileURL: url)
            try await run("恢复会话", environment: changedTimeZone, ledger: reopened)
            let reopenedEvents = await reopened.allEvents()
            XCTAssertEqual(reopenedEvents.filter { $0.type == .environmentContext }.count, 3)
            let requests = adapter.requests
            XCTAssertEqual(requests.count, 5)
            XCTAssertTrue(requests.allSatisfy { $0.messages.first?.content == "固定系统提示" })
            let expected = [first, first, nextDay, changedTimeZone, changedTimeZone].map(\.modelMessage.content)
            XCTAssertEqual(requests.map { $0.messages[1].content }, expected)
            for (request, environmentText) in zip(requests, expected) {
                XCTAssertEqual(request.messages.filter { $0.content == environmentText }.count, 1)
            }
        }
    }

    // 连续追问、笔记确认和工具续跑只追加上下文，保留已经发给模型的完整前缀。
    func testRegenerationKeepsRealWritesAndReplacesHistoryAfterReload() async throws {
        try await withTempDir("native-regenerate") { root in
            let url = root.appendingPathComponent("NativeAgent/Ledgers/chat/ledger.jsonl")
            let ledger = try NativeAgentLedger(fileURL: url)
            try await appendEvent(to: ledger, type: .userMessage, turn: 1, text: "写入后解释")
            try await appendEvent(to: ledger, type: .assistantMessage, turn: 1, text: "被替换的旧回答")
            try await appendEvent(to: ledger, type: .toolCall, turn: 1, toolCallID: "saved", toolName: "weibei_note_proposal", argumentsJSON: "{}")
            try await appendEvent(
                to: ledger, type: .toolResult, turn: 1,
                text: #"{"status":"saved","action":{"targetItemID":"real-note"}}"#,
                toolCallID: "saved", toolName: "weibei_note_proposal"
            )
            try await appendEvent(to: ledger, type: .contextCompaction, summary: "被替换的旧回答", firstKeptSeq: 4)
            try await ledger.closeTurn(turn: 1, reason: .completed)

            let adapter = ScriptedLLMAdapter { request, _ in
                XCTAssertFalse(request.messages.contains { $0.content.contains("被替换的旧回答") })
                XCTAssertEqual(request.messages.filter { $0.content == "写入后解释" }.count, 1)
                XCTAssertTrue(request.messages.contains { $0.role == .tool && $0.content.contains("real-note") })
                let chunks = request.messages.contains { $0.toolCallID == "repeat" }
                    ? stopChunks("新的解释[选区：r1.1]")
                    : toolChunks(id: "repeat", name: "weibei_note_proposal")
                return .success(chunks)
            }
            var request = testRequest(
                question: "写入后解释",
                selectionSources: [AgentReplySource(itemID: "source", kind: .selection, title: "原始选区", label: "", excerpt: "选区原文")]
            )
            request.reusingLastUserMessage = true
            let reply = try await runLoop(request: request, ledger: ledger, adapter: adapter)
            XCTAssertEqual(reply.sources.first?.label, "[选区：r1.1]")
            let reopened = try NativeAgentLedger(fileURL: url)
            let messages = await reopened.deriveMessages()
            XCTAssertTrue(messages.contains { $0.content == "新的解释[选区：r1.1]" })
            XCTAssertFalse(messages.contains { $0.content.contains("被替换的旧回答") })
            let audit = await reopened.allEvents()
            XCTAssertEqual(audit.filter { $0.type == .userMessage }.count, 1)
            XCTAssertEqual(audit.filter { $0.type == .toolResult }.count, 2)
            let repeated = try XCTUnwrap(audit.first { $0.type == .toolResult && $0.toolCallID == "repeat" })
            XCTAssertFalse(repeated.isError)
            XCTAssertTrue(repeated.text?.contains("此前的操作已经完成") == true)
            XCTAssertTrue(audit.contains { $0.text == "被替换的旧回答" })
            request.reusingLastUserMessage = false
            request.question = "继续解释"
            _ = try await runLoop(
                request: request,
                ledger: reopened,
                adapter: ScriptedLLMAdapter(chunks: [.finish(reason: .stop, replayState: nil)], inspect: { request in
                    XCTAssertTrue(request.messages.contains { $0.content == "新的解释[选区：r1.1]" })
                    XCTAssertFalse(request.messages.contains { $0.content.contains("被替换的旧回答") })
                })
            )
        }
    }

    func testProvidersKeepTruncationPauseRefusalAndFinalText() throws {
        for (raw, expected) in [
            ("end_turn", NativeFinishReason.stop), ("tool_use", .toolCalls),
            ("max_tokens", .length), ("pause_turn", .paused), ("refusal", .refused),
        ] {
            let chunks = try AnthropicMessagesProvider.translate("{\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"\(raw)\"}}")
                + AnthropicMessagesProvider.translate(#"{"type":"message_stop"}"#)
            XCTAssertEqual(chunks.last, .finish(reason: expected, replayState: nil))
        }
        for (raw, expected) in [
            ("STOP", NativeFinishReason.stop), ("MAX_TOKENS", .length),
            ("SAFETY", .refused), ("MALFORMED_FUNCTION_CALL", .error),
        ] {
            let chunks = try GoogleGenerativeAIProvider.translate("{\"candidates\":[{\"finishReason\":\"\(raw)\"}]}")
            XCTAssertEqual(chunks.last, .finish(reason: expected, replayState: nil))
        }
        var textIndex = 0
        let chat = try OpenAIChatCompletionsProvider.translate(
            payload: #"{"choices":[{"delta":{"content":"最后一句"},"finish_reason":"length"}]}"#,
            textIndex: &textIndex
        )
        XCTAssertTrue(chat.contains(.textDelta(index: 0, text: "最后一句")))
        XCTAssertEqual(chat.last, .finish(reason: .length, replayState: nil))
        let responses = try OpenAIResponsesProvider.translate(
            #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"}}}"#
        )
        XCTAssertEqual(responses.last, .finish(reason: .length, replayState: nil))
        XCTAssertEqual(NativeLLMFailure(code: "length", message: "").asAgentFailureKind, .truncated)
        XCTAssertEqual(NativeLLMFailure(code: "paused", message: "").asAgentFailureKind, .paused)
    }

    func testPromptCachePrefixSurvivesToolStepsAndNewTurns() async throws {
        let root = tempURL("native-cache")
        defer { try? FileManager.default.removeItem(at: root) }
        let adapter = ScriptedLLMAdapter(family: "openai-responses") { _, call in
            .success(call == 1
                ? toolChunks(id: "memory-read", name: "weibei_read_learning_memory")
                : stopChunks("已读取"))
        }
        let runtime = NativeStudyAgentRuntime(model: "mock", adapter: adapter, ledgerRoot: root, systemPromptText: "固定系统提示")
        var request = testRequest(
            projectScope: StudyAgentProjectScope(kind: .global, chatID: "cache-chat"),
            contextRevision: "first-turn-revision"
        )
        XCTAssertNil(request.reasoningEffort)
        request.reasoningEffort = "high"
        _ = try await runtime.respond(to: request)
        XCTAssertTrue(adapter.requests.allSatisfy { $0.reasoningEffort == "high" })
        request.reasoningEffort = "medium"
        request.id = UUID()
        request.question = "关联刚刚确认的笔记"
        request.contextRevision = "second-turn-revision"
        request.confirmedNotes = [StudyAgentPersistedNoteRef(itemID: "confirmed-note", title: "确认的笔记")]
        _ = try await runtime.respond(to: request)

        let requests = adapter.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests.last?.reasoningEffort, "medium")
        let reasoning = OpenAIResponsesProvider.payload(for: requests[0])["reasoning"] as? [String: String]
        XCTAssertEqual(reasoning?["effort"], "high")
        for (previous, next) in zip(requests, requests.dropFirst()) {
            XCTAssertEqual(Array(next.messages.prefix(previous.messages.count)), previous.messages)
            XCTAssertEqual(next.tools.map(\.name), previous.tools.map(\.name))
            XCTAssertEqual(next.promptCacheKey, previous.promptCacheKey)
        }
        let first = try XCTUnwrap(requests.first)
        let last = try XCTUnwrap(requests.last)
        XCTAssertEqual(first.promptCacheKey, "cache-chat")
        XCTAssertEqual(OpenAIResponsesProvider.payload(for: last)["prompt_cache_key"] as? String, "cache-chat")
        let codex = OpenAIResponsesProvider(
            baseURL: URL(string: "https://chatgpt.com/backend-api/codex")!,
            accessToken: "test",
            chatgptBackend: true
        )
        XCTAssertEqual(codex.makeURLRequest(last).value(forHTTPHeaderField: "session-id"), "cache-chat")
        XCTAssertFalse(first.messages[0].content.contains("first-turn-revision"))
        XCTAssertFalse(last.messages[0].content.contains("second-turn-revision"))
        XCTAssertFalse(first.messages.contains { $0.content.contains("first-turn-revision") })
        XCTAssertFalse(last.messages.contains { $0.content.contains("second-turn-revision") })
        XCTAssertTrue(last.messages.contains { $0.content.contains("n1") })
        XCTAssertFalse(last.messages.contains { $0.content.contains("confirmed-note") })
        XCTAssertEqual(last.messages.last?.content, request.question)
        let ledger = try NativeAgentLedger(fileURL: root.appendingPathComponent("cache-chat/ledger.jsonl"))
        let persisted = await ledger.deriveMessages()
        XCTAssertEqual(Array(persisted.prefix(last.messages.count - 2)), Array(last.messages.dropFirst(2)))
        request.reasoningEffort = "low"
        request.projectScope = StudyAgentProjectScope(kind: .global, chatID: "another-chat")
        _ = try await runtime.respond(to: request)
        XCTAssertEqual(adapter.lastRequest?.promptCacheKey, "another-chat")
        XCTAssertEqual(adapter.lastRequest?.reasoningEffort, "low")
    }

    // 长工具链压缩到本轮内部后，仍能使用已确认笔记的短别名，且不向模型泄露修订号和真实编号。
    func testStepCompactionPreservesCurrentTurnContext() async throws {
        for recoverOverflow in [false, true] {
            let root = tempURL("native-step-context")
            defer { try? FileManager.default.removeItem(at: root) }
            let adapter = ScriptedLLMAdapter { request, call in
                if request.messages.first?.content == NativeContextCompaction.summarySystemPrompt {
                    return .success(stopChunks("已读取资料，继续处理。"))
                }
                if call == 1 {
                    return .success([
                        .toolCallDelta(index: 0, id: "read-memory", name: "weibei_read_learning_memory", argumentsDelta: "{}"),
                        .usage(NativeTokenUsage(inputTokens: 1_000)),
                        .finish(reason: .toolCalls, replayState: nil),
                    ])
                }
                if recoverOverflow && call == 2 {
                    return .failure(NativeLLMFailure(code: "context_length_exceeded", status: 400, message: "overflow"))
                }
                return .success(stopChunks())
            }
            let runtime = NativeStudyAgentRuntime(
                model: "mock",
                adapter: adapter,
                contextWindow: recoverOverflow ? nil : 1_024,
                ledgerRoot: root,
                systemPromptText: "固定提示"
            )
            var request = testRequest(
                projectScope: StudyAgentProjectScope(kind: .global, chatID: "step-context"),
                contextRevision: UUID().uuidString
            )
            request.confirmedNotes = [StudyAgentPersistedNoteRef(itemID: "confirmed-step-note", title: "已确认的笔记")]
            _ = try await runtime.respond(to: request)

            let last = try XCTUnwrap(adapter.lastRequest)
            let ledger = try NativeAgentLedger(fileURL: root.appendingPathComponent("step-context/ledger.jsonl"))
            let events = await ledger.allEvents()
            let checkpoint = try XCTUnwrap(events.first { $0.type == .contextCompaction })
            let user = try XCTUnwrap(events.first { $0.type == .userMessage })
            XCTAssertGreaterThan(try XCTUnwrap(checkpoint.firstKeptSeq), user.seq)
            for messages in [last.messages, await ledger.deriveMessages()] {
                XCTAssertFalse(messages.contains { $0.content.contains(request.contextRevision) })
                XCTAssertTrue(messages.contains { $0.content.contains(request.question) })
                XCTAssertTrue(messages.contains { $0.content.contains("n1") })
                XCTAssertFalse(messages.contains { $0.content.contains("confirmed-step-note") })
            }
            XCTAssertEqual(last.promptCacheKey, "step-context")
        }
    }

    func testStateToolSchemasUseAliasesAndExecutorStampsLiveRevisions() async throws {
        let memoryID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
        let profileID = "22222222-2222-4222-8222-222222222222"
        let noteID = "33333333-3333-4333-8333-333333333333"
        let liveLearning = StudyAgentLearningContext(memoryRevision: 19, memories: [makeMemory(memoryID, kind: .progress, text: "已读完第一节")])
        let liveProfile = StudyAgentCourseProfileContext(
            revision: 23,
            entries: [StudyAgentCourseProfileEntry(id: profileID, kind: "concept", text: "用户自述：已掌握边际分析")]
        )
        let capture = StateUpdateCapture()
        let stores = NativeLiveStores(
            learning: { liveLearning },
            profile: { liveProfile },
            persistLearningUpdate: { update in
                await capture.record(update)
                return NativeStorePersistReceipt(
                    status: .saved, message: "ok",
                    memoryUpdate: AgentReplyMemoryUpdate(memoryIDs: [memoryID], summary: "已更新")
                )
            },
            persistCourseProfileUpdate: { update in
                await capture.record(update)
                return NativeStorePersistReceipt(
                    status: .saved, message: "ok",
                    profileUpdate: AgentReplyProfileUpdate(entryIDs: [UUID(uuidString: profileID)!], summary: "已更新", texts: [])
                )
            },
            performRelationProposal: { proposal in
                await capture.record(proposal)
                return NativeStorePersistReceipt(status: .pending, message: "待采用")
            }
        )
        var request = testRequest(
            projectScope: StudyAgentProjectScope(
                kind: .course, chatID: "alias-chat", courseID: "course",
                items: [StudyAgentProjectItem(
                    itemID: noteID, title: "课堂笔记", kind: "markdown", role: "note",
                    relativePath: "课堂笔记.md", resolvedPath: "/tmp/课堂笔记.md",
                    entryIdentity: nil, targetIdentity: nil, isShared: false
                )]
            ),
            contextRevision: "live-context-revision"
        )
        request.learningContext = StudyAgentLearningContext(memoryRevision: 1)
        request.courseProfile = StudyAgentCourseProfileContext(revision: 2)
        let context = NativeToolExecutionContext(request: request, liveStores: stores)
        let registry = await makeBuiltinRegistry()

        let definitions = await registry.resolved(scope: .global)
        for name in ["weibei_update_learning_memory", "weibei_course_profile_update", "weibei_note_proposal", "weibei_relation_proposal"] {
            let definition = try XCTUnwrap(definitions.first { $0.name == name })
            let properties = try XCTUnwrap(definition.schema.object["properties"] as? [String: Any])
            XCTAssertNil(properties["contextRevision"], "\(name) 不应再要求模型回传上下文修订号")
            XCTAssertNil(properties["memoryRevision"])
            XCTAssertNil(properties["profileRevision"])
        }

        let read = try await executeTool("weibei_read_learning_memory", callID: "read", context: context, registry: registry)
        XCTAssertTrue(read.text.contains(#""memoryID":"m1""#))
        XCTAssertTrue(read.text.contains(#""entryID":"e1""#))
        XCTAssertFalse(read.text.contains(memoryID.uuidString.lowercased()))
        XCTAssertFalse(read.text.contains(profileID))
        XCTAssertFalse(read.text.contains("Revision"))

        var writable = context
        writable.lastReadMemoryRevision = (read.details["memoryRevision"] as? NSNumber)?.uint64Value
        _ = try await executeTool(
            "weibei_update_learning_memory",
            arguments: #"{"entries":[{"memoryID":"m1","kind":"progress","text":"进入第二节","origin":"agentInference","evidence":"[用户：本轮] 测试工具恢复"}]}"#,
            callID: "memory",
            context: writable,
            registry: registry
        )
        _ = try await executeTool(
            "weibei_course_profile_update",
            arguments: #"{"checkpoint":"userRequested","entries":[{"entryID":"e1","kind":"concept","text":"用户自述：已经掌握"}]}"#,
            callID: "profile",
            context: context,
            registry: registry
        )
        let capturedLearning = await capture.learningUpdate
        let learningUpdate = try XCTUnwrap(capturedLearning)
        XCTAssertEqual(learningUpdate.contextRevision, "live-context-revision")
        XCTAssertEqual(learningUpdate.memoryRevision, 19)
        XCTAssertEqual(learningUpdate.entries.first?.memoryID, memoryID.uuidString.lowercased())
        let capturedProfile = await capture.profileUpdate
        let profileUpdate = try XCTUnwrap(capturedProfile)
        XCTAssertEqual(profileUpdate.contextRevision, "live-context-revision")
        XCTAssertEqual(profileUpdate.profileRevision, 23)
        XCTAssertEqual(profileUpdate.entries.first?.entryID, profileID)

        let relation = try await executeTool(
            "weibei_relation_proposal",
            arguments: #"{"noteItemID":"n1","sourceItemID":"source","userRequested":false}"#,
            callID: "relation",
            context: context,
            registry: registry
        )
        let capturedRelation = await capture.relationProposal
        XCTAssertEqual(capturedRelation?.noteItemID, noteID)
        XCTAssertEqual(capturedRelation?.contextRevision, "live-context-revision")
        XCTAssertTrue(relation.text.contains("pending"))
    }

    func testNewNoteReceiptAliasCanBeUsedForRelationInSameTurn() async throws {
        let root = tempURL("new-note-alias")
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = StateUpdateCapture()
        let noteID = "44444444-4444-4444-8444-444444444444"
        let adapter = ScriptedLLMAdapter { request, _ in
            if request.messages.contains(where: { $0.toolCallID == "relation" }) {
                XCTAssertFalse(request.messages.contains { $0.content.contains(noteID) })
                XCTAssertTrue(request.messages.contains { $0.content.contains("n1") })
                return .success(stopChunks("已写入并关联"))
            }
            let wroteNote = request.messages.contains { $0.toolCallID == "note" }
            return .success(toolChunks(
                id: wroteNote ? "relation" : "note",
                name: wroteNote ? "weibei_relation_proposal" : "weibei_note_proposal",
                arguments: wroteNote
                    ? #"{"noteItemID":"n1","sourceItemID":"material","userRequested":true}"#
                    : #"{"markdown":"正文","evidence":["用户要求"],"userRequested":true}"#
            ))
        }
        let runtime = NativeStudyAgentRuntime(
            model: "mock",
            adapter: adapter,
            ledgerRoot: root,
            systemPromptText: "test",
            liveStores: NativeLiveStores(
                performNoteProposal: { _ in
                    NativeStorePersistReceipt(
                        status: .saved,
                        message: "已写入笔记",
                        action: AgentReplyAction(kind: .writeNote, state: .executed, targetItemID: noteID)
                    )
                },
                performRelationProposal: { proposal in
                    await capture.record(proposal)
                    return NativeStorePersistReceipt(status: .saved, message: "已建立关联")
                }
            )
        )
        let reply = try await runtime.respond(to: testRequest())
        let relation = await capture.relationProposal
        XCTAssertEqual(relation?.noteItemID, noteID)
        XCTAssertEqual(relation?.sourceItemID, "material")
        XCTAssertEqual(reply.text, "已写入并关联")
    }

    func testAliasesAreStableWithinScopeAndRejectIDsFromAnotherScope() async throws {
        let firstID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!
        let secondID = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!
        let thirdID = UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-cccccccccccc")!
        let firstMem = makeMemory(firstID, kind: .goal, text: "先学第一章", timestamp: 1)
        let secondMem = makeMemory(secondID, kind: .goal, text: "再学第二章", timestamp: 2)
        let thirdMem = makeMemory(thirdID, kind: .goal, text: "再学第二章", timestamp: 3)

        var request = testRequest()
        request.learningContext = StudyAgentLearningContext(memoryRevision: 7, memories: [secondMem, firstMem])
        let aliases = NativeStateAliases(request: request)
        XCTAssertEqual(aliases.memoryID(for: "m1"), firstID.uuidString.lowercased())
        XCTAssertEqual(aliases.memoryID(for: "m2"), secondID.uuidString.lowercased())

        var reordered = request
        reordered.learningContext = StudyAgentLearningContext(memoryRevision: 8, memories: [thirdMem, secondMem])
        let stableAliases = NativeStateAliases(request: reordered, persisted: aliases.persistedSnapshot)
        XCTAssertNil(stableAliases.memoryID(for: "m1"), "已删除对象的别名不能越界解析")
        XCTAssertEqual(stableAliases.memoryID(for: "m2"), secondID.uuidString.lowercased())
        XCTAssertEqual(stableAliases.memoryID(for: "m3"), thirdID.uuidString.lowercased())

        var otherScope = request
        otherScope.learningContext = StudyAgentLearningContext(memoryRevision: 1, memories: [secondMem])
        let isolatedAliases = NativeStateAliases(request: otherScope, reservedAliases: Set(aliases.persistedSnapshot.values))
        XCTAssertNil(isolatedAliases.memoryID(for: "m1"))
        XCTAssertNil(isolatedAliases.memoryID(for: "m2"))
        XCTAssertEqual(isolatedAliases.memoryID(for: "m3"), secondID.uuidString.lowercased())
        let registry = await makeBuiltinRegistry()

        for (callID, arguments, ctx, message) in [
            (
                "cross-scope",
                #"{"entries":[{"memoryID":"m2","kind":"goal","text":"越界","origin":"agentInference","evidence":"[用户：本轮] 测试工具恢复"}]}"#,
                NativeToolExecutionContext(request: otherScope, lastReadMemoryRevision: 1),
                "另一个作用域中不存在的短别名必须拒绝"
            ),
            (
                "raw-id",
                #"{"entries":[{"memoryID":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","kind":"goal","text":"绕过别名","origin":"agentInference","evidence":"[用户：本轮] 测试工具恢复"}]}"#,
                NativeToolExecutionContext(request: request, lastReadMemoryRevision: 7),
                "新调用不能用真实编号绕过短别名"
            ),
        ] {
            do {
                _ = try await executeTool("weibei_update_learning_memory", arguments: arguments, callID: callID, context: ctx, registry: registry)
                XCTFail(message)
            } catch let failure as NativeLLMFailure {
                XCTAssertEqual(failure.code, "invalid_arguments")
            }
        }
    }

    func testLoopPersistsGrowingProfileAliasesAndDoesNotReuseDeletedAlias() async throws {
        let root = tempURL("native-live-aliases")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileAliasStore()
        let firstAdapter = ScriptedLLMAdapter(steps: [
            toolChunks(id: "create-b", name: "weibei_course_profile_update", arguments: #"{"checkpoint":"userRequested","entries":[{"kind":"concept","text":"用户自述：B"}]}"#),
            toolChunks(id: "read-b", name: "weibei_read_learning_memory"),
            toolChunks(id: "delete-b", name: "weibei_course_profile_update", arguments: #"{"checkpoint":"userRequested","removedEntryIDs":["e1"]}"#),
            toolChunks(id: "create-c", name: "weibei_course_profile_update", arguments: #"{"checkpoint":"userRequested","entries":[{"kind":"concept","text":"用户自述：C"}]}"#),
            toolChunks(id: "read-c", name: "weibei_read_learning_memory"),
            stopChunks(),
        ])
        let firstRuntime = NativeStudyAgentRuntime(
            model: "mock",
            adapter: firstAdapter,
            ledgerRoot: root,
            systemPromptText: "学习助手",
            liveStores: NativeLiveStores(
                profile: { await store.snapshot() },
                persistCourseProfileUpdate: { await store.persist($0) }
            )
        )
        let request = testRequest(projectScope: StudyAgentProjectScope(kind: .course, chatID: "live-aliases", courseID: "course-a"))
        _ = try await firstRuntime.respond(to: request)

        let firstReadResults = try XCTUnwrap(firstAdapter.lastRequest).messages
            .filter { $0.role == .tool && $0.content.contains("\"courseProfile\"") }
        XCTAssertEqual(firstReadResults.count, 2)
        XCTAssertTrue(firstReadResults[0].content.contains("\"entryID\":\"e1\""))
        XCTAssertTrue(firstReadResults[0].content.contains("用户自述：B"))
        XCTAssertTrue(firstReadResults[1].content.contains("\"entryID\":\"e2\""))
        XCTAssertTrue(firstReadResults[1].content.contains("用户自述：C"))
        XCTAssertFalse(firstReadResults[1].content.contains("\"entryID\":\"e1\""))

        let ledger = try NativeAgentLedger(fileURL: root.appendingPathComponent("live-aliases/ledger.jsonl"))
        let ledgerEvents = await ledger.allEvents()
        let persisted = try XCTUnwrap(ledgerEvents.last(where: { $0.stateAliases != nil })?.stateAliases)
        XCTAssertEqual(persisted[ProfileAliasStore.firstID], "e1")
        XCTAssertEqual(persisted[ProfileAliasStore.secondID], "e2")

        let restoredAdapter = ScriptedLLMAdapter(steps: [
            toolChunks(id: "restored-read", name: "weibei_read_learning_memory"),
            stopChunks("恢复完成"),
        ])
        let restoredRuntime = NativeStudyAgentRuntime(
            model: "mock",
            adapter: restoredAdapter,
            ledgerRoot: root,
            systemPromptText: "学习助手",
            liveStores: NativeLiveStores(profile: { await store.snapshot() })
        )
        _ = try await restoredRuntime.respond(to: request)
        let restoredMessages = try XCTUnwrap(restoredAdapter.lastRequest).messages
        let restoredRead = try XCTUnwrap(restoredMessages.last {
            $0.role == .tool && $0.content.contains("\"courseProfile\"")
        })
        XCTAssertTrue(restoredRead.content.contains("\"entryID\":\"e2\""))
        XCTAssertFalse(restoredRead.content.contains(ProfileAliasStore.secondID))
    }

    func testLegacyStateHistoryProjectsToCurrentAliasesWithoutChangingStoredEvents() async throws {
        let memoryID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
        let unrelatedID = "55555555-5555-4555-8555-555555555555"
        try await withTempLedger("native-legacy-state") { _, ledger in
            try await appendEvent(to: ledger, type: .turnStart, turn: 1)
            try await appendEvent(to: ledger, type: .userMessage, turn: 1, text: "旧问题\n\n本轮 contextRevision 是 `legacy-r1`。所有写工具必须原样回传。")
            try await appendEvent(
                to: ledger, type: .toolCall, turn: 1,
                toolCallID: "legacy-update", toolName: "weibei_update_learning_memory",
                argumentsJSON: #"{"contextRevision":"legacy-r1","memoryRevision":3,"entries":[{"memoryID":"44444444-4444-4444-8444-444444444444","kind":"progress","text":"旧进度"}]}"#
            )
            try await appendEvent(
                to: ledger, type: .toolResult, turn: 1,
                text: #"{"contextRevision":"legacy-r1","memoryRevision":3,"memoryID":"44444444-4444-4444-8444-444444444444"}"#,
                toolCallID: "legacy-update", toolName: "weibei_update_learning_memory"
            )
            try await appendEvent(
                to: ledger, type: .assistantMessage, turn: 1,
                text: "已记录，编号是 \(memoryID.uuidString.lowercased())；用户讨论的 UUID 是 \(unrelatedID)"
            )
            try await appendEvent(
                to: ledger, type: .toolCall, turn: 1,
                toolCallID: "legacy-read", toolName: "weibei_course_read",
                argumentsJSON: #"{"itemID":"55555555-5555-4555-8555-555555555555"}"#
            )
            try await appendEvent(
                to: ledger, type: .toolResult, turn: 1,
                text: #"{"items":[{"item":{"id":"55555555-5555-4555-8555-555555555555","role":"material","title":"普通材料"}}]}"#,
                toolCallID: "legacy-read", toolName: "weibei_course_read"
            )
            try await ledger.closeTurn(turn: 1, reason: .completed)

            var request = testRequest()
            request.learningContext = StudyAgentLearningContext(memories: [makeMemory(memoryID, kind: .progress, text: "旧进度", evidence: "旧会话")])
            let projected = NativeStateAliases(request: request).projectedHistory(await ledger.deriveProjection())
            let projectedText = projected.messages.map(\.content).joined(separator: "\n")
            XCTAssertTrue(projectedText.contains("m1"))
            XCTAssertFalse(projectedText.contains(memoryID.uuidString.lowercased()))
            XCTAssertFalse(projectedText.contains("legacy-r1"))
            XCTAssertFalse(projectedText.contains("memoryRevision"))
            XCTAssertTrue(projectedText.contains(unrelatedID), "普通正文和非状态工具中的 UUID 必须原样保留")
            let readCall = projected.records.flatMap { $0.message.toolCalls ?? [] }.first { $0.id == "legacy-read" }
            XCTAssertTrue(try XCTUnwrap(readCall).arguments.contains(unrelatedID))
            let stored = await ledger.deriveMessages().map(\.content).joined(separator: "\n")
            XCTAssertTrue(stored.contains(memoryID.uuidString.lowercased()))
            XCTAssertTrue(stored.contains("legacy-r1"))
        }
    }

    // 缓存标记覆盖固定提示和最新消息，同时保留文字、图片和工具结果的内容与关联。
    func testAnthropicCacheBreakpointsPreserveMessageContent() throws {
        let image = NativeImagePart(mediaType: "image/png", data: Data([137, 80, 78, 71]))
        let endings = [
            NativeModelMessage(role: .user, content: "新问题"),
            NativeModelMessage(role: .user, content: "看这张图", images: [image]),
            NativeModelMessage(role: .tool, content: "读取结果", toolCallID: "read-1", images: [image]),
        ]
        for ending in endings {
            let request = NativeLLMRequest(model: "claude-test", messages: [
                NativeModelMessage(role: .system, content: "固定提示"),
                NativeModelMessage(role: .user, content: "上一问"),
                NativeModelMessage(role: .assistant, content: "上一答"),
                ending,
            ])
            let payload = AnthropicMessagesProvider.payload(for: request)
            let system = try XCTUnwrap((payload["system"] as? [[String: Any]])?.first)
            XCTAssertEqual(system["text"] as? String, "固定提示")
            XCTAssertEqual((system["cache_control"] as? [String: String])?["type"], "ephemeral")
            let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
            XCTAssertEqual(messages[0]["content"] as? String, "上一问")
            var blocks = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
            XCTAssertEqual((blocks.last?["cache_control"] as? [String: String])?["type"], "ephemeral")
            blocks[blocks.count - 1].removeValue(forKey: "cache_control")
            let content = try JSONSerialization.data(withJSONObject: blocks, options: [.sortedKeys])
            let text = String(decoding: content, as: UTF8.self)
            XCTAssertTrue(text.contains(ending.content))
            if !ending.images.isEmpty { XCTAssertTrue(text.contains(image.base64)) }
            if let callID = ending.toolCallID {
                XCTAssertEqual(blocks.first?["tool_use_id"] as? String, callID)
            }
        }
    }

    // 选区完整原文只经 selection 字段发送一次；Store 侧来源摘录截到 400 字，
    // 不得作为第二份（截断版）选文随 sources 重复注入。
    func testTurnContextSendsFullSelectionOnceWithoutTrimmedExcerpts() throws {
        let fullText = (0..<120).map { "选段原文第\($0)句" }.joined(separator: "，")
        let trimmed = String(fullText.prefix(400))
        let request = testRequest(selectionText: fullText)
        let source = AgentReplySource(itemID: "material-1", kind: .selection, title: "材料标题", label: "[选区：r1.1]", excerpt: trimmed)
        let context = try NativePromptAssembler.turnContext(for: request, selections: [source])
        XCTAssertTrue(context.contains(fullText), "完整选文必须随 selection 字段进入模型输入")
        XCTAssertTrue(context.contains(source.label), "选区来源标签仍随 sources 提供")
        XCTAssertEqual(
            context.components(separatedBy: trimmed).count, 2,
            "400 字摘录片段只能作为完整选文的一部分出现一次，不得再随 sources 重复"
        )
        let json = context.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        let reference = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let selection = try XCTUnwrap(reference["selection"] as? [String: Any])
        XCTAssertEqual(selection["text"] as? String, fullText)
        let sources = try XCTUnwrap(reference["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual((sources[0]["excerpt"] as? String)?.isEmpty, true)
    }

    // 能力行按服务商静态注入；nil（无法判定服务商）时不输出该段。
    func testWebiSystemPromptAppendsWebSearchCapabilityLine() {
        let enabled = NativePromptAssembler.webiSystemPrompt(bundledText: "固定提示", webSearchAvailable: true)
        XCTAssertTrue(enabled.contains("本服务提供原生网页搜索。"))
        XCTAssertFalse(enabled.contains("本服务不提供"))
        let disabled = NativePromptAssembler.webiSystemPrompt(bundledText: "固定提示", webSearchAvailable: false)
        XCTAssertTrue(disabled.contains("本服务不提供原生网页搜索；不能声称已搜索，需要外部核实时明确说明未联网。"))
        XCTAssertFalse(disabled.contains("本服务提供原生网页搜索。"))
        let unknown = NativePromptAssembler.webiSystemPrompt(bundledText: "固定提示", webSearchAvailable: nil)
        XCTAssertFalse(unknown.contains("原生网页搜索"))
    }

    // 四种接口重复发送同一上下文时，工具参数与请求字节不能因字典顺序漂移。
    func testProviderRequestEncodingIsStableForPromptCaching() async throws {
        let registry = await makeBuiltinRegistry()
        let tools = await registry.resolved(scope: .global)
        let prompt = NativePromptAssembler.webiSystemPrompt(bundledText: "固定提示")
        for tool in tools { XCTAssertFalse(prompt.contains(tool.description)) }
        let request = NativeLLMRequest(model: "test", messages: [
            NativeModelMessage(role: .system, content: prompt),
            NativeModelMessage(role: .user, content: "问题"),
        ], tools: tools)
        let encoders: [(NativeLLMRequest) throws -> URLRequest] = [
            OpenAIResponsesProvider(baseURL: URL(string: "https://api.openai.com/v1")!, accessToken: "test").makeURLRequest,
            OpenAIChatCompletionsProvider(apiKey: "test").makeURLRequest,
            AnthropicMessagesProvider(apiKey: "test").makeURLRequest,
            GoogleGenerativeAIProvider(apiKey: "test").makeURLRequest,
        ]
        func definitions(in object: Any) -> [[String: Any]] {
            if let values = object as? [Any] { return values.flatMap { definitions(in: $0) } }
            guard let value = object as? [String: Any] else { return [] }
            let own = value["name"] is String && value["description"] is String ? [value] : []
            return own + value.values.flatMap { definitions(in: $0) }
        }
        for encode in encoders {
            let bodies = try (0..<30).map { _ in try XCTUnwrap(encode(request).httpBody) }
            XCTAssertEqual(Set(bodies).count, 1)
            let encodedDefs = definitions(in: try JSONSerialization.jsonObject(with: bodies[0]))
            for tool in tools {
                let encoded = encodedDefs.filter { $0["name"] as? String == tool.name }
                XCTAssertEqual(encoded.count, 1)
                XCTAssertEqual(encoded.first?["description"] as? String, tool.description)
                XCTAssertNotNil(encoded.first?["parameters"] ?? encoded.first?["input_schema"])
            }
        }
    }

    // A streamed figure keeps its place between text, including an update to the same figure.
    func testVisualizationProgressAndFinalKeepTextOrderWhenFigureUpdates() async throws {
        let url = tempURL("native-figure-order", ext: "jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = try NativeAgentLedger(fileURL: url)
        let registry = await makeBuiltinRegistry()
        let capture = ValueRecorder<StudyAgentProgress>()
        let result = try await runLoop(
            request: testRequest(),
            ledger: ledger,
            registry: registry,
            adapter: ScriptedLLMAdapter(steps: [
                toolChunks(
                    id: "v1", name: "render_ui",
                    arguments: #"{"id":"figure","spec":{"items":[{"value":1}]}}"#,
                    prefix: [.textDelta(index: 0, text: "before")]
                ),
                toolChunks(
                    id: "v2", name: "render_ui",
                    arguments: #"{"id":"figure","spec":{"items":[{"value":2}]}}"#,
                    prefix: [.textDelta(index: 0, text: "after")]
                ),
                stopChunks("tail"),
            ]),
            liveStores: NativeLiveStores(displayVisualization: { visualization, blocks in
                await capture.append(.visualization(visualization, blocks))
                return NativeToolExecutionResult(text: "displayed")
            }),
            progress: { value in
                switch value {
                case .text, .visualization: await capture.append(value)
                default: break
                }
            }
        )
        let progress = await capture.all
        XCTAssertEqual(progress.count, 5)
        guard progress.count == 5,
              case let .visualization(first, firstBlocks) = progress[1],
              case let .visualization(updated, updatedBlocks) = progress[3] else {
            return XCTFail("Expected both figure publications between the text updates")
        }
        XCTAssertEqual(first.id, updated.id)
        let updatedSpec = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(updated.specJSON.utf8)) as? [String: Any])
        let items = try XCTUnwrap(updatedSpec["items"] as? [[String: Int]])
        XCTAssertEqual(items.first?["value"], 2)
        XCTAssertNotEqual(first.specJSON, updated.specJSON)
        XCTAssertEqual(progress[0], .text("before", [], []))
        XCTAssertEqual(firstBlocks, [.text("before"), .visualization(first)])
        XCTAssertEqual(progress[2], .text("beforeafter", [.text("before"), .visualization(first), .text("after")], []))
        XCTAssertEqual(updatedBlocks, [.text("before"), .visualization(updated), .text("after")])
        XCTAssertEqual(result.text, "beforeaftertail")
        XCTAssertEqual(result.contentBlocks, [.text("before"), .visualization(updated), .text("aftertail")])
        XCTAssertEqual(progress[4], .text(result.text, result.contentBlocks, []))
    }

    func testContextCompactionProjectionUsesOnlyLatestCheckpointAndKeepsToolPairs() async throws {
        try await withTempLedger("native-compaction-projection") { _, ledger in
            let firstTurnStart = try await appendCompletedTurn(to: ledger, turn: 1, user: "旧问题", assistant: "旧回答", step: 1)
            try await appendEvent(to: ledger, type: .contextCompaction, summary: "第一版摘要", firstKeptSeq: firstTurnStart.seq)

            let secondTurnStart = try await appendEvent(to: ledger, type: .turnStart, turn: 2)
            try await appendEvent(to: ledger, type: .userMessage, turn: 2, text: "保留的问题")
            try await appendEvent(to: ledger, type: .stepStart, turn: 2, step: 1)
            try await appendEvent(
                to: ledger, type: .assistantMessage, turn: 2, step: 1, text: "",
                usage: NativeTokenUsage(inputTokens: 70, outputTokens: 20, cacheReadTokens: 10)
            )
            try await appendEvent(
                to: ledger, type: .toolCall, turn: 2, step: 1,
                toolCallID: "lookup-1", toolName: "weibei_course_read", argumentsJSON: #"{"itemID":"material-1"}"#
            )
            try await appendEvent(
                to: ledger, type: .toolResult, turn: 2, step: 1,
                text: "材料正文", toolCallID: "lookup-1", toolName: "weibei_course_read"
            )
            try await appendEvent(to: ledger, type: .stepEnd, turn: 2, step: 1)
            try await appendEvent(to: ledger, type: .contextCompaction, summary: "第二版摘要", firstKeptSeq: secondTurnStart.seq)

            let events = await ledger.allEvents()
            let projection = await ledger.deriveProjection()
            let messages = projection.messages
            XCTAssertEqual(events.filter { $0.type == .contextCompaction }.count, 2)
            XCTAssertTrue(events.contains { $0.text == "旧问题" })
            XCTAssertTrue(events.contains { $0.text == "旧回答" })
            XCTAssertTrue(messages.first?.content.contains("第二版摘要") == true)
            XCTAssertFalse(messages.contains { $0.content.contains("第一版摘要") })
            XCTAssertFalse(messages.contains { $0.content == "旧问题" || $0.content == "旧回答" })
            XCTAssertTrue(messages.contains { $0.content == "保留的问题" })
            XCTAssertNotNil(messages.first { $0.toolCalls?.first?.id == "lookup-1" })
            XCTAssertEqual(messages.first { $0.role == .tool && $0.toolCallID == "lookup-1" }?.content, "材料正文")
            XCTAssertEqual(projection.latestUsage?.contextTokens, 100)
        }
    }

    func testContextCompactionCompletesSummaryCheckpointAndAnswerLoop() async throws {
        XCTAssertNil(NativeProviderRouting.contextWindow(provider: .custom, model: "gpt-4.1"))
        XCTAssertNil(NativeProviderRouting.contextWindow(provider: .githubCopilot, model: "gpt-4.1"))
        let strictBody = try XCTUnwrap(
            OpenAIChatCompletionsProvider(apiKey: "test")
                .makeURLRequest(NativeLLMRequest(model: "gpt-4.1", messages: []))
                .httpBody
        )
        let strictPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: strictBody) as? [String: Any])
        XCTAssertNil(strictPayload["stream_options"])

        let url = tempURL("native-compaction-loop", ext: "jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = try NativeAgentLedger(fileURL: url)
        for turn in 1...3 {
            _ = try await appendCompletedTurn(
                to: ledger,
                turn: turn,
                user: String(repeating: "用户历史\(turn)", count: 32),
                assistant: String(repeating: "回答历史\(turn)", count: 32),
                step: 1,
                usage: turn == 3 ? NativeTokenUsage(inputTokens: 24_000, outputTokens: 7_000, totalTokens: 31_000) : nil
            )
        }

        let counters = LockedCounters()
        let adapter = ScriptedLLMAdapter(contextWindow: 40_000) { request, _ in
            let isSummary = request.messages.first?.content == NativeContextCompaction.summarySystemPrompt
            if isSummary {
                return .success(stopChunks("保留用户纠正、材料位置和未完成问题。"))
            }
            let normalCall = counters.increment("normal")
            if normalCall == 1 {
                _ = counters.increment("overflow")
                return .failure(NativeLLMFailure(code: "context_length_exceeded", status: 400, message: "maximum context length exceeded"))
            }
            let endsWithoutFinish = normalCall == 3
            var chunks: [NativeStreamChunk] = [
                .usage(NativeTokenUsage(inputTokens: 4_000, outputTokens: 1_000, totalTokens: endsWithoutFinish ? 39_000 : 5_000)),
                .textDelta(index: 0, text: endsWithoutFinish ? "未完成" : "压缩后继续回答"),
            ]
            if !endsWithoutFinish {
                chunks.append(.finish(reason: .stop, replayState: nil))
            }
            return .success(chunks)
        }
        let environment = NativeSessionEnvironment(
            now: Date(timeIntervalSince1970: 1_798_560_000),
            timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        )
        let firstResult = try await runLoop(
            request: testRequest(question: "继续解释", contextRevision: "r4"),
            ledger: ledger,
            adapter: adapter,
            environment: environment
        )
        do {
            _ = try await runLoop(
                request: testRequest(question: "继续追问", contextRevision: "r5"),
                ledger: ledger,
                adapter: adapter,
                environment: environment
            )
            XCTFail("没有完成标记的回答必须失败")
        } catch let failure as NativeLLMFailure {
            XCTAssertEqual(failure.code, "incomplete")
        }

        let events = await ledger.allEvents()
        let requests = adapter.requests
        let summaryRequest = requests.first { $0.messages.first?.content == NativeContextCompaction.summarySystemPrompt }
        let answerRequest = requests.last { $0.messages.first?.content == "test" }
        let checkpoints = events.filter { $0.type == .contextCompaction }
        let proactiveCheckpointIndex = events.firstIndex { $0.type == .contextCompaction }
        let firstStepIndex = events.firstIndex { $0.type == .stepStart && $0.turn == 4 }
        let secondStepIndex = events.firstIndex { $0.type == .stepStart && $0.turn == 5 }
        let overflowCheckpointIndex = events.lastIndex { $0.type == .contextCompaction }
        XCTAssertEqual(firstResult.text, "压缩后继续回答")
        XCTAssertEqual(summaryRequest?.tools.count, 0)
        XCTAssertEqual(summaryRequest?.maxTokens, NativeContextCompaction.maximumSummaryTokens)
        XCTAssertEqual(summaryRequest?.reasoningEffort, "low")
        XCTAssertFalse(summaryRequest?.messages.contains { $0.content == environment.modelMessage.content } == true)
        XCTAssertEqual(checkpoints.count, 2)
        XCTAssertEqual(checkpoints.last?.summary, "保留用户纠正、材料位置和未完成问题。")
        XCTAssertNotNil(checkpoints.last?.firstKeptSeq)
        XCTAssertTrue(answerRequest?.messages.contains { $0.content.contains("保留用户纠正") } == true)
        XCTAssertTrue(answerRequest?.messages.contains { $0.content.contains("继续追问") } == true)
        XCTAssertEqual(answerRequest?.messages.filter { $0.content == environment.modelMessage.content }.count, 1)
        XCTAssertTrue(proactiveCheckpointIndex != nil && firstStepIndex != nil && proactiveCheckpointIndex! < firstStepIndex!)
        XCTAssertTrue(
            firstStepIndex != nil && overflowCheckpointIndex != nil && secondStepIndex != nil
                && firstStepIndex! < overflowCheckpointIndex!
                && overflowCheckpointIndex! < secondStepIndex!
        )
        XCTAssertEqual(counters.value("overflow"), 1)
        XCTAssertEqual(counters.value("normal"), 3)
        let incompleteAssistant = events.last { $0.type == .assistantMessage && $0.turn == 5 }
        XCTAssertEqual(incompleteAssistant?.text, "未完成")
        XCTAssertNil(incompleteAssistant?.usage)
    }

    func testCredentialPermissionsAndBackup() throws {
        let url = tempURL("native-cred-test", ext: "json")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("bak"))
        }
        let store = NativeAgentCredentialStore(fileURL: url)
        try store.upsert(NativeAgentCredentialRecord(provider: "deepseek", apiKey: "sk-test"))
        try store.upsert(NativeAgentCredentialRecord(provider: "deepseek", apiKey: "sk-test"))
        XCTAssertEqual(try store.posixPermissions(), 0o600)
        try Data("{".utf8).write(to: url, options: .atomic)
        XCTAssertEqual(try store.load()["deepseek"]?.apiKey, "sk-test")
    }

    func testLogoutScrubsBackupLeftover() async throws {
        let url = tempURL("native-logout", ext: "json")
        let backup = url.appendingPathExtension("bak")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: backup)
        }
        let store = NativeAgentCredentialStore(fileURL: url)
        try store.upsert(NativeAgentCredentialRecord(provider: "openai-codex", accessToken: "tok", refreshToken: "ref"))
        try store.upsert(NativeAgentCredentialRecord(provider: "openai-codex", accessToken: "tok-2", refreshToken: "ref-2"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockRevokeURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        try await NativeOpenAIOAuth.logout(from: store, session: session)
        XCTAssertFalse(try NativeOpenAIOAuth.leftoverCredentialExists(in: store))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testRegistryRejectsIncompleteJSON() async throws {
        do {
            _ = try await executeTool(
                "weibei_search_workspace",
                arguments: "{\"query\":\"利率\"",
                callID: "2",
                context: NativeToolExecutionContext(request: testRequest(question: "hello"))
            )
            XCTFail("incomplete JSON must be refused")
        } catch let failure as NativeLLMFailure {
            XCTAssertEqual(failure.code, "incomplete_tool_arguments")
        }
    }

    func testEveryRegisteredToolHasDetailsAndHonestOutcome() async throws {
        let registry = await makeBuiltinRegistry()
        let tools = await registry.resolved(scope: .global)
        let context = NativeToolExecutionContext(request: testRequest())
        let arguments: [String: Any] = [
            "query": "利率", "scope": "library", "title": "复习笔记", "page": 3,
            "markdown": "复习内容", "task": "整理章节", "url": "https://example.com",
            "entries": [["text": "已理解利率", "kind": "understood"]],
        ]
        for tool in tools {
            let start = NativeToolActivityPresentation.activity(id: "call", name: tool.name, arguments: arguments, context: context)
            XCTAssertFalse(start.detail?.isEmpty ?? true, tool.name)
            XCTAssertNotEqual(start.detail, context.request.language.text("工具请求", "Tool request"), "Registered tool missing presentation: \(tool.name)")
            let failure = NativeToolActivityPresentation.activity(
                id: "call", name: tool.name, arguments: arguments, context: context,
                result: .init(text: "读取被拒绝", isError: true)
            )
            XCTAssertEqual(failure.state, .failed)
            XCTAssertEqual(failure.resultSummary, context.request.language.text("未能完成", "Could not finish"))
            XCTAssertFalse(failure.resultSummary?.contains("{") == true)
            XCTAssertEqual(failure.detail, start.detail)
        }
        let cancelled = NativeToolActivityPresentation.activity(
            id: "call", name: "create_document", arguments: arguments, context: context,
            result: .init(text: "用户取消，未写入文件", details: ["cancelled": true])
        )
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertEqual(cancelled.resultSummary, "用户取消，未写入文件")
        for name in ["weibei_update_learning_memory", "weibei_course_profile_update"] {
            let queued = NativeToolActivityPresentation.activity(
                id: "call", name: name, arguments: arguments, context: context, result: .init(text: "已提交")
            )
            XCTAssertTrue(queued.resultSummary?.contains("等待保存") == true || queued.resultSummary?.localizedCaseInsensitiveContains("waiting") == true)
        }
        let host = StudyAgentHostToolResult(query: "利率", items: [], total: 50, nextCursor: "next")
        let search = NativeToolActivityPresentation.activity(
            id: "call", name: "weibei_search_workspace", arguments: arguments, context: context,
            result: .init(text: String(decoding: try JSONEncoder().encode(host), as: UTF8.self))
        )
        XCTAssertTrue(search.resultSummary?.contains("0") == true)
        XCTAssertTrue(search.resultSummary?.contains("本次返回") == true || search.resultSummary?.localizedCaseInsensitiveContains("returned") == true)
        XCTAssertFalse(search.resultSummary?.contains("50") == true, "Total hits are not returned hits")
        XCTAssertEqual(try JSONDecoder().decode(AgentToolActivity.self, from: JSONEncoder().encode(search)), search)
    }

    func testFailedToolSummaryOmitsRawJSON() {
        let context = NativeToolExecutionContext(request: testRequest())
        let failure = NativeToolActivityPresentation.activity(
            id: "call", name: "weibei_update_learning_memory", arguments: [:], context: context,
            result: .init(text: #"{"error":"rejected"}"#, isError: true)
        )
        XCTAssertEqual(failure.resultSummary, context.request.language.text("未能完成", "Could not finish"))
        XCTAssertFalse(failure.resultSummary?.contains("{") == true)
        let remembered = NativeToolActivityPresentation.activity(
            id: "call", name: "weibei_update_learning_memory", arguments: [:], context: context,
            result: .init(
                text: #"{"memoryIDs":["a","b"]}"#,
                details: ["appliedMemoryUpdate": ["memoryIDs": ["a", "b"], "summary": "{\"raw\":true}"]]
            )
        )
        XCTAssertEqual(remembered.resultSummary, "已记住 2 条")
        XCTAssertFalse(remembered.resultSummary?.contains("{") == true)
    }

    func testSearchDetailsSurviveStatusUpdates() throws {
        let started = try OpenAIResponsesProvider.translate(
            #"{"type":"response.output_item.added","item":{"type":"web_search_call","id":"search1","status":"in_progress","action":{"type":"search","queries":["Barcelona dressing room","Real Madrid dressing room"]}}}"#
        )
        guard case let .serverToolActivity(live) = started.first else { return XCTFail("Missing running activity") }
        XCTAssertEqual(live.state, .running)
        XCTAssertEqual(live.detail, "Barcelona dressing room · Real Madrid dressing room", "Available queries must be visible before completion")
        let chunks = try OpenAIResponsesProvider.translate(
            #"{"type":"response.output_item.done","item":{"type":"web_search_call","id":"search1","status":"completed","action":{"type":"search","queries":["Barcelona dressing room","Real Madrid dressing room"],"sources":[{"url":"https://example.com/story"}]}}}"#
        )
        guard case let .serverToolActivity(activity) = chunks.first else { return XCTFail("Missing activity") }
        XCTAssertEqual(activity.detail, "Barcelona dressing room · Real Madrid dressing room")
        XCTAssertEqual(activity.sourceURLs, ["https://example.com/story"])
        let merged = activity.merging(.init(id: activity.id, name: activity.name, state: .completed))
        XCTAssertEqual(merged, activity, "A status-only event must not erase the query or sources")
        XCTAssertEqual(try JSONDecoder().decode(AgentToolActivity.self, from: JSONEncoder().encode(merged)), activity)
    }

    func testServerWebActionsKeepTheirIdentityAcrossStatusEvents() throws {
        for (kind, name) in [("search", "$web_search"), ("open_page", "$web_open"), ("find_in_page", "$web_find")] {
            let event: [String: Any] = [
                "type": "response.output_item.done",
                "item": [
                    "type": "web_search_call", "id": "web1", "status": "completed",
                    "action": ["type": kind, "url": "https://example.com", "pattern": "桥长"],
                ],
            ]
            let chunks = try OpenAIResponsesProvider.translate(String(decoding: JSONSerialization.data(withJSONObject: event), as: UTF8.self))
            guard case let .serverToolActivity(activity) = chunks.first else { return XCTFail("Missing web activity") }
            XCTAssertEqual(activity.name, name)
            XCTAssertEqual(activity.detail, "桥长 · https://example.com")
            let merged = activity.merging(.init(id: activity.id, name: "$web_activity", state: .completed))
            XCTAssertEqual(merged.name, name)
            XCTAssertEqual(merged.detail, activity.detail)
        }
    }

    func testServerSearchLifecycleIncludesEmptyResultsAndFailure() throws {
        let start = try OpenAIResponsesProvider.translate(#"{"type":"response.web_search_call.in_progress","item_id":"search1"}"#)
        let done = try OpenAIResponsesProvider.translate(#"{"type":"response.output_item.done","item":{"type":"web_search_call","id":"search1","status":"completed","action":{"sources":[]}}}"#)
        XCTAssertEqual(start, [.serverToolActivity(.init(id: "search1", name: "$web_activity", state: .running))])
        XCTAssertEqual(done, [.serverToolActivity(.init(id: "search1", name: "$web_activity", state: .completed, sourceURLs: []))])
        let anthropicStart = try AnthropicMessagesProvider.translate(#"{"type":"content_block_start","content_block":{"type":"server_tool_use","name":"web_search","id":"search2"}}"#)
        let failed = try AnthropicMessagesProvider.translate(#"{"type":"content_block_start","content_block":{"type":"web_search_tool_result","tool_use_id":"search2","content":{"type":"web_search_tool_result_error","error_code":"too_many_requests"}}}"#)
        XCTAssertEqual(anthropicStart, [.blockStart(index: 0, blockType: .serverTool), .serverToolActivity(.init(id: "search2", name: "$web_search", state: .running))])
        XCTAssertEqual(failed, [.serverToolActivity(.init(id: "search2", name: "$web_search", state: .failed))])
        var assembler = NativeToolCallAssembler()
        for chunk in start + done + anthropicStart + failed { assembler.apply(chunk) }
        assembler.apply(.toolCallDelta(index: 0, id: "", name: nil, argumentsDelta: "{\"query\":\"news\"}"))
        XCTAssertTrue(try assembler.completedCalls().isEmpty, "Server searches must not be executed again locally")
    }

    func testMalformedToolArgumentsDoNotBlockValidSiblingOrCompletion() async throws {
        try await withTempLedger("native-mixed-tools") { _, ledger in
            let registry = NativeToolRegistry()
            await registry.register(NativeToolDefinition(
                name: "test_tool", description: "test", schema: NativeJSONSchema(["type": "object"]),
                execute: { _, _ in NativeToolExecutionResult(text: "ok") }
            ))
            let capture = ValueRecorder<AgentToolActivity>()
            let result = try await runLoop(
                request: testRequest(),
                ledger: ledger,
                registry: registry,
                adapter: makeToolRecoveryAdapter(toolChunks: [
                    .textDelta(index: 2, text: "先说明"),
                    .webSearchSource(url: "https://example.com/a"),
                    .webSearchSource(url: "https://example.com/b"),
                    .serverToolActivity(.init(id: "search2", name: "$web_search", state: .running)),
                    .textDelta(index: 2, text: "再说明"),
                    .serverToolActivity(.init(id: "search2", name: "$web_search", state: .completed)),
                    .toolCallDelta(index: 0, id: "bad", name: "test_tool", argumentsDelta: "{\"value\":"),
                    .toolCallDelta(index: 1, id: "good", name: "test_tool", argumentsDelta: "{}"),
                ], expectedToolResults: 2),
                progress: { if case let .toolActivity(activity) = $0 { await capture.append(activity) } }
            )
            let activities = await capture.all
            XCTAssertEqual(activities.map(\.textOffset), [3, 3, 3, 6, 6, 6, 6, 6])
            XCTAssertEqual(activities[2].merging(activities[3]).textOffset, 3)
            XCTAssertEqual(activities[1].sourceURLs, ["https://example.com/a", "https://example.com/b"])
            XCTAssertEqual(activities.map(\.id), ["1:server:sources", "1:server:sources", "1:server:search2", "1:server:search2", "1:bad", "1:bad", "1:good", "1:good"])
            XCTAssertEqual(activities.map(\.state), [.completed, .completed, .running, .completed, .running, .failed, .running, .completed])
            var message = AgentMessage(role: .assistant, text: result.text, source: nil)
            message.toolActivities = activities.filter { $0.state != .running }
            XCTAssertEqual(try JSONDecoder().decode(AgentMessage.self, from: JSONEncoder().encode(message)), message)
            let events = await ledger.allEvents()
            let toolResults = events.filter { $0.type == .toolResult }
            XCTAssertEqual(result.text, "先说明再说明完成")
            XCTAssertEqual(events.filter { $0.type == .toolCall }.map(\.toolCallID), ["bad", "good"])
            XCTAssertEqual(toolResults.map(\.toolCallID), ["bad", "good"])
            XCTAssertEqual(toolResults.map(\.isError), [true, false])
            XCTAssertEqual(toolResults.last?.text, "ok")
            XCTAssertEqual(events.last?.finishReason, .completed)
        }
    }

    func testThrownToolErrorBecomesResultAndLoopCompletes() async throws {
        try await withTempLedger("native-tool-error") { _, ledger in
            let registry = NativeToolRegistry()
            await registry.register(NativeToolDefinition(
                name: "failing_tool", description: "test", schema: NativeJSONSchema(["type": "object"]),
                execute: { _, _ in throw NativeLLMFailure(code: "tool_failed", message: "主动失败") }
            ))
            let result = try await runLoop(
                request: testRequest(),
                ledger: ledger,
                registry: registry,
                adapter: makeToolRecoveryAdapter(
                    toolChunks: [.toolCallDelta(index: 0, id: "failed", name: "failing_tool", argumentsDelta: "{}")],
                    expectedToolResults: 1
                )
            )
            let events = await ledger.allEvents()
            let toolResult = events.first { $0.type == .toolResult }
            XCTAssertEqual(result.text, "完成")
            XCTAssertEqual(toolResult?.toolCallID, "failed")
            XCTAssertEqual(toolResult?.text, "主动失败")
            XCTAssertEqual(toolResult?.isError, true)
            XCTAssertEqual(events.last?.finishReason, .completed)
        }
    }

    func testLoopCancelBalancesUnstartedTools() async throws {
        try await withTempLedger("native-cancel") { _, ledger in
            let registry = await makeBuiltinRegistry()
            let adapter = ScriptedLLMAdapter(chunks: toolChunks(
                id: "t1", name: "weibei_search_workspace", arguments: "{\"query\":\"利率\",\"scope\":\"library\"}"
            ))
            let loop = NativeAgentLoop()
            let request = testRequest(
                question: "利率是什么",
                projectScope: StudyAgentProjectScope(kind: .course, chatID: UUID().uuidString, courseID: UUID().uuidString)
            )
            await loop.cancel()
            do {
                _ = try await runLoop(loop: loop, request: request, ledger: ledger, registry: registry, adapter: adapter)
                XCTFail("cancelled loop should throw")
            } catch {
                let events = await ledger.allEvents()
                XCTAssertEqual(events.last?.type, .turnEnd)
                XCTAssertEqual(events.last?.finishReason, .cancelled)
            }
        }
    }

    func testLoopContinuesWhileTheModelStillRequestsTools() async throws {
        try await withTempLedger("native-long-tool-run") { _, ledger in
            let registry = await makeBuiltinRegistry()
            let adapter = ScriptedLLMAdapter { request, _ in
                let completed = request.messages.filter { $0.role == .tool }.count
                return .success(completed < 13
                    ? toolChunks(id: "t\(completed + 1)", name: "weibei_search_workspace", arguments: "{\"query\":\"利率\"}")
                    : stopChunks())
            }
            let result = try await runLoop(request: testRequest(question: "继续查利率"), ledger: ledger, registry: registry, adapter: adapter)
            let events = await ledger.allEvents()
            XCTAssertEqual(result.text, "完成")
            XCTAssertEqual(events.last?.type, .turnEnd)
            XCTAssertEqual(events.last?.finishReason, .completed)
        }
    }

    func testLoopSendsFullSelectionAndQuestionToModel() async throws {
        try await withTempLedger("native-context") { _, ledger in
            let selection = String(repeating: "保留完整段落，才能看清作者如何用事实、假设和反例推进论证。", count: 96)
            let question = String(repeating: "请结合选中文字说明上下文如何影响判断，并指出论证、转折与证据之间的关系。", count: 128)
            let adapter = ScriptedLLMAdapter(chunks: [.finish(reason: .stop, replayState: nil)], inspect: { request in
                let inputs = request.messages.filter { $0.role == .user }
                XCTAssertEqual(inputs.last?.content, question)
                XCTAssertTrue(inputs.contains { $0.content.contains(selection) })
                XCTAssertFalse(inputs.last?.content.contains("contextRevision") == true)
            })
            _ = try await runLoop(
                request: testRequest(question: question, selectionTitle: "课堂阅读节选", selectionText: selection),
                ledger: ledger,
                adapter: adapter
            )
        }
    }

    func testSearchedURLRemainsAvailableForCurrentRun() async throws {
        try await withTempLedger("native-web-once") { _, ledger in
            let registry = await makeBuiltinRegistry()
            let opened = ValueRecorder<String>()
            let freshURL = "https://example.com/fresh"
            let adapter = ScriptedLLMAdapter(family: "responses-mock", steps: [
                toolChunks(id: "open-1", name: "weibei_web_open", arguments: #"{"url":"https://example.com/fresh"}"#, prefix: [.webSearchSource(url: freshURL)]),
                toolChunks(id: "open-2", name: "weibei_web_open", arguments: #"{"url":"https://example.com/fresh"}"#),
                stopChunks(),
            ])
            _ = try await runLoop(
                request: testRequest(question: "搜索后打开结果"),
                ledger: ledger,
                registry: registry,
                adapter: adapter,
                hostToolHandler: { request in
                    if case let .webOpen(url, _, _) = request { await opened.append(url) }
                    return StudyAgentHostToolResult(query: "", items: [])
                }
            )
            let openedURLs = await opened.all
            XCTAssertEqual(openedURLs, [freshURL, freshURL])
        }
    }

    func testOpenedPageHrefBecomesAvailableForCurrentRun() async throws {
        try await withTempLedger("native-web-link") { _, ledger in
            let registry = await makeBuiltinRegistry()
            let opened = ValueRecorder<String>()
            let adapter = ScriptedLLMAdapter(family: "responses-mock", steps: [
                toolChunks(id: "linked-open-1", name: "weibei_web_open", arguments: #"{"url":"https://example.com/source"}"#, prefix: [.webSearchSource(url: "https://example.com/source")]),
                toolChunks(id: "linked-open-2", name: "weibei_web_open", arguments: #"{"url":"https://example.com/fake-script"}"#),
                toolChunks(id: "linked-open-3", name: "weibei_web_open", arguments: #"{"url":"https://example.com/evidence?from=page"}"#),
                stopChunks(),
            ])
            _ = try await runLoop(
                request: testRequest(question: "搜索后沿页面链接核对"),
                ledger: ledger,
                registry: registry,
                adapter: adapter,
                hostToolHandler: { request in
                    guard case let .webOpen(url, _, _) = request else {
                        return StudyAgentHostToolResult(query: "", items: [])
                    }
                    await opened.append(url)
                    let links = url == "https://example.com/source"
                        ? WeiBeiWebResearchClient.linkedHTTPSURLs(
                            in: #"""
                            <!-- <a href="/fake-comment">伪链接</a> -->
                            <script>const fake = '<a href="/fake-script">伪链接</a>';</script>
                            <style>.fake { content: '<a href="/fake-style">伪链接</a>'; }</style>
                            <a href="/evidence?from=page">证据</a>
                            """#,
                            relativeTo: URL(string: url)!
                        )
                        : []
                    return StudyAgentHostToolResult(
                        query: url,
                        items: [],
                        webPages: [StudyAgentWebPage(url: url, title: "页面", text: "正文", isTruncated: false, links: links)]
                    )
                }
            )
            let openedURLs = await opened.all
            XCTAssertEqual(openedURLs, ["https://example.com/source", "https://example.com/evidence?from=page"])
        }
    }

    func testChatCompletionsTranslation() throws {
        var index = 0
        let chunks = try OpenAIChatCompletionsProvider.translate(
            payload: #"{"choices":[{"delta":{"content":"利率"}}]}"#,
            textIndex: &index
        )
        XCTAssertEqual(chunks.first, .textDelta(index: 0, text: "利率"))
    }

    func testBundledGenuiSkillsLoadIdempotently() async throws {
        let root = try AgentResources.bundled().skillsURL
        let packs = try NativeSkillRegistry.load(from: root)
        let main = try XCTUnwrap(packs.pack(named: "genui"))
        let mainLineCount = main.body.trimmingCharacters(in: .newlines)
            .split(separator: "\n", omittingEmptySubsequences: false).count
        XCTAssertTrue((65...75).contains(mainLineCount), "主 GenUI 技能当前 \(mainLineCount) 行")
        XCTAssertNotNil(packs.pack(named: "genui-advanced"))
        XCTAssertNotNil(packs.pack(named: "socratic-questioning"))
        XCTAssertTrue(packs.catalogSummary().contains("genui-advanced"))

        let registry = await makeBuiltinRegistry(skillRoot: root)
        var context = NativeToolExecutionContext(request: testRequest(), liveStores: NativeLiveStores(skillRegistry: packs))
        for id in ["genui", "genui-advanced"] {
            let first = try await executeTool("load_skill", arguments: "{\"id\":\"\(id)\"}", callID: "\(id)-1", context: context, registry: registry)
            XCTAssertFalse(first.text.isEmpty)
            XCTAssertNotEqual(first.details["alreadyLoaded"] as? Bool, true)
            let loaded = try XCTUnwrap(first.details["loaded"] as? [String: Any])
            XCTAssertEqual(loaded["id"] as? String, id)
            context.loadedSkillIDs.insert(id)

            let second = try await executeTool("load_skill", arguments: "{\"id\":\"\(id)\"}", callID: "\(id)-2", context: context, registry: registry)
            XCTAssertEqual(second.details["alreadyLoaded"] as? Bool, true)
            XCTAssertLessThan(second.text.count, first.text.count)
        }
    }

    func testSkillRegistryRejectsMissingAdvancedGenuiPack() throws {
        let bundled = try AgentResources.bundled().skillsURL
        let root = tempURL("skills")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for id in ["genui", "socratic-questioning"] {
            try FileManager.default.copyItem(at: bundled.appendingPathComponent(id), to: root.appendingPathComponent(id))
        }
        XCTAssertThrowsError(try NativeSkillRegistry.load(from: root)) { error in
            XCTAssertEqual(error as? NativeAgentResourcesError, .missing("skill:genui-advanced"))
        }
    }

    func testProviderRoutingCoversCatalog() {
        let families: [(AgentProviderID, NativeProtocolFamily)] = [
            (.deepseek, .openaiResponses), (.xai, .openaiResponses), (.azureOpenAI, .openaiResponses),
            (.google, .googleGenerativeAI), (.googleVertex, .googleGenerativeAI),
            (.amazonBedrock, .openaiChatCompletions), (.githubCopilot, .openaiChatCompletions),
            (.cloudflareAIGateway, .openaiChatCompletions), (.cloudflareWorkersAI, .openaiChatCompletions),
        ]
        for (provider, family) in families {
            XCTAssertEqual(NativeProviderRouting.route(provider).family, family)
        }
        XCTAssertEqual(NativeProviderRouting.route(.deepseek).webSearch, .none)
        XCTAssertEqual(NativeProviderRouting.route(.deepseek).defaultModel, "deepseek-flash")
        XCTAssertEqual(NativeProviderRouting.route(.anthropic).webSearch, .anthropicTool)
        XCTAssertEqual(NativeProviderRouting.route(.google).webSearch, .googleGrounding)
        XCTAssertEqual(NativeProviderRouting.route(.githubCopilot).auth, .apiKey)
        XCTAssertEqual(NativeProviderRouting.route(.radius).auth, .apiKey)
        XCTAssertTrue(NativeProviderRouting.uncoveredProviders.isEmpty)
        XCTAssertEqual(AgentProviderID.githubCopilot.kind, .apiKey)
        XCTAssertEqual(AgentProviderID.radius.kind, .apiKey)
        XCTAssertEqual(AgentProviderID.subscriptionProviders, [.openaiCodex])
        let azureRoot = NativeProviderRouting.azureResponsesRoot(URL(string: "https://example.openai.azure.com")!)
        XCTAssertEqual(azureRoot.absoluteString, "https://example.openai.azure.com/openai/v1")
        let azureRequest = OpenAIResponsesProvider(
            baseURL: azureRoot, accessToken: "azure-key", usesAzureAPIKey: true, webSearchSupported: false
        ).makeURLRequest(NativeLLMRequest(model: "gpt-4.1", messages: []))
        XCTAssertEqual(azureRequest.value(forHTTPHeaderField: "api-key"), "azure-key")
        XCTAssertNil(azureRequest.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(azureRequest.url?.lastPathComponent, "responses")
    }

    func testWorkspaceSearchToolUsesExplicitCourseAndReportsEmptyHits() async throws {
        let (result, captured) = try await executeWorkspaceSearch(
            argumentsJSON: "{\"query\":\"利率\",\"scope\":\"course\",\"scopeID\":\"course-example\"}",
            callID: "w1",
            question: "我笔记里写过利率吗",
            contextRevision: "ws-default"
        )
        let decoded = try JSONDecoder().decode(StudyAgentHostToolResult.self, from: Data(result.text.utf8))
        XCTAssertTrue(decoded.items.isEmpty)
        XCTAssertEqual(decoded.webPages.count, 0)
        guard case let .workspaceSearch(query, scope, scopeID, cursor, _) = captured else {
            return XCTFail("expected workspaceSearch")
        }
        XCTAssertEqual(query, "利率")
        XCTAssertEqual(scope, .course)
        XCTAssertEqual(scopeID, "course-example")
        XCTAssertNil(cursor)
    }

    func testWorkspaceSearchToolUsesExplicitLibrary() async throws {
        let (_, captured) = try await executeWorkspaceSearch(
            argumentsJSON: "{\"query\":\"利率\",\"scope\":\"library\"}",
            callID: "w2",
            question: "我所有笔记里写过利率吗",
            contextRevision: "ws-cross"
        )
        guard case let .workspaceSearch(_, scope, scopeID, _, _) = captured else {
            return XCTFail("expected workspaceSearch")
        }
        XCTAssertEqual(scope, .library)
        XCTAssertNil(scopeID)
    }

    func testSessionTitleNormalizationRejectsGenericAndStripsDecorations() {
        XCTAssertEqual(NativeSessionTitle.normalizedTitle("  利率变化机制。"), "利率变化机制")
        XCTAssertEqual(NativeSessionTitle.normalizedTitle("# 标题：利率变化机制"), "利率变化机制")
        XCTAssertNil(NativeSessionTitle.normalizedTitle("新对话"))
        XCTAssertNil(NativeSessionTitle.normalizedTitle("New Chat"))
        XCTAssertTrue(NativeSessionTitle.shouldPropose(completedTurnCount: 1))
        XCTAssertFalse(NativeSessionTitle.shouldPropose(completedTurnCount: 0))
        XCTAssertTrue(NativeSessionTitle.shouldPropose(completedTurnCount: 2))
    }

    func testSessionTitleGenerateUsesFirstTurnWithoutTools() async {
        let adapter = ScriptedLLMAdapter(chunks: stopChunks("利率变化机制"))
        let title = await NativeSessionTitle.generate(
            adapter: adapter,
            model: "mock",
            question: "请帮我解释利率为什么变化",
            answer: "利率是资金的价格。"
        )
        XCTAssertEqual(title, "利率变化机制")
        XCTAssertNil(adapter.lastRequest?.maxTokens)
        XCTAssertTrue(adapter.lastRequest?.tools.isEmpty == true)
        XCTAssertEqual(adapter.lastRequest?.messages.first?.content, NativeSessionTitle.systemPrompt)
        XCTAssertTrue(adapter.lastRequest?.messages.last?.content.contains("请帮我解释利率为什么变化") == true)
    }

    func testNativeRuntimeRetriesSemanticTitleAfterFirstAttemptFails() async throws {
        let root = tempURL("native-title")
        defer { try? FileManager.default.removeItem(at: root) }
        let box = TitleCapture()
        let counters = LockedCounters()
        let adapter = ScriptedLLMAdapter { request, _ in
            let isTitle = request.messages.contains {
                $0.role == .system && $0.content == NativeSessionTitle.systemPrompt
            }
            if isTitle {
                let attempt = counters.increment("title")
                if attempt == 1 {
                    return .success([.finish(reason: .stop, replayState: nil)])
                }
                return .success(stopChunks("利率变化机制"))
            }
            let text = request.messages.contains { $0.role == .user && $0.content.contains("再举个例子") } ? "第二答" : "第一答"
            return .success(stopChunks(text))
        }
        let chatID = UUID().uuidString.lowercased()
        let runtime = NativeStudyAgentRuntime(
            model: "mock",
            adapter: adapter,
            ledgerRoot: root,
            systemPromptText: "you are webi",
            sessionTitleHandler: { box.add($0) }
        )
        let scope = StudyAgentProjectScope(kind: .global, chatID: chatID)
        let first = try await runtime.respond(to: testRequest(question: "请帮我解释利率为什么变化", projectScope: scope, contextRevision: "r1"))
        XCTAssertEqual(first.text, "第一答")
        let firstTitleDeadline = Date().addingTimeInterval(1)
        while counters.value("title") < 1 && Date() < firstTitleDeadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(box.snapshot())
        XCTAssertEqual(counters.value("title"), 1)

        _ = try await runtime.respond(to: testRequest(question: "再举个例子", projectScope: scope, contextRevision: "r2"))
        let title = await box.wait(timeout: 2)
        XCTAssertEqual(title, "利率变化机制")
        XCTAssertEqual(box.count, 1)
        XCTAssertEqual(counters.value("title"), 2)
    }

    func testVisualAssetMagicRejectsMismatchedBytes() {
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertTrue(NativeVisualAssetMagic.matches(png, mediaType: "image/png"))
        XCTAssertFalse(NativeVisualAssetMagic.matches(png, mediaType: "image/jpeg"))
        XCTAssertTrue(NativeVisualAssetMagic.matches(Data([0xFF, 0xD8, 0xFF, 0x01]), mediaType: "image/jpeg"))
        var webp = Data("RIFF".utf8)
        webp.append(contentsOf: [0, 0, 0, 0])
        webp.append(contentsOf: Data("WEBP".utf8))
        XCTAssertTrue(NativeVisualAssetMagic.matches(webp, mediaType: "image/webp"))
    }

    func testTurnLocationIsPersistedSeparatelyFromTheUserMessage() async throws {
        let url = tempURL("native-location", ext: "jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = try NativeAgentLedger(fileURL: url)
        let adapter = ScriptedLLMAdapter(chunks: stopChunks("在讲单利。"))
        _ = try await runLoop(
            request: testRequest(
                question: "这段什么意思",
                materialTitle: "利率讲义",
                focus: StudyAgentFocus(
                    chatID: "chat", courseID: nil, materialItemID: "material-rates", materialTitle: "利率讲义",
                    pageIndex: 11, sectionTitle: "单利", sectionLocationID: nil, sectionOrdinal: nil,
                    selectionText: nil, actionSource: "reader"
                )
            ),
            ledger: ledger,
            adapter: adapter
        )
        let outgoing = adapter.lastRequest?.messages.last { $0.role == .user }?.content ?? ""
        XCTAssertEqual(outgoing, "这段什么意思")
        XCTAssertEqual(NativeTurnLocation.displayPage(11), 12)
        let reference = await ledger.allEvents().first { $0.type == .turnContext }?.text ?? ""
        XCTAssertTrue(reference.contains("利率讲义"))
        XCTAssertTrue(reference.contains("12"))
        let logged = await ledger.deriveMessages().last { $0.role == .user }?.content ?? ""
        XCTAssertEqual(logged, outgoing)
    }

    func testVisualAssetPutsPixelsOnToolResult() async throws {
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 1, 2, 3])
        let file = tempURL("native-asset", ext: "png")
        try png.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let url = tempURL("native-visual", ext: "jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = try NativeAgentLedger(fileURL: url)
        let registry = await makeBuiltinRegistry()
        let adapter = ScriptedLLMAdapter(steps: [
            toolChunks(id: "a1", name: "weibei_visual_asset", arguments: "{\"assetID\":\"asset-1\"}"),
            stopChunks("图里没有可读文字。"),
        ])
        _ = try await runLoop(
            request: testRequest(
                question: "图里有什么",
                materialTitle: "示意图",
                visualAssets: [StudyAgentVisualAsset(id: "asset-1", filePath: file.path, mediaType: "image/png")]
            ),
            ledger: ledger,
            registry: registry,
            adapter: adapter
        )
        let followUp = try XCTUnwrap(adapter.lastRequest)
        let toolMessage = followUp.messages.first { $0.role == .tool }
        XCTAssertEqual(toolMessage?.images.count, 1)
        XCTAssertEqual(toolMessage?.images.first?.mediaType, "image/png")
        XCTAssertEqual(toolMessage?.images.first?.data.prefix(8), png.prefix(8))
        let events = await ledger.allEvents()
        XCTAssertEqual(events.first { $0.type == .toolResult }?.imageMediaType, "image/png")
        XCTAssertFalse(events.first { $0.type == .toolResult }?.imageBase64?.isEmpty ?? true)

        let anthropic = AnthropicMessagesProvider.payload(for: followUp)
        let anthropicMessages = anthropic["messages"] as? [[String: Any]] ?? []
        let toolResult = (anthropicMessages.last?["content"] as? [[String: Any]])?.first
        let toolContent = toolResult?["content"] as? [[String: Any]]
        XCTAssertTrue(toolContent?.contains { $0["type"] as? String == "image" } == true)

        let output = OpenAIResponsesProvider.assembleInput(followUp.messages).input
        let toolOutput = output.last?["output"] as? [[String: Any]]
        XCTAssertTrue(toolOutput?.contains { $0["type"] as? String == "input_image" } == true)

        let gemini = GoogleGenerativeAIProvider.payload(for: followUp)
        let contents = gemini["contents"] as? [[String: Any]] ?? []
        let lastParts = contents.last?["parts"] as? [[String: Any]] ?? []
        XCTAssertTrue(lastParts.contains { $0["inline_data"] != nil })

        let chatParts = OpenAIChatCompletionsProvider.imageParts(toolMessage?.images ?? [], caption: "")
        XCTAssertEqual(chatParts.first?["type"] as? String, "image_url")
    }

    func testGeminiSameToolCallsKeepDistinctIDs() throws {
        let raw = """
        {"responseId":"resp-1","candidates":[{"content":{"parts":[
          {"functionCall":{"name":"weibei_course_read","args":{"page":31}}},
          {"functionCall":{"name":"weibei_course_read","args":{"page":32}}}
        ]},"finishReason":"STOP"}]}
        """
        let chunks = try GoogleGenerativeAIProvider.translate(raw)
        let ids = chunks.compactMap { chunk -> String? in
            if case let .toolCallDelta(_, id, _, _) = chunk { return id }
            return nil
        }
        XCTAssertEqual(ids, ["resp-1#0", "resp-1#1"])

        let request = NativeLLMRequest(model: "gemini-2.5-flash", messages: [
            NativeModelMessage(
                role: .assistant,
                content: "",
                toolCalls: [
                    NativeToolCall(id: "resp-1#0", name: "weibei_course_read", arguments: "{\"page\":31}"),
                    NativeToolCall(id: "resp-1#1", name: "weibei_course_read", arguments: "{\"page\":32}"),
                ]
            ),
            NativeModelMessage(role: .tool, content: "第31页", toolCallID: "resp-1#0"),
            NativeModelMessage(role: .tool, content: "第32页", toolCallID: "resp-1#1"),
        ])
        let contents = GoogleGenerativeAIProvider.payload(for: request)["contents"] as? [[String: Any]] ?? []
        let calls = (contents[0]["parts"] as? [[String: Any]] ?? []).compactMap { $0["functionCall"] as? [String: Any] }
        let responses = (contents[1]["parts"] as? [[String: Any]] ?? []).compactMap { $0["functionResponse"] as? [String: Any] }
        XCTAssertEqual(calls.compactMap { $0["id"] as? String }, ["resp-1#0", "resp-1#1"])
        XCTAssertEqual(calls.compactMap { $0["name"] as? String }, ["weibei_course_read", "weibei_course_read"])
        XCTAssertEqual(responses.compactMap { $0["id"] as? String }, ["resp-1#0", "resp-1#1"])
        XCTAssertEqual(responses.compactMap { $0["name"] as? String }, ["weibei_course_read", "weibei_course_read"])
        XCTAssertEqual(contents[1]["role"] as? String, "user")
    }

    func testResponsesToolFollowUpKeepsCallNextToItsOutput() {
        let input = OpenAIResponsesProvider.assembleInput([
            NativeModelMessage(role: .user, content: "解释一下"),
            NativeModelMessage(
                role: .assistant,
                content: "我先读一下这页。",
                toolCalls: [NativeToolCall(id: "call_1", name: "weibei_course_read", arguments: "{}")]
            ),
            NativeModelMessage(role: .tool, content: "页内容", toolCallID: "call_1"),
        ]).input
        let kinds = input.map { item -> String in
            if let type = item["type"] as? String { return type }
            return item["role"] as? String ?? ""
        }
        XCTAssertEqual(kinds, ["user", "assistant", "function_call", "function_call_output"])
    }

    func testLiveModelListURLAndIDParsing() throws {
        XCTAssertEqual(
            try AgentModelListService.resolvedModelsURL(base: "https://api.deepseek.com").absoluteString,
            "https://api.deepseek.com/v1/models"
        )
        XCTAssertEqual(
            try AgentModelListService.resolvedModelsURL(base: "https://api.groq.com/openai/v1").absoluteString,
            "https://api.groq.com/openai/v1/models"
        )
        XCTAssertEqual(
            AgentModelListService.coerceModelIDs([["id": "models/gemini-2.5-flash"]], stripPrefix: "models/"),
            ["gemini-2.5-flash"]
        )
        let strategies: [(AgentProviderID, ModelListStrategy)] = [
            (.deepseek, .openAICompatible(base: "https://api.deepseek.com")),
            (.githubCopilot, .githubCopilot),
            (.radius, .openAICompatible(base: "https://radius.pi.dev")),
            (.amazonBedrock, .openAICompatible(base: "https://bedrock-runtime.us-east-1.amazonaws.com/openai/v1")),
        ]
        for (provider, expected) in strategies {
            XCTAssertEqual(
                NativeProviderRouting.modelListStrategy(provider: provider, baseURL: NativeProviderRouting.route(provider).baseURL),
                expected
            )
        }
        XCTAssertEqual(
            AgentModelListService.publisherModelIDs([["name": "publishers/google/models/gemini-2.5-flash"]]),
            ["gemini-2.5-flash"]
        )
    }

    func testCopilotSessionUsesProxyHostAndRequiredHeaders() throws {
        let fallback = NativeCopilotSession.resolved(githubToken: "gho_user", exchangeJSON: nil)
        XCTAssertEqual(fallback.token, "gho_user")
        XCTAssertEqual(fallback.baseURL, NativeCopilotSession.individualBaseURL)

        let viaProxy = NativeCopilotSession.resolved(
            githubToken: "gho_user",
            exchangeJSON: ["token": "tid=session", "proxy-ep": "copilot.example.internal"]
        )
        XCTAssertEqual(viaProxy.token, "tid=session")
        XCTAssertEqual(viaProxy.baseURL.host, "copilot.example.internal")

        let viaEndpoints = NativeCopilotSession.resolved(
            githubToken: "gho_user",
            exchangeJSON: ["token": "tid=session", "endpoints": ["api": "https://api.githubcopilot.com"]]
        )
        XCTAssertEqual(viaEndpoints.baseURL.host, "api.githubcopilot.com")

        let request = try OpenAIChatCompletionsProvider(
            baseURL: NativeCopilotSession.individualBaseURL,
            apiKey: "gho_user",
            extraHeaders: NativeCopilotSession.requestHeaders
        ).makeURLRequest(NativeLLMRequest(model: "gpt-4.1", messages: []))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gho_user")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Copilot-Integration-Id"), "vscode-chat")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Editor-Version"), "vscode/1.107.0")
        XCTAssertEqual(request.url?.host, "api.individual.githubcopilot.com")
        XCTAssertEqual(request.url?.lastPathComponent, "completions")

        let vertexRoot = URL(string: "https://us-central1-aiplatform.googleapis.com/v1/projects/p/locations/us-central1/publishers/google")!
        let vertex = GoogleGenerativeAIProvider(apiKey: "vertex-key", rootURL: vertexRoot)
            .makeURLRequest(NativeLLMRequest(model: "gemini-2.5-flash", messages: []))
        XCTAssertEqual(vertex.value(forHTTPHeaderField: "x-goog-api-key"), "vertex-key")
        XCTAssertEqual(vertex.url?.path.contains("/publishers/google/models/gemini-2.5-flash:streamGenerateContent"), true)
    }

    // MARK: - Shared Fixture Helpers

    private func tempURL(_ prefix: String, ext: String? = nil) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)\(ext.map { ".\($0)" } ?? "")")
    }

    private func withTempDir(_ prefix: String, _ body: (URL) async throws -> Void) async throws {
        let root = tempURL(prefix)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }

    private func withTempLedger(_ prefix: String, _ body: (URL, NativeAgentLedger) async throws -> Void) async throws {
        let url = tempURL(prefix, ext: "jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try await body(url, NativeAgentLedger(fileURL: url))
    }

    private func writeDamagedLedger(under ledgerRoot: URL, chatID: String) throws -> (URL, Data) {
        let file = ledgerRoot.appendingPathComponent("\(chatID)/ledger.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("unreadable history".utf8)
        try damaged.write(to: file)
        return (file, damaged)
    }

    private func makeBuiltinRegistry(skillRoot: URL? = nil) async -> NativeToolRegistry {
        let registry = NativeToolRegistry()
        await NativeBuiltinTools.registerAll(into: registry, skillRoot: skillRoot)
        return registry
    }

    private func executeTool(
        _ name: String,
        arguments: String = "{}",
        callID: String,
        context: NativeToolExecutionContext,
        registry: NativeToolRegistry? = nil
    ) async throws -> NativeToolExecutionResult {
        let activeRegistry: NativeToolRegistry
        if let registry {
            activeRegistry = registry
        } else {
            activeRegistry = await makeBuiltinRegistry()
        }
        return try await activeRegistry.execute(
            NativeToolCallRequest(name: name, argumentsJSON: arguments, callID: callID),
            context: context,
            scope: .global
        )
    }

    private func makeMemory(
        _ id: UUID,
        kind: LearningMemoryKind,
        text: String,
        evidence: String = "用户自述",
        timestamp: TimeInterval = 1
    ) -> LearningMemoryEntry {
        let date = Date(timeIntervalSince1970: timestamp)
        return LearningMemoryEntry(id: id, kind: kind, text: text, evidence: evidence, origin: .userStatement, createdAt: date, updatedAt: date)
    }

    @discardableResult
    private func appendEvent(
        to ledger: NativeAgentLedger,
        type: NativeSessionEventType,
        turn: Int? = nil,
        step: Int? = nil,
        text: String? = nil,
        toolCallID: String? = nil,
        toolName: String? = nil,
        argumentsJSON: String? = nil,
        summary: String? = nil,
        firstKeptSeq: Int? = nil,
        usage: NativeTokenUsage? = nil
    ) async throws -> NativeSessionEvent {
        try await ledger.append {
            NativeSessionEvent(
                type: type, seq: $0, timeMS: $1, turn: turn, step: step, text: text,
                toolCallID: toolCallID, toolName: toolName, argumentsJSON: argumentsJSON,
                usage: usage, summary: summary, firstKeptSeq: firstKeptSeq
            )
        }
    }

    @discardableResult
    private func appendCompletedTurn(
        to ledger: NativeAgentLedger,
        turn: Int,
        user: String,
        assistant: String,
        step: Int? = nil,
        usage: NativeTokenUsage? = nil
    ) async throws -> NativeSessionEvent {
        let start = try await appendEvent(to: ledger, type: .turnStart, turn: turn)
        try await appendEvent(to: ledger, type: .userMessage, turn: turn, text: user)
        try await appendEvent(to: ledger, type: .assistantMessage, turn: turn, step: step, text: assistant, usage: usage)
        if let step { try await appendEvent(to: ledger, type: .stepEnd, turn: turn, step: step) }
        try await ledger.closeTurn(turn: turn, reason: .completed)
        return start
    }

    @discardableResult
    private func runLoop(
        loop: NativeAgentLoop = NativeAgentLoop(),
        request: StudyAgentRequest,
        ledger: NativeAgentLedger,
        registry: NativeToolRegistry = NativeToolRegistry(),
        adapter: NativeLLMAdapter,
        hostToolHandler: StudyAgentHostToolHandler? = nil,
        systemPrompt: String = "test",
        environment: NativeSessionEnvironment = NativeSessionEnvironment(),
        liveStores: NativeLiveStores = .empty,
        progress: StudyAgentProgressHandler? = nil
    ) async throws -> NativeLoopResult {
        try await loop.run(
            request: request, ledger: ledger, registry: registry, adapter: adapter,
            model: "mock", hostToolHandler: hostToolHandler, systemPrompt: systemPrompt,
            environment: environment, liveStores: liveStores, progress: progress
        )
    }

    private func makeToolRecoveryAdapter(toolChunks: [NativeStreamChunk], expectedToolResults: Int) -> ScriptedLLMAdapter {
        ScriptedLLMAdapter { request, _ in
            let count = request.messages.filter { $0.role == .tool }.count
            if count == 0 { return .success(toolChunks + [.finish(reason: .toolCalls, replayState: nil)]) }
            if count == expectedToolResults { return .success(stopChunks()) }
            return .failure(NativeLLMFailure(code: "test_failure", message: "工具调用与结果未配平"))
        }
    }

    private func executeWorkspaceSearch(
        argumentsJSON: String,
        callID: String,
        question: String,
        contextRevision: String
    ) async throws -> (NativeToolExecutionResult, StudyAgentHostToolRequest?) {
        let recorder = ValueRecorder<StudyAgentHostToolRequest>()
        let result = try await executeTool(
            "weibei_search_workspace",
            arguments: argumentsJSON,
            callID: callID,
            context: NativeToolExecutionContext(
                request: testRequest(question: question, contextRevision: contextRevision),
                hostToolHandler: { request in
                    await recorder.set(request)
                    return StudyAgentHostToolResult(query: "利率", items: [])
                }
            )
        )
        return (result, await recorder.latest)
    }
}

private func testRequest(
    question: String = "测试工具恢复",
    materialTitle: String = "",
    selectionTitle: String? = nil,
    selectionText: String? = nil,
    selectionSources: [AgentReplySource] = [],
    projectScope: StudyAgentProjectScope = .empty,
    focus: StudyAgentFocus? = nil,
    visualAssets: [StudyAgentVisualAsset] = [],
    contextRevision: String = "r1"
) -> StudyAgentRequest {
    StudyAgentRequest(
        question: question, materialTitle: materialTitle, materialText: "", noteTitle: "", noteText: "",
        selectionTitle: selectionTitle, selectionText: selectionText, selectionSources: selectionSources,
        projectScope: projectScope, focus: focus, visualAssets: visualAssets, contextRevision: contextRevision
    )
}

private func stopChunks(_ text: String = "完成") -> [NativeStreamChunk] {
    [.textDelta(index: 0, text: text), .finish(reason: .stop, replayState: nil)]
}

private func toolChunks(
    id: String,
    name: String,
    arguments: String = "{}",
    prefix: [NativeStreamChunk] = []
) -> [NativeStreamChunk] {
    prefix + [.toolCallDelta(index: 0, id: id, name: name, argumentsDelta: arguments), .finish(reason: .toolCalls, replayState: nil)]
}

private final class ScriptedLLMAdapter: NativeLLMAdapter, @unchecked Sendable {
    let family: String
    let contextWindow: Int?
    private let lock = NSLock()
    private var recordedRequests: [NativeLLMRequest] = []
    private let responder: @Sendable (NativeLLMRequest, Int) -> Result<[NativeStreamChunk], Error>

    var requests: [NativeLLMRequest] { lock.withLock { recordedRequests } }
    var firstRequest: NativeLLMRequest? { requests.first }
    var lastRequest: NativeLLMRequest? { requests.last }

    init(
        family: String = "mock",
        contextWindow: Int? = nil,
        responder: @escaping @Sendable (NativeLLMRequest, Int) -> Result<[NativeStreamChunk], Error>
    ) {
        self.family = family
        self.contextWindow = contextWindow
        self.responder = responder
    }

    convenience init(
        family: String = "mock",
        contextWindow: Int? = nil,
        chunks: [NativeStreamChunk],
        inspect: @escaping @Sendable (NativeLLMRequest) -> Void = { _ in }
    ) {
        self.init(family: family, contextWindow: contextWindow) { request, _ in
            inspect(request)
            return .success(chunks)
        }
    }

    convenience init(family: String = "mock", contextWindow: Int? = nil, steps: [[NativeStreamChunk]]) {
        self.init(family: family, contextWindow: contextWindow) { _, call in
            .success(steps[min(call - 1, steps.count - 1)])
        }
    }

    func stream(_ request: NativeLLMRequest) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        let callNumber = lock.withLock { () -> Int in
            recordedRequests.append(request)
            return recordedRequests.count
        }
        let outcome = responder(request, callNumber)
        return AsyncThrowingStream { continuation in
            switch outcome {
            case let .success(chunks):
                chunks.forEach { continuation.yield($0) }
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }
    }
}

private final class LockedCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func increment(_ key: String) -> Int {
        lock.withLock {
            let next = (counts[key] ?? 0) + 1
            counts[key] = next
            return next
        }
    }

    func value(_ key: String) -> Int {
        lock.withLock { counts[key] ?? 0 }
    }
}

private actor ValueRecorder<Value: Sendable> {
    private(set) var all: [Value] = []
    private(set) var latest: Value?

    func append(_ value: Value) {
        all.append(value)
        latest = value
    }

    func set(_ value: Value) {
        latest = value
    }
}

private actor StateUpdateCapture {
    private(set) var learningUpdate: StudyAgentLearningUpdate?
    private(set) var profileUpdate: StudyAgentCourseProfileUpdate?
    private(set) var relationProposal: StudyAgentRelationProposal?

    func record(_ proposal: StudyAgentRelationProposal) { relationProposal = proposal }
    func record(_ update: StudyAgentLearningUpdate) { learningUpdate = update }
    func record(_ update: StudyAgentCourseProfileUpdate) { profileUpdate = update }
}

private actor ProfileAliasStore {
    static let firstID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    static let secondID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

    private var profile = StudyAgentCourseProfileContext()

    func snapshot() -> StudyAgentCourseProfileContext { profile }

    func persist(_ update: StudyAgentCourseProfileUpdate) -> NativeStorePersistReceipt {
        profile.entries.removeAll { update.removedEntryIDs.contains($0.id) }
        var appliedIDs: [UUID] = []
        for entry in update.entries {
            let id = entry.entryID ?? (entry.text.contains("：B") ? Self.firstID : Self.secondID)
            let next = StudyAgentCourseProfileEntry(id: id, kind: entry.kind.rawValue, text: entry.text)
            if let index = profile.entries.firstIndex(where: { $0.id == id }) {
                profile.entries[index] = next
            } else {
                profile.entries.append(next)
            }
            if let uuid = UUID(uuidString: id) { appliedIDs.append(uuid) }
        }
        profile.revision += 1
        return NativeStorePersistReceipt(
            status: .saved,
            message: "ok",
            profileUpdate: AgentReplyProfileUpdate(entryIDs: appliedIDs, summary: "已更新", texts: update.entries.map(\.text))
        )
    }
}

private final class TitleCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var titles: [String] = []

    var count: Int { lock.withLock { titles.count } }
    func add(_ title: String) { lock.withLock { titles.append(title) } }
    func snapshot() -> String? { lock.withLock { titles.last } }

    func wait(timeout: TimeInterval) async -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let last = snapshot() { return last }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }
}

private final class MockRevokeURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://auth.openai.com/oauth/revoke")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
