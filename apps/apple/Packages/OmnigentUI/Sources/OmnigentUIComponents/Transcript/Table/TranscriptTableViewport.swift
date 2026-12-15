import CoreGraphics
import Foundation
import Observation
import OmnigentPlatform

/// Tracks the visible part of the final row so ``InlineDecisionVisibility`` can tell which
/// inline request cards are on screen.
@MainActor
@Observable
final class TranscriptTableViewport {
  /// The coordinate space of a table cell, whose origin is its row's top.
  nonisolated static let cellSpace = "transcript-table-cell"

  /// The part of the viewport the bars leave the rows, in the last row's coordinates; `nil`
  /// before the table has laid it out.
  private(set) var footer: CGRect?

  /// Records the viewport over the last row; a move of under half a point changes nothing.
  func setFooter(_ rect: CGRect?) {
    guard let rect else {
      if footer != nil { footer = nil }
      return
    }
    if let footer, abs(footer.minY - rect.minY) < 0.5, abs(footer.height - rect.height) < 0.5,
      abs(footer.width - rect.width) < 0.5
    {
      return
    }
    footer = rect
  }
}

extension NativeViewContext {
  /// The table transcript's viewport over its rows; `nil` in the stack, whose cards read their
  /// scroll view's bounds.
  var transcriptTableViewport: TranscriptTableViewport? {
    get { self[TranscriptTableViewportOption.self] }
    set { self[TranscriptTableViewportOption.self] = newValue }
  }

  private enum TranscriptTableViewportOption: NativeContextKey {
    static let defaultValue: TranscriptTableViewport? = nil
  }
}
