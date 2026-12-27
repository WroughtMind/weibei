import UIKit

final class MessageCell: UICollectionViewCell {
    private(set) var body: BlockView?
    private(set) var auxiliary: UIView?
    private let title = UILabel(), actions = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .secondaryLabel
        (actions.axis, actions.spacing, actions.alignment) = (.horizontal, 20, .center)
        [title, actions].forEach(contentView.addSubview)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.layer.removeAllAnimations()
        (contentView.alpha, contentView.transform) = (1, .identity)
        unbind()
    }

    private func unbind() {
        if body?.superview === contentView {
            body?.saveInteractionState()
            body?.removeFromSuperview()
        }
        if auxiliary?.superview === contentView { auxiliary?.removeFromSuperview() }
        (body, auxiliary, title.isHidden, actions.isHidden) = (nil, nil, true, true)
        actions.arrangedSubviews.forEach {
            actions.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
    }

    func show(body: BlockView) {
        if self.body !== body {
            unbind()
            self.body = body
        }
        if body.superview !== contentView { contentView.addSubview(body) }
        (title.isHidden, actions.isHidden) = (true, true)
        body.restoreInteractionState()
        setNeedsLayout()
    }

    func showAuxiliary(_ view: UIView) {
        if auxiliary !== view {
            unbind()
            auxiliary = view
        }
        if view.superview !== contentView { contentView.addSubview(view) }
        view.frame = bounds
    }

    func showHeader(_ message: LabMessage) {
        unbind()
        (title.text, title.isHidden) = (message.original == nil ? message.author : nil, false)
    }

    func showActions(_ message: LabMessage, copy: @escaping () -> Void, quote: @escaping () -> Void, source: @escaping () -> Void) {
        unbind()
        actions.isHidden = false
        for (name, symbol, action) in [
            (CatalystInterfaceCopy.text("复制整条回答", "Copy the whole answer"), "doc.on.doc", copy),
            (CatalystInterfaceCopy.text("引用到输入框", "Quote into the input"), "text.quote", quote),
            (CatalystInterfaceCopy.text("查看来源文稿", "View source document"), "book", source)
        ] {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: symbol), for: .normal)
            (button.tintColor, button.accessibilityLabel) = (.secondaryLabel, name)
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
            actions.addArrangedSubview(button)
        }
        let status = UILabel()
        (status.font, status.textColor) = (.systemFont(ofSize: 12), .tertiaryLabel)
        status.text = message.state == .streaming ? CatalystInterfaceCopy.text("正在重放…", "Replaying…")
            : (message.state == .stopped ? CatalystInterfaceCopy.text("已停止 · 正文保留", "Stopped · text kept") : "")
        actions.addArrangedSubview(status)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        body?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: body?.record?.height ?? 0)
        auxiliary?.frame = bounds
        title.frame = bounds
        actions.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 34)
    }
}
