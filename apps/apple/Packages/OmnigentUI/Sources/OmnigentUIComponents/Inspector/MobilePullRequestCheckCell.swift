#if os(iOS)
  import UIKit

  final class MobilePullRequestCheckCell: UITableViewCell {
    var press: (() -> Bool)?
    private let label = UILabel()
    private var icon: UIImageView?
    private var disclosure: UIImageView?
    private var showsGroup = false
    private static let iconWidth: CGFloat = 18
    private static var inset: CGFloat { Theme.Spacing.medium }
    private static var jobIndent: CGFloat { inset + iconWidth + Theme.Spacing.extraSmall }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      isAccessibilityElement = true
      label.isAccessibilityElement = false
      label.numberOfLines = 0
      label.lineBreakMode = .byWordWrapping
      contentView.addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    static func height(_ title: String, isGroup: Bool, width: CGFloat, font: UIFont) -> CGFloat {
      let trailing = isGroup ? inset + iconWidth : inset
      let available = max(1, width - jobIndent - trailing)
      let bounds = title.boundingRect(
        with: CGSize(width: available, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font],
        context: nil)
      return ceil(max(font.lineHeight, bounds.height)) + 2 * Theme.Spacing.extraSmall
    }

    func show(
      _ row: PullRequestCheckRow, group: PullRequestCheckGroup, expanded: Bool, color: UIColor?,
      font: UIFont
    ) {
      let run = row.job
      showsGroup = run == nil
      let title = run?.name ?? "\(group.count) \(group.bucket.rawValue)"
      let actionable = run.map { $0.url != nil } ?? !group.runs.isEmpty
      label.text = title
      label.font = font
      label.textColor = showsGroup ? color ?? .label : actionable ? .label : .tertiaryLabel
      if showsGroup, icon == nil {
        icon = addIcon()
        disclosure = addIcon()
      }
      icon?.isHidden = !showsGroup
      disclosure?.isHidden = !showsGroup || !actionable
      if showsGroup {
        let symbols = UIImage.SymbolConfiguration(textStyle: .footnote)
        icon?.image = UIImage(
          systemName: PullRequestChecksSection.symbol(group.bucket), withConfiguration: symbols)
        icon?.tintColor = color
        disclosure?.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward", withConfiguration: symbols)
        disclosure?.tintColor = .secondaryLabel
      }
      accessibilityLabel = title
      accessibilityHint = run?.url?.absoluteString
      accessibilityValue = showsGroup && actionable ? (expanded ? "Expanded" : "Collapsed") : nil
      accessibilityTraits = showsGroup ? .button : .link
      if !actionable { accessibilityTraits.insert(.notEnabled) }
      setNeedsLayout()
    }

    private func addIcon() -> UIImageView {
      let view = UIImageView()
      view.contentMode = .scaleAspectFit
      view.isAccessibilityElement = false
      contentView.addSubview(view)
      return view
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let trailing = showsGroup ? Self.inset + Self.iconWidth : Self.inset
      let inset = Theme.Spacing.extraSmall
      label.frame = CGRect(
        x: rtl ? trailing : Self.jobIndent, y: inset,
        width: max(0, bounds.width - Self.jobIndent - trailing),
        height: max(0, bounds.height - 2 * inset))
      guard showsGroup else { return }
      let far = max(0, bounds.width - Self.inset - Self.iconWidth)
      icon?.frame = CGRect(
        x: rtl ? far : Self.inset, y: 0, width: Self.iconWidth, height: bounds.height)
      disclosure?.frame = CGRect(
        x: rtl ? Self.inset : far, y: 0, width: Self.iconWidth, height: bounds.height)
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }

    override func prepareForReuse() {
      super.prepareForReuse()
      press = nil
    }
  }
#endif
