import Foundation

/// Serial-queue admission for hover-driven previews: let the running operation finish,
/// cancel all queued-but-unstarted operations, and enqueue the newest one next.
enum LatestFirstSerialQueue {
    static func enqueue(_ operation: Operation, on queue: OperationQueue) {
        for pending in queue.operations where !pending.isExecuting {
            pending.cancel()
        }
        queue.addOperation(operation)
    }
}
