import Foundation

/// Publish the first fragment immediately, coalesce bursts to the renderer's cadence,
/// and let completion, cancellation or a hidden surface land the exact provider text.
@MainActor
final class AgentStreamingDisplayPump {
    private let publish: @MainActor (String) -> Void
    private let didDrain: @MainActor () -> Void
    private var task: Task<Void, Never>?
    private var pending: String?

    init(publish: @escaping @MainActor (String) -> Void, didDrain: @escaping @MainActor () -> Void) {
        self.publish = publish
        self.didDrain = didDrain
    }

    func enqueue(cumulativeText: String) {
        guard task == nil else { pending = cumulativeText; return }
        publish(cumulativeText)
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard let self else { return }
                guard let latest = self.pending else { self.task = nil; return }
                self.pending = nil
                self.publish(latest)
            }
        }
    }

    func replaceImmediately(cumulativeText: String) {
        stopAndReset()
        publish(cumulativeText)
    }

    func finish(cumulativeText: String) {
        replaceImmediately(cumulativeText: cumulativeText)
        didDrain()
    }

    func stopAndReset() {
        task?.cancel()
        task = nil
        pending = nil
    }
}
