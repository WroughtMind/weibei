#if WEIBEI_ACCEPTANCE_CHECKS
import UIKit

final class WorkspaceController: UIViewController {
    let conversation = ConversationController(fixtureMode: true)
    private let panel = UIView(), divider = UIView(), editor = UITextView()
    private let mode = UISegmentedControl(items: ["阅读材料", "实验笔记"])
    private let excerpt = UIButton(type: .system)
    private var panelWidth: CGFloat = 244, dragWidth: CGFloat = 244, notes = "", panelVisible = true

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        addChild(conversation)
        [conversation.view, panel, divider].forEach(view.addSubview)
        conversation.didMove(toParent: self)
        panel.backgroundColor = .secondarySystemBackground
        [mode, editor, excerpt].forEach(panel.addSubview)
        mode.selectedSegmentIndex = 0
        mode.addTarget(self, action: #selector(changeMode), for: .valueChanged)
        editor.text = LabFixture.source
        editor.isEditable = false
        editor.font = .systemFont(ofSize: 16)
        editor.backgroundColor = .clear
        editor.textContainerInset = UIEdgeInsets(top: 16, left: 6, bottom: 16, right: 6)
        editor.accessibilityLabel = "阅读材料正文"
        excerpt.setTitle("将选中文字带入提问", for: .normal)
        excerpt.addTarget(self, action: #selector(quoteMaterial), for: .touchUpInside)
        divider.backgroundColor = .separator
        divider.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizePanel(_:))))
        conversation.openWorkspace = { [weak self] in self?.showPanel(tab: $0) }
        conversation.toggleWorkspace = { [weak self] in
            guard let self else { return }
            saveDraft()
            panelVisible.toggle()
            view.setNeedsLayout()
        }
        conversation.saveNote = { [weak self] text in
            guard let self else { return }
            saveDraft()
            notes += (notes.isEmpty ? "" : "\n\n") + text
            showPanel(tab: 1)
        }
    }

    private func showPanel(tab: Int) {
        saveDraft()
        panelVisible = true
        mode.selectedSegmentIndex = tab
        changeMode()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let a = view.bounds.inset(by: view.safeAreaInsets)
        let w = panelVisible ? min(panelWidth, a.width * 0.42) : 0
        (panel.isHidden, divider.isHidden) = (!panelVisible, !panelVisible)
        panel.frame = CGRect(x: a.minX, y: a.minY, width: w, height: a.height)
        divider.frame = CGRect(x: w - 2, y: a.minY, width: 4, height: a.height)
        conversation.view.frame = CGRect(x: w, y: a.minY, width: a.width - w, height: a.height)
        mode.frame = CGRect(x: 14, y: 14, width: w - 28, height: 30)
        editor.frame = CGRect(x: 8, y: 52, width: w - 16, height: a.height - 110)
        excerpt.frame = CGRect(x: 12, y: a.height - 46, width: w - 24, height: 32)
    }

    private func saveDraft() { if mode.selectedSegmentIndex == 1 { notes = editor.text } }
    @objc private func changeMode() {
        let isNotes = mode.selectedSegmentIndex == 1
        if !isNotes && editor.isEditable { notes = editor.text }
        (editor.text, editor.isEditable, editor.accessibilityLabel) = (isNotes ? notes : LabFixture.source, isNotes, isNotes ? "实验笔记编辑器" : "阅读材料正文")
    }
    @objc private func quoteMaterial() {
        if editor.selectedRange.length > 0 { conversation.quote((editor.text as NSString).substring(with: editor.selectedRange)) }
    }
    @objc private func resizePanel(_ g: UIPanGestureRecognizer) {
        if g.state == .began { dragWidth = panelWidth }
        panelWidth = min(420, max(180, dragWidth + g.translation(in: view).x))
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }
}
#endif
