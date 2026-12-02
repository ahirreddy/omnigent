#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileInboxApprovalCell: UITableViewCell {
    private let lead = TouchPrimaryActionButton(configuration: .plain())
    private let approve = TouchPrimaryActionButton(configuration: .filled())
    private let reject = TouchPrimaryActionButton(configuration: .bordered())
    private lazy var choices = UIStackView(arrangedSubviews: [reject, approve])
    private lazy var card = UIStackView(arrangedSubviews: [lead, choices])
    private lazy var column = UIStackView(arrangedSubviews: [card, commands])
    private let commands = MobileInboxDetailActions(frame: .zero)
    private var item: InboxItem?
    private var glyphColor: UIColor?
    private var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
    private var environment = EnvironmentValues()
    var review: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      selectionStyle = .none
      lead.contentHorizontalAlignment = .leading
      lead.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      lead.titleLabel?.lineBreakMode = .byTruncatingMiddle
      choices.spacing = Theme.Spacing.small
      choices.setContentCompressionResistancePriority(.required, for: .horizontal)
      reject.configuration?.title = String(localized: "Reject")
      approve.configuration?.title = String(localized: "Approve")
      reject.tintColor = .label
      for button in [lead, reject, approve] {
        button.isPointerInteractionEnabled = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
          .isActive = true
      }
      card.isLayoutMarginsRelativeArrangement = true
      card.directionalLayoutMargins = .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium,
        bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium)
      card.spacing = Theme.Spacing.small
      card.layer.cornerRadius = Theme.Radius.large
      card.backgroundColor = .secondarySystemGroupedBackground
      column.axis = .vertical
      column.spacing = Theme.Spacing.small
      column.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(column)
      NSLayoutConstraint.activate([
        column.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        column.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        column.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        column.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
      ])
      lead.addAction(UIAction { [weak self] _ in self?.review?() }, for: .primaryActionTriggered)
      approve.addAction(
        UIAction { [weak self] _ in self?.answer(.approve) }, for: .primaryActionTriggered)
      reject.addAction(
        UIAction { [weak self] _ in self?.answer(.decline) }, for: .primaryActionTriggered)
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateLabel))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: InboxItem, actions: InboxActions, environment: EnvironmentValues, width: CGFloat
    ) {
      guard let decision = next.decision else { return }
      let tint = UIColor(
        DecisionStateGlyph(card: decision, phase: next.phase).tint.resolve(in: environment))
      let refresh = item != next || glyphColor != tint
      glyphColor = tint
      item = next
      respond = actions.respond
      self.environment = environment
      commands.show(next, actions: actions)
      let enabled = !next.isReadOnly && actions.respond != nil
      approve.isEnabled = enabled
      reject.isEnabled = enabled
      approve.tintColor = UIColor(Theme.accent.resolve(in: environment))
      accessibilityIdentifier = "inbox-detail-\(next.id)"
      column.accessibilityIdentifier = "inbox-decision-\(decision.id)"
      card.accessibilityIdentifier = "inbox-decision-row-\(decision.id)"
      lead.accessibilityIdentifier = "inbox-decision-open-\(decision.id)"
      approve.accessibilityIdentifier = "inbox-approval-approve-\(decision.id)"
      reject.accessibilityIdentifier = "inbox-approval-decline-\(decision.id)"
      if refresh { updateLabel() }
      fit(width)
    }

    @objc private func updateLabel() {
      guard let item, let decision = item.decision else { return }
      let summary = DecisionSummary(decision)
      let context = [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(
        separator: " · ")
      let secondary = summary.subtitle(context: context, phase: item.phase)
      let glyph = DecisionStateGlyph(card: decision, phase: item.phase)
      var label = UIButton.Configuration.plain()
      label.image = UIImage(systemName: glyph.symbol)?.withTintColor(
        UIColor(glyph.tint.resolve(in: environment)), renderingMode: .alwaysOriginal)
      label.imagePadding = Theme.Spacing.small
      label.baseForegroundColor = .label
      label.contentInsets = .zero
      var title = AttributedString(summary.lead)
      title.uiKit.font = UIFont.preferredFont(forTextStyle: .subheadline)
      if let code = summary.code {
        var monospace = AttributedString(" " + code)
        monospace.uiKit.font = UIFont.monospacedSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular)
        title.append(monospace)
      }
      label.attributedTitle = title
      label.titleLineBreakMode = .byTruncatingMiddle
      if let secondary {
        var subtitle = AttributedString(secondary)
        subtitle.uiKit.font = UIFont.preferredFont(forTextStyle: .caption1)
        subtitle.uiKit.foregroundColor =
          if case .failed = item.phase {
            UIColor(Theme.failure.resolve(in: environment))
          } else { .secondaryLabel }
        label.attributedSubtitle = subtitle
      }
      lead.configuration = label
      lead.accessibilityLabel = [summary.plain, secondary].compactMap(\.self).joined(
        separator: ", ")
    }

    private func answer(_ response: DecisionResponse) {
      guard let item, let decision = item.decision, !item.isReadOnly, item.inlineApproval != nil
      else {
        return
      }
      respond?(decision, response)
    }

    override func layoutSubviews() {
      fit(bounds.width)
      super.layoutSubviews()
    }

    private func fit(_ width: CGFloat) {
      guard width > 0 else { return }
      let space =
        width - card.layoutMargins.left - card.layoutMargins.right
        - contentView.layoutMargins.left - contentView.layoutMargins.right
      let choiceWidth =
        approve.intrinsicContentSize.width + reject.intrinsicContentSize.width + choices.spacing
      let choiceAxis: NSLayoutConstraint.Axis = choiceWidth > space ? .vertical : .horizontal
      if choices.axis != choiceAxis { choices.axis = choiceAxis }
      let inline =
        choiceAxis == .horizontal
        && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        && lead.intrinsicContentSize.width + choiceWidth + card.spacing <= space
      let axis: NSLayoutConstraint.Axis = inline ? .horizontal : .vertical
      if card.axis != axis { card.axis = axis }
    }

    func endDisplay() {
      item = nil
      respond = nil
      review = nil
      commands.clear()
      approve.isEnabled = false
      reject.isEnabled = false
      for view in [self, column, card, lead, approve, reject] { view.accessibilityIdentifier = nil }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      endDisplay()
    }
  }
#endif
