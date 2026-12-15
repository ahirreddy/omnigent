#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Quoting across transcript messages", .serialized)
  @MainActor
  struct TranscriptCrossSelectionTests {
    @Test(
      "Dragging across two messages copies and quotes the displayed text in reading order",
      arguments: [430, 900])
    func crossMessages(width: Int) async throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add("reply " + $0) }
      actions.askInSideChat = { log.add("ask " + $0) }
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("first", "Before α here"),
            TranscriptFixture.answer("last", "After Ω tail"),
          ]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        },
        width: CGFloat(width), height: 550)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let first = try editor(containing: "Before", in: screen)
      let last = try editor(containing: "After", in: screen)
      let start = try point(at: 7, in: first)
      let end = try point(at: 7, in: last)
      let reverse = width == 430
      try drag(from: reverse ? end : start, to: reverse ? start : end, in: screen.window)
      try await letTasksRun(screen)
      let origin = reverse ? last : first
      let expected = "α here\nAfter Ω"
      let pasteboard = SystemSideEffects.pasteboard
      #expect(screen.window.firstResponder === origin)
      #expect(origin.tryToPerform(#selector(NSText.copy(_:)), with: nil))
      #expect(pasteboard.string(forType: .string) == expected)
      #expect(try screen.shows("Reply"))
      let reply = try #require(screen.visibleTranscriptButton("selection-reply"))
      let ask = try #require(screen.visibleTranscriptButton("selection-side-chat"))
      let popup = try #require(unsafe reply.superview)
      #expect(unsafe popup === ask.superview)
      let frame = screen.host.convert(popup.bounds, from: popup)
      let quoteBounds = try #require(origin.dragSelection?.rect)
      let anchor = screen.host.convert(quoteBounds, from: nil)
      #expect(
        abs(frame.maxY - anchor.minY) <= Theme.Spacing.small + 1
          || abs(frame.minY - anchor.maxY) <= Theme.Spacing.small + 1)
      #expect(reply.frame.midX < ask.frame.midX)
      try screen.click(reverse ? ask : reply)
      try await letTasksRun(screen)
      #expect(log.entries == [(reverse ? "ask " : "reply ") + expected])
      #expect(first.selectedRange().length == 0)
      #expect(last.selectedRange().length == 0)
    }

    @Test("Quoting over a folded prompt and a wide table uses the preview and readable cells")
    func displayedBlocks() async throws {
      let table =
        "| Label | Description |\n|---|---|\n| Item | " + String(repeating: "wide", count: 35)
        + " |"
      let folded = Row(
        id: "folded", role: .user, text: "Shown preview\nPrivate folded text",
        originSessionId: "peer")
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("start", "Header first"), folded,
            TranscriptFixture.answer("body", table + "\n\nLast phrase"),
          ]))
      var actions = ConversationActions()
      actions.replyWithSelection = { _ in }
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        },
        width: 440, height: 700)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      driver.move(to: 0)
      try await letTasksRun(screen)
      let first = try editor(containing: "Header", in: screen)
      let last = try editor(containing: "Last phrase", in: screen)
      let grid = try #require(screen.allViews.compactMap { $0 as? TranscriptTableGridView }.first)
      let originalSubviews = grid.subviews
      try drag(from: point(at: 7, in: first), to: point(at: 4, in: last), in: screen.window)
      try await letTasksRun(screen)
      let copied = try #require(first.dragSelection?.text)
      #expect(
        copied == "first\nShown preview\nLabel\tDescription\nItem\t"
          + String(repeating: "wide", count: 35) + "\nLast")
      let highlight = try #require(grid.subviews.first { !originalSubviews.contains($0) })
      #expect(highlight.frame == grid.bounds && highlight.hitTest(.zero) == nil)
      first.dragSelection?.clear()
      #expect(unsafe highlight.superview == nil)
    }

    @Test("Dragging out of one transcript into another never quotes its text")
    func separatePanes() async throws {
      var actions = ConversationActions()
      actions.replyWithSelection = { _ in }
      let screen = transcriptScreen(
        { context in
          let panes = NativeStack(.horizontal, alignment: .fill)
          for text in ["First pane here", "Second pane there"] {
            let state = ConversationViewState(
              header: TranscriptFixture.header, rows: [TranscriptFixture.answer("row", text)])
            let pane = TranscriptView(state: state, actions: actions, scrollToLatestRequest: 0)
            panes.append(pane.makeView(in: context), share: 1)
          }
          return panes
        }, width: 700, height: 260)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let first = try editor(containing: "First", in: screen)
      let other = try editor(containing: "Second", in: screen)
      try drag(from: point(at: 3, in: first), to: point(at: 5, in: other), in: screen.window)
      #expect(first.dragSelection == nil)
      #expect(other.selectedRange().length == 0)
    }

    private func editor(containing word: String, in screen: OffscreenWindow<NSView>) throws
      -> MessageTextKitView
    {
      if let content = MessageTextFixture.contentViews(in: screen).first(where: {
        $0.textView.string.contains(word)
      }) {
        return content.textView
      }
      let raster = try #require(
        screen.allViews.compactMap { $0 as? MessageTextRasterView }
          .first { $0.document.text.string.contains(word) })
      return raster.activate().textView
    }

    func point(at offset: Int, in editor: MessageTextKitView) throws -> CGPoint {
      let segment = try #require(
        SelectionWatcher.WatcherView.containerBounds(
          of: NSRange(location: offset, length: 1), in: editor))
      let inset = editor.textContainerOrigin
      return editor.convert(
        CGPoint(x: segment.minX + inset.x + 0.1, y: segment.midY + inset.y), to: nil)
    }

    private func drag(from start: CGPoint, to end: CGPoint, in window: NSWindow) throws {
      func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      }
      let down = try event(.leftMouseDown, at: start)
      let dragged = try event(.leftMouseDragged, at: end)
      let released = try event(.leftMouseUp, at: end)
      window.makeKey()
      NSApp.postEvent(released, atStart: true)
      NSApp.postEvent(dragged, atStart: true)
      window.sendEvent(down)
    }
  }
#endif
