import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The last viewport of one conversation tab in this window.
@MainActor
public final class TranscriptReadingPlace {
  /// Creates a tab with no saved position.
  public init() {}

  fileprivate enum Position {
    case end
    case earlier(row: String, into: CGFloat, scrollOffset: CGFloat)
  }

  fileprivate var saved: (session: String, position: Position)?
}

extension NativeViewContext {
  /// The tab owns its reading position while its transcript is unmounted.
  public var transcriptReadingPlace: TranscriptReadingPlace? {
    get { self[TranscriptReadingPlaceOption.self] }
    set { self[TranscriptReadingPlaceOption.self] = newValue }
  }

  private enum TranscriptReadingPlaceOption: NativeContextKey {
    static let defaultValue: TranscriptReadingPlace? = nil
  }
}

#if os(macOS) || os(iOS)
  extension TranscriptListController {
    func saveReadingPlace() {
      guard let readingPlace, let sessionID, isShown, hasRows, !needsFraming,
        state?.isHydrating == false, visibleHeight > 0
      else { return }
      if follow.follows && isNearBottom {
        readingPlace.saved = (sessionID, .end)
      } else if let anchor = readingAnchor() {
        #if os(macOS)
          let offset = clipView.bounds.minY
        #else
          let offset = collectionView.contentOffset.y
        #endif
        readingPlace.saved = (
          sessionID, .earlier(row: anchor.id, into: anchor.offset, scrollOffset: offset)
        )
      }
    }

    /// Picks the initial viewport after hydration, before layout presents the incoming rows.
    func frameOpening() {
      if frameLinkedMessage() { return }
      guard let saved = readingPlace?.saved, saved.session == sessionID else {
        frameLatestTurn()
        return
      }
      switch saved.position {
      case .end:
        follow.jumpToLatest()
        pinBottom()
      case .earlier(let id, let into, let offset):
        if let index = model.index(of: id) {
          placeOpeningRow(index, id: id, offset: into)
        } else {
          follow.readEarlier()
          move(to: offset)
        }
      }
    }

    /// A link into a hidden or rebuilt tab lands before its delayed highlight.
    @discardableResult
    func frameLinkedMessage() -> Bool {
      guard let message = linkedMessageID(), state?.isHydrating == false, visibleHeight > 0,
        let id = locateMessage(message), let index = model.index(of: id)
      else { return false }
      #if os(iOS)
        guard offsets.count == model.rows.count else { return false }
      #endif
      placeOpeningRow(index, id: id, offset: nil)
      return true
    }

    /// Opens at an offset into the row, or centers it for a message link.
    private func placeOpeningRow(_ index: Int, id: String, offset: CGFloat?) {
      follow.readEarlier()
      #if os(macOS)
        measureAround(id)
        // Realizing the incoming cells can move AppKit's clip during the first scroll.
        for _ in 0..<2 {
          let rect = tableView.rect(ofRow: index)
          let top = offset.map { rect.minY + $0 } ?? (rect.midY - visibleHeight / 2)
          let target = min(max(top - insets.top, minimumOffset), maximumOffset)
          guard abs(clipView.bounds.minY - target) >= 0.5 else { break }
          move(to: target)
        }
      #else
        if let offset {
          restore(ReadingAnchor(id: id, offset: offset, fraction: 0))
        } else {
          show(id, at: .center)
        }
      #endif
    }
  }
#endif
