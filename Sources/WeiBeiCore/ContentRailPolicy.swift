import Foundation

public enum ContentRailPresentation: Equatable, Sendable { case railOnly, content }

public enum ContentRailPolicy {
    /// Once pressed, a compressed rail moves by the normal full-size tick interval.
    public static let tickSpacing: CGFloat = 11
    public static func scrubIndex(start: Int, translation: CGFloat, count: Int) -> Int? {
        guard count > 0, translation.isFinite else { return nil }
        let offset = Int((translation / tickSpacing).rounded())
        return min(max(0, start + offset), count - 1)
    }

    public static let dormantWidth: CGFloat = 28, magneticSnapDistance: CGFloat = 10
    public static let railOnlyThreshold: CGFloat = dormantWidth + magneticSnapDistance, snapThreshold: CGFloat = railOnlyThreshold
    public static let readableWidth: CGFloat = 240, defaultReadableWidth: CGFloat = 420
    public static let expansionMinimumWidth: CGFloat = 300, expansionPreferredWidth: CGFloat = 340, expansionMaximumWidth: CGFloat = 380
    public static let previewMinimumWidth: CGFloat = 140, previewMaximumWidth: CGFloat = 360, dormantPreviewWidth: CGFloat = 280, previewImageMinimumWidth: CGFloat = 240

    public static func dividerWidths(
        _ widths: [CGFloat], divider: Int, equalize: Bool = false, skipSnap: Bool = false
    ) -> [CGFloat] {
        guard !skipSnap, widths.indices.contains(divider), widths.indices.contains(divider + 1) else { return widths }
        let (left, right) = (widths[divider], widths[divider + 1])
        let total = left + right
        guard left.isFinite, right.isFinite, left >= 0, right >= 0, total > 0 else { return widths }
        let target: CGFloat
        if equalize { target = total / 2 }
        else if left <= snapThreshold { target = min(dormantWidth, left) }
        else if right <= snapThreshold { target = total - min(dormantWidth, right) }
        else {
            guard let nearest = ([0.25, 0.5, 0.75] as [CGFloat]).map({ total * $0 })
                .filter({ $0 >= readableWidth && total - $0 >= readableWidth })
                .min(by: { abs($0 - left) < abs($1 - left) }),
                abs(nearest - left) <= magneticSnapDistance else { return widths }
            target = nearest
        }
        var result = widths
        (result[divider], result[divider + 1]) = (target, total - target)
        return result
    }

    public static func presentation(availableWidth: CGFloat, allowsRailOnly: Bool) -> ContentRailPresentation {
        allowsRailOnly && availableWidth <= railOnlyThreshold ? .railOnly : .content
    }
    public static func expansionWidth(recentWidth: CGFloat?) -> CGFloat {
        min(expansionMaximumWidth, max(expansionMinimumWidth, recentWidth ?? expansionPreferredWidth))
    }
    public static func previewWidth(totalWidth: CGFloat, previewLeadingX: CGFloat, trailingInset: CGFloat = 8, isRailOnly: Bool = false) -> CGFloat? {
        if isRailOnly { return dormantPreviewWidth }
        let available = totalWidth - previewLeadingX - trailingInset
        return available >= previewMinimumWidth ? min(previewMaximumWidth, available) : nil
    }
}
