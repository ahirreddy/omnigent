import Foundation

/// What the table transcript's top row shows: the history's state, and the banners above the
/// first message.
nonisolated struct TranscriptTableHeader: Hashable, Sendable {
  enum History: Hashable, Sendable {
    case none
    case offersOlder
    case loading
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

  /// Drops the heights of rows that are gone.
  mutating func keep(only ids: Set<String>) {
    measured = measured.filter { ids.contains($0.key) }
  }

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
    let bytes = text.utf8
    let lineFeed = UInt8(ascii: "\n")
    let carriageReturn = UInt8(ascii: "\r")
    var start = bytes.startIndex
    var lengths: [Int] = []
    while let end = bytes[start...].firstIndex(where: { $0 == lineFeed || $0 == carriageReturn }) {
      lengths.append(start == end ? 0 : text[start..<end].count)
      start = bytes.index(after: end)
      // CRLF is one break. Both ends of each slice are grapheme boundaries.
      if bytes[end] == carriageReturn, start < bytes.endIndex, bytes[start] == lineFeed {
        start = bytes.index(after: start)
      }
    }
    lengths.append(text[start...].count)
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
  private(set) var ids: [String] = []
  private var indexByID: [String: Int] = [:]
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
    for id in replaced.keys { indexByID[id] = nil }
    ids.replaceSubrange(change.removed, with: new[change.inserted].map(\.id))
    let shiftedEnd =
      change.removed.count == change.inserted.count ? change.inserted.upperBound : ids.count
    for index in change.inserted.lowerBound..<shiftedEnd { indexByID[ids[index]] = index }
    if !change.removed.isEmpty {
      let kept = Set(ids)
      heights.keep(only: kept)
      versions = versions.filter { kept.contains($0.key) }
      provided = provided.filter { kept.contains($0.key) }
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

  func index(of id: String) -> Int? { indexByID[id] }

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
