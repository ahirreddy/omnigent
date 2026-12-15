#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCrossSelectionTests {
    @Test(
      "A held edge drag copies the partial endpoints and each intervening message",
      arguments: [false, true])
    func scrollToQuote(down: Bool) async throws {
      let messages = (0..<45).map { "Message \($0), drag this example text" }
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header,
          rows: messages.enumerated().map { TranscriptFixture.answer("a\($0.offset)", $0.element) })
      )
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add($0) }
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        },
        width: down ? 900 : 430, height: 310)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      let scroll = try #require(driver.scrollView)
      screen.liveScroll(scroll, began: true)
      driver.move(to: driver.maximumOffset / 2)
      screen.liveScroll(scroll, began: false)
      try await letTasksRun(screen)
      let gesture = ScrollQuoteGesture(screen: screen, clip: scroll.contentView, down: down)
      let first = try #require(gesture.centerEditor())
      let start = try #require(messages.firstIndex(of: first.string))
      let before = driver.offset
      try gesture.run(from: point(at: 4, in: first))
      try await letTasksRun(screen)
      let end = try #require(messages.firstIndex(of: gesture.finalText))
      let distance = down ? driver.offset - before : before - driver.offset
      try #require(distance > scroll.contentView.bounds.height)
      try #require(down ? end > start + 1 : start > end + 1)
      #expect(gesture.highlightedMultipleRows)
      let low = min(start, end)
      let high = max(start, end)
      let expected =
        ([String(messages[low].dropFirst(down ? 4 : 7))]
        + messages[(low + 1)..<high]
        + [String(messages[high].prefix(down ? 7 : 4))]).joined(separator: "\n")
      let selected = try #require(screen.window.firstResponder as? MessageTextKitView)
      #expect(selected.string == messages[end])
      #expect(selected.tryToPerform(#selector(NSText.copy(_:)), with: nil))
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == expected)
      #expect(try screen.shows("Reply"))
      try clickReply(for: selected, in: screen)
      try await letTasksRun(screen)
      #expect(log.entries == [expected.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    @Test("Visited rows with the same IDs in another session cannot contribute to a quote")
    func changingSessionsCancelsTheDrag() async throws {
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.answer("a", "Original row"),
            TranscriptFixture.answer("b", "Last row"),
          ]))
      var actions = ConversationActions()
      actions.replyWithSelection = { _ in }
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        },
        width: 450, height: 360)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      let controller = try #require(driver.tableController)
      let clip = try #require(driver.scrollView?.contentView)
      let gesture = ScrollQuoteGesture(screen: screen, clip: clip, down: false)
      let editor = try #require(gesture.centerEditor())
      let point = try point(at: 3, in: editor)
      let history = try #require(
        TranscriptQuoteHistory(controller: controller, origin: editor, anchor: 3))
      history.rememberViewport()
      #expect(!history.needsVisibleOwner)
      conversation.state.header = SessionHeader(id: "another-session", title: "Another session")
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(controller.sessionID == "another-session")
      #expect(history.needsVisibleOwner)
      #expect(history.visibleEnd(at: point) == nil)
    }

    private func clickReply(for editor: MessageTextKitView, in screen: OffscreenWindow<NSView>)
      throws
    {
      let bounds = try #require(editor.dragSelection?.rect)
      let anchor = screen.host.convert(bounds, from: nil).intersection(screen.host.bounds)
      let reply = try #require(screen.visibleTranscriptButton("selection-reply"))
      let popup = try #require(unsafe reply.superview)
      let frame = screen.host.convert(popup.bounds, from: popup)
      #expect(
        abs(frame.maxY - anchor.minY) <= Theme.Spacing.small + 1
          || abs(frame.minY - anchor.maxY) <= Theme.Spacing.small + 1)
      try screen.click(reply)
    }
  }

  @MainActor
  private final class ScrollQuoteGesture {
    let screen: OffscreenWindow<NSView>
    let clip: NSClipView
    let down: Bool
    var ticks = 0
    var finalText = ""
    var highlightedMultipleRows = false

    init(screen: OffscreenWindow<NSView>, clip: NSClipView, down: Bool) {
      self.screen = screen
      self.clip = clip
      self.down = down
    }

    func centerEditor() -> MessageTextKitView? {
      let viewport = clip.convert(clip.bounds, to: nil)
      let choices = screen.allViews.compactMap { $0 as? MessageTextRasterView }
        .filter { viewport.contains($0.convert(CGPoint(x: 10, y: 8), to: nil)) }
      return choices.min {
        abs($0.convert($0.bounds, to: nil).midY - viewport.midY)
          < abs($1.convert($1.bounds, to: nil).midY - viewport.midY)
      }?.activate().textView
    }

    func run(from start: CGPoint) throws {
      let viewport = clip.convert(clip.bounds, to: nil)
      let edge = CGPoint(
        x: start.x + 30, y: down ? viewport.minY - viewport.height * 2 : viewport.maxY + 65)
      let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.advance(at: edge) }
      }
      RunLoop.main.add(timer, forMode: .eventTracking)
      defer { timer.invalidate() }
      screen.window.makeKey()
      NSApp.postEvent(event(.leftMouseDragged, at: edge), atStart: true)
      screen.window.sendEvent(event(.leftMouseDown, at: start))
    }

    private func advance(at edge: CGPoint) {
      ticks += 1
      let editors = MessageTextFixture.contentViews(in: screen).map(\.textView)
      if editors.filter({ $0.selectedRange().length > 0 }).count > 1 {
        highlightedMultipleRows = true
      }
      guard ticks >= 50 else {
        NSApp.postEvent(event(.leftMouseDragged, at: edge), atStart: true)
        return
      }
      var point = edge
      if let last = centerEditor(),
        let end = try? TranscriptCrossSelectionTests().point(at: 7, in: last)
      {
        point = end
        finalText = last.string
      }
      NSApp.postEvent(event(.leftMouseUp, at: point), atStart: true)
    }

    private func event(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
      else { preconditionFailure("Valid mouse event required") }
      return event
    }
  }
#endif
