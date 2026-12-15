import OmnigentPlatform

@testable import OmnigentUIComponents

enum StackReferenceView {
  static let bottomID = "transcript-bottom"
  static let topID = "transcript-top"
}

#if os(macOS)
  import AppKit

  /// A standalone scrolling stack. It shares the transcript's controls, but owns the clip view,
  /// lazy layout, paging, reading anchor and follow rules independently of the table controller.
  final class ReferenceTranscript: NativeLayoutView {
    let scroll = TranscriptScrollState()
    let position = TranscriptReadingPosition()
    let layoutMemo = TranscriptLayoutMemo()
    let turns = TurnRailModel()
    let keys = TranscriptTableKeys()
    let pill = TranscriptTablePill()
    let feed = TranscriptScrollFeed()
    let tracker = ScrollTopTracker()
    let navigation = MacTranscriptNavigation.Buttons(frame: .zero)
    private let selection = TranscriptSelectionPopup(frame: .zero)
    private let plan = NativeSlot(frame: .zero)
    private let list = NSScrollView(frame: .zero)
    private let rows = TranscriptRowsContent(frame: .zero)
    private let relay = TranscriptEnvironmentRelay()
    private let disclosures = TranscriptDisclosures()
    private let pacer = TranscriptRowsPacer()
    private let rowWatch = NativeObservation()
    private let focusWatch = NativeObservation()
    private let navigationWatch = NativeObservation()
    private var focusRequest: TranscriptMessageFocus?
    private var opening: Task<Void, Never>?
    private var liveRows: LiveTranscriptRows?
    private var request: Int?
    private var target: (id: String, anchor: CGFloat)?
    private var isLayingOut = false
    private var viewportHeight: CGFloat = 0
    private var readerOffset: CGFloat = 0
    private var needsOpening = false
    private(set) var context = NativeViewContext()
    private(set) var state: ConversationViewState?
    private(set) var actions = ConversationActions()
    private var clip: NSClipView { list.contentView }
    private var isCLI: Bool { context.transcriptAppearance.isCLI }

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      addSubview(plan)
      addSubview(navigation)
      addSubview(selection)
      list.drawsBackground = false
      list.documentView = rows
      list.hasVerticalScroller = true
      list.scrollerStyle = .overlay
      clip.postsBoundsChangedNotifications = true
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
      center.addObserver(
        self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification,
        object: list)
      center.addObserver(
        self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification,
        object: list)
      scroll.scrollToRow = { [weak self] in self?.show($0, anchor: $1.y) }
      scroll.scrollToEnd = { [weak self] in self?.show(StackReferenceView.bottomID) }
      scroll.showPill = { [weak self] in self?.pill.pill = $0 }
      scroll.rowOrder = { [weak self] in
        guard let self, let state else { return [] }
        return layoutMemo.rowIDs(for: state, isCLI: isCLI)
      }
      rows.sizeDidChange = { [weak self] in self?.requestLayout() }
      plan.sizeDidChange = { [weak self] in self?.requestLayout() }
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        pacer.setShown(attached && !context.isTabContentHidden)
      }
      #if DEBUG
        rows.measured = { [weak self] id, old, new in
          HangTrace.pass("row \(id)")
          if old != new {
            self?.scroll.probe("transcript row height", "\(id) \(old) -> \(new)")
          }
        }
      #endif
    }

    isolated deinit { opening?.cancel() }

    func show(
      _ snapshot: ConversationViewState, rows source: LiveTranscriptRows?,
      actions: ConversationActions,
      request: Int, in base: NativeViewContext
    ) {
      self.actions = actions
      liveRows = source
      var bridged = actions
      if actions.loadOlder != nil { bridged.loadOlder = { [weak self] in self?.loadOlder() } }
      _ = relay.publish(bridged)
      let previous = context.transcriptAppearance
      context = relay.context(in: base)
      context.transcriptDisclosures = disclosures
      context.applyReadingStyle(base.transcriptAppearance, hasHinge: base.hasDeviceHinge)
      selection.apply(context, feed: feed)
      identify("transcript-\(snapshot.header.id)")
      wantsLayer = true
      layer?.backgroundColor = isCLI ? context.cliPalette.canvas.platformColor.cgColor : nil
      scroll.tabContent(isHidden: context.isTabContentHidden)
      pacer.setShown(!context.isTabContentHidden)
      if !isCLI, let section = snapshot.section("todos"), !section.details.isEmpty {
        plan.content = PlanCard(section: section).makeView(in: context)
      } else {
        plan.content = nil
      }
      if state?.header.id != snapshot.header.id {
        opening?.cancel()
        focusRequest = nil
        scroll.follow.reset()
        scroll.sessionOpened()
        position.reset()
        pacer.release()
        disclosures.reset()
        needsOpening = true
      }
      rowWatch.bind { [pacer] in
        let current = source?.applyingHistory(to: snapshot) ?? snapshot
        return pacer.state(current, reading: source)
      } update: { [weak self] current in
        self?.display(current, request: request, reset: previous != base.transcriptAppearance)
      }
    }

    private func display(_ current: ConversationViewState, request: Int, reset: Bool) {
      let old = state
      let same = old?.header.id == current.header.id
      state = current
      pacer.warmup.warm(current.rows)
      let content = layoutMemo.tableRows(
        for: current, isCLI: isCLI, offersOlder: actions.loadOlder != nil)
      rows.show(content, in: context, reset: reset || !same)
      turns.setTurns(layoutMemo.turns(for: current))
      keys.hasUserMessages = current.rows.count { $0.role == .user } > 1
      if !current.hasMoreHistory { position.historyPrefetch.requestedTop = nil }
      if same, let old {
        if old.revision != current.revision {
          scroll.contentChanged()
          if scroll.follow.contentChanged() { target = (StackReferenceView.bottomID, 1) }
        }
        if old.rows.first?.id != current.rows.first?.id {
          holdReadingPosition(previous: old.rows.first?.id)
        }
        if self.request != request
          || TranscriptSends(current).hasNewSend(since: TranscriptSends(old))
        {
          if scroll.userSent() { jumpToLatest() }
        }
        if !current.isLoadingHistory,
          old.isLoadingHistory || old.historyReads != current.historyReads
        {
          olderHistoryEnded()
        }
      }
      self.request = request
      navigationWatch.observe { [weak self] in self?.showNavigation() }
      focusWatch.observe { [weak self] in self?.updateFocus() }
      requestLayout()
    }

    private func updateFocus() {
      rows.highlight(context.transcriptFocus?.flashedRowID)
      guard let state, let focus = context.transcriptFocus,
        focus.messageID(in: state.header.id) != nil
      else {
        focusRequest = nil
        return
      }
      let request = TranscriptMessageFocus(
        state: state, pages: actions.loadOlder != nil,
        locate: { [layoutMemo] in
          TranscriptFocus.entryID(forMessage: $0, in: layoutMemo.entries(for: state))
        },
        readRows: { [liveRows] in liveRows?.read() ?? (rows: state.rows, revision: state.revision)
        },
        loadOlder: { [weak self] in self?.loadOlder() },
        show: { [weak self] id in
          self?.position.prependAnchor = nil
          self?.read(id, anchor: 0.5)
        })
      if focusRequest == nil { focusRequest = request }
      focusRequest?.update(request, focus: focus)
    }

    override func arrange(in rect: CGRect) {
      guard rect.width > 0, rect.height > 0, !isLayingOut else { return }
      isLayingOut = true
      let metrics = TranscriptTableTextMetrics(
        width: rect.width, layoutWidth: context.layoutWidth,
        maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
        hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
      let height = plan.contentSizeThatFits(width: metrics.columnWidth).height
      let top = height > 0 ? Theme.Spacing.small : 0
      plan.place(in: CGRect(x: metrics.columnX, y: top, width: metrics.columnWidth, height: height))
      let area = CGRect(
        x: 0, y: top + height, width: rect.width, height: max(0, rect.height - top - height))
      list.place(in: area)
      navigation.place(in: area)
      selection.place(in: area)
      scroll.rowWidthOffered(clip.bounds.width)
      if needsOpening {
        frameLatestTurn()
      } else if viewportHeight > 0, viewportHeight != area.height,
        scroll.dockChanged(-area.height, from: -viewportHeight)
      {
        target = (StackReferenceView.bottomID, 1)
      }
      viewportHeight = area.height
      scroll.rowsResized()
      isLayingOut = false
      layoutRows()
    }

  }

  extension ReferenceTranscript {
    func show(_ id: String, anchor: CGFloat = 0) {
      if id == StackReferenceView.topID, scroll.rowWidth.passage != nil {
        scroll.topReached(true)
        // A width queued until the previous turn ended already has a sized viewport.
        // Restore its reader now, before another turn can observe an unfinished resize.
        if !isLayingOut { scroll.rowsResized() }
        return
      }
      target = (id, anchor)
      if isLayingOut { requestLayout() } else { layoutRows() }
    }

    @objc private func scrolled() { layoutRows() }
    @objc private func began() { phaseChanged(true) }
    @objc private func ended() { phaseChanged(false) }

    private func phaseChanged(_ scrolling: Bool) {
      feed.phaseChanged(scrolling)
      scroll.readerMoved()
      scroll.settleFollow()
      if scroll.follow.scrollPhaseChanged(isUserScrolling: scrolling) {
        show(StackReferenceView.bottomID)
      }
    }

    private func layoutRows() {
      guard !isLayingOut, !scroll.isHidden, let state, !clip.bounds.isEmpty else { return }
      isLayingOut = true
      defer { isLayingOut = false }
      let previousHeight = rows.frame.height
      let requested = target
      target = nil
      var offset = rows.display(clip.bounds, target: requested?.id, anchor: requested?.anchor ?? 0)
      if previousHeight != rows.frame.height, requested == nil,
        scroll.contentHeightChanged(rows.frame.height, from: previousHeight)
      {
        offset = rows.display(clip.bounds, target: StackReferenceView.bottomID, anchor: 1)
      }
      // Row anchors can be fractional. Keep the reader on the same backing pixel as AppKit.
      let scale = max(1, context.displayScale)
      offset = (offset * scale).rounded() / scale
      if offset != clip.bounds.minY {
        clip.scroll(to: NSPoint(x: 0, y: offset))
        list.reflectScrolledClipView(clip)
      }
      let viewport = clip.bounds
      feed.moved(to: viewport.minY)
      scroll.topReached(viewport.minY <= ScrollEdgeWatch.reach)
      let end = TranscriptEnd.Place(visibleBottom: viewport.maxY, contentHeight: rows.frame.height)
      let changed = end != scroll.end.place
      _ = scroll.sees(end: end)
      // Output can grow below a stationary finger without moving the reader away from the end.
      if !scroll.follow.isUserScrolling || readerOffset != viewport.minY {
        readerOffset = viewport.minY
        _ = scroll.sees(
          TranscriptViewport(
            width: viewport.width, visibleBottom: viewport.maxY, contentHeight: rows.frame.height))
        scroll.settleFollow()
      }
      if changed { scroll.endChanged() }
      position.visible = rows.visible(in: viewport, scroll: scroll)
      if turns.turns.count >= 2 {
        turns.setActive(
          order: layoutMemo.rowIDs(for: state, isCLI: isCLI), visible: position.visible)
      }
      if position.awaitsPage, !position.seeksTop, position.topBeforePage == sourceTopRowID {
        position.prependAnchor = readingAnchor()
      }
      position.nearHistoryStart = TranscriptHistoryPrefetch.needsPage(
        distanceToStart: viewport.minY, viewportHeight: viewport.height)
      prefetchOlder()
    }

    private func frameLatestTurn() {
      needsOpening = false
      guard let state, !isCLI,
        let latest = layoutMemo.entries(for: state).last(where: \.isUserMessage)
      else {
        target = (StackReferenceView.bottomID, 1)
        return
      }
      scroll.follow.frameLatest()
      target = (latest.id, 0)
      opening = Task { [weak self] in
        do { try await TranscriptFollow.waitForFrameLanding() } catch { return }
        self?.scroll.settleFollow()
        self?.scroll.follow.frameLandingWaitEnded()
      }
    }
  }

  extension ReferenceTranscript {
    private var sourceTopRowID: String? {
      liveRows?.read().rows.first?.id ?? state?.rows.first?.id
    }

    func loadOlder() {
      guard let state, state.hasMoreHistory, !state.isLoadingHistory,
        let load = actions.loadOlder
      else { return }
      position.prependAnchor = readingAnchor()
      position.awaitsPage = true
      position.topBeforePage = sourceTopRowID
      position.historyPrefetch.requestedTop = sourceTopRowID
      load()
    }

    private func readingAnchor() -> String? {
      guard let state, !scroll.follow.follows else { return nil }
      return layoutMemo.entries(for: state).first { position.visible.contains($0.id) }?.id
    }

    private func prefetchOlder() {
      guard let state, !scroll.isHidden, scroll.rowWidth.passage == nil,
        !position.seeksTop, !position.awaitsPage,
        context.transcriptFocus?.messageID(in: state.header.id) == nil,
        !state.isHydrating, !state.isLoadingHistory, state.hasMoreHistory, actions.loadOlder != nil,
        position.historyPrefetch.shouldRead(
          nearStart: position.nearHistoryStart, firstRow: sourceTopRowID)
      else { return }
      loadOlder()
    }

    func jumpToTop() {
      scroll.follow.readEarlier()
      scroll.jumped(to: StackReferenceView.topID)
      if state?.hasMoreHistory == true, actions.loadOlder != nil {
        position.seeksTop = true
        pacer.hold()
        loadOlder()
      } else {
        show(StackReferenceView.topID)
      }
    }

    private func holdReadingPosition(previous: String?) {
      guard let state else { return }
      scroll.firstRowChanged()
      if position.seeksTop {
        arriveAtTop()
        return
      }
      let prior =
        scroll.isAtTop
        ? previous.flatMap {
          TranscriptFocus.entryID(forMessage: $0, in: layoutMemo.entries(for: state))
        } : nil
      guard position.awaitsPage || prior != nil else { return }
      position.awaitsPage = false
      if let anchor = prior ?? position.prependAnchor { show(anchor) }
    }

    private func olderHistoryEnded() {
      let hasMore = state?.hasMoreHistory == true && actions.loadOlder != nil
      switch position.pageEnded(sourceTop: sourceTopRowID, hasMore: hasMore) {
      case .settled: prefetchOlder()
      case .readNext: loadOlder()
      case .arrive:
        pacer.release()
        arriveAtTop()
      }
    }

    private func arriveAtTop() {
      guard position.arrivesAtTop, state?.rows.first?.id == sourceTopRowID else { return }
      position.endSeekingTop()
      show(StackReferenceView.topID)
    }
  }
#endif
