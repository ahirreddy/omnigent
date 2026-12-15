#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Single rows in the component catalog use the same cell as the sidebar table.
  extension SessionRow: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileRecentSessionCell
    func makeControl(context: Context) -> MobileRecentSessionCell {
      MobileRecentSessionCell(standalone: MobileStandaloneSessionRow())
    }

    func refresh(_ cell: MobileRecentSessionCell, context: Context) {
      cell.show(standaloneSource, environment: context.environment)
      cell.markSelected(standaloneSelection, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control cell: MobileRecentSessionCell, context: Context
    ) -> CGSize? {
      let ideal = cell.standaloneSize
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal.width
      return CGSize(width: width, height: ideal.height)
    }
  }

  /// Standalone rows receive a bound rename draft and have no table delegate to supply a menu.
  final class MobileStandaloneSessionRow: NSObject, UIContextMenuInteractionDelegate,
    UITextFieldDelegate
  {
    private weak var cell: MobileRecentSessionCell?
    private weak var face: MobileSessionFaceView?
    private let help = UIToolTipInteraction()
    private var hovered = false
    private var lookup: SidebarCreatorTooltip?
    private var creatorTitle: String?
    private var row: SessionRow?

    func attach(to cell: MobileRecentSessionCell) {
      self.cell = cell
      cell.backgroundConfiguration = .clear()
      cell.addInteraction(UIContextMenuInteraction(delegate: self))
      cell.addInteraction(help)
      cell.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      cell?.menuConfiguration()
    }

    func show(_ row: SessionRow, face: MobileSessionFaceView, enabled: Bool) {
      if row.session.id != self.row?.session.id || row.inlineRename == nil {
        removeEditor()
      }
      self.row = row
      self.face = face
      updateHelp()
      face.isAccessibilityElement = row.inlineRename == nil
      face.accessibilityTraits =
        row.isSelecting && row.isChecked ? [.staticText, .selected] : .staticText
      guard let rename = row.inlineRename else { return }
      let editor = face.titleEditor ?? makeEditor(in: face)
      editor.font = face.title.font
      editor.isEnabled = enabled
      if editor.text != rename.text.wrappedValue { editor.text = rename.text.wrappedValue }
    }

    private func makeEditor(in face: MobileSessionFaceView) -> UITextField {
      let editor = face.installTitleEditor(delegate: self)
      editor.addTarget(self, action: #selector(textChanged), for: .editingChanged)
      Task { [weak face, weak editor] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        guard let editor, face?.titleEditor === editor, editor.window != nil else { return }
        editor.becomeFirstResponder()
      }
      return editor
    }

    private func removeEditor() {
      guard let face, let editor = face.titleEditor else { return }
      editor.delegate = nil
      face.titleEditor = nil
      face.isAccessibilityElement = true
    }

    @objc private func textChanged(_ field: UITextField) {
      guard face?.titleEditor === field else { return }
      row?.inlineRename?.text.wrappedValue = field.text ?? ""
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      textField.resignFirstResponder()
      return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
      guard face?.titleEditor === textField, let rename = row?.inlineRename else { return }
      textChanged(textField)
      removeEditor()
      rename.commit()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      let active = gesture.state == .began || gesture.state == .changed
      guard active != hovered else { return }
      hovered = active
      updateHelp()
    }

    private func updateHelp() {
      guard let row else { return }
      let request = row.creatorLookup?.request(
        for: row.session.id, creator: row.info.creatorSessionID, hovered: hovered)
      if lookup?.request != request {
        lookup = nil
        creatorTitle = nil
        if let request, let source = row.creatorLookup {
          creatorTitle = "…"
          lookup = SidebarCreatorTooltip(request, lookup: source) { [weak self] title in
            self?.creatorTitle = title
            self?.updateHelp()
          }
        }
      }
      help.defaultToolTip = SessionRowTooltip.text(
        row.session, info: row.info, now: row.now ?? Date(), family: row.familyDetail,
        creatorTitle: creatorTitle)
    }
  }
#endif
