#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A thought inside an open Worked fold. Rich blocks keep their Markdown controls.
  final class MobileReasoningFold: UIView {
    private let style: TranscriptCollectionTextStyle
    private let showsLeadingRule: Bool
    private var leadingInset: CGFloat {
      showsLeadingRule ? min(currentWidth, Theme.Spacing.medium) : 0
    }
    private var state: TranscriptReasoningState
    private let rule = UIView()
    private let icon = UIImageView(image: UIImage(systemName: "brain"))
    private let title = UILabel()
    private let chevron = UIImageView()
    private let live = LoopingLayerHost()
    let toggle = TouchPrimaryActionButton(type: .custom)
    private let detail = TranscriptCollectionHostedContent()
    private let prose: TranscriptSecondaryProse
    private var row: Row? { state.row }
    private var detailSource: String?
    private var detailWidth: CGFloat?
    private var detailStreaming = false
    private var currentWidth: CGFloat = 0
    private var rtl = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?

    init(
      style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures,
      showsLeadingRule: Bool = true
    ) {
      self.showsLeadingRule = showsLeadingRule
      self.style = style
      prose = TranscriptSecondaryProse(style: style)
      state = TranscriptReasoningState(disclosures: disclosures)
      super.init(frame: .zero)
      for view in [rule, icon, title, chevron, toggle] { addSubview(view) }
      for view in [rule, icon, title, chevron, live] { view.isAccessibilityElement = false }
      rule.isHidden = !showsLeadingRule
      rule.backgroundColor = .separator
      icon.tintColor = .secondaryLabel
      chevron.tintColor = .tertiaryLabel
      title.textColor = .secondaryLabel
      title.lineBreakMode = .byTruncatingTail
      toggle.isPointerInteractionEnabled = true
      toggle.addTarget(self, action: #selector(disclose), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: Row, width: CGFloat, rightToLeft: Bool) {
      state.show(next)
      currentWidth = width
      rtl = rightToLeft
      render()
    }

    @objc private func disclose() {
      guard toggle.isEnabled else { return }
      state.toggle()
      render()
      changed?()
    }

    private func render() {
      guard let row, let activity = row.activity else { return }
      let values = style.environment.values ?? NativeViewContext()
      let source = ReasoningText.text(activity)
      let enabled = row.isStreaming || source != nil
      let open = enabled && state.isExpanded
      let font = configureHeader(
        row, activity: activity, values: values, enabled: enabled, open: open)
      let headerHeight = layoutHeader(font: font, streaming: row.isStreaming, enabled: enabled)
      let inset = Theme.Spacing.small
      let bodyX = leadingInset + Theme.Spacing.section
      let bodyWidth = max(0, currentWidth - bodyX - inset)
      let origin = rect(bodyX, headerHeight, bodyWidth, 0).origin
      let bodyHeight: CGFloat
      if let measured = prose.show(
        open ? source : nil, streaming: row.isStreaming, in: self, at: origin, width: bodyWidth)
      {
        if detailSource != nil {
          detail.close()
          detailSource = nil
        }
        bodyHeight = measured
      } else if open, let source {
        if source != detailSource || detailWidth != bodyWidth || detailStreaming != row.isStreaming
        {
          detailSource = source
          detailWidth = bodyWidth
          detailStreaming = row.isStreaming
          detail.show(
            TranscriptReasoningDetail(
              source: source, streaming: row.isStreaming, environment: style.environment,
              width: bodyWidth),
            in: self
          ) { [weak self] in
            guard let self else { return }
            self.render()
            self.changed?()
          }
        }
        detail.place(at: origin, width: bodyWidth)
        bodyHeight = detail.height
      } else {
        detail.close()
        detailSource = nil
        bodyHeight = 0
      }
      height = headerHeight + (open ? bodyHeight + inset : 0)
      rule.frame = rect(0, 0, min(1, currentWidth), height)
    }

    private func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: rtl ? currentWidth - leading - width : leading, y: top, width: width, height: height)
    }

    private func configureHeader(
      _ row: Row, activity: Activity, values: NativeViewContext, enabled: Bool, open: Bool
    ) -> UIFont {
      let preview = ReasoningText.preview(activity, isStreaming: row.isStreaming)
      let heading =
        preview ?? ReasoningRowView.title(isStreaming: row.isStreaming, duration: state.duration)
      let category = values.dynamicTypeSize.category
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let pointSize = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
      let font = UIFont.systemFont(ofSize: pointSize, weight: .medium)
      let text = NSMutableAttributedString(string: "")
      if preview != nil {
        text.append(
          NSAttributedString(
            string: "Thinking: ",
            attributes: [.font: UIFont.systemFont(ofSize: pointSize, weight: .semibold)]))
      }
      text.append(NSAttributedString(string: heading, attributes: [.font: font]))
      title.attributedText = text
      title.numberOfLines = preview == nil ? 2 : 1
      title.textAlignment = rtl ? .right : .left
      toggle.isEnabled = enabled && values.isEnabled
      toggle.accessibilityLabel = text.string
      toggle.accessibilityValue =
        enabled ? (open ? String(localized: "Expanded") : String(localized: "Collapsed")) : nil
      toggle.accessibilityHint = enabled ? String(localized: "Shows details") : nil
      toggle.accessibilityTraits = enabled ? .button : .staticText
      toggle.accessibilityIdentifier = enabled ? "reasoning-toggle-\(row.id)" : nil
      accessibilityIdentifier = "reasoning-\(row.id)"
      if row.isStreaming {
        if live.superview == nil { insertSubview(live, belowSubview: toggle) }
        live.configure(
          shape: LiveIndicator.shape, motion: LiveIndicator.motion,
          colors: LoopingColors(.secondary, for: LiveIndicator.shape, in: values),
          isAnimating: !values.accessibilityReduceMotion && values.appearsActive
            && values.windowIsActive)
      } else {
        live.removeFromSuperview()
      }
      chevron.isHidden = !enabled
      let symbol = open ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
      chevron.image = UIImage(
        systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: style.captionFont))
      return font
    }

    private func layoutHeader(font: UIFont, streaming: Bool, enabled: Bool) -> CGFloat {
      let inset = Theme.Spacing.small
      let leading = leadingInset
      let iconWidth = Theme.Control.icon
      let textX = leading + 2 * inset + iconWidth
      let indicatorWidth = streaming ? LiveIndicator.size.width + inset : 0
      let chevronWidth = enabled ? ceil(style.captionFont.lineHeight) + inset : 0
      let textWidth = max(0, currentWidth - textX - indicatorWidth - chevronWidth - 2 * inset)
      let textHeight = ceil(
        title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
      let headerHeight = max(iconWidth, textHeight) + 2 * inset
      icon.contentMode = .scaleAspectFit
      icon.frame = rect(
        leading + inset, inset, iconWidth, min(font.lineHeight, headerHeight - 2 * inset))
      title.frame = rect(textX, inset, textWidth, textHeight)
      let center = inset + font.lineHeight / 2
      live.frame = rect(
        currentWidth - inset - chevronWidth - LiveIndicator.size.width,
        center - LiveIndicator.size.height / 2,
        LiveIndicator.size.width, LiveIndicator.size.height)
      chevron.contentMode = .scaleAspectFit
      chevron.frame = rect(
        currentWidth - inset - style.captionFont.lineHeight,
        center - style.captionFont.lineHeight / 2,
        style.captionFont.lineHeight, style.captionFont.lineHeight)
      toggle.frame = rect(leading, 0, max(0, currentWidth - leading), headerHeight)
      return headerHeight
    }
  }

#endif
