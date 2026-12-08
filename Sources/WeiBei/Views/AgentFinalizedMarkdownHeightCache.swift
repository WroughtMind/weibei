import Foundation

enum AgentFinalizedMarkdownHeightCache {
    static let capacity = 256
    private static let lock = NSLock()
    private static var values: [String: CGFloat] = [:]
    private static var recentlyUsed: [String] = []

    static func height(for key: String) -> CGFloat? {
        withLock {
            guard let height = values[key] else { return nil }
            touchLocked(key)
            return height
        }
    }

    static func store(_ height: CGFloat, for key: String) {
        guard height.isFinite, height > 0 else { return }
        withLock {
            if let existing = values[key], abs(existing - height) < 2 {
                touchLocked(key)
                return
            }
            values[key] = height
            touchLocked(key)
            while recentlyUsed.count > capacity {
                values.removeValue(forKey: recentlyUsed.removeFirst())
            }
        }
    }

    static func cacheKey(messageID: UUID?, text: String, widthBucket: Int, wideTypography: Bool, textScale: CGFloat = 1) -> String {
        "\(messageID?.uuidString ?? "anon"):\(text.hashValue):w\(widthBucket):\(wideTypography ? "wide" : "compact"):s\(textScale)"
    }

    static func widthBucket(_ width: CGFloat) -> Int {
        max(Int((width / 24.0).rounded(.down)) * 24, 0)
    }

    static func resetForTesting() {
        withLock {
            values.removeAll()
            recentlyUsed.removeAll()
        }
    }

    static var storedKeyCountForTesting: Int {
        withLock { values.count }
    }

    private static func touchLocked(_ key: String) {
        recentlyUsed.removeAll { $0 == key }
        recentlyUsed.append(key)
    }

    private static func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
