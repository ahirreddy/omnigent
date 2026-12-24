import CoreGraphics
import Foundation
import OmnigentCoreFFI

#if os(macOS) || os(iOS)
  import OmnigentPlatform
#endif

/// Deduplicate requests while a row stays within reach. A drawing can leave the cache
/// by the time the reader scrolls back.
nonisolated struct TranscriptPrewarmWindow {
  private var range = 0..<0
  private var versions: [String: Int] = [:]

  subscript(id: String) -> Int? {
    get { versions[id] }
    set { versions[id] = newValue }
  }

  mutating func move(to next: Range<Int>, in model: TranscriptTableModel) {
    guard next != range else { return }
    range = next
    versions = versions.filter { id, _ in
      guard let index = model.index(of: id) else { return false }
      return next.contains(index)
    }
  }
}

/// One row's content: what its cell renders.
nonisolated enum TranscriptTableContent: Hashable, Sendable {
  case header(TranscriptTableHeader)
  case segment(SegmentEntry)
  case block(CLIBlockEntry)
  case footer(TranscriptTableFooter)
}

/// The kinds of row a cell is reused for, and estimated heights are calibrated by.
nonisolated enum TranscriptTableRowKind: String, Hashable, Sendable, CaseIterable {
  case header, footer, userMessage, answer, tools, activity, worked, cliFooter
}

/// One table row: a transcript row (a chat segment or a CLI block), or the header or footer.
nonisolated struct TranscriptTableRow: Hashable, Sendable, Identifiable {
  static let headerID = "transcript-table-header"
  static let footerID = "transcript-table-footer"

  let id: String
  let content: TranscriptTableContent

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
    case .segment(let entry): return entry.segment
    case .block(let entry):
      if case .segment(let segment) = entry.block { return segment }
      return nil
    case .header, .footer: return nil
    }
  }

  var kind: TranscriptTableRowKind {
    switch content {
    case .header: .header
    case .footer: .footer
    case .segment(let entry): Self.kind(of: entry.segment)
    case .block(let entry):
      switch entry.block {
      case .segment(let segment): Self.kind(of: segment)
      case .footer: .cliFooter
      }
    }
  }

  /// Whether the row is a user's message, which opening frames at the top.
  var isUserMessage: Bool { kind == .userMessage }

  /// Whether the row is the footer with a request waiting on the reader.
  var showsPendingRequest: Bool {
    guard case .footer(let footer) = content else { return false }
    return footer.decisions != nil
  }

  private static func kind(of segment: TurnSegment) -> TranscriptTableRowKind {
    switch segment {
    case .worked: .worked
    case .item(.message(let row)): row.role == .user ? .userMessage : .answer
    case .item(.tools), .item(.toolFragment): .tools
    case .item(.activity): .activity
    }
  }
}

extension TranscriptTableRow {
  static func header(
    for state: ConversationViewState, isCLI: Bool, isEmpty: Bool, _ offersOlder: Bool
  ) -> TranscriptTableHeader {
    var header = TranscriptTableHeader(isCLI: isCLI)
    if state.isLoadingHistory {
      header.history = .loading
    } else if state.hasMoreHistory, offersOlder {
      header.history = .offersOlder
    }
    if let superseded = state.section("superseded"), let target = superseded.sessionId,
      target != state.header.id
    {
      header.superseded = superseded
    }
    if isCLI, let todos = state.section("todos"), !todos.details.isEmpty { header.plan = todos }
    if isEmpty { header.empty = state }
    return header
  }

  static func footer(for state: ConversationViewState, isCLI: Bool) -> TranscriptTableFooter {
    var footer = TranscriptTableFooter(isCLI: isCLI)
    if state.decisions.contains(where: { !$0.answered }) {
      // Only what the request cards read, so a streamed delta leaves the footer alone.
      footer.decisions = ConversationViewState(
        header: state.header, decisions: state.decisions, decisionPhases: state.decisionPhases)
    }
    if !isCLI { footer.startup = state.section("startup") }
    if state.header.status == .running, !(state.rows.last?.isStreaming ?? false) {
      footer.working = .init(
        isBlocked: !state.blockingDecisions.isEmpty, startedAt: TurnElapsed.start(in: state))
    }
    let failures = TranscriptFailures(state)
    footer.turnFailure = failures.turnFailure
    footer.sessionError = failures.sessionError
    return footer
  }
}

