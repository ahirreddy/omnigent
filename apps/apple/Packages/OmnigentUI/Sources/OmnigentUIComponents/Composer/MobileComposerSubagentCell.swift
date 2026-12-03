#if os(iOS)
  import UIKit

  final class MobileComposerSubagentCell: UITableViewCell {
    struct Metrics: Equatable {
      let name: UIFont
      let status: UIFont
      let tool: UIFont

      init(traits: UITraitCollection) {
        name = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        status = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        tool = .monospacedSystemFont(ofSize: status.pointSize, weight: .regular)
      }

      func firstLine(busy: Bool) -> CGFloat {
        // The progress indicator sits on the status text's first baseline.
        ceil(max(name.lineHeight, status.lineHeight)) + (busy ? 9.5 : 0)
      }

      func height(for child: SubagentChild) -> CGFloat {
        let subtitle =
          child.composerSubtitle == nil ? 0 : Theme.Spacing.tiny + round(tool.lineHeight)
        return firstLine(busy: child.composerShowsProgress) + subtitle + 2 * Theme.Spacing.small
      }
    }

    private let symbol = UIImageView(image: UIImage(systemName: SubagentRows.symbol))
    private let name = UILabel()
    private let subtitle = UILabel()
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let dot = UIView()
    private let tooltip = UIToolTipInteraction(defaultToolTip: "")
    private var metrics = Metrics(traits: .current)
    private var childID: String?
    var activate: (@MainActor (String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundConfiguration = .clear()
      isAccessibilityElement = true
      addInteraction(tooltip)
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      subtitle.textColor = .secondaryLabel
      name.lineBreakMode = .byTruncatingTail
      dot.layer.cornerRadius = 3
      spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
      for view in [symbol, name, subtitle, status, dot, spinner] { contentView.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ child: SubagentChild, metrics: Metrics, tint: UIColor, enabled: Bool) {
      self.metrics = metrics
      childID = child.id
      name.font = metrics.name
      subtitle.font = metrics.tool
      status.font = metrics.status
      name.text = child.name
      subtitle.text = child.composerSubtitle
      subtitle.isHidden = child.composerSubtitle == nil
      status.text = child.statusLabel
      status.textColor = tint
      dot.backgroundColor = tint
      dot.isHidden = child.composerShowsProgress
      spinner.color = tint
      if child.composerShowsProgress { spinner.startAnimating() } else { spinner.stopAnimating() }
      contentView.alpha = enabled ? 1 : 0.5
      tooltip.defaultToolTip = child.name
      accessibilityIdentifier = child.composerAccessibilityID
      accessibilityLabel = child.composerAccessibilityLabel
      accessibilityHint = enabled ? "Opens the sub-agent" : nil
      accessibilityTraits = enabled ? [.button] : [.button, .notEnabled]
      if isSelected { accessibilityTraits.insert(.selected) }
      setNeedsLayout()
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
      let changed = selected != isSelected
      super.setSelected(selected, animated: animated)
      guard changed else { return }
      var background = UIBackgroundConfiguration.clear()
      if selected {
        background.backgroundColor = .tertiarySystemFill
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
      backgroundConfiguration = background
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = contentView.bounds.width
      let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func frame(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
        -> CGRect
      {
        CGRect(
          x: mirrored ? width - leading - itemWidth : leading, y: top, width: itemWidth,
          height: height)
      }
      let edge = Theme.Spacing.small + Theme.Spacing.extraSmall
      let leading = edge + 20 + Theme.Spacing.small
      let line = metrics.firstLine(busy: dot.isHidden)
      let nameTop = Theme.Spacing.small + line - ceil(metrics.name.lineHeight)
      let size = status.intrinsicContentSize
      let markWidth: CGFloat = dot.isHidden ? 16 : 6
      let statusWidth = min(
        size.width, max(0, width - leading - edge - markWidth - Theme.Spacing.extraSmall))
      let trailing = width - edge - statusWidth
      let markX = trailing - Theme.Spacing.extraSmall - markWidth
      let statusY = nameTop + metrics.name.ascender - metrics.status.ascender
      let markY = statusY + size.height / 2
      name.frame = frame(
        leading, nameTop, max(0, markX - Theme.Spacing.small - leading),
        ceil(metrics.name.lineHeight))
      symbol.frame = frame(edge, Theme.Spacing.small, 20, ceil(metrics.name.lineHeight))
      subtitle.frame = frame(
        leading, Theme.Spacing.small + line + Theme.Spacing.tiny,
        max(0, width - leading - edge), ceil(metrics.tool.lineHeight))
      status.frame = frame(trailing, statusY, statusWidth, size.height)
      let mark = frame(markX, markY - markWidth / 2, markWidth, markWidth)
      dot.frame = mark
      spinner.center = CGPoint(x: mark.midX, y: mark.midY)
    }

    override func accessibilityActivate() -> Bool {
      guard let childID, !accessibilityTraits.contains(.notEnabled), let activate else {
        return false
      }
      activate(childID)
      return true
    }
  }
#endif
