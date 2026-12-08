import Dispatch
import Foundation
import os

/// Lightweight performance probes (`WEIBEI_PERF=1` emits stderr samples; DEBUG also enforces budgets & rate alarms).
enum WeiBeiPerf {
    struct Span: Sendable { fileprivate let name: String, sampleID: UUID, startedAtNanoseconds: UInt64 }

    enum Budget { static let workspaceSaveMS: Double = 250, notePersistMS: Double = 50, documentSwitchMS: Double = 32, indexQueryMS: Double = 16 }

    static let isEnabled = ProcessInfo.processInfo.environment["WEIBEI_PERF"] == "1"
    static var scenarioID: String { token(ProcessInfo.processInfo.environment["WEIBEI_PERF_SCENARIO"] ?? "manual") }

    private static var isActive: Bool {
#if DEBUG
        true
#else
        isEnabled
#endif
    }

    private static let logger = Logger(subsystem: "com.changfenhuang.weibei", category: "perf")
    private static let rateWindowSeconds: TimeInterval = 1, rateLimitPerWindow = 8, rateLock = NSLock()
    private static var rateBuckets: [String: (windowStart: Date, count: Int)] = [:]
    private static let tokenAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
    private static let budgets: [String: Double] = [
        "workspace.save": Budget.workspaceSaveMS, "workspace.save_snapshot": Budget.workspaceSaveMS,
        "workspace.save_transaction_to_ui_publish": Budget.workspaceSaveMS,
        "note.persist": Budget.notePersistMS, "note.persist.flush": Budget.notePersistMS,
        "workspace.select": Budget.documentSwitchMS, "document.switch": Budget.documentSwitchMS,
        "index.query": Budget.indexQueryMS, "course.search_to_next_main_queue_proxy": Budget.indexQueryMS,
    ]

    @MainActor private static var launchSpan: Span?
    @MainActor static func beginLaunch() { launchSpan = begin("app.restore_to_next_main_queue_proxy") }
    @MainActor static func finishLaunch() {
        guard let span = launchSpan else { return }
        launchSpan = nil
        end(span, extra: "outcome=completed endpoint=next_main_queue_proxy")
    }

    static func begin(_ name: String) -> Span? { isActive ? Span(name: name, sampleID: UUID(), startedAtNanoseconds: DispatchTime.now().uptimeNanoseconds) : nil }

    static func end(_ span: Span?, extra: String = "") {
        guard let span else { return }
        record(name: span.name, sampleID: span.sampleID, ms: Double(DispatchTime.now().uptimeNanoseconds &- span.startedAtNanoseconds) / 1_000_000, extra: extra)
    }

    @discardableResult
    static func measure<T>(_ name: String, extra: String = "", _ body: () throws -> T) rethrows -> T {
        guard isActive else { return try body() }
        let span = begin(name), value = try body()
        end(span, extra: extra)
        return value
    }

    static func event(_ name: String, extra: String = "") { log(name, ms: 0, extra: extra) }
    static func log(_ name: String, ms: Double, extra: String = "") { if isActive { record(name: name, sampleID: UUID(), ms: ms, extra: extra) } }
    static func budgetMilliseconds(for name: String) -> Double? { budgets[name] }

    private static func record(name: String, sampleID: UUID, ms: Double, extra: String) {
        if isEnabled {
            let line = String(format: "[PERF-weibei-2] scenario=%@ sample=%@ name=%@ ms=%.3f main=%d%@\n",
                              scenarioID, sampleID.uuidString.lowercased(), token(name), ms, Thread.isMainThread ? 1 : 0, extra.isEmpty ? "" : " \(extra)")
            fputs(line, stderr)
            fflush(stderr)
        }
#if DEBUG
        if let budget = budgets[name], ms > budget {
            logger.fault("perf budget exceeded name=\(token(name), privacy: .public) ms=\(ms, format: .fixed(precision: 3)) budget=\(budget, format: .fixed(precision: 1)) main=\(Thread.isMainThread) \(extra, privacy: .public)")
        }
        noteRate(name: name)
#endif
    }

    private static func noteRate(name: String) {
        rateLock.lock()
        defer { rateLock.unlock() }
        let now = Date()
        var bucket = rateBuckets[name].flatMap { now.timeIntervalSince($0.windowStart) < rateWindowSeconds ? $0 : nil } ?? (windowStart: now, count: 0)
        bucket.count += 1
        if bucket.count > rateLimitPerWindow {
            logger.fault("perf rate high name=\(token(name), privacy: .public) count=\(bucket.count) window_s=\(rateWindowSeconds, format: .fixed(precision: 0))")
            bucket = (now, 0)
        }
        rateBuckets[name] = bucket
    }

    private static func token(_ raw: String) -> String {
        let value = String(raw.unicodeScalars.map { tokenAllowed.contains($0) ? Character($0) : "_" })
        return value.isEmpty ? "unknown" : value
    }
}