/// Row heights by row id, each for the content version and width it was measured at. A height
/// measured for an older version or another width stands in, as the best guess, until the row
/// is measured again; a row never measured gets an estimate from its content, scaled by how
/// the estimates of its kind compared with the heights measured so far.
nonisolated struct TranscriptRowHeights: Sendable {
  struct Measured: Equatable, Sendable {
    var version: Int
    var width: CGFloat
    var height: CGFloat
  }

  private var measured: [String: Measured] = [:]
  /// Per kind, the measured and estimated heights added up, for scaling new estimates.
  private var calibration: [TranscriptTableRowKind: (measured: Double, estimated: Double)] = [:]

  /// The height measured for `id`, whatever its version and width.
  func measurement(of id: String) -> Measured? { measured[id] }

  /// Whether `id` was measured at `version` and `width`.
  func isCurrent(_ id: String, version: Int, width: CGFloat) -> Bool {
    guard let entry = measured[id] else { return false }
    return entry.version == version && abs(entry.width - width) < 0.5
  }

  func estimate(_ estimate: TranscriptRowEstimate, for kind: TranscriptTableRowKind, width: CGFloat)
    -> CGFloat
  {
    let raw = estimate.height(at: width)
    guard let scale = calibration[kind], scale.estimated > 0 else { return raw }
    return max(1, (raw * CGFloat(scale.measured / scale.estimated)).rounded())
  }

  /// Records a measured height.
  mutating func record(
    _ height: CGFloat, for row: TranscriptTableRow, version: Int, width: CGFloat,
    estimate: TranscriptRowEstimate?
  ) {
    if measured[row.id] == nil {
      var scale = calibration[row.kind] ?? (0, 0)
      scale.measured += Double(height)
      scale.estimated += Double((estimate ?? TranscriptRowEstimate(row)).height(at: width))
      calibration[row.kind] = scale
    }
    measured[row.id] = Measured(version: version, width: width, height: height)
  }

  /// Keeps `ids`' heights only as best guesses: they are measured again.
  mutating func markStale(_ ids: Set<String>) {
    for id in ids { measured[id]?.version = -1 }
  }

  mutating func remove(_ id: String) { measured[id] = nil }

}

/// Paragraph lengths stay valid as the pane resizes, until the message itself changes.
nonisolated enum TranscriptRowEstimate: Sendable {
  case fixed(CGFloat)
  case message(lengths: [Int], padding: CGFloat)

  init(_ row: TranscriptTableRow) {
    switch row.content {
    case .header, .footer: self = .fixed(24)
    case .segment(let entry): self.init(entry.segment)
    case .block(let entry):
      switch entry.block {
      case .segment(let segment): self.init(segment)
      case .footer: self = .fixed(32)
      }
    }
  }

  private init(_ segment: TurnSegment) {
    switch segment {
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
    var contiguous = text
    contiguous.makeContiguousUTF8()
    let utf8 = contiguous.utf8Span
    let bytes = utf8.span
    let ascii = utf8.isKnownASCII
    func length(from start: Int, to end: Int) -> Int {
      if ascii { return end - start }
      let view = contiguous.utf8
      let lower = view.index(view.startIndex, offsetBy: start)
      let upper = view.index(lower, offsetBy: end - start)
      return contiguous[lower..<upper].count
    }
    var lengths: [Int] = []
    var start = 0
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
        lengths.append(length(from: start, to: index))
        if byte == UInt8(ascii: "\r"), index + 1 < bytes.count,
          bytes[index + 1] == UInt8(ascii: "\n")
        {
          index += 1
        }
        start = index + 1
      }
      index += 1
    }
    lengths.append(length(from: start, to: index))
    return lengths
  }

  func height(at width: CGFloat) -> CGFloat {
    switch self {
    case .fixed(let height): return height
    case .message(let lengths, let padding):
      let charactersPerLine = max(20, (min(width, 760) - 64) / 7.5)
      let lines = lengths.reduce(CGFloat.zero) {
        $0 + max(1, (CGFloat($1) / charactersPerLine).rounded(.up))
      }
      return lines * 20 + padding
    }
  }
}

