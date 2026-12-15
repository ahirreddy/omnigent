#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class TouchArchivedHeaderCell: UITableViewCell {
    private let retention = UIButton(type: .system)
    private let project = UIButton(type: .system)
    private let projectRow = UIStackView()
    private let failure = UILabel()
    private let retry = TouchPrimaryActionButton(type: .system)
    private let expired = UILabel()
    private let deleteExpired = TouchPrimaryActionButton(type: .system)
    private let expiredRow = UIStackView()
    private let empty = UILabel()
    private let selection = TouchPrimaryActionButton(type: .system)
    private let restore = TouchPrimaryActionButton(type: .system)
    private let delete = TouchPrimaryActionButton(type: .system)
    private let bulk = UIStackView()
    private var header: ArchivedSessionControls?
    private var renderedProject: String?
    private var renderedDays: Int?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      isAccessibilityElement = false
      accessibilityContainerType = .semanticGroup
      let retentionRow = UIStackView()
      picker(retention, in: retentionRow, label: "Mark as expired after", id: "retention")
      picker(project, in: projectRow, label: "Project", id: "project")
      let clock = UIImageView(image: UIImage(systemName: "clock.badge.exclamationmark"))
      clock.setContentCompressionResistancePriority(.required, for: .horizontal)
      clock.tintColor = .label
      let notice = UIStackView(arrangedSubviews: [clock, expired])
      notice.spacing = Theme.Spacing.small
      notice.alignment = .center
      expiredRow.addArrangedSubview(notice)
      expiredRow.addArrangedSubview(deleteExpired)
      for button in [selection, restore, delete] { bulk.addArrangedSubview(button) }
      configureActions()
      for text in [failure, expired, empty] { configureLabel(text) }
      failure.textColor = .secondaryLabel
      empty.textColor = .secondaryLabel

      let rows = UIStackView(arrangedSubviews: [
        retentionRow, projectRow, failure, retry, expiredRow, empty, bulk,
      ])
      rows.axis = .vertical
      rows.spacing = Theme.Spacing.medium
      rows.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(rows)
      let guide = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        rows.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        rows.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        rows.topAnchor.constraint(equalTo: guide.topAnchor),
        rows.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      ])
      let lines = [retentionRow, projectRow, expiredRow, bulk]
      for line in lines { line.spacing = Theme.Spacing.small }
      updateLayout(lines)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: Self, _) in
        cell.updateLayout(lines)
      }
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      header = nil
    }

    private func updateLayout(_ lines: [UIStackView]) {
      let stack = traitCollection.preferredContentSizeCategory >= .extraLarge
      for line in lines {
        line.axis = stack ? .vertical : .horizontal
        line.alignment = stack ? .fill : .center
      }
    }

    private func configureLabel(_ label: UILabel) {
      label.font = .preferredFont(forTextStyle: .body)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
    }

    private func configureButton(_ button: UIButton, id: String, title: String? = nil) {
      var style = UIButton.Configuration.plain()
      style.contentInsets = .zero
      style.titleLineBreakMode = .byWordWrapping
      style.title = title
      style.imagePadding = Theme.Spacing.extraSmall
      button.configuration = style
      button.contentHorizontalAlignment = .leading
      button.accessibilityIdentifier = "settings.archived." + id
      let minimum = button.heightAnchor.constraint(
        greaterThanOrEqualToConstant: Theme.Control.target)
      minimum.priority = .init(999)
      minimum.isActive = true
    }

    private func picker(_ button: UIButton, in line: UIStackView, label: String, id: String) {
      let title = UILabel()
      configureLabel(title)
      title.text = label
      title.isAccessibilityElement = false
      title.setContentHuggingPriority(.defaultLow, for: .horizontal)
      title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      button.setContentCompressionResistancePriority(.init(749), for: .horizontal)
      line.addArrangedSubview(title)
      line.addArrangedSubview(button)
      configureButton(button, id: id)
      button.configuration?.image = UIImage(systemName: "chevron.up.chevron.down")
      button.configuration?.imagePlacement = .trailing
      button.contentHorizontalAlignment = .trailing
      button.showsMenuAsPrimaryAction = true
      button.accessibilityLabel = label
    }

    private func configureActions() {
      configureButton(retry, id: "retry", title: "Retry project list")
      configureButton(deleteExpired, id: "delete-expired", title: "Delete Expired…")
      configureButton(selection, id: "select-all")
      configureButton(restore, id: "unarchive", title: "Unarchive")
      configureButton(delete, id: "delete", title: "Delete…")
      for button in [deleteExpired, delete] { button.tintColor = .systemRed }
      selection.setContentHuggingPriority(.defaultLow, for: .horizontal)
      retry.addAction(
        UIAction { [weak self] _ in self?.header?.retry() }, for: .primaryActionTriggered)
      deleteExpired.addAction(
        UIAction { [weak self] _ in self?.header?.deleteExpired?() }, for: .primaryActionTriggered)
      selection.addAction(
        UIAction { [weak self] _ in self?.header?.allSelected.wrappedValue.toggle() },
        for: .primaryActionTriggered)
      restore.addAction(
        UIAction { [weak self] _ in self?.header?.unarchive?() }, for: .primaryActionTriggered)
      delete.addAction(
        UIAction { [weak self] _ in self?.header?.delete?() }, for: .primaryActionTriggered)
    }

    func show(_ controls: ArchivedSessionControls, environment: NativeViewContext) {
      contentView.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let enabled = environment.isEnabled
      updateMenus(controls)
      header = controls
      retention.isEnabled = enabled
      project.isEnabled = enabled && !controls.projects.isEmpty
      projectRow.isHidden = controls.projects.isEmpty
      failure.text = controls.projectFailure
      failure.isHidden = controls.projectFailure == nil
      retry.isHidden = failure.isHidden
      retry.isEnabled = enabled && !retry.isHidden
      expired.text = controls.expiredTitle
      expiredRow.isHidden = controls.expiredTitle == nil
      deleteExpired.isEnabled = enabled && controls.deleteExpired != nil
      empty.text = controls.emptyMessage
      empty.isHidden = controls.emptyMessage == nil
      bulk.isHidden = !empty.isHidden
      let selected = controls.allSelected.wrappedValue
      selection.configuration?.title = controls.selectionTitle
      selection.configuration?.image = UIImage(
        systemName: selected ? "checkmark.circle.fill" : "circle")
      selection.accessibilityTraits = selected ? [.button, .selected] : .button
      selection.isEnabled = enabled && !bulk.isHidden
      restore.isEnabled = enabled && controls.unarchive != nil
      delete.isEnabled = enabled && controls.delete != nil
      delete.accessibilityHint = controls.deleteHelp
      delete.toolTip = controls.deleteHelp
    }

    private func updateMenus(_ controls: ArchivedSessionControls) {
      let days = controls.retention.wrappedValue
      if retention.menu == nil || renderedDays != days {
        renderedDays = days
        let value = ArchivedRetention.title(days)
        retention.configuration?.title = value
        retention.accessibilityValue = value
        let choices = ArchivedRetention.choices.map { choice in
          let title = ArchivedRetention.title(choice)
          return UIAction(title: title, state: choice == days ? .on : .off) { [weak self] _ in
            guard let self, retention.isEnabled else { return }
            header?.retention.wrappedValue = choice
          }
        }
        retention.menu = UIMenu(options: .singleSelection, children: choices)
      }
      let current = controls.project.wrappedValue
      guard header?.projects != controls.projects || renderedProject != current else { return }
      renderedProject = current
      let title = controls.projects.first { $0.id == current }?.title ?? "All projects"
      project.configuration?.title = title
      project.accessibilityValue = title
      let choices = [nil] + controls.projects.map(Optional.some)
      let actions = choices.map { choice in
        let title = choice?.title ?? "All projects"
        let state: UIMenuElement.State = choice?.id == current ? .on : .off
        return UIAction(title: title, state: state) { [weak self] _ in
          guard let self, project.isEnabled, let header,
            choice == nil || header.projects.contains(where: { $0.id == choice?.id })
          else { return }
          header.project.wrappedValue = choice?.id
        }
      }
      project.menu = UIMenu(options: .singleSelection, children: actions)
    }
  }
#endif
