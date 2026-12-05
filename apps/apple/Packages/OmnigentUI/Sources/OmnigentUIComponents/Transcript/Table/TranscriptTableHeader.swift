import Foundation

/// What the table transcript's top row shows: the history's state, and the banners above the
/// first message.
nonisolated struct TranscriptTableHeader: Hashable, Sendable {
  enum History: Hashable, Sendable {
    case none
    case offersOlder
    case loading

    static let loadTitle = String(localized: "Load earlier messages")
    static let loadSymbol = "clock.arrow.circlepath"
    static let loadIdentifier = "load-older-messages"
    static let loadingTitle = String(localized: "Loading earlier messages…")
    static let loadingIdentifier = "history-loading"
  }

  /// The sole control in this header, including a spacer when there is no earlier history.
  var historyControl: History? {
    guard plan == nil, superseded == nil, empty == nil else { return nil }
    return history
  }

  /// The history control or the initial Chat progress caption can occupy the whole header.
  var usesNativeHistoryCell: Bool {
    guard plan == nil, superseded == nil else { return false }
    guard let empty else { return true }
    return !isCLI && history == .none && empty.isHydrating
  }

  var isCLI = false
  var history: History = .none
  /// The newer session this one was superseded by.
  var superseded: EventSection?
  /// The CLI style's plan, which scrolls with the rows.
  var plan: EventSection?
  /// The conversation, while it has no rows to show (its empty or loading state).
  var empty: ConversationViewState?
}
