import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct EmptyTranscriptView {
  let state: ConversationViewState

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Self.loadingPadding), alignment: .center)
    if state.isHydrating {
      #if os(macOS)
        stack.append(TranscriptHistoryProgress().initialView(in: context))
        return stack
      #else
        stack.append(TranscriptCollectionLoadingCaption(category: context.dynamicTypeSize.category))
        return stack
      #endif
    }
    guard Self.isEmpty(state) else { return NativeSlot(frame: .zero) }
    if state.header.settings?.sideChatSourceId != nil, !state.hasMoreHistory {
      return SideChatIntro().makeView(in: context)
    }
    if !state.hasMoreHistory {
      let mascot =
        context.isActiveTabPane ? OttoView().makeView(in: context) : NativeView(frame: .zero)
      stack.append(SizedContent(mascot, width: Theme.Control.mascot, height: Theme.Control.mascot))
    }
    stack.append(contentLabel(Self.title(state), font: context.font(.title2, weight: .semibold)))
    let detail = contentLabel(
      Self.detail(state), font: context.font(.callout), color: .secondaryText)
    #if os(macOS)
      detail.alignment = .center
    #else
      detail.textAlignment = .center
    #endif
    stack.append(detail)
    return stack.named("transcript-empty")
  }

  /// Whether the conversation is known to be empty, not still loading its history.
  static func isEmpty(_ state: ConversationViewState) -> Bool {
    !state.isLoadingHistory && !state.isHydrating && state.turnStartedAt == nil
  }

  static let loadingTitle = "Loading conversation\u{2026}"
  static let loadingIdentifier = "transcript-loading"
  static let loadingPadding = Theme.Spacing.section * 2

  /// The one empty-state heading, which the new-session page shares.
  static let heading = "What should we work on?"

  static func title(_ state: ConversationViewState) -> String {
    state.hasMoreHistory ? "No messages on this page" : heading
  }

  /// The next step, in the user's terms.
  static func detail(_ state: ConversationViewState) -> String {
    if state.hasMoreHistory { return "Load earlier messages to continue." }
    if state.header.readOnly { return "This session has no messages yet." }
    return "Send a message to get started."
  }
}

/// How serious a ``StatusBanner`` is: its glyph and tint.
enum StatusBannerKind {
  /// Something failed (a turn, a send, the connection).
  case failure
  /// The app cannot tell what happened and needs the user to check.
  case uncertain
  /// For information, such as a session continuing elsewhere.
  case notice

  var systemImage: String {
    switch self {
    case .failure: "exclamationmark.triangle.fill"
    case .uncertain: "questionmark.circle.fill"
    case .notice: "arrow.turn.down.right"
    }
  }

  var tint: ThemeColor {
    switch self {
    case .failure: Theme.failure
    case .uncertain: Theme.warning
    case .notice: Theme.secondary
    }
  }
}

struct StatusBanner {
  let kind: StatusBannerKind
  let title: String?
  let detail: String
  var copyText: String?
  let identifier: String
  var actions: [NativeView] = []

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
    row.append(contentIcon(kind.systemImage, color: kind.tint.resolve(in: context)))
    let text = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    if let title {
      text.append(contentLabel(title, font: context.font(.callout, weight: .semibold)))
    }
    text.append(
      contentLabel(
        detail, font: context.font(.callout), color: title == nil ? .primaryText : .secondaryText,
        selectable: true))
    row.append(text, share: 1)
    if let copyText {
      let menu = contentMenu("More", in: context) {
        [
          .action(
            .init(title: kind == .failure ? "Copy Error" : "Copy", symbol: "doc.on.doc") {
              Pasteboard.copy(copyText)
            })
        ]
      }
      row.append(menu.named("\(identifier)-more"), fixed: Theme.Control.target)
    }
    stack.append(row)
    if !actions.isEmpty {
      let buttons = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      buttons.appendSpace()
      for action in actions { buttons.append(action) }
      stack.append(buttons)
    }
    stack.backdrop = ThemeBackdrop(
      .card(
        tint: kind == .notice ? nil : kind.tint,
        stroke: kind == .notice ? nil : kind.tint.opacity(0.3)), in: context,
      radius: Theme.Radius.medium)
    return stack.named(identifier)
  }
}

struct SupersededBanner {
  let section: EventSection
  let target: String

  func makeView(in context: NativeViewContext) -> NativeView {
    var banner = StatusBanner(
      kind: .notice, title: section.title, detail: section.summary, identifier: "session-superseded"
    )
    if let open = context.conversationActions.openSession {
      banner.actions.append(
        ContentAction("Open", in: context) { open(target) }.named("session-open-successor"))
    }
    return banner.makeView(in: context)
  }
}

nonisolated struct TranscriptFailures: Equatable {
  /// The last turn's failure, unless a recent row already says it.
  var turnFailure: String?
  /// A session error, unless a recent row or the turn's failure already says it.
  var sessionError: String?

  init(_ state: ConversationViewState) {
    let shownInRows = Set(
      state.rows.suffix(20).compactMap { row in
        row.activity?.isFailure == true ? row.activity?.summary : nil
      })
    let failure = state.header.failureMessage
    turnFailure = failure.flatMap { shownInRows.contains($0) ? nil : $0 }
    sessionError = state.errorMessage.flatMap {
      $0 == failure || shownInRows.contains($0) ? nil : $0
    }
  }
}

/// The last turn failed, with Resume when the session can resume.
struct FailureBanner {
  let message: String
  let resume: (@MainActor () -> Void)?
  private static let title = "The last turn failed"

  func makeView(in context: NativeViewContext) -> NativeView {
    var banner = StatusBanner(
      kind: .failure, title: Self.title, detail: message, copyText: message,
      identifier: "turn-failure")
    if let resume {
      banner.actions.append(
        ContentAction("Resume session", in: context, action: resume).named("turn-failure-resume"))
    }
    return banner.makeView(in: context)
  }
}

struct StartupLine {
  let section: EventSection

  func makeView(in context: NativeViewContext) -> NativeView {
    if section.details.first?.text == "failed" {
      let error = section.details.first { $0.id == "error" }?.text ?? ""
      return StatusBanner(
        kind: .failure, title: section.summary, detail: error, copyText: error,
        identifier: "sandbox-failed"
      ).makeView(in: context)
    }
    return LoadingCaptionView(title: section.summary).named("startup-line")
  }
}

struct ErrorBanner {
  let message: String
  /// A headline; `nil` lets the message stand alone.
  var title: String?
  var dismiss: (@MainActor () -> Void)?
  var retry: (@MainActor () -> Void)?
  /// What the two buttons say, where the banner's own words fit better.
  var dismissTitle = "Dismiss"
  var retryTitle = "Retry"
  /// The banner's identifier; its buttons append `-retry` and `-dismiss`.
  var identifier = "session-error"

  func makeView(in context: NativeViewContext) -> NativeView {
    var banner = StatusBanner(
      kind: .failure, title: title, detail: message, copyText: message, identifier: identifier)
    if let dismiss {
      banner.actions.append(
        ContentAction(dismissTitle, in: context, action: dismiss).named("\(identifier)-dismiss"))
    }
    if let retry {
      banner.actions.append(
        ContentAction(retryTitle, in: context, action: retry).named("\(identifier)-retry"))
    }
    let view = banner.makeView(in: context)
    #if os(macOS)
      view.setAccessibilityLabel("Error: \(message)")
    #else
      view.accessibilityLabel = "Error: \(message)"
    #endif
    return view
  }
}
