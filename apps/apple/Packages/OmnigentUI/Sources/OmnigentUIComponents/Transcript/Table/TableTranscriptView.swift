import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptListController = TranscriptTableController
  private typealias TranscriptNavigationButtons = MacTranscriptNavigation.Buttons
#else
  import UIKit
  typealias TranscriptListController = TranscriptCollectionController
  private typealias TranscriptNavigationButtons = MobileTranscriptNavigation.Buttons
#endif

final class TableTranscriptView: NativeLayoutView {
  fileprivate let controller = TranscriptListController()
  private lazy var updates = TranscriptTableUpdates(controller: controller)
  private let rowsLayout = TranscriptLayoutMemo()
  private let environmentRelay = TranscriptEnvironmentRelay()
  private let pacer = TranscriptRowsPacer()
  fileprivate let pill = TranscriptTablePill()
  private let rail = TurnRailModel()
  fileprivate let keys = TranscriptTableKeys()
  fileprivate let topTracker = ScrollTopTracker()
  private let navigationWatch = NativeObservation()
  private let historyWatch = NativeObservation()
  private let focusWatch = NativeObservation()
  private let plan = NativeSlot(frame: .zero)
  fileprivate let navigation = TranscriptNavigationButtons(frame: .zero)
  private var focusRequest: TranscriptMessageFocus?
  private var previous: ConversationViewState?
  private var latestRequest: Int?
  private var inputs: TranscriptTableInputs?
  fileprivate var context = NativeViewContext()
  private var wrapsObserver: NativeDefaultsObservation?
  fileprivate var wrapsCode = true

