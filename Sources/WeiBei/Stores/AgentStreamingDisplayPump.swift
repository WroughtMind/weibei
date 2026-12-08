import Foundation

@MainActor
final class AgentStreamingDisplayPump {
    static let bufferNanoseconds: UInt64 = 80_000_000, tickNanoseconds: UInt64 = 33_000_000
    static let charactersPerTick = 4, catchUpCharactersPerTick = 6, catchUpBacklogThreshold = 120, normalBacklogThreshold = 40

    struct Hooks {
        let append, replace: @MainActor (String) -> Void
        let didDrain: @MainActor () -> Void
    }

    private let hooks: Hooks
    private var task: Task<Void, Never>?
    private var receivedText = ""
    private var pending: [Character] = []
    private var pendingOffset = 0
    private var inputFinished = false, isCatchingUp = false

    init(hooks: Hooks) { self.hooks = hooks }
    var isRunning: Bool { task != nil }
    var pendingCharacterCount: Int { pending.count - pendingOffset }

    func enqueue(cumulativeText: String) {
        guard cumulativeText != receivedText else { return }
        guard cumulativeText.hasPrefix(receivedText) else {
            replaceImmediately(cumulativeText: cumulativeText)
            return
        }
        pending.append(contentsOf: cumulativeText.dropFirst(receivedText.count))
        receivedText = cumulativeText
        scheduleAfterBufferIfNeeded()
    }

    func finish(cumulativeText: String) {
        enqueue(cumulativeText: cumulativeText)
        inputFinished = true
        if pendingCharacterCount == 0 {
            task?.cancel()
            task = nil
            hooks.didDrain()
        }
    }

    func replaceImmediately(cumulativeText: String) {
        resetQueue(receivedText: cumulativeText)
        hooks.replace(cumulativeText)
        if inputFinished { hooks.didDrain() }
    }

    func settleImmediately(cumulativeText: String) {
        resetQueue(receivedText: cumulativeText)
        inputFinished = true
        hooks.replace(cumulativeText)
        hooks.didDrain()
    }

    func stopAndReset() {
        resetQueue(receivedText: "")
        inputFinished = false
    }

    func stepOnce() {
        guard pendingCharacterCount > 0 else { return }
        if isCatchingUp {
            if pendingCharacterCount < Self.normalBacklogThreshold { isCatchingUp = false }
        } else if pendingCharacterCount > Self.catchUpBacklogThreshold {
            isCatchingUp = true
        }
        let end = min(pending.count, pendingOffset + (isCatchingUp ? Self.catchUpCharactersPerTick : Self.charactersPerTick))
        hooks.append(String(pending[pendingOffset..<end]))
        pendingOffset = end
        guard pendingOffset == pending.count else { return }
        pending.removeAll(keepingCapacity: true)
        task?.cancel()
        (pendingOffset, task) = (0, nil)
        if inputFinished { hooks.didDrain() }
    }

    private func resetQueue(receivedText: String) {
        task?.cancel()
        pending.removeAll(keepingCapacity: true)
        (task, self.receivedText, pendingOffset, isCatchingUp) = (nil, receivedText, 0, false)
    }

    private func scheduleAfterBufferIfNeeded() {
        guard pendingCharacterCount > 0, task == nil else { return }
        task = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: Self.bufferNanoseconds) } catch { return }
            while !Task.isCancelled {
                guard let self else { return }
                self.stepOnce()
                if self.pendingCharacterCount == 0 { return }
                do { try await Task.sleep(nanoseconds: Self.tickNanoseconds) } catch { return }
            }
        }
    }
}
