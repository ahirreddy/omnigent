import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TranscriptListController = TranscriptTableController
  private typealias NavButtons = MacTranscriptNavigation.Buttons
#else
  import UIKit
  typealias TranscriptListController = TranscriptCollectionController
  private typealias NavButtons = MobileTranscriptNavigation.Buttons
#endif
private typealias Obs = NativeObservation
nonisolated func nowTime() -> CFTimeInterval { CACurrentMediaTime() }
nonisolated enum TrPass: Hashable, Sendable { case pill, vis, rem, met, note, sty, scr }
final class TableTranscriptView: NativeLayoutView {
  private let (ctrl, memo, relay, pacer, rail) = (
    TrList(), TranscriptLayoutMemo(), TranscriptEnvironmentRelay(), TranscriptRowsPacer(),
    TurnRailModel()
  )
  private lazy var updates = TranscriptTableUpdates(controller: ctrl)
  private let (pill, keys, tracker, nav, plan) = (
    TranscriptTablePill(), TranscriptTableKeys(), ScrollTopTracker(), NavButtons(frame: .zero),
    NativeSlot(frame: .zero)
  )
  private let (navWatch, histWatch, focusWatch) = (Obs(), Obs(), Obs())
  private var (focusReq, prev, lastReq, inputs, wrapObs, ctx, wraps) = (
    nil as TranscriptMessageFocus?, nil as ConvState?, nil as Int?,
    nil as TranscriptTableInputs?, nil as NativeDefaultsObservation?, TabCtx(), true
  )
  #if os(macOS)
    private let sel = TranscriptSelectionPopup(frame: .zero)
    private var list: NativeView { ctrl.scrollView }
    private func jumpToLatest() { ctrl.jumpToLatest(animated: true) }
    private func setCodeWrap(_ save: @escaping (Bool) -> Void) {
      ctrl.environment.saveToolCodeWrap = save
    }
    private func publishAppearance() {
      let env = ctrl.environment
      if env.toolCodeWraps != wraps { env.toolCodeWraps = wraps }
      if !ctx.isTabContentHidden { env.values = ctx }
    }
  #else
    private let shade = StatusCornerShade()
    private var list: NativeView { ctrl.collectionView }
    private func jumpToLatest() { ctrl.jumpToLatest() }
    private func setCodeWrap(_ save: @escaping (Bool) -> Void) { ctrl.textStyle.setCodeWrap = save }
    private func publishAppearance() { ctrl.environmentChanged(ctx, wrapsCode: wraps) }
    @objc private func hovered(_ ges: UIHoverGestureRecognizer) {
      let active = ges.state == .began || ges.state == .changed
      tracker.hover(active && ges.location(in: self).y < ScrollTopReveal.band)
    }
    override var keyCommands: [UIKeyCommand] {
      guard keys.hasUserMessages, !ctx.isTabContentHidden else { return [] }
      return [
        (UIKeyCommand.inputUpArrow, #selector(prevMsg)),
        (UIKeyCommand.inputDownArrow, #selector(nextMsg)),
      ].map { UIKeyCommand(input: $0.0, modifierFlags: [.command, .alternate], action: $0.1) }
    }
    @objc private func prevMsg() { ctrl.step(.previous) }
    @objc private func nextMsg() { ctrl.step(.next) }
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([list, plan, nav])
    plan.sizeDidChange = { [weak self] in self?.requestLayout() }
    (ctrl.holdRows, ctrl.releaseRows, ctrl.showPill) = (
      { [pacer] in pacer.hold() }, { [pacer] in pacer.release() },
      { [pill] in if pill.pill != $0 { pill.pill = $0 } }
    )
    ctrl.visibleRowsChanged = { [rail] rows, vis in
      if rail.turns.count >= 2 { rail.setActive(in: rows, visible: vis) }
    }
    #if os(macOS)
      addSubview(sel)
      setAccessibilityCustomActions([
        .init(name: "Jump to the first message") { [weak self] in
          self?.ctrl.jumpToTop()
          return true
        }
      ])
    #else
      (ctrl.scrollFeed.offsetChanged, ctrl.scrollFeed.scrollPhaseChanged) = (
        tracker.scrolled, tracker.phaseChanged
      )
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
      accessibilityCustomActions = [
        .init(name: "Jump to the first message") { [weak self] _ in
          self?.ctrl.jumpToTop()
          return true
        }
      ]
    #endif
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { ctrl.savePlace() }
      let vis = attached && !ctx.isTabContentHidden
      if let inputs, prev == nil || vis != ctrl.isShown { inputs.setShown(vis) }
    }
  }
  isolated deinit {
    #if os(iOS)
      ctrl.dismissQuote()
    #endif
    ctrl.savePlace()
    updates.detach()
  }
  private struct Page: Equatable { let (load, more, reads): (Bool, Bool, Int) }
  func show(
    state: ConvState, liveRows: LiveTranscriptRows?, actions: TrActs,
    scrollToLatestRequest: Int, in context: TabCtx
  ) {
    let acts = relay.publish(actions)
    var vals = relay.context(in: context)
    vals.transcriptDisclosures = ctrl.disclosures
    vals.applyReadingStyle(context.transcriptAppearance, hasHinge: context.hasDeviceHinge)
    #if os(macOS)
      vals.transcriptTableViewport = ctrl.tableViewport
      sel.apply(vals, feed: ctrl.scrollFeed)
      ctrl.animatesJumps = Theme.Motion.isEnabled && !vals.accessibilityReduceMotion
      ctrl.setReadByAssistiveClient(
        vals.accessibilityVoiceOverEnabled || vals.accessibilitySwitchControlEnabled)
    #endif
    let bgColor = vals.transcriptAppearance.isCLI ? vals.cliPalette.canvas.platformColor : nil
    setSurface(background: bgColor)
    identify("transcript-\(state.header.id)")
    let defs = vals.settingsDefaults
    if wrapObs == nil || defs !== ctx.settingsDefaults {
      let read = { defs.object(forKey: codeBlockWordWrapKey) as? Bool ?? true }
      wraps = read()
      setCodeWrap { defs.set($0, forKey: codeBlockWordWrapKey) }
      wrapObs = NativeDefaultsObservation(defs) { [weak self] in
        let next = read()
        guard let self, next != wraps else { return }
        wraps = next
        publishAppearance()
      }
    }
    ctx = vals
    publishAppearance()
    histWatch.bind(
      {
        let cur = liveRows?.applyingHistory(to: state) ?? state
        return Page(load: cur.isLoadingHistory, more: cur.hasMoreHistory, reads: cur.historyReads)
      },
      update: { [weak self] pag in
        var cur = state
        (cur.isLoadingHistory, cur.historyReads, cur.hasMoreHistory) = (
          pag.load, pag.reads, pag.more
        )
        self?.display(cur, liveRows: liveRows, actions: acts, request: scrollToLatestRequest)
      })
  }
  private func display(
    _ state: ConvState, liveRows: LiveTranscriptRows?, actions: TrActs, request: Int
  ) {
    let switched = prev?.header.id != state.header.id
    if switched {
      focusReq = nil
      pacer.release()
    }
    let (cli, focus) = (ctx.transcriptAppearance.isCLI, ctx.transcriptFocus)
    let next = TranscriptTableInputs(
      state: state, liveRows: liveRows, pacer: pacer, layout: memo, controller: ctrl,
      actions: actions, rail: rail, keys: keys, isCLI: cli)
    (inputs, ctrl.readingPlace, ctrl.linkedMessageID, ctrl.sourceTopRow) = (
      next, ctx.transcriptReadingPlace,
      { [focus, sid = state.header.id] in focus?.messageID(in: sid) },
      { [liveRows, state] in (liveRows?.read().rows ?? state.rows).first?.id }
    )
    updates.update(next, environment: ctx)
    let vis = !ctx.isTabContentHidden
    if prev == nil || vis != ctrl.isShown { next.setShown(vis) }
    let todo =
      cli
      ? nil : state.section("todos").flatMap { $0.details.isEmpty ? nil : PlanCard(section: $0) }
    if todo == nil || switched { plan.content = nil }
    if let todo {
      plan.apply(update: { todo.update($0, in: ctx) }, make: { todo.makeView(in: ctx) })
    }
    if let prev, !switched {
      if lastReq != request || TranscriptSends(state).hasNewSend(since: TranscriptSends(prev)) {
        jumpToLatest()
      }
      if !state.isLoadingHistory, prev.isLoadingHistory || prev.historyReads != state.historyReads,
        let cur = ctrl.state
      {
        let more = cur.hasMoreHistory && ctrl.actions.loadOlder != nil
        switch ctrl.position.pageEnded(sourceTop: ctrl.sourceTopRow(), hasMore: more) {
        case .settled: break
        case .readNext: ctrl.loadOlder()
        case .arrive:
          ctrl.releaseRows()
          ctrl.arriveAtTop()
        }
      }
    }
    (prev, lastReq) = (state, request)
    navWatch.observe { [weak self] in self?.updateNavigation() }
    focusWatch.observe { [weak self] in self?.updateFocus() }
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let (rtl, hinge) = (ctx.isRightToLeft, ctx.hasDeviceHinge)
    let met = TranscriptTableTextMetrics(
      width: rect.width, layoutWidth: ctx.layoutWidth,
      maxWidth: ctx.transcriptAppearance.contentWidth.maxWidth, hasHinge: hinge, isRightToLeft: rtl)
    let hgt = plan.contentSizeThatFits(width: met.columnWidth).height
    #if os(macOS)
      let edges = safeAreaInsets
    #else
      var edges = safeAreaInsets
      let corner = hinge ? topCornerOcclusions.max { $0.maxY < $1.maxY } : nil
      shade.show(corner, above: list, in: ctx)
      if let corner { edges.top = max(edges.top, corner.maxY) }
    #endif
    let top = hgt > 0 ? edges.top + Theme.Spacing.small : 0
    let rem = cgRect(rect.minX, top + hgt, rect.width, max(0, rect.height - top - hgt))
    plan.place(in: cgRect(met.columnX, top, met.columnWidth, hgt))
    list.place(in: rem)
    nav.place(in: rem)
    #if os(macOS)
      sel.place(in: rem)
    #endif
    let (lft, rgt) = hinge ? (CGFloat(0), CGFloat(0)) : (edges.left, edges.right)
    ctrl.setInsets(
      ContentInsets(
        top: max(0, edges.top - rem.minY), leading: rtl ? rgt : lft, bottom: edges.bottom,
        trailing: rtl ? lft : rgt))
  }
  private func updateFocus() {
    guard let cur = inputs, let focus = ctx.transcriptFocus,
      focus.messageID(in: cur.state.header.id) != nil
    else {
      focusReq = nil
      return
    }
    _ = cur.keys.focusedRevision
    var state = cur.state
    let shown = ctrl.state.flatMap { $0.header.id == state.header.id ? $0 : nil }
    (state.rows, state.revision) = (shown?.rows ?? [], shown?.revision ?? 0)
    let req = TranscriptMessageFocus(
      state: state, pages: cur.actions.loadOlder != nil,
      locate: cur.locator(for: state, rows: cur.rows(for: state)),
      readRows: { [live = cur.liveRows, src = cur.state] in live?.read() ?? (src.rows, src.revision)
      },
      loadOlder: { [acts = cur.actions] in acts.loadOlder?() },
      show: { [weak ctrl] in ctrl?.show($0, at: .center) })
    focusReq = focusReq ?? req
    focusReq?.update(req, focus: focus)
  }
  private func updateNavigation() {
    guard let inputs else { return }
    let (state, more) = (
      inputs.state, inputs.state.hasMoreHistory && inputs.actions.loadOlder != nil
    )
    let railView = TurnRail(
      model: rail,
      jump: { [weak self, focus = ctx.transcriptFocus] id in
        focus?.flash(id)
        self?.ctrl.show(id, at: .top, animated: true)
      },
      preview: { [weak ctrl] id in ctrl?.model.responsePreview(after: id) ?? "" },
      loadOlder: { [weak ctrl] in ctrl?.requestOlder() })
    let first: @MainActor () -> Void = { [weak ctrl] in ctrl?.jumpToTop() }
    let latest: @MainActor () -> Void = { [weak self] in self?.jumpToLatest() }
    #if os(macOS)
      MacTranscriptNavigation(
        rail: railView, model: pill, feed: ctrl.scrollFeed, keys: keys,
        step: { [weak ctrl] in ctrl?.step($0) }, hasMoreHistory: more,
        isLoading: state.isLoadingHistory, first: first, latest: latest, tracker: tracker
      ).apply(nav, in: ctx)
    #else
      MobileTranscriptNavigation(
        rail: railView, tracker: tracker, hasMoreHistory: more, isLoading: state.isLoadingHistory,
        first: first, pill: pill, keys: keys, previous: { [weak ctrl] in ctrl?.step(.previous) },
        next: { [weak ctrl] in ctrl?.step(.next) }, latest: latest
      ).apply(nav, in: ctx)
    #endif
  }
}
@MainActor @Observable final class TranscriptTablePill { var pill = TrFollow.Pill() }
@MainActor @Observable final class TranscriptTableKeys {
  var hasUserMessages = false
  struct Displayed: Equatable { let (session, revision): (String, UInt64) }
  var focusedRevision: Displayed?
}
@MainActor @Observable final class TranscriptTableViewport {
  private(set) var footer: CGRect?
  func setFooter(_ rect: CGRect?) {
    if let cur = footer, let rect,
      max(abs(cur.minY - rect.minY), abs(cur.height - rect.height), abs(cur.width - rect.width))
        < 0.5
    {
      return
    }
    if rect != nil || footer != nil { footer = rect }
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
    get { self[TypeKey<TranscriptTableViewport>.self] }
    set { self[TypeKey<TranscriptTableViewport>.self] = newValue }
  }
  /// The tab owns its reading position while its transcript is unmounted.
  public var transcriptReadingPlace: TranscriptReadingPlace? {
    get { self[TypeKey<TranscriptReadingPlace>.self] }
    set { self[TypeKey<TranscriptReadingPlace>.self] = newValue }
  }
}
extension TranscriptListController {
  enum Placement { case top, center }
  enum PrefetchStep { case next, stop, wait }
  struct ReadingAnchor: Equatable {
    var id: String
    var offset: CGFloat
    var fraction: CGFloat = 0
  }
  static let (lookahead, prefetchDelay): (CGFloat, TimeInterval) = (0.75, 0.3)
  #if os(macOS)
    var bnd: CGRect { clipView.bounds }
    var offY: CGFloat { clipView.bounds.minY }
    var isSynced: Bool { tableView.numberOfRows == rowCnt }
    fileprivate var canFrameLinked: Bool { true }
    fileprivate var listHeight: CGFloat { contentHeight }
    func rowRect(_ idx: Int) -> CGRect { tableView.rect(ofRow: idx) }
    func rowIndex(at posY: CGFloat) -> Int? {
      let row = tableView.row(at: cgPoint(1, posY))
      return hasRow(row) ? row : nil
    }
    func rowRange(_ top: CGFloat, _ end: CGFloat) -> Range<Int> {
      let rng = tableView.rows(in: cgRect(0, top, wid, max(0, end - top)))
      return rng.location..<(rng.location + rng.length)
    }
    func queuePrefetch() {
      prefetchGen += 1
      let gen = prefetchGen
      after(Self.prefetchDelay) { $0.prefetch(gen) }
    }
    private func restore(_ anc: ReadingAnchor?, prop _: Bool) { restore(anc) }
    private func placeOpeningRow(_ id: String, into off: CGFloat?, fallback: CGFloat? = nil) {
      follow.readEarlier()
      guard let idx = rowOf(id) else {
        if let fallback { move(to: fallback) }
        return
      }
      measureAround(id)
      for _ in 0..<2 {
        let rect = rowRect(idx)
        let tgt = min(
          max(
            (off.map { rect.minY + $0 } ?? (rect.midY - visibleHeight / 2)) - insets.top,
            minimumOffset),
          maximumOffset)
        guard abs(offY - tgt) >= 0.5 else { break }
        move(to: tgt)
      }
    }
  #else
    var bnd: CGRect { collectionView.bounds }
    var offY: CGFloat { collectionView.contentOffset.y }
    var isSynced: Bool { offsets.count == rowCnt }
    fileprivate var canFrameLinked: Bool { isSynced }
    fileprivate var listHeight: CGFloat { offsets.contentHeight }
    func rowRect(_ idx: Int) -> CGRect { frame(ofRow: idx) }
    func rowIndex(at posY: CGFloat) -> Int? { offsets.row(at: posY) }
    func rowRange(_ top: CGFloat, _ end: CGFloat) -> Range<Int> { offsets.rows(from: top, to: end) }
    func probe(_: String, _: @autoclosure () -> String) {}
    func queuePrefetch() {
      (prefetchGen, prewarmDef) = (prefetchGen + 1, [:])
      let (gen, off) = (prefetchGen, offY)
      after(Self.prefetchDelay) { $0.prefetch(gen, from: off) }
    }
    private func placeOpeningRow(_ id: String, into off: CGFloat?, fallback: CGFloat? = nil) {
      follow.readEarlier()
      if rowOf(id) != nil {
        if let off { restore(ReadingAnchor(id: id, offset: off)) } else { show(id, at: .center) }
      } else if let fallback {
        move(to: fallback)
      }
    }
  #endif
  var wid: CGFloat { model.width }
  var rowCnt: Int { model.rows.count }
  var hasRows: Bool { rowCnt > 2 }
  var visibleHeight: CGFloat { max(0, bnd.height - insets.top - insets.bottom) }
  var midY: CGFloat { offY + insets.top + visibleHeight / 2 }
  var minimumOffset: CGFloat { -insets.top }
  var maximumOffset: CGFloat { max(minimumOffset, listHeight + insets.bottom - bnd.height) }
  var isNearBottom: Bool { maximumOffset - offY <= Theme.Spacing.extraLarge + 16 }
  var visibleRowIDs: [String] { visibleRange.filter(hasRow).map(rowID) }
  func hasRow(_ idx: Int) -> Bool { model.rows.indices.contains(idx) }
  func rowID(_ idx: Int) -> String { model.ids[idx] }
  func rowOf(_ id: String) -> Int? { model.index(of: id) }
  func rowVer(_ idx: Int) -> Int { model.version(at: idx) }
  func rowH(_ idx: Int) -> CGFloat { model.height(at: idx) }
  func needsMeas(_ idx: Int) -> Bool { model.needsMeasure(at: idx) }
  func after(_ delay: TimeInterval, _ work: @escaping @MainActor @Sendable (TrList) -> Void) {
    MainRunLoop.onMain(after: delay) { [weak self] in if let self { work(self) } }
  }
  func deferOnce(_ pass: TrPass, _ work: @escaping @MainActor @Sendable (TrList) -> Void) {
    guard passes.insert(pass).inserted else { return }
    MainRunLoop.onMain { [weak self] in if let self, passes.remove(pass) != nil { work(self) } }
  }
  func adjusting<Res>(_ body: () -> Res) -> Res {
    let prev = isAdjusting
    isAdjusting = true
    defer { isAdjusting = prev }
    return body()
  }
  func record(_ hgt: CGFloat, at idx: Int) -> Bool {
    measurements += 1
    return model.record(hgt, at: idx)
  }
  func readingAnchor(atOffset offset: CGFloat? = nil, belowHeader: Bool = false) -> ReadingAnchor? {
    let top = (offset ?? offY) + insets.top
    guard rowCnt > 0, isSynced, let topRow = rowIndex(at: max(0, top)) else { return nil }
    let row = belowHeader && topRow == 0 && rowCnt > 1 ? 1 : topRow
    let into = top - rowRect(row).minY
    #if os(macOS)
      return ReadingAnchor(id: rowID(row), offset: into)
    #else
      let hgt = offsets.height(of: row)
      return ReadingAnchor(id: rowID(row), offset: into, fraction: hgt > 0 ? into / hgt : 0)
    #endif
  }
  func reportVisibleRows(force: Bool = false) {
    guard rowCnt > 0, isSynced else { return }
    let rng = rowRange(offY + insets.top, offY + insets.top + visibleHeight)
    guard force || rng != visibleRange else { return }
    visibleRange = rng
    deferOnce(.vis) { $0.visibleRowsChanged($0.model.rowIndex, $0.visibleRange) }
  }
  @discardableResult func syncWidth() -> Bool {
    let next = bnd.width - insets.left - insets.right
    guard next > 0, model.setWidth(next) else { return false }
    prefetchCur = nil
    #if os(macOS)
      column.width = next
      probe("transcript width", "\(next), \(follow)")
    #else
      prewarmed = .init()
      textStyle.notePrewarms(width: next)
    #endif
    return true
  }
  func keepReader(_ anc: ReadingAnchor?, isNew: Bool, keepVP: Bool = false) {
    if isNew ? follow.contentChanged() : follow.layoutGrew() {
      pinBottom()
      return
    }
    #if os(macOS)
      if curJump == nil { restore(anc, keepsViewport: keepVP) }
    #else
      restore(anc)
    #endif
  }
  func noteHeights(_ idxs: IndexSet, prop: Bool = false) {
    guard !idxs.isEmpty else { return }
    let anc = readingAnchor()
    noteInPlace(idxs)
    if follow.layoutGrew() { pinBottom() } else { restore(anc, prop: prop) }
  }
  func scheduleRemeasure(_ row: any TrRowView) {
    #if os(macOS)
      guard !isMeasuring else { return }
    #endif
    pendingRows[ObjectIdentifier(row)] = row
    deferOnce(.rem) { ctrl in
      let rows = ctrl.pendingRows.values
      ctrl.pendingRows = [:]
      var noted = IndexSet()
      for item in rows {
        guard let shown = item.shown, let idx = ctrl.rowOf(shown.id),
          shown.version == ctrl.rowVer(idx), abs(shown.width - ctrl.wid) < 0.5
        else { continue }
        #if os(macOS)
          let hgt = ctrl.measuringHeight(of: item, at: idx)
        #else
          let hgt = item.idealHeight(at: ctrl.wid)
        #endif
        if ctrl.record(hgt, at: idx) { noted.insert(idx) }
      }
      ctrl.noteHeights(noted)
    }
  }
  func unmeasured(_ top: CGFloat, _ end: CGFloat, upward: Bool = false) -> [Int] {
    let rows = rowRange(top, end).filter { hasRow($0) && needsMeas($0) }
    return upward ? rows.reversed() : rows
  }
  func measureWin(_ top: CGFloat, _ hgt: CGFloat, _ upward: Bool, _ stop: CFTimeInterval)
    -> IndexSet
  {
    var noted = IndexSet(unmeasured(top, top + hgt).filter(measureKeeping))
    guard nowTime() < stop else { return noted }
    let reach = hgt * Self.lookahead
    let (low, end) = upward ? (top - reach, top) : (top + hgt, top + hgt + reach)
    for idx in unmeasured(low, end, upward: upward) {
      guard nowTime() < stop else { break }
      #if os(macOS)
        if measureAhead(idx) { noted.insert(idx) }
      #else
        if !awaitsPrewarm(idx, near: true, track: false), measureKeeping(idx) { noted.insert(idx) }
      #endif
    }
    return noted
  }
  func canPrefetch(_ gen: Int) -> Bool {
    gen == prefetchGen && isShown && !follow.isUserScrolling && wid > 0 && isSynced
  }
  func prefetchRegions() -> (shown: CGRect, reach: CGRect, kept: CGRect) {
    (bnd, bnd.insetBy(dx: 0, dy: -bnd.height * 5), bnd.insetBy(dx: 0, dy: -bnd.height * 1.5))
  }
  func visitPrefetch(
    _ idx: Int, _ reach: CGRect, _ kept: CGRect,
    _ hold: (Int, CGRect, Bool) -> PrefetchStep?
  ) -> (step: PrefetchStep, changed: Bool) {
    let rect = rowRect(idx)
    guard rect.maxY >= reach.minY, rect.minY <= reach.maxY else { return (.stop, false) }
    guard needsMeas(idx) else { return (.next, false) }
    let near = rect.maxY >= kept.minY && rect.minY <= kept.maxY
    if let step = hold(idx, rect, near) { return (step, false) }
    return (.next, near ? measureKeeping(idx) : measureAway(idx))
  }
  func runPrefetch(
    _ start: (above: Int, below: Int), until stop: CFTimeInterval,
    _ visit: (Int) -> PrefetchStep
  ) -> (above: Int, below: Int) {
    var (cur, waits) = (start, false)
    let cnt = rowCnt
    func adv(_ pos: Int, _ delta: Int, _ end: Int) -> Int {
      switch visit(pos) {
      case .next: return pos + delta
      case .stop: return end
      case .wait:
        waits = true
        return pos
      }
    }
    while nowTime() < stop, !waits, cur.above >= 0 || cur.below < cnt {
      if cur.below < cnt { cur.below = adv(cur.below, 1, cnt) }
      if !waits, cur.above >= 0 { cur.above = adv(cur.above, -1, -1) }
    }
    return cur
  }
  func resetSession(_ id: String) {
    (sessionID, needsFraming, pendShow, historyPrefetch) = (id, true, nil, .init())
    follow.reset()
    position.reset()
    disclosures.reset()
  }
  func prewarmMessages(_ rows: Range<Int>, upward: Bool, scroll: Bool, _ msg: (Int) -> TrMsg?) {
    if scroll { prewarmed.move(to: rows, in: model) }
    let ord = upward ? Array(rows.reversed()) : Array(rows)
    let seq = ord.compactMap { idx -> (Bool, String, Double)? in
      guard hasRow(idx), let cur = msg(idx) else { return nil }
      return (cur.role == .answer, cur.markdown, Double(rowRect(idx).midY))
    }
    let (ans, prm) = (seq.filter(\.0), seq.filter { !$0.0 })
    #if os(macOS)
      MessageTextPrewarm.shared.prioritize(ans.map(\.1), at: ans.map(\.2))
      MessageTextPrewarm.prompts.prioritize(prm.map(\.1), at: prm.map(\.2))
    #else
      MessageTextRunPrewarm.answers.prioritize(ans.map(\.1), at: ans.map(\.2))
      MessageTextRunPrewarm.prompts.prioritize(prm.map(\.1), at: prm.map(\.2))
    #endif
  }
  func didScrollViewport() {
    scrollFeed.moved(to: offY + insets.top)
    follow.geometryChanged(isNearBottom: isNearBottom)
    checkOlderHistory()
    reportVisibleRows()
  }
  func measureEnd() { noteInPlace(measureSpan(rowCnt - 1, step: -1, dist: bnd.height * 1.5)) }
  func finishUpdate(prev: ConvState?, state: ConvState, chg: TrChange) {
    if position.seeksTop, prev?.header.id == state.header.id,
      prev?.rows.first?.id != state.rows.first?.id
    {
      arriveAtTop()
    }
    if let tgt = pendShow, rowOf(tgt.id) != nil { show(tgt.id, at: tgt.placement) }
    checkOlderHistory()
    reportVisibleRows(force: chg.orderChanged)
    if chg.orderChanged { queuePrefetch() }
  }
  func finishScrollPhase(_ isScrolling: Bool) {
    scrollFeed.phaseChanged(isScrolling)
    if follow.scrollPhaseChanged(isUserScrolling: isScrolling) { pinBottom() }
    if isScrolling {
      (prefetchGen, prefetchCur) = (prefetchGen + 1, nil)
    } else {
      #if os(macOS)
        eachCell { _, cell in (cell as? TranscriptTableTextCell)?.settle() }
      #endif
      queuePrefetch()
    }
  }
  private func placeOffset(_ rect: CGRect, _ placement: Placement) -> CGFloat {
    (placement == .top ? rect.minY : rect.midY - visibleHeight / 2) - insets.top
  }
  func show(_ id: String, at placement: Placement, animated: Bool = false) {
    #if os(iOS)
      stopSeekingTop()
    #endif
    needsFraming = false
    guard let idx = rowOf(id), canFrameLinked else {
      pendShow = (id, placement)
      return
    }
    pendShow = nil
    follow.readEarlier()
    noteInPlace(measureSpan(max(0, idx - 1), step: 1, dist: visibleHeight * 1.5))
    #if os(macOS)
      let tgt: @MainActor () -> CGFloat = { [weak self] in
        self.map { $0.placeOffset($0.rowRect($0.rowOf(id) ?? idx), placement) } ?? 0
      }
      if animated {
        jump(to: tgt)
      } else {
        cancelJump()
        move(to: tgt())
      }
    #else
      move(to: placeOffset(frame(ofRow: idx), placement))
    #endif
    reportVisibleRows()
  }
  func step(_ dir: TranscriptNavigation.Direction) {
    #if os(iOS)
      stopSeekingTop()
    #endif
    if let tgt = model.rows.userMessage(dir, from: visibleRange) {
      show(tgt, at: .top, animated: true)
      return
    }
    #if os(macOS)
      if dir == .previous { loadOlder() } else { jumpToLatest(animated: true) }
    #else
      if dir == .previous { requestOlder() } else { jumpToLatest() }
    #endif
  }
  func watchFlash() {
    guard !flashObs.isActive, let focus = environment.values?.transcriptFocus else { return }
    let flashed = flashObs.track(
      { focus.flashedRowID }, onChange: { [weak self] in self?.watchFlash() })
    #if os(macOS)
      eachCell { _, cell in (cell as? any TranscriptFlashRow)?.showFlash(flashed) }
    #else
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        (cell.host as? any TranscriptFlashRow)?.showFlash(flashed)
      }
    #endif
  }
  func schedulePill() { deferOnce(.pill) { $0.showPill($0.follow.pill) } }
  func frameIfReady() -> Bool {
    guard needsFraming, hasRows, state?.isHydrating == false, wid > 0, bnd.height > 0,
      canFrameLinked
    else { return false }
    needsFraming = false
    if !frameLinked() {
      switch readingPlace?.saved?.session == sessionID ? readingPlace?.saved?.position : nil {
      case .end:
        follow.jumpToLatest()
        pinBottom()
      case .earlier(let id, let into, let off): placeOpeningRow(id, into: into, fallback: off)
      case nil:
        if let latest = model.rows.openingPrompt(isCLI: isCLI) {
          var noted = IndexSet()
          let origin = rowRect(latest).minY
          for idx in latest..<rowCnt where needsMeas(idx) {
            if measureKeeping(idx) { noted.insert(idx) }
            if rowRect(idx).minY - origin > visibleHeight * 2 { break }
          }
          noteInPlace(noted)
          let top = rowRect(latest).minY
          if listHeight - top <= visibleHeight {
            pinBottom()
          } else {
            follow.frameLatest()
            move(to: top - insets.top)
            follow.frameLandingWaitEnded()
          }
        } else {
          pinBottom()
        }
      }
    }
    checkOlderHistory()
    return true
  }
  func checkOlderHistory() {
    guard let state, state.hasMoreHistory else {
      historyPrefetch.requestedTop = nil
      return
    }
    guard let more = actions.loadOlder, isShown, !needsFraming, linkedMessageID() == nil,
      !state.isHydrating, !state.isLoadingHistory, !position.seeksTop
    else { return }
    let near = TranscriptHistoryPrefetch.needsPage(
      distanceToStart: offY + insets.top, viewportHeight: bnd.height)
    if historyPrefetch.shouldRead(nearStart: near, firstRow: state.rows.first?.id) { more() }
  }
  func requestOlder() {
    guard let state, state.hasMoreHistory, !state.isLoadingHistory else { return }
    historyPrefetch.requestedTop = state.rows.first?.id
    actions.loadOlder?()
  }
  func measureSpan(_ start: Int, step: Int, dist: CGFloat) -> IndexSet {
    var (noted, covered, row) = (IndexSet(), CGFloat(0), start)
    while hasRow(row), covered < dist {
      if needsMeas(row), measureKeeping(row) { noted.insert(row) }
      (covered, row) = (covered + rowH(row), row + step)
    }
    return noted
  }
  func startingCursor() -> (above: Int, below: Int) {
    visibleRange.isEmpty
      ? (rowCnt - 1, rowCnt) : (visibleRange.lowerBound - 1, visibleRange.upperBound)
  }
  func savePlace() {
    guard let readingPlace, let sessionID, isShown, hasRows, !needsFraming,
      state?.isHydrating == false, visibleHeight > 0
    else { return }
    if follow.follows && isNearBottom {
      readingPlace.saved = (sessionID, .end)
    } else if let anc = readingAnchor() {
      readingPlace.saved = (sessionID, .earlier(row: anc.id, into: anc.offset, scrollOffset: offY))
    }
  }
  @discardableResult func frameLinked() -> Bool {
    guard let msg = linkedMessageID(), state?.isHydrating == false, visibleHeight > 0,
      let id = locateMessage(msg), rowOf(id) != nil, canFrameLinked
    else { return false }
    placeOpeningRow(id, into: nil)
    return true
  }
  func stopSeekingTop() {
    guard position.seeksTop else { return }
    position.endSeekingTop()
    releaseRows()
  }
  func jumpToTop() {
    guard !position.seeksTop else { return }
    #if os(macOS)
      cancelJump()
    #else
      collectionView.setContentOffset(collectionView.contentOffset, animated: false)
      isJumpingToEnd = false
    #endif
    follow.readEarlier()
    (needsFraming, pendShow) = (false, nil)
    if let state, state.hasMoreHistory, actions.loadOlder != nil {
      position.seeksTop = true
      holdRows()
      loadOlder()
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
  func loadOlder() {
    guard let state, state.hasMoreHistory, let more = actions.loadOlder else { return }
    let srcTop = sourceTopRow()
    (position.awaitsPage, position.topBeforePage) = (true, srcTop)
    historyPrefetch.requestedTop = srcTop ?? state.rows.first?.id
    if !state.isLoadingHistory { more() }
  }
  func arriveAtTop() {
    guard position.arrivesAtTop, state?.rows.first?.id == sourceTopRow() else { return }
    position.endSeekingTop()
    probe("transcript jump", "top from \(Int(offY))")
    moveToTop()
    reportVisibleRows()
  }
}
nonisolated struct TranscriptRowOffsets: Equatable, Sendable {
  private var (heights, sums) = ([] as [CGFloat], [CGFloat(0)])
  private(set) var contentHeight: CGFloat = 0
  var count: Int { heights.count }
  var isEmpty: Bool { heights.isEmpty }
  mutating func rebuild(count: Int, height: (Int) -> CGFloat) {
    heights = (0..<count).map(height)
    (sums, contentHeight) = ([0] + heights, 0)
    for idx in heights.indices {
      contentHeight += heights[idx]
      let par = idx + 1 + ((idx + 1) & -(idx + 1))
      if par <= count { sums[par] += sums[idx + 1] }
    }
  }
  mutating func replace(_ rem: Range<Int>, with ins: Range<Int>, height: (Int) -> CGFloat) {
    if rem.count == count {
      rebuild(count: ins.count, height: height)
    } else if rem.count == ins.count {
      update(IndexSet(integersIn: ins), height: height)
    } else {
      let pre = rem.lowerBound
      heights.replaceSubrange(rem, with: ins.map(height))
      sums.removeLast(sums.count - pre - 1)
      contentHeight = top(of: pre)
      for idx in pre..<count {
        let beg = idx + 1 - ((idx + 1) & -(idx + 1))
        var (cur, sum) = (idx, heights[idx])
        while cur > beg { (sum, cur) = (sum + sums[cur], cur - (cur & -cur)) }
        sums.append(sum)
        contentHeight += heights[idx]
      }
    }
  }
  mutating func update(_ indexes: IndexSet, height: (Int) -> CGFloat) {
    for idx in indexes where heights.indices.contains(idx) {
      let next = height(idx)
      let delta = next - heights[idx]
      guard delta != 0 else { continue }
      (heights[idx], contentHeight) = (next, contentHeight + delta)
      var slot = idx + 1
      while slot <= count {
        sums[slot] += delta
        slot += slot & -slot
      }
    }
  }
  func top(of idx: Int) -> CGFloat {
    var (slot, total) = (idx, CGFloat(0))
    while slot > 0 { (total, slot) = (total + sums[slot], slot - (slot & -slot)) }
    return total
  }
  func height(of idx: Int) -> CGFloat { heights[idx] }
  func row(at point: CGFloat) -> Int? {
    guard !isEmpty else { return nil }
    var (slot, top, span) = (0, CGFloat(0), 1 << (Int.bitWidth - count.leadingZeroBitCount - 1))
    while span > 0 {
      let next = slot + span
      if next <= count, top + sums[next] <= point { (top, slot) = (top + sums[next], next) }
      span >>= 1
    }
    return min(slot, count - 1)
  }
  func rows(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
    guard !isEmpty, maxY > max(minY, 0), minY < contentHeight, let beg = row(at: minY),
      let end = row(at: maxY)
    else { return 0..<0 }
    return beg..<max(beg, top(of: end) < maxY ? end + 1 : end)
  }
}
struct TranscriptTableMetrics: Equatable {
  let (layoutWidth, hasHinge, dynamicTypeSize, legibilityWeight, appearance):
    (LayoutWidth, Bool, InterfaceTextSize, InterfaceTextWeight?, TranscriptAppearance)
  init(_ env: TabCtx) {
    (layoutWidth, hasHinge, dynamicTypeSize, legibilityWeight, appearance) = (
      env.layoutWidth, env.hasDeviceHinge, env.dynamicTypeSize, env.legibilityWeight,
      env.transcriptAppearance
    )
  }
}
struct TranscriptTableFoldItemsRoot: TranscriptTablePieceContent {
  var (id, items, decorations, width):
    (String?, [TranscriptItem], [String: MessageDecoration], CGFloat)
  let environment: TrEnv
  func makeView(reusing previous: NativeView?) -> NativeView {
    WorkedFoldItems(items: items, decorations: decorations).makeView(
      in: environment.values ?? TabCtx())
  }
}
struct TranscriptReasoningState {
  let disclosures: TranscriptDisclosures
  private(set) var (row, duration) = (nil as Row?, nil as TimeInterval?)
  init(disclosures: TranscriptDisclosures) { self.disclosures = disclosures }
  mutating func show(_ next: Row) { (duration, row) = (disclosures.reasoningDuration(next), next) }
  private var key: String? { row.map { "reasoning-\($0.id)" } }
  var isExpanded: Bool { key.flatMap(disclosures.madeChoice) ?? row?.isStreaming ?? false }
  func toggle() { if let key { disclosures.choice(key).isExpanded = !isExpanded } }
}
struct TranscriptReasoningDetail: TranscriptTablePieceContent {
  let (source, streaming, environment, width): (String, Bool, TrEnv, CGFloat)
  func makeView(reusing previous: NativeView?) -> NativeView {
    var markdown = MarkdownView(source, isStreaming: streaming)
    markdown.sharesCodeWrapPreference = true
    return markdown.reusing(previous, in: environment.values ?? TabCtx())
  }
}