/// The table's rows with their content versions and heights: what the table asks for each row,
/// kept apart from AppKit so tests can drive it.
nonisolated struct TranscriptTableModel: Sendable {
  private(set) var rows = TranscriptTableRows()
  private(set) var rowIndex = TranscriptRowIndex()
  var ids: [String] { rowIndex.ids }
  /// Each row's content version, raised when the content under its id changes.
  private var versions: [String: Int] = [:]
  private(set) var heights = TranscriptRowHeights()
  /// The heights the table was last given, by row id.
  private struct GivenHeight: Sendable {
    let estimate: TranscriptRowEstimate?
    let height: CGFloat
    let width: CGFloat
    let version: Int
  }
  private var provided: [String: GivenHeight] = [:]
  /// The width rows are laid out at.
  private(set) var width: CGFloat = 0

  /// Takes the rows of an update.
  /// - Returns: How they changed.
  mutating func replaceRows(_ new: TranscriptTableRows) -> TranscriptTableChange {
    let change = TranscriptTableChange.between(rows, new)
    guard !change.isEmpty else {
      if rows.history !== new.history { rows = new }
      return change
    }
    for index in change.changed { versions[new[index].id, default: 0] += 1 }
    guard change.orderChanged else {
      rows = new
      return change
    }
    // A row taken out and put back in the same change keeps its version unless it changed.
    let replaced = Dictionary(
      rows[change.removed].map { ($0.id, $0.content) }, uniquingKeysWith: { first, _ in first })
    for row in new[change.inserted] {
      if let old = replaced[row.id] {
        if old != row.content { versions[row.id, default: 0] += 1 }
      } else {
        versions[row.id] = 0
        provided[row.id] = nil
      }
    }
    rows = new
    rowIndex.replace(change.removed, with: new[change.inserted].map(\.id))
    for id in replaced.keys where rowIndex.index(of: id) == nil {
      heights.remove(id)
      versions[id] = nil
      provided[id] = nil
    }
    return change
  }

  /// Lays rows out at `width`.
  /// - Returns: Whether the width changed.
  mutating func setWidth(_ width: CGFloat) -> Bool {
    guard abs(width - self.width) >= 0.5 else { return false }
    self.width = width
    return true
  }

  /// Every row is measured again, its old height standing in until then: the text's size changed
  /// (Dynamic Type), which changes every row's height without changing its content.
  mutating func invalidateHeights() {
    for id in ids { versions[id, default: 0] += 1 }
  }

  func index(of id: String) -> Int? { rowIndex.index(of: id) }

  func version(at index: Int) -> Int { versions[ids[index]] ?? 0 }

  /// The height row `index` is laid out at.
  func height(at index: Int) -> CGFloat {
    if let measured = heights.measurement(of: ids[index]) { return measured.height }
    let row = rows[index]
    return heights.estimate(
      cachedEstimate(at: index) ?? TranscriptRowEstimate(row), for: row.kind, width: width)
  }

  private func cachedEstimate(at index: Int) -> TranscriptRowEstimate? {
    guard let given = provided[ids[index]], given.version == version(at: index) else { return nil }
    return given.estimate
  }

  /// The height for the table to lay row `index` out at, remembered as what it was given.
  mutating func provideHeight(at index: Int) -> CGFloat {
    let id = ids[index]
    let version = versions[id] ?? 0
    let height: CGFloat
    let estimate: TranscriptRowEstimate?
    if let measured = heights.measurement(of: id) {
      height = measured.height
      estimate = nil
    } else if let given = provided[id], given.version == version, given.width == width {
      return given.height
    } else {
      let raw = cachedEstimate(at: index) ?? TranscriptRowEstimate(rows[index])
      height = heights.estimate(raw, for: rows[index].kind, width: width)
      estimate = raw
    }
    provided[id] = GivenHeight(estimate: estimate, height: height, width: width, version: version)
    return height
  }

  /// The height the list was last given for row `index`, so laying rows out again after others
  /// arrive keeps theirs while estimates move; a row never given one gets its height now.
  mutating func givenHeight(at index: Int) -> CGFloat {
    if let given = provided[ids[index]] { return given.height }
    return provideHeight(at: index)
  }

  /// Has the rows `ids` measured again, their heights kept until then.
  mutating func markStale(_ ids: Set<String>) {
    heights.markStale(ids)
  }

  /// Whether row `index` needs measuring: never measured, or for other content or width.
  func needsMeasure(at index: Int) -> Bool {
    !heights.isCurrent(ids[index], version: version(at: index), width: width)
  }

  /// Records row `index`'s measured height.
  /// - Returns: Whether the table was given another height for it, so it has to ask again.
  @discardableResult
  mutating func record(_ height: CGFloat, at index: Int) -> Bool {
    let row = rows[index]
    let estimate = cachedEstimate(at: index)
    heights.record(height, for: row, version: version(at: index), width: width, estimate: estimate)
    guard let given = provided[row.id] else { return false }
    return abs(given.height - height) >= 0.5
  }
}

