#if os(iOS)
  import SwiftUI
  import UIKit

  extension TranscriptCollectionController {
    /// A tap on the status bar scrolls to the top: the reader asked for earlier rows.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
      follow.readEarlier()
      return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
      checkOlderHistory()
    }

    func cancelSeekingTop() {
      guard position.seeksTop else { return }
      position.endSeekingTop()
      releaseRows()
    }

    func moveToTop() {
      if let first = model.rows.first { show(first.id, at: .top) }
    }

    /// Frames a session's latest turn once its rows are there and the viewport has its size.
    /// - Returns: Whether it framed now.
    func frameIfReady() -> Bool {
      guard needsFraming, hasRows, state?.isHydrating == false, model.width > 0,
        collectionView.bounds.height > 0, offsets.count == model.rows.count
      else { return false }
      needsFraming = false
      frameOpening()
      checkOlderHistory()
      return true
    }

    /// Moves to the previous or next user message from the rows on screen, as the Mac's list
    /// does; with none above, older history loads, and with none below, the newest row shows.
    func step(_ direction: TranscriptNavigation.Direction) {
      cancelSeekingTop()
      let target = model.rows.userMessage(direction, from: visibleRange)
      guard let target else {
        if direction == .previous { requestOlder() } else { jumpToLatest() }
        return
      }
      show(target, at: .top)
    }
  }

#endif
