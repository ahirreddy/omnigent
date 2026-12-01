#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileInboxCell: UITableViewCell {
    private let button = UIButton(type: .custom)
    private let glyph = UIImageView()
    private let initials = UILabel()
    private let face = InboxSummaryFace(frame: .zero)
    private lazy var faceHeight = face.heightAnchor.constraint(equalToConstant: 42)
    var toggle: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      button.addAction(UIAction { [weak self] _ in self?.toggle?() }, for: .primaryActionTriggered)
      button.isAccessibilityElement = true
      contentView.addSubview(button)
      let tile = UIView()
      tile.addSubview(glyph)
      tile.addSubview(initials)
      button.addSubview(tile)
      button.addSubview(face)
      glyph.contentMode = .center
      initials.textAlignment = .center
      initials.font = .systemFont(ofSize: 11, weight: .bold)
      initials.textColor = .white
      tile.isUserInteractionEnabled = false
      face.isUserInteractionEnabled = false
      face.isOpaque = false
      for view in [tile, glyph, initials, face, button] {
        view.translatesAutoresizingMaskIntoConstraints = false
      }
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        button.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        button.topAnchor.constraint(equalTo: contentView.topAnchor),
        button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target),
        tile.widthAnchor.constraint(equalToConstant: 32),
        tile.heightAnchor.constraint(equalTo: tile.widthAnchor),
        tile.leadingAnchor.constraint(equalTo: button.leadingAnchor),
        tile.topAnchor.constraint(equalTo: button.topAnchor, constant: Theme.Spacing.medium),
        tile.bottomAnchor.constraint(
          lessThanOrEqualTo: button.bottomAnchor, constant: -Theme.Spacing.medium),
        glyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
        glyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        initials.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
        initials.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        face.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: Theme.Spacing.medium),
        face.trailingAnchor.constraint(equalTo: button.trailingAnchor),
        face.topAnchor.constraint(equalTo: tile.topAnchor), faceHeight,
        face.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -Theme.Spacing.medium),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ item: InboxItem, feed: MobileInboxFeed, environment: EnvironmentValues, width: CGFloat
    ) {
      let summary = InboxSummary(item, now: feed.now ?? .now)
      let selected = feed.selection == item.id
      let expanded = feed.expanded.contains(item.id)
      _ = face.update(summary, environment: environment)
      measure(width)
      let presentation = InboxKindTile(item: item)
      let color = UIColor(presentation.tone.resolve(in: environment))
      let author = item.comment?.author
      glyph.isHidden = author != nil
      initials.isHidden = author == nil
      if let tile = glyph.superview {
        if let author {
          initials.text = AuthorAvatar.initials(author)
          tile.backgroundColor = UIColor(Color(hex: AuthorAvatar.color(for: author)))
          tile.layer.cornerRadius = 16
        } else {
          glyph.image = UIImage(
            systemName: presentation.symbol,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
          glyph.tintColor = color
          tile.backgroundColor = color.withAlphaComponent(0.12)
          tile.layer.cornerRadius = Theme.Radius.small
        }
      }
      accessibilityIdentifier = "inbox-\(item.id)"
      button.accessibilityIdentifier = "inbox-toggle-\(item.id)"
      button.accessibilityLabel = ([author].compactMap { $0 } + summary.lines).joined(
        separator: ", ")
      button.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      button.accessibilityTraits = selected ? [.button, .selected] : [.button]
      backgroundColor = selected ? UIColor(Theme.selection.resolve(in: environment)) : .clear
    }

    func setActions(_ actions: [UIAccessibilityCustomAction]) {
      button.accessibilityCustomActions = actions
    }

    private func measure(_ width: CGFloat) {
      guard width > 0 else { return }
      let margins = contentView.layoutMargins
      let available = width - margins.left - margins.right - 32 - Theme.Spacing.medium
      let height = max(32, face.size(for: max(1, available)).height)
      if faceHeight.constant != height { faceHeight.constant = height }
    }

    override func layoutSubviews() {
      measure(bounds.width)
      super.layoutSubviews()
    }
  }
#endif