  #if os(macOS)
    fileprivate let selection = TranscriptSelectionPopup(frame: .zero)
    fileprivate var list: NativeView { controller.scrollView }
  #else
    fileprivate let cornerShade = StatusCornerShade()
    fileprivate var list: NativeView { controller.collectionView }
    @objc fileprivate func hovered(_ gesture: UIHoverGestureRecognizer) {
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

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    addSubview(plan)
    addSubview(navigation)
    plan.sizeDidChange = { [weak self] in self?.requestLayout() }
    configurePlatform()
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { self.controller.saveReadingPlace() }
      self.setShown(attached && !self.context.isTabContentHidden)
    }
  }
  isolated deinit {
    teardownPlatform()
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
    applyPlatformContext(&values)
    setSurface(
      background: values.transcriptAppearance.isCLI ? values.cliPalette.canvas.platformColor : nil)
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
    setCodeWrapSaver { wraps in defaults.set(wraps, forKey: codeBlockWordWrapKey) }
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
    (previous, latestRequest) = (state, request)
    navigationWatch.observe { [weak self] in self?.updateNavigation() }
    focusWatch.observe { [weak self] in self?.updateFocus() }
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let metrics = TranscriptTableTextMetrics(
      width: rect.width, layoutWidth: context.layoutWidth,
      maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
      hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
    let height = plan.contentSizeThatFits(width: metrics.columnWidth).height
    let edges = platformSafeAreaEdges()
    let top = height > 0 ? edges.top + Theme.Spacing.small : 0
    plan.place(in: CGRect(x: metrics.columnX, y: top, width: metrics.columnWidth, height: height))
    let remaining = CGRect(
      x: rect.minX, y: top + height, width: rect.width,
      height: max(0, rect.height - top - height))
    list.place(in: remaining)
    navigation.place(in: remaining)
    placePlatformOverlays(in: remaining)
    let rtl = context.isRightToLeft
    let left = context.hasDeviceHinge ? 0 : edges.left
    let right = context.hasDeviceHinge ? 0 : edges.right
    controller.setInsets(
      ContentInsets(
        top: max(0, edges.top - remaining.minY), leading: rtl ? right : left,
        bottom: edges.bottom, trailing: rtl ? left : right))
  }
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
      jump: { [weak self, focus = context.transcriptFocus] id in
        focus?.flash(id)
        self?.jumpToTurn(id)
      },
      preview: { [weak controller] id in controller?.model.responsePreview(after: id) ?? "" },
      loadOlder: { [weak controller] in controller?.requestOlder() })
    applyNavigation(rail: rail, hasMore: hasMore, isLoading: state.isLoadingHistory)
  }
  private func wireController(_ state: ConversationViewState, liveRows: LiveTranscriptRows?) {
    let focus = context.transcriptFocus
    controller.readingPlace = context.transcriptReadingPlace
    controller.linkedMessageID = { [focus, session = state.header.id] in
      focus?.messageID(in: session)
    }
    wirePlatformController(reduceMotion: context.accessibilityReduceMotion)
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

@MainActor
@Observable
final class TranscriptTableViewport {
  nonisolated static let cellSpace = "transcript-table-cell"
  private(set) var footer: CGRect?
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
  var transcriptTableViewport: TranscriptTableViewport? {
    get { self[TranscriptTableViewportOption.self] }
    set { self[TranscriptTableViewportOption.self] = newValue }
  }

  private enum TranscriptTableViewportOption: NativeContextKey {
    static let defaultValue: TranscriptTableViewport? = nil
  }
}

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

extension TranscriptListController {
  enum Placement {
    case top
    case center
  }
  static var bottomReach: CGFloat { Theme.Spacing.extraLarge + 16 }
  static var lookahead: CGFloat { 0.75 }
  static var lookaheadBudget: CFTimeInterval { 0.003 }
  static var prefetchBudget: CFTimeInterval { 0.004 }
  static var prefetchReach: CGFloat { 5 }
  static var keptReach: CGFloat { 1.5 }
  static var prefetchDelay: TimeInterval { 0.3 }
  static var prewarmWait: TimeInterval { 0.03 }
  static var prewarmPatience: CFTimeInterval { 0.5 }
  static var prewarmReach: CGFloat { 2 }
  var hasRows: Bool { model.rows.count > 2 }
  var visibleHeight: CGFloat { max(0, viewportBoundsHeight - insets.top - insets.bottom) }
  var minimumOffset: CGFloat { -insets.top }
  var isNearBottom: Bool { maximumOffset - currentScrollOffset <= Self.bottomReach }
  var visibleRowIDs: [String] {
    visibleRange.filter { model.ids.indices.contains($0) }.map { model.ids[$0] }
  }
  func schedulePill() {
    guard !awaitsPill else { return }
    awaitsPill = true
    MainRunLoop.perform { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.awaitsPill = false
        self.showPill(self.follow.pill)
      }
    }
  }
  func frameIfReady() -> Bool {
    guard needsFraming, hasRows, state?.isHydrating == false, model.width > 0,
      viewportBoundsHeight > 0, canFrameLinkedMessage
    else { return false }
    needsFraming = false
    frameOpening()
    checkOlderHistory()
    return true
  }
  func checkOlderHistory() {
    guard let state, state.hasMoreHistory else {
      historyPrefetch.requestedTop = nil
      return
    }
    guard isShown, !needsFraming, linkedMessageID() == nil, !state.isHydrating,
      !state.isLoadingHistory, actions.loadOlder != nil, !position.seeksTop
    else { return }
    let near = TranscriptHistoryPrefetch.needsPage(
      distanceToStart: currentScrollOffset + insets.top, viewportHeight: viewportBoundsHeight)
    if historyPrefetch.shouldRead(nearStart: near, firstRow: state.rows.first?.id) {
      actions.loadOlder?()
    }
  }
  func requestOlder() {
    guard let state, state.hasMoreHistory, !state.isLoadingHistory else { return }
    historyPrefetch.requestedTop = state.rows.first?.id
    actions.loadOlder?()
  }
  func publishVisibleRange(_ range: Range<Int>, force: Bool) {
    guard force || range != visibleRange else { return }
    visibleRange = range
    guard !awaitsVisibleReport else { return }
    awaitsVisibleReport = true
    MainRunLoop.perform { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.awaitsVisibleReport = false
        self.visibleRowsChanged(self.model.rowIndex, self.visibleRange)
      }
    }
  }
  func measureSpan(from start: Int, step: Int, distance: CGFloat) -> IndexSet {
    var noted = IndexSet()
    var covered: CGFloat = 0
    var row = start
    while model.rows.indices.contains(row), covered < distance {
      if model.needsMeasure(at: row), measureKeeping(row) { noted.insert(row) }
      covered += model.height(at: row)
      row += step
    }
    return noted
  }
  func frameLatestTurn() {
    guard let latest = model.rows.openingPrompt(isCLI: isCLI) else {
      pinBottom()
      return
    }
    var noted = IndexSet()
    let origin = rowMinY(at: latest)
    for index in latest..<model.rows.count where model.needsMeasure(at: index) {
      if measureKeeping(index) { noted.insert(index) }
      if rowMinY(at: index) - origin > visibleHeight * 2 { break }
    }
    noteHeightsInPlace(noted)
    let top = rowMinY(at: latest)
    if listContentHeight - top <= visibleHeight {
      pinBottom()
    } else {
      follow.frameLatest()
      moveToOffset(top - insets.top)
      follow.frameLandingWaitEnded()
    }
  }
  func startingCursor() -> (above: Int, below: Int) {
    let range = visibleRange.isEmpty ? (model.rows.count..<model.rows.count) : visibleRange
    return (range.lowerBound - 1, range.upperBound)
  }
  func saveReadingPlace() {
    guard let readingPlace, let sessionID, isShown, hasRows, !needsFraming,
      state?.isHydrating == false, visibleHeight > 0
    else { return }
    if follow.follows && isNearBottom {
      readingPlace.saved = (sessionID, .end)
    } else if let anchor = readingAnchor() {
      readingPlace.saved = (
        sessionID, .earlier(row: anchor.id, into: anchor.offset, scrollOffset: currentScrollOffset)
      )
    }
  }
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
  @discardableResult
  func frameLinkedMessage() -> Bool {
    guard let message = linkedMessageID(), state?.isHydrating == false, visibleHeight > 0,
      let id = locateMessage(message), let index = model.index(of: id), canFrameLinkedMessage
    else { return false }
    placeOpeningRow(index, id: id, offset: nil)
    return true
  }
  var sourceTopRowID: String? { sourceTopRow() }
  func jumpToTop() {
    guard !position.seeksTop else { return }
    prepareJumpToTop()
    follow.readEarlier()
    needsFraming = false
    pendingShow = nil
    if let state, state.hasMoreHistory, actions.loadOlder != nil {
      position.seeksTop = true
      holdRows()
      loadOlderPage()
    } else {
      performJumpToTop()
    }
  }
  func loadOlderPage() {
    guard let state, state.hasMoreHistory, let loadOlder = actions.loadOlder else { return }
    position.awaitsPage = true
    position.topBeforePage = sourceTopRowID
    historyPrefetch.requestedTop = sourceTopRowID ?? state.rows.first?.id
    if !state.isLoadingHistory { loadOlder() }
  }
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
  func firstRowChanged() {
    if position.seeksTop { arriveAtTop() }
  }
  func arriveAtTop() {
    guard position.arrivesAtTop, state?.rows.first?.id == sourceTopRowID else { return }
    position.endSeekingTop()
    logArriveAtTop()
    moveToTop()
    reportVisibleRows()
  }
}

