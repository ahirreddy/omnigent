import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class MacArchiveSessionCell: NSTableCellView {
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let title = NativeLabel("", font: .systemFont(ofSize: NSFont.systemFontSize))
    private let detail = NativeLabel(
      "", font: .systemFont(ofSize: NSFont.smallSystemFontSize), secondary: true, lines: 1)
    private let restore = NativeButton("Unarchive")
    private let trash = NativeButton("Delete", symbol: "trash", role: .destructive, iconOnly: true)
    var didSelect: (() -> Void)?
    var didRestore: (() -> Void)?
    var didDelete: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [check, title, detail, restore, trash] { addSubview(view) }
      detail.lineBreakMode = .byTruncatingMiddle
      check.target = self
      check.action = #selector(selectRow)
      restore.controlSize = .small
      restore.onPress = { [weak self] in self?.didRestore?() }
      trash.onPress = { [weak self] in self?.didDelete?() }
    }

    required init?(coder: NSCoder) { nil }

    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 6
    private static let checkWidth: CGFloat = 18
    private static let restoreWidth: CGFloat = 76
    private static let trashWidth: CGFloat = 24

    private static func textWidth(_ width: CGFloat, restore: Bool, delete: Bool) -> CGFloat {
      let controls = (restore ? restoreWidth + gap : 0) + (delete ? trashWidth + gap : 0)
      return max(1, width - 2 * margin - checkWidth - gap - controls)
    }

    static func height(for session: SessionSummary, width: CGFloat, restore: Bool, delete: Bool)
      -> CGFloat
    {
      let measure = textWidth(width, restore: restore, delete: delete)
      let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
      let title = session.title.boundingRect(
        with: NSSize(width: max(1, measure - 4), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      let detail: CGFloat = session.agentName.isEmpty && session.workspace.isEmpty ? 0 : 16
      return max(44, ceil(title.height) + detail + 12)
    }

    func apply(
      _ session: SessionSummary, selected: Bool, restore canRestore: Bool, delete canDelete: Bool,
      enabled: Bool
    ) {
      title.value = session.title
      detail.value = [session.agentName, session.workspace].filter { !$0.isEmpty }.joined(
        separator: " · ")
      detail.isHidden = detail.value.isEmpty
      check.configureAccessibility(label: "Select \(session.title)")
      trash.configureAccessibility(label: "Delete \(session.title)")
      check.state = selected ? .on : .off
      restore.isHidden = !canRestore
      trash.isHidden = !canDelete
      for button in [check, restore, trash] { button.isEnabled = enabled }
      requestLayout()
    }

    override func layout() {
      super.layout()
      let left = Self.margin + Self.checkWidth + Self.gap
      let width = Self.textWidth(bounds.width, restore: !restore.isHidden, delete: !trash.isHidden)
      let titleHeight = min(bounds.height, max(18, title.height(for: width)))
      let detailHeight: CGFloat = detail.isHidden ? 0 : 16
      let bottom = floor((bounds.height - titleHeight - detailHeight) / 2)
      title.place(x: left, y: bottom + detailHeight, width: width, height: titleHeight)
      detail.place(x: left, y: bottom, width: width, height: detailHeight)
      check.place(x: Self.margin, y: floor(bounds.midY - 10), width: Self.checkWidth, height: 20)
      var buttonOrigin = left + width + Self.gap
      if !restore.isHidden {
        restore.place(
          x: buttonOrigin, y: floor(bounds.midY - 12), width: Self.restoreWidth, height: 24)
        buttonOrigin += Self.restoreWidth + Self.gap
      }
      trash.place(x: buttonOrigin, y: floor(bounds.midY - 12), width: Self.trashWidth, height: 24)
    }

    @objc private func selectRow() { didSelect?() }
  }
#else
  import UIKit

  final class TouchArchivedHeaderCell: UITableViewCell {
    private let retention = NativeChoicePicker(
      label: "Mark as expired after", id: "settings.archived.retention")
    private let project = NativeChoicePicker(label: "Project", id: "settings.archived.project")
    private let projectRow = UIStackView()
    private let failure = NativeLabel(
      "", font: .preferredFont(forTextStyle: .body), secondary: true)
    private let retry = TouchPrimaryActionButton(type: .system)
    private let expired = NativeLabel("", font: .preferredFont(forTextStyle: .body))
    private let deleteExpired = TouchPrimaryActionButton(type: .system)
    private let expiredRow = UIStackView()
    private let empty = NativeLabel("", font: .preferredFont(forTextStyle: .body), secondary: true)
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
      configurePicker(retention, in: retentionRow, label: "Mark as expired after")
      configurePicker(project, in: projectRow, label: "Project")
      let clock = NativeIcon(symbol: "clock.badge.exclamationmark", tintColor: .primaryLabel)
      clock.setContentCompressionResistancePriority(.required, for: .horizontal)
      let notice = UIStackView(arrangedSubviews: [clock, expired])
      notice.spacing = Theme.Spacing.small
      notice.alignment = .center
      expiredRow.addArrangedSubview(notice)
      expiredRow.addArrangedSubview(deleteExpired)
      for button in [selection, restore, delete] { bulk.addArrangedSubview(button) }
      configureActions()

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

    private func configureButton(_ button: UIButton, id: String, title: String? = nil) {
      var style = UIButton.Configuration.plain()
      style.contentInsets = .zero
      style.titleLineBreakMode = .byWordWrapping
      style.title = title
      style.imagePadding = Theme.Spacing.extraSmall
      button.configuration = style
      button.contentHorizontalAlignment = .leading
      button.identify("settings.archived." + id)
      let minimum = button.heightAnchor.constraint(
        greaterThanOrEqualToConstant: Theme.Control.target)
      minimum.priority = UILayoutPriority(999)
      minimum.isActive = true
    }

    private func configurePicker(
      _ picker: NativeChoicePicker, in line: UIStackView, label: String
    ) {
      let title = NativeLabel(label, font: .preferredFont(forTextStyle: .body))
      title.configureAccessibility(isElement: false)
      title.setContentHuggingPriority(.defaultLow, for: .horizontal)
      title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      picker.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
      picker.contentHorizontalAlignment = .trailing
      picker.configuration?.contentInsets = .zero
      picker.configuration?.titleLineBreakMode = .byWordWrapping
      let minimum = picker.heightAnchor.constraint(
        greaterThanOrEqualToConstant: Theme.Control.target)
      minimum.priority = UILayoutPriority(999)
      minimum.isActive = true
      line.addArrangedSubview(title)
      line.addArrangedSubview(picker)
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
        environment.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      let enabled = environment.isEnabled
      updateMenus(controls)
      header = controls
      retention.isEnabled = enabled
      project.isEnabled = enabled && !controls.projects.isEmpty
      projectRow.isHidden = controls.projects.isEmpty
      failure.value = controls.projectFailure ?? ""
      failure.isHidden = controls.projectFailure == nil
      retry.isHidden = failure.isHidden
      retry.isEnabled = enabled && !retry.isHidden
      expired.value = controls.expiredTitle ?? ""
      expiredRow.isHidden = controls.expiredTitle == nil
      deleteExpired.isEnabled = enabled && controls.deleteExpired != nil
      empty.value = controls.emptyMessage ?? ""
      empty.isHidden = controls.emptyMessage == nil
      bulk.isHidden = !empty.isHidden
      let selected = controls.allSelected.wrappedValue
      selection.configuration?.title = controls.selectionTitle
      selection.configuration?.image = UIImage(
        systemName: selected ? "checkmark.circle.fill" : "circle")
      selection.configureAccessibility(role: .button, selected: selected)
      selection.isEnabled = enabled && !bulk.isHidden
      restore.isEnabled = enabled && controls.unarchive != nil
      delete.isEnabled = enabled && controls.delete != nil
      delete.configureAccessibility(help: controls.deleteHelp)
      delete.setToolTip(controls.deleteHelp)
    }

    private func updateMenus(_ controls: ArchivedSessionControls) {
      let days = controls.retention.wrappedValue
      if retention.items.isEmpty || renderedDays != days {
        renderedDays = days
        let value = ArchivedRetention.title(days)
        retention.items = ArchivedRetention.choices.enumerated().map { index, choice in
          NativeMenuItem(title: ArchivedRetention.title(choice), identifier: String(index)) {
            [weak self] in
            guard let self, retention.isEnabled else { return }
            header?.retention.wrappedValue = choice
          }
        }
        retention.selectedID = ArchivedRetention.choices.firstIndex(of: days).map(String.init)
        retention.configureAccessibility(value: value)
      }
      let current = controls.project.wrappedValue
      guard header?.projects != controls.projects || renderedProject != current else { return }
      renderedProject = current
      let title = controls.projects.first { $0.id == current }?.title ?? "All projects"
      let choices = [nil] + controls.projects.map(Optional.some)
      project.items = choices.enumerated().map { index, choice in
        NativeMenuItem(title: choice?.title ?? "All projects", identifier: String(index)) {
          [weak self] in
          guard let self, project.isEnabled, let header,
            choice == nil || header.projects.contains(where: { $0.id == choice?.id })
          else { return }
          header.project.wrappedValue = choice?.id
        }
      }
      project.selectedID = choices.firstIndex { $0?.id == current }.map(String.init)
      project.configureAccessibility(value: title)
    }
  }

  final class TouchArchivedSessionCell: UITableViewCell {
    private let check = UIButton(type: .system)
    private let titleLabel = NativeLabel("", font: .preferredFont(forTextStyle: .body))
    private let details = NativeLabel(
      "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let restore = NativeButton("Unarchive", symbol: "tray.and.arrow.up", iconOnly: true)
    private let trash = NativeButton("Delete", symbol: "trash", role: .destructive, iconOnly: true)
    struct Actions {
      let select: () -> Void
      let unarchive: (() -> Void)?
      let delete: (() -> Void)?
    }
    private var actions: Actions?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      details.lineBreakMode = .byTruncatingMiddle
      let labels = UIStackView(arrangedSubviews: [titleLabel, details])
      labels.axis = .vertical
      labels.spacing = 2
      let line = UIStackView(arrangedSubviews: [check, labels, restore, trash])
      line.alignment = .center
      line.spacing = 4
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let guide = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        line.topAnchor.constraint(equalTo: guide.topAnchor),
        line.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      ])
      for button in [check, restore, trash] {
        let touchWidth = button.widthAnchor.constraint(equalToConstant: 44)
        touchWidth.priority = UILayoutPriority(999)
        touchWidth.isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      }
      check.addAction(UIAction { [weak self] _ in self?.actions?.select() }, for: .touchUpInside)
      restore.onPress = { [weak self] in self?.actions?.unarchive?() }
      trash.onPress = { [weak self] in self?.actions?.delete?() }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ session: SessionSummary, selected: Bool, enabled: Bool, actions: Actions) {
      titleLabel.value = session.title
      let detail = [session.agentName, session.workspace].filter { !$0.isEmpty }.joined(
        separator: " · ")
      details.value = detail
      details.isHidden = detail.isEmpty
      check.setImage(
        UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"), for: .normal)
      check.configureAccessibility(
        label: "Select \(session.title)", role: .button, selected: selected)
      restore.configureAccessibility(label: "Unarchive \(session.title)")
      trash.configureAccessibility(label: "Delete \(session.title)")
      restore.isHidden = actions.unarchive == nil
      trash.isHidden = actions.delete == nil
      for button in [check, restore, trash] { button.isEnabled = enabled }
      self.actions = actions
    }
  }
#endif
