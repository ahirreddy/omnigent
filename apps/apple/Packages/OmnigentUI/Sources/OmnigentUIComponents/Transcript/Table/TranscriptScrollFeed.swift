import CoreGraphics

/// The list controller publishes scroll changes to the jump button and selection popup.
@MainActor
final class TranscriptScrollFeed {
  /// Where the viewport's top is, in points below the rows' top, after any move.
  var offsetChanged: (CGFloat) -> Void = { _ in }
  /// Whether the reader is scrolling.
  var scrollPhaseChanged: (Bool) -> Void = { _ in }
  /// The rows moved under the selection popup.
  var selectionMoved: () -> Void = {}

  /// The viewport moved to `offset`.
  func moved(to offset: CGFloat) {
    offsetChanged(offset)
    selectionMoved()
  }

  /// The reader started or stopped scrolling.
  func phaseChanged(_ isScrolling: Bool) {
    scrollPhaseChanged(isScrolling)
  }
}