#if os(macOS)
  extension TableTranscriptView {
    fileprivate func configurePlatform() {
      addSubview(selection)
      let action = NSAccessibilityCustomAction(name: "Jump to the first message") { [weak self] in
        self?.controller.jumpToTop()
        return true
      }
      setAccessibilityCustomActions([action])
    }
    fileprivate func teardownPlatform() {}
    fileprivate func applyPlatformContext(_ values: inout NativeViewContext) {
      values.transcriptTableViewport = controller.tableViewport
      selection.apply(values, feed: controller.scrollFeed)
      controller.setReadByAssistiveClient(
        values.accessibilityVoiceOverEnabled || values.accessibilitySwitchControlEnabled)
    }
    fileprivate func setCodeWrapSaver(_ save: @escaping (Bool) -> Void) {
      controller.environment.saveToolCodeWrap = save
    }
    fileprivate func publishAppearance() {
      if controller.environment.toolCodeWraps != wrapsCode {
        controller.environment.toolCodeWraps = wrapsCode
      }
      if !context.isTabContentHidden { controller.environment.values = context }
    }
    fileprivate func platformSafeAreaEdges() -> NSEdgeInsets { safeAreaInsets }
    fileprivate func placePlatformOverlays(in rect: CGRect) { selection.place(in: rect) }
    fileprivate func jumpToTurn(_ id: String) { controller.show(id, at: .top, animated: true) }
    fileprivate func jumpToLatest() { controller.jumpToLatest(animated: true) }
    fileprivate func applyNavigation(rail: TurnRail, hasMore: Bool, isLoading: Bool) {
      MacTranscriptNavigation(
        rail: rail, model: pill, feed: controller.scrollFeed, keys: keys,
        step: { [weak controller] in controller?.step($0) }, hasMoreHistory: hasMore,
        isLoading: isLoading,
        first: { [weak controller] in controller?.jumpToTop() },
        latest: { [weak self] in self?.jumpToLatest() }, tracker: topTracker
      ).apply(navigation, in: context)
    }
    fileprivate func wirePlatformController(reduceMotion: Bool) {
      controller.animatesJumps = Theme.Motion.isEnabled && !reduceMotion
    }
  }

  extension TranscriptListController {
    fileprivate var currentScrollOffset: CGFloat { clipView.bounds.minY }
    fileprivate var viewportBoundsHeight: CGFloat { clipView.bounds.height }
    fileprivate var canFrameLinkedMessage: Bool { true }
    fileprivate var listContentHeight: CGFloat { contentHeight }
    fileprivate func rowMinY(at index: Int) -> CGFloat { tableView.rect(ofRow: index).minY }
    fileprivate func moveToOffset(_ offset: CGFloat) { move(to: offset) }
    fileprivate func placeOpeningRow(_ index: Int, id: String, offset: CGFloat?) {
      follow.readEarlier()
      measureAround(id)
      for _ in 0..<2 {
        let rect = tableView.rect(ofRow: index)
        let top = offset.map { rect.minY + $0 } ?? (rect.midY - visibleHeight / 2)
        let target = min(max(top - insets.top, minimumOffset), maximumOffset)
        guard abs(clipView.bounds.minY - target) >= 0.5 else { break }
        move(to: target)
      }
    }
    fileprivate func prepareJumpToTop() { cancelJump() }
    fileprivate func performJumpToTop() {
      jump(
        to: { [weak self] in self?.minimumOffset ?? 0 },
        arrived: { [weak self] in self?.moveToTop() })
    }
    fileprivate func logArriveAtTop() {
      probe("transcript jump", "top from \(Int(clipView.bounds.minY))")
    }
  }