// MARK: - TranscriptTableRows

/// A validated sequence of settled table rows. Retained spans let a page prepend skip older comparisons.
nonisolated final class TranscriptTableHistory: Sendable {
  final class Identity: Sendable {}
  struct Retained: Sendable {
    let identity: Identity
    let oldStart: Int
    let newStart: Int
  }
  enum Rows: RandomAccessCollection, Sendable {
    case segments([SegmentEntry])
    case blocks([CLIBlockEntry])

    var startIndex: Int { 0 }
    var endIndex: Int {
      switch self {
      case .segments(let entries): entries.count
      case .blocks(let blocks): blocks.count
      }
    }

    subscript(index: Int) -> TranscriptTableRow {
      switch self {
      case .segments(let entries): TranscriptTableRow(.segment(entries[index]))
      case .blocks(let blocks): TranscriptTableRow(.block(blocks[index]))
      }
    }
  }

  let identity = Identity()
  let rows: Rows
  let retained: Retained?

  init(_ rows: Rows, retained: Retained? = nil) {
    self.rows = rows
    self.retained = retained
  }
}

/// The table can share already folded and decorated turns between output updates.
nonisolated struct TranscriptTableRows: RandomAccessCollection, Sendable {
  var header: TranscriptTableRow?
  var history: TranscriptTableHistory?
  var tail: [TranscriptTableRow] = []
  let startIndex = 0
  var endIndex: Int { (header == nil ? 0 : 1) + (history?.rows.count ?? 0) + tail.count }

  /// Open at the newest prompt unless the reader needs the actions at the end of the chat.
  func openingPrompt(isCLI: Bool) -> Int? {
    guard !isCLI, last?.showsPendingRequest != true else { return nil }
    return lastIndex(where: \.isUserMessage)
  }

  func userMessage(_ direction: TranscriptNavigation.Direction, from visible: Range<Int>) -> String?
  {
    TranscriptNavigation.target(
      direction, in: self, from: visible.clamped(to: startIndex..<endIndex).first,
      isUserMessage: \.isUserMessage
    )?.id
  }

  subscript(index: Int) -> TranscriptTableRow {
    if index == 0, let header { return header }
    let offset = index - (header == nil ? 0 : 1)
    if let history, offset < history.rows.count { return history.rows[offset] }
    return tail[offset - (history?.rows.count ?? 0)]
  }
}

extension TranscriptTableModel {
  /// During a history update the controller can still index the previous page.
  func directMessageID(_ messageID: String, in displayed: TranscriptTableRows) -> String? {
    guard let position = index(of: messageID), displayed.indices.contains(position) else {
      return nil
    }
    let row = displayed[position]
    return row.id == messageID && row.segment != nil ? messageID : nil
  }

  /// Read the displayed turn without materializing historical segments to find its start.
  func responsePreview(after turnID: String) -> String {
    let start = rowIndex.hasRepeatedIDs ? rows.firstIndex { $0.id == turnID } : index(of: turnID)
    guard let start else { return "" }
    let segments = rows[(start + 1)...].lazy.compactMap(\.segment)
    return TurnRailModel.responsePreview(in: segments)
  }
}

