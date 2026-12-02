#if os(iOS)
  import UIKit

  final class MobileFileTreeCell: UITableViewCell {
    private let chevron = UIButton(type: .system)
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private var row: FileTreeModel.Row?
    private var match = false
    var press: (() -> Bool)?
    var disclose: (() -> Void)?
    var pathActions: (() -> [UIAccessibilityCustomAction])?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      selectedBackgroundView = UIView()
      selectedBackgroundView?.backgroundColor = tintColor.withAlphaComponent(0.22)
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in self?.accessibilityActions() ?? [] }
      for child in [chevron, icon, name, detail] {
        child.isAccessibilityElement = false
        contentView.addSubview(child)
      }
      chevron.addTarget(self, action: #selector(toggleFolder), for: .touchUpInside)
      icon.contentMode = .scaleAspectFit
      name.font = .preferredFont(forTextStyle: .caption1)
      name.adjustsFontForContentSizeCategory = true
      detail.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 10, weight: .regular))
      detail.adjustsFontForContentSizeCategory = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: FileTreeModel.Row, entry: WorkspaceEntry) {
      guard next != row else { return }
      row = next
      let expanded: Bool
      if case .entry(_, let open) = next.content {
        match = false
        expanded = open
      } else {
        match = true
        expanded = false
      }
      chevron.isHidden = match || !entry.kind.isDirectory
      if !chevron.isHidden {
        chevron.setImage(
          UIImage(
            systemName: expanded ? "chevron.down" : "chevron.forward",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
          for: .normal)
        chevron.accessibilityLabel =
          expanded
          ? String(localized: "Collapse \(entry.name)") : String(localized: "Expand \(entry.name)")
      }
      icon.image = UIImage(systemName: entry.treeSymbol(expanded: expanded))
      icon.tintColor = entry.kind.isDirectory ? nil : .secondaryLabel
      name.text = entry.name
      name.lineBreakMode = match ? .byTruncatingTail : .byTruncatingMiddle
      detail.text = match ? next.directory : next.sizeLabel
      detail.textColor = match ? .secondaryLabel : .tertiaryLabel
      detail.lineBreakMode = match ? .byTruncatingHead : .byClipping
      accessibilityLabel = entry.name
      accessibilityValue = [
        detail.text,
        chevron.isHidden
          ? nil : (expanded ? String(localized: "Expanded") : String(localized: "Collapsed")),
      ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
      accessibilityIdentifier = "workspace.tree.row." + entry.path
      updateTraits()
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = contentView.bounds.width
      let height = contentView.bounds.height
      let leading = min(CGFloat(row?.depth ?? 0) * 14 + 4, max(4, width - 78))
      let labelStart = leading + 46
      let available = max(0, width - labelStart - 8)
      func place(_ child: UIView, _ start: CGFloat, _ size: CGFloat, _ high: CGFloat) {
        let origin =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? width - start - size : start
        child.frame = CGRect(x: origin, y: floor((height - high) / 2), width: size, height: high)
      }
      place(chevron, leading, 24, height)
      place(icon, leading + 26, 16, min(18, height))
      let detailWidth = min(
        available * (match ? 0.45 : 0.5), max(0, ceil(detail.intrinsicContentSize.width)))
      let nameWidth = max(0, available - (detailWidth > 0 ? detailWidth + 4 : 0))
      place(name, labelStart, nameWidth, height)
      place(detail, labelStart + nameWidth + 4, max(0, detailWidth), height)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
      super.setSelected(selected, animated: animated)
      updateTraits()
    }

    private func updateTraits() {
      accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    @objc private func toggleFolder() { disclose?() }

    override func accessibilityActivate() -> Bool { press?() ?? false }

    private func accessibilityActions() -> [UIAccessibilityCustomAction] {
      var actions = pathActions?() ?? []
      if !chevron.isHidden, let title = chevron.accessibilityLabel {
        actions.insert(
          UIAccessibilityCustomAction(name: title) { [weak self] _ in
            guard let self else { return false }
            toggleFolder()
            return true
          }, at: 0)
      }
      return actions
    }
  }

  final class MobileFileTreeStatusCell: UITableViewCell {
    var press: (() -> Bool)?
    private let spinner = UIActivityIndicatorView(style: .medium)

    func show(_ status: FileTreeStatus, depth: Int) {
      backgroundColor = .clear
      selectionStyle = .none
      isAccessibilityElement = true
      indentationWidth = 14
      indentationLevel = depth
      var face = defaultContentConfiguration()
      face.directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
      face.text = [status.text, status.action?.title].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: "   ")
      face.textProperties.font = .preferredFont(forTextStyle: .caption1)
      face.textProperties.color = status.action == nil ? .secondaryLabel : tintColor
      face.textProperties.numberOfLines = 1
      face.image = status.symbol.flatMap(UIImage.init(systemName:))
      face.imageProperties.tintColor = .systemOrange
      contentConfiguration = face
      if status.loading {
        accessoryView = spinner
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
        accessoryView = nil
      }
      accessibilityLabel = face.text
      accessibilityTraits = status.action == nil ? .staticText : .button
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }
#endif
