import Foundation

public enum NativeModelCallPurpose: String, Codable, Sendable { case answer, title, compaction, composerPrediction }

public struct NativeModelCallUsage: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case running, completed, incomplete, failed, cancelled }
    public var id = UUID(), requestID: UUID
    public var provider: String?
    public var family, model: String
    public var purpose: NativeModelCallPurpose
    public var contextWindow: Int?
    public var startedAt = Date(), updatedAt = Date()
    public var state: State = .running
    public var finishReason: NativeFinishReason?
    public var usage: NativeTokenUsage?
}

private actor NativeUsageJournal {
    static let shared = NativeUsageJournal()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    func append(_ record: NativeModelCallUsage, to url: URL) throws { try NativeAgentLedger.appendJSONLine(try encoder.encode(record) + Data([0x0A]), to: url) }
}

struct NativeMeteredLLMAdapter: NativeLLMAdapter {
    var base: NativeLLMAdapter
    var providerID: String?
    var requestID: UUID
    var usageURL: URL
    var contextWindow: Int?
    var family: String { base.family }

    func stream(_ request: NativeLLMRequest) -> AsyncThrowingStream<NativeStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var record = NativeModelCallUsage(requestID: requestID, provider: providerID, family: family, model: request.model, purpose: request.purpose, contextWindow: contextWindow)
                func flush(_ updateTime: Bool = true) async {
                    if updateTime { record.updatedAt = Date() }
                    do { try await NativeUsageJournal.shared.append(record, to: usageURL) } catch { WeiBeiLog.workspace.error("code=model_usage_write_failed request_continued underlying=\(WeiBeiLog.code(error), privacy: .public)") }
                }
                do {
                    await flush(false)
                    try Task.checkCancellation()
                    for try await chunk in base.stream(request) {
                        if case let .usage(u) = chunk {
                            record.usage = record.usage?.merging(u) ?? u
                            await flush()
                        } else if case let .finish(reason, _) = chunk { record.finishReason = reason }
                        try Task.checkCancellation()
                        if case .terminated = continuation.yield(chunk) { throw CancellationError() }
                    }
                    try Task.checkCancellation()
                    record.state = switch record.finishReason {
                    case .stop, .toolCalls: .completed
                    case .length, .paused, nil: .incomplete
                    case .aborted: .cancelled
                    case .error, .refused: .failed
                    }
                    await flush()
                    continuation.finish()
                } catch {
                    if let u = (error as? NativeLLMFailure)?.usage { record.usage = record.usage?.merging(u) ?? u }
                    record.state = Task.isCancelled || error is CancellationError || (error as? NativeLLMFailure)?.asAgentFailureKind == .cancelled ? .cancelled : .failed
                    await flush()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}
