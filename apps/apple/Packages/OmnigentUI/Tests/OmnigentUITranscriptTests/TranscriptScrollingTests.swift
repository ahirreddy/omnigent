#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript scrolling", .serialized)
  @MainActor
  struct TranscriptScrollingTests {
    private static let width: CGFloat = 900
    private static let height: CGFloat = 500
    private let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    private func screen(
      _ conversation: LiveConversation, actions: ConversationActions = ConversationActions()
    ) async throws -> (OffscreenWindow<NSView>, TranscriptScrollDriver) {
      let window = transcriptScreen(
        { context in
          LiveTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        }, width: Self.width,
        height: Self.height)
      try await letTasksRun(window, milliseconds: 200)
      return (window, TranscriptScrollDriver(screen: window))
    }

    private func longSession(_ turns: Int = 8) -> LiveConversation {
      LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: TranscriptFixture.turns(turns)))
    }

    private var jumpPill: CGPoint { CGPoint(x: Self.width / 2, y: Self.height - 34) }

    /// The pill shows once the transcript has framed the latest question. The test stops without
    /// it: what follows would only report a click on nothing.
    private func clickJumpPill(on window: OffscreenWindow<NSView>) async throws {
      let viewport = TranscriptScrollDriver(screen: window)
      try #require(
        try await window.waitUntil { try window.shows("Jump to latest") },
        "No pill, at offset \(viewport.offset) of \(viewport.maximumOffset)")
      try window.click(jumpPill)
    }

    /// Whether an animated scroll from `start` left it and stopped: the offset has stayed put
    /// for 50 ms, however often it is read.
    private func scrollRests(
      from start: CGFloat, _ viewport: TranscriptScrollDriver, on window: OffscreenWindow<NSView>
    ) async throws -> Bool {
      let clock = ContinuousClock()
      var last = viewport.offset
      var unchangedSince = clock.now
      return await window.waitUntil {
        let offset = viewport.offset
        if offset != last {
          last = offset
          unchangedSince = clock.now
        }
        return offset != start && clock.now - unchangedSince >= .milliseconds(50)
      }
    }

    /// Whether a jump from `start` ended at the newest row, with only the list's bottom padding
    /// past it.
    private func jumpReachesEnd(
      from start: CGFloat, _ viewport: TranscriptScrollDriver, on window: OffscreenWindow<NSView>
    ) async throws -> Bool {
      let stopped = try await scrollRests(from: start, viewport, on: window)
      return stopped && viewport.distanceToEnd() <= Theme.Spacing.extraLarge + 1
    }

    /// Whether output that arrived below the reader shows the New output pill; then one more
    /// pass runs, in which a layout that moved the reader would have run.
    private func newOutputShows(on window: OffscreenWindow<NSView>) async throws -> Bool {
      let shown = try await window.waitUntil { try window.shows("New output") }
      try await letTasksRun(window)
      return shown
    }

    /// Clicks the pill and waits for the jump to come to rest at the newest row.
    private func jumpToLatest(
      _ viewport: TranscriptScrollDriver, on window: OffscreenWindow<NSView>
    ) async throws -> Bool {
      let start = viewport.offset
      try await clickJumpPill(on: window)
      return try await jumpReachesEnd(from: start, viewport, on: window)
    }

    @Test("Opening a session frames its latest question, so a long answer reads from its start")
    func opensAtLatestQuestion() async throws {
      let (window, viewport) = try await screen(longSession())
      defer { window.close() }
      #expect(viewport.maximumOffset > 0)
      #expect(try window.shows("Question 7"))
      #expect(try window.shows("Line 0 of answer 7"))
      #expect(try await window.waitUntil { try window.shows("Jump to latest") })
    }

    @Test("A busy main thread can't lose the pill, or leave output moving a reader framed earlier")
    func framingOutlastsLateLayout() async throws {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(8))
      state.viewerName = "Me"
      let conversation = LiveConversation(state)
      let window = transcriptScreen(
        { context in
          LiveTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        },
        width: Self.width, height: Self.height)
      defer { window.close() }
      // The view's task resumes once this test suspends, with the reference update held back.
      let busyLoop = BusyMainRunLoop()
      busyLoop.start()
      try await Task.sleep(for: .milliseconds(200))
      busyLoop.stop()
      try await letTasksRun(window, milliseconds: 100)
      #expect(try window.shows("Line 0 of answer 7"))
      #expect(try await window.waitUntil { try window.shows("Jump to latest") })

      let viewport = TranscriptScrollDriver(screen: window)
      let place = viewport.readerPlace
      var other = TranscriptFixture.user("theirs", "Someone else asks")
      other.author = "Sam"
      conversation.append(other)
      #expect(try await newOutputShows(on: window))
      #expect(viewport.distance(from: place) < 2)
    }

    @Test("A short conversation just keeps following")
    func shortConversationFollows() async throws {
      let (window, _) = try await screen(
        LiveConversation(
          ConversationViewState(
            header: TranscriptFixture.header,
            rows: [TranscriptFixture.user("u"), TranscriptFixture.answer("a")])))
      defer { window.close() }
      #expect(try !window.shows("Jump to latest"))
      #expect(try window.shows("An answer"))
    }

    @Test("At the bottom, new output keeps the newest row in view")
    func followsNewOutput() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      #expect(try await jumpToLatest(viewport, on: window))
      #expect(try await window.waitUntil { try !window.shows("Jump to latest") })
      conversation.append(TranscriptFixture.answer("more", "Fresh output at the end"))
      #expect(try await window.waitUntil { try window.shows("Fresh output at the end") })
      #expect(await window.waitUntil { viewport.distanceToEnd() < 80 })
    }

    @Test("Scrolling up keeps the reader in place while output arrives, and the pill leads back")
    func readerKeepsPlace() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      #expect(try await jumpToLatest(viewport, on: window))
      let end = viewport.offset
      try pressMessageKey(.previous, on: window)
      #expect(try await scrollRests(from: end, viewport, on: window))
      let reading = viewport.offset
      let place = viewport.readerPlace
      #expect(try window.shows("Jump to latest"))

      conversation.append(TranscriptFixture.answer("more", "Fresh output at the end"))
      #expect(try await newOutputShows(on: window))
      #expect(viewport.distance(from: place) < 2)

      try window.click(jumpPill)
      #expect(try await jumpReachesEnd(from: reading, viewport, on: window))
      #expect(try !window.shows("New output"))
    }

    @Test("A menu command goes to the newest row from anywhere")
    func scrollToLatestRequest() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      viewport.move(to: 0)
      conversation.scrollRequest += 1
      #expect(try await jumpReachesEnd(from: 0, viewport, on: window))
    }

    @Test("Someone else's message doesn't move the reader")
    func othersMessageStays() async throws {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(8))
      state.viewerName = "Me"
      let conversation = LiveConversation(state)
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      viewport.move(to: 0)
      var other = TranscriptFixture.user("theirs", "Someone else asks")
      other.author = "Sam"
      conversation.append(other)
      #expect(try await newOutputShows(on: window))
      #expect(viewport.distanceToEnd() > 80)
    }

    @Test("Resizing the window keeps a reader at the bottom there")
    func resizeKeepsBottom() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      #expect(try await jumpToLatest(viewport, on: window))
      window.host.setFrameSize(NSSize(width: 600, height: Self.height))
      #expect(await window.waitUntil { viewport.distanceToEnd() < 80 })
    }

    // MARK: Message navigation

    @Test("Previous and next need a second question to move between")
    func keysNeedTwoQuestions() async throws {
      var actions = ConversationActions()
      let log = self.log
      actions.loadOlder = { log.add("older") }
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(1))
      state.hasMoreHistory = true
      let conversation = LiveConversation(state)
      let (window, viewport) = try await screen(conversation, actions: actions)
      defer { window.close() }
      // With no question above, Previous would ask for older history: one question has no keys.
      let alone = log.entries.count
      try pressMessageKey(.previous, on: window)
      try await letTasksRun(window)
      #expect(log.entries.count == alone)
      conversation.append(contentsOf: TranscriptFixture.turns(1, startingAt: 1))
      try await letTasksRun(window)
      viewport.move(to: 0)
      let paired = log.entries.count
      try pressMessageKey(.previous, on: window)
      try await letTasksRun(window)
      #expect(log.entries.count > paired)
    }

    @Test("Previous moves up a question at a time and Next comes back down")
    func navigatorMoves() async throws {
      let (window, viewport) = try await screen(longSession())
      defer { window.close() }
      let start = viewport.offset
      try pressMessageKey(.previous, on: window)
      #expect(try await scrollRests(from: start, viewport, on: window))
      let onePrevious = viewport.offset
      #expect(onePrevious < start)
      try pressMessageKey(.previous, on: window)
      #expect(try await scrollRests(from: onePrevious, viewport, on: window))
      let twoPrevious = viewport.offset
      #expect(twoPrevious < onePrevious)
      try pressMessageKey(.next, on: window)
      #expect(try await scrollRests(from: twoPrevious, viewport, on: window))
      #expect(viewport.offset > 0)
      #expect(viewport.offset <= start)
      #expect(try window.shows("Jump to latest"))
    }

    @Test("With no question below, Next goes to the newest row")
    func nextAtEnd() async throws {
      let (window, viewport) = try await screen(longSession())
      defer { window.close() }
      let framed = viewport.offset
      try pressMessageKey(.next, on: window)
      #expect(try await jumpReachesEnd(from: framed, viewport, on: window))
      #expect(try !window.shows("Jump to latest"))
    }

    @Test("With no question above, Previous loads older history")
    func previousAtStartLoadsOlder() async throws {
      var actions = ConversationActions()
      let log = self.log
      actions.loadOlder = { log.add("older") }
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(2))
      state.hasMoreHistory = true
      let (window, viewport) = try await screen(LiveConversation(state), actions: actions)
      defer { window.close() }
      viewport.move(to: 0)
      try pressMessageKey(.previous, on: window)
      try await letTasksRun(window)
      #expect(log.entries.first == "older")
    }
  }

  // MARK: Sending

  extension TranscriptScrollingTests {
    /// A long session as a signed-in server gives it: every message names its author.
    private func signedInSession() -> LiveConversation {
      let rows = TranscriptFixture.turns(8).map { row in
        var row = row
        if row.role == .user { row.author = "me@example.com" }
        return row
      }
      return LiveConversation(ConversationViewState(header: TranscriptFixture.header, rows: rows))
    }

    /// Sends "My new question" from the top of `conversation` and waits to be taken to it.
    private func sendFromTheTop(
      _ conversation: LiveConversation, _ viewport: TranscriptScrollDriver,
      on window: OffscreenWindow<NSView>
    ) async throws {
      viewport.move(to: 0)
      conversation.send(TranscriptFixture.sending("sending-1", "My new question"))
      try #require(try await jumpReachesEnd(from: 0, viewport, on: window))
    }

    @Test("Sending a message takes the reader to it, wherever they were reading")
    func sendJumps() async throws {
      let conversation = signedInSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      try await sendFromTheTop(conversation, viewport, on: window)
      #expect(try window.shows("My new question"))
      #expect(try await window.waitUntil { try !window.shows("Jump to latest") })
    }

    @Test("After a send, a reply growing taller than the window keeps its end in view")
    func sendFollowsTheReply() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      try await sendFromTheTop(conversation, viewport, on: window)
      conversation.echo("sending-1", as: TranscriptFixture.user("item-1", "My new question"))
      for lines in [4, 12, 24] {
        let text = (0..<lines).map { "Reply line \($0)" }.joined(separator: "\n\n")
        conversation.stream("reply", text)
        #expect(try await window.waitUntil { try window.shows("Reply line \(lines - 1)") })
      }
      #expect(await window.waitUntil { viewport.distanceToEnd() < 80 })
      #expect(try !window.shows("Jump to latest"))
    }

    @Test("A reader who moves up after sending stays there through the echo and the reply")
    func readerLeavesAfterSending() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      try await sendFromTheTop(conversation, viewport, on: window)
      let sent = viewport.offset
      try pressMessageKey(.previous, on: window)
      #expect(try await scrollRests(from: sent, viewport, on: window))
      let place = viewport.readerPlace
      #expect(try window.shows("Jump to latest"))

      conversation.echo("sending-1", as: TranscriptFixture.user("item-1", "My new question"))
      conversation.stream("reply", "The reply starts")
      #expect(try await newOutputShows(on: window))
      #expect(viewport.distance(from: place) < 2)
    }

    @Test("A message and a reply that arrive with no send leave a reader of earlier rows alone")
    func arrivalsWithoutASendStay() async throws {
      let conversation = longSession()
      let (window, viewport) = try await screen(conversation)
      defer { window.close() }
      viewport.move(to: 0)
      let place = viewport.readerPlace
      // A user row with no author, as another agent's forward is on a single-user server.
      conversation.append(TranscriptFixture.user("forwarded", "A sub-agent's result"))
      conversation.stream("reply", "A reply to it")
      #expect(try await newOutputShows(on: window))
      #expect(viewport.distance(from: place) < 2)
      #expect(viewport.distanceToEnd() > 80)
    }
  }
#endif
