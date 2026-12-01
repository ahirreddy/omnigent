#if os(iOS)
  import UIKit

  /// A visible graph card. Its button stays available to accessibility as this face is recycled.
  final class MobileGraphFace: UIView {
    private let identity = UIImageView()
    private let name = UILabel()
    private let cost = UILabel()
    private let marker = UIImageView()
    private let busy = UIActivityIndicatorView(style: .medium)
    private let preview = UILabel()
    private let status = UILabel()
    private var node: AgentTreeNode?
    private var style: AgentGraphCardStyle?
    private var current = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      accessibilityElementsHidden = true
      isUserInteractionEnabled = false
      backgroundColor = .systemBackground
      layer.cornerRadius = Theme.Radius.small
      layer.cornerCurve = .continuous
      for view in [identity, name, cost, marker, busy, preview, status] { addSubview(view) }
      for label in [name, cost, preview, status] {
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
      }
      name.font = UIFontMetrics(forTextStyle: .callout).scaledFont(
        for: .systemFont(ofSize: 15, weight: .medium))
      for label in [preview, status] {
        label.font = .preferredFont(forTextStyle: .caption2)
        label.textColor = .secondaryLabel
      }
      cost.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
      cost.textColor = .secondaryLabel
      marker.contentMode = .center
      marker.layer.cornerRadius = 5
      identity.contentMode = .scaleAspectFit
      busy.hidesWhenStopped = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ node: AgentTreeNode, current: Bool, enabled: Bool, style: AgentGraphCardStyle) {
      alpha = enabled ? 1 : 0.5
      guard self.node != node || self.style != style || self.current != current else { return }
      self.node = node
      self.style = style
      self.current = current
      name.text = node.name
      preview.text = node.preview
      status.text = node.isSettled ? nil : node.statusLabel
      cost.text = node.costLabel
      if let harness = node.knownHarness {
        identity.image = AgentHarnessImageKey(
          identifier: harness.identifier, scheme: style.cell.scheme, scale: style.cell.scale
        ).image()
      } else {
        identity.image = UIImage(systemName: node.role.systemImage)
        identity.tintColor = .secondaryLabel
      }
      let tint = style.cell.tint(node.activity)
      marker.tintColor = tint
      marker.backgroundColor = tint.withAlphaComponent(0.15)
      let working = node.activity == .working || node.activity == .launching
      marker.image =
        working
        ? nil
        : UIImage(
          systemName: node.activity.tileSymbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
      if working { busy.startAnimating() } else { busy.stopAnimating() }
      layer.borderWidth = current ? 2 : 1
      layer.borderColor = style.outline(node.activity).resolvedColor(with: traitCollection).cgColor
      setNeedsLayout()
    }

    func stopActivity() {
      busy.stopAnimating()
      node = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let inset = Theme.Spacing.small
      let available = max(0, bounds.width - 2 * inset)
      let captionHeight = max(1, preview.font.lineHeight.rounded(.up))
      let titleHeight = max(18, name.font.lineHeight.rounded(.up))
      let lines = (preview.text == nil ? 0 : 1) + (status.text == nil ? 0 : 1)
      let top = max(0, (bounds.height - titleHeight - CGFloat(lines) * captionHeight) / 2)
      let header = CGRect(x: inset, y: top, width: available, height: titleHeight)
      identity.frame = directed(CGRect(x: header.minX, y: header.midY - 8, width: 16, height: 16))
      marker.frame = directed(
        CGRect(x: header.maxX - 18, y: header.midY - 9, width: 18, height: 18))
      busy.center = marker.center
      let start = header.minX + 16 + Theme.Spacing.extraSmall
      let end = header.maxX - 18 - Theme.Spacing.extraSmall
      let costWidth = max(0, min(end - start, cost.intrinsicContentSize.width))
      cost.frame = directed(
        CGRect(x: end - costWidth, y: top, width: costWidth, height: titleHeight))
      name.frame = directed(
        CGRect(
          x: start, y: top,
          width: max(0, end - start - costWidth - (costWidth > 0 ? Theme.Spacing.extraSmall : 0)),
          height: titleHeight))
      preview.frame = CGRect(x: inset, y: header.maxY, width: available, height: captionHeight)
      status.frame = preview.frame.offsetBy(dx: 0, dy: preview.text == nil ? 0 : captionHeight)
    }

    private func directed(_ rect: CGRect) -> CGRect {
      guard effectiveUserInterfaceLayoutDirection == .rightToLeft else { return rect }
      return CGRect(
        x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }
  }
#endif