/// How the table's rows changed between two updates: one run of rows replaced (rows added at
/// either end, a page of history above, a sent row's echo), and the rows kept whose content
/// changed (a streamed answer, a decoration that moved).
nonisolated struct TranscriptTableChange: Equatable, Sendable {
  /// Old indices of the rows taken out.
  var removed: Range<Int>
  /// New indices of the rows put in their place.
  var inserted: Range<Int>
  /// New indices of kept rows whose content changed.
  var changed: [Int]

  var orderChanged: Bool { !removed.isEmpty || !inserted.isEmpty }
  var isEmpty: Bool { !orderChanged && changed.isEmpty }

  /// The change from `old` to `new`, matched by id from both ends.
  static func between(_ old: TranscriptTableRows, _ new: TranscriptTableRows) -> Self {
    if let retained = new.history?.retained, retained.identity === old.history?.identity,
      old.tail.count == new.tail.count,
      zip(old.tail, new.tail).allSatisfy({ $0.id == $1.id })
    {
      var changed = old.header == new.header ? [] : [0]
      let tailStart = new.endIndex - new.tail.count
      for index in new.tail.indices where old.tail[index] != new.tail[index] {
        changed.append(tailStart + index)
      }
      return Self(
        removed: 1..<(1 + retained.oldStart), inserted: 1..<(1 + retained.newStart),
        changed: changed)
    }
    let shorter = min(old.count, new.count)
    // The header can change independently of a reused history and always keeps its id.
    let settledEnd = old.history.flatMap { $0 === new.history ? 1 + $0.rows.count : nil } ?? 0
    var prefix = settledEnd
    while prefix < shorter, old[prefix].id == new[prefix].id { prefix += 1 }
    var suffix = 0
    while suffix < shorter - prefix,
      old[old.count - 1 - suffix].id == new[new.count - 1 - suffix].id
    {
      suffix += 1
    }
    var changed: [Int] = []
    if settledEnd > 0, old.header != new.header { changed.append(0) }
    for index in settledEnd..<prefix where old[index].content != new[index].content {
      changed.append(index)
    }
    for offset in 0..<suffix {
      let oldIndex = old.count - suffix + offset
      let newIndex = new.count - suffix + offset
      if old[oldIndex].content != new[newIndex].content { changed.append(newIndex) }
    }
    return Self(
      removed: prefix..<(old.count - suffix), inserted: prefix..<(new.count - suffix),
      changed: changed)
  }
}

// MARK: - TranscriptTableUpdates

