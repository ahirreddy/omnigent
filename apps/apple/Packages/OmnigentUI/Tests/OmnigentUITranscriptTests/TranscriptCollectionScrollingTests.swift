#if os(iOS)
  import enum OmnigentCoreFFI.TurnStatus
  import struct OmnigentCoreFFI.SessionHeader
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  final class CollectionSurroundings {
    var locale = Locale.current
    var dock: CGFloat = 80
    var typeSize = InterfaceTextSize.large
    var layoutWidth = LayoutWidth.compact
    var appearance = TranscriptAppearance()
    var voiceOver = false
    let focus = TranscriptFocus()
  }

  final class CollectionHost: UIViewController {
    private let observation = NativeObservation()

    init(
      conversation: LiveConversation, surroundings: CollectionSurroundings,
      actions: ConversationActions, context: NativeViewContext = .init(), trailing: CGFloat = 0
    ) {
      super.init(nibName: nil, bundle: nil)
      let list = TableTranscriptView(frame: .zero)
      view = list
      observation.start {
        var values = context
        values.locale = surroundings.locale
        values.dynamicTypeSize = surroundings.typeSize
        values.transcriptFocus = surroundings.focus
        values.layoutWidth = surroundings.layoutWidth
        values.transcriptAppearance = surroundings.appearance
        values.accessibilityVoiceOverEnabled = surroundings.voiceOver
        let input = TranscriptView(
          state: conversation.state, actions: actions,
          scrollToLatestRequest: conversation.scrollRequest)
        return (input, values, surroundings.dock)
      } deliver: { [weak self, weak list] snapshot in
        guard let self, let list else { return }
        additionalSafeAreaInsets = UIEdgeInsets(
          top: 0, left: 0, bottom: snapshot.2, right: trailing)
        var values = snapshot.1
        values.presentationAnchor = list
        snapshot.0.update(list, in: values)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  struct CollectionScreen {
    let window: InProcessWindow
    let list: UICollectionView
    let controller: TranscriptCollectionController
    let surroundings: CollectionSurroundings

    var offset: CGFloat { list.contentOffset.y }
    var isAtEnd: Bool { abs(offset - controller.maximumOffset) < 1 }

    func settle(_ duration: Duration = .milliseconds(120)) async {
      await window.settle(duration)
    }

    func drag(to offset: CGFloat) async {
      controller.scrollViewWillBeginDragging(list)
      list.contentOffset.y = offset
      list.layoutIfNeeded()
      controller.scrollViewDidEndDragging(list, willDecelerate: false)
      await settle()
    }

    func rest() async {
      await settle(.milliseconds(Int(TranscriptCollectionController.prefetchDelay * 1000) + 400))
    }

    func restUntilMeasured() async {
      await rest()
      for _ in 0..<10 {
        let measured = controller.measurements
        await settle(.milliseconds(300))
        if controller.measurements == measured { return }
      }
    }

    func isReading(
      _ anchor: TranscriptCollectionController.ReadingAnchor, within tolerance: CGFloat = 1
    ) -> Bool {
      guard let now = controller.readingAnchor() else { return false }
      return now.id == anchor.id && abs(now.offset - anchor.offset) < tolerance
    }
  }

  @MainActor
  func collectionSession(turns: Int = 10, hasMore: Bool = false) -> LiveConversation {
    var rows = TranscriptFixture.turns(turns, startingAt: 10)
    rows += [
      TranscriptFixture.user("u-last", "Short?"),
      TranscriptFixture.answer("a-last", "Yes.", responseID: "r-last"),
    ]
    var state = ConversationViewState(header: TranscriptFixture.header, rows: rows)
    state.hasMoreHistory = hasMore
    return LiveConversation(state)
  }

  @MainActor
  func collectionScreen(
    _ conversation: LiveConversation, actions: ConversationActions = ConversationActions(),
    size: CGSize = CGSize(width: 393, height: 852), layoutWidth: LayoutWidth = .compact,
    rendering: OutputRendering = .rich, readingPlace: TranscriptReadingPlace? = nil,
    imageLinks: WorkspaceFileLinks? = nil, displayScale: CGFloat = 1
  ) async throws -> CollectionScreen {
    let surroundings = CollectionSurroundings()
    surroundings.layoutWidth = layoutWidth
    surroundings.appearance.outputRendering = rendering
    var context = NativeViewContext()
    context.displayScale = displayScale
    context.transcriptReadingPlace = readingPlace
    context.workspaceFileLinks = imageLinks
    context.workspaceImageLinks = imageLinks
    let host = CollectionHost(
      conversation: conversation, surroundings: surroundings, actions: actions, context: context)
    let window = try InProcessWindow(
      controller: host, width: size.width, height: size.height,
      horizontalSizeClass: layoutWidth == .regular ? .regular : .compact)
    await window.settle(.milliseconds(300))
    let list = try #require(
      window.views(UICollectionView.self).first { $0.delegate is TranscriptCollectionController })
    let controller = try #require(list.delegate as? TranscriptCollectionController)
    return CollectionScreen(
      window: window, list: list, controller: controller, surroundings: surroundings)
  }

  @Suite("Transcript collection scrolling", .serialized)
  @MainActor
  struct TranscriptCollectionScrollingTests {
    let log = HostLog()

    var pagingActions: ConversationActions {
      var actions = ConversationActions()
      let log = self.log
      actions.loadOlder = { log.add("older") }
      return actions
    }

    @Test("A pending insert does not advertise rows beyond UIKit's current item count")
    func pendingInsert() {
      let controller = TranscriptCollectionController()
      controller.itemCount = 1
      #expect(controller.collectionView.numberOfItems(inSection: 0) == 1)
      controller.offsets.rebuild(count: 3) { _ in 44 }
      let visible = controller.layout.layoutAttributesForElements(
        in: CGRect(x: 0, y: 0, width: 320, height: 400))
      #expect(visible.map(\.indexPath.item) == [0])
      #expect(controller.layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0)) == nil)
    }

    @Test("Opening at a turn that fits follows the end, and a streamed reply keeps it in view")
    func followsStreaming() async throws {
      let conversation = collectionSession()
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      #expect(screen.isAtEnd && screen.controller.follow.follows)
      var reply = "First"
      for step in 0..<6 {
        reply += "\n\nParagraph \(step) of a reply that keeps growing while it streams in."
        conversation.stream("streamed", reply)
        await screen.settle(.milliseconds(60))
        #expect(screen.isAtEnd, "step \(step)")
      }
      let row = try #require(screen.controller.model.index(of: "streamed"))
      #expect(!screen.controller.model.needsMeasure(at: row))
    }

    @Test("A reader who scrolled up stays put while output arrives; Jump to latest goes back")
    func readerStaysPut() async throws {
      let conversation = collectionSession()
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      await screen.drag(to: screen.offset - 600)
      #expect(!screen.controller.follow.follows)
      let anchor = try #require(screen.controller.readingAnchor())
      conversation.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
      await screen.window.settle(.milliseconds(20))
      #expect(screen.isReading(anchor))
      conversation.append(TranscriptFixture.user("u-next", "And then?"))
      await screen.settle()
      #expect(screen.isReading(anchor) && screen.controller.follow.pill.isShown)
      let button = try #require(
        screen.window.views(UIButton.self).first { $0.accessibilityIdentifier == "jump-to-latest" })
      button.sendActions(for: .primaryActionTriggered)
      for _ in 0..<20 where !screen.isAtEnd { await screen.settle(.milliseconds(100)) }
      #expect(screen.isAtEnd && screen.controller.follow.follows)
    }

    @Test("An evicted compact chat returns to the same point in its historical row")
    func reopenReadingPlace() async throws {
      let place = TranscriptReadingPlace()
      let conversation = collectionSession(turns: 24)
      let first = try await collectionScreen(conversation, readingPlace: place)
      await first.drag(to: first.offset - 1_400)
      let anchor = try #require(first.controller.readingAnchor())
      first.controller.setShown(false)
      first.window.close()

      let reopened = try await collectionScreen(conversation, readingPlace: place)
      defer { reopened.window.close() }
      #expect(reopened.controller !== first.controller && reopened.isReading(anchor))
      #expect(!reopened.controller.follow.follows)
    }

    @Test("Jump to latest lands at the end when the bars below change during its scroll")
    func jumpLandsThroughInsets() async throws {
      let conversation = collectionSession()
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      await screen.drag(to: screen.offset - 600)
      conversation.append(TranscriptFixture.user("u-next", "And then?"))
      await screen.restUntilMeasured()
      screen.controller.jumpToLatest()
      #expect(screen.controller.isJumpingToEnd)
      screen.surroundings.dock = 60
      await screen.settle(.milliseconds(100))
      #expect(screen.isAtEnd && screen.controller.follow.follows)
    }

    @Test("A jump whose scroll is cut short still lands at the end")
    func jumpLandsWhenCutShort() async throws {
      let conversation = collectionSession()
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      await screen.drag(to: screen.offset - 600)
      await screen.restUntilMeasured()
      let start = screen.offset
      screen.controller.jumpToLatest()
      screen.list.setContentOffset(CGPoint(x: 0, y: start), animated: false)
      #expect(!screen.isAtEnd)
      let landing = Int(TranscriptCollectionController.jumpLanding * 1000)
      await screen.settle(.milliseconds(landing + 200))
      #expect(screen.isAtEnd)
    }

    @Test(
      "Older rows landing above keep the reader on the row they were reading",
      arguments: [LayoutWidth.compact, .regular])
    func pagingKeepsPosition(layoutWidth: LayoutWidth) async throws {
      let conversation = collectionSession(hasMore: true)
      let screen = try await collectionScreen(
        conversation, actions: pagingActions,
        size: CGSize(width: layoutWidth == .compact ? 393 : 1024, height: 852),
        layoutWidth: layoutWidth)
      defer { screen.window.close() }
      await screen.drag(to: 120)
      #expect(log.entries.contains("older"))
      let anchor = try #require(screen.controller.readingAnchor())
      conversation.state.isLoadingHistory = true
      await screen.settle()
      #expect(screen.isReading(anchor))
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(4), at: 0)
      conversation.state.revision += 1
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      await screen.settle()
      #expect(screen.isReading(anchor) && screen.offset > 400)
      await screen.rest()
      #expect(screen.isReading(anchor))
    }

    @Test("Rows are measured once: scrolling back over them and a streamed delta measure little")
    func measuresOnce() async throws {
      let conversation = collectionSession(turns: 24)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      await screen.restUntilMeasured()
      let controller = screen.controller
      let end = screen.offset
      let heights = controller.model.rows.map { controller.model.heights.measurement(of: $0.id) }
      for step in 1...6 { await screen.drag(to: end - CGFloat(step) * 150) }
      for step in 1...6 { await screen.drag(to: end - 900 + CGFloat(step) * 150) }
      let again = controller.model.rows.indices.filter { index in
        guard let before = heights[index] else { return false }
        return controller.model.heights.measurement(of: controller.model.rows[index].id) != before
      }
      #expect(again.isEmpty, "measured again: \(again)")
      controller.jumpToLatest()
      await screen.settle(.milliseconds(600))
      let measured = controller.measurements
      conversation.stream("streamed", "One line")
      await screen.settle(.milliseconds(60))
      conversation.stream("streamed", "One line\n\nand another")
      await screen.settle(.milliseconds(60))
      #expect(controller.measurements - measured <= 4 && screen.isAtEnd)
    }

    @Test("A message link scrolls its row into view, flashed, and stops following")
    func messageLink() async throws {
      let conversation = collectionSession(turns: 16)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let focus = screen.surroundings.focus
      focus.focus("u12", in: TranscriptFixture.header.id)
      await screen.settle(.milliseconds(500))
      let controller = screen.controller
      #expect(controller.visibleRowIDs.contains("u12") && focus.flashedRowID == "u12")
      #expect(!controller.follow.follows)
    }

    @Test("Scrolling back recovers a recycled table and lays it out on separate light passes")
    func recycledTable() async throws {
      let conversation = collectionSession(turns: 20)
      let markdown = TranscriptBenchmarks.answer(6, content: .nativeScroll)
      conversation.state.rows.insert(TranscriptFixture.answer("grid", markdown), at: 0)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "grid"))
      _ = controller.measureKeeping(index)
      controller.rebuildOffsets()
      let frame = controller.frame(ofRow: index)
      screen.list.contentOffset.y = frame.maxY + 10
      let recycled = controller.pool.take(id: "grid", kind: .text(.answer))
      try #require(recycled != nil)
      let measurements = controller.measurements
      controller.prepareNextTable(above: true, until: .infinity)
      let parked = try #require(
        controller.pool.parkedCell(for: "grid") as? TranscriptCollectionTextView)
      #expect(parked !== recycled)
      let figures = try #require(parked.figures)
      controller.prepareNextTable(above: true, until: .infinity)
      #expect(!figures.layer.needsLayout() && figures.height > 0)
      let cell = TranscriptCollectionCell(frame: .zero)
      controller.configure(cell, at: index)
      #expect(cell.host === parked && controller.measurements == measurements)
    }

    @Test("The kept collection reveals held rows immediately and detaches cleanly")
    func keptCollectionNavigation() async throws {
      let source = collectionSession(turns: 0)
      let live = LiveTranscriptRows { (rows: source.state.rows, revision: source.state.revision) }
      let controller = TranscriptCollectionController()
      let pacer = TranscriptRowsPacer(interval: .zero)
      let content = TranscriptTableInputs(
        state: LiveConversation.rowless(hasMore: false).state, liveRows: live,
        pacer: pacer, layout: TranscriptLayoutMemo(), controller: controller,
        actions: ConversationActions(), rail: TurnRailModel(), keys: TranscriptTableKeys(),
        isCLI: false)
      let updates = TranscriptTableUpdates(controller: controller)
      let window = try InProcessWindow(view: controller.collectionView)
      defer { window.close() }
      updates.update(content, environment: NativeViewContext())
      pacer.hold()
      source.append(TranscriptFixture.user("second"))
      await window.settle()
      #expect(controller.model.index(of: "second") == nil)
      pacer.release()
      content.setShown(false)
      await window.settle()
      content.setShown(true)
      #expect(controller.model.index(of: "second") != nil)
      updates.detach()
      source.append(TranscriptFixture.user("detached"))
      await window.settle()
      #expect(controller.model.index(of: "detached") == nil)
    }

    @Test("Jump to first pages through history, and a drag gesture takes over a pending jump")
    func jumpToFirstAndTakeOver() async throws {
      let conversation = collectionSession(turns: 35)
      let screen = try await collectionScreen(conversation, actions: pagingActions)
      defer { screen.window.close() }
      conversation.state.hasMoreHistory = true
      await screen.settle()
      let controller = screen.controller
      controller.jumpToTop()
      await screen.drag(to: screen.offset - 300)
      let before = try #require(controller.readingAnchor())
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2, startingAt: 5), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      await screen.settle()
      #expect(screen.isReading(before) && !controller.position.seeksTop && log.entries == ["older"])

      controller.jumpToTop()
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2, startingAt: 1), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      conversation.state.hasMoreHistory = false
      await screen.settle()
      #expect(abs(screen.offset - controller.minimumOffset) <= 1 && !controller.position.seeksTop)
    }

    @Test("Keyboard insets and rotation keep a follower at the end and a reader at their row")
    func keyboardInsetsAndRotation() async throws {
      let conversation = collectionSession(turns: 16)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      #expect(screen.isAtEnd)
      screen.surroundings.dock = 420
      await screen.settle()
      #expect(screen.isAtEnd)
      screen.surroundings.dock = 80
      await screen.settle()
      await screen.drag(to: screen.offset - 1400)
      let anchor = try #require(screen.controller.readingAnchor())
      screen.surroundings.dock = 420
      await screen.settle()
      #expect(screen.isReading(anchor) && !screen.controller.follow.follows)
      screen.surroundings.dock = 80
      await screen.settle()
      screen.window.window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
      await screen.settle()
      let now = try #require(screen.controller.readingAnchor())
      #expect(now.id == anchor.id && abs(now.fraction - anchor.fraction) < 0.05)
      screen.window.window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      await screen.settle()
      #expect(screen.controller.readingAnchor()?.id == anchor.id)

      let row = try #require(screen.controller.model.index(of: anchor.id))
      let before = screen.controller.model.height(at: row)
      screen.surroundings.typeSize = .init(.accessibilityLarge)
      await screen.settle(.milliseconds(300))
      #expect(screen.controller.model.height(at: row) > before * 1.2)
      #expect(screen.controller.readingAnchor()?.id == anchor.id)
    }

    @Test("Native message navigation steps through user messages and cached rows refresh environment")
    func mobileNavigationAndCachedRowEnvironment() async throws {
      let screen = try await collectionScreen(collectionSession(turns: 40))
      defer { screen.window.close() }
      await screen.drag(to: screen.controller.maximumOffset / 2)
      let stepper = try #require(
        screen.window.views(UIView.self).first {
          $0.accessibilityIdentifier == "transcript-message-stepper"
        })
      let buttons = try #require(stepper.accessibilityElements as? [UIButton])
      let earlier = try #require(buttons.first)
      let later = try #require(buttons.last)
      let before = screen.offset
      earlier.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(screen.offset < before - 10)
      let previous = screen.offset
      later.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(screen.offset > previous + 10)

      let source = TranscriptTableEnvironment()
      var values = NativeViewContext()
      source.values = values
      let row = TranscriptCollectionRowEnvironment(source)
      let events = HostLog()
      func observe(_ name: String) {
        withObservationTracking {
          _ = row.values
        } onChange: {
          MainActor.assumeIsolated { events.add(name) }
        }
      }
      row.setMounted(true)
      observe("visible")
      row.setMounted(false)
      values.layoutWidth = .regular
      source.values = values
      #expect(events.entries == ["visible"])
      observe("cached")
      values.locale = Locale(identifier: "ja")
      source.values = values
      row.prepare()
      #expect(events.entries == ["visible", "cached"] && row.values?.locale == values.locale)
    }

    @Test("UIKit working footer clears when streaming begins and history controls switch cleanly")
    func workingFooterAndHistoryControls() async throws {
      let conversation = collectionSession(turns: 1, hasMore: true)
      conversation.state.header.status = .running
      let screen = try await collectionScreen(conversation, actions: pagingActions)
      defer { screen.window.close() }
      let controller = screen.controller
      let footerIndex = try #require(controller.model.index(of: TranscriptTableRow.footerID))
      let footer = try #require(
        controller.realizedHost(at: footerIndex) as? TranscriptWorkingFooterView)
      #expect(footer.accessibilityIdentifier == "transcript-working")
      conversation.state.rows[conversation.state.rows.count - 1].isStreaming = true
      conversation.state.revision += 1
      await screen.settle()
      let spacer = try #require(
        controller.realizedHost(at: footerIndex) as? TranscriptWorkingFooterView)
      #expect(spacer.idealHeight == 1 && spacer.accessibilityIdentifier == nil)

      let button = try #require(try screen.window.element("load-older-messages") as? UIButton)
      let count = log.entries.count
      button.sendActions(for: .primaryActionTriggered)
      #expect(log.entries.count == count + 1)
      conversation.state.isLoadingHistory = true
      await screen.settle()
      #expect(try screen.window.element("history-loading") is UIStackView)
      conversation.state.hasMoreHistory = false
      conversation.state.isLoadingHistory = false
      await screen.settle()
      #expect(button.superview == nil)
    }
  }
#endif
