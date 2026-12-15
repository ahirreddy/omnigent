import CoreGraphics
import OmnigentPlatform

@testable import OmnigentUIComponents

@MainActor
struct TurnRailNativeViewport {
  let rail: TurnRail

  func makeView(in context: NativeViewContext = .init()) -> TurnRailSurface {
    let view = TurnRailSurface(frame: .zero)
    view.show(rail, environment: context)
    return view
  }
}

#if os(macOS)
  extension ReferenceTranscript {
    func showNavigation() {
      guard let state else { return }
      let rail = TurnRail(
        model: turns,
        jump: { [weak self] id in
          self?.context.transcriptFocus?.flash(id)
          self?.read(id)
        },
        preview: { [weak self] id in
          guard let self else { return "" }
          return TurnRailModel.responsePreview(after: id, in: layoutMemo.entries(for: state))
        },
        loadOlder: { [weak self] in self?.loadOlder() })
      MacTranscriptNavigation(
        rail: rail, model: pill, feed: feed, keys: keys,
        step: { [weak self] in self?.step($0) },
        hasMoreHistory: state.hasMoreHistory && actions.loadOlder != nil,
        isLoading: state.isLoadingHistory,
        first: { [weak self] in self?.jumpToTop() },
        latest: { [weak self] in self?.jumpToLatest() }, tracker: tracker
      ).apply(navigation, in: context)
    }

    private func step(_ direction: TranscriptNavigation.Direction) {
      guard let state else { return }
      let entries = layoutMemo.entries(for: state)
      let top = entries.firstIndex { position.visible.contains($0.id) }
      guard
        let target = TranscriptNavigation.target(
          direction, in: entries, from: top, isUserMessage: \.isUserMessage)
      else {
        if direction == .previous { loadOlder() } else { jumpToLatest() }
        return
      }
      read(target.id)
    }

    func read(_ id: String, anchor: CGFloat = 0) {
      scroll.follow.readEarlier()
      scroll.jumped(to: id)
      show(id, anchor: anchor)
    }

    func jumpToLatest() {
      scroll.follow.jumpToLatest()
      scroll.jumped(to: StackReferenceView.bottomID)
      show(StackReferenceView.bottomID)
    }
  }
#endif
