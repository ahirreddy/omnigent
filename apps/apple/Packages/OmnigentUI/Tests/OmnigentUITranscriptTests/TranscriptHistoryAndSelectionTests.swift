#if os(macOS)
  import enum OmnigentCoreFFI.RowRole
  import struct OmnigentCoreFFI.SessionHeader
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow where Content == NSView {
    func revealJumpToTop() async throws {
      let controls = try #require(
        allViews.compactMap { $0 as? MacTranscriptNavigation.Buttons }.first)
      try controls.hoveredByPointer(true, at: CGPoint(x: controls.bounds.midX, y: 40))
      await settleTasks(limit: .milliseconds(100))
    }
  }

  @Suite("Transcript history, find and links", .serialized)
  @MainActor
  struct TranscriptHistoryTests {
    static let width: CGFloat = 900
    static let height: CGFloat = 500
    let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    var pagingActions: ConversationActions {
      var actions = ConversationActions()
      let log = self.log
      actions.loadOlder = { log.add("older") }
      return actions
    }

    func screen(
      _ conversation: LiveConversation, rows: LiveRowsSource? = nil,
      actions: ConversationActions = ConversationActions(), focus: TranscriptFocus? = nil
    ) async throws -> (OffscreenWindow<NSView>, TranscriptScrollDriver) {
      let window = transcriptScreen(
        { context in
          LiveTranscriptHost(conversation: conversation, actions: actions, rows: rows?.reader)
            .makeView(in: context.setting(\.transcriptFocus, focus))
        },
        width: Self.width, height: Self.height)
      try await letTasksRun(window, milliseconds: 200)
      return (window, TranscriptScrollDriver(screen: window))
    }

    func session(turns: Int = 6, hasMore: Bool = false) -> LiveConversation {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(turns, startingAt: 10))
      state.hasMoreHistory = hasMore
      return LiveConversation(state)
    }

    private func loadEarlierButton(on window: OffscreenWindow<NSView>) throws -> CGRect {
      try #require(window.controlFrames.first { $0.width > 28 && $0.width < 400 && $0.minY < 100 })
    }

    @Test("The top of history offers paging, shows loading state, and holds reader position")
    func historyHeaderAndPaging() async throws {
      let conversation = session(hasMore: true)
      let (window, viewport) = try await screen(conversation, actions: pagingActions)
      defer { window.close() }
      viewport.move(to: 0)
      #expect(try window.shows("Load earlier messages"))
      let button = try loadEarlierButton(on: window)
      log.clear()
      try window.click(CGPoint(x: button.midX, y: button.midY))
      #expect(log.entries == ["older"])

      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      #expect(try window.shows("Loading earlier messages\u{2026}"))
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(3), at: 0)
      conversation.state.revision += 1
      conversation.state.isLoadingHistory = false
      conversation.state.hasMoreHistory = false
      #expect(await window.waitUntil { viewport.offset > 200 })
      #expect(try window.shows("Question 10"))
    }

    @Test("Jump to top pages through history until none remains, or stops on an empty page")
    func jumpToTopPagingAndOutcomes() async throws {
      let position = TranscriptReadingPosition()
      position.topBeforePage = "row-9"
      position.seeksTop = true
      #expect(position.pageEnded(sourceTop: "row-5", hasMore: true) == .readNext)
      #expect(position.pageEnded(sourceTop: "row-5", hasMore: false) == .arrive)
      position.endSeekingTop()
      position.seeksTop = true
      #expect(position.pageEnded(sourceTop: "row-9", hasMore: true) == .arrive)

      let conversation = session(hasMore: true)
      let (window, viewport) = try await screen(conversation, actions: pagingActions)
      defer { window.close() }
      viewport.move(to: viewport.offset - 50)
      log.clear()
      try await window.revealJumpToTop()
      try window.click(CGPoint(x: Self.width / 2, y: 22))
      #expect(log.entries == ["older"])

      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(1), at: 0)
      conversation.state.revision += 1
      conversation.state.isLoadingHistory = false
      try await letTasksRun(window)
      #expect(log.entries == ["older", "older"])

      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(1, startingAt: 1), at: 0)
      conversation.state.revision += 1
      conversation.state.hasMoreHistory = false
      conversation.state.isLoadingHistory = false
      #expect(await window.waitUntil { viewport.offset < 30 })
      #expect(log.entries.count == 2)
    }

    @Test("A message link scrolls to its row, waits for empty conversations, and pages for older hits")
    func messageLinksAndPaging() async throws {
      let focus = TranscriptFocus()
      focus.focus("u1", in: TranscriptFixture.header.id)
      let conversation = session(hasMore: true)
      let (window, _) = try await screen(conversation, actions: pagingActions, focus: focus)
      defer { window.close() }
      #expect(await window.waitUntil { log.entries.first == "older" })
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2), at: 0)
      conversation.state.revision += 1
      conversation.state.hasMoreHistory = false
      #expect(await window.waitUntil { focus.flashedRowID == "u1" })
      #expect(focus.messageID(in: TranscriptFixture.header.id) == nil)

      let emptyFocus = TranscriptFocus()
      emptyFocus.focus("u10", in: TranscriptFixture.header.id)
      let empty = LiveConversation(ConversationViewState(header: TranscriptFixture.header))
      let (emptyWindow, _) = try await screen(empty, focus: emptyFocus)
      defer { emptyWindow.close() }
      try await Task.sleep(for: .milliseconds(250))
      try await letTasksRun(emptyWindow)
      #expect(emptyFocus.messageID(in: TranscriptFixture.header.id) == "u10")
      empty.append(contentsOf: TranscriptFixture.turns(1, startingAt: 10))
      #expect(await emptyWindow.waitUntil { emptyFocus.flashedRowID == "u10" })
    }

    @Test("Over live rows, a missing link or failed read stops paging cleanly")
    func liveMessageLinkTermination() async throws {
      let focus = TranscriptFocus.linking(to: "gone")
      let conversation = LiveConversation.rowless(hasMore: true)
      let source = LiveRowsSource(TranscriptFixture.turns(6, startingAt: 10))
      let (window, _) = try await screen(
        conversation, rows: source, actions: pagingActions, focus: focus)
      defer { window.close() }
      #expect(await window.waitUntil { log.entries == ["older"] })
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      #expect(
        await window.waitUntil { focus.messageID(in: TranscriptFixture.header.id) == nil })
      #expect(focus.flashedRowID == nil && log.entries == ["older"])
    }

    @Test("Find searches paged messages, keeps the current hit and jumps to an older result")
    func findOlderMessage() async throws {
      let focus = TranscriptFocus()
      let find = TranscriptFind()
      let live = LiveRowsSource([Row(id: "recent", role: .user, text: "a match")])
      let conversation = LiveConversation.rowless(hasMore: true)
      find.show()
      find.query = "match"
      let window = transcriptScreen(
        { context in
          TranscriptFindBar(
            find: find, state: conversation.state, liveRows: live.reader,
            loadOlder: pagingActions.loadOlder
          ).makeView(in: context.setting(\.transcriptFocus, focus))
        },
        width: Self.width, height: 80)
      defer { window.close() }
      let field = try #require(window.searchFields.first)
      #expect(
        await window.waitUntil {
          guard let editor = field.currentEditor() else { return false }
          return editor === window.window.firstResponder
        })
      #expect(await window.waitUntil { find.selected == "recent" && log.entries == ["older"] })
      live.prepend([Row(id: "older", role: .assistant, text: "another match")])
      #expect(await window.waitUntil { find.matches == ["older", "recent"] })
      #expect(find.selected == "recent")
      find.step(forward: false)
      #expect(
        await window.waitUntil { focus.messageID(in: TranscriptFixture.header.id) == "older" })
    }
  }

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
      let reply = try #require(screen.visibleTranscriptButton("selection-reply"))
      let ask = try #require(screen.visibleTranscriptButton("selection-side-chat"))
      try screen.click(reverse ? ask : reply)
      try await letTasksRun(screen)
      #expect(log.entries == [(reverse ? "ask " : "reply ") + expected])
      #expect(first.selectedRange().length == 0 && last.selectedRange().length == 0)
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
      TranscriptScrollDriver(screen: screen).move(to: 0)
      try await letTasksRun(screen)
      let first = try editor(containing: "Header", in: screen)
      let last = try editor(containing: "Last phrase", in: screen)
      try drag(from: point(at: 7, in: first), to: point(at: 4, in: last), in: screen.window)
      try await letTasksRun(screen)
      let copied = try #require(first.dragSelection?.text)
      #expect(
        copied == "first\nShown preview\nLabel\tDescription\nItem\t"
          + String(repeating: "wide", count: 35) + "\nLast")
      first.dragSelection?.clear()
    }

    @Test("Dragging across panes or changing sessions cancels cross-message quoting")
    func separatePanesAndSessionChange() async throws {
      var actions = ConversationActions()
      actions.replyWithSelection = { _ in }
      let panes = transcriptScreen(
        { context in
          let stack = NativeStack(.horizontal, alignment: .fill)
          for text in ["First pane here", "Second pane there"] {
            let state = ConversationViewState(
              header: TranscriptFixture.header, rows: [TranscriptFixture.answer("row", text)])
            stack.append(
              TranscriptView(state: state, actions: actions, scrollToLatestRequest: 0).makeView(
                in: context), share: 1)
          }
          return stack
        }, width: 700, height: 260)
      defer { panes.close() }
      try await letOpeningEnd(panes)
      let first = try editor(containing: "First", in: panes)
      let other = try editor(containing: "Second", in: panes)
      try drag(from: point(at: 3, in: first), to: point(at: 5, in: other), in: panes.window)
      #expect(first.dragSelection == nil && other.selectedRange().length == 0)

      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.answer("a", "Original row"),
            TranscriptFixture.answer("b", "Last row"),
          ]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        }, width: 450, height: 360)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      let controller = try #require(driver.tableController)
      let ed = try editor(containing: "Original", in: screen)
      let pt = try point(at: 3, in: ed)
      let history = try #require(
        TranscriptQuoteHistory(controller: controller, origin: ed, anchor: 3))
      history.rememberViewport()
      conversation.state.header = SessionHeader(id: "another-session", title: "Another session")
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(history.needsVisibleOwner && history.visibleEnd(at: pt) == nil)
    }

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
      #expect(selected.tryToPerform(#selector(NSText.copy(_:)), with: nil))
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == expected)
      let reply = try #require(screen.visibleTranscriptButton("selection-reply"))
      try screen.click(reply)
      try await letTasksRun(screen)
      #expect(log.entries == [expected.trimmingCharacters(in: .whitespacesAndNewlines)])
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

    fileprivate func point(at offset: Int, in editor: MessageTextKitView) throws -> CGPoint {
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

  @MainActor
  @Suite("Selecting and clicking links in a TextKit message", .serialized)
  struct MessageTextSelectionAndLinkTests {
    private func host(
      markdown: String, reply: @escaping @MainActor (String) -> Void
    ) -> OffscreenWindow<NSView> {
      let screen = transcriptScreen(
        { context in
          selectionHost(
            insets: .init(top: 60, leading: 40, trailing: 40), reply: reply, ask: nil, in: context,
            text: MessageMarkdown(text: markdown).makeView(in: context))
        }, width: 520, height: 400)
      restKeyboard(screen)
      return screen
    }

    @Test("Double-clicking a word offers Reply above it, which quotes the word and ends selection")
    func replyToWord() async throws {
      let log = HostLog()
      let markdown =
        "Characteristically deliberate paragraphs wrapping across several lines.\n\nSecond."
      let screen = host(markdown: markdown) { log.add($0) }
      defer { screen.close() }
      let text = try #require(MessageTextFixture.contentViews(in: screen).first).textView
      let word = try #require(
        SelectionWatcher.WatcherView.containerBounds(of: NSRange(location: 0, length: 5), in: text))
      let point = text.convert(CGPoint(x: word.midX, y: word.midY), to: screen.host)
      try screen.click(point, clickCount: 2)
      try await announceSelection(screen)
      #expect(screen.window.firstResponder === text)
      #expect(try screen.shows("Reply"))
      try screen.clickControl(at: 0)
      #expect(log.entries == ["Characteristically"])
      try await letTasksRun(screen)
      #expect(try !screen.shows("Reply") && text.selectedRange().length == 0)
    }

    @Test("Selection crosses paragraphs, copies without list/code markers, and quotes cleanly")
    func selectionCopyAndReplyWithoutMarkers() async throws {
      let log = HostLog()
      let markdown = "Intro.\n\n- first\n- [x] second\n\n```swift\nlet a = 1\n```"
      let screen = host(markdown: markdown) { log.add($0) }
      defer { screen.close() }
      let text = try #require(MessageTextFixture.contentViews(in: screen).first).textView
      screen.window.makeFirstResponder(text)
      text.setSelectedRange(NSRange(location: 0, length: text.string.utf16.count))
      try await announceSelection(screen)
      let expected = "Intro.\nfirst\nsecond\nlet a = 1"
      let pasteboard = SystemSideEffects.pasteboard
      #expect(text.writeSelection(to: pasteboard, types: text.writablePasteboardTypes))
      #expect(pasteboard.string(forType: .string) == expected)
      #expect(pasteboard.data(forType: .rtf) == nil)
      try screen.clickControl(at: 0)
      #expect(log.entries == [expected])
      try await letTasksRun(screen)
      #expect(try !screen.shows("Reply") && text.selectedRange().length == 0)
    }

    private func rightClickMenu(_ screen: OffscreenWindow<NSView>, at point: CGPoint) throws
      -> NSMenu?
    {
      nonisolated(unsafe) var opened: NSMenu?
      let observer = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
      ) { note in
        nonisolated(unsafe) let menu = note.object as? NSMenu
        unsafe opened = menu
        let tracking = CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString)
        CFRunLoopPerformBlock(CFRunLoopGetMain(), tracking.rawValue) {
          MainActor.assumeIsolated { unsafe menu?.cancelTrackingWithoutAnimation() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
      }
      defer { NotificationCenter.default.removeObserver(observer) }
      let event = try #require(
        NSEvent.mouseEvent(
          with: .rightMouseDown, location: screen.host.convert(point, to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: screen.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1))
      screen.window.makeKey()
      screen.window.sendEvent(event)
      screen.settle()
      return unsafe opened
    }

    @Test("A right click with nothing selected opens the row's menu; on a selection, the text's")
    func rightClick() throws {
      let row = TranscriptFixture.answer("a1", "Some words to right click on, in a row.")
      let screen = transcriptScreen(
        { context in MessageRowView(row: row, decoration: MessageDecoration()).makeView(in: context)
        }, width: 600, height: 300)
      defer { screen.close() }
      let text = try #require(MessageTextFixture.contentViews(in: screen).first).textView
      let point = text.convert(CGPoint(x: 12, y: 8), to: screen.host)
      let rowMenu = try #require(try rightClickMenu(screen, at: point))
      #expect(rowMenu.items.map(\.title).contains("Copy Message ID"))
      screen.window.makeFirstResponder(text)
      text.setSelectedRange(NSRange(location: 0, length: 4))
      let textMenu = try #require(try rightClickMenu(screen, at: point))
      let titles = textMenu.items.map(\.title)
      #expect(titles.contains("Copy") && !titles.contains("Copy Message ID"))
    }

    @Test("A click on a link opens it in rich chat output and plain source tinting")
    func linkClicks() throws {
      let address = "https://example.com/a/long/address/to/click"
      var opened: [String] = []
      let screen = transcriptScreen { context in
        var options = context
        options.openURL = { opened.append($0.absoluteString) }
        return MarkdownView("[\(address)](\(address))").makeView(in: options)
      }
      defer { screen.close() }
      screen.settle()
      try screen.click(CGPoint(x: 60, y: 12))
      screen.settle()
      #expect(opened == [address])

      let palette = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
      let source = "Caf\u{00E9} [the **site**](https://a.test/x) and https://b.test/y.\n"
      let text = SourceTinting.attributed(
        source, spans: SourceTinting.spans(in: source), palette: palette, cursor: false)
      #expect(String(text.characters) == source)
      let urls = Set(text.runs.compactMap { $0.link?.absoluteString })
      #expect(urls == ["https://a.test/x", "https://b.test/y"])
    }
  }
#endif
