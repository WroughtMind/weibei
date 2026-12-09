import Darwin
import Foundation

public struct BoundedPDFTextPage: Sendable {
    public var text: String, isPartial: Bool
    public init(text: String, isPartial: Bool) { (self.text, self.isPartial) = (text, isPartial) }
}

public enum BoundedPDFTextExtractor {
    private struct WorkerResponse: Decodable { var pages: [WorkerPage] }
    private struct WorkerPage: Decodable { var pageIndex: Int, status: String, text: String }
    private static let maximumWorkerTimeout: TimeInterval = 3.5, maximumWorkerResidentBytes: UInt64 = 384 * 1_024 * 1_024
    private static let maximumPagesPerRun = 16, workerName = "WeiBeiPDFTextWorker"

    public static func page(from url: URL, pageIndex: Int, maximumCharacters: Int) -> BoundedPDFTextPage? {
        pages(from: url, pageIndexes: [pageIndex], maximumCharactersPerPage: maximumCharacters)?[pageIndex]
    }

    public static func pages(from url: URL, pageIndexes: [Int], maximumCharactersPerPage: Int, timeout: TimeInterval = 3.5) -> [Int: BoundedPDFTextPage]? {
        let requestedSet = Set(pageIndexes.filter { $0 >= 0 })
        guard !Task.isCancelled, !requestedSet.isEmpty, requestedSet.count <= maximumPagesPerRun,
              maximumCharactersPerPage > 0, maximumCharactersPerPage <= 1_000_000 else { return nil }
        let args = [url.path, requestedSet.sorted().map(String.init).joined(separator: ","), String(maximumCharactersPerPage)]
        let maxOut = requestedSet.count * (maximumCharactersPerPage * 6 + 256) + 1_024
        guard let output = runWorker(arguments: args, timeout: min(max(timeout, 0.1), maximumWorkerTimeout), maximumResidentBytes: maximumWorkerResidentBytes, maximumOutputBytes: maxOut),
              let response = try? JSONDecoder().decode(WorkerResponse.self, from: output) else { return nil }
        return response.pages.reduce(into: [:]) { result, page in
            if requestedSet.contains(page.pageIndex), page.status == "complete" || page.status == "partial" {
                result[page.pageIndex] = BoundedPDFTextPage(text: page.text, isPartial: page.status == "partial")
            }
        }
    }

    #if DEBUG
    public static func runSafetySelfCheck() -> Bool {
        func probe(_ mode: String, timeout: TimeInterval = 1, maxBytes: UInt64 = maximumWorkerResidentBytes, maxOut: Int = 1_024) -> Data? {
            runWorker(arguments: ["--safety-probe", mode], timeout: timeout, maximumResidentBytes: maxBytes, maximumOutputBytes: maxOut, environmentOverrides: ["WEIBEI_PDF_WORKER_SAFETY_TEST": "1"])
        }
        func check(_ name: String, limit: Duration? = nil, _ test: () -> Bool) -> Bool {
            let start = ContinuousClock.now, ok = test() && (limit.map { start.duration(to: .now) < $0 } ?? true)
            if !ok { fputs("PDF worker safety probe failed: \(name), elapsed=\(start.duration(to: .now))\n", stderr) }
            return ok
        }
        let fullOutput = Data(repeating: 65, count: 2 * 1_024 * 1_024)
        guard check("normal output", { probe("normal") == Data("verification-ok\n".utf8) }),
              check("timeout", limit: .seconds(1), { probe("timeout", timeout: 0.15) == nil }),
              check("output limit", limit: .seconds(1), { probe("output") == nil }),
              check("complete output after worker exit", { probe("output", timeout: maximumWorkerTimeout, maxOut: fullOutput.count) == fullOutput }),
              check("memory limit", limit: .seconds(1.5), { probe("memory", timeout: 2, maxBytes: 128 * 1_024 * 1_024) == nil }) else { return false }
        let done = DispatchSemaphore(value: 0), task = Task.detached {
            _ = probe("timeout", timeout: 2)
            done.signal()
        }
        Thread.sleep(forTimeInterval: 0.05)
        return check("cancellation", limit: .seconds(1)) {
            task.cancel()
            return done.wait(timeout: .now() + 1) == .success
        }
    }
    #endif

    private static func runWorker(arguments: [String], timeout: TimeInterval, maximumResidentBytes: UInt64, maximumOutputBytes: Int, environmentOverrides: [String: String] = [:]) -> Data? {
        guard !Task.isCancelled, maximumOutputBytes > 0, let url = workerURL() else { return nil }
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        defer { close(fds[0]) }
        var actions: posix_spawn_file_actions_t?, attrs: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attrs)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attrs)
        }
        posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let env = ["LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory()].merging(environmentOverrides) { _, new in new }
        var argv = ([url.path] + arguments).map { strdup($0) } + [nil], envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, url.path, &actions, &attrs, &argv, &envp)
        close(fds[1])
        guard spawned == 0 else { return nil }
        var exited = false, eof = false, status: Int32 = 0
        defer {
            if !exited {
                kill(pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            }
        }
        guard fcntl(fds[0], F_SETFL, O_NONBLOCK) != -1 else { return nil }
        var output = Data(), buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            guard !Task.isCancelled, ContinuousClock.now < deadline, workerResidentBytes(pid).map({ $0 <= maximumResidentBytes }) != false else { return nil }
            var readCount = 0
            if !eof {
                readCount = read(fds[0], &buffer, buffer.count)
                if readCount > 0 {
                    guard output.count + readCount <= maximumOutputBytes else { return nil }
                    output.append(contentsOf: buffer.prefix(readCount))
                } else if readCount == 0 { eof = true }
                else if errno != EAGAIN && errno != EINTR { return nil }
            }
            if !exited { exited = waitpid(pid, &status, WNOHANG) == pid }
            if exited && eof { return status == 0 ? output : nil }
            if readCount <= 0 {
                let rem = ContinuousClock.now.duration(to: deadline)
                let sliceMS = Int32(max(1, min(20, rem.components.seconds * 1_000 + rem.components.attoseconds / 1_000_000_000_000_000)))
                var pfd = pollfd(fd: fds[0], events: Int16(POLLIN), revents: 0)
                _ = eof ? poll(nil, 0, min(sliceMS, 5)) : poll(&pfd, 1, sliceMS)
            }
        }
    }

    private static func workerURL() -> URL? {
        ([Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(workerName)")]
            + [Bundle.main.executableURL, ProcessInfo.processInfo.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL }]
                .compactMap { $0?.deletingLastPathComponent().appendingPathComponent(workerName) })
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    private static func workerResidentBytes(_ pid: pid_t) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return withUnsafeMutablePointer(to: &info) { proc_pidinfo(pid, PROC_PIDTASKINFO, 0, $0, size) } == size ? info.pti_resident_size : nil
    }
}
