import SwiftUI

/// One request in one line, plus the agent or session: "Run `cargo test -p omnigent-core auth`"
/// · "Codex". When the whole payload fits, the row answers directly (Reject and Approve, or the
/// answers); anything substantial shows "Review", which opens the full card.
struct DecisionSummaryRow: View {
  let card: DecisionCard
  let phase: DecisionPhase
  let context: String?
  let canRespond: Bool
  /// Inline answers are offered (the compact dock); `false` in the expanded request list.
  let showsActions: Bool
  var isSelected = false
  let act: (DecisionResponse) -> Void
  let open: () -> Void
  @Environment(\.decisionIDPrefix) private var idPrefix
  @Environment(\.decisionShortcutCardID) private var shortcutCardID
  @Environment(\.decisionShortcutIsLive) private var shortcutIsLive
  @Environment(\.layoutWidth) private var layoutWidth

  #if os(macOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  #endif

  private var summary: DecisionSummary { DecisionSummary(card) }

  var body: some View {
    let summary = summary
    VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
      #if os(macOS)
        if showsActions, summary.answersInline, case .approval = card.kind, !card.needsBrowser,
          phase == .pending || isFailed, dynamicTypeSize == .large, layoutWidth != .compact
        {
          MacApprovalSummaryRow(row: self, summary: summary, codeFont: MessageCodeFont())
        } else {
          adaptiveRow(summary)
        }
      #else
        if showsActions, summary.answersInline, case .choice(_, let options) = card.kind,
          phase == .pending || isFailed
        {
          MobileDecisionChoiceRow(row: self, summary: summary, options: options)
        } else {
          adaptiveRow(summary)
        }
      #endif
      DecisionRequesterLine(card: card)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("\(idPrefix)decision-row-\(card.id)")
  }

  private func adaptiveRow(_ summary: DecisionSummary) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Theme.Spacing.medium) {
        lead(summary)
        trailing(summary)
          .fixedSize(horizontal: true, vertical: false)
      }
      VStack(alignment: .leading, spacing: Theme.Spacing.small) {
        lead(summary)
        HStack(spacing: Theme.Spacing.small) {
          Spacer(minLength: 0)
          trailing(summary)
        }
      }
    }
  }

  private func lead(_ summary: DecisionSummary) -> some View {
    Button(action: open) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
        DecisionStateGlyph(card: card, phase: phase)
        VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
          SummaryText(summary: summary)
            .lineLimit(1)
            .truncationMode(.middle)
          if let secondary = summary.subtitle(context: context, phase: phase) {
            Text(secondary)
              .font(.caption)
              .foregroundStyle(isFailed ? AnyShapeStyle(Theme.failure) : AnyShapeStyle(.secondary))
              .lineLimit(layoutWidth == .compact ? 2 : 1)
          }
        }
        Spacer(minLength: 0)
      }
      .frame(minHeight: Theme.Control.target)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, Theme.Spacing.extraSmall)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
        .fill(isSelected ? AnyShapeStyle(ThemeColor.selection) : AnyShapeStyle(.clear))
    )
    .hoverHighlight()
    .accessibilityLabel(
      [summary.plain, summary.subtitle(context: context, phase: phase)].compactMap(\.self).joined(
        separator: ", ")
    )
    .accessibilityHint(showsActions ? "Shows the full request" : "Selects this request")
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    .accessibilityIdentifier(
      showsActions
        ? "\(idPrefix)decision-open-\(card.id)" : "\(idPrefix)decision-select-\(card.id)")
  }

  @ViewBuilder private func trailing(_ summary: DecisionSummary) -> some View {
    switch phase {
    case .resolving:
      ProgressView().controlSize(.small).accessibilityLabel("Sending your response")
    case .answered(let text, _):
      Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    case .pending, .failed:
      if showsActions {
        if summary.answersInline { inlineActions } else { reviewButton }
      }
    }
  }

  @ViewBuilder private var inlineActions: some View {
    switch card.kind {
    case .approval where card.needsBrowser:
      BrowserHandoffControls(card: card, canRespond: canRespond, act: act)
    case .approval:
      HStack(spacing: Theme.Spacing.small) {
        Button("Reject") { act(.decline) }
          .buttonStyle(.bordered)
          .tint(.primary)
          .disabled(!canRespond)
          .accessibilityIdentifier("\(idPrefix)approval-decline-\(card.id)")
        ApproveButton(
          title: "Approve", cardID: card.id, isEnabled: canRespond,
          ownsShortcut: shortcutIsLive && shortcutCardID == card.id,
          identifier: "\(idPrefix)approval-approve-\(card.id)", controlSize: .regular,
          isProminent: shortcutCardID == nil || shortcutCardID == card.id
        ) { act(.approve) }
      }
      .fixedSize()
    case .choice(_, let options):
      DecisionOptions(
        options: options, cardID: card.id, expanded: false, enabled: canRespond, act: act)
    case .form, .externalPage, .unsupported:
      reviewButton
    }
  }

  private var reviewButton: some View {
    Button(action: open) {
      Label("Review", systemImage: "chevron.right")
        .labelStyle(TrailingIconLabelStyle())
    }
    .buttonStyle(.bordered)
    .tint(.primary)
    .accessibilityHint("Shows the full request")
    .accessibilityIdentifier("\(idPrefix)decision-review-\(card.id)")
  }

  private var isFailed: Bool {
    if case .failed = phase { return true }
    return false
  }

}

/// The summary with its command or file name monospaced.
struct SummaryText: View {
  let summary: DecisionSummary
  @Environment(\.layoutWidth) private var layoutWidth

  var body: some View {
    if let code = summary.code {
      Text("\(summary.lead) \(Text(verbatim: code).font(DecisionCode.font(layoutWidth)))")
        .font(Theme.Typography.label)
    } else {
      Text(summary.lead).font(Theme.Typography.label)
    }
  }
}

/// Title first, then the icon ("Review ›").
struct TrailingIconLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Theme.Spacing.extraSmall) {
      configuration.title
      configuration.icon.imageScale(.small)
    }
  }
}
