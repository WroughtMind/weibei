import UIKit
import Litext

final class ConversationSelection: NSObject, TextLabelViewDelegate, UIContextMenuInteractionDelegate {
    struct Position: Equatable { let blockID: String, character: Int }
    private struct AttachmentSelection: Equatable { let blockID: String, index: Int, range: NSRange }
    private struct ResolvedSelection { let startCoord: (Int, Int), endCoord: (Int, Int), start: Position, end: Position, forward: Bool }
    private struct Binding {
        weak var body: BlockView?, label: TextLabelView?, forwardingDelegate: TextLabelViewDelegate?
        let attachmentIndex: Int?
        var isCurrent: Bool {
            guard let body, let label else { return false }
            return attachmentIndex.map { body.attachmentLabels.indices.contains($0) && body.attachmentLabels[$0] === label } ?? (body.label === label)
        }
    }

    private weak var controller: ConversationController?, pressLabel: TextLabelView?, observedScroller: UIScrollView?
    private var bindings: [ObjectIdentifier: Binding] = [:], origin: Position?, end: Position?, attachmentSelection: AttachmentSelection?
    private var pressOrigin: Position?, pressLocation: CGPoint?, dragging = false, painting = false, scrollObservation: NSKeyValueObservation?
    private(set) var isInteracting = false
    var changed: (() -> Void)?, geometryChanged: (() -> Void)?

    init(controller: ConversationController) { self.controller = controller }
    var hasSelection: Bool { attachmentSelection.map { $0.range.length > 0 && locate($0.blockID) != nil } ?? orderedSelection().map { $0.start != $0.end } ?? false }
    var ownsFirstResponder: Bool { bindings.values.contains { $0.isCurrent && $0.label?.isFirstResponder == true } }
    var prefersFirstRect: Bool { orderedSelection()?.forward == false }
    var messageID: UUID? {
        (attachmentSelection?.blockID ?? orderedSelection()?.start.blockID).flatMap(locate).flatMap { c in controller.flatMap { UUID(uuidString: $0.messages[c.0].blocks[c.1].messageID) } }
    }

    func bind(_ body: BlockView) {
        bindings = bindings.filter { $0.value.body != nil && $0.value.label != nil }
        for (idx, label) in [(Int?.none, body.label)] + body.attachmentLabels.enumerated().map({ ($0.offset, $0.element) }) {
            let key = ObjectIdentifier(label), fwd = label.delegate === self ? bindings[key]?.forwardingDelegate : label.delegate
            bindings[key] = Binding(body: body, label: label, forwardingDelegate: fwd, attachmentIndex: idx)
            if label.delegate !== self {
                label.delegate = self
                label.interactions.filter { $0 is UIContextMenuInteraction }.forEach(label.removeInteraction)
                label.addInteraction(UIContextMenuInteraction(delegate: self))
            }
            if label.selectionBackgroundColor != .clear { label.selectionBackgroundColor = .clear }
            (label.isAccessibilityElement, label.accessibilityLabel) = (true, label.attributedText.string)
        }
        paint(body)
    }

    private var bodies: [BlockView] {
        var seen: Set<ObjectIdentifier> = []
        return bindings.values.compactMap { $0.body.flatMap { seen.insert(ObjectIdentifier($0)).inserted ? $0 : nil } }
    }
    private func activeBinding(for view: UIView) -> Binding? { bindings[ObjectIdentifier(view)].flatMap { $0.isCurrent ? $0 : nil } }
    private func resetDrag() { (isInteracting, pressOrigin, pressLocation, pressLabel, dragging) = (false, nil, nil, nil, false) }
    private func finishUpdate() {
        paintAll()
        changed?()
    }
    private func withPainting<T>(_ work: () -> T) -> T {
        let was = painting
        painting = true
        defer { painting = was }
        return work()
    }

    func clear() {
        (origin, end, attachmentSelection, scrollObservation, observedScroller) = (nil, nil, nil, nil, nil)
        resetDrag()
        withPainting {
            bindings.values.forEach { $0.label?.selectionRange = nil }
            controller?.messages.flatMap(\.blocks).filter { !$0.attachmentSelections.isEmpty }.forEach { $0.attachmentSelections = [] }
        }
        finishUpdate()
    }
    func select(from: Position, to: Position) {
        (origin, end, attachmentSelection) = (from, to, nil)
        finishUpdate()
    }
    func reconcileWithMessages() {
        if (origin != nil || attachmentSelection != nil), !hasSelection { return clear() }
        paintAll()
        geometryChanged?()
    }
    func beginInteraction(at point: CGPoint, hitView: UIView?) {
        if hitView is HorizontalScrollBar { return }
        clear()
        (isInteracting, pressLocation) = (true, controller?.collection.convert(point, to: controller?.view))
        if let hitView, let b = sequence(first: hitView, next: \.superview).lazy.compactMap(activeBinding).first(where: { $0.body?.record != nil }),
           let body = b.body, let id = body.record?.id {
            pressLabel = b.label
            if b.attachmentIndex == nil, let c = controller {
                let start = Position(blockID: id, character: body.character(at: c.collection.convert(point, to: body)))
                (pressOrigin, origin, end) = (start, start, start)
            }
        }
        changed?()
    }
    func endInteraction() {
        resetDrag()
        DispatchQueue.main.async { [weak self] in self?.changed?() }
    }

