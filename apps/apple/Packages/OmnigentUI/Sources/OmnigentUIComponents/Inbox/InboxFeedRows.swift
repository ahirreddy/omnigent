import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Failures from the different sources are independent and individually retryable.
struct InboxFeedBanners {
  let state: InboxViewState
  let actions: InboxActions
  let filter: InboxFilter

  func makeView(in context: NativeViewContext) -> NativeView? {
    let banners = NativeStack(spacing: Theme.Spacing.small)
    func banner(
      _ message: String, retry: String = "Retry",
      action: (@MainActor () -> Void)? = nil, id: String
    ) {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let tint = Theme.failure.resolve(in: context)
      row.append(contentIcon("exclamationmark.triangle", color: tint))
      row.append(contentLabel(message, font: context.font(.callout), color: tint), share: 1)
      if let action { row.append(ContentAction(retry, in: context, action: action)) }
      banners.append(row.named(id))
    }
    if state.failedSessionCount > 0 {
      let plural = state.failedSessionCount == 1 ? "session." : "sessions."
      banner(
        "Couldn’t load inbox items from \(state.failedSessionCount) \(plural)",
        action: actions.retry, id: "inbox-load-error")
    }
    if state.suggestionWriteFailed {
      banner(
        "Couldn’t save your response to this suggestion. Try again.",
        id: "inbox-suggestion-write-error")
    }
    if filter == .advisor, state.advisorSettingsFailed {
      banner(
        "Couldn’t load Omni Advisor settings, so its suggestions are not shown.",
        retry: "Retry settings", action: actions.retryAdvisorSettings,
        id: "inbox-advisor-settings-error")
    }
    if state.suggestionsFailed {
      banner(
        "Couldn’t load suggestions.", retry: "Retry suggestions",
        action: actions.retrySuggestions, id: "inbox-suggestions-error")
    }
    if state.automationsFailed, filter != .awaiting {
      banner(
        "Couldn’t load automation failures.", retry: "Retry automations",
        action: actions.retryAutomations, id: "inbox-automations-error")
    }
    return banners.subviews.isEmpty ? nil : banners
  }
}

struct InboxFeedPaging {
  enum Page: CaseIterable { case sessions, suggestions, automations }

  struct Command {
    let id: String
    let title: String
    let load: (@MainActor () -> Void)?

    init(_ id: String, _ title: String, loading: Bool, load: @escaping @MainActor () -> Void) {
      self.id = id
      self.title = loading ? String(localized: "Loading…") : title
      self.load = loading ? nil : load
    }
  }

  static let checkingTitle = String(localized: "Checking remaining sessions…")
  let checking: Bool
  private(set) var commands: [Page: Command] = [:]
  var isEmpty: Bool { !checking && commands.isEmpty }

  init(state: InboxViewState, actions: InboxActions, filter: InboxFilter, hasItems: Bool) {
    checking = state.isAssembling && hasItems
    if state.hasMoreSessions, let load = actions.loadMoreSessions {
      commands[.sessions] = Command(
        "inbox-load-more", String(localized: "Load more sessions"),
        loading: state.isLoadingMoreSessions, load: load)
    }
    guard filter != .awaiting else { return }
    if state.hasMoreSuggestions, let load = actions.loadMoreSuggestions {
      commands[.suggestions] = Command(
        "inbox-load-more-suggestions", String(localized: "Load more suggestions"),
        loading: state.isLoadingMoreSuggestions, load: load)
    }
    if state.hasMoreAutomations, let load = actions.loadMoreAutomations {
      commands[.automations] = Command(
        "inbox-check-more-automations", String(localized: "Check more automations"),
        loading: state.isLoadingMoreAutomations, load: load)
    }
  }
}