#if os(macOS) || os(iOS)
  struct TranscriptTableInputs {
    let state: ConversationViewState
    let liveRows: LiveTranscriptRows?
    let pacer: TranscriptRowsPacer
    let layout: TranscriptLayoutMemo
    let controller: TranscriptListController
    let actions: ConversationActions
    let rail: TurnRailModel
    let keys: TranscriptTableKeys
    let isCLI: Bool

    func setShown(_ isShown: Bool) {
      pacer.setShown(isShown)
      if isShown { pacer.nativeList?.flushPendingRows() }
      controller.setShown(isShown)
    }

    func rows(for state: ConversationViewState) -> TranscriptTableRows {
      layout.tableRows(for: state, isCLI: isCLI, offersOlder: actions.loadOlder != nil)
    }

    func locator(for state: ConversationViewState, rows: TranscriptTableRows) -> (String) -> String?
    {
      { [weak controller, layout] messageID in
        controller?.model.directMessageID(messageID, in: rows)
          ?? TranscriptFocus.entryID(forMessage: messageID, in: layout.entries(for: state))
      }
    }
  }

  /// Delivers paced history and streaming updates directly to the mounted native list.
  @MainActor
  final class TranscriptTableUpdates: TranscriptRowsSubscriber {
    let controller: TranscriptListController
    private var content: TranscriptTableInputs?
    private var environment: NativeViewContext?
    private var awaitsRows = false
    private var awaitsNavigation = false
    private struct Navigation: Equatable {
      let turns: [TranscriptTurn]
      let hasUserMessages: Bool
    }

    private var navigation: Navigation?

    init(controller: TranscriptListController) { self.controller = controller }

    func update(_ content: TranscriptTableInputs, environment: NativeViewContext) {
      if self.content?.pacer !== content.pacer { detach() }
      let previous = self.content?.state
      self.content = content
      self.environment = environment
      content.pacer.nativeList = self
      awaitsRows = true
      guard !environment.isTabContentHidden else { return }
      if let previous, previous.header.id == content.state.header.id,
        content.state.historyReads > previous.historyReads, let reader = content.liveRows
      {
        content.pacer.showCompletedPage(from: reader)
      }
      flushPendingRows()
    }

    func detach() {
      if let pacer = content?.pacer, pacer.nativeList === self { pacer.nativeList = nil }
      content = nil
      environment = nil
      awaitsRows = false
      navigation = nil
    }

    func rowsDidChange() {
      guard !awaitsRows else { return }
      awaitsRows = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.flushPendingRows()
        }
      }
    }

    func flushPendingRows() {
      guard awaitsRows, let content, content.pacer.isShown, let environment else { return }
      awaitsRows = false
      let state = content.pacer.state(
        content.state, reading: content.liveRows, trackingPublications: false)
      content.pacer.warmup.warm(state.rows)
      let rows = content.rows(for: state)
      controller.locateMessage = content.locator(for: state, rows: rows)
      controller.update(
        rows: rows, state: state, actions: content.actions,
        isCLI: content.isCLI, environment: environment)
      content.rail.surface?.refreshPreview()
      let turns = content.layout.turns(for: state)
      let several = state.rows.lazy.filter { $0.role == .user }.prefix(2).count == 2
      let hasPendingLink = controller.linkedMessageID() != nil
      let next = Navigation(turns: turns, hasUserMessages: several)
      guard navigation != next || hasPendingLink else { return }
      navigation = next
      guard !awaitsNavigation else { return }
      awaitsNavigation = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.publishNavigation() }
      }
    }

    private func publishNavigation() {
      awaitsNavigation = false
      guard let content, let navigation else { return }
      let turns = navigation.turns
      let hasUserMessages = navigation.hasUserMessages
      if controller.linkedMessageID() != nil, let state = controller.state {
        let displayed = TranscriptTableKeys.Displayed(
          session: state.header.id, revision: state.revision)
        if content.keys.focusedRevision != displayed { content.keys.focusedRevision = displayed }
      }
      if content.rail.turns != turns {
        content.rail.setTurns(turns)
        controller.reportVisibleRows(force: true)
      }
      if content.keys.hasUserMessages != hasUserMessages {
        content.keys.hasUserMessages = hasUserMessages
      }
    }
  }
#endif

// MARK: - TranscriptTableHeader

/// What the table transcript's top row shows: the history's state, and the banners above the
/// first message.
nonisolated struct TranscriptTableHeader: Hashable, Sendable {
  enum History: Hashable, Sendable {
    case none
    case offersOlder
    case loading

    static let loadTitle = String(localized: "Load earlier messages")
    static let loadSymbol = "clock.arrow.circlepath"
    static let loadIdentifier = "load-older-messages"
    static let loadingTitle = String(localized: "Loading earlier messages…")
    static let loadingIdentifier = "history-loading"
  }

  /// The sole control in this header, including a spacer when there is no earlier history.
  var historyControl: History? {
    guard plan == nil, superseded == nil, empty == nil else { return nil }
    return history
  }

  /// The history control or the initial Chat progress caption can occupy the whole header.
  var usesNativeHistoryCell: Bool {
    guard plan == nil, superseded == nil else { return false }
    guard let empty else { return true }
    return !isCLI && history == .none && empty.isHydrating
  }

  var isCLI = false
  var history: History = .none
  /// The newer session this one was superseded by.
  var superseded: EventSection?
  /// The CLI style's plan, which scrolls with the rows.
  var plan: EventSection?
  /// The conversation, while it has no rows to show (its empty or loading state).
  var empty: ConversationViewState?
}

// MARK: - TranscriptTableFooter

