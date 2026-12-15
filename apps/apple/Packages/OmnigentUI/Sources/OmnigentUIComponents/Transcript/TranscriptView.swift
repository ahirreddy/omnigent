public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A conversation backed by the AppKit table or UIKit collection view.
@MainActor public struct TranscriptView {
  private let state: ConversationViewState
  private let liveRows: LiveTranscriptRows?
  private let actions: ConversationActions
  private let scrollToLatestRequest: Int

  /// Creates the transcript.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - actions: Host actions.
  ///   - scrollToLatestRequest: Increment to scroll to the newest row (for example from a menu
  ///     command).
  public init(
    state: ConversationViewState, actions: ConversationActions = ConversationActions(),
    scrollToLatestRequest: Int = 0
  ) {
    self.init(
      state: state, liveRows: nil, actions: actions, scrollToLatestRequest: scrollToLatestRequest)
  }

  /// Creates the transcript.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - liveRows: Reads the rows inside the row list, so a row change re-renders only the list;
  ///     `nil` uses `state.rows`.
  ///   - actions: Host actions.
  ///   - scrollToLatestRequest: Increment to scroll to the newest row.
  init(
    state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
    scrollToLatestRequest: Int
  ) {
    self.state = state
    self.liveRows = liveRows
    self.actions = actions
    self.scrollToLatestRequest = scrollToLatestRequest
  }

  /// Creates the native scrolling surface and its row controller.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TableTranscriptView(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates a mounted transcript without replacing its scroll view.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? TableTranscriptView else { return }
    view.show(
      state: state, liveRows: liveRows, actions: actions,
      scrollToLatestRequest: scrollToLatestRequest, in: context)
  }
}
