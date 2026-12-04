#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileDecisionRequestCell: UITableViewCell {
    private let lead = MobileDecisionSummaryButton()
    private var status: UIView?
    private var requester: UIView?
    private var openRequester: (() -> Void)?
    private var rightToLeft = false
    private var sheet = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = false
      selectionStyle = .none
      contentView.addSubview(lead)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: DecisionSummaryRow, sheet: Bool, font: MessageCodeFont, environment: EnvironmentValues,
      requesterAction: @escaping () -> Void
    ) {
      self.sheet = sheet
      rightToLeft = environment.layoutDirection == .rightToLeft
      semanticContentAttribute = rightToLeft ? .forceRightToLeft : .forceLeftToRight
      backgroundColor = sheet ? .secondarySystemGroupedBackground : .clear
      accessoryType = sheet ? .disclosureIndicator : .none
      accessibilityIdentifier = "\(environment.decisionIDPrefix)decision-row-\(row.card.id)"
      lead.show(
        row, summary: DecisionSummary(row.card), environment: environment, sheet: sheet,
        codeFont: font)
      isAccessibilityElement = sheet
      if sheet {
        accessibilityIdentifier = lead.accessibilityIdentifier
        accessibilityLabel = lead.accessibilityLabel
        accessibilityHint = lead.accessibilityHint
        accessibilityTraits = environment.isEnabled ? [.button] : [.button, .notEnabled]
      }
      lead.isAccessibilityElement = !sheet
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let nextStatus = sheet ? nil : statusView(for: row.phase, font: caption)
      replace(status, with: nextStatus)
      status = nextStatus
      let nextRequester = requesterView(
        for: row, environment: environment, caption: caption, requesterAction: requesterAction)
      replace(requester, with: nextRequester)
      requester = nextRequester
      accessibilityElements = sheet ? nil : [lead, status, requester].compactMap { $0 }
      setNeedsLayout()
    }

    private func requesterView(
      for row: DecisionSummaryRow, environment: EnvironmentValues, caption: UIFont,
      requesterAction: @escaping () -> Void
    ) -> UIView? {
      let actions = environment.conversationActions
      let linked = actions.openChild != nil || actions.openSession != nil
      openRequester = linked && environment.isEnabled ? requesterAction : nil
      if !sheet && row.card.isMirrored {
        let label = DecisionRequesterLine.label(for: row.card)
        if linked {
          let button =
            requester as? TouchPrimaryActionButton ?? TouchPrimaryActionButton(type: .system)
          if button !== requester {
            button.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
          }
          button.setTitle(label, for: .normal)
          button.titleLabel?.font = caption
          button.titleLabel?.lineBreakMode = .byTruncatingTail
          button.contentHorizontalAlignment = rightToLeft ? .right : .left
          button.accessibilityTraits.insert(.link)
          if button.accessibilityIdentifier
            != "\(environment.decisionIDPrefix)decision-requester-\(row.card.id)"
          {
            button.cancelTracking(with: nil)
          }
          button.accessibilityIdentifier =
            "\(environment.decisionIDPrefix)decision-requester-\(row.card.id)"
          button.isEnabled = environment.isEnabled
          return button
        } else {
          return labelView(requester, text: label, font: caption)
        }
      } else {
        return nil
      }
    }

    private func labelView(_ previous: UIView?, text: String, font: UIFont) -> UILabel {
      let label = previous as? UILabel ?? UILabel()
      label.font = font
      label.text = text
      label.textColor = .secondaryLabel
      label.lineBreakMode = .byTruncatingTail
      return label
    }

    private func statusView(for phase: DecisionPhase, font: UIFont) -> UIView? {
      switch phase {
      case .pending, .failed: return nil
      case .answered(let summary, _): return labelView(status, text: summary, font: font)
      case .resolving:
        let spinner = status as? UIActivityIndicatorView ?? UIActivityIndicatorView(style: .medium)
        spinner.isAccessibilityElement = true
        spinner.accessibilityLabel = String(localized: "Sending your response")
        spinner.startAnimating()
        return spinner
      }
    }

    private func replace(_ old: UIView?, with new: UIView?) {
      if old !== new {
        old?.removeFromSuperview()
        if let new { contentView.addSubview(new) }
      }
    }

    override func accessibilityActivate() -> Bool {
      sheet ? lead.accessibilityActivate() : super.accessibilityActivate()
    }

    @objc private func open() { openRequester?() }

    private struct Layout {
      var lead: CGRect
      var status: CGRect
      var requester: CGRect
      var height: CGFloat
    }

    private func layout(at width: CGFloat) -> Layout {
      let side = sheet ? directionalLayoutMargins.leading : 2 * Theme.Spacing.extraSmall
      let vertical = sheet ? Theme.Spacing.large : Theme.Spacing.tiny
      // The grouped cell already reserves trailing space for its disclosure indicator.
      let trailing = sheet ? Theme.Spacing.small : side
      let available = max(0, width - side - trailing)
      let unconstrained = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      let statusSize = status?.sizeThatFits(unconstrained) ?? .zero
      let natural = lead.sizeThatFits(unconstrained)
      let gap = status == nil ? 0 : Theme.Spacing.medium
      let stacks = status != nil && natural.width + gap + statusSize.width > available
      let titleWidth = stacks ? available : max(0, available - gap - statusSize.width)
      let titleHeight = lead.sizeThatFits(CGSize(width: titleWidth, height: unconstrained.height))
        .height
      let lineHeight = stacks ? titleHeight : max(titleHeight, statusSize.height)
      let statusWidth = min(available, statusSize.width)
      func frame(_ leading: CGFloat, _ top: CGFloat, _ frameWidth: CGFloat, _ frameHeight: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rightToLeft ? trailing + available - leading - frameWidth : side + leading,
          y: vertical + top,
          width: frameWidth, height: frameHeight)
      }
      let title = frame(0, (lineHeight - titleHeight) / 2, titleWidth, titleHeight)
      let state = frame(
        available - statusWidth,
        stacks ? lineHeight + Theme.Spacing.small : (lineHeight - statusSize.height) / 2,
        statusWidth, statusSize.height)
      let beforeRequester = max(title.maxY, state.maxY)
      let linkSize =
        requester?.sizeThatFits(CGSize(width: available, height: unconstrained.height)) ?? .zero
      let linkTop = beforeRequester + (requester == nil ? 0 : Theme.Spacing.tiny)
      let link = frame(0, linkTop - vertical, min(available, linkSize.width), linkSize.height)
      return Layout(lead: title, status: state, requester: link, height: link.maxY + vertical)
    }

    func height(at width: CGFloat) -> CGFloat { layout(at: width).height }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      guard sheet, horizontal == .required else {
        return super.systemLayoutSizeFitting(
          targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
      }
      // UIKit lays out the system disclosure accessory and grouped margins at the proposed width.
      bounds.size.width = targetSize.width
      super.layoutSubviews()
      return CGSize(width: targetSize.width, height: height(at: contentView.bounds.width))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let frames = layout(at: contentView.bounds.width)
      lead.frame = frames.lead
      status?.frame = frames.status
      requester?.frame = frames.requester
    }
  }
#endif
