#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileRecentSessionCell: MobileSidebarHomeController.Cell {
    private let feed = SidebarSessionFeed()
    private let standalone: MobileStandaloneSessionRow?
    private let face = MobileSessionFaceView()
    private let check = UIImageView()
    private let line = UIStackView()
    private var disclosure: TouchPrimaryActionButton?
    private var row: SessionRow?
    private(set) var source: SidebarSessionSource?
    private var environment = NativeViewContext()
    private var edit = SidebarInlineEdit()
    private var field: UITextField? { face.titleEditor }
    private var actionSurface: UIView { standalone == nil ? self : face }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      standalone = nil
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      configure()
    }

    init(standalone: MobileStandaloneSessionRow) {
      self.standalone = standalone
      super.init(style: .default, reuseIdentifier: nil)
      configure()
      standalone.attach(to: self)
    }

    private func configure() {
      line.addArrangedSubview(check)
      line.addArrangedSubview(face)
      line.spacing = Theme.Spacing.small
      line.alignment = .center
      line.translatesAutoresizingMaskIntoConstraints = false
      check.isHidden = true
      check.setContentHuggingPriority(.required, for: .horizontal)
      face.isAccessibilityElement = standalone != nil
      contentView.addSubview(line)
      let side: CGFloat = standalone == nil ? 28 : 0
      let vertical: CGFloat = standalone == nil ? 4 : 0
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: side),
        line.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -side),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: vertical),
        line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -vertical),
      ])
      if standalone == nil {
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
      }
      isAccessibilityElement = standalone == nil
      accessibilityTraits = .button
      accessibilityLabelBlock = { [weak self] in self?.face.accessibilityLabel }
      configureActions()
      let rename = UITapGestureRecognizer(target: self, action: #selector(startEditing))
      rename.numberOfTapsRequired = 2
      contentView.addGestureRecognizer(rename)
      if standalone == nil {
        addInteraction(UIDragInteraction(delegate: self))
        addInteraction(UIDropInteraction(delegate: self))
      } else {
        line.isLayoutMarginsRelativeArrangement = true
      }
    }

    private func configureActions() {
      actionSurface.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let row, let identity = source?.identity, canPerformAction(for: identity)
        else { return [] }
        var actions = row.menu.accessibleActions.filter(\.enabled).map { action in
          UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
            guard self?.canPerformAction(for: identity) == true else { return false }
            action.perform()
            return true
          }
        }
        if standalone == nil, let label = disclosure?.accessibilityLabel {
          actions.append(
            UIAccessibilityCustomAction(name: label) { [weak self] _ in
              guard let self, canPerformAction(for: identity) else { return false }
              return disclosure?.accessibilityActivate() ?? false
            })
        }
        return actions
      }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ source: SidebarSessionSource, environment: NativeViewContext) {
      if self.source?.identity != source.identity {
        finishEditing(commit: self.source?.account == source.account)
      }
      self.source = source
      self.environment = environment
      feed.follow(source) { [weak self] row in self?.display(row) }
    }

    override func prepareForReuse() {
      finishEditing()
      feed.cancel()
      source = nil
      row = nil
      super.prepareForReuse()
    }

    private func display(_ row: SessionRow) {
      self.row = row
      updateFamilyControl(row)
      actionSurface.accessibilityIdentifier = "session-row-\(row.session.id)"
      check.isHidden = !row.isSelecting
      if row.isSelecting {
        check.image = UIImage(systemName: row.isChecked ? "checkmark.circle.fill" : "circle")
      }
      face.show(
        row, labels: row.nativeText(row.visibleDetails), now: row.now ?? Date(),
        environment: environment)
      if let standalone {
        check.tintColor = row.isChecked ? tintColor : .secondaryLabel
        let gutter =
          !row.family.isNested && disclosure == nil && environment.hingePosture == .unavailable
        line.directionalLayoutMargins = .init(
          top: 0, leading: gutter ? SessionFamilyMetrics.lead : 0, bottom: 0, trailing: 0)
        line.semanticContentAttribute = face.semanticContentAttribute
        standalone.show(row, face: face, enabled: environment.isEnabled)
      }
    }

    var standaloneSize: CGSize {
      var size = face.idealSize
      size.width +=
        disclosure == nil ? line.directionalLayoutMargins.leading : SessionFamilyMetrics.lead
      if !check.isHidden {
        size.width += check.intrinsicContentSize.width + line.spacing
        size.height = max(size.height, check.intrinsicContentSize.height)
      }
      return size
    }

    private func updateFamilyControl(_ row: SessionRow) {
      guard case .head(let expanded, let toggle) = row.family else {
        disclosure?.removeFromSuperview()
        disclosure = nil
        return
      }
      let button: TouchPrimaryActionButton
      if let disclosure {
        button = disclosure
      } else {
        button = TouchPrimaryActionButton(type: .system)
        button.addAction(
          UIAction { [weak self] _ in
            guard let self, field == nil, case .head(_, let toggle) = self.row?.family else {
              return
            }
            toggle()
          }, for: .primaryActionTriggered)
        line.insertArrangedSubview(button, at: 0)
        line.setCustomSpacing(SessionFamilyMetrics.gutterSpacing, after: button)
        button.widthAnchor.constraint(equalToConstant: SessionFamilyMetrics.gutter).isActive = true
        button.heightAnchor.constraint(
          equalToConstant: standalone == nil ? 40 : SessionFamilyMetrics.gutter
        ).isActive = true
        disclosure = button
      }
      MobileSessionFamilyDisclosure(sessionID: row.session.id, isExpanded: expanded, toggle: toggle)
        .configure(button, environment: environment)
    }

    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let identity = source?.identity, field == nil, environment.isEnabled else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        guard let self, let row, source?.identity == identity else { return nil }
        return row.menu.nativeMenu(in: environment) { [weak self] in
          self?.canPerformAction(for: identity) == true
        }
      }
    }

    private func canPerformAction(for identity: SidebarSessionSource.Identity) -> Bool {
      source?.identity == identity && field == nil && environment.isEnabled
    }

    func swipeActions(leading: Bool) -> UISwipeActionsConfiguration? {
      guard let identity = source?.identity, canPerformAction(for: identity), let row else {
        return nil
      }
      let actions = row.menu.swipes(leading: leading).map { item in
        let handler: UIContextualAction.Handler = { [weak self] _, _, complete in
          guard let self, canPerformAction(for: identity), let current = self.row,
            let swipe = current.menu.swipes(leading: leading).first(where: {
              $0.symbol == item.symbol && $0.title == item.title
            })
          else { return complete(false) }
          swipe.perform()
          complete(true)
        }
        let action = UIContextualAction(style: .normal, title: item.title, handler: handler)
        action.image = UIImage(systemName: item.symbol)
        action.backgroundColor = item.tint.resolve(in: environment)
        return action
      }
      return actions.isEmpty ? nil : UISwipeActionsConfiguration(actions: actions)
    }
  }

  extension MobileRecentSessionCell: UITextFieldDelegate {
    @objc func startEditing() {
      guard field == nil, let row, row.beginInlineRename != nil, environment.isEnabled else {
        return
      }
      if standalone != nil {
        row.beginInlineRename?()
        return
      }
      edit.begin(row.session)
      isAccessibilityElement = false
      let editor = face.installTitleEditor(delegate: self)
      editor.text = edit.text
      editor.becomeFirstResponder()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      textField.resignFirstResponder()
      return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
      if field === textField { finishEditing() }
    }

    private func finishEditing(commit: Bool = true) {
      guard standalone == nil, let field else { return }
      field.delegate = nil
      face.titleEditor = nil
      isAccessibilityElement = true
      edit.text = field.text ?? ""
      if let (session, title) = edit.finish(), commit, row?.session.id == session.id,
        row?.beginInlineRename != nil, environment.isEnabled
      {
        row?.menu.actions.rename?(session, title)
      }
    }
  }
#endif
