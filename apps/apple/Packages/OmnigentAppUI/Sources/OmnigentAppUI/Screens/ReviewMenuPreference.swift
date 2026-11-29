import OmnigentUIComponents
import SwiftUI

extension EnvironmentValues {
  @Entry var reviewTabID: String?
}

/// The selected tab can present its review sheet or its destructive confirmation.
struct ReviewMenuCommand: Equatable, Sendable {
  let owner: ObjectIdentifier
  let reviewID: String
  let count: UInt32
  let canFinish: Bool
  let canDiscard: Bool
  let show: @MainActor @Sendable () -> Void
  let discard: @MainActor @Sendable () -> Void

  func perform(_ target: PaletteTarget) {
    if target == .finishReview, canFinish { show() }
    if target == .discardReview, canDiscard { discard() }
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.owner == rhs.owner && lhs.reviewID == rhs.reviewID && lhs.count == rhs.count
      && lhs.canFinish == rhs.canFinish
      && lhs.canDiscard == rhs.canDiscard
  }
}

struct ReviewMenuPreference: PreferenceKey {
  static var defaultValue: [String: ReviewMenuCommand] { [:] }
  static func reduce(
    value: inout [String: ReviewMenuCommand], nextValue: () -> [String: ReviewMenuCommand]
  ) {
    value.merge(nextValue(), uniquingKeysWith: { _, current in current })
  }
}
