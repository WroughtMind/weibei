import UIKit

/// Vertical conversation layout: one section per message, items stacked at bodyWidth.
final class ConversationLayout: UICollectionViewLayout {
    var sectionInset = UIEdgeInsets(top: 14, left: 0, bottom: 10, right: 0)
    var topInset: CGFloat = 0, itemWidth: CGFloat = 0
    var itemHeight: ((IndexPath) -> CGFloat)?
    var replyStartSection: (() -> Int?)?
    var onContentHeightChanged: ((CGFloat) -> Void)?

    private var sections: [(minY: CGFloat, maxY: CGFloat, items: [UICollectionViewLayoutAttributes])] = []
    private var contentHeight: CGFloat = 0, needsRebuild = true

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        needsRebuild = true
        super.invalidateLayout(with: context)
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        abs(newBounds.width - (collectionView?.bounds.width ?? 0)) > 0.5
            || abs(newBounds.height - (collectionView?.bounds.height ?? 0)) > 0.5
    }

    override func prepare() {
        super.prepare()
        guard needsRebuild, let cv = collectionView else { return }
        needsRebuild = false
        var y = topInset
        let x = sectionInset.left, sectionCount = cv.numberOfSections
        sections.removeAll(keepingCapacity: true)
        sections.reserveCapacity(sectionCount)
        for section in 0..<sectionCount {
            let minY = y, count = cv.numberOfItems(inSection: section)
            y += sectionInset.top
            var items: [UICollectionViewLayoutAttributes] = []
            items.reserveCapacity(count)
            for item in 0..<count {
                let path = IndexPath(item: item, section: section), h = itemHeight?(path) ?? 0
                let attrs = UICollectionViewLayoutAttributes(forCellWith: path)
                attrs.frame = CGRect(x: x, y: y, width: itemWidth, height: h)
                items.append(attrs)
                y += h
            }
            y += sectionInset.bottom
            sections.append((minY, y, items))
        }
        var nextHeight = y
        if let s = replyStartSection?(), sections.indices.contains(s) {
            nextHeight = max(y, sections[s].minY - topInset + cv.bounds.height)
        }
        if contentHeight != nextHeight {
            contentHeight = nextHeight
            onContentHeightChanged?(contentHeight)
        }
    }

    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: contentHeight) }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !sections.isEmpty else { return [] }
        var low = 0, high = sections.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sections[mid].maxY < rect.minY { low = mid + 1 } else { high = mid }
        }
        var result: [UICollectionViewLayoutAttributes] = []
        for s in sections[low...] {
            if s.minY > rect.maxY { break }
            result.append(contentsOf: s.items.filter { $0.frame.intersects(rect) })
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard sections.indices.contains(indexPath.section), sections[indexPath.section].items.indices.contains(indexPath.item) else { return nil }
        return sections[indexPath.section].items[indexPath.item]
    }
}
