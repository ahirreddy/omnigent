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
    addSubviews([list, plan, navigation])
    plan.sizeDidChange = { [weak self] in self?.requestLayout() }
    configurePlatform()
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { controller.saveReadingPlace() }
      setShown(attached && !context.isTabContentHidden)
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
      (current.isLoadingHistory, current.historyReads, current.hasMoreHistory) = (
        page.isLoading, page.reads, page.hasMore
      )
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
    setCodeWrapSaver { defaults.set($0, forKey: codeBlockWordWrapKey) }
    wrapsObserver = NativeDefaultsObservation(defaults) { [weak self] in self?.preferenceChanged() }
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
      state: state, liveRows: liveRows, pacer: pacer, layout: rowsLayout, controller: controller,
      actions: actions, rail: rail, keys: keys, isCLI: cli)
    self.inputs = inputs
    wireController(state, liveRows: liveRows)
    updates.update(inputs, environment: context)
    setShown(!context.isTabContentHidden)
    if !cli, let section = state.section("todos"), !section.details.isEmpty {
      let current = PlanCard(section: section)
      if sessionChanged { plan.content = nil }
      plan.apply(
        update: { current.update($0, in: context) }, make: { current.makeView(in: context) })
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
      x: rect.minX, y: top + height, width: rect.width, height: max(0, rect.height - top - height))
    list.place(in: remaining)
    navigation.place(in: remaining)
    placePlatformOverlays(in: remaining)
    let rtl = context.isRightToLeft
    let left = context.hasDeviceHinge ? 0 : edges.left
    let right = context.hasDeviceHinge ? 0 : edges.right
    controller.setInsets(
      ContentInsets(
        top: max(0, edges.top - remaining.minY), leading: rtl ? right : left, bottom: edges.bottom,
        trailing: rtl ? left : right))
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
      (state.rows, state.revision) = (displayed.rows, displayed.revision)
    } else {
      (state.rows, state.revision) = ([], 0)
    }
    let rows = content.rows(for: state)
    let request = TranscriptMessageFocus(
      state: state, pages: content.actions.loadOlder != nil,
      locate: content.locator(for: state, rows: rows),
      readRows: { [liveRows = content.liveRows, state = content.state] in
        liveRows?.read() ?? (rows: state.rows, revision: state.revision)
      }, loadOlder: { [actions = content.actions] in actions.loadOlder?() },
      show: { [weak controller] in controller?.show($0, at: .center) })
    if focusRequest == nil { focusRequest = request }
    focusRequest?.update(request, focus: focus)
  }
  private func updateNavigation() {
    guard let inputs else { return }
    let state = inputs.state
    let rail = TurnRail(
      model: rail,
      jump: { [weak self, focus = context.transcriptFocus] id in
        focus?.flash(id)
        self?.jumpToTurn(id)
      }, preview: { [weak controller] id in controller?.model.responsePreview(after: id) ?? "" },
      loadOlder: { [weak controller] in controller?.requestOlder() })
    applyNavigation(
      rail: rail, hasMore: state.hasMoreHistory && inputs.actions.loadOlder != nil,
      isLoading: state.isLoadingHistory)
  }
  private func wireController(_ state: ConversationViewState, liveRows: LiveTranscriptRows?) {
    let focus = context.transcriptFocus
    controller.readingPlace = context.transcriptReadingPlace
    controller.linkedMessageID = { [focus, session = state.header.id] in
      focus?.messageID(in: session)
    }
    wirePlatformController(reduceMotion: context.accessibilityReduceMotion)
    controller.sourceTopRow = { [liveRows, state] in (liveRows?.read().rows ?? state.rows).first?.id
    }
    (controller.holdRows, controller.releaseRows) = (
      { [pacer] in pacer.hold() }, { [pacer] in pacer.release() }
    )
    controller.showPill = { [pill] in if pill.pill != $0 { pill.pill = $0 } }
    controller.visibleRowsChanged = { [rail] rows, visible in
      if rail.turns.count >= 2 { rail.setActive(in: rows, visible: visible) }
    }
  }
}
@MainActor @Observable final class TranscriptTablePill { var pill = TranscriptFollow.Pill() }
@MainActor @Observable final class TranscriptTableKeys {
  var hasUserMessages = false
  struct Displayed: Equatable {
    let session: String
    let revision: UInt64
  }
  var focusedRevision: Displayed?
}
@MainActor @Observable final class TranscriptTableViewport {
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

/// The last viewport of one conversation tab in this window.
@MainActor public final class TranscriptReadingPlace {
  /// Creates a tab with no saved position.
  public init() {}
  fileprivate enum Position {
    case end
    case earlier(row: String, into: CGFloat, scrollOffset: CGFloat)
  }
  fileprivate var saved: (session: String, position: Position)?
}
extension NativeViewContext {
  var transcriptTableViewport: TranscriptTableViewport? {
    get { self[ViewportKey.self] }
    set { self[ViewportKey.self] = newValue }
  }
  /// The tab owns its reading position while its transcript is unmounted.
  public var transcriptReadingPlace: TranscriptReadingPlace? {
    get { self[ReadingPlaceKey.self] }
    set { self[ReadingPlaceKey.self] = newValue }
  }
  private enum ViewportKey: NativeContextKey {
    static let defaultValue: TranscriptTableViewport? = nil
  }
  private enum ReadingPlaceKey: NativeContextKey {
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
  var maximumOffset: CGFloat {
    max(minimumOffset, listContentHeight + insets.bottom - viewportBoundsHeight)
  }
  var isNearBottom: Bool { maximumOffset - currentScrollOffset <= Self.bottomReach }
  var visibleRowIDs: [String] {
    visibleRange.filter { model.ids.indices.contains($0) }.map { model.ids[$0] }
  }
  var sourceTopRowID: String? { sourceTopRow() }
  func record(_ height: CGFloat, at index: Int) -> Bool {
    measurements += 1
    return model.record(height, at: index)
  }
  func keepReader(_ anchor: ReadingAnchor?, isNewOutput: Bool, keepsViewport: Bool = false) {
    if isNewOutput ? follow.contentChanged() : follow.layoutGrew() {
      pinBottom()
    } else {
      restoreForReader(anchor, keepsViewport: keepsViewport)
    }
  }
  func noteHeights(_ indexes: IndexSet, proportionally: Bool = false) {
    guard !indexes.isEmpty else { return }
    let anchor = readingAnchor()
    noteHeightsInPlace(indexes)
    if follow.layoutGrew() {
      pinBottom()
    } else {
      restoreAfterGrowth(anchor, proportionally: proportionally)
    }
  }
  func scheduleRemeasure(_ row: any TranscriptNativeRowProtocol) {
    guard !ignoresRemeasure else { return }
    pendingRows[ObjectIdentifier(row)] = row
    guard !awaitsRemeasure else { return }
    awaitsRemeasure = true
    MainRunLoop.onMain { [weak self] in self?.remeasurePending() }
  }
  func remeasurePending() {
    awaitsRemeasure = false
    let rows = pendingRows.values
    pendingRows = [:]
    var noted = IndexSet()
    for row in rows {
      guard let shown = row.shown, let index = model.index(of: shown.id),
        shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5
      else { continue }
      if remeasureRow(row, at: index) { noted.insert(index) }
    }
    noteHeights(noted)
  }
  func rowsNeedingMeasure(in range: Range<Int>, upward: Bool = false) -> [Int] {
    let rows = range.filter { model.rows.indices.contains($0) && model.needsMeasure(at: $0) }
    return upward ? rows.reversed() : rows
  }
  func resetSession(_ id: String) {
    sessionID = id
    follow.reset()
    (needsFraming, pendingShow) = (true, nil)
    historyPrefetch = TranscriptHistoryPrefetch()
    position.reset()
    disclosures.reset()
  }
  func prewarmBuckets(
    in rows: Range<Int>, upward: Bool, scrolling: Bool,
    message: (Int) -> TranscriptTableTextMessage?, position: (Int) -> Double
  ) -> (
    answers: (texts: [String], positions: [Double]), prompts: (texts: [String], positions: [Double])
  ) {
    if scrolling { prewarmed.move(to: rows, in: model) }
    var answers: (texts: [String], positions: [Double]) = ([], [])
    var prompts: (texts: [String], positions: [Double]) = ([], [])
    for index in upward ? Array(rows.reversed()) : Array(rows)
    where model.rows.indices.contains(index) {
      guard let message = message(index) else { continue }
      let place = position(index)
      if message.role == .answer {
        answers.texts.append(message.markdown)
        answers.positions.append(place)
      } else {
        prompts.texts.append(message.markdown)
        prompts.positions.append(place)
      }
    }
    return (answers, prompts)
  }
  func didScrollViewport() {
    scrollFeed.moved(to: currentScrollOffset + insets.top)
    follow.geometryChanged(isNearBottom: isNearBottom)
    checkOlderHistory()
    reportVisibleRows()
  }
  func measureEnd() {
    noteHeightsInPlace(
      measureSpan(from: model.rows.count - 1, step: -1, distance: viewportBoundsHeight * 1.5))
  }
  func finishUpdate(
    previous: ConversationViewState?, state: ConversationViewState, change: TranscriptTableChange
  ) {
    if previous?.header.id == state.header.id, previous?.rows.first?.id != state.rows.first?.id {
      firstRowChanged()
    }
    if let pendingShow, model.index(of: pendingShow.id) != nil {
      show(pendingShow.id, at: pendingShow.placement)
    }
    checkOlderHistory()
    reportVisibleRows(force: change.orderChanged)
    if change.orderChanged { schedulePrefetch() }
  }
  func finishScrollPhase(_ isScrolling: Bool) {
    scrollFeed.phaseChanged(isScrolling)
    if follow.scrollPhaseChanged(isUserScrolling: isScrolling) { pinBottom() }
    if isScrolling {
      prefetchGeneration += 1
      prefetchCursor = nil
    } else {
      didFinishScrollPhase()
      schedulePrefetch()
    }
  }
  func show(_ id: String, at placement: Placement, animated: Bool = false) {
    prepareShow()
    needsFraming = false
    guard let index = model.index(of: id), canFrameLinkedMessage else {
      pendingShow = (id, placement)
      return
    }
    pendingShow = nil
    follow.readEarlier()
    noteHeightsInPlace(measureSpan(from: max(0, index - 1), step: 1, distance: visibleHeight * 1.5))
    moveToShownRow(id: id, index: index, placement: placement, animated: animated)
    reportVisibleRows()
  }
  func step(_ direction: TranscriptNavigation.Direction) {
    prepareShow()
    guard let target = model.rows.userMessage(direction, from: visibleRange) else {
      if direction == .previous { stepBeforeStart() } else { stepToLatest() }
      return
    }
    show(target, at: .top, animated: animatesStep)
  }
  func watchFlash() {
    guard !flashObserver.isActive, let focus = environment.values?.transcriptFocus else { return }
    let flashed = flashObserver.track {
      focus.flashedRowID
    } onChange: { [weak self] in
      self?.watchFlash()
    }
    notifyFlash(flashed)
  }
  func schedulePill() {
    guard !awaitsPill else { return }
    awaitsPill = true
    MainRunLoop.onMain { [weak self] in
      guard let self else { return }
      awaitsPill = false
      showPill(follow.pill)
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
    MainRunLoop.onMain { [weak self] in
      guard let self else { return }
      awaitsVisibleReport = false
      visibleRowsChanged(model.rowIndex, visibleRange)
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
  @discardableResult func frameLinkedMessage() -> Bool {
    guard let message = linkedMessageID(), state?.isHydrating == false, visibleHeight > 0,
      let id = locateMessage(message), let index = model.index(of: id), canFrameLinkedMessage
    else { return false }
    placeOpeningRow(index, id: id, offset: nil)
    return true
  }
  func cancelSeekingTop() {
    guard position.seeksTop else { return }
    position.endSeekingTop()
    releaseRows()
  }
  func jumpToTop() {
    guard !position.seeksTop else { return }
    prepareJumpToTop()
    follow.readEarlier()
    (needsFraming, pendingShow) = (false, nil)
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
    (position.awaitsPage, position.topBeforePage) = (true, sourceTopRowID)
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
  func firstRowChanged() { if position.seeksTop { arriveAtTop() } }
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
      setAccessibilityCustomActions([
        NSAccessibilityCustomAction(name: "Jump to the first message") { [weak self] in
          self?.controller.jumpToTop()
          return true
        }
      ])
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
        isLoading: isLoading, first: { [weak controller] in controller?.jumpToTop() },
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
    fileprivate var ignoresRemeasure: Bool { isMeasuring }
    fileprivate var animatesStep: Bool { true }
    fileprivate func rowMinY(at index: Int) -> CGFloat { tableView.rect(ofRow: index).minY }
    fileprivate func moveToOffset(_ offset: CGFloat) { move(to: offset) }
    fileprivate func restoreForReader(_ anchor: ReadingAnchor?, keepsViewport: Bool) {
      if activeJump == nil { restore(anchor, keepsViewport: keepsViewport) }
    }
    fileprivate func restoreAfterGrowth(_ anchor: ReadingAnchor?, proportionally _: Bool) {
      restore(anchor)
    }
    fileprivate func remeasureRow(_ cell: any TranscriptTableCell, at index: Int) -> Bool {
      isMeasuring = true
      let height = measuredHeight(of: cell, at: index)
      isMeasuring = false
      return record(height, at: index)
    }
    fileprivate func didFinishScrollPhase() {
      tableView.enumerateAvailableRowViews { row, _ in
        if row.numberOfColumns > 0 { (row.view(atColumn: 0) as? TranscriptTableTextCell)?.settle() }
      }
    }
    fileprivate func prepareShow() {}
    fileprivate func moveToShownRow(id: String, index: Int, placement: Placement, animated: Bool) {
      let target: @MainActor () -> CGFloat = { [weak self] in
        guard let self else { return 0 }
        let rect = tableView.rect(ofRow: model.index(of: id) ?? index)
        return placement == .top
          ? rect.minY - insets.top : rect.midY - insets.top - visibleHeight / 2
      }
      if animated {
        jump(to: target)
      } else {
        cancelJump()
        move(to: target())
      }
    }
    fileprivate func stepBeforeStart() { loadOlderPage() }
    fileprivate func stepToLatest() { jumpToLatest(animated: true) }
    fileprivate func notifyFlash(_ id: String?) {
      tableView.enumerateAvailableRowViews { rowView, _ in
        guard rowView.numberOfColumns > 0 else { return }
        (rowView.view(atColumn: 0) as? any TranscriptFlashRow)?.showFlash(id)
      }
    }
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
        rail: rail, tracker: topTracker, hasMoreHistory: hasMore, isLoading: isLoading,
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
    fileprivate var ignoresRemeasure: Bool { false }
    fileprivate var animatesStep: Bool { false }
    fileprivate func rowMinY(at index: Int) -> CGFloat { offsets.top(of: index) }
    fileprivate func moveToOffset(_ offset: CGFloat) { move(to: offset) }
    fileprivate func restoreForReader(_ anchor: ReadingAnchor?, keepsViewport _: Bool) {
      restore(anchor)
    }
    fileprivate func restoreAfterGrowth(_ anchor: ReadingAnchor?, proportionally: Bool) {
      restore(anchor, proportionally: proportionally)
    }
    fileprivate func remeasureRow(_ host: any TranscriptCollectionRowView, at index: Int) -> Bool {
      let (before, height) = (model.height(at: index), host.idealHeight(at: model.width))
      let changed = record(height, at: index)
      remeasured.append("\(model.rows[index].id): \(before) -> \(height)")
      if remeasured.count > 16 { remeasured.removeFirst() }
      return changed
    }
    fileprivate func didFinishScrollPhase() {}
    fileprivate func prepareShow() { cancelSeekingTop() }
    fileprivate func moveToShownRow(
      id _: String, index: Int, placement: Placement, animated _: Bool
    ) {
      let rect = frame(ofRow: index)
      move(
        to: placement == .top ? rect.minY - insets.top : rect.midY - insets.top - visibleHeight / 2)
    }
    fileprivate func stepBeforeStart() { requestOlder() }
    fileprivate func stepToLatest() { jumpToLatest() }
    fileprivate func notifyFlash(_ id: String?) {
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        (cell.host as? any TranscriptFlashRow)?.showFlash(id)
      }
    }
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
    guard !isEmpty, maxY > minY, maxY > 0, minY < contentHeight, let first = row(at: minY),
      let last = row(at: maxY)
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
    (layoutWidth, hasHinge, dynamicTypeSize, legibilityWeight, appearance) = (
      environment.layoutWidth, environment.hasDeviceHinge, environment.dynamicTypeSize,
      environment.legibilityWeight, environment.transcriptAppearance
    )
  }
}
struct TranscriptTableFoldItemsRoot: TranscriptTablePieceContent {
  var id: String?
  var items: [TranscriptItem]
  var decorations: [String: MessageDecoration]
  var width: CGFloat
  let environment: TranscriptTableEnvironment
  func makeView(reusing previous: NativeView?) -> NativeView {
    WorkedFoldItems(items: items, decorations: decorations).makeView(
      in: environment.values ?? NativeViewContext())
  }
}
struct TranscriptReasoningState {
  let disclosures: TranscriptDisclosures
  private(set) var row: Row?
  private(set) var duration: TimeInterval?
  init(disclosures: TranscriptDisclosures) { self.disclosures = disclosures }
  mutating func show(_ next: Row) { (duration, row) = (disclosures.reasoningDuration(next), next) }
  var isExpanded: Bool {
    row.map { disclosures.madeChoice("reasoning-\($0.id)") ?? $0.isStreaming } ?? false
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
    var markdown = MarkdownView(source, isStreaming: streaming)
    markdown.sharesCodeWrapPreference = true
    return markdown.reusing(previous, in: environment.values ?? NativeViewContext())
  }
}
