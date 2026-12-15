#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableScrollingTests {
    enum ReturningDestination: CaseIterable {
      case history, end, linked, linkedWhileKept
    }

    @Observable final class ViewportMount {
      var shown = true
      var hidden = false
    }

    private final class EvictedChat: NativeSlot {
      private let watch = NativeObservation()

      func show(
        _ conversation: LiveConversation, mount: ViewportMount, in context: NativeViewContext
      ) {
        let input = TableTranscriptHost(conversation: conversation, actions: ConversationActions())
        watch.start {
          (mount.shown, mount.hidden)
        } deliver: { [weak self] visibility in
          guard let self else { return }
          if !visibility.0 {
            content = nil
            return
          }
          let values = context.setting(\.isTabContentHidden, visibility.1)
          if let content {
            input.update(content, in: values)
          } else {
            content = input.makeView(in: values)
          }
          isHidden = visibility.1
        }
      }
    }

    private func mountedChat(
      _ conversation: LiveConversation, mount: ViewportMount, focus: TranscriptFocus
    ) -> OffscreenWindow<NSView> {
      let place = TranscriptReadingPlace()
      return transcriptScreen(
        { context in
          let chat = EvictedChat(frame: .zero)
          chat.show(
            conversation, mount: mount,
            in:
              context
              .setting(\.transcriptReadingPlace, place).setting(\.transcriptFocus, focus))
          return chat
        },
        width: Self.width, height: Self.height)
    }

    @Test(
      "A returning chat opens at its reading row, live end, or requested link",
      arguments: ReturningDestination.allCases)
    func reopenViewport(_ destination: ReturningDestination) async throws {
      let mount = ViewportMount()
      let focus = TranscriptFocus()
      let conversation = session(turns: 32)
      let window = mountedChat(conversation, mount: mount, focus: focus)
      defer { window.close() }
      try await letOpeningEnd(window)
      let original = try tableController(of: window)
      if destination != .end {
        original.show("u20", at: .top)
        original.move(to: original.clipView.bounds.minY + 10)
      }
      let reading = try #require(original.readingAnchor())
      mount.hidden = true
      if destination != .linkedWhileKept { mount.shown = false }
      try await letTasksRun(window)
      if destination == .linked || destination == .linkedWhileKept {
        focus.focus("u30", in: conversation.state.header.id)
      }
      mount.hidden = false
      mount.shown = true
      // Sample the first laid-out viewport, before the delayed link highlight can move it.
      await Task.yield()
      window.settle(0.01)
      let reopened = try tableController(of: window)
      #expect(!reopened.needsFraming)
      #expect((reopened === original) == (destination == .linkedWhileKept))
      switch destination {
      case .history:
        #expect(isReading(reading, reopened))
        #expect(!reopened.follow.follows)
      case .end:
        #expect(reopened.isNearBottom && reopened.follow.follows)
      case .linked, .linkedWhileKept:
        let index = try #require(reopened.model.index(of: "u30"))
        let target = reopened.tableView.rect(ofRow: index).midY
        #expect(
          abs(
            target
              - (reopened.clipView.bounds.minY + reopened.insets.top + reopened.visibleHeight / 2))
            < 2)
      }
    }
  }
#endif
