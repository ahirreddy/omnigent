public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Where an approval link's request stands, as the web's `/approve/<session>/<request>` page.
nonisolated public enum ApprovalLinkState: Hashable, Sendable {
  /// Being read.
  case loading
  /// Waiting for an answer, with where the answer stands.
  case pending(DecisionCard, DecisionPhase)
  /// No longer waiting: answered, timed out, cancelled, or unknown.
  case resolved
  /// Answered here: approved, or rejected.
  case submitted(approved: Bool)
  /// The request could not be read, with why.
  case failed(String)
}

/// One approval request opened from a link, answered on its own: the web's approve page drawn
/// as a sheet around the chat's own approval card.
public struct ApprovalLinkView {
  let state: ApprovalLinkState
  let respond: @MainActor (DecisionResponse) -> Void
  let openSession: (@MainActor () -> Void)?
  let done: @MainActor () -> Void

  /// Creates the view.
  /// - Parameters:
  ///   - state: Where the request stands.
  ///   - respond: Answers the request.
  ///   - openSession: Opens the request's session, where it shows in the chat.
  ///   - done: Closes the sheet.
  public init(
    state: ApprovalLinkState, respond: @escaping @MainActor (DecisionResponse) -> Void,
    openSession: (@MainActor () -> Void)?, done: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.respond = respond
    self.openSession = openSession
    self.done = done
  }

  /// The sheet: buttons along the bottom on the Mac, in the navigation bar on iPhone and iPad.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.large))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let openSession {
      row.append(
        ContentAction("Open Session", in: context, action: openSession).named(
          "approval-link-open-session"))
    }
    row.appendSpace()
    let close = ContentAction("Done", in: context, action: done).named("approval-link-done")
    row.append(close)
    #if os(macOS)
      close.keyEquivalent = "\u{1B}"
      stack.append(content(in: context), share: 1)
      stack.append(row)
    #else
      stack.append(row)
      stack.append(content(in: context), share: 1)
    #endif
    return stack.named("approval-link")
  }

  private func content(in context: NativeViewContext) -> NativeView {
    switch state {
    case .loading: return LoadingCaptionView(title: "Loading elicitation…")
    case .pending(let card, let phase):
      let decision = DecisionCardView(card: card, phase: phase, respond: { respond($0) })
      return NativeScrollPane(content: decision.makeView(in: context))
    case .resolved:
      return NativeStack(
        spacing: Theme.Spacing.small,
        views: [
          contentCaption("Elicitation resolved", symbol: "checkmark.circle", in: context),
          contentLabel(
            "This approval request is no longer pending. It may have been resolved, timed out, or cancelled.",
            font: context.font(.body)),
        ])
    case .submitted(let approved):
      return contentCaption(
        approved ? "Approved" : "Rejected",
        symbol: approved ? "checkmark.circle.fill" : "xmark.circle.fill", in: context,
        color: (approved ? Theme.success : Theme.failure).resolve(in: context)
      )
      .named("approval-link-submitted")
    case .failed(let message):
      return NativeStack(
        spacing: Theme.Spacing.small,
        views: [
          contentCaption("Error", symbol: "exclamationmark.triangle", in: context),
          contentLabel(message, font: context.font(.body), selectable: true),
        ])
    }
  }
}
