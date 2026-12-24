import CoreGraphics
import Foundation
import Observation
public import OmnigentPlatform

#if os(macOS) || os(iOS)
  import OmnigentCoreFFI
#endif

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS) || os(iOS)
  #if os(macOS)
    /// The list's AppKit side.
    typealias TranscriptListController = TranscriptTableController
  #else
    /// The list's UIKit side.
    typealias TranscriptListController = TranscriptCollectionController
  #endif

  /// The reusable AppKit and UIKit transcript, including navigation, paging and scroll overlays.
  final class TableTranscriptView: NativeLayoutView {
    private let controller = TranscriptListController()
    private lazy var updates = TranscriptTableUpdates(controller: controller)
    private let rowsLayout = TranscriptLayoutMemo()
    private let environmentRelay = TranscriptEnvironmentRelay()
    private let pacer = TranscriptRowsPacer()
    private let pill = TranscriptTablePill()
    private let rail = TurnRailModel()
    private let keys = TranscriptTableKeys()
    private let topTracker = ScrollTopTracker()
    private let navigationWatch = NativeObservation()
    private let historyWatch = NativeObservation()
    private let focusWatch = NativeObservation()
    private let plan = NativeSlot(frame: .zero)
    private var focusRequest: TranscriptMessageFocus?
    private var previous: ConversationViewState?
    private var latestRequest: Int?
    private var inputs: TranscriptTableInputs?
    private var context = NativeViewContext()
    private var wrapsObserver: NativeDefaultsObservation?
    private var wrapsCode = true

    #if os(macOS)
      private let navigation = MacTranscriptNavigation.Buttons(frame: .zero)
      private let selection = TranscriptSelectionPopup(frame: .zero)
      private var list: NativeView { controller.scrollView }
    #else
      private let navigation = MobileTranscriptNavigation.Buttons(frame: .zero)
      private let cornerShade = StatusCornerShade()
      private var list: NativeView { controller.collectionView }
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      addSubview(plan)
      addSubview(navigation)
      plan.sizeDidChange = { [weak self] in self?.requestLayout() }
      #if os(macOS)
        addSubview(selection)
        let action = NSAccessibilityCustomAction(name: "Jump to the first message") { [weak self] in
          self?.controller.jumpToTop()
          return true
        }
        setAccessibilityCustomActions([action])
      #else
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: "Jump to the first message") { [weak self] _ in
            self?.controller.jumpToTop()
            return true
          }
        ]
      #endif
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        if !attached { self.controller.saveReadingPlace() }
        self.setShown(attached && !self.context.isTabContentHidden)
      }
    }

    isolated deinit {
      #if os(iOS)
        controller.dismissQuote()
      #endif
      controller.saveReadingPlace()
      updates.detach()
    }

    func show(
      state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
      scrollToLatestRequest: Int, in context: NativeViewContext
    ) {
      let actions = environmentRelay.publish(actions)
      var values = environmentRelay.context(in: context)
      values.transcriptDisclosures = controller.disclosures
      values.applyReadingStyle(context.transcriptAppearance, hasHinge: context.hasDeviceHinge)
      #if os(macOS)
        values.transcriptTableViewport = controller.tableViewport
        selection.apply(values, feed: controller.scrollFeed)
        controller.setReadByAssistiveClient(
          values.accessibilityVoiceOverEnabled || values.accessibilitySwitchControlEnabled)
        wantsLayer = true
        layer?.backgroundColor =
          values.transcriptAppearance.isCLI ? values.cliPalette.canvas.platformColor.cgColor : nil
      #else
        backgroundColor =
          values.transcriptAppearance.isCLI ? values.cliPalette.canvas.platformColor : .clear
      #endif
      identify("transcript-\(state.header.id)")
      observeLineWrapping(in: values.settingsDefaults)
      self.context = values
      publishAppearance()
      historyWatch.bind {
        let current = liveRows?.applyingHistory(to: state) ?? state
        return Page(
          isLoading: current.isLoadingHistory, reads: current.historyReads,
          hasMore: current.hasMoreHistory)
      } update: { [weak self] page in
        var current = state
        current.isLoadingHistory = page.isLoading
        current.historyReads = page.reads
        current.hasMoreHistory = page.hasMore
        self?.display(current, liveRows: liveRows, actions: actions, request: scrollToLatestRequest)
      }
    }

    private struct Page: Equatable {
      var isLoading: Bool
      var reads: Int
      var hasMore: Bool
    }

    private func observeLineWrapping(in defaults: UserDefaults) {
      guard wrapsObserver == nil || defaults !== context.settingsDefaults else { return }
      wrapsCode = defaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true
      let save = { (wraps: Bool) in defaults.set(wraps, forKey: codeBlockWordWrapKey) }
      #if os(macOS)
        controller.environment.saveToolCodeWrap = save
      #else
        controller.textStyle.setCodeWrap = save
      #endif
      wrapsObserver = NativeDefaultsObservation(defaults) { [weak self] in
        self?.preferenceChanged()
      }
    }

    private func preferenceChanged() {
      let wraps = context.settingsDefaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true
      guard wraps != wrapsCode else { return }
      wrapsCode = wraps
      publishAppearance()
    }

    private func publishAppearance() {
      #if os(macOS)
        if controller.environment.toolCodeWraps != wrapsCode {
          controller.environment.toolCodeWraps = wrapsCode
        }
        if !context.isTabContentHidden { controller.environment.values = context }
      #else
        controller.environmentChanged(context, wrapsCode: wrapsCode)
      #endif
    }

    private func setShown(_ visible: Bool) {
      guard let inputs, previous == nil || visible != controller.isShown else { return }
      inputs.setShown(visible)
    }

    private func display(
      _ state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
      request: Int
    ) {
      let sessionChanged = previous?.header.id != state.header.id
      if sessionChanged {
        focusRequest = nil
        pacer.release()
      }
      let cli = context.transcriptAppearance.isCLI
      let inputs = TranscriptTableInputs(
        state: state, liveRows: liveRows, pacer: pacer, layout: rowsLayout,
        controller: controller, actions: actions, rail: rail, keys: keys, isCLI: cli)
      self.inputs = inputs
      wireController(state, liveRows: liveRows)
      updates.update(inputs, environment: context)
      setShown(!context.isTabContentHidden)
      if !cli, let section = state.section("todos"), !section.details.isEmpty {
        let current = PlanCard(section: section)
        if let view = plan.content, !sessionChanged {
          current.update(view, in: context)
        } else {
          plan.content = current.makeView(in: context)
        }
      } else {
        plan.content = nil
      }
      if let previous, !sessionChanged {
        if latestRequest != request
          || TranscriptSends(state).hasNewSend(since: TranscriptSends(previous))
        {
          jumpToLatest()
        }
        if !state.isLoadingHistory,
          previous.isLoadingHistory || previous.historyReads != state.historyReads
        {
          controller.olderHistoryEnded()
        }
      }
      previous = state
      latestRequest = request
      navigationWatch.observe { [weak self] in self?.updateNavigation() }
      focusWatch.observe { [weak self] in self?.updateFocus() }
      requestLayout()
    }

    #if os(iOS)
      @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        let active = gesture.state == .began || gesture.state == .changed
        topTracker.hover(active && gesture.location(in: self).y < ScrollTopReveal.band)
      }

      override var keyCommands: [UIKeyCommand] {
        guard keys.hasUserMessages, !context.isTabContentHidden else { return [] }
        return [
          UIKeyCommand(
            input: UIKeyCommand.inputUpArrow, modifierFlags: [.command, .alternate],
            action: #selector(previousMessage)),
          UIKeyCommand(
            input: UIKeyCommand.inputDownArrow, modifierFlags: [.command, .alternate],
            action: #selector(nextMessage)),
        ]
      }
      @objc private func previousMessage() { controller.step(.previous) }
      @objc private func nextMessage() { controller.step(.next) }
    #endif

    override func arrange(in rect: CGRect) {
      let metrics = TranscriptTableTextMetrics(
        width: rect.width, layoutWidth: context.layoutWidth,
        maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
        hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
      let height = plan.contentSizeThatFits(width: metrics.columnWidth).height
      #if os(iOS)
        var edges = safeAreaInsets
        let corner = context.hasDeviceHinge ? topCornerOcclusions.max { $0.maxY < $1.maxY } : nil
        cornerShade.show(corner, above: list, in: context)
        if let corner { edges.top = max(edges.top, corner.maxY) }
      #else
        let edges = safeAreaInsets
      #endif
      let top = height > 0 ? edges.top + Theme.Spacing.small : 0
      plan.place(in: CGRect(x: metrics.columnX, y: top, width: metrics.columnWidth, height: height))
      let area = rect.insetBy(dx: 0, dy: 0)
      let remaining = CGRect(
        x: area.minX, y: top + height, width: area.width,
        height: max(0, area.height - top - height))
      list.place(in: remaining)
      navigation.place(in: remaining)
      #if os(macOS)
        selection.place(in: remaining)
      #endif
      let rtl = context.isRightToLeft
      let left = context.hasDeviceHinge ? 0 : edges.left
      let right = context.hasDeviceHinge ? 0 : edges.right
      controller.setInsets(
        ContentInsets(
          top: max(0, edges.top - remaining.minY), leading: rtl ? right : left,
          bottom: edges.bottom,
          trailing: rtl ? left : right))
    }

  }

  extension TableTranscriptView {
    private func updateFocus() {
      guard let content = inputs, let focus = context.transcriptFocus,
        focus.messageID(in: content.state.header.id) != nil
      else {
        focusRequest = nil
        return
      }
      _ = content.keys.focusedRevision
      var state = content.state
      if let displayed = controller.state, displayed.header.id == state.header.id {
        state.rows = displayed.rows
        state.revision = displayed.revision
      } else {
        state.rows = []
        state.revision = 0
      }
      let rows = content.rows(for: state)
      let request = TranscriptMessageFocus(
        state: state, pages: content.actions.loadOlder != nil,
        locate: content.locator(for: state, rows: rows),
        readRows: { [liveRows = content.liveRows, state = content.state] in
          liveRows?.read() ?? (rows: state.rows, revision: state.revision)
        },
        loadOlder: { [actions = content.actions] in actions.loadOlder?() },
        show: { [weak controller] in controller?.show($0, at: .center) })
      if focusRequest == nil { focusRequest = request }
      focusRequest?.update(request, focus: focus)
    }

    private func updateNavigation() {
      guard let inputs else { return }
      let state = inputs.state
      let hasMore = state.hasMoreHistory && inputs.actions.loadOlder != nil
      let rail = TurnRail(
        model: rail,
        jump: { [weak controller, focus = context.transcriptFocus] id in
          focus?.flash(id)
          #if os(macOS)
            controller?.show(id, at: .top, animated: true)
          #else
            controller?.show(id, at: .top)
          #endif
        },
        preview: { [weak controller] id in controller?.model.responsePreview(after: id) ?? "" },
        loadOlder: { [weak controller] in controller?.requestOlder() })
      #if os(macOS)
        MacTranscriptNavigation(
          rail: rail, model: pill, feed: controller.scrollFeed, keys: keys,
          step: { [weak controller] in controller?.step($0) }, hasMoreHistory: hasMore,
          isLoading: state.isLoadingHistory,
          first: { [weak controller] in controller?.jumpToTop() },
          latest: { [weak self] in self?.jumpToLatest() }, tracker: topTracker
        ).apply(navigation, in: context)
      #else
        MobileTranscriptNavigation(
          rail: rail, tracker: topTracker, hasMoreHistory: hasMore,
          isLoading: state.isLoadingHistory,
          first: { [weak controller] in controller?.jumpToTop() }, pill: pill, keys: keys,
          previous: { [weak controller] in controller?.step(.previous) },
          next: { [weak controller] in controller?.step(.next) },
          latest: { [weak self] in self?.jumpToLatest() }
        ).apply(navigation, in: context)
      #endif
    }

    private func jumpToLatest() {
      #if os(macOS)
        controller.jumpToLatest(animated: true)
      #else
        controller.jumpToLatest()
      #endif
    }

    /// Hands the controller the callbacks that reach this view's state.
    private func wireController(_ state: ConversationViewState, liveRows: LiveTranscriptRows?) {
      let focus = context.transcriptFocus
      let readingPlace = context.transcriptReadingPlace
      let reduceMotion = context.accessibilityReduceMotion
      controller.readingPlace = readingPlace
      controller.linkedMessageID = { [focus, session = state.header.id] in
        focus?.messageID(in: session)
      }
      #if os(macOS)
        controller.animatesJumps = Theme.Motion.isEnabled && !reduceMotion
      #else
        controller.scrollFeed.offsetChanged = topTracker.scrolled
        controller.scrollFeed.scrollPhaseChanged = topTracker.phaseChanged
      #endif
      controller.sourceTopRow = { [liveRows, state] in
        (liveRows?.read().rows ?? state.rows).first?.id
      }
      controller.holdRows = { [pacer] in pacer.hold() }
      controller.releaseRows = { [pacer] in pacer.release() }
      controller.showPill = { [pill] in if pill.pill != $0 { pill.pill = $0 } }
      controller.visibleRowsChanged = { [rail] rows, visible in
        guard rail.turns.count >= 2 else { return }
        rail.setActive(in: rows, visible: visible)
      }
    }
  }

  @MainActor
  @Observable
  final class TranscriptTablePill {
    var pill = TranscriptFollow.Pill()
  }

  /// Whether the transcript has a second user message to move between, read by the message
  /// keys alone.
  @MainActor
  @Observable
  final class TranscriptTableKeys {
    var hasUserMessages = false
    struct Displayed: Equatable {
      let session: String
      let revision: UInt64
    }
    var focusedRevision: Displayed?
  }
#endif

// MARK: - TranscriptTableViewport

/// Tracks the visible part of the final row so ``InlineDecisionVisibility`` can tell which
/// inline request cards are on screen.
@MainActor
@Observable
final class TranscriptTableViewport {
  /// The coordinate space of a table cell, whose origin is its row's top.
  nonisolated static let cellSpace = "transcript-table-cell"

  /// The part of the viewport the bars leave the rows, in the last row's coordinates; `nil`
  /// before the table has laid it out.
  private(set) var footer: CGRect?

  /// Records the viewport over the last row; a move of under half a point changes nothing.
  func setFooter(_ rect: CGRect?) {
    guard let rect else {
      if footer != nil { footer = nil }
      return
    }
    if let footer, abs(footer.minY - rect.minY) < 0.5, abs(footer.height - rect.height) < 0.5,
      abs(footer.width - rect.width) < 0.5
    {
      return
    }
    footer = rect
  }
}

extension NativeViewContext {
  /// The table transcript's viewport over its rows; `nil` in the stack, whose cards read their
  /// scroll view's bounds.
  var transcriptTableViewport: TranscriptTableViewport? {
    get { self[TranscriptTableViewportOption.self] }
    set { self[TranscriptTableViewportOption.self] = newValue }
  }

  private enum TranscriptTableViewportOption: NativeContextKey {
    static let defaultValue: TranscriptTableViewport? = nil
  }
}

// MARK: - TranscriptReadingPlace

/// The last viewport of one conversation tab in this window.
@MainActor
public final class TranscriptReadingPlace {
  /// Creates a tab with no saved position.
  public init() {}

  fileprivate enum Position {
    case end
    case earlier(row: String, into: CGFloat, scrollOffset: CGFloat)
  }

  fileprivate var saved: (session: String, position: Position)?
}

extension NativeViewContext {
  /// The tab owns its reading position while its transcript is unmounted.
  public var transcriptReadingPlace: TranscriptReadingPlace? {
    get { self[TranscriptReadingPlaceOption.self] }
    set { self[TranscriptReadingPlaceOption.self] = newValue }
  }

  private enum TranscriptReadingPlaceOption: NativeContextKey {
    static let defaultValue: TranscriptReadingPlace? = nil
  }
}

#if os(macOS) || os(iOS)
  extension TranscriptListController {
    func saveReadingPlace() {
      guard let readingPlace, let sessionID, isShown, hasRows, !needsFraming,
        state?.isHydrating == false, visibleHeight > 0
      else { return }
      if follow.follows && isNearBottom {
        readingPlace.saved = (sessionID, .end)
      } else if let anchor = readingAnchor() {
        #if os(macOS)
          let offset = clipView.bounds.minY
        #else
          let offset = collectionView.contentOffset.y
        #endif
        readingPlace.saved = (
          sessionID, .earlier(row: anchor.id, into: anchor.offset, scrollOffset: offset)
        )
      }
    }

    /// Picks the initial viewport after hydration, before layout presents the incoming rows.
    func frameOpening() {
      if frameLinkedMessage() { return }
      guard let saved = readingPlace?.saved, saved.session == sessionID else {
        frameLatestTurn()
        return
      }
      switch saved.position {
      case .end:
        follow.jumpToLatest()
        pinBottom()
      case .earlier(let id, let into, let offset):
        if let index = model.index(of: id) {
          placeOpeningRow(index, id: id, offset: into)
        } else {
          follow.readEarlier()
          move(to: offset)
        }
      }
    }

    /// A link into a hidden or rebuilt tab lands before its delayed highlight.
    @discardableResult
    func frameLinkedMessage() -> Bool {
      guard let message = linkedMessageID(), state?.isHydrating == false, visibleHeight > 0,
        let id = locateMessage(message), let index = model.index(of: id)
      else { return false }
      #if os(iOS)
        guard offsets.count == model.rows.count else { return false }
      #endif
      placeOpeningRow(index, id: id, offset: nil)
      return true
    }

    /// Opens at an offset into the row, or centers it for a message link.
    private func placeOpeningRow(_ index: Int, id: String, offset: CGFloat?) {
      follow.readEarlier()
      #if os(macOS)
        measureAround(id)
        // Realizing the incoming cells can move AppKit's clip during the first scroll.
        for _ in 0..<2 {
          let rect = tableView.rect(ofRow: index)
          let top = offset.map { rect.minY + $0 } ?? (rect.midY - visibleHeight / 2)
          let target = min(max(top - insets.top, minimumOffset), maximumOffset)
          guard abs(clipView.bounds.minY - target) >= 0.5 else { break }
          move(to: target)
        }
      #else
        if let offset {
          restore(ReadingAnchor(id: id, offset: offset, fraction: 0))
        } else {
          show(id, at: .center)
        }
      #endif
    }
  }
#endif

// MARK: - Top

#if os(macOS) || os(iOS)
  extension TranscriptListController {
    /// The first row of the history read so far, from the source: the list shows its rows a
    /// tick later.
    var sourceTopRowID: String? { sourceTopRow() }

    /// Jump to top pages in the rest of the history first, as the web does, and shows it once
    /// it is all read, not page by page above the reader.
    func jumpToTop() {
      guard !position.seeksTop else { return }
      #if os(macOS)
        cancelJump()
      #else
        collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        isJumpingToEnd = false
      #endif
      follow.readEarlier()
      needsFraming = false
      pendingShow = nil
      if let state, state.hasMoreHistory, actions.loadOlder != nil {
        position.seeksTop = true
        holdRows()
        loadOlderPage()
      } else {
        #if os(macOS)
          jump(
            to: { [weak self] in self?.minimumOffset ?? 0 },
            arrived: { [weak self] in self?.moveToTop() })
        #else
          moveToTop()
        #endif
      }
    }

    /// Asks for the page above the loaded rows, remembering where the history started.
    func loadOlderPage() {
      guard let state, state.hasMoreHistory, let loadOlder = actions.loadOlder else { return }
      position.awaitsPage = true
      position.topBeforePage = sourceTopRowID
      historyPrefetch.requestedTop = sourceTopRowID ?? state.rows.first?.id
      if !state.isLoadingHistory { loadOlder() }
    }

    /// A read of older history ended. Jump to top keeps paging while pages add rows; a failed
    /// or empty page stops it where it is. The page's rows may reach the list before or after.
    func olderHistoryEnded() {
      guard let state else { return }
      let hasMore = state.hasMoreHistory && actions.loadOlder != nil
      switch position.pageEnded(sourceTop: sourceTopRowID, hasMore: hasMore) {
      case .settled: break
      case .readNext: loadOlderPage()
      case .arrive:
        releaseRows()
        arriveAtTop()
      }
    }

    /// The list's first row changed: Jump to top arrives once the rows read are shown.
    func firstRowChanged() {
      if position.seeksTop { arriveAtTop() }
    }

    /// Ends Jump to top at the first row, once the list shows the rows that were read.
    func arriveAtTop() {
      guard position.arrivesAtTop, state?.rows.first?.id == sourceTopRowID else { return }
      position.endSeekingTop()
      #if os(macOS)
        probe("transcript jump", "top from \(Int(clipView.bounds.minY))")
      #endif
      moveToTop()
      reportVisibleRows()
    }
  }
#endif

// MARK: - TranscriptRowOffsets

/// Row heights and their prefix sums for a single transcript column.
nonisolated struct TranscriptRowOffsets: Equatable, Sendable {
  private var heights: [CGFloat] = []
  /// A Fenwick tree. Each one-based slot sums the rows in its lowest set bit's span.
  private var sums: [CGFloat] = [0]
  private(set) var contentHeight: CGFloat = 0

  var count: Int { heights.count }
  var isEmpty: Bool { heights.isEmpty }

  mutating func rebuild(count: Int, height: (Int) -> CGFloat) {
    heights = (0..<count).map(height)
    sums = [0] + heights
    contentHeight = 0
    for index in heights.indices {
      contentHeight += heights[index]
      let slot = index + 1
      let parent = slot + (slot & -slot)
      if parent <= count { sums[parent] += sums[slot] }
    }
  }

  /// A structural edit keeps the heights already given to the viewport for surviving rows.
  mutating func replace(_ removed: Range<Int>, with inserted: Range<Int>, height: (Int) -> CGFloat)
  {
    if removed.count == count {
      rebuild(count: inserted.count, height: height)
      return
    }
    if removed.count == inserted.count {
      update(IndexSet(integersIn: inserted), height: height)
      return
    }

    let prefix = removed.lowerBound
    heights.replaceSubrange(removed, with: inserted.map(height))
    sums.removeLast(sums.count - prefix - 1)
    contentHeight = top(of: prefix)
    for index in prefix..<count {
      // Sums before the edit still address the same rows. Join their spans up to this row.
      let slot = index + 1
      let start = slot - (slot & -slot)
      var cursor = index
      var sum = heights[index]
      while cursor > start {
        sum += sums[cursor]
        cursor -= cursor & -cursor
      }
      sums.append(sum)
      contentHeight += heights[index]
    }
  }

  /// Only rows with new measurements need another height from the layout model.
  mutating func update(_ indexes: IndexSet, height: (Int) -> CGFloat) {
    for index in indexes where heights.indices.contains(index) {
      let next = height(index)
      let delta = next - heights[index]
      guard delta != 0 else { continue }
      heights[index] = next
      contentHeight += delta
      var slot = index + 1
      while slot <= count {
        sums[slot] += delta
        slot += slot & -slot
      }
    }
  }

  func top(of index: Int) -> CGFloat {
    var slot = index
    var total: CGFloat = 0
    while slot > 0 {
      total += sums[slot]
      slot -= slot & -slot
    }
    return total
  }

  func height(of index: Int) -> CGFloat { heights[index] }

  /// The row under the point, clamped to the nearest row outside the content.
  func row(at point: CGFloat) -> Int? {
    guard !isEmpty else { return nil }
    var slot = 0
    var top: CGFloat = 0
    // Descend through successively smaller spans to find the last top at or before the point.
    var span = 1 << (Int.bitWidth - count.leadingZeroBitCount - 1)
    while span > 0 {
      let next = slot + span
      if next <= count, top + sums[next] <= point {
        top += sums[next]
        slot = next
      }
      span >>= 1
    }
    return min(slot, count - 1)
  }

  /// The rows that reach into `minY..<maxY`, top to bottom.
  func rows(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
    guard !isEmpty, maxY > minY, maxY > 0, minY < contentHeight,
      let first = row(at: minY), let last = row(at: maxY)
    else { return 0..<0 }
    // A row starting exactly at `maxY` does not reach into the range.
    let end = top(of: last) < maxY ? last + 1 : last
    return first..<max(first, end)
  }
}

/// What a row's height depends on besides its content and width: the text's size and weight, and
/// the transcript's appearance (style, text sizes, column). A change measures every row again.
struct TranscriptTableMetrics: Equatable {
  var layoutWidth: LayoutWidth
  var hasHinge: Bool
  var dynamicTypeSize: InterfaceTextSize
  var legibilityWeight: InterfaceTextWeight?
  var appearance: TranscriptAppearance

  init(_ environment: NativeViewContext) {
    layoutWidth = environment.layoutWidth
    hasHinge = environment.hasDeviceHinge
    dynamicTypeSize = environment.dynamicTypeSize
    legibilityWeight = environment.legibilityWeight
    appearance = environment.transcriptAppearance
  }
}

// MARK: - TranscriptFoldItems

#if os(macOS) || os(iOS)
  /// An open fold’s steps, shared by the native transcript cells.
  struct TranscriptTableFoldItemsRoot: TranscriptTablePieceContent {
    var id: String?
    var items: [TranscriptItem]
    var decorations: [String: MessageDecoration]
    var width: CGFloat
    let environment: TranscriptTableEnvironment

    func makeView(reusing previous: NativeView?) -> NativeView {
      let context = environment.values ?? NativeViewContext()
      return WorkedFoldItems(items: items, decorations: decorations).makeView(in: context)
    }
  }
#endif

// MARK: - TranscriptReasoningState

#if os(macOS) || os(iOS)
  /// A native thought disclosure follows its current stream until the reader chooses.
  struct TranscriptReasoningState {
    let disclosures: TranscriptDisclosures
    private(set) var row: Row?
    private(set) var duration: TimeInterval?

    init(disclosures: TranscriptDisclosures) { self.disclosures = disclosures }

    mutating func show(_ next: Row) {
      duration = disclosures.reasoningDuration(next)
      row = next
    }

    var isExpanded: Bool {
      guard let row else { return false }
      return disclosures.madeChoice("reasoning-\(row.id)") ?? row.isStreaming
    }

    func toggle() {
      guard let row else { return }
      disclosures.choice("reasoning-\(row.id)").isExpanded = !isExpanded
    }
  }

  struct TranscriptReasoningDetail: TranscriptTablePieceContent {
    let source: String
    let streaming: Bool
    let environment: TranscriptTableEnvironment
    let width: CGFloat

    func makeView(reusing previous: NativeView?) -> NativeView {
      let context = environment.values ?? NativeViewContext()
      var markdown = MarkdownView(source, isStreaming: streaming)
      markdown.sharesCodeWrapPreference = true
      return markdown.reusing(previous, in: context)
    }
  }
#endif
