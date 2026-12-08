import Darwin
import Dispatch
import Foundation

/// 课程库 / 课根目录的 DispatchSource 监视会话；事件合并后通知对账，cancel handler 按值关闭 fd。
final class CourseFileWatchSession: @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "weibei.course-file-watch", qos: .utility)
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var pauseCount = 0, stopped = false, debounceWork: DispatchWorkItem?
    private let onDebouncedEvent: @Sendable () -> Void
#if DEBUG
    var beforeSourceRegistrationForSelfCheck: (() -> Void)?
#endif
    private var isActiveLocked: Bool { !stopped && pauseCount == 0 }
    var watchedDirectoryCount: Int { lock.withLock { sources.count } }
    var isPaused: Bool { lock.withLock { pauseCount > 0 } }
    init(onDebouncedEvent: @escaping @Sendable () -> Void) { self.onDebouncedEvent = onDebouncedEvent }
    func poke() { handleEvent() }

    func pause() {
        lock.withLock {
            pauseCount += 1
            debounceWork?.cancel()
            debounceWork = nil
        }
    }
    func resume(watching directories: [URL]) {
        let closing: [DispatchSourceFileSystemObject]? = lock.withLock {
            if pauseCount > 0 { pauseCount -= 1 }
            return isActiveLocked ? drainSourcesLocked() : nil
        }
        guard let closing else { return }
        closing.forEach { $0.cancel() }
        Self.uniquePaths(directories).forEach(startWatching)
    }
    func replaceDirectories(_ directories: [URL]) {
        guard lock.withLock({ isActiveLocked }) else { return }
        let wanted = Self.uniquePaths(directories), wantedSet = Set(wanted)
        let (removed, toAdd): ([DispatchSourceFileSystemObject], [String]) = lock.withLock {
            guard isActiveLocked else { return ([], []) }
            return (sources.keys.filter { !wantedSet.contains($0) }.compactMap { sources.removeValue(forKey: $0) }, wanted.filter { sources[$0] == nil })
        }
        removed.forEach { $0.cancel() }
        toAdd.forEach(startWatching)
    }
    func stop() {
        lock.withLock { () -> [DispatchSourceFileSystemObject] in
            stopped = true
            return drainSourcesLocked()
        }.forEach { $0.cancel() }
    }

    private func drainSourcesLocked() -> [DispatchSourceFileSystemObject] {
        debounceWork?.cancel()
        debounceWork = nil
        defer { sources.removeAll() }
        return Array(sources.values)
    }
    private func startWatching(_ path: String) {
        let fd = path.withCString { Darwin.open($0, Darwin.O_EVTONLY) }
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.delete, .write, .extend, .rename, .attrib, .link, .revoke], queue: queue)
        source.setEventHandler { [weak self] in self?.handleEvent() }
        source.setCancelHandler { Darwin.close(fd) }
#if DEBUG
        beforeSourceRegistrationForSelfCheck?()
#endif
        let registered: Bool = lock.withLock {
            guard isActiveLocked, sources[path] == nil else { return false }
            sources[path] = source
            return true
        }
        if !registered { source.cancel() }
        source.resume()
    }
    private func handleEvent() {
        let work: DispatchWorkItem? = lock.withLock {
            guard isActiveLocked else { return nil }
            debounceWork?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.lock.withLock({ self.isActiveLocked }) else { return }
                self.onDebouncedEvent()
            }
            debounceWork = item
            return item
        }
        if let work { queue.asyncAfter(deadline: .now() + .milliseconds(300), execute: work) }
    }
    private static func uniquePaths(_ directories: [URL]) -> [String] {
        var seen = Set<String>()
        return directories.map(\.standardizedFileURL.path).filter { seen.insert($0).inserted }
    }
}

enum CourseFileWatchRegistry {
    private static let lock = NSLock()
    private static var sessions: [ObjectIdentifier: CourseFileWatchSession] = [:]
    static func attach(_ storeID: ObjectIdentifier, session: CourseFileWatchSession) { lock.withLock { sessions.updateValue(session, forKey: storeID) }?.stop() }
    static func session(for storeID: ObjectIdentifier) -> CourseFileWatchSession? { lock.withLock { sessions[storeID] } }
    static func remove(_ storeID: ObjectIdentifier) { lock.withLock { sessions.removeValue(forKey: storeID) }?.stop() }
    static func removeIfCurrent(_ storeID: ObjectIdentifier, session: CourseFileWatchSession) {
        lock.withLock { if sessions[storeID] === session { sessions.removeValue(forKey: storeID) } }
        session.stop()
    }
}
