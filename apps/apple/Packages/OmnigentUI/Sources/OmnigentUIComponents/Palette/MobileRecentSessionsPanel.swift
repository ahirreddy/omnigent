#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The same recent-session selection as the desktop switcher, with a touch-sized list.
  final class MobileRecentSessionsPanel: UIView, NativeMeasuring, UITableViewDataSource,
    UITableViewDelegate
  {
    private let table = UITableView()
    private let heading = UILabel()
    private let help = UILabel()
    private var source: RecentSessionsSwitcherView

    init(_ source: RecentSessionsSwitcherView) {
      self.source = source
      super.init(frame: .zero)
      accessibilityIdentifier = "recent-sessions-switcher"
      layer.shadowOpacity = 0.2
      layer.shadowRadius = 20
      layer.shadowOffset = CGSize(width: 0, height: 8)
      let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
      background.layer.cornerRadius = 12
      background.clipsToBounds = true
      background.layer.borderWidth = 1
      background.layer.borderColor = UIColor.separator.cgColor
      addSubview(background)
      heading.text = String(localized: RecentSessionsSwitcherView.heading)
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.accessibilityTraits.insert(.header)
      help.text = String(localized: RecentSessionsSwitcherView.help)
      help.font = .preferredFont(forTextStyle: .caption1)
      help.textColor = .secondaryLabel
      for label in [heading, help] {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
      }
      table.backgroundColor = .clear
      table.separatorStyle = .none
      table.register(UITableViewCell.self, forCellReuseIdentifier: "session")
      table.rowHeight = UITableView.automaticDimension
      table.estimatedRowHeight = 44
      table.dataSource = self
      table.delegate = self
      table.addGestureRecognizer(
        UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      let stack = UIStackView(arrangedSubviews: [heading, table, help])
      stack.axis = .vertical
      stack.spacing = Theme.Spacing.small
      background.contentView.addSubview(stack)
      background.translatesAutoresizingMaskIntoConstraints = false
      stack.translatesAutoresizingMaskIntoConstraints = false
      let inset = Theme.Spacing.medium
      NSLayoutConstraint.activate([
        background.leadingAnchor.constraint(equalTo: leadingAnchor),
        background.trailingAnchor.constraint(equalTo: trailingAnchor),
        background.topAnchor.constraint(equalTo: topAnchor),
        background.bottomAnchor.constraint(equalTo: bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: inset),
        stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -inset),
        stack.topAnchor.constraint(equalTo: background.topAnchor, constant: inset),
        stack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -inset),
      ])
      display(source)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = min(480, limit.width ?? 480)
      let label = CGSize(
        width: max(1, width - 2 * Theme.Spacing.medium), height: .greatestFiniteMagnitude)
      let labels = heading.sizeThatFits(label).height + help.sizeThatFits(label).height
      let height =
        labels + 2 * (Theme.Spacing.medium + Theme.Spacing.small)
        + min(250, CGFloat(source.state.rows.count) * 44)
      return CGSize(width: width, height: min(limit.height ?? height, height))
    }

    override var intrinsicContentSize: CGSize {
      preferredSize(in: .init(width: bounds.width > 0 ? bounds.width : nil))
    }

    func display(_ next: RecentSessionsSwitcherView) {
      let changed = source.state.rows != next.state.rows
      source = next
      if changed || table.numberOfRows(inSection: 0) != next.state.rows.count {
        table.reloadData()
        invalidateIntrinsicContentSize()
      }
      for path in table.indexPathsForVisibleRows ?? [] {
        if let cell = table.cellForRow(at: path) { configure(cell, at: path) }
      }
      guard next.state.selectedID != nil else { return }
      table.scrollToRow(
        at: IndexPath(row: next.state.selected, section: 0), at: .none, animated: false)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      source.state.rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "session", for: path)
      configure(cell, at: path)
      return cell
    }

    private func configure(_ cell: UITableViewCell, at path: IndexPath) {
      guard source.state.rows.indices.contains(path.row) else { return }
      let row = source.state.rows[path.row]
      let selected = source.state.selected == path.row
      cell.accessibilityIdentifier = "recent-session-\(row.id)"
      cell.accessibilityTraits = selected ? [.button, .selected] : .button
      var content = UIListContentConfiguration.valueCell()
      content.text = row.title
      content.secondaryText = row.agent
      content.textProperties.color = selected ? .white : .label
      content.secondaryTextProperties.color = selected ? .white : .secondaryLabel
      cell.contentConfiguration = content
      var background = UIBackgroundConfiguration.clear()
      background.backgroundColor = selected ? tintColor : .clear
      background.cornerRadius = 6
      cell.backgroundConfiguration = background
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard gesture.state == .changed || gesture.state == .began,
        let path = table.indexPathForRow(at: gesture.location(in: table)),
        source.state.selected != path.row
      else { return }
      source.select(path.row)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      guard source.state.rows.indices.contains(path.row) else { return }
      source.select(path.row)
      source.commit()
    }
  }
#endif