/// What the table transcript's last row shows: requests, the working line and failures.
nonisolated struct TranscriptTableFooter: Hashable, Sendable {
  struct Working: Hashable, Sendable {
    var isBlocked: Bool
    var startedAt: Date?
  }

  var isCLI = false
  /// The unanswered requests, as a conversation with no rows.
  var decisions: ConversationViewState?
  var startup: EventSection?
  var working: Working?
  var turnFailure: String?
  var sessionError: String?

  private var hasOtherContent: Bool {
    decisions != nil || startup != nil || turnFailure != nil || sessionError != nil
  }

  /// A CLI turn waiting for its next output, with no surrounding request or error controls.
  var standaloneCLIWorking: Working? {
    isCLI && !hasOtherContent && working?.isBlocked == false ? working : nil
  }

  /// More complex footers include interactive requests, startup, failures or CLI styling.
  var usesNativeWorkingLine: Bool {
    !hasOtherContent && (working == nil || (!isCLI && working?.isBlocked == false))
  }
}

// MARK: - TranscriptRowIndex

/// The table's ordered IDs and their lookup positions. Moving the origin lets a history page
/// retain the positions of every row following the page.
nonisolated struct TranscriptRowIndex: Sendable {
  private(set) var ids: [String] = []
  private var places: [String: Int] = [:]
  private var origin = 0

  var hasRepeatedIDs: Bool { places.count != ids.count }

  func index(of id: String) -> Int? {
    places[id].map { $0 - origin }
  }

  mutating func replace(_ removed: Range<Int>, with incoming: [String]) {
    let hadRepeats = hasRepeatedIDs
    for id in ids[removed] { places[id] = nil }
    ids.replaceSubrange(removed, with: incoming)
    let end = removed.lowerBound + incoming.count
    let delta = incoming.count - removed.count
    let changed: Range<Int>
    if delta != 0 && removed.lowerBound < ids.count - end {
      // The suffix moved by delta. Keep its stored positions and reindex the shorter prefix.
      origin -= delta
      changed = 0..<end
    } else {
      changed = removed.lowerBound..<(delta == 0 ? end : ids.count)
    }
    for index in changed { places[ids[index]] = index + origin }

    // Ambiguous IDs keep the last occurrence in display order.
    if hadRepeats || hasRepeatedIDs {
      origin = 0
      places.removeAll(keepingCapacity: true)
      for index in ids.indices { places[ids[index]] = index }
    }
  }
}

// MARK: - TranscriptToolSummary

#if os(macOS) || os(iOS)
  /// A regular group omits elapsed time. The older portion of a watched run keeps its
  /// duration even after only one execution is left in the summary.
  nonisolated struct TranscriptToolGroup {
    let entries: [ToolEntry]
    let showsRunTiming: Bool

    var timing: ToolGroupTiming? { showsRunTiming ? ToolGroupTiming(entries) : nil }
  }

  extension TranscriptTableRow {
    /// The tool summary when it is a Worked fold's only item.
    nonisolated static func toolGroup(in items: [TranscriptItem]) -> Self? {
      guard items.count == 1, let item = items.first else { return nil }
      let row = Self(.segment(.init(segment: .item(item), decorations: [:], duration: nil)))
      return row.toolGroup == nil ? nil : row
    }

    nonisolated var toolGroup: TranscriptToolGroup? {
      guard case .segment(let segment) = content else { return nil }
      switch segment.segment {
      case .item(.tools(_, let entries)) where entries.count > 1:
        return TranscriptToolGroup(entries: entries, showsRunTiming: false)
      case .item(.toolFragment(.summary(let entries))) where !entries.isEmpty:
        return TranscriptToolGroup(entries: entries, showsRunTiming: true)
      default: return nil
      }
    }
  }
#endif

// MARK: - TranscriptScrollFeed

/// The list controller publishes scroll changes to the jump button and selection popup.
@MainActor
final class TranscriptScrollFeed {
  /// Where the viewport's top is, in points below the rows' top, after any move.
  var offsetChanged: (CGFloat) -> Void = { _ in }
  /// Whether the reader is scrolling.
  var scrollPhaseChanged: (Bool) -> Void = { _ in }
  /// The rows moved under the selection popup.
  var selectionMoved: () -> Void = {}

  /// The viewport moved to `offset`.
  func moved(to offset: CGFloat) {
    offsetChanged(offset)
    selectionMoved()
  }

  /// The reader started or stopped scrolling.
  func phaseChanged(_ isScrolling: Bool) {
    scrollPhaseChanged(isScrolling)
  }
}