#else
  extension TableTranscriptView {
    fileprivate func configurePlatform() {
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "Jump to the first message") { [weak self] _ in
          self?.controller.jumpToTop()
          return true
        }
      ]
    }
    fileprivate func teardownPlatform() { controller.dismissQuote() }
    fileprivate func applyPlatformContext(_ values: inout NativeViewContext) {}
    fileprivate func setCodeWrapSaver(_ save: @escaping (Bool) -> Void) {
      controller.textStyle.setCodeWrap = save
    }
    fileprivate func publishAppearance() {
      controller.environmentChanged(context, wrapsCode: wrapsCode)
    }
    fileprivate func platformSafeAreaEdges() -> UIEdgeInsets {
      var edges = safeAreaInsets
      let corner = context.hasDeviceHinge ? topCornerOcclusions.max { $0.maxY < $1.maxY } : nil
      cornerShade.show(corner, above: list, in: context)
      if let corner { edges.top = max(edges.top, corner.maxY) }
      return edges
    }
    fileprivate func placePlatformOverlays(in _: CGRect) {}
    fileprivate func jumpToTurn(_ id: String) { controller.show(id, at: .top) }
    fileprivate func jumpToLatest() { controller.jumpToLatest() }
    fileprivate func applyNavigation(rail: TurnRail, hasMore: Bool, isLoading: Bool) {
      MobileTranscriptNavigation(
        rail: rail, tracker: topTracker, hasMoreHistory: hasMore,
        isLoading: isLoading,
        first: { [weak controller] in controller?.jumpToTop() }, pill: pill, keys: keys,
        previous: { [weak controller] in controller?.step(.previous) },
        next: { [weak controller] in controller?.step(.next) },
        latest: { [weak self] in self?.jumpToLatest() }
      ).apply(navigation, in: context)
    }
    fileprivate func wirePlatformController(reduceMotion _: Bool) {
      controller.scrollFeed.offsetChanged = topTracker.scrolled
      controller.scrollFeed.scrollPhaseChanged = topTracker.phaseChanged
    }
  }

  extension TranscriptListController {
    fileprivate var currentScrollOffset: CGFloat { collectionView.contentOffset.y }
    fileprivate var viewportBoundsHeight: CGFloat { collectionView.bounds.height }
    fileprivate var canFrameLinkedMessage: Bool { offsets.count == model.rows.count }
    fileprivate var listContentHeight: CGFloat { offsets.contentHeight }
    fileprivate func rowMinY(at index: Int) -> CGFloat { offsets.top(of: index) }
    fileprivate func moveToOffset(_ offset: CGFloat) { move(to: offset) }
    fileprivate func placeOpeningRow(_ index: Int, id: String, offset: CGFloat?) {
      follow.readEarlier()
      if let offset {
        restore(ReadingAnchor(id: id, offset: offset, fraction: 0))
      } else {
        show(id, at: .center)
      }
    }
    fileprivate func prepareJumpToTop() {
      collectionView.setContentOffset(collectionView.contentOffset, animated: false)
      isJumpingToEnd = false
    }
    fileprivate func performJumpToTop() { moveToTop() }
    fileprivate func logArriveAtTop() {}
  }
#endif

nonisolated struct TranscriptRowOffsets: Equatable, Sendable {
  private var heights: [CGFloat] = []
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
  func row(at point: CGFloat) -> Int? {
    guard !isEmpty else { return nil }
    var slot = 0
    var top: CGFloat = 0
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
  func rows(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
    guard !isEmpty, maxY > minY, maxY > 0, minY < contentHeight,
      let first = row(at: minY), let last = row(at: maxY)
    else { return 0..<0 }
    let end = top(of: last) < maxY ? last + 1 : last
    return first..<max(first, end)
  }
}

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
