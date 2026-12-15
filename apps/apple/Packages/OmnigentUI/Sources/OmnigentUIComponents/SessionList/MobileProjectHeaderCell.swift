#if os(iOS)
  import CoreTransferable
  import OmnigentPlatform
  import UIKit

  final class MobileProjectHeaderCell: MobileSidebarHomeController.Cell {
    private let name = TouchPrimaryActionButton(type: .system)
    private let mute = UIImageView(image: UIImage(systemName: "bell.slash"))
    private let activity = MobileProjectActivityButton()
    private let toggle = TouchPrimaryActionButton(type: .system)
    private var hoverActions: UIStackView?
    private let pager = SidebarProjectSource.Pager()
    private var account: String?
    private(set) var source: SidebarProjectSource?
    private var environment = NativeViewContext()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      name.contentHorizontalAlignment = .leading
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      name.addAction(UIAction { [weak self] _ in _ = self?.open?() }, for: .primaryActionTriggered)
      mute.tintColor = .secondaryLabel
      mute.contentMode = .scaleAspectFit
      toggle.tintColor = .secondaryLabel
      toggle.isPointerInteractionEnabled = true
      toggle.addAction(
        UIAction { [weak self] _ in self?.source?.toggle() }, for: .primaryActionTriggered)
      let line = UIStackView(arrangedSubviews: [name, mute, activity, toggle])
      line.alignment = .center
      line.spacing = Theme.Spacing.extraSmall
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
        line.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
        line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
        mute.widthAnchor.constraint(equalToConstant: 16),
        toggle.widthAnchor.constraint(equalToConstant: 44),
        toggle.heightAnchor.constraint(equalToConstant: 44),
      ])
      addInteraction(UIDragInteraction(delegate: self))
      addInteraction(UIDropInteraction(delegate: self))
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      showHoverActions(false)
      activity.clear()
      pager.update(nil)
      source = nil
    }

    func show(_ header: SidebarProjectSource, account: String?, environment: NativeViewContext) {
      if self.account != account || source?.project.id != header.project.id {
        showHoverActions(false)
        activity.clear()
        pager.update(nil)
      }
      self.account = account
      self.environment = environment
      let project = header.project
      let id = project.id
      let expanded = header.expanded
      if source?.project.name != project.name || source?.project.icon != project.icon {
        updateName(project)
      }
      source = header
      if hoverActions != nil { showHoverActions(true) }
      name.accessibilityLabel = project.name
      name.accessibilityIdentifier = "sidebar-project-\(id)"
      name.accessibilityValue = project.isMuted ? String(localized: "Muted project") : nil
      name.isEnabled = environment.isEnabled
      if header.opensBoard && header.pages.isBoardShown {
        name.accessibilityTraits.insert(.selected)
      } else {
        name.accessibilityTraits.remove(.selected)
      }
      name.accessibilityCustomActions = nil
      if !project.isPlaceholder, header.menu.actions.newSessionInProject != nil {
        let title = String(localized: "New session in project")
        name.accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: title) { [weak self] _ in
            guard let self, matches(id, account: account), let source,
              let newSession = source.menu.actions.newSessionInProject
            else { return false }
            newSession(source.project)
            return true
          }
        ]
      }
      mute.isHidden = !project.isMuted
      activity.show(.init(projectID: id, hidden: header.marker), environment: environment)
      let symbol = expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
      toggle.setImage(UIImage(systemName: symbol), for: .normal)
      toggle.accessibilityIdentifier = "sidebar-project-toggle-\(id)"
      toggle.accessibilityLabel =
        expanded ? String(localized: "Collapse project") : String(localized: "Expand project")
      toggle.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      toggle.isEnabled = environment.isEnabled
      pager.update(header)
    }

    private func updateName(_ project: SessionProject) {
      var label = UIButton.Configuration.plain()
      label.title = (project.icon.map { "\($0)  " } ?? "") + project.name
      label.image = project.icon == nil ? UIImage(systemName: "folder") : nil
      label.imagePadding = Theme.Spacing.small
      label.baseForegroundColor = PhoneSidebarStyle.ink
      label.titleLineBreakMode = .byTruncatingTail
      label.contentInsets = .zero
      label.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
        var output = input
        output.font = .preferredFont(forTextStyle: .body)
        return output
      }
      name.configuration = label
    }

    private func matches(_ id: String, account: String?) -> Bool {
      self.account == account && source?.project.id == id
        && source?.project.isPlaceholder == false && environment.isEnabled
    }

    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let id = source?.project.id, matches(id, account: account) else { return nil }
      let account = account
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self?.menu(id, account: account)
      }
    }

    private func menu(_ id: String, account: String?) -> UIMenu? {
      guard matches(id, account: account), let source else { return nil }
      return source.menu.nativeMenu(in: environment) { [weak self] in
        self?.matches(id, account: account) == true
      }
    }
  }

  extension MobileProjectHeaderCell {
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      showHoverActions(gesture.state == .began || gesture.state == .changed)
    }

    func showHoverActions(_ visible: Bool) {
      guard visible, let source, matches(source.project.id, account: account),
        let line = activity.superview as? UIStackView
      else {
        hoverActions?.removeFromSuperview()
        hoverActions = nil
        activity.isHidden = false
        return
      }
      let canCreate = source.menu.actions.newSessionInProject != nil
      if let hoverActions {
        hoverActions.arrangedSubviews.first?.isHidden = !canCreate
        return
      }
      let id = source.project.id
      let create = TouchPrimaryActionButton(type: .system)
      create.setImage(UIImage(systemName: "plus.bubble"), for: .normal)
      create.accessibilityIdentifier = "project-new-session"
      create.accessibilityLabel = String(localized: "New session in project")
      create.addAction(
        UIAction { [weak self, account] _ in
          guard let self, matches(id, account: account), let header = self.source else { return }
          header.menu.actions.newSessionInProject?(header.project)
        }, for: .primaryActionTriggered)
      create.isHidden = !canCreate
      let actions = UIButton(type: .system)
      actions.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      actions.accessibilityLabel = String(localized: "Project actions")
      actions.showsMenuAsPrimaryAction = true
      actions.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self, account] complete in
          complete(self?.menu(id, account: account)?.children ?? [])
        }
      ])
      let controls = UIStackView(arrangedSubviews: [create, actions])
      controls.tintColor = .secondaryLabel
      controls.spacing = Theme.Spacing.small
      hoverActions = controls
      activity.isHidden = true
      line.insertArrangedSubview(controls, at: line.arrangedSubviews.count - 1)
    }
  }

  extension MobileProjectHeaderCell: UIDragInteractionDelegate, UIDropInteractionDelegate {
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let id = source?.project.id, matches(id, account: account) else { return [] }
      let provider = NSItemProvider()
      provider.register(SidebarDragItem.project(id).payload)
      return [UIDragItem(itemProvider: provider)]
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      guard let id = source?.project.id else { return false }
      return matches(id, account: account) && session.canLoadObjects(ofClass: String.self)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      isHighlighted = true
      return UIDropProposal(operation: .copy)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) {
      isHighlighted = false
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      isHighlighted = false
      guard let id = source?.project.id else { return }
      _ = session.loadObjects(ofClass: String.self) { [weak self, account] objects in
        guard let self, matches(id, account: account), let payload = objects.first,
          let item = SidebarDragItem(payload: payload)
        else { return }
        _ = source?.drop(item)
      }
    }
  }
#endif
