#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The transcript's timers, reading anchor and following on the paths a session rarely takes.
  @Suite("Transcript edges", .serialized)
  @MainActor
  struct TranscriptGapsTests {
    @Observable
    final class RowStore {
      var rows: [Row] = []
      var revision: UInt64 = 0

      func append(_ text: String) {
        rows.append(Row(id: "r\(rows.count)", role: .assistant, text: text))
        revision += 1
      }
    }

    private func reader(_ store: RowStore) -> LiveTranscriptRows {
      LiveTranscriptRows { (store.rows, store.revision) }
    }

    private func spin(until condition: () -> Bool) async throws {
      for _ in 0..<500 where !condition() {
        try await Task.sleep(for: .milliseconds(5))
      }
    }

    @Test("An update timed for a transcript that was hidden meanwhile waits until it shows")
    func pacerHiddenBeforeTick() async throws {
      let store = RowStore()
      // Long against a sleep that ends late on a busy machine: it hides well before the tick.
      let pacer = TranscriptRowsPacer(interval: .milliseconds(300))
      _ = pacer.rows(from: reader(store))
      store.append("first")
      try await spin { pacer.published == 1 }
      _ = pacer.rows(from: reader(store))
      store.append("second")
      try await Task.sleep(for: .milliseconds(5))
      pacer.setShown(false)
      try await Task.sleep(for: .milliseconds(600))
      #expect(pacer.published == 1, "nothing publishes to a hidden transcript")
      pacer.setShown(true)
      try await spin { pacer.published == 2 }
      #expect(pacer.published == 2)
      #expect(pacer.rows(from: reader(store)).rows.count == 2)
    }

    @Test("A newer schedule replaces an update still waiting for its tick")
    func pacerRescheduled() async throws {
      let store = RowStore()
      let pacer = TranscriptRowsPacer(interval: .seconds(30))
      _ = pacer.rows(from: reader(store))
      pacer.schedule(after: .seconds(30))
      try await Task.sleep(for: .milliseconds(10))
      pacer.schedule(after: .zero)
      try await spin { pacer.published == 1 }
      #expect(pacer.published == 1, "published without waiting 30 seconds")
    }

    @Test("A reply's preview skips empty and non-assistant messages until a reply has text")
    func responsePreview() {
      func entry(_ id: String, _ role: RowRole, _ text: String) -> SegmentEntry {
        SegmentEntry(
          segment: .item(.message(Row(id: id, role: role, text: text))), decorations: [:],
          duration: nil)
      }
      let entries = [
        entry("u", .user, "Hi"), entry("blank", .assistant, "  \n"), entry("tool", .tool, "note"),
        entry("a", .assistant, " Hello "),
      ]
      #expect(TurnRailModel.responsePreview(after: "u", in: entries) == "Hello")
      #expect(TurnRailModel.responsePreview(after: "u", in: Array(entries.prefix(3))).isEmpty)
      #expect(TurnRailModel.responsePreview(after: "gone", in: entries).isEmpty)
    }

    @Test("A flash ends on its own, and a newer flash keeps its full time")
    func flashTimers() async throws {
      let focus = TranscriptFocus()
      focus.flashDuration = .milliseconds(30)
      focus.flash("one")
      #expect(focus.flashedRowID == "one")
      try await spin { focus.flashedRowID == nil }
      #expect(focus.flashedRowID == nil)
      focus.flash("two")
      focus.flashDuration = .seconds(60)
      focus.flash("three")
      try await Task.sleep(for: .milliseconds(80))
      #expect(focus.flashedRowID == "three", "the replaced flash's timer doesn't end this one")
    }

    @Test("A link replaced before the transcript scrolled only shows the newer message")
    func replacedLink() async throws {
      let focus = TranscriptFocus()
      let id = TranscriptFixture.header.id
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: TranscriptFixture.turns(6)))
      var shown: [String] = []
      let observation = NativeObservation()
      observation.bind {
        focus.flashedRowID
      } update: { rowID in
        if let rowID { shown.append(rowID) }
      }
      defer { observation.cancel() }
      focus.focus("u1", in: id)
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions())
            .makeView(in: context.setting(\.transcriptFocus, focus))
        }, width: 600, height: 420)
      defer { screen.close() }
      await Task.yield()
      focus.focus("u3", in: id)
      #expect(await screen.waitUntil { shown.last == "u3" })
      #expect(shown == ["u3"])
      #expect(focus.messageID(in: id) == nil)
      #expect(try screen.shows("Question 3"))
    }

    @Test("A folded reasoning row names how long it thought, once the stream ends")
    func reasoningDuration() async throws {
      let row = TranscriptFixture.activityRow(.reasoning, title: "Thinking", isStreaming: true)
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: [row]))
      let host = TableTranscriptHost(conversation: conversation, actions: ConversationActions())
      let screen = transcriptScreen({ host.makeView(in: $0) }, width: 500, height: 200)
      defer { screen.close() }
      #expect(try await screen.waitUntil { try screen.shows("Thinking\u{2026}") })
      conversation.state.rows[0].isStreaming = false
      conversation.state.revision += 1
      #expect(try await screen.waitUntil { try screen.shows("Thought for 0") })
      #expect(try !screen.shows("a few seconds"))
    }

    @Test("Reasoning duration survives cell reuse and clears with its session")
    func reasoningLifetime() throws {
      let disclosures = TranscriptDisclosures()
      var thought = TranscriptFixture.activityRow(.reasoning, isStreaming: true)
      var live = TranscriptReasoningState(disclosures: disclosures)
      live.show(thought)
      #expect(live.duration == nil)
      thought.isStreaming = false
      var settled = TranscriptReasoningState(disclosures: disclosures)
      settled.show(thought)
      let elapsed = try #require(settled.duration)
      live.show(thought)
      #expect(live.duration == elapsed)
      disclosures.reset()
      live.show(thought)
      #expect(live.duration == nil)
    }

    @Test("A whitespace selection offers nothing")
    func blankSelection() async throws {
      let log = HostLog()
      let screen = transcriptScreen { context in
        selectionHost(
          insets: .init(top: 60, leading: 20), reply: { log.add($0) }, ask: nil, in: context,
          text: contentLabel("     ", font: context.font(.body), selectable: true))
      }
      defer { screen.close() }
      try screen.click(CGPoint(x: 30, y: 67), clickCount: 3)
      let editor = screen.window.firstResponder as? NSTextView
      editor?.selectAll(nil)
      try await announceSelection(screen)
      #expect(try !screen.shows("Reply"))
    }

    @Test("A text view with no layout has no selection bounds")
    func selectionWithoutLayout() {
      let watcher = SelectionWatcher.WatcherView()
      let unlaidOut = NSTextView(frame: .zero, textContainer: NSTextContainer())
      #expect(watcher.bounds(of: NSRange(location: 0, length: 1), in: unlaidOut) == nil)
    }

    @Test("Selection bounds come from TextKit 2, which the editor keeps; none past the text's end")
    func selectionBoundsKeepTextKit2() throws {
      let editor = NSTextView(usingTextLayoutManager: true)
      editor.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
      editor.string = "one two three"
      let rect = try #require(
        SelectionWatcher.WatcherView.containerBounds(
          of: NSRange(location: 4, length: 3), in: editor))
      #expect(rect.width > 10 && rect.height > 10)
      let pastEnd = NSRange(location: 40, length: 3)
      #expect(SelectionWatcher.WatcherView.containerBounds(of: pastEnd, in: editor) == nil)
      #expect(editor.textLayoutManager != nil, "still TextKit 2")
    }

    @Test("A TextKit 1 editor's selection bounds come from its layout manager")
    func selectionBoundsTextKit1() throws {
      let editor = NSTextView(usingTextLayoutManager: false)
      editor.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
      editor.string = "one two three"
      let rect = try #require(
        SelectionWatcher.WatcherView.containerBounds(
          of: NSRange(location: 4, length: 3), in: editor))
      #expect(rect.width > 10 && rect.height > 10)
    }

    @Test(
      "Output that arrives during a scroll waits, and catches up when the scroll ends",
      arguments: [TranscriptListKind.stack, .table])
    func catchesUpAfterScroll(list: TranscriptListKind) async throws {
      let rows = (0..<10).flatMap { index in
        [TranscriptFixture.user("u\(index)"), TranscriptFixture.answer("a\(index)")]
      }
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: rows))
      let host = DockedTranscriptHost(
        conversation: conversation, pane: TranscriptPane(width: 500, dock: 68), list: list)
      let screen = transcriptScreen({ host.makeView(in: $0) }, width: 500, height: 300)
      defer { screen.close() }
      // Past the opening's framing wait, so the transcript follows.
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      let scroll = try #require(driver.scrollView)
      let reading = driver.offset
      screen.liveScroll(scroll, began: true)
      conversation.append(TranscriptFixture.answer("late", "One more line"))
      try await letTasksRun(screen, milliseconds: 200)
      #expect(driver.offset == reading, "nothing moves under the reader's finger")
      screen.liveScroll(scroll, began: false)
      #expect(await screen.waitUntil { driver.offset > reading + 10 })
    }
  }
#endif
