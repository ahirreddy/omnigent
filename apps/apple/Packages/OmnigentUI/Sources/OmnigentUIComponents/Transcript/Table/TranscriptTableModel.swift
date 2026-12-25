import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

typealias TrRow = TranscriptTableRow
typealias TrRows = TranscriptTableRows
typealias TrRowKind = TranscriptTableRowKind
typealias TrCellKind = TranscriptTableCellKind
typealias TrChange = TranscriptTableChange
typealias TrMsg = TranscriptTableTextMessage
typealias TrEst = TranscriptRowEstimate
typealias TrEnv = TranscriptTableEnvironment
typealias TrHdr = TranscriptTableHeader
typealias TrFtr = TranscriptTableFooter
typealias TrActs = ConversationActions
typealias TrRowView = TranscriptNativeRowProtocol
typealias TrFollow = TranscriptFollow
typealias TrIndex = TranscriptRowIndex
typealias TrList = TranscriptListController
nonisolated struct TranscriptPrewarmWindow {
  private var (range, vers) = (0..<0, [:] as [String: Int])
  subscript(id: String) -> Int? {
    get { vers[id] }
    set { vers[id] = newValue }
  }
  mutating func move(to next: Range<Int>, in model: TranscriptTableModel) {
    guard next != range else { return }
    (range, vers) = (next, vers.filter { model.index(of: $0.key).map(next.contains) ?? false })
  }
}
nonisolated enum TranscriptTableContent: Hashable, Sendable {
  case header(TrHdr)
  case segment(SegmentEntry)
  case block(CLIBlockEntry)
  case footer(TrFtr)
}
nonisolated enum TranscriptTableRowKind: String, Hashable, Sendable, CaseIterable {
  case header, footer, userMessage, answer, tools, activity, worked, cliFooter
}
nonisolated struct TranscriptTableRow: Hashable, Sendable, Identifiable {
  static let (headerID, footerID) = ("transcript-table-header", "transcript-table-footer")
  let (id, content): (String, TranscriptTableContent)
  init(_ content: TranscriptTableContent) {
    self.content = content
    id =
      switch content {
      case .header: Self.headerID
      case .footer: Self.footerID
      case .segment(let entry): entry.id
      case .block(let entry): entry.id
      }
  }
  var segment: TurnSegment? {
    switch content {
    case .segment(let entry): entry.segment
    case .block(let entry): if case .segment(let seg) = entry.block { seg } else { nil }
    case .header, .footer: nil
    }
  }
  var kind: TrRowKind {
    switch content {
    case .header: .header
    case .footer: .footer
    case .segment, .block: segment.map(Self.kind) ?? .cliFooter
    }
  }
  var isUserMessage: Bool { kind == .userMessage }
  var showsPendingRequest: Bool {
    if case .footer(let ftr) = content { ftr.decisions != nil } else { false }
  }
  private static func kind(_ seg: TurnSegment) -> TrRowKind {
    switch seg {
    case .worked: .worked
    case .item(.message(let row)): row.role == .user ? .userMessage : .answer
    case .item(.tools), .item(.toolFragment): .tools
    case .item(.activity): .activity
    }
  }
  static func toolGroup(in items: [TranscriptItem]) -> Self? {
    guard items.count == 1 else { return nil }
    let row = Self(.segment(.init(segment: .item(items[0]), decorations: [:], duration: nil)))
    return row.toolGroup == nil ? nil : row
  }
  var toolGroup: TranscriptToolGroup? {
    guard case .segment(let seg) = content else { return nil }
    return switch seg.segment {
    case .item(.tools(_, let entries)) where entries.count > 1:
      .init(entries: entries, showsRunTiming: false)
    case .item(.toolFragment(.summary(let entries))) where !entries.isEmpty:
      .init(entries: entries, showsRunTiming: true)
    default: nil
    }
  }
  @MainActor static func header(
    for cur: ConvState, isCLI: Bool, isEmpty: Bool, _ older: Bool
  ) -> TrHdr {
    let (sup, todos) = (cur.section("superseded"), isCLI ? cur.section("todos") : nil)
    let hist: TrHdr.History =
      cur.isLoadingHistory ? .loading : (cur.hasMoreHistory && older ? .offersOlder : .none)
    return TrHdr(
      isCLI: isCLI, history: hist,
      superseded: sup?.sessionId.map { $0 != cur.header.id } == true ? sup : nil,
      plan: todos?.details.isEmpty == false ? todos : nil, empty: isEmpty ? cur : nil)
  }
  @MainActor static func footer(for cur: ConvState, isCLI: Bool) -> TrFtr {
    let (fail, run) = (
      TranscriptFailures(cur),
      cur.header.status == .running && cur.rows.last?.isStreaming != true
    )
    let dec =
      cur.decisions.contains { !$0.answered }
      ? ConvState(header: cur.header, decisions: cur.decisions, decisionPhases: cur.decisionPhases)
      : nil
    let work: TrFtr.Working? =
      run
      ? .init(isBlocked: !cur.blockingDecisions.isEmpty, startedAt: TurnElapsed.start(in: cur))
      : nil
    return TrFtr(
      isCLI: isCLI, decisions: dec, startup: isCLI ? nil : cur.section("startup"), working: work,
      turnFailure: fail.turnFailure, sessionError: fail.sessionError)
  }
}
nonisolated struct TranscriptRowHeights: Sendable {
  struct Measured: Equatable, Sendable { var (version, width, height): (Int, CGFloat, CGFloat) }
  private var (meas, cal) = ([:] as [String: Measured], [:] as [TrRowKind: (Double, Double)])
  func measurement(of id: String) -> Measured? { meas[id] }
  func isCurrent(_ id: String, version: Int, width: CGFloat) -> Bool {
    meas[id].map { $0.version == version && abs($0.width - width) < 0.5 } ?? false
  }
  func estimate(_ est: TrEst, for kind: TrRowKind, width: CGFloat) -> CGFloat {
    let raw = est.height(at: width)
    guard let scale = cal[kind], scale.1 > 0 else { return raw }
    return max(1, (raw * CGFloat(scale.0 / scale.1)).rounded())
  }
  mutating func record(
    _ hgt: CGFloat, for row: TrRow, version: Int, width: CGFloat, estimate: TrEst?
  ) {
    if meas[row.id] == nil {
      let (cur, est) = (cal[row.kind] ?? (0, 0), Double((estimate ?? TrEst(row)).height(at: width)))
      cal[row.kind] = (cur.0 + Double(hgt), cur.1 + est)
    }
    meas[row.id] = Measured(version: version, width: width, height: hgt)
  }
  mutating func markStale(_ ids: Set<String>) { for id in ids { meas[id]?.version = -1 } }
  mutating func remove(_ id: String) { meas[id] = nil }
}
nonisolated enum TranscriptRowEstimate: Sendable {
  case fixed(CGFloat)
  case message(lengths: [Int], padding: CGFloat)
  init(_ row: TrRow) {
    self = row.segment.map(Self.init) ?? .fixed(row.kind == .cliFooter ? 32 : 24)
  }
  private init(_ seg: TurnSegment) {
    switch seg {
    case .worked: self = .fixed(44)
    case .item(.message(let row)):
      self = .message(
        lengths: Self.paragraphLengths(row.text), padding: row.role == .user ? 48 : 56)
    case .item(.tools(_, let entries)): self = .fixed(36 * CGFloat(max(1, entries.count)) + 24)
    case .item(.toolFragment): self = .fixed(36)
    case .item(.activity): self = .fixed(48)
    }
  }
  private static func paragraphLengths(_ text: String) -> [Int] {
    var str = text
    str.makeContiguousUTF8()
    let (utf8, view) = (str.utf8Span, str.utf8)
    let (bytes, ascii) = (utf8.span, utf8.isKnownASCII)
    func len(_ beg: Int, _ end: Int) -> Int {
      if ascii { return end - beg }
      let low = view.index(view.startIndex, offsetBy: beg)
      return str[low..<view.index(low, offsetBy: end - beg)].count
    }
    var (lens, beg, idx) = ([] as [Int], 0, 0)
    while idx < bytes.count {
      let byte = bytes[idx]
      if byte == 0x0A || byte == 0x0D {
        lens.append(len(beg, idx))
        if byte == 0x0D, idx + 1 < bytes.count, bytes[idx + 1] == 0x0A { idx += 1 }
        beg = idx + 1
      }
      idx += 1
    }
    return lens + [len(beg, idx)]
  }
  func height(at width: CGFloat) -> CGFloat {
    switch self {
    case .fixed(let hgt): return hgt
    case .message(let lens, let pad):
      let per = max(20, (min(width, 760) - 64) / 7.5)
      return lens.reduce(0) { $0 + max(1, (CGFloat($1) / per).rounded(.up)) } * 20 + pad
    }
  }
}
nonisolated struct TranscriptTableModel: Sendable {
  private(set) var rows = TranscriptTableRows()
  private(set) var rowIndex = TranscriptRowIndex()
  var ids: [String] { rowIndex.ids }
  private var vers: [String: Int] = [:]
  private var giv: [String: Given] = [:]
  private(set) var heights = TranscriptRowHeights()
  private(set) var width: CGFloat = 0
  private struct Given: Sendable {
    let est: TrEst?
    let hgt, wid: CGFloat
    let ver: Int
  }
  mutating func replaceRows(_ new: TrRows) -> TrChange {
    let chg = TrChange.between(rows, new)
    guard !chg.isEmpty else {
      if rows.history !== new.history { rows = new }
      return chg
    }
    for idx in chg.changed { vers[new[idx].id, default: 0] += 1 }
    if chg.orderChanged {
      let old = Dictionary(
        rows[chg.removed].map { ($0.id, $0.content) }, uniquingKeysWith: { first, _ in first })
      for row in new[chg.inserted] {
        switch old[row.id] {
        case nil: (vers[row.id], giv[row.id]) = (0, nil)
        case let prev? where prev != row.content: vers[row.id, default: 0] += 1
        default: break
        }
      }
      rowIndex.replace(chg.removed, with: new[chg.inserted].map(\.id))
      for id in old.keys where rowIndex.index(of: id) == nil {
        heights.remove(id)
        (vers[id], giv[id]) = (nil, nil)
      }
    }
    rows = new
    return chg
  }
  mutating func setWidth(_ wid: CGFloat) -> Bool {
    guard abs(wid - width) >= 0.5 else { return false }
    width = wid
    return true
  }
  mutating func invalidateHeights() { for id in ids { vers[id, default: 0] += 1 } }
  func index(of id: String) -> Int? { rowIndex.index(of: id) }
  func version(at idx: Int) -> Int { vers[ids[idx]] ?? 0 }
  private func cachedEst(_ idx: Int) -> TrEst? {
    giv[ids[idx]].flatMap { $0.ver == version(at: idx) ? $0.est : nil }
  }
  private func estVal(_ idx: Int) -> (CGFloat, TrEst?) {
    let raw = cachedEst(idx) ?? TrEst(rows[idx])
    return (heights.estimate(raw, for: rows[idx].kind, width: width), raw)
  }
  func height(at idx: Int) -> CGFloat { heights.measurement(of: ids[idx])?.height ?? estVal(idx).0 }
  mutating func provideHeight(at idx: Int) -> CGFloat {
    let (id, ver) = (ids[idx], version(at: idx))
    let meas = heights.measurement(of: id)
    if meas == nil, let cur = giv[id], cur.ver == ver, cur.wid == width { return cur.hgt }
    let (hgt, est) = meas.map { ($0.height, nil as TrEst?) } ?? estVal(idx)
    giv[id] = Given(est: est, hgt: hgt, wid: width, ver: ver)
    return hgt
  }
  mutating func givenHeight(at idx: Int) -> CGFloat { giv[ids[idx]]?.hgt ?? provideHeight(at: idx) }
  mutating func markStale(_ ids: Set<String>) { heights.markStale(ids) }
  func needsMeasure(at idx: Int) -> Bool {
    !heights.isCurrent(ids[idx], version: version(at: idx), width: width)
  }
  @discardableResult mutating func record(_ hgt: CGFloat, at idx: Int) -> Bool {
    let row = rows[idx]
    heights.record(hgt, for: row, version: version(at: idx), width: width, estimate: cachedEst(idx))
    return giv[row.id].map { abs($0.hgt - hgt) >= 0.5 } ?? false
  }
  @MainActor func directMessageID(_ id: String, in shown: TrRows) -> String? {
    index(of: id).flatMap {
      shown.indices.contains($0) && shown[$0].id == id && shown[$0].segment != nil ? id : nil
    }
  }
  @MainActor func responsePreview(after turnID: String) -> String {
    let pos = rowIndex.hasRepeatedIDs ? rows.firstIndex { $0.id == turnID } : index(of: turnID)
    guard let pos else { return "" }
    return TurnRailModel.responsePreview(in: rows[(pos + 1)...].lazy.compactMap(\.segment))
  }
}
nonisolated final class TranscriptTableHistory: Sendable {
  final class Identity: Sendable {}
  struct Retained: Sendable { let (identity, oldStart, newStart): (Identity, Int, Int) }
  enum Rows: RandomAccessCollection, Sendable {
    case segments([SegmentEntry])
    case blocks([CLIBlockEntry])
    var startIndex: Int { 0 }
    var endIndex: Int {
      switch self {
      case .segments(let arr): arr.count
      case .blocks(let arr): arr.count
      }
    }
    subscript(idx: Int) -> TrRow {
      switch self {
      case .segments(let arr): TrRow(.segment(arr[idx]))
      case .blocks(let arr): TrRow(.block(arr[idx]))
      }
    }
  }
  let (identity, rows, retained): (Identity, Rows, Retained?)
  init(_ rows: Rows, retained: Retained? = nil) {
    (identity, self.rows, self.retained) = (.init(), rows, retained)
  }
}
nonisolated struct TranscriptTableRows: RandomAccessCollection, Sendable {
  var header: TrRow?
  var history: TranscriptTableHistory?
  var tail: [TrRow] = []
  let startIndex = 0
  var endIndex: Int { (header == nil ? 0 : 1) + (history?.rows.count ?? 0) + tail.count }
  func openingPrompt(isCLI: Bool) -> Int? {
    !isCLI && last?.showsPendingRequest != true ? lastIndex(where: \.isUserMessage) : nil
  }
  func userMessage(_ dir: TranscriptNavigation.Direction, from vis: Range<Int>) -> String? {
    TranscriptNavigation.target(
      dir, in: self, from: vis.clamped(to: startIndex..<endIndex).first,
      isUserMessage: \.isUserMessage)?.id
  }
  subscript(idx: Int) -> TrRow {
    if idx == 0, let header { return header }
    let off = idx - (header == nil ? 0 : 1)
    if let hist = history, off < hist.rows.count { return hist.rows[off] }
    return tail[off - (history?.rows.count ?? 0)]
  }
}
nonisolated struct TranscriptTableChange: Equatable, Sendable {
  var (removed, inserted, changed): (Range<Int>, Range<Int>, [Int])
  var orderChanged: Bool { !removed.isEmpty || !inserted.isEmpty }
  var isEmpty: Bool { !orderChanged && changed.isEmpty }
  static func between(_ old: TrRows, _ new: TrRows) -> Self {
    if let ret = new.history?.retained, ret.identity === old.history?.identity,
      old.tail.count == new.tail.count, zip(old.tail, new.tail).allSatisfy({ $0.id == $1.id })
    {
      var chg = old.header == new.header ? [] : [0]
      let base = new.endIndex - new.tail.count
      for idx in new.tail.indices where old.tail[idx] != new.tail[idx] { chg.append(base + idx) }
      return Self(removed: 1..<(1 + ret.oldStart), inserted: 1..<(1 + ret.newStart), changed: chg)
    }
    let (oldN, newN) = (old.count, new.count)
    let (shorter, settled) = (
      min(oldN, newN), old.history.flatMap { $0 === new.history ? 1 + $0.rows.count : nil } ?? 0
    )
    var (pre, suf) = (settled, 0)
    while pre < shorter, old[pre].id == new[pre].id { pre += 1 }
    while suf < shorter - pre, old[oldN - 1 - suf].id == new[newN - 1 - suf].id { suf += 1 }
    var chg = settled > 0 && old.header != new.header ? [0] : []
    for idx in settled..<pre where old[idx] != new[idx] { chg.append(idx) }
    let (oldB, newB) = (oldN - suf, newN - suf)
    for off in 0..<suf where old[oldB + off] != new[newB + off] { chg.append(newB + off) }
    return Self(removed: pre..<oldB, inserted: pre..<newB, changed: chg)
  }
}
struct TranscriptTableInputs {
  let (state, liveRows, pacer, layout, controller):
    (ConvState, LiveTranscriptRows?, TranscriptRowsPacer, TranscriptLayoutMemo, TrList)
  let (actions, rail, keys, isCLI): (TrActs, TurnRailModel, TranscriptTableKeys, Bool)
  func setShown(_ isShown: Bool) {
    pacer.setShown(isShown)
    if isShown { pacer.nativeList?.flushPendingRows() }
    controller.setShown(isShown)
  }
  func rows(for state: ConvState) -> TrRows {
    layout.tableRows(for: state, isCLI: isCLI, offersOlder: actions.loadOlder != nil)
  }
  func locator(for state: ConvState, rows: TrRows) -> (String) -> String? {
    { [weak controller, layout] msgID in
      controller?.model.directMessageID(msgID, in: rows)
        ?? TranscriptFocus.entryID(forMessage: msgID, in: layout.entries(for: state))
    }
  }
}
@MainActor final class TranscriptTableUpdates: TranscriptRowsSubscriber {
  let controller: TrList
  private var (content, env, awaitsRows, awaitsNav, nav) = (
    nil as TranscriptTableInputs?, nil as TabCtx?, false, false,
    nil as (turns: [TranscriptTurn], hasUser: Bool)?
  )
  init(controller: TrList) { self.controller = controller }
  func update(_ next: TranscriptTableInputs, environment: TabCtx) {
    if content?.pacer !== next.pacer { detach() }
    let prev = content?.state
    (content, env, next.pacer.nativeList, awaitsRows) = (next, environment, self, true)
    guard !environment.isTabContentHidden else { return }
    if let prev, prev.header.id == next.state.header.id,
      next.state.historyReads > prev.historyReads, let reader = next.liveRows
    {
      next.pacer.showCompletedPage(from: reader)
    }
    flushPendingRows()
  }
  func detach() {
    if let pacer = content?.pacer, pacer.nativeList === self { pacer.nativeList = nil }
    (content, env, awaitsRows, nav) = (nil, nil, false, nil)
  }
  func rowsDidChange() {
    guard !awaitsRows else { return }
    awaitsRows = true
    MainRunLoop.onMain { [weak self] in self?.flushPendingRows() }
  }
  func flushPendingRows() {
    guard awaitsRows, let cur = content, cur.pacer.isShown, let env else { return }
    awaitsRows = false
    let state = cur.pacer.state(cur.state, reading: cur.liveRows, trackingPublications: false)
    cur.pacer.warmup.warm(state.rows)
    let rows = cur.rows(for: state)
    controller.locateMessage = cur.locator(for: state, rows: rows)
    controller.update(
      rows: rows, state: state, actions: cur.actions, isCLI: cur.isCLI, environment: env)
    cur.rail.surface?.refreshPreview()
    let next = (
      cur.layout.turns(for: state),
      state.rows.lazy.filter { $0.role == .user }.prefix(2).count == 2
    )
    guard nav?.turns != next.0 || nav?.hasUser != next.1 || controller.linkedMessageID() != nil
    else { return }
    nav = next
    guard !awaitsNav else { return }
    awaitsNav = true
    MainRunLoop.onMain { [weak self] in
      guard let self else { return }
      awaitsNav = false
      guard let cur = content, let nav else { return }
      if controller.linkedMessageID() != nil, let shown = controller.state {
        let rev = TranscriptTableKeys.Displayed(session: shown.header.id, revision: shown.revision)
        if cur.keys.focusedRevision != rev { cur.keys.focusedRevision = rev }
      }
      if cur.rail.turns != nav.turns {
        cur.rail.setTurns(nav.turns)
        controller.reportVisibleRows(force: true)
      }
      if cur.keys.hasUserMessages != nav.hasUser { cur.keys.hasUserMessages = nav.hasUser }
    }
  }
}
nonisolated struct TranscriptTableHeader: Hashable, Sendable {
  enum History: Hashable, Sendable {
    case none, offersOlder, loading
    static let (loadTitle, loadingTitle) = (
      String(localized: "Load earlier messages"), String(localized: "Loading earlier messages…")
    )
    static let (loadSymbol, loadIdentifier, loadingIdentifier) = (
      "clock.arrow.circlepath", "load-older-messages", "history-loading"
    )
  }
  var historyControl: History? { plan == nil && superseded == nil && empty == nil ? history : nil }
  var usesNativeHistoryCell: Bool {
    plan == nil && superseded == nil
      && (empty.map { !isCLI && history == .none && $0.isHydrating } ?? true)
  }
  var isCLI = false
  var history: History = .none
  var superseded: EventSection?
  var plan: EventSection?
  var empty: ConvState?
}
nonisolated struct TranscriptTableFooter: Hashable, Sendable {
  struct Working: Hashable, Sendable { var (isBlocked, startedAt): (Bool, Date?) }
  var isCLI = false
  var decisions: ConvState?
  var startup: EventSection?
  var working: Working?
  var turnFailure: String?
  var sessionError: String?
  private var hasOther: Bool {
    decisions != nil || startup != nil || turnFailure != nil || sessionError != nil
  }
  var standaloneCLIWorking: Working? {
    isCLI && !hasOther && working?.isBlocked == false ? working : nil
  }
  var usesNativeWorkingLine: Bool {
    !hasOther && (working == nil || (!isCLI && working?.isBlocked == false))
  }
}
nonisolated struct TranscriptRowIndex: Sendable {
  private(set) var ids: [String] = []
  private var (places, origin) = ([:] as [String: Int], 0)
  var hasRepeatedIDs: Bool { places.count != ids.count }
  func index(of id: String) -> Int? { places[id].map { $0 - origin } }
  mutating func replace(_ rem: Range<Int>, with incoming: [String]) {
    let hadRepeats = hasRepeatedIDs
    for id in ids[rem] { places[id] = nil }
    ids.replaceSubrange(rem, with: incoming)
    let (end, delta) = (rem.lowerBound + incoming.count, incoming.count - rem.count)
    let front = delta != 0 && rem.lowerBound < ids.count - end
    if front { origin -= delta }
    for idx in front ? 0..<end : rem.lowerBound..<(delta == 0 ? end : ids.count) {
      places[ids[idx]] = idx + origin
    }
    if hadRepeats || hasRepeatedIDs {
      origin = 0
      places.removeAll(keepingCapacity: true)
      for idx in ids.indices { places[ids[idx]] = idx }
    }
  }
}
nonisolated struct TranscriptToolGroup {
  let (entries, showsRunTiming): ([ToolEntry], Bool)
  var timing: ToolGroupTiming? { showsRunTiming ? ToolGroupTiming(entries) : nil }
}
@MainActor final class TranscriptScrollFeed {
  var (offsetChanged, scrollPhaseChanged, selectionMoved):
    ((CGFloat) -> Void, (Bool) -> Void, () -> Void) = ({ _ in }, { _ in }, {})
  func moved(to offset: CGFloat) {
    offsetChanged(offset)
    selectionMoved()
  }
  func phaseChanged(_ isScrolling: Bool) { scrollPhaseChanged(isScrolling) }
}
