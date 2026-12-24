#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Observable final class CollectionSurroundings {
    var locale: Locale = .current
    var dock: CGFloat = 80
    var typeSize: InterfaceTextSize = .large
    var layoutWidth: LayoutWidth = .compact
    var appearance = TranscriptAppearance()
    var voiceOver = false
    let focus = TranscriptFocus()
  }

  final class CollectionHost: UIViewController {
    private let observation = NativeObservation()
    init(
      conversation: LiveConversation, surroundings: CollectionSurroundings,
      actions: ConversationActions, context: NativeViewContext = .init()
    ) {
      super.init(nibName: nil, bundle: nil)
      let list = TableTranscriptView(frame: .zero)
      view = list
      observation.start {
        var vals = context
        (
          vals.locale, vals.dynamicTypeSize, vals.transcriptFocus, vals.layoutWidth,
          vals.transcriptAppearance, vals.accessibilityVoiceOverEnabled
        ) = (
          surroundings.locale, surroundings.typeSize, surroundings.focus, surroundings.layoutWidth,
          surroundings.appearance, surroundings.voiceOver
        )
        return (
          TranscriptView(
            state: conversation.state, actions: actions,
            scrollToLatestRequest: conversation.scrollRequest), vals, surroundings.dock
        )
      } deliver: { [weak self, weak list] snap in
        guard let self, let list else { return }
        additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: snap.2, right: 0)
        snap.0.update(list, in: snap.1.setting(\.presentationAnchor, list))
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  struct CollectionScreen {
    let window: InProcessWindow
    let list: UICollectionView
    let controller: TranscriptCollectionController
    let surroundings: CollectionSurroundings
    var offset: CGFloat { list.contentOffset.y }
    var isAtEnd: Bool { abs(offset - controller.maximumOffset) < 1 }
    func settle(_ duration: Duration = .milliseconds(120)) async { await window.settle(duration) }
    func drag(to offset: CGFloat) async {
      controller.scrollViewWillBeginDragging(list)
      list.contentOffset.y = offset
      list.layoutIfNeeded()
      controller.scrollViewDidEndDragging(list, willDecelerate: false)
      await settle()
    }
    func restUntilMeasured() async {
      await settle(.milliseconds(Int(TranscriptCollectionController.prefetchDelay * 1000) + 400))
      for _ in 0..<10 {
        let measured = controller.measurements
        await settle(.milliseconds(300))
        if controller.measurements == measured { return }
      }
    }
    func isReading(_ anchor: TranscriptCollectionController.ReadingAnchor) -> Bool {
      controller.readingAnchor().map { $0.id == anchor.id && abs($0.offset - anchor.offset) < 1 }
        ?? false
    }
  }

  @MainActor func collectionScreen(
    _ conversation: LiveConversation, actions: ConversationActions = .init(),
    size: CGSize = CGSize(width: 393, height: 852), layoutWidth: LayoutWidth = .compact,
    readingPlace: TranscriptReadingPlace? = nil, imageLinks: WorkspaceFileLinks? = nil
  ) async throws -> CollectionScreen {
    let surroundings = CollectionSurroundings()
    surroundings.layoutWidth = layoutWidth
    let context = NativeViewContext().setting(\.displayScale, 1)
      .setting(\.transcriptReadingPlace, readingPlace).setting(\.workspaceFileLinks, imageLinks)
      .setting(\.workspaceImageLinks, imageLinks)
    let window = try InProcessWindow(
      controller: CollectionHost(
        conversation: conversation, surroundings: surroundings, actions: actions, context: context),
      width: size.width, height: size.height,
      horizontalSizeClass: layoutWidth == .regular ? .regular : .compact)
    await window.settle(.milliseconds(300))
    let list = try #require(
      window.views(UICollectionView.self).first { $0.delegate is TranscriptCollectionController })
    return CollectionScreen(
      window: window, list: list,
      controller: try #require(list.delegate as? TranscriptCollectionController),
      surroundings: surroundings)
  }

  @MainActor @Suite("Transcript collection scrolling and mobile tools", .serialized)
  struct TranscriptCollectionScrollingTests {
    private typealias Fix = TranscriptFixture
    private let log = HostLog()
    private var pagingActions: ConversationActions {
      var actions = ConversationActions()
      actions.loadOlder = log.tap("older")
      return actions
    }
    private func prepend(
      _ conv: LiveConversation, _ rows: [Row], clearMore: Bool = false, on screen: CollectionScreen
    ) async {
      conv.prependPage(rows, hasMore: clearMore ? false : nil)
      await screen.settle()
    }

    @Test func streamingStayPutJumpAndMeasureOnce() async throws {
      let detached = TranscriptCollectionController()
      detached.itemCount = 1
      detached.offsets.rebuild(count: 3) { _ in 44 }
      #expect(
        detached.layout.layoutAttributesForElements(
          in: CGRect(x: 0, y: 0, width: 320, height: 400)
        ).map(\.indexPath.item) == [0]
          && detached.layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0)) == nil)
      let conv = LiveConversation.session(turns: 24)
      let screen = try await collectionScreen(conv)
      defer { screen.window.close() }
      #expect(screen.isAtEnd && screen.controller.follow.follows)
      await screen.restUntilMeasured()
      let (ctrl, end) = (screen.controller, screen.offset)
      let heights = ctrl.model.rows.map { ctrl.model.heights.measurement(of: $0.id) }
      for step in 1...6 { await screen.drag(to: end - CGFloat(step) * 150) }
      for step in 1...6 { await screen.drag(to: end - 900 + CGFloat(step) * 150) }
      #expect(
        ctrl.model.rows.indices.allSatisfy {
          heights[$0] == nil
            || ctrl.model.heights.measurement(of: ctrl.model.rows[$0].id) == heights[$0]
        })
      await screen.drag(to: end - 600)
      let anchor = try #require(ctrl.readingAnchor())
      conv.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
      await screen.window.settle(.milliseconds(20))
      let stayedStream = screen.isReading(anchor)
      conv.append(Fix.user("u-next", "And then?"))
      await screen.settle()
      #expect(
        !ctrl.follow.follows && stayedStream && screen.isReading(anchor) && ctrl.follow.pill.isShown
      )
      let jumpBtn = try #require(
        screen.window.views(UIButton.self).first { $0.accessibilityIdentifier == "jump-to-latest" })
      jumpBtn.sendActions(for: .primaryActionTriggered)
      for _ in 0..<20 where !screen.isAtEnd { await screen.settle(.milliseconds(100)) }
      #expect(screen.isAtEnd && ctrl.follow.follows)
      let measured = ctrl.measurements
      var reply = "First"
      for step in 0..<4 {
        reply += "\n\nParagraph \(step) growing while streaming."
        conv.stream("streamed-2", reply)
        await screen.settle(.milliseconds(60))
        #expect(screen.isAtEnd)
      }
      let streamedIdx = try #require(ctrl.model.index(of: "streamed-2"))
      #expect(ctrl.measurements - measured <= 8 && !ctrl.model.needsMeasure(at: streamedIdx))
      await screen.drag(to: screen.offset - 600)
      await screen.restUntilMeasured()
      ctrl.jumpToLatest()
      let jumping = ctrl.isJumpingToEnd
      screen.surroundings.dock = 60
      await screen.settle(.milliseconds(100))
      #expect(jumping && screen.isAtEnd && ctrl.follow.follows)
      await screen.drag(to: screen.offset - 600)
      let start = screen.offset
      ctrl.jumpToLatest()
      screen.list.setContentOffset(CGPoint(x: 0, y: start), animated: false)
      let midJump = !screen.isAtEnd
      await screen.settle(
        .milliseconds(Int(TranscriptCollectionController.jumpLanding * 1000) + 200))
      #expect(midJump && screen.isAtEnd)
    }

    @Test func pagingReopenLinksAndJumpToTop() async throws {
      for layoutWidth in [LayoutWidth.compact, .regular] {
        let conv = LiveConversation.session(hasMore: true)
        let screen = try await collectionScreen(
          conv, actions: pagingActions,
          size: CGSize(width: layoutWidth == .compact ? 393 : 1024, height: 852),
          layoutWidth: layoutWidth)
        defer { screen.window.close() }
        await screen.drag(to: 120)
        let loaded = log.take().contains("older")
        let anchor = try #require(screen.controller.readingAnchor())
        conv.state.isLoadingHistory = true
        await screen.settle()
        let stayed = screen.isReading(anchor)
        await prepend(conv, Fix.turns(4), on: screen)
        #expect(loaded && stayed && screen.isReading(anchor) && screen.offset > 400)
      }
      let (place, reopenConv) = (TranscriptReadingPlace(), LiveConversation.session(turns: 24))
      let first = try await collectionScreen(reopenConv, readingPlace: place)
      await first.drag(to: first.offset - 1_400)
      let savedAnchor = try #require(first.controller.readingAnchor())
      first.controller.setShown(false)
      first.window.close()
      let reopened = try await collectionScreen(reopenConv, readingPlace: place)
      defer { reopened.window.close() }
      #expect(
        reopened.controller !== first.controller && reopened.isReading(savedAnchor)
          && !reopened.controller.follow.follows)
      reopened.surroundings.focus.focus("u12", in: Fix.header.id)
      await reopened.settle(.milliseconds(500))
      #expect(
        reopened.controller.visibleRowIDs.contains("u12")
          && reopened.surroundings.focus.flashedRowID == "u12")
      let topConv = LiveConversation.session(turns: 35, hasMore: true)
      let topScreen = try await collectionScreen(topConv, actions: pagingActions)
      defer { topScreen.window.close() }
      topScreen.controller.jumpToTop()
      await topScreen.drag(to: topScreen.offset - 300)
      let before = try #require(topScreen.controller.readingAnchor())
      await prepend(topConv, Fix.turns(2, startingAt: 5), on: topScreen)
      #expect(
        topScreen.isReading(before) && !topScreen.controller.position.seeksTop
          && log.take() == ["older"])
      topScreen.controller.jumpToTop()
      await prepend(topConv, Fix.turns(2, startingAt: 1), clearMore: true, on: topScreen)
      #expect(
        abs(topScreen.offset - topScreen.controller.minimumOffset) <= 1
          && !topScreen.controller.position.seeksTop)
    }

    @Test func recycledTablesAndRowEnvironment() async throws {
      let conv = LiveConversation.session(turns: 20)
      conv.state.rows.insert(
        Fix.answer(
          "grid",
          "## Step 6\n\n| Step | Owner | ms |\n| --- | :---: | ---: |\n| 6 | [team](https://example.test/item/6) | 37 |"
        ), at: 0)
      let gridScreen = try await collectionScreen(conv)
      defer { gridScreen.window.close() }
      let gridCtrl = gridScreen.controller
      let gridIdx = try #require(gridCtrl.model.index(of: "grid"))
      _ = gridCtrl.measureKeeping(gridIdx)
      gridCtrl.rebuildOffsets()
      gridScreen.list.contentOffset.y = gridCtrl.frame(ofRow: gridIdx).maxY + 10
      let (recycled, measurements) = (
        try #require(gridCtrl.pool.take(id: "grid", kind: .text(.answer))), gridCtrl.measurements
      )
      gridCtrl.prepareNextTable(above: true, until: .infinity)
      let parked = try #require(
        gridCtrl.pool.parkedCell(for: "grid") as? TranscriptCollectionTextView)
      let figures = try #require(parked.figures)
      gridCtrl.prepareNextTable(above: true, until: .infinity)
      let cell = TranscriptCollectionCell(frame: .zero)
      gridCtrl.configure(cell, at: gridIdx)
      #expect(
        parked !== recycled && !figures.layer.needsLayout() && figures.height > 0
          && cell.host === parked && gridCtrl.measurements == measurements)
      let (heldSrc, heldCtrl, pacer) = (
        LiveConversation.session(turns: 0), TranscriptCollectionController(),
        TranscriptRowsPacer(interval: .zero)
      )
      let content = TranscriptTableInputs(
        state: Fix.conv([]),
        liveRows: LiveTranscriptRows {
          (rows: heldSrc.state.rows, revision: heldSrc.state.revision)
        }, pacer: pacer, layout: TranscriptLayoutMemo(), controller: heldCtrl, actions: .init(),
        rail: TurnRailModel(), keys: TranscriptTableKeys(), isCLI: false)
      let updates = TranscriptTableUpdates(controller: heldCtrl)
      let heldWin = try InProcessWindow(view: heldCtrl.collectionView)
      defer { heldWin.close() }
      updates.update(content, environment: .init())
      pacer.hold()
      heldSrc.append(Fix.user("second"))
      await heldWin.settle()
      let heldOut = heldCtrl.model.index(of: "second") == nil
      pacer.release()
      content.setShown(false)
      await heldWin.settle()
      content.setShown(true)
      let shownIn = heldCtrl.model.index(of: "second") != nil
      updates.detach()
      heldSrc.append(Fix.user("detached"))
      await heldWin.settle()
      let (envSource, events) = (TranscriptTableEnvironment(), HostLog())
      var vals = NativeViewContext()
      envSource.values = vals
      let rowEnv = TranscriptCollectionRowEnvironment(envSource)
      func observe(_ name: String) {
        withObservationTracking {
          _ = rowEnv.values
        } onChange: {
          MainActor.assumeIsolated { events.add(name) }
        }
      }
      rowEnv.setMounted(true)
      observe("visible")
      rowEnv.setMounted(false)
      vals.layoutWidth = .regular
      envSource.values = vals
      observe("cached")
      vals.locale = Locale(identifier: "ja")
      envSource.values = vals
      rowEnv.prepare()
      #expect(
        heldOut && shownIn && heldCtrl.model.index(of: "detached") == nil
          && events.entries == ["visible", "cached"] && rowEnv.values?.locale == vals.locale)
    }

    @Test func insetsStepperAndControls() async throws {
      let rotScreen = try await collectionScreen(LiveConversation.session(turns: 40))
      defer { rotScreen.window.close() }
      let startEnd = rotScreen.isAtEnd
      for dock in [420.0, 80.0] {
        rotScreen.surroundings.dock = dock
        await rotScreen.settle()
      }
      #expect(startEnd && rotScreen.isAtEnd)
      await rotScreen.drag(to: rotScreen.controller.maximumOffset / 2)
      let stepper = try #require(
        rotScreen.window.views(UIView.self).first {
          $0.accessibilityIdentifier == "transcript-message-stepper"
        })
      let stepButtons = try #require(stepper.accessibilityElements as? [UIButton])
      let beforeStep = rotScreen.offset
      stepButtons.first?.sendActions(for: .primaryActionTriggered)
      await rotScreen.settle()
      let afterEarlier = rotScreen.offset
      stepButtons.last?.sendActions(for: .primaryActionTriggered)
      await rotScreen.settle()
      let anchor = try #require(rotScreen.controller.readingAnchor())
      rotScreen.surroundings.dock = 420
      await rotScreen.settle()
      let dockStayed = rotScreen.isReading(anchor)
      rotScreen.surroundings.dock = 80
      await rotScreen.settle()
      #expect(
        afterEarlier < beforeStep - 10 && rotScreen.offset > afterEarlier + 10 && dockStayed)
      for frame in [
        CGRect(x: 0, y: 0, width: 852, height: 393), CGRect(x: 0, y: 0, width: 393, height: 852),
      ] {
        rotScreen.window.window.frame = frame
        await rotScreen.settle()
        #expect(rotScreen.controller.readingAnchor()?.id == anchor.id)
      }
      let rowIdx = try #require(rotScreen.controller.model.index(of: anchor.id))
      let beforeHeight = rotScreen.controller.model.height(at: rowIdx)
      rotScreen.surroundings.typeSize = .init(.accessibilityLarge)
      await rotScreen.settle(.milliseconds(300))
      #expect(
        rotScreen.controller.model.height(at: rowIdx) > beforeHeight * 1.2
          && rotScreen.controller.readingAnchor()?.id == anchor.id)
      let footConv = LiveConversation.session(turns: 1, hasMore: true)
      footConv.state.header.status = .running
      let footScreen = try await collectionScreen(footConv, actions: pagingActions)
      defer { footScreen.window.close() }
      let footIdx = try #require(footScreen.controller.model.index(of: TranscriptTableRow.footerID))
      let workingID =
        (footScreen.controller.realizedHost(at: footIdx) as? TranscriptWorkingFooterView)?
        .accessibilityIdentifier
      footConv.state.rows[footConv.state.rows.count - 1].isStreaming = true
      footConv.state.revision += 1
      await footScreen.settle()
      let spacer = try #require(
        footScreen.controller.realizedHost(at: footIdx) as? TranscriptWorkingFooterView)
      let olderBtn = try #require(
        try footScreen.window.element("load-older-messages") as? UIButton)
      olderBtn.sendActions(for: .primaryActionTriggered)
      let olderLog = log.take()
      footConv.state.isLoadingHistory = true
      await footScreen.settle()
      let hasSpinner = try footScreen.window.element("history-loading") is UIStackView
      (footConv.state.hasMoreHistory, footConv.state.isLoadingHistory) = (false, false)
      await footScreen.settle()
      #expect(
        workingID == "transcript-working" && spacer.idealHeight == 1
          && spacer.accessibilityIdentifier == nil && olderLog == ["older"] && hasSpinner
          && olderBtn.superview == nil)
    }

    @Test func mobileShellAndToolSummary() async throws {
      let (start, liveConv, args) = (
        Date(timeIntervalSince1970: 1_700_000_000), LiveConversation.session(turns: 0),
        #"{"command":"printf hello\npwd"}"#
      )
      var live = Fix.toolCall(
        "last", summary: args, status: "in_progress",
        details: [DetailSection(id: "arguments", title: "Input", text: args, isCode: true)])
      (live.createdAt, live.isStreaming) = (start, true)
      liveConv.state.rows =
        ["first", "second", "third", "fourth"].flatMap {
          [Fix.toolCall($0), Fix.toolResult("\($0)-result", callID: $0)]
        } + [live]
      liveConv.state.header.status = .running
      let liveScreen = try await collectionScreen(liveConv)
      defer { liveScreen.window.close() }
      let lastIdx = try #require(liveScreen.controller.model.index(of: "tool:last"))
      let shellView = try #require(
        liveScreen.controller.realizedHost(at: lastIdx) as? TranscriptCollectionShellView)
      let closed = liveScreen.controller.model.height(at: lastIdx)
      shellView.header.toggle.sendActions(for: .primaryActionTriggered)
      await liveScreen.settle()
      let openedShell =
        liveScreen.controller.disclosures.madeChoice("tool-last") == true
        && liveScreen.controller.model.height(at: lastIdx) > closed
      var done = Fix.toolResult("last-result", callID: "last")
      (done.createdAt, done.text) = (start.addingTimeInterval(13), "hello")
      liveConv.append(done)
      await liveScreen.settle()
      let copy = try #require(shellView.header.toggle.accessibilityCustomActions?.last)
      #expect(
        openedShell && copy.actionHandler?(copy) == true && UIPasteboard.general.string == "hello")
      let (sumConv, opened) = (LiveConversation.session(turns: 0), HostLog())
      let readCall = Fix.toolCall(
        "read-one", title: "Read",
        details: [
          DetailSection(
            id: "arguments", title: "Arguments",
            text: #"{"file_path":"/work/sample/App.swift"}"#, isCode: true)
        ])
      sumConv.state.rows = [
        Fix.user("question"), Fix.toolCall("first"), Fix.toolResult("first-r", callID: "first"),
        Fix.toolCall("second"), Fix.toolResult("second-r", callID: "second"), readCall,
        Fix.toolResult("read-one-r", callID: "read-one"),
      ]
      sumConv.state.header.status = .idle
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.add($0.path) })
      let sumScreen = try await collectionScreen(sumConv, imageLinks: links)
      defer { sumScreen.window.close() }
      let sumIdx = try #require(sumScreen.controller.model.rows.firstIndex { $0.toolGroup != nil })
      let summary = try #require(
        sumScreen.controller.realizedHost(at: sumIdx) as? TranscriptToolSummaryCell)
      let sumClosed = sumScreen.controller.model.height(at: sumIdx)
      summary.header.toggle.sendActions(for: .primaryActionTriggered)
      await sumScreen.settle()
      let children = try #require(
        summary.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
      let readCard = try #require(children.cards.compactMap { $0 as? TranscriptToolChildCard }.last)
      readCard.header.fileButton.sendActions(for: .primaryActionTriggered)
      #expect(
        sumScreen.controller.model.height(at: sumIdx) > sumClosed && opened.entries == ["App.swift"]
          && sumScreen.controller.disclosures.madeChoice("tool-read-one") == nil)
    }
  }
#endif
