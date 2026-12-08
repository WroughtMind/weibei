import Darwin
import Foundation

struct NativeProjectedMessage: Sendable {
    var message: NativeModelMessage
    var firstSeq, lastSeq: Int
    var usage: NativeTokenUsage?
}

struct NativeLedgerProjection: Sendable {
    var environmentMessage, summaryMessage: NativeModelMessage?
    var records: [NativeProjectedMessage]
    var turnCutSeqs, stepCutSeqs: [Int]
    var messages: [NativeModelMessage] { (summaryMessage.map { [$0] } ?? []) + records.map(\.message) }
    var latestUsageRecordIndex: Int? { records.lastIndex { ($0.usage?.contextTokens ?? 0) > 0 } }
    var latestUsage: NativeTokenUsage? { latestUsageRecordIndex.flatMap { records[$0].usage } }
    var recordsAfterLatestUsage: ArraySlice<NativeProjectedMessage> { latestUsageRecordIndex.map { records.suffix(from: records.index(after: $0)) } ?? records[...] }
    func exitingMessages(before seq: Int) -> [NativeModelMessage] { (summaryMessage.map { [$0] } ?? []) + records.filter { $0.lastSeq < seq }.map(\.message) }
    func keptMessages(from seq: Int) -> [NativeModelMessage] { records.filter { $0.firstSeq >= seq }.map(\.message) }
    func hasNewHistory(before seq: Int) -> Bool { records.contains { $0.lastSeq < seq } }
}

