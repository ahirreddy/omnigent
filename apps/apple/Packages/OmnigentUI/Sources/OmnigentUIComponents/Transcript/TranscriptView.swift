import OmnigentPlatform
public import SwiftUI

/// The scrolling conversation: messages, grouped tool calls, activities, banners and the live
/// indicator. Rows are lazy and keyed by their stable ids, so thousands of rows scroll smoothly
/// and only visible markdown is parsed.
///
/// It follows the newest row until the user scrolls up; from then on incoming output never moves
/// the reading position and "Jump to latest" offers the way back (``TranscriptFollow``). A
/// message the user sends takes them to the newest row, to follow it again.
public struct TranscriptView: View {
  private let state: ConversationViewState
  private let liveRows: LiveTranscriptRows?
  private let actions: ConversationActions
  private let scrollToLatestRequest: Int

  @State private var scroll = TranscriptScrollState()
  /// The one part of the follow rules the body shows. Opening's framing measures the rows its
  /// render lays out, so it is read here rather than in a view of its own.
  @State private var pill = TranscriptFollow.Pill()
  @State private var layout = TranscriptLayoutMemo()
  @State private var environmentRelay = TranscriptEnvironmentRelay()
  @State private var position = TranscriptReadingPosition()
  @State private var pacer = TranscriptRowsPacer()
  @State private var current: TranscriptCurrentState
  @State private var hasUserMessages = false
  @State private var rail = TurnRailModel()
  @Environment(\.transcriptAppearance) private var appearance
  @Environment(\.transcriptFocus) private var focus
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let bottomID = "transcript-bottom"
  static let topID = "transcript-top"

  /// Creates the transcript.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - actions: Host actions.
  ///   - scrollToLatestRequest: Increment to scroll to the newest row (for example from a menu
  ///     command).
  public init(
    state: ConversationViewState, actions: ConversationActions = ConversationActions(),
    scrollToLatestRequest: Int = 0
  ) {
    self.init(
      state: state, liveRows: nil, actions: actions, scrollToLatestRequest: scrollToLatestRequest)
  }

  /// Creates the transcript.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - liveRows: Reads the rows inside the row list, so a row change re-renders only the list;
  ///     `nil` uses `state.rows`.
  ///   - actions: Host actions.
  ///   - scrollToLatestRequest: Increment to scroll to the newest row.
  init(
    state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
    scrollToLatestRequest: Int
  ) {
    self.state = state
    self.liveRows = liveRows
    self.actions = actions
    self.scrollToLatestRequest = scrollToLatestRequest
    _current = State(initialValue: TranscriptCurrentState(state))
  }

  /// The follow rules; the scroll state publishes only a change of the pill.
  private var follow: TranscriptFollow {
    get { scroll.follow }
    nonmutating set { scroll.follow = newValue }
  }

  /// The rows as the list last showed them, for scroll actions outside a body.
  private var shown: ConversationViewState { current.state }

