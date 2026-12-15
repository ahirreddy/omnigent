import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One request in one line, plus the agent or session: "Run `cargo test -p omnigent-core auth`"
/// · "Codex". When the whole payload fits, the row answers directly (Reject and Approve, or the
/// answers); anything substantial shows "Review", which opens the full card.
struct DecisionSummaryRow {
  let card: DecisionCard
  let phase: DecisionPhase
  let context: String?
  let canRespond: Bool
  /// Inline answers are offered (the compact dock); `false` in the expanded request list.
  let showsActions: Bool
  var isSelected = false
  let act: (DecisionResponse) -> Void
  let open: @MainActor () -> Void
  func makeView(in values: NativeViewContext) -> NativeView {
    let summary = DecisionSummary(card)
    let row: NativeView
    #if os(macOS)
      if showsActions, summary.answersInline, case .approval = card.kind, !card.needsBrowser,
        phase == .pending || isFailed, values.dynamicTypeSize == .large,
        values.layoutWidth != .compact
      {
        row = MacApprovalSummaryRow(row: self, summary: summary, codeFont: MessageCodeFont())
          .makeView(in: values)
      } else {
        row = adaptiveRow(summary, in: values)
      }
    #else
      if showsActions, summary.answersInline, case .choice(_, let options) = card.kind,
        phase == .pending || isFailed
      {
        row = MobileDecisionChoiceRow(row: self, summary: summary, options: options).makeView(
          in: values)
      } else {
        row = adaptiveRow(summary, in: values)
      }
    #endif
    let stack = NativeStack(spacing: Theme.Spacing.tiny, views: [row])
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: values)) }
    return stack.named("\(values.decisionIDPrefix)decision-row-\(card.id)")
  }

  private func adaptiveRow(_ summary: DecisionSummary, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.extraSmall, vertical: Theme.Spacing.tiny))
    if isSelected {
      row.backdrop = ThemeBackdrop(.card(tint: .selection), in: values, radius: Theme.Radius.small)
    }
    row.append(DecisionStateGlyph(card: card, phase: phase).makeView(in: values))
    let titles = NativeStack(spacing: Theme.Spacing.tiny)
    titles.append(SummaryText(summary: summary).makeView(in: values))
    let subtitle = summary.subtitle(context: context, phase: phase)
    if let subtitle {
      titles.append(
        contentLabel(
          subtitle, font: values.font(.caption1),
          color: isFailed ? Theme.failure.resolve(in: values) : .secondaryText,
          lines: values.layoutWidth == .compact ? 2 : 1))
    }
    row.append(titles, share: 1)
    let label = [summary.plain, subtitle].compactMap(\.self).joined(separator: ", ")
    let target = PressableContent(row, label: label, in: values, action: open)
    target.button.explain(showsActions ? "Shows the full request" : "Selects this request")
    let id = showsActions ? "decision-open" : "decision-select"
    target.button.identify("\(values.decisionIDPrefix)\(id)-\(card.id)")
    #if os(macOS)
      target.button.setAccessibilitySelected(isSelected)
    #else
      if isSelected { target.button.accessibilityTraits.insert(.selected) }
    #endif
    guard let actions = trailing(summary, in: values) else { return target }
    return ContentPair(target, actions)
  }

  private func trailing(_ summary: DecisionSummary, in values: NativeViewContext) -> NativeView? {
    let prefix = values.decisionIDPrefix
    switch phase {
    case .resolving: return LoadingCaptionView(title: "Sending your response")
    case .answered(let text, _):
      return contentLabel(text, font: values.font(.caption1), color: .secondaryText, lines: 1)
    case .pending, .failed: break
    }
    guard showsActions else { return nil }
    if summary.answersInline {
      switch card.kind {
      case .approval where card.needsBrowser:
        return BrowserHandoffControls(card: card, canRespond: canRespond, act: act).makeView(
          in: values)
      case .approval:
        let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
        let reject = ContentAction("Reject", in: values) { act(.decline) }
        reject.isEnabled = values.isEnabled && canRespond
        row.append(reject.named("\(prefix)approval-decline-\(card.id)"))
        let shortcut = values.decisionShortcutCardID
        row.append(
          ApproveButton(
            title: "Approve", cardID: card.id, isEnabled: canRespond,
            ownsShortcut: values.decisionShortcutIsLive && shortcut == card.id,
            identifier: "\(prefix)approval-approve-\(card.id)", controlSize: .regular,
            isProminent: shortcut == nil || shortcut == card.id
          ) { act(.approve) }.makeView(in: values))
        return row
      case .choice(_, let options):
        return DecisionOptions(
          options: options, cardID: card.id, expanded: false, enabled: canRespond,
          act: act
        ).makeView(in: values)
      case .form, .externalPage, .unsupported: break
      }
    }
    let review = ContentAction("Review", symbol: "chevron.right", in: values, action: open)
    review.explain("Shows the full request")
    return review.named("\(prefix)decision-review-\(card.id)")
  }

  private var isFailed: Bool {
    if case .failed = phase { return true }
    return false
  }
}

struct SummaryText {
  let summary: DecisionSummary

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentLabel(summary.lead, font: Theme.Typography.label, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    if let code = summary.code {
      let text = NSMutableAttributedString(
        string: summary.lead + " ", attributes: [.font: Theme.Typography.label])
      text.append(
        NSAttributedString(
          string: code, attributes: [.font: DecisionCode.font(context.layoutWidth)]))
      #if os(macOS)
        label.attributedStringValue = text
      #else
        label.attributedText = text
      #endif
    }
    return label
  }
}