/// Append-only JSONL session ledger. Model-visible history is a projection.
public actor NativeAgentLedger {
    public let fileURL: URL
    private var events: [NativeSessionEvent] = [], nextSeq = 1, canPersist = true, parentVerified = false
    private let encoder = JSONEncoder(), allowsPersistenceFailure: Bool
    private var writeHandle: FileHandle?
    public private(set) var historyWasUnavailable = false

    public init(fileURL: URL, allowsPersistenceFailure: Bool = false) throws {
        (self.fileURL, self.allowsPersistenceFailure) = (fileURL, allowsPersistenceFailure)
        do { (events, parentVerified) = (try Self.readEvents(at: fileURL), true) } catch {
            guard allowsPersistenceFailure else { throw error }
            (canPersist, historyWasUnavailable) = (false, true)
            WeiBeiLog.workspace.error("code=agent_ledger_read_failed using_memory underlying=\(WeiBeiLog.code(error), privacy: .public)")
        }
        nextSeq = (events.map(\.seq).max() ?? 0) + 1
    }

    deinit { try? writeHandle?.close() }

    private static func readEvents(at url: URL) throws -> [NativeSessionEvent] {
        try ensureSafeParent(for: url)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw NativeLLMFailure(code: "unsafe_agent_directory", message: "运行记录路径不安全") }
        let decoder = JSONDecoder()
        return try Data(contentsOf: url).split(separator: 0x0A).map { try decoder.decode(NativeSessionEvent.self, from: Data($0)) }
    }

    private static func writeEvents(_ events: [NativeSessionEvent], to url: URL) throws {
        try ensureSafeParent(for: url)
        let encoder = JSONEncoder()
        try events.reduce(into: Data()) { $0.append(try encoder.encode($1) + Data([0x0A])) }.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func forkCompletedHistory(from source: URL, to destination: URL) throws {
        let events = try readEvents(at: source)
        try writeEvents(events.lastIndex { $0.type == .turnEnd && $0.finishReason == .completed }.map { Array(events[...$0]) } ?? [], to: destination)
    }

    public static func importConversation(_ messages: [AgentMessage], to url: URL) throws {
        var events: [NativeSessionEvent] = [], turn = 0
        func push(_ type: NativeSessionEventType, _ t: Int64, text: String? = nil, reason: NativeTurnEndReason? = nil) { events.append(.init(type: type, seq: events.count + 1, timeMS: t, turn: turn, text: text, finishReason: reason)) }
        for msg in (messages.lastIndex { $0.role == .assistant && $0.completionState == .completed }.map { Array(messages[...$0]) } ?? []) where msg.role == .user || msg.role == .assistant {
            let t = Int64(msg.createdAt.timeIntervalSince1970 * 1000)
            if msg.role == .user {
                turn += 1
                push(.turnStart, t)
            }
            push(msg.role == .user ? .userMessage : .assistantMessage, t, text: msg.text)
            if msg.role == .assistant { push(.turnEnd, t, reason: .completed) }
        }
        try writeEvents(events, to: url)
    }

    static func ensureSafeParent(for fileURL: URL) throws {
        let dir = fileURL.deletingLastPathComponent(), root = dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        do { try WeiBeiAgentDataPaths.ensureOwnedDirectory(dir, inside: root) } catch WeiBeiAgentDataPathError.outsideWorkspace {
            WeiBeiLog.workspace.error("code=unsafe_agent_ledger_directory")
            throw NativeLLMFailure(code: "unsafe_agent_directory", message: "Agent 本地目录不安全，未写入运行记录")
        }
    }

    static func openAppendHandle(at url: URL) throws -> FileHandle {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw errno == ELOOP ? NativeLLMFailure(code: "unsafe_agent_directory", message: "运行记录路径不安全") : POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        _ = Darwin.fchmod(fd, 0o600)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func appendJSONLine(_ line: Data, to url: URL) throws {
        try ensureSafeParent(for: url)
        let handle = try openAppendHandle(at: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: line)
    }

    private func commit(_ event: NativeSessionEvent) throws -> NativeSessionEvent {
        if canPersist, event.type != .assistantChunk {
            do {
                if !parentVerified {
                    try Self.ensureSafeParent(for: fileURL)
                    parentVerified = true
                }
                let handle = try writeHandle ?? Self.openAppendHandle(at: fileURL)
                writeHandle = handle
                try handle.write(contentsOf: try encoder.encode(event) + Data([0x0A]))
            } catch {
                guard allowsPersistenceFailure else { throw error }
                try? writeHandle?.close()
                (canPersist, writeHandle) = (false, nil)
                WeiBeiLog.workspace.error("code=agent_ledger_write_failed using_memory underlying=\(WeiBeiLog.code(error), privacy: .public)")
            }
        }
        events.append(event)
        nextSeq += 1
        return event
    }

    public func append(_ builder: (Int, Int64) -> NativeSessionEvent) throws -> NativeSessionEvent { try commit(builder(nextSeq, Int64(Date().timeIntervalSince1970 * 1000))) }

    @discardableResult
    func log(_ type: NativeSessionEventType, turn: Int? = nil, step: Int? = nil, text: String? = nil, toolCallID: String? = nil, toolName: String? = nil, argumentsJSON: String? = nil, isError: Bool = false, finishReason: NativeTurnEndReason? = nil, chunk: NativeStreamChunk? = nil, usage: NativeTokenUsage? = nil, replay: NativeReplayRecord? = nil, summary: String? = nil, firstKeptSeq: Int? = nil, image: NativeImagePart? = nil, stateAliasScope: String? = nil, stateAliases: [String: String]? = nil) throws -> NativeSessionEvent {
        try append { .init(type: type, seq: $0, timeMS: $1, turn: turn, step: step, text: text, toolCallID: toolCallID, toolName: toolName, argumentsJSON: argumentsJSON, isError: isError, finishReason: finishReason, chunk: chunk, usage: usage, replay: replay, summary: summary, firstKeptSeq: firstKeptSeq, imageMediaType: image?.mediaType, imageBase64: image?.base64, stateAliasScope: stateAliasScope, stateAliases: stateAliases) }
    }

    public func replaceLastAnswer(question: String) throws {
        guard let user = events.last(where: { $0.type == .userMessage }) else { throw NativeLLMFailure(code: "missing_history", message: "没有找到这次提问的模型历史，未重新生成。") }
        try log(.turnReplacement, turn: events.compactMap(\.turn).max(), text: question, firstKeptSeq: user.seq)
    }

    public func allEvents() -> [NativeSessionEvent] { events }
    public func deriveMessages() -> [NativeModelMessage] { deriveProjection().messages }

    func deriveProjection() -> NativeLedgerProjection {
        var rawReplaced: [Range<Int>] = [], replacementText: [Int: String] = [:], environmentText: String?, compactions: [NativeSessionEvent] = []
        for ev in events {
            if ev.type == .turnReplacement, let first = ev.firstKeptSeq {
                rawReplaced.append(first..<ev.seq)
                replacementText[first] = ev.text
            } else if ev.type == .environmentContext { environmentText = ev.text }
            else if ev.type == .contextCompaction { compactions.append(ev) }
        }
        let replaced: [Range<Int>] = rawReplaced.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { acc, r in
            if let last = acc.last, r.lowerBound <= last.upperBound { acc[acc.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound) } else { acc.append(r) }
        }
        let checkpoint = compactions.last { ev in !replaced.contains { $0.contains(ev.seq) } }, firstVisibleSeq = checkpoint?.firstKeptSeq ?? Int.min
        typealias Pending = (text: String, calls: [NativeToolCall], first: Int, last: Int, usage: NativeTokenUsage?, replay: NativeReplayRecord?)
        var records: [NativeProjectedMessage] = [], turnCuts: [Int] = [], stepCuts: [Int] = [], pendingTurnEnd: Int?, pendingStepEnd: Int?, rangeIdx = 0, pending: Pending?

        func flushAssistant() {
            guard let p = pending, !p.text.isEmpty || !p.calls.isEmpty || p.usage != nil || p.replay != nil else { return }
            records.append(.init(message: .init(role: .assistant, content: p.text, toolCalls: p.calls.isEmpty ? nil : p.calls, replay: p.replay), firstSeq: p.first, lastSeq: p.last, usage: p.usage))
            pending = nil
        }
        func emit(_ message: NativeModelMessage, seq: Int) {
            flushAssistant()
            records.append(.init(message: message, firstSeq: seq, lastSeq: seq, usage: nil))
        }
        func updatePending(_ seq: Int, _ body: (inout Pending) -> Void) {
            var p = pending ?? ("", [], seq, seq, nil, nil)
            p.last = seq
            body(&p)
            pending = p
        }
        func markCut(_ end: inout Int?, _ cuts: inout [Int], _ seq: Int) {
            guard let prev = end, seq > prev else { return }
            if cuts.last != seq { cuts.append(seq) }
            end = nil
        }

        for ev in events where ev.type != .contextCompaction && ev.seq >= firstVisibleSeq {
            if ev.type == .assistantMessage {
                while rangeIdx < replaced.count && replaced[rangeIdx].upperBound <= ev.seq { rangeIdx += 1 }
                if rangeIdx < replaced.count && replaced[rangeIdx].contains(ev.seq) { continue }
            }
            markCut(&pendingTurnEnd, &turnCuts, ev.seq)
            markCut(&pendingStepEnd, &stepCuts, ev.seq)
            switch ev.type {
            case .userMessage, .turnContext: emit(.init(role: .user, content: replacementText[ev.seq] ?? ev.text ?? ""), seq: ev.seq)
            case .assistantMessage:
                if pending?.replay != nil { flushAssistant() }
                updatePending(ev.seq) {
                    ($0.text, $0.replay) = ($0.text + (ev.text ?? ""), ev.replay)
                    if let u = ev.usage { $0.usage = $0.usage?.merging(u) ?? u }
                }
            case .toolCall: if let id = ev.toolCallID, let name = ev.toolName { updatePending(ev.seq) { $0.calls.append(.init(id: id, name: name, arguments: ev.argumentsJSON ?? "{}")) } }
            case .toolResult: emit(.init(role: .tool, content: ev.text ?? "", toolCallID: ev.toolCallID, images: ev.imagePart.map { [$0] } ?? []), seq: ev.seq)
            case .turnEnd: pendingTurnEnd = ev.seq
            case .stepEnd: pendingStepEnd = ev.seq
            default: break
            }
        }
        flushAssistant()
        markCut(&pendingTurnEnd, &turnCuts, nextSeq + 1)
        markCut(&pendingStepEnd, &stepCuts, nextSeq + 1)
        return .init(environmentMessage: environmentText.map { .init(role: .user, content: $0) }, summaryMessage: checkpoint?.summary?.trimmedNonEmpty.map(NativeContextCompaction.summaryMessage), records: records, turnCutSeqs: turnCuts, stepCutSeqs: stepCuts)
    }

    public func closeTurn(turn: Int, reason: NativeTurnEndReason) throws { if events.last?.type != .turnEnd { try log(.turnEnd, turn: turn, finishReason: reason) } }
    public func synthesizeCloserIfNeeded() throws {
        guard let last = events.last, last.type != .closer, last.type != .turnEnd else { return }
        _ = try commit(.init(type: .closer, seq: nextSeq, timeMS: last.timeMS, text: "synthesized closer", finishReason: .error))
    }
}