  /// The transcript.
  public var body: some View {
    let actions = environmentRelay.publish(self.actions)
    ScrollViewReader { proxy in
      ScrollView {
        TranscriptRowsContent(
          state: state, liveRows: liveRows, pacer: pacer, actions: actions, layout: layout,
          current: current, events: rowEvents(proxy), header: historyHeader)
      }
      .safeAreaBar(edge: .top, spacing: 0) {
        // The plan stays pinned above the thread, collapsed, as the web's tracker.
        if !appearance.isCLI, let todos = state.section("todos"), !todos.details.isEmpty {
          PlanCard(section: todos)
            .transcriptColumn()
            .padding(.top, Theme.Spacing.small)
        }
      }
      .modifier(
        TranscriptEnvironment(
          relay: environmentRelay, publications: environmentRelay.publications, scroll: scroll)
      )
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .modifier(ScrollEdgeWatch(scroll: scroll))
      .modifier(EndByEdge(scroll: scroll))
      .scrollDismissesKeyboard(.interactively)
      .onScrollPhaseChange { _, phase in
        let scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        if scrolling || follow.isUserScrolling { scroll.readerMoved() }
        scroll.settleFollow()
        if follow.scrollPhaseChanged(isUserScrolling: scrolling) {
          proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
      }
      // Following responds to both output and late-sizing rows.
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        geometry.contentSize.height
      } action: { previous, current in
        scroll.probe("transcript content height", "\(previous) -> \(current), \(follow)")
        if scroll.contentHeightChanged(current, from: previous) {
          proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
      }
      // Keep the newest rows visible when the composer or keyboard grows.
      .onScrollGeometryChange(for: CGFloat.self) {
        $0.contentInsets.bottom
      } action: { old, new in
        scroll.probe("transcript dock inset", "\(old) -> \(new)")
        if scroll.dockChanged(new, from: old) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
      }
      .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
        scroll.probe("transcript visible rows", "\(ids.count): \(ids.prefix(3)) ...")
        position.visible = Set(ids)
        if position.awaitsPage, !position.seeksTop, position.topBeforePage == sourceTopRowID {
          position.prependAnchor = readingAnchor()
        }
        updateActiveTurn()
      }
      .onScrollGeometryChange(for: Bool.self) { geometry in
        TranscriptHistoryPrefetch.needsPage(
          distanceToStart: geometry.visibleRect.minY - geometry.contentInsets.top,
          viewportHeight: geometry.visibleRect.height)
      } action: { _, nearStart in
        position.nearHistoryStart = nearStart
        prefetchOlder()
      }
      .onChange(of: state.hasMoreHistory) { _, available in
        if available { prefetchOlder() } else { position.historyPrefetch.requestedTop = nil }
      }
      // The count too: a read that starts and ends between two renders never shows as loading.
      .onChange(of: HistoryRead(isLoading: state.isLoadingHistory, ended: state.historyReads)) {
        if !$1.isLoading { olderHistoryEnded(proxy) }
      }
      .onChange(of: scrollToLatestRequest) { _, _ in jumpToLatest(proxy) }
      // The reader's own send takes them to the latest, wherever they were reading.
      .onChange(of: TranscriptSends(state)) { previous, latest in
        if latest.hasNewSend(since: previous), scroll.userSent() { jumpToLatest(proxy) }
      }
      .task(id: state.header.id) {
        follow.reset()
        scroll.sessionOpened()
        position.reset()
        pacer.release()
        // Lazy rows size themselves after the first layout; anchor once they have.
        await Task.yield()
        await frameLatestTurn(proxy)
        prefetchOlder()
      }
      .modifier(
        MessageNavigationKeys(
          isEnabled: hasUserMessages,
          previous: { step(.previous, proxy) }, next: { step(.next, proxy) })
      )
      .modifier(
        JumpToTopReveal(
          hasMoreHistory: state.hasMoreHistory && actions.loadOlder != nil,
          isLoading: state.isLoadingHistory, jump: { jumpToTop(proxy) })
      )
      .transcriptSelectionPopup(reply: actions.replyWithSelection, ask: actions.askInSideChat)
      // Register the transcript's observers before the rail's own scroll view.
      .modifier(turnRail(proxy))
      .overlay(alignment: .bottom) {
        if pill.isShown {
          JumpToLatestPill(pill: pill) { jumpToLatest(proxy) }
            .padding(.bottom, Theme.Spacing.medium)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
      }
    }
    .background { if appearance.isCLI { CLICanvas() } }
    .cliPalette()
    .accessibilityIdentifier("transcript-\(state.header.id)")
    .countsRenders("transcript")
  }

  /// The row list's changes, acted on here.
  private func rowEvents(_ proxy: ScrollViewProxy) -> TranscriptRowEvents {
    // Rows reporting the reading anchor restore it through this body's proxy.
    scroll.scrollToRow = { proxy.scrollTo($0, anchor: $1) }
    scroll.showPill = { if pill != $0 { pill = $0 } }
    scroll.rowOrder = { layout.entries(for: shown).map(\.id) }
    return TranscriptRowEvents(
      revisionChanged: {
        scroll.contentChanged()
        _ = follow.contentChanged()
      },
      firstRowChanged: { previous in
        holdReadingPosition(proxy, previousTop: previous)
        prefetchOlder()
      },
      hasUserMessagesChanged: { hasUser in
        if hasUserMessages != hasUser { hasUserMessages = hasUser }
      },
      turnsChanged: { turns in
        rail.setTurns(turns)
        updateActiveTurn()
      }, loadOlder: loadOlder, showMessage: { showLinkedMessage($0, proxy) })
  }

  @ViewBuilder private var historyHeader: some View {
    if state.isLoadingHistory {
      HStack {
        Spacer()
        LoadingCaption(title: "Loading earlier messages\u{2026}").controlSize(.small)
        Spacer()
      }
      .accessibilityIdentifier("history-loading")
    } else if state.hasMoreHistory, actions.loadOlder != nil {
      HStack {
        Spacer()
        Button("Load earlier messages", systemImage: "clock.arrow.circlepath") { loadOlder() }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("load-older-messages")
        Spacer()
      }
    }
  }

  /// The first loaded row, read from the source: the list shows its rows a tick later.
  private var sourceTopRowID: String? { (liveRows?.read().rows ?? state.rows).first?.id }

  /// Older rows landed above: put the row that was on top back at the top.
  private func holdReadingPosition(_ proxy: ScrollViewProxy, previousTop: String?) {
    scroll.firstRowChanged()
    if position.seeksTop {
      arriveAtTop(proxy)
      return
    }
    let previous =
      scroll.isAtTop
      ? previousTop.flatMap { row in
        TranscriptFocus.entryID(forMessage: row, in: layout.entries(for: shown).map(\.segment))
      } : nil
    guard position.awaitsPage || previous != nil else { return }
    position.awaitsPage = false
    if let anchor = previous ?? position.prependAnchor { proxy.scrollTo(anchor, anchor: .top) }
  }

  /// Jump to top pages in the rest of the history first, as the web does.
  private func jumpToTop(_ proxy: ScrollViewProxy) {
    follow.readEarlier()
    scroll.jumped(to: Self.topID)
    if state.hasMoreHistory, actions.loadOlder != nil {
      position.seeksTop = true
      // The list shows the history once it is all read, not page by page above the reader.
      pacer.hold()
      loadOlder()
    } else {
      withAnimation(reduceMotion ? nil : Theme.Motion.animation(.easeOut(duration: 0.25))) {
        proxy.scrollTo(Self.topID, anchor: .top)
      }
    }
  }

  /// A read of older history ended. Jump to top keeps paging while pages add rows; a failed or
  /// empty page stops it where it is. The page's rows may reach the list before or after this.
  private func olderHistoryEnded(_ proxy: ScrollViewProxy) {
    let hasMore = state.hasMoreHistory && actions.loadOlder != nil
    switch position.pageEnded(sourceTop: sourceTopRowID, hasMore: hasMore) {
    case .settled: prefetchOlder()
    case .readNext: loadOlder()
    case .arrive:
      pacer.release()
      arriveAtTop(proxy)
    }
  }

  /// Ends Jump to top at the first row, once the list shows the rows that were read.
  private func arriveAtTop(_ proxy: ScrollViewProxy) {
    guard position.arrivesAtTop, shown.rows.first?.id == sourceTopRowID else { return }
    position.endSeekingTop()
    proxy.scrollTo(Self.topID, anchor: .top)
  }

  /// Moves to the previous or next user message. With none above, older history loads; with
  /// none below, the newest row shows.
  private func step(_ direction: TranscriptNavigation.Direction, _ proxy: ScrollViewProxy) {
    let entries = layout.entries(for: shown)
    let target = TranscriptNavigation.target(
      direction, order: entries.map(\.id),
      userMessages: TranscriptNavigation.userMessages(entries), visible: position.visible)
    guard let target else {
      if direction == .previous { loadOlder() } else { jumpToLatest(proxy) }
      return
    }
    follow.readEarlier()
    scroll.jumped(to: target)
    withAnimation(reduceMotion ? nil : Theme.Motion.animation(.easeOut(duration: 0.25))) {
      proxy.scrollTo(target, anchor: .top)
    }
  }

  private func jumpToLatest(_ proxy: ScrollViewProxy) {
    follow.jumpToLatest()
    scroll.jumped(to: Self.bottomID)
    withAnimation(reduceMotion ? nil : Theme.Motion.animation(.easeOut(duration: 0.25))) {
      proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }
  }
}

extension TranscriptView {
  /// The transcript after turn folding.
  static func segments(for state: ConversationViewState) -> [TurnSegment] {
    var toolRuns = ToolRunPresentation()
    return toolRuns.segments(
      for: state.rows, timestamps: state.timestamps, isRunning: state.header.status == .running)
  }

