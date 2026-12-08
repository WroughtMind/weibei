import Darwin
import Foundation
import PDFKit

private enum PDFTextWorkerExit: Int32 { case invalidArguments = 2, resourceLimit = 3, unreadablePage = 4 }
private struct WorkerResponse: Encodable { var pages: [WorkerPage] }
private struct WorkerPage: Encodable { var pageIndex: Int, status: String, text: String }
private func fail(_ reason: PDFTextWorkerExit) -> Never { exit(reason.rawValue) }

var cpuLimit = rlimit(rlim_cur: 3, rlim_max: 3)
guard setrlimit(RLIMIT_CPU, &cpuLimit) == 0 else { fail(.resourceLimit) }

#if DEBUG
if ProcessInfo.processInfo.environment["WEIBEI_PDF_WORKER_SAFETY_TEST"] == "1",
   CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--safety-probe" {
    switch CommandLine.arguments[2] {
    case "normal": FileHandle.standardOutput.write(Data("verification-ok\n".utf8))
    case "timeout": Thread.sleep(forTimeInterval: 5)
    case "output": FileHandle.standardOutput.write(Data(repeating: 65, count: 2 * 1_024 * 1_024))
    case "memory":
        var allocation = Data(count: 256 * 1_024 * 1_024)
        allocation.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for offset in stride(from: 0, to: bytes.count, by: 4_096) { base.storeBytes(of: UInt8(1), toByteOffset: offset, as: UInt8.self) }
        }
        withExtendedLifetime(allocation) { Thread.sleep(forTimeInterval: 5) }
    default: fail(.invalidArguments)
    }
    exit(0)
}
#endif

guard CommandLine.arguments.count == 4,
      let maxChars = Int(CommandLine.arguments[3]), maxChars > 0, maxChars <= 1_000_000 else { fail(.invalidArguments) }
let pageIndexes = CommandLine.arguments[2].split(separator: ",").compactMap { Int($0) }
guard !pageIndexes.isEmpty, pageIndexes.count <= 16, pageIndexes.allSatisfy({ $0 >= 0 }) else { fail(.invalidArguments) }
guard let document = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1])) else { fail(.unreadablePage) }

let maxUTF8Bytes = maxChars * 4
private let pages = pageIndexes.map { pageIndex -> WorkerPage in
    guard pageIndex < document.pageCount,
          let rawText = document.page(at: pageIndex)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) else {
        return WorkerPage(pageIndex: pageIndex, status: "missing", text: "")
    }
    var text = "", utf8Bytes = 0
    text.reserveCapacity(min(rawText.count, maxChars))
    for ch in rawText.prefix(maxChars) {
        let n = ch.utf8.count
        guard utf8Bytes + n <= maxUTF8Bytes else { break }
        text.append(ch)
        utf8Bytes += n
    }
    return WorkerPage(pageIndex: pageIndex, status: rawText.count > text.count ? "partial" : "complete", text: text)
}
guard let output = try? JSONEncoder().encode(WorkerResponse(pages: pages)) else { fail(.unreadablePage) }
FileHandle.standardOutput.write(output)
