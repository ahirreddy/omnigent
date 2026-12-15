@testable import OmnigentUIComponents

extension TranscriptScrollState {
  /// The user sent a message: the transcript follows its newest row again, wherever they were
  /// reading, until they scroll away from it.
  /// - Returns: Whether to scroll there now. A hidden tab's follower is put there as it shows.
  func userSent() -> Bool {
    follow.jumpToLatest()
    return !isHidden
  }
}
