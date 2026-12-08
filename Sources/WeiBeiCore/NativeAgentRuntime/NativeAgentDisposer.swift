import Foundation

/// Registration that returns an idempotent disposer (Cordis effect discipline).
public struct NativeRegistration: Sendable {
    private let _dispose: @Sendable () -> Void
    private let disposed = NativeLockedFlag()
    public init(dispose: @escaping @Sendable () -> Void) { _dispose = dispose }
    public func dispose() { if disposed.mark() { _dispose() } }
}

final class NativeLockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func mark() -> Bool {
        lock.withLock {
            if value { return false }
            value = true
            return true
        }
    }
}

extension String {
    var trimmedNonEmpty: String? {
        let s = trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}