  /// Asks for the page above the loaded rows, remembering the top row to keep in place.
  private func loadOlder() {
    guard state.hasMoreHistory, !state.isLoadingHistory, let loadOlder = actions.loadOlder else {
      return
    }
    position.prependAnchor = readingAnchor()
    position.awaitsPage = true
    position.topBeforePage = sourceTopRowID
    position.historyPrefetch.requestedTop = sourceTopRowID
    loadOlder()
  }

  private func readingAnchor() -> String? {
    guard !follow.follows else { return nil }
    return layout.entries(for: shown).first { position.visible.contains($0.id) }?.id
  }

  private func prefetchOlder() {
    guard !scroll.isHidden, scroll.rowWidth.passage == nil, !position.seeksTop,
      !position.awaitsPage,
      focus?.messageID(in: state.header.id) == nil,
      !state.isHydrating, !state.isLoadingHistory, state.hasMoreHistory, actions.loadOlder != nil,
      position.historyPrefetch.shouldRead(
        nearStart: position.nearHistoryStart, firstRow: sourceTopRowID)
    else { return }
    loadOlder()
  }

  /// The turn rail at the leading edge: a tick scrolls to its turn and flashes it.
  private func turnRail(_ proxy: ScrollViewProxy) -> TurnRailOverlay {
    TurnRailOverlay(
      model: rail,
      jump: { id in
        follow.readEarlier()
        scroll.jumped(to: id)
        focus?.flash(id)
        withAnimation(reduceMotion ? nil : Theme.Motion.animation(.easeOut(duration: 0.25))) {
          proxy.scrollTo(id, anchor: .top)
        }
      },
      preview: { TurnRailModel.responsePreview(after: $0, in: layout.entries(for: shown)) },
      loadOlder: loadOlder)
  }

