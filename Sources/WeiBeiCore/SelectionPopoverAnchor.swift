import Foundation

public struct SelectionPopoverAnchor: Equatable, Sendable {
    public var x, y: CGFloat
    public var prefersAbove: Bool
    public var textAnchor: SelectionTextAnchor?
    public var selectionHeight: CGFloat?

    public init(
        x: CGFloat, y: CGFloat, prefersAbove: Bool = false,
        textAnchor: SelectionTextAnchor? = nil, selectionHeight: CGFloat? = nil
    ) {
        (self.x, self.y, self.prefersAbove, self.textAnchor, self.selectionHeight) = (x, y, prefersAbove, textAnchor, selectionHeight)
    }
}
