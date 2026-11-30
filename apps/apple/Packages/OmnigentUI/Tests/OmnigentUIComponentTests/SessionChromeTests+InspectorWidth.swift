#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SessionChromeTests {
    @Test(
      "Opening and closing the inspector gives the focused conversation one new width",
      arguments: [false, true])
    func inspectorChangesWidthOnce(reduceMotion: Bool) async throws {
      let model = ChromeModel()
      model.inspectorTab = .changes
      let screen = try await window(model, reduceMotion: reduceMotion)
      defer { screen.close() }
      let transcript = screen.allViews.compactMap { $0 as? NSTableView }.first {
        $0.delegate is TranscriptTableController
      }
      let table = try #require(transcript)
      let editable = screen.allViews.compactMap { $0 as? NSTextView }.first(where: \.isEditable)
      let editor = try #require(editable)
      #expect(screen.window.makeFirstResponder(editor))
      let initial = table.bounds.width
      table.postsFrameChangedNotifications = true
      var widths = Set<Int>()
      let observer = NotificationCenter.default.addObserver(
        forName: NSView.frameDidChangeNotification, object: table, queue: nil
      ) { _ in
        MainActor.assumeIsolated { _ = widths.insert(Int(table.bounds.width.rounded())) }
      }
      defer { NotificationCenter.default.removeObserver(observer) }
      for show in [true, false] {
        widths.removeAll()
        model.showsInspector = show
        #expect(
          await screen.waitUntil {
            show ? table.bounds.width <= initial - 260 : abs(table.bounds.width - initial) < 1
          })
        #expect(widths == [Int(table.bounds.width.rounded())])
        if show {
          let frame = try #require(panel(screen))
          #expect(frame.maxX == screen.host.bounds.maxX)
        }
        #expect(model.inspectorTab == .changes)
        #expect(model.shownID == "chat")
        #expect(screen.window.firstResponder === editor)
      }
    }
  }
#endif