  /// Marks the turn owning the middle of the screen on the rail (only while it shows). Rows
  /// scrolling in and out cost the rows on screen: the order is the layout's kept array.
  private func updateActiveTurn() {
    guard rail.turns.count >= 2 else { return }
    rail.setActive(
      order: layout.rowIDs(for: shown, isCLI: appearance.isCLI), visible: position.visible)
  }

  /// Scrolls to the row a `?message=` link points at; a page still landing must not put the old
  /// top row back.
  private func showLinkedMessage(_ target: String, _ proxy: ScrollViewProxy) {
    position.prependAnchor = nil
    follow.readEarlier()
    scroll.jumped(to: target)
    proxy.scrollTo(target, anchor: .center)
  }

  /// Opening a session frames its latest user message at the top, as the web does, so a long
  /// answer reads from its start. When the turn fits, the transcript keeps following.
  private func frameLatestTurn(_ proxy: ScrollViewProxy) async {
    let entries = layout.entries(for: shown)
    let userMessages = TranscriptNavigation.userMessages(entries)
    guard !appearance.isCLI, let latest = entries.last(where: { userMessages.contains($0.id) })
    else {
      proxy.scrollTo(Self.bottomID, anchor: .bottom)
      return
    }
    follow.frameLatest()
    proxy.scrollTo(latest.id, anchor: .top)
    // A scroll that stays at the end reports nothing, so only time can say the turn fits.
    do {
      try await TranscriptFollow.waitForFrameLanding()
    } catch {
      return  // Cancelled: another session opened, and its own task frames it.
    }
    scroll.settleFollow()
    follow.frameLandingWaitEnded()
  }
}
