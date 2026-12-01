#if canImport(UIKit)
  import UIKit

  final class MobileAgentTreeCell: UITableViewCell {
    private let fold = UIButton(type: .system)
    private let tile = UIView()
    private let status = UIImageView()
    private let busy = UIActivityIndicatorView(style: .medium)
    private let rootBusy = UIActivityIndicatorView(style: .medium)
    private let identity = UIImageView()
    private let name = UILabel()
    private let preview = UILabel()
    private let model = UILabel()
    private let cost = UILabel()
    private let header = UIStackView()
    private let metadata = UIStackView()
    private var node: AgentTreeNode?
    private var current = false
    private var canOpen = false
    var open: ((String) -> Void)?
    var toggle: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      fold.addTarget(self, action: #selector(foldChildren), for: .touchUpInside)
      fold.tintColor = .secondaryLabel
      fold.setPreferredSymbolConfiguration(.init(textStyle: .caption2), forImageIn: .normal)
      tile.layer.cornerRadius = 6
      status.contentMode = .center
      identity.contentMode = .scaleAspectFit
      for view in [status, busy] {
        tile.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          view.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
          view.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])
      }
      for label in [name, preview, model, cost] {
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
      }
      preview.font = .preferredFont(forTextStyle: .caption1)
      model.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedSystemFont(ofSize: 11, weight: .regular))
      cost.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
      for label in [preview, model, cost] { label.textColor = .secondaryLabel }
      assembleRow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func assembleRow() {
      let title = UIStackView(arrangedSubviews: [identity, name, rootBusy])
      title.spacing = 4
      title.alignment = .center
      metadata.addArrangedSubview(model)
      metadata.addArrangedSubview(cost)
      metadata.alignment = .center
      metadata.spacing = 6
      header.addArrangedSubview(title)
      header.addArrangedSubview(metadata)
      header.alignment = .center
      header.spacing = 6
      let text = UIStackView(arrangedSubviews: [header, preview])
      text.axis = .vertical
      text.spacing = 3
      let row = UIStackView(arrangedSubviews: [fold, tile, text])
      row.alignment = .center
      row.spacing = 6
      row.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(row)
      let margin = contentView.layoutMarginsGuide
      let widths = [
        fold.widthAnchor.constraint(equalToConstant: 44),
        tile.widthAnchor.constraint(equalToConstant: 22),
      ]
      for width in widths { width.priority = .defaultHigh }
      NSLayoutConstraint.activate(
        widths + [
          row.topAnchor.constraint(equalTo: margin.topAnchor),
          row.bottomAnchor.constraint(equalTo: margin.bottomAnchor),
          row.leadingAnchor.constraint(equalTo: margin.leadingAnchor),
          row.trailingAnchor.constraint(equalTo: margin.trailingAnchor),
          fold.heightAnchor.constraint(equalToConstant: 44),
          tile.heightAnchor.constraint(equalToConstant: 22),
          identity.widthAnchor.constraint(equalToConstant: 16),
          identity.heightAnchor.constraint(equalToConstant: 16),
          contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
      metadata.setContentHuggingPriority(.defaultHigh, for: .horizontal)
      cost.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func show(
      _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool,
      style: AgentTreeCellStyle
    ) {
      self.node = node
      self.current = current
      self.canOpen = canOpen
      let root = node.depth == 0
      name.text = node.name
      name.font = UIFontMetrics(forTextStyle: .callout).scaledFont(
        for: .systemFont(ofSize: 16, weight: root ? .semibold : .regular),
        compatibleWith: traitCollection)
      preview.text = node.preview
      preview.isHidden = node.preview == nil
      model.text = node.routedModel
      model.isHidden = node.routedModel == nil
      cost.text = node.costLabel
      cost.isHidden = node.costLabel == nil
      metadata.isHidden = model.isHidden && cost.isHidden
      tile.isHidden = root
      if let harness = node.knownHarness {
        identity.image = AgentHarnessImageKey(
          identifier: harness.identifier, scheme: style.scheme, scale: style.scale
        ).image()
      } else {
        identity.image = UIImage(systemName: node.role.systemImage)
        identity.tintColor = .secondaryLabel
      }
      let tint = style.tint(node.activity)
      tile.backgroundColor = tint.withAlphaComponent(0.15)
      status.tintColor = tint
      status.image = UIImage(
        systemName: node.activity.tileSymbol,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
      status.isHidden = node.showsActivitySpinner
      if node.showsActivitySpinner && !root { busy.startAnimating() } else { busy.stopAnimating() }
      if node.showsActivitySpinner && root {
        rootBusy.startAnimating()
      } else {
        rootBusy.stopAnimating()
      }
      fold.isHidden = root
      fold.isUserInteractionEnabled = node.canFold
      fold.setImage(
        node.canFold ? UIImage(systemName: collapsed ? "chevron.forward" : "chevron.down") : nil,
        for: .normal)
      fold.accessibilityIdentifier = "agents.fold-\(node.id)"
      contentView.alpha = node.isSettled && !current ? 0.6 : 1
      var background = UIBackgroundConfiguration.clear()
      background.backgroundColor = current ? .secondarySystemFill : .clear
      background.cornerRadius = 6
      backgroundConfiguration = background
      configureAccessibility(node, collapsed: collapsed)
      setNeedsLayout()
    }

    private func configureAccessibility(_ node: AgentTreeNode, collapsed: Bool) {
      accessibilityIdentifier = node.rowIdentifier
      accessibilityLabel = node.accessibilityLabel
      accessibilityValue = node.rowAccessibilityValue
      accessibilityTraits = [.button]
      if current { accessibilityTraits.insert(.selected) }
      if !canOpen && !node.canFold { accessibilityTraits.insert(.notEnabled) }
      let label = node.foldLabel(collapsed: collapsed)
      fold.accessibilityLabel = label
      accessibilityCustomActions =
        node.canFold
        ? [
          UIAccessibilityCustomAction(name: label) { [weak self] _ in
            guard let self else { return false }
            foldChildren()
            return true
          }
        ] : nil
    }

    override func layoutSubviews() {
      adapt(to: bounds.width)
      super.layoutSubviews()
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      if horizontal == .required { adapt(to: targetSize.width) }
      return super.systemLayoutSizeFitting(
        targetSize, withHorizontalFittingPriority: horizontal,
        verticalFittingPriority: vertical)
    }

    private func adapt(to width: CGFloat) {
      let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      let narrow = width < 470 || large
      let headingAxis: NSLayoutConstraint.Axis = narrow ? .vertical : .horizontal
      let detailAxis: NSLayoutConstraint.Axis = large ? .vertical : .horizontal
      if header.axis != headingAxis {
        header.axis = headingAxis
        header.alignment = narrow ? .leading : .center
      }
      if metadata.axis != detailAxis {
        metadata.axis = detailAxis
        metadata.alignment = large ? .leading : .center
      }
      let lines = large ? 0 : 2
      if preview.numberOfLines != lines { preview.numberOfLines = lines }
      let depth = CGFloat(max(0, (node?.depth ?? 0) - 1))
      let indent = min(depth * Theme.Spacing.large, max(0, width * 0.2))
      let margins = NSDirectionalEdgeInsets(top: 5, leading: 8 + indent, bottom: 5, trailing: 10)
      if contentView.directionalLayoutMargins != margins {
        contentView.directionalLayoutMargins = margins
      }
    }

    override func accessibilityActivate() -> Bool {
      guard let node else { return false }
      if canOpen {
        if !current { open?(node.id) }
        return true
      }
      if node.canFold {
        foldChildren()
        return true
      }
      return false
    }

    @objc private func foldChildren() {
      if let node, node.canFold { toggle?(node.id) }
    }
  }
#endif
