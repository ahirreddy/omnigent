#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacInboxApprovalCell: MacInboxDetailCell {
    private let card = NSView()
    private let summary = MacApprovalSummaryView()
    private lazy var height = summary.heightAnchor.constraint(equalToConstant: 0)

    static func inlineSummary(for item: InboxItem, environment: NativeViewContext)
      -> DecisionSummary?
    {
      guard let decision = item.decision, case .approval = decision.kind,
        !decision.isMirrored, !decision.needsBrowser, item.isUnresolved,
        environment.dynamicTypeSize == .large, environment.layoutWidth != .compact
      else { return nil }
      switch item.phase {
      case .pending, .failed:
        let summary = DecisionSummary(decision)
        return summary.answersInline ? summary : nil
      case .resolving, .answered: return nil
      }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      installContent([card], stretching: card)
      card.wantsLayer = true
      card.layer?.cornerRadius = Theme.Radius.large
      card.layer?.cornerCurve = .continuous
      for group in [card, summary] {
        group.setAccessibilityElement(true)
        group.setAccessibilityRole(.group)
      }
      summary.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(summary)
      NSLayoutConstraint.activate([
        summary.topAnchor.constraint(equalTo: card.topAnchor, constant: Theme.Spacing.small),
        summary.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Theme.Spacing.small),
        summary.leadingAnchor.constraint(
          equalTo: card.leadingAnchor, constant: Theme.Spacing.medium),
        summary.trailingAnchor.constraint(
          equalTo: card.trailingAnchor, constant: -Theme.Spacing.medium),
        height,
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: InboxRow, content: DecisionSummary, environment: NativeViewContext, width: CGFloat,
      review: @escaping @MainActor () -> Void
    ) {
      let item = next.item
      guard let decision = item.decision else { return }
      showDetail(next, enabled: environment.isEnabled)
      userInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      setAccessibilityIdentifier("inbox-detail-\(item.id)")
      card.setAccessibilityIdentifier("inbox-decision-\(decision.id)")
      card.setAccessibilityLabel(
        "\(DecisionQuestionTitle.cardTitle(for: decision)). \(content.plain)")
      card.layer?.backgroundColor = ThemeColor.surface.resolve(in: environment).cgColor
      card.layer?.borderColor = ThemeColor.border.resolve(in: environment).cgColor
      card.layer?.borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
      summary.setAccessibilityIdentifier("inbox-decision-row-\(decision.id)")
      var values = environment
      values.decisionIDPrefix = "inbox-"
      values.decisionShortcutCardID = next.isSelected && item.approvesDirectly ? decision.id : nil
      values.decisionShortcutIsLive = true
      let request = DecisionSummaryRow(
        card: decision, phase: item.phase,
        context: [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(
          separator: " \u{00B7} "),
        canRespond: item.canApprove && next.actions.respond != nil, showsActions: true,
        act: { [weak self] response in
          guard let row = self?.row, row.item.canApprove, let card = row.item.decision else {
            return
          }
          row.actions.respond?(card, response)
        }, open: review)
      summary.show(
        MacApprovalSummaryRow(row: request, summary: content, codeFont: MessageCodeFont()),
        environment: values)
      measure(width)
    }

    func measure(_ width: CGFloat) {
      let size = summary.size(for: max(0, width - 4 * Theme.Spacing.medium))
      if height.constant != size.height { height.constant = size.height }
    }
  }
#endif
