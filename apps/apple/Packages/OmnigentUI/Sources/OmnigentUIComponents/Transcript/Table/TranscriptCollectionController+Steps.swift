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
      frameLatestTurn()
      checkOlderHistory()
      return true
    }

    /// Moves to the previous or next user message from the rows on screen, as the Mac's list
    /// does; with none above, older history loads, and with none below, the newest row shows.
    func step(_ direction: TranscriptNavigation.Direction) {
      cancelSeekingTop()
      let users = Set(model.rows.filter(\.isUserMessage).map(\.id))
      let target = TranscriptNavigation.target(
        direction, order: model.ids, userMessages: users, visible: Set(visibleRowIDs))
      guard let target else {
        if direction == .previous { requestOlder() } else { jumpToLatest() }
        return
      }
      show(target, at: .top)
    }
  }

  /// The previous and next message buttons over the iPhone and iPad transcript, as the web's
  /// `UserMessageNav` floats them in the corner opposite the jump pill; a hardware keyboard's
  /// Option-Command arrows run them too.
  struct TranscriptMessageStepper: View {
    let isShown: Bool
    let previous: () -> Void
    let next: () -> Void

    var body: some View {
      if isShown {
        VStack(spacing: Theme.Spacing.small) {
          button("chevron.up", "Previous user message", previous)
            .keyboardShortcut(AppShortcuts.previousMessage)
          button("chevron.down", "Next user message", next)
            .keyboardShortcut(AppShortcuts.nextMessage)
        }
        .padding(Theme.Spacing.medium)
        .accessibilityIdentifier("transcript-message-stepper")
      }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void)
      -> some View
    {
      Button(action: action) {
        Image(systemName: symbol)
          .font(.body.weight(.semibold))
          .frame(width: Theme.Control.target, height: Theme.Control.target)
          .accessibilityLabel(label)
      }
      .buttonStyle(.glass)
      .buttonBorderShape(.circle)
    }
  }
#endif
