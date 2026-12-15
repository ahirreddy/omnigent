import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
#endif

/// The one-line task preview over the chat.
@Suite("The chat's task preview")
struct ChatTasksPreviewTests {
  @Test("It reads the count and the line, and marks a task waiting for the user")
  func preview() {
    let waiting = ChatTasksPreviewState(
      finished: 3, total: 7, text: "Waiting for you: Pick a region", planName: "Launch")
    #expect(waiting.isWaiting)
    #expect(
      waiting.accessibilityLabel
        == "Tasks for Launch, 3 of 7 finished: Waiting for you: Pick a region")
    let running = ChatTasksPreviewState(
      finished: 0, total: 2, text: "Profiling the request", planName: nil)
    #expect(!running.isWaiting)
    #expect(running.accessibilityLabel == "Tasks, 0 of 2 finished: Profiling the request")
  }

  #if os(macOS)
    @MainActor
    @Test("The task title and count fit before the flexible detail")
    func titleAndCountFit() throws {
      let state = ChatTasksPreviewState(finished: 10, total: 10, text: "All done", planName: nil)
      let bar = ChatTasksPreviewBar(read: { state }, open: {})
      let shown = OffscreenWindow(bar.makeView(in: NativeViewContext()), width: 605, height: 50)
      defer { shown.close() }

      let labels = shown.allViews.compactMap { $0 as? NSTextField }
      for text in ["Tasks", "10/10", "All done"] {
        let label = try #require(labels.first { $0.stringValue == text })
        let cell = try #require(label.cell)
        #expect(cell.expansionFrame(withFrame: label.bounds, in: label).isEmpty)
        #expect(label.frame.height == ceil(label.intrinsicContentSize.height))
      }
    }
  #endif
}
