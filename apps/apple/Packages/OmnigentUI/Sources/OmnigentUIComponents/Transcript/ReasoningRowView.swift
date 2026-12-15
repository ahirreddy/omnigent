import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a reasoning row shows, in both transcript styles.
nonisolated enum ReasoningText {
  /// The thought's text, when it has any to show.
  static func text(_ activity: Activity) -> String? {
    guard let text = activity.detail("summary"),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }

  /// The first prose line a settled thought previews, which the core puts in its summary;
  /// `nil` while it streams or when no line has prose.
  static func preview(_ activity: Activity, isStreaming: Bool) -> String? {
    guard !isStreaming, text(activity) != nil, !activity.summary.isEmpty else { return nil }
    return activity.summary
  }
}

/// Reasoning opens while it streams and folds when it settles, unless the reader chose. A
/// settled thought previews its first line ("Thinking: …"), else the header names how long it
/// thought when this view saw it stream; one with nothing to show does not open. As the web's.
struct ReasoningRowView {
  let row: Row
  let activity: Activity
  // No choice follows the stream: open while streaming. A new stream clears the reader's choice.
  static func title(isStreaming: Bool, duration: TimeInterval?) -> String {
    if isStreaming { return "Thinking\u{2026}" }
    guard let duration else { return "Thought for a few seconds" }
    return "Thought for \(duration.formatted(.number.precision(.fractionLength(1)))) seconds"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    TranscriptInlineStep(.thought(row), in: context)
  }
}
