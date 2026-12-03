import Foundation

/// What the table transcript's last row shows: requests, the working line and failures.
nonisolated struct TranscriptTableFooter: Hashable, Sendable {
  struct Working: Hashable, Sendable {
    var isBlocked: Bool
    var startedAt: Date?
  }

  var isCLI = false
  /// The unanswered requests, as a conversation with no rows.
  var decisions: ConversationViewState?
  var startup: EventSection?
  var working: Working?
  var turnFailure: String?
  var sessionError: String?

  private var hasOtherContent: Bool {
    decisions != nil || startup != nil || turnFailure != nil || sessionError != nil
  }

  /// A CLI turn waiting for its next output, with no surrounding request or error controls.
  var standaloneCLIWorking: Working? {
    isCLI && !hasOtherContent && working?.isBlocked == false ? working : nil
  }

  /// More complex footers include interactive requests, startup, failures or CLI styling.
  var usesNativeWorkingLine: Bool {
    !hasOtherContent && (working == nil || (!isCLI && working?.isBlocked == false))
  }
}
