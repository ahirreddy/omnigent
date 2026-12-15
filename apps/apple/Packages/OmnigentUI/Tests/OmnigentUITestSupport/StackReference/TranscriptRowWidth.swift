import Foundation
import Observation

@testable import OmnigentUIComponents

/// The width the transcript's rows are laid out at. Lazy rows that change width below the
/// conversation's start are built one by one, from the row that was in view to whatever lies
/// at the old offset once the rows above are estimated again: hundreds in a long conversation.
/// Held, they take a new width while the scroll view is at its top, where no row lies above,
/// and the reader is put back within the same layout pass (``Passage``).
@MainActor
@Observable
final class TranscriptRowWidth {
  /// The scroll view's trip to the top for the rows' new width, and where the reader was.
  struct Passage: Equatable {
    /// The row to put back at the viewport's middle; `nil` for a reader at the end.
    var anchor: TranscriptReadingAnchor?
    /// The row the reader jumped to on the way, whose top the passage ends at instead.
    private(set) var jump: String?
    /// The rows have the new width; before that the scroll view is on its way to the top.
    var hasWidth = false
    /// Scrolls to the top left for one the scroll view did not follow.
    var topScrollsLeft = 2

    /// The reader jumped to `target` on the way. A jump to `end` ends as a follower's passage.
    mutating func jump(to target: String, end: String) {
      anchor = nil
      jump = target == end ? nil : target
    }

    /// Whether the scroll view, short of the top, is sent there again.
    mutating func takesTopScroll() -> Bool {
      guard !hasWidth, topScrollsLeft > 0 else { return false }
      topScrollsLeft -= 1
      return true
    }
  }

  /// The rows' width; `nil` before the viewport's first report, when they take what they get.
  private(set) var held: CGFloat?
  /// The viewport's latest width.
  @ObservationIgnored private(set) var offered: CGFloat?
  @ObservationIgnored var passage: Passage?

  /// The rows are at another width than the viewport's.
  var isBehind: Bool { held != offered }

  /// The viewport reports its width.
  /// - Returns: Whether the rows are now at another width.
  func offer(_ width: CGFloat) -> Bool {
    offered = width
    if held == nil { held = width }
    return isBehind
  }

  /// Gives the rows the viewport's width.
  func catchUp() {
    if isBehind { held = offered }
  }
}

enum ScrollEdgeWatch {
  static let reach = Theme.Spacing.extraLarge + 2
}