    func textLabelView(_ label: TextLabelView, didChangeSelection range: NSRange?) {
        guard !painting, let b = activeBinding(for: label), let body = b.body, !body.isRestoringInteractionState,
              let id = body.record?.id, pressLabel === label || label.isFirstResponder else { return }
        if let idx = b.attachmentIndex {
            guard range != nil || (isInteracting && pressLabel === label) else { return }
            (origin, end, attachmentSelection) = (nil, nil, range.map { AttachmentSelection(blockID: id, index: idx, range: $0) })
            finishUpdate()
        } else if let range, !dragging {
            select(from: Position(blockID: id, character: range.location), to: Position(blockID: id, character: NSMaxRange(range)))
        }
    }
    func textLabelView(_ label: TextLabelView, didDragSelectionAt point: CGPoint) {
        if activeBinding(for: label)?.attachmentIndex != nil { geometryChanged?() }
    }
    func textLabelView(_ label: TextLabelView, didTapHighlightRegion region: TextLabel.HighlightRegion, at point: CGPoint) {
        guard let controller else { return }
        controller.tappedLinkPoint = label.convert(point, to: controller.view)
        defer { controller.tappedLinkPoint = nil }
        activeBinding(for: label)?.forwardingDelegate?.textLabelView(label, didTapHighlightRegion: region, at: point)
    }

    func moveInteraction(at point: CGPoint) {
        guard isInteracting, let c = controller, let pressOrigin, let pressLocation else { return }
        let vp = c.collection.convert(point, to: c.view)
        guard dragging || hypot(vp.x - pressLocation.x, vp.y - pressLocation.y) > 3 else { return }
        dragging = true
        var loc = point
        let edge: CGFloat = 20, top = c.collection.contentOffset.y, bottom = top + c.collection.bounds.height
        if loc.y < top + edge || loc.y > bottom - edge {
            c.selectionScroll(by: loc.y < top + edge ? loc.y - top - edge : loc.y - bottom + edge)
            loc = c.view.convert(vp, to: c.collection)
        }
        let target = c.collection.indexPathsForVisibleItems.compactMap { path -> (CGFloat, BlockView)? in
            guard let body = (c.collection.cellForItem(at: path) as? MessageCell)?.body, case .markdown = body.record?.kind,
                  let f = c.collection.layoutAttributesForItem(at: path)?.frame else { return nil }
            return (max(f.minY - loc.y, loc.y - f.maxY, 0), body)
        }.min(by: { $0.0 < $1.0 })?.1
        guard let target, let id = target.record?.id else { return }
        let next = Position(blockID: id, character: target.character(at: c.collection.convert(loc, to: target)))
        if origin != pressOrigin || end != next || attachmentSelection != nil { select(from: pressOrigin, to: next) }
    }

    private func locate(_ blockID: String) -> (Int, Int)? {
        guard let msgs = controller?.messages else { return nil }
        if let s = blockID.lastIndex(of: "/"), let b = Int(blockID[blockID.index(after: s)...]),
           let m = msgs.firstIndex(where: { $0.id == blockID[..<s] }),
           msgs[m].blocks.indices.contains(b), msgs[m].blocks[b].id == blockID { return (m, b) }
        return msgs.enumerated().lazy.compactMap { m, msg in msg.blocks.firstIndex(where: { $0.id == blockID }).map { (m, $0) } }.first
    }
    private func orderedSelection() -> ResolvedSelection? {
        guard let origin, let end, let a = locate(origin.blockID), let b = locate(end.blockID) else { return nil }
        let fwd = a < b || (a == b && origin.character <= end.character)
        return ResolvedSelection(startCoord: fwd ? a : b, endCoord: fwd ? b : a, start: fwd ? origin : end, end: fwd ? end : origin, forward: fwd)
    }
    private func range(for body: BlockView, coord: (Int, Int)? = nil, selection: ResolvedSelection?) -> NSRange? {
        guard let sel = selection, let id = body.record?.id, let pos = coord ?? locate(id), pos >= sel.startCoord && pos <= sel.endCoord else { return nil }
        let len = body.label.attributedText.length, start = id == sel.start.blockID ? min(len, sel.start.character) : 0
        return NSRange(location: start, length: max(0, (id == sel.end.blockID ? min(len, sel.end.character) : len) - start))
    }

