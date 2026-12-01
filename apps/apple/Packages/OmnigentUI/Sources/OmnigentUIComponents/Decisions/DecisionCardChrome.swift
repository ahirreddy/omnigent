import SwiftUI

/// The primary action: pink, and on the Mac labelled with Command-Return when it owns the
/// shortcut.
struct ApproveButton: View {
  let title: String
  let cardID: String
  let isEnabled: Bool
  let ownsShortcut: Bool
  let identifier: String
  var controlSize: ControlSize = .large
  /// Pink. A list of rows keeps pink for the one request that owns the shortcut.
  let isProminent: Bool
  let action: () -> Void

  var body: some View {
    #if os(macOS)
      MacDecisionActionButton(
        title: title, enabled: isEnabled, shortcut: ownsShortcut, identifier: identifier,
        large: controlSize == .large, prominent: isProminent, action: action)
    #else
      if isProminent {
        button.buttonStyle(.borderedProminent).tint(Theme.accent)
      } else {
        button.buttonStyle(.bordered).tint(.primary)
      }
    #endif
  }

  #if !os(macOS)
    private var button: some View {
      Button(action: action) {
        Text(title).frame(minWidth: 64)
      }
      .controlSize(controlSize)
      .keyboardShortcut(ownsShortcut ? KeyboardShortcut(.return, modifiers: .command) : nil)
      .disabled(!isEnabled)
      .help(ownsShortcut ? "\(title) (Command-Return)" : title)
      .accessibilityIdentifier(identifier)
    }
  #endif
}

/// The card's status line: read-only, sending, answered or failed.
struct DecisionFooter: View {
  let card: DecisionCard
  let phase: DecisionPhase
  let isReadOnly: Bool
  @Environment(\.decisionIDPrefix) private var idPrefix

  var body: some View {
    switch phase {
    case .pending:
      if isReadOnly {
        Label("Read-only access cannot respond to this request.", systemImage: "eye")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("\(idPrefix)decision-read-only-\(card.id)")
      }
    case .resolving:
      HStack(spacing: Theme.Spacing.small) {
        ProgressView().controlSize(.small)
        Text("Sending your response").font(.caption).foregroundStyle(.secondary)
      }
    case .answered(let summary, _):
      Label("\(summary). Waiting for the server to confirm.", systemImage: "checkmark.circle.fill")
        .font(Theme.Typography.section)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("\(idPrefix)decision-status-\(card.id)")
    case .failed(let message):
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(Theme.failure)
        .textSelection(.enabled)
        .accessibilityIdentifier("\(idPrefix)decision-error-\(card.id)")
    }
  }
}

/// The small state accent: amber while the card waits, green once answered, red on failure.
struct DecisionStateGlyph: View {
  let card: DecisionCard
  let phase: DecisionPhase

  var body: some View {
    Image(systemName: symbol)
      .font(.callout.weight(.semibold))
      .foregroundStyle(tint)
      .frame(width: 18)
      .accessibilityHidden(true)
  }

  private var symbol: String {
    switch phase {
    case .answered: return "checkmark.circle.fill"
    case .failed: return "exclamationmark.triangle.fill"
    case .pending, .resolving: break
    }
    if card.permissions.plan != nil { return "list.bullet.clipboard" }
    if card.permissions.command != nil { return "terminal" }
    if !card.permissions.files.isEmpty { return "pencil" }
    switch card.kind {
    case .approval: return "hand.raised.fill"
    case .choice, .form: return "questionmark.bubble.fill"
    case .externalPage, .unsupported: return "safari"
    }
  }

  private var tint: ThemeColor {
    switch phase {
    case .answered: Theme.success
    case .failed: Theme.failure
    case .pending, .resolving: .approval
    }
  }
}

/// Fits a single set of controls, so approving and tabbing reach the same button after a resize.
struct ApprovalActionLayout: Layout {
  let hasMenu: Bool
  let wrapped: FlowLayout

  func makeCache(subviews: Subviews) -> [CGSize] {
    subviews.map { $0.sizeThatFits(.unspecified) }
  }

  private func idealWidth(_ sizes: [CGSize]) -> CGFloat {
    sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * wrapped.spacing
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize
  {
    let ideal = idealWidth(cache)
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
    if ideal <= width { return CGSize(width: width, height: cache.map(\.height).max() ?? 0) }
    var unused: Void = ()
    return wrapped.sizeThatFits(proposal: proposal, subviews: subviews, cache: &unused)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]
  ) {
    guard idealWidth(cache) <= bounds.width else {
      var unused: Void = ()
      wrapped.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &unused)
      return
    }
    var leading = bounds.minX
    for index in subviews.indices {
      let size = cache[index]
      if hasMenu, index == subviews.count - 1 { leading = bounds.maxX - size.width }
      subviews[index].place(
        at: CGPoint(x: leading, y: bounds.midY - size.height / 2), proposal: ProposedViewSize(size))
      leading += size.width + wrapped.spacing
    }
  }
}
