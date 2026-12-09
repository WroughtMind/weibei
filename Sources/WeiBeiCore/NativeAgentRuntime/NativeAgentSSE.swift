import Foundation

/// SSE framer: CRLF, UTF-8 split code units, oversize-line cap.
public struct NativeSSEFramer: Sendable {
    static let defaultMaxLineBytes = 8 * 1_024 * 1_024
    private static let oversizeError = NativeLLMFailure(code: "sse_line_too_large", message: "SSE line exceeded the size limit")
    public var maximumLineBytes: Int
    private var buffer = Data()
    public init(maximumLineBytes: Int = 8 * 1_024 * 1_024) { self.maximumLineBytes = maximumLineBytes }

    static func extractPayload(fromLine line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return payload == "[DONE]" ? nil : payload
    }

    public mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        var lines: [String] = [], cursor = buffer.startIndex
        while let newline = buffer[cursor...].firstIndex(of: 0x0A) {
            let slice = buffer[cursor..<(newline > cursor && buffer[buffer.index(before: newline)] == 0x0D ? buffer.index(before: newline) : newline)]
            if slice.count > maximumLineBytes { throw Self.oversizeError }
            if !slice.isEmpty {
                guard let text = String(data: slice, encoding: .utf8) else { break }
                if let payload = Self.extractPayload(fromLine: text) { lines.append(payload) }
            }
            cursor = buffer.index(after: newline)
        }
        if cursor > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<cursor) }
        if buffer.count > maximumLineBytes { throw Self.oversizeError }
        return lines
    }

    public mutating func finish() throws -> [String] {
        guard !buffer.isEmpty else { return [] }
        defer { buffer.removeAll() }
        guard let text = String(data: buffer, encoding: .utf8) else { throw NativeLLMFailure(code: "sse_incomplete", message: "SSE ended on a split UTF-8 sequence") }
        return Self.extractPayload(fromLine: text).map { [$0] } ?? []
    }
}

/// Assembles streamed tool-call argument fragments. Incomplete JSON is refused.
public struct NativeToolCallAssembler: Sendable {
    private var calls: [Int: NativeToolCall] = [:], serverToolIndices: Set<Int> = [], buffers: [Int: String] = [:]
    public init() {}

    public mutating func apply(_ chunk: NativeStreamChunk) {
        switch chunk {
        case let .blockStart(index, .serverTool): serverToolIndices.insert(index)
        case let .toolCallDelta(index, id, name, delta) where !serverToolIndices.contains(index):
            var current = calls[index] ?? .init(id: id, name: name ?? "", arguments: "")
            if let name, !name.isEmpty { current.name = name }
            if current.id.isEmpty { current.id = id }
            buffers[index, default: ""] += delta
            current.arguments = buffers[index] ?? ""
            calls[index] = current
        case let .blockEnd(_, .toolCall(id, name, arguments)):
            if let index = calls.first(where: { $0.value.id == id })?.key { calls[index] = .init(id: id, name: name, arguments: arguments) }
        default: break
        }
    }

    public func callResults() -> [(call: NativeToolCall, failure: NativeLLMFailure?)] {
        calls.keys.sorted().compactMap { index in
            guard var call = calls[index] else { return nil }
            call.arguments = buffers[index] ?? call.arguments
            return (call, Self.isCompleteJSONObject(call.arguments) ? nil : .init(code: "incomplete_tool_arguments", message: "refusing to execute a tool call with incomplete JSON arguments"))
        }
    }

    public func completedCalls() throws -> [NativeToolCall] { try callResults().map { if let f = $0.failure { throw f } else { return $0.call } } }
    public static func isCompleteJSONObject(_ raw: String) -> Bool { parseJSONObject(raw) != nil }

    static func parseJSONObject(_ raw: String) -> [String: Any]? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.first == "{", s.last == "}", let data = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
