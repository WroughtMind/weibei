import Foundation

/// Suppresses empty PDFKit selection pulses that arrive right after a real selection.
public struct PDFSelectionReportGate: Equatable, Sendable {
    public var isTracking = false
    public var lastNonEmptyAt: TimeInterval = 0
    public static let emptySuppression: TimeInterval = 0.16

    public init() {}

    public mutating func beginTracking() {
        isTracking = true
        lastNonEmptyAt = 0
    }

    public mutating func endTracking() { isTracking = false }

    public mutating func shouldPublish(text: String, now: TimeInterval) -> Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return !isTracking && !(lastNonEmptyAt > 0 && now - lastNonEmptyAt < Self.emptySuppression)
        }
        lastNonEmptyAt = now
        return true
    }
}
