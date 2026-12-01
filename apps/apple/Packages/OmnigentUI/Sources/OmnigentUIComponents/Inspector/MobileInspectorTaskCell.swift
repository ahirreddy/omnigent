#if canImport(UIKit)
  import SwiftUI
  import UIKit

  final class MobileInspectorTaskCell: UITableViewCell {
    private let glyph = UIImageView()
    private let number = UILabel()
    private let busy = UIActivityIndicatorView(style: .medium)
    private let name = UILabel()
    private let detail = UILabel()
    private let time = UILabel()
    private let line = UIButton(type: .custom)
    private let history = UIButton(type: .system)
    private let actions = UIButton(type: .system)
    private let card = UIView()
    private var rowAppearance: InspectorTaskAppearance?
    private var row: TaskRowState?
    private var previousDetailTick: Date?
    var toggle: (String) -> Void = { _ in }
    var perform: (String, TaskMenuAction) -> Void = { _, _ in }
    var open: (String) -> Void = { _ in }

    var interval: TimeInterval? {
      guard let row else { return nil }
      if row.runningSince != nil && row.endedAt == nil { return 1 }
      if case .started = row.detail { return 30 }
      return nil
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      contentView.backgroundColor = .clear
      card.layer.cornerRadius = Theme.Radius.small
      name.numberOfLines = 0
      detail.numberOfLines = 3
      for label in [name, detail, time] { label.adjustsFontForContentSizeCategory = true }
      glyph.contentMode = .scaleAspectFit
      busy.hidesWhenStopped = true
      number.textAlignment = .center
      number.adjustsFontSizeToFitWidth = true
      number.font = .preferredFont(forTextStyle: .caption2)
      number.minimumScaleFactor = 0.5
      number.layer.cornerRadius = 9
      number.layer.borderWidth = 1
      actions.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      actions.showsMenuAsPrimaryAction = true
      history.addTarget(self, action: #selector(toggleHistory), for: .touchUpInside)
      line.addTarget(self, action: #selector(openChat), for: .touchUpInside)
      assemble()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func symbolView() -> UIView {
      let symbol = UIView()
      for view in [glyph, number, busy] as [UIView] {
        view.isAccessibilityElement = false
        view.translatesAutoresizingMaskIntoConstraints = false
        symbol.addSubview(view)
        NSLayoutConstraint.activate([
          view.centerXAnchor.constraint(equalTo: symbol.centerXAnchor),
          view.topAnchor.constraint(equalTo: symbol.topAnchor, constant: 2),
          view.widthAnchor.constraint(equalToConstant: 18),
          view.heightAnchor.constraint(equalToConstant: 18),
        ])
      }
      symbol.widthAnchor.constraint(equalToConstant: 18).isActive = true
      symbol.heightAnchor.constraint(equalToConstant: 20).isActive = true
      return symbol
    }

    private func assemble() {
      let labels = UIStackView(arrangedSubviews: [name, detail])
      labels.axis = .vertical
      labels.spacing = 1
      time.setContentHuggingPriority(.required, for: .horizontal)
      time.setContentCompressionResistancePriority(.required, for: .horizontal)
      let text = UIStackView(arrangedSubviews: [symbolView(), labels, time])
      text.spacing = Theme.Spacing.medium
      text.alignment = .top
      text.isUserInteractionEnabled = false
      text.translatesAutoresizingMaskIntoConstraints = false
      line.addSubview(text)
      let controls = UIStackView(arrangedSubviews: [line, actions, history])
      controls.spacing = Theme.Spacing.extraSmall
      controls.alignment = .top
      controls.translatesAutoresizingMaskIntoConstraints = false
      card.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(controls)
      contentView.addSubview(card)
      let inset = Theme.Spacing.extraSmall
      NSLayoutConstraint.activate([
        card.leadingAnchor.constraint(
          equalTo: contentView.leadingAnchor, constant: Theme.Spacing.medium),
        card.trailingAnchor.constraint(
          equalTo: contentView.trailingAnchor, constant: -Theme.Spacing.medium),
        card.topAnchor.constraint(equalTo: contentView.topAnchor),
        card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        controls.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset),
        controls.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
        controls.topAnchor.constraint(equalTo: card.topAnchor, constant: inset),
        controls.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset),
        text.leadingAnchor.constraint(equalTo: line.leadingAnchor),
        text.trailingAnchor.constraint(equalTo: line.trailingAnchor),
        text.topAnchor.constraint(equalTo: line.topAnchor),
        text.bottomAnchor.constraint(equalTo: line.bottomAnchor),
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
      ])
      for button in [actions, history] {
        let width = button.widthAnchor.constraint(equalToConstant: 36)
        width.priority = .defaultHigh
        width.isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
      }
    }

    func show(_ row: TaskRowState, expanded: Bool, flashed: Bool, in environment: EnvironmentValues)
    {
      let nextAppearance = InspectorTaskAppearance(
        environment, expanded: expanded, flashed: flashed)
      guard self.row != row || rowAppearance != nextAppearance else { return }
      rowAppearance = nextAppearance
      self.row = row
      card.backgroundColor = UIColor(row.tint(flashed: flashed).resolve(in: environment))
      let symbol = row.glyph
      glyph.image = symbol.symbol.flatMap { UIImage(systemName: $0) }
      let ink = UIColor(symbol.tint.resolve(in: environment))
      glyph.tintColor = ink
      number.isHidden = symbol.symbol != nil || row.state == .running
      if !number.isHidden {
        number.text = "\(row.number)"
        number.textColor = ink
        number.layer.borderColor = ink.cgColor
      }
      if row.state == .running { busy.startAnimating() } else { busy.stopAnimating() }
      let size = UIFont.preferredFont(forTextStyle: .callout).pointSize
      name.font = .systemFont(ofSize: size, weight: row.emphasized ? .medium : .regular)
      name.text = row.name
      name.textColor = UIColor(
        (row.state == .waiting ? Theme.secondary : ThemeColor.primary).resolve(in: environment))
      detail.textColor = UIColor(Theme.secondary.resolve(in: environment))
      let caption = UIFont.preferredFont(forTextStyle: .caption1)
      detail.font = caption
      time.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      time.textColor = UIColor(
        (row.state == .running ? ThemeColor.controlTint : Theme.secondary).resolve(in: environment))
      detail.isHidden = row.detail == nil
      let now = Date.now
      showDetail(row.detail, at: now, font: caption, environment: environment)
      updateTime(now)
      showControls(row, expanded: expanded)
    }

    private func showControls(_ row: TaskRowState, expanded: Bool) {
      line.isUserInteractionEnabled = row.markerRowID != nil
      line.isAccessibilityElement = true
      line.accessibilityTraits = row.markerRowID != nil ? .button : .staticText
      line.accessibilityIdentifier = row.markerRowID == nil ? nil : "tasks-row-show-\(row.id)"
      line.accessibilityHint = row.markerRowID == nil ? nil : "Show in the chat"
      line.accessibilityValue = row.stateLabel
      history.isHidden = row.isNative
      history.setImage(
        UIImage(systemName: expanded ? "chevron.down" : "chevron.forward"), for: .normal)
      history.accessibilityLabel = "\(expanded ? "Hide" : "Show") \(row.name) history"
      history.accessibilityIdentifier = "tasks-row-history-\(row.id)"
      actions.isHidden = row.action == nil
      actions.accessibilityLabel = "Actions for \(row.name)"
      actions.accessibilityIdentifier = "tasks-row-menu-\(row.id)"
      actions.menu = row.action.map { item in
        UIMenu(children: [
          UIAction(
            title: item.title, image: UIImage(systemName: TaskStyle.symbol(item.kind)),
            identifier: .init("tasks-row-\(item.kind.rawValue)-\(row.id)")
          ) { [weak self] _ in self?.perform(row.id, item.kind) }
        ])
      }
      accessibilityIdentifier = "tasks-row-\(row.id)"
      accessibilityElements = [line, actions, history].filter { !$0.isHidden }
      updateAccessibility()
    }

    private func showDetail(
      _ detailLine: TaskDetailLine?, at now: Date, font: UIFont, environment: EnvironmentValues
    ) {
      guard let words = detailLine?.words(at: now) else {
        detail.text = nil
        return
      }
      let result = NSMutableAttributedString(string: "")
      if let lead = words.lead {
        result.append(
          NSAttributedString(
            string: lead,
            attributes: [
              .font: UIFont.systemFont(ofSize: font.pointSize, weight: .medium),
              .foregroundColor: words.tint.map { UIColor($0.resolve(in: environment)) } ?? detail
                .textColor ?? .secondaryLabel,
            ]))
      }
      result.append(NSAttributedString(string: words.rest, attributes: [.font: font]))
      detail.attributedText = result
      previousDetailTick = now
    }

    func tick(_ now: Date) {
      guard let row else { return }
      updateTime(now)
      if case .started = row.detail, abs(previousDetailTick?.timeIntervalSince(now) ?? 30) >= 30 {
        detail.text = row.detail?.words(at: now).rest
        previousDetailTick = now
      }
      updateAccessibility()
    }

    private func updateTime(_ now: Date) {
      let value = row?.timestamp(at: now)
      if time.text != value { time.text = value }
      time.isHidden = value == nil
    }

    private func updateAccessibility() {
      line.accessibilityLabel = [row?.name, detail.text, time.text].compactMap(\.self).joined(
        separator: ", ")
    }
    @objc private func toggleHistory() { if let id = row?.id { toggle(id) } }
    @objc private func openChat() { if let id = row?.id { open(id) } }
  }
#endif
