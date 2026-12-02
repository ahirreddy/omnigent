#if os(iOS)
  import UIKit

  final class TouchArchivedSessionCell: UITableViewCell {
    private let check = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let details = UILabel()
    private let restore = UIButton(type: .system)
    private let trash = UIButton(type: .system)
    struct Actions {
      let select: () -> Void
      let unarchive: (() -> Void)?
      let delete: (() -> Void)?
    }
    private var actions: Actions?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      titleLabel.font = .preferredFont(forTextStyle: .body)
      titleLabel.adjustsFontForContentSizeCategory = true
      titleLabel.numberOfLines = 0
      details.font = .preferredFont(forTextStyle: .caption1)
      details.adjustsFontForContentSizeCategory = true
      details.textColor = .secondaryLabel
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
        touchWidth.priority = .init(999)
        touchWidth.isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      }
      restore.setImage(UIImage(systemName: "tray.and.arrow.up"), for: .normal)
      trash.setImage(UIImage(systemName: "trash"), for: .normal)
      trash.tintColor = .systemRed
      check.addAction(UIAction { [weak self] _ in self?.actions?.select() }, for: .touchUpInside)
      restore.addAction(
        UIAction { [weak self] _ in self?.actions?.unarchive?() }, for: .touchUpInside)
      trash.addAction(UIAction { [weak self] _ in self?.actions?.delete?() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ session: SessionSummary, selected: Bool, enabled: Bool,
      actions: Actions
    ) {
      titleLabel.text = session.title
      let detail = [session.agentName, session.workspace].filter { !$0.isEmpty }.joined(
        separator: " · ")
      details.text = detail
      details.isHidden = detail.isEmpty
      check.setImage(
        UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"), for: .normal)
      check.accessibilityLabel = "Select \(session.title)"
      check.accessibilityTraits = selected ? [.button, .selected] : .button
      restore.accessibilityLabel = "Unarchive \(session.title)"
      trash.accessibilityLabel = "Delete \(session.title)"
      restore.isHidden = actions.unarchive == nil
      trash.isHidden = actions.delete == nil
      for button in [check, restore, trash] { button.isEnabled = enabled }
      self.actions = actions
    }
  }
#endif