    func paint(_ body: BlockView) { paint(body, selection: attachmentSelection == nil ? orderedSelection() : nil) }
    private func paint(_ body: BlockView, selection: ResolvedSelection?) {
        if let a = attachmentSelection, a.blockID == body.record?.id {
            body.displayAttachmentSelection(at: a.index, range: a.range)
            if body.attachmentLabels.indices.contains(a.index), let start = body.attachmentLabels[a.index].superview,
               let sc = sequence(first: start, next: { $0 === body ? nil : $0.superview }).lazy.compactMap({ $0 as? UIScrollView }).first,
               observedScroller !== sc {
                observedScroller = sc
                scrollObservation = sc.observe(\.contentOffset, options: .new) { [weak self] _, _ in DispatchQueue.main.async { [weak self] in self?.geometryChanged?() } }
            }
        } else { body.displaySelection(selection.flatMap { range(for: body, selection: $0) }) }
    }
    private func paintAll() {
        withPainting {
            let resolved = attachmentSelection == nil ? orderedSelection() : nil
            bodies.forEach { paint($0, selection: resolved) }
            if attachmentSelection == nil { (scrollObservation, observedScroller) = (nil, nil) }
        }
    }

    func visibleSelectionRects(in view: UIView) -> [CGRect] {
        controller.map { c in bodies.filter { $0.isDescendant(of: c.collection) }.flatMap { b in b.displayedSelectionRects.map { b.convert($0, to: view) } } } ?? []
    }
    func text() -> String {
        guard let c = controller else { return "" }
        defer { paintAll() }
        return withPainting {
            if let a = attachmentSelection {
                guard let pos = locate(a.blockID) else { return "" }
                let labels = c.store.view(for: c.messages[pos.0].blocks[pos.1], width: c.bodyWidth).attachmentLabels
                return labels.indices.contains(a.index) ? BlockView.plainText(in: labels[a.index], range: a.range) : ""
            }
            guard let sel = orderedSelection(), sel.start != sel.end else { return "" }
            return (sel.startCoord.0...sel.endCoord.0).flatMap { m -> [String] in
                let blocks = c.messages[m].blocks, lo = m == sel.startCoord.0 ? sel.startCoord.1 : 0, hi = m == sel.endCoord.0 ? sel.endCoord.1 : blocks.count - 1
                return lo <= hi ? (lo...hi).map { b in
                    let body = c.store.view(for: blocks[b], width: c.bodyWidth)
                    return body.copyText(range: range(for: body, coord: (m, b), selection: sel))
                } : []
            }.joined(separator: "\n\n")
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let label = interaction.view as? TextLabelView, let record = bindings[ObjectIdentifier(label)]?.body?.record,
              let c = controller, let msg = c.messages.first(where: { $0.id == record.messageID }) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak c] _ in
            var actions = [UIAction]()
            if let selection = c?.selection, selection.hasSelection {
                actions.append(UIAction(title: CatalystInterfaceCopy.text("复制选区", "Copy selection")) { _ in c?.copySelection() })
            }
            if let action = record.node.copyAction {
                actions.append(UIAction(title: action.title) { _ in UIPasteboard.general.string = action.value })
            }
            let copy = msg.state == .streaming ? CatalystInterfaceCopy.text("复制已显示的文字", "Copy visible text")
                : CatalystInterfaceCopy.text("复制整条回答", "Copy the whole answer")
            actions.append(UIAction(title: copy) { _ in UIPasteboard.general.string = msg.copyableText })
            actions.append(UIAction(title: CatalystInterfaceCopy.text("复制 Markdown", "Copy Markdown")) { _ in UIPasteboard.general.string = msg.copyableMarkdown })
            if c?.isFloatingConversation == true {
                actions.append(UIAction(title: CatalystInterfaceCopy.text("引用到输入框", "Quote into the input"), image: UIImage(systemName: "text.quote")) { _ in c?.quote(msg.original?.text ?? msg.markdown, messageID: UUID(uuidString: msg.id)) })
            }
            if let sources = msg.original?.sources, !sources.isEmpty {
                actions += sources.map { src in UIAction(title: src.label, image: UIImage(systemName: "book")) { _ in c?.openSource?(src) } }
            } else if msg.original == nil {
                actions.append(UIAction(title: CatalystInterfaceCopy.text("查看来源文稿", "View source document")) { _ in c?.openWorkspace?(0) })
            }
            return UIMenu(children: actions)
        }
    }
}
