#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import SwiftUI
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

    private struct EvictedChat: View {
      let mount: ViewportMount
      let conversation: LiveConversation
      let place: TranscriptReadingPlace
      let focus: TranscriptFocus

      var body: some View {
        if mount.shown {
          TableTranscriptHost(conversation: conversation, actions: ConversationActions())
            .environment(\.isTabContentHidden, mount.hidden)
            .environment(\.transcriptReadingPlace, place)
            .environment(\.transcriptFocus, focus)
        } else {
          Color.clear
        }
      }
    }

    @Test(
      "A returning chat opens at its reading row, live end, or requested link",
      arguments: ReturningDestination.allCases)
    func reopenViewport(_ destination: ReturningDestination) async throws {
      let mount = ViewportMount()
      let place = TranscriptReadingPlace()
      let focus = TranscriptFocus()
      let conversation = session(turns: 32)
      let window = transcriptScreen(
        EvictedChat(mount: mount, conversation: conversation, place: place, focus: focus),
        width: Self.width, height: Self.height)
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
