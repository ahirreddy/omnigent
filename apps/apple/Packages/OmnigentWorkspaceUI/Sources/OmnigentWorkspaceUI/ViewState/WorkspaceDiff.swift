import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

// MARK: - Core Diff & Load State

/// What a diff line is (`workspace::DiffLineKind`).
public typealias DiffLineKind = OmnigentCoreFFI.DiffLineKind

/// One line of a hunk (`workspace::DiffLine`).
public typealias DiffLine = OmnigentCoreFFI.DiffLine

nonisolated extension DiffLine {
  /// A line that ends with a newline.
  public init(kind: DiffLineKind, oldNumber: UInt64?, newNumber: UInt64?, text: String) {
    self.init(
      kind: kind, oldNumber: oldNumber, newNumber: newNumber, text: text, missingNewline: false)
  }
}

/// One `@@` hunk (`workspace::DiffHunk`).
public typealias DiffHunk = OmnigentCoreFFI.DiffHunk

nonisolated extension DiffHunk {
  /// A hunk. Ranges left out are read from `header`, else from the lines.
  public init(
    header: String, lines: [DiffLine], oldStart: UInt64? = nil, oldCount: UInt64? = nil,
    newStart: UInt64? = nil, newCount: UInt64? = nil
  ) {
    let parsed = Self.ranges(header)
    let oldLines = UInt64(lines.count { $0.kind != .added })
    let newLines = UInt64(lines.count { $0.kind != .removed })
    self.init(
      oldStart: oldStart ?? parsed?.oldStart ?? lines.lazy.compactMap(\.oldNumber).first ?? 0,
      oldCount: oldCount ?? parsed?.oldCount ?? oldLines,
      newStart: newStart ?? parsed?.newStart ?? lines.lazy.compactMap(\.newNumber).first ?? 0,
      newCount: newCount ?? parsed?.newCount ?? newLines,
      section: "", header: header, lines: lines)
  }

  /// The four numbers of a hunk header.
  struct Ranges: Hashable {
    let oldStart: UInt64
    let oldCount: UInt64
    let newStart: UInt64
    let newCount: UInt64
  }

  /// The ranges of an `@@ -a[,b] +c[,d] @@` header; `nil` when it has none.
  static func ranges(_ header: String) -> Ranges? {
    let parts = header.split(separator: " ")
    guard parts.count >= 3, parts[0] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+")
    else { return nil }
    func range(_ part: Substring) -> (UInt64, UInt64)? {
      let numbers = part.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
      guard let start = numbers.first.flatMap({ UInt64($0) }) else { return nil }
      guard numbers.count > 1 else { return (start, 1) }
      return UInt64(numbers[1]).map { (start, $0) }
    }
    guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
    return Ranges(oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1)
  }

  /// The first old line after the hunk.
  var oldEnd: UInt64 { oldCount == 0 ? oldStart + 1 : oldStart + oldCount }
  /// The first new line after the hunk.
  var newEnd: UInt64 { newCount == 0 ? newStart + 1 : newStart + newCount }
  /// The hunk's first old line, or the one after where it inserts.
  var oldFirst: UInt64 { oldCount == 0 ? oldStart + 1 : oldStart }
  /// The hunk's first new line, or the one after where it deletes.
  var newFirst: UInt64 { newCount == 0 ? newStart + 1 : newStart }
}

/// One side of a side-by-side row (`workspace::SplitCell`).
public typealias SplitCell = OmnigentCoreFFI.SplitCell

nonisolated extension SplitCell {
  /// A cell without an inline changed span.
  public init(kind: DiffLineKind, number: UInt64, text: String) {
    self.init(kind: kind, number: number, text: text, changed: nil)
  }
}

/// One row of the side-by-side view (`workspace::SplitRow`), as the core pairs them.
public typealias SplitRow = OmnigentCoreFFI.SplitRow

/// How a file changed (`workspace::FileChangeKind`).
public typealias FileChangeKind = OmnigentCoreFFI.FileChangeKind

/// The diff of one file (`workspace::FileDiff` with its `stats()` and `side_by_side()`).
public typealias FileDiff = OmnigentCoreFFI.FileDiff

nonisolated extension FileDiff: @retroactive Identifiable {
  /// The path to show: the new path, or the old one for a deletion.
  public var path: String { newPath ?? oldPath ?? "" }

  /// The path.
  public var id: String { path }
}

nonisolated extension FileDiff {
  /// A diff deriving ``displayPath`` and ``isIdentical`` from its paths and flags.
  public init(
    oldPath: String?, newPath: String?, change: FileChangeKind, hunks: [DiffHunk],
    splitRows: [SplitRow], added: UInt64, removed: UInt64, binary: Bool = false,
    approximate: Bool = false, tooLarge: Bool = false
  ) {
    self.init(
      oldPath: oldPath, newPath: newPath, change: change, hunks: hunks, splitRows: splitRows,
      added: added, removed: removed, binary: binary, approximate: approximate, tooLarge: tooLarge,
      displayPath: newPath ?? oldPath ?? "", isIdentical: hunks.isEmpty && !binary && !tooLarge)
  }
}

/// What kind of failure a workspace read produced (`workspace::WorkspaceErrorKind`).
public typealias WorkspaceErrorKind = OmnigentCoreFFI.WorkspaceErrorKind

/// Why a workspace read failed (`workspace::WorkspaceError`), already worded by the core.
nonisolated public struct WorkspaceFailure: Error, Hashable, Sendable {
  /// What kind of failure it is, for icons and recovery actions.
  public typealias Kind = OmnigentCoreFFI.WorkspaceErrorKind

  /// The kind.
  public var kind: Kind
  /// The message to show.
  public var message: String

  /// A failure.
  public init(_ kind: Kind, message: String) {
    self.kind = kind
    self.message = message
  }

  /// What the panels say: an offline runner relaunches on the next message, so they say that
  /// (the web's "Agent is asleep") instead of the server's 503 text.
  public var displayMessage: String {
    kind == .runnerOffline ? "Send a message in the chat to reconnect." : message
  }

  /// The SF Symbol for the kind.
  public var symbol: String {
    switch kind {
    case .notConnected: "bolt.horizontal.circle"
    case .invalidInput: "exclamationmark.circle"
    case .notFound, .notChanged: "questionmark.folder"
    case .unavailable: "folder.badge.questionmark"
    case .forbidden: "lock"
    case .runnerOffline: "powersleep"
    case .searchDisabled: "magnifyingglass"
    case .searchFailed: "exclamationmark.magnifyingglass"
    case .server: "exclamationmark.triangle"
    }
  }
}

/// The state of one asynchronous read.
nonisolated public enum LoadState<Value: Sendable>: Sendable {
  /// Not requested.
  case idle
  /// In flight.
  case loading
  /// Loaded.
  case loaded(Value)
  /// Failed; shown in place of the content.
  case failed(WorkspaceFailure)

  /// The loaded value.
  public var value: Value? {
    if case .loaded(let value) = self { return value }
    return nil
  }

  /// The failure.
  public var failure: WorkspaceFailure? {
    if case .failed(let failure) = self { return failure }
    return nil
  }

  /// Whether a read is in flight.
  public var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}

extension LoadState: Equatable where Value: Equatable {}
extension LoadState: Hashable where Value: Hashable {}

// MARK: - Context Expansion

/// Which way an expansion of hidden unchanged lines grows.
nonisolated public enum DiffExpansion: Hashable, Sendable {
  /// The lines just above the next hunk, growing upward.
  case above
  /// The lines just below the previous hunk, growing downward.
  case below
  /// Every hidden line of the gap.
  case all

  var symbol: String {
    switch self {
    case .above: "chevron.up"
    case .below: "chevron.down"
    case .all: "arrow.up.and.down"
    }
  }

  var label: String {
    switch self {
    case .above: "Show lines above"
    case .below: "Show lines below"
    case .all: "Show all lines"
    }
  }

  var help: String {
    switch self {
    case .above: "Show \(DiffContextState.step) more lines above"
    case .below: "Show \(DiffContextState.step) more lines below"
    case .all: "Show all hidden lines"
    }
  }
}

/// Unchanged lines a patch leaves out before hunk ``index``, or after the last hunk when
/// ``index`` is the hunk count.
nonisolated public struct DiffGap: Hashable, Sendable {
  /// The hunk the gap comes before; the hunk count for the gap after the last one.
  public var index: Int
  /// The first hidden old line.
  public var oldStart: UInt64
  /// The first hidden new line.
  public var newStart: UInt64
  /// How many lines it hides; `nil` for the gap after the last hunk until the text is read.
  public var count: Int?
}

/// Lines shown in a gap: from its top (below the previous hunk) and from its bottom (above the
/// next one).
nonisolated public struct DiffGapReveal: Hashable, Sendable {
  /// Lines shown below the previous hunk.
  public var top = 0
  /// Lines shown above the next hunk.
  public var bottom = 0

  /// Nothing shown.
  public init(top: Int = 0, bottom: Int = 0) {
    self.top = top
    self.bottom = bottom
  }
}

/// One file's expanded context: the text the unchanged lines come from, once read, and what each
/// gap shows (the web's `expansionLineCount` steps of 10).
nonisolated public struct DiffContextState: Hashable, Sendable {
  /// How many lines one expansion shows.
  public static let step = 10

  /// The file's text at the head, once read (unchanged lines read the same on both sides).
  public var text: DiffContextText?
  /// What each gap shows, by gap index.
  public var reveals: [Int: DiffGapReveal] = [:]
  /// The text is being read.
  public var isLoading = false
  /// Why the text could not be read.
  public var failure: String?

  /// Nothing expanded.
  public init() {}

  /// Nothing expanded yet, over `lines`.
  /// - Parameter lines: The file's lines at the head.
  public init(lines: [String]) {
    text = DiffContextText(lines: lines)
  }

  /// The file's lines, split as a diff counts them: without breaks, and no empty line after a
  /// final break.
  /// - Parameter text: The file's text.
  /// - Returns: Its lines.
  public static func lines(of text: String) -> [String] {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last?.isEmpty == true { lines.removeLast() }
    return lines
  }

  /// `gap` after expanding it by `expansion`.
  /// - Parameters:
  ///   - gap: The gap.
  ///   - expansion: Which way.
  /// - Returns: The new state.
  public func expanding(_ gap: DiffGap, _ expansion: DiffExpansion) -> Self {
    guard let count = gap.count ?? text.map({ Self.trailingCount(gap, total: $0.lines.count) })
    else {
      return self
    }
    var next = self
    var reveal = reveals[gap.index] ?? DiffGapReveal()
    let hidden = max(count - reveal.top - reveal.bottom, 0)
    switch expansion {
    case .above: reveal.bottom += min(Self.step, hidden)
    case .below: reveal.top += min(Self.step, hidden)
    case .all: reveal.top += hidden
    }
    next.reveals[gap.index] = reveal
    return next
  }

  static func trailingCount(_ gap: DiffGap, total: Int) -> Int {
    max(total - Int(gap.newStart) + 1, 0)
  }
}

/// A file's lines, as expanding context reads them.
nonisolated public struct DiffContextText: Hashable, Sendable {
  /// The lines, without breaks.
  public var lines: [String]

  /// Creates the text.
  /// - Parameter lines: The lines.
  public init(lines: [String]) {
    self.lines = lines
  }
}

/// The gaps of a file's diff and the unchanged lines expanding them shows.
nonisolated public enum DiffContext {
  /// Every gap of `diff`: before each hunk and after the last. A gap of no lines is left out.
  /// - Parameters:
  ///   - diff: The diff.
  ///   - lineCount: The file's line count at the head, once its text is read.
  /// - Returns: The gaps, in order.
  public static func gaps(_ diff: FileDiff, lineCount: Int?) -> [DiffGap] {
    guard !diff.hunks.isEmpty, diff.change != .added, diff.change != .deleted else { return [] }
    var gaps: [DiffGap] = []
    var old: UInt64 = 1
    var new: UInt64 = 1
    for (index, hunk) in diff.hunks.enumerated() {
      let count = hunk.newFirst > new ? Int(hunk.newFirst - new) : 0
      if count > 0 {
        gaps.append(DiffGap(index: index, oldStart: old, newStart: new, count: count))
      }
      old = hunk.oldEnd
      new = hunk.newEnd
    }
    let trailing = DiffGap(index: diff.hunks.count, oldStart: old, newStart: new, count: nil)
    let total = lineCount.map { DiffContextState.trailingCount(trailing, total: $0) }
    if total != 0 {
      gaps.append(DiffGap(index: trailing.index, oldStart: old, newStart: new, count: total))
    }
    return gaps
  }

  /// The unchanged lines `reveal` shows of `gap`, read from `lines`: from the top, then from
  /// the bottom. Lines past the text's end are left out.
  /// - Parameters:
  ///   - gap: The gap.
  ///   - reveal: What it shows.
  ///   - lines: The file's lines at the head.
  /// - Returns: The top and bottom lines.
  public static func revealed(_ gap: DiffGap, _ reveal: DiffGapReveal, lines: [String])
    -> (top: [DiffLine], bottom: [DiffLine])
  {
    let count = gap.count ?? DiffContextState.trailingCount(gap, total: lines.count)
    let top = min(reveal.top, count)
    let bottom = min(reveal.bottom, count - top)
    func line(_ offset: Int) -> DiffLine? {
      let number = Int(gap.newStart) + offset
      guard number >= 1, number <= lines.count else { return nil }
      return DiffLine(
        kind: .context, oldNumber: gap.oldStart + UInt64(offset), newNumber: UInt64(number),
        text: lines[number - 1])
    }
    return (
      (0..<top).compactMap(line),
      ((count - bottom)..<count).compactMap(line)
    )
  }

  /// How many of `gap`'s lines stay hidden.
  /// - Parameters:
  ///   - gap: The gap.
  ///   - reveal: What it shows.
  /// - Returns: The hidden count; `nil` while the trailing gap's length is unknown.
  public static func hidden(_ gap: DiffGap, _ reveal: DiffGapReveal?) -> Int? {
    gap.count.map { max($0 - (reveal?.top ?? 0) - (reveal?.bottom ?? 0), 0) }
  }
}

/// The diff context label and expansion directions shared by the patch views.
nonisolated struct DiffGapPresentation: Equatable {
  let label: String
  let expansions: [DiffExpansion]

  init(gap: DiffGap, header: String?, hidden: Int?) {
    let count =
      hidden.map { $0 == 1 ? "1 unchanged line" : "\($0) unchanged lines" }
      ?? "Unchanged lines below"
    label = [header, count].compactMap(\.self).joined(separator: "  ")
    var directions: [DiffExpansion] = []
    if gap.index > 0 { directions.append(.below) }
    if header != nil { directions.append(.above) }
    if hidden != nil { directions.append(.all) }
    expansions = directions
  }
}

// MARK: - Find in Stacked Diff

/// One searchable string of a patch: a file's path, or a line of its hunks.
nonisolated public struct DiffFindTarget: Hashable, Sendable {
  /// What the string is.
  public enum Kind: Hashable, Sendable {
    /// A path (current or old) of the file.
    case path
    /// A line of the file's hunks.
    case line
  }

  /// The current path of the file whose section shows the match.
  public var path: String
  /// Path or line.
  public var kind: Kind
  /// A line's side: unchanged lines count once, on the new side.
  public var side: DiffLineAnchor.Side?
  /// A line's number on its side.
  public var line: UInt64?
  /// The text, as the diff draws it.
  public var text: String
}

/// One occurrence of the query.
nonisolated public struct DiffFindMatch: Hashable, Sendable {
  /// Where.
  public var target: DiffFindTarget
  /// UTF-16 offsets into ``DiffFindTarget/text``.
  public var range: Range<Int>
}

/// The query's matches in a corpus.
nonisolated public struct DiffFindResult: Hashable, Sendable {
  /// The matches, in corpus order.
  public var matches: [DiffFindMatch] = []
  /// More matches than ``DiffFind/limit`` were found.
  public var truncated = false
  /// The query is not a valid regular expression.
  public var invalid = false

  /// No matches.
  public init() {}
}

/// The find bar's state, kept per pull request.
nonisolated public struct DiffFindState: Hashable, Sendable {
  /// The bar shows.
  public var isOpen = false
  /// The query.
  public var query = ""
  /// Case-sensitive.
  public var matchCase = false
  /// A regular expression.
  public var regex = false

  /// A closed bar.
  public init() {}
}

/// Find in a stacked diff, as the web's Changes tab finds in the fetched patch.
nonisolated public enum DiffFind {
  /// Matches beyond this count are dropped and the result is marked truncated.
  public static let limit = 10_000

  /// Path targets for every file, then the lines of its hunks.
  /// - Parameter files: The files, in order.
  /// - Returns: The corpus.
  public static func corpus(_ files: [StackedDiffFile]) -> [DiffFindTarget] {
    var corpus: [DiffFindTarget] = []
    for file in files {
      corpus.append(DiffFindTarget(path: file.path, kind: .path, text: file.path))
      if let previous = file.renamedFrom {
        corpus.append(DiffFindTarget(path: file.path, kind: .path, text: previous))
      }
      for hunk in file.diff?.hunks ?? [] {
        for line in hunk.lines {
          let side: DiffLineAnchor.Side = line.kind == .removed ? .old : .new
          guard let number = side == .old ? line.oldNumber : line.newNumber else { continue }
          corpus.append(
            DiffFindTarget(
              path: file.path, kind: .line, side: side, line: number,
              text: DiffText.display(line.text)))
        }
      }
    }
    return corpus
  }

  /// Every non-empty occurrence of `query` in `corpus`; a blank query finds nothing.
  /// - Parameters:
  ///   - corpus: What to search.
  ///   - query: The query.
  ///   - matchCase: Case-sensitive.
  ///   - regex: `query` is a regular expression.
  ///   - limit: The most matches kept.
  /// - Returns: The result.
  public static func matches(
    in corpus: [DiffFindTarget], query: String, matchCase: Bool, regex: Bool,
    limit: Int = limit
  ) -> DiffFindResult {
    var result = DiffFindResult()
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return result }
    let pattern = regex ? query : NSRegularExpression.escapedPattern(for: query)
    let expression: NSRegularExpression
    do {
      expression = try NSRegularExpression(
        pattern: pattern, options: matchCase ? [] : [.caseInsensitive])
    } catch {
      result.invalid = true
      return result
    }
    for target in corpus {
      let length = target.text.utf16.count
      for found in expression.matches(
        in: target.text, range: NSRange(location: 0, length: length))
      where found.range.length > 0 {
        if result.matches.count == limit {
          result.truncated = true
          return result
        }
        let range = found.range.location..<(found.range.location + found.range.length)
        result.matches.append(DiffFindMatch(target: target, range: range))
      }
    }
    return result
  }

  /// The first match in a file at or below `top` (in `paths` order), else the first.
  /// - Parameters:
  ///   - matches: The matches.
  ///   - paths: The visible files' paths, in order.
  ///   - top: The file at the top of the view.
  /// - Returns: An index into `matches`.
  public static func firstAtOrBelow(_ matches: [DiffFindMatch], paths: [String], top: String?)
    -> Int
  {
    let order = Dictionary(
      paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    let start = top.flatMap { order[$0] } ?? 0
    return matches.firstIndex { (order[$0.target.path] ?? 0) >= start } ?? 0
  }

  /// Where `previous` is in a refreshed list: the same occurrence, else the nearest line on its
  /// side of its file, else its file's path match, else the first.
  /// - Parameters:
  ///   - matches: The refreshed matches.
  ///   - previous: The match shown before.
  /// - Returns: An index into `matches`.
  public static func refreshedIndex(_ matches: [DiffFindMatch], previous: DiffFindMatch) -> Int {
    let target = previous.target
    if let same = matches.firstIndex(where: {
      $0.target == target && $0.range.lowerBound == previous.range.lowerBound
    }) {
      return same
    }
    if target.kind == .path {
      return matches.firstIndex { $0.target.path == target.path && $0.target.kind == .path } ?? 0
    }
    let inFile = matches.indices.filter { matches[$0].target.path == target.path }
    let onSide = inFile.filter {
      matches[$0].target.kind == target.kind && matches[$0].target.side == target.side
    }
    let candidates = onSide.isEmpty ? inFile : onSide
    let line = Int(target.line ?? 0)
    return candidates.min { left, right in
      abs(Int(matches[left].target.line ?? 0) - line)
        < abs(Int(matches[right].target.line ?? 0) - line)
    } ?? 0
  }

  /// The match a step lands on: the next or previous one, wrapping; with none active, the first
  /// or the last.
  /// - Parameters:
  ///   - active: The active index, or `nil`.
  ///   - forward: Toward the end.
  ///   - count: The match count.
  /// - Returns: The index.
  public static func step(from active: Int?, forward: Bool, count: Int) -> Int {
    guard count > 0 else { return 0 }
    guard let active else { return forward ? 0 : count - 1 }
    return (active + (forward ? 1 : -1) + count) % count
  }

  /// The bar's status: blank without a query, "Invalid", "No results", "12 matches" before one
  /// is chosen, else "3 of 12", with "+" when truncated.
  /// - Parameters:
  ///   - query: The query.
  ///   - result: Its matches.
  ///   - position: 1-based active match, 0 for none.
  /// - Returns: The status.
  public static func status(query: String, result: DiffFindResult, position: Int) -> String {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
    if result.invalid { return "Invalid" }
    if result.matches.isEmpty { return "No results" }
    let count = "\(result.matches.count)\(result.truncated ? "+" : "")"
    return position == 0 ? "\(count) matches" : "\(position) of \(count)"
  }
}

// MARK: - Review Annotations & Stacked Diff State

/// An inline review control. The previous control is supplied only for the same row.
public typealias WorkspaceReviewSlot = @MainActor (_ reusable: NativeView?) -> NativeView

/// A numbered line of one side of a file's diff, as review threads anchor to it.
nonisolated public struct DiffLineAnchor: Hashable, Sendable {
  /// The side of the diff.
  public enum Side: Hashable, Sendable {
    /// The old text: removed lines, and unchanged lines by their old number.
    case old
    /// The new text: added lines, and unchanged lines by their new number.
    case new
  }

  /// The file.
  public var path: String
  /// The side.
  public var side: Side
  /// The 1-based line number on that side.
  public var line: UInt64

  /// Creates an anchor.
  /// - Parameters:
  ///   - path: File.
  ///   - side: Side.
  ///   - line: Line number.
  public init(path: String, side: Side, line: UInt64) {
    self.path = path
    self.side = side
    self.line = line
  }

  /// Where a click on `line`'s number points: the old side for a removed line, else the new.
  static func of(_ line: DiffLine, path: String) -> Self? {
    switch line.kind {
    case .removed: line.oldNumber.map { Self(path: path, side: .old, line: $0) }
    case .added, .context: line.newNumber.map { Self(path: path, side: .new, line: $0) }
    }
  }

  /// Every anchor `line` carries: an unchanged line has a number on both sides.
  static func all(_ line: DiffLine, path: String) -> [Self] {
    var anchors: [Self] = []
    if line.kind != .added, let old = line.oldNumber {
      anchors.append(Self(path: path, side: .old, line: old))
    }
    if line.kind != .removed, let new = line.newNumber {
      anchors.append(Self(path: path, side: .new, line: new))
    }
    return anchors
  }
}

/// Lines chosen on one side of one hunk, for a new review thread.
nonisolated public struct DiffLineSelection: Hashable, Sendable {
  /// The file.
  public var path: String
  /// The side.
  public var side: DiffLineAnchor.Side
  /// The first line.
  public var start: UInt64
  /// The last line.
  public var end: UInt64
  /// The hunk the lines are in; a range never spans two.
  public var hunk: Int

  /// Creates a selection.
  /// - Parameters:
  ///   - path: File.
  ///   - side: Side.
  ///   - start: First line.
  ///   - end: Last line.
  ///   - hunk: Hunk index.
  public init(path: String, side: DiffLineAnchor.Side, start: UInt64, end: UInt64, hunk: Int) {
    self.path = path
    self.side = side
    self.start = min(start, end)
    self.end = max(start, end)
    self.hunk = hunk
  }

  /// Whether `anchor` falls in the selection.
  public func contains(_ anchor: DiffLineAnchor) -> Bool {
    anchor.path == path && anchor.side == side && (start...end).contains(anchor.line)
  }

  /// The selection a click on `anchor` in `hunk` makes: the line alone, or with Shift the
  /// range from this selection's first line, when both are on one side of one hunk.
  public func extended(to anchor: DiffLineAnchor, hunk index: Int) -> Self {
    guard anchor.path == path, anchor.side == side, index == hunk else {
      return Self(
        path: anchor.path, side: anchor.side, start: anchor.line, end: anchor.line, hunk: index)
    }
    let from = anchor.line < start ? end : start
    return Self(path: path, side: side, start: from, end: anchor.line, hunk: hunk)
  }
}

/// What a stacked diff shows beside its lines: views under some lines (review conversations),
/// views under a file's header (ones no line holds), and choosing lines by their numbers.
public struct StackedDiffAnnotations {
  /// A view under a line.
  public var lines: [DiffLineAnchor: WorkspaceReviewSlot] = [:]
  /// A view under a file's header, by path.
  public var files: [String: WorkspaceReviewSlot] = [:]
  /// Controls beside a file's header (file actions, the Viewed mark), by path.
  public var headers: [String: WorkspaceReviewSlot] = [:]
  /// The lines chosen, highlighted.
  public var selection: DiffLineSelection?
  /// Choosing lines by their numbers; `nil` leaves the numbers plain.
  public var select: (@MainActor (DiffLineSelection) -> Void)?

  /// Nothing beside the lines.
  public init() {}
}

/// Where a stacked diff scrolls to. A new ``token`` asks again for the same place.
nonisolated public struct StackedDiffScroll: Hashable, Sendable {
  /// What to bring into view.
  public enum Target: Hashable, Sendable {
    /// A file's header, at the top.
    case file(String)
    /// A line of a file, centred.
    case line(path: String, side: DiffLineAnchor.Side, line: UInt64)
  }

  /// Distinguishes repeated requests.
  public var token: Int
  /// The place.
  public var target: Target

  /// Creates a request.
  /// - Parameters:
  ///   - token: A value new for each request.
  ///   - target: The place.
  public init(token: Int, target: Target) {
    self.token = token
    self.target = target
  }
}

/// What a stacked diff shows: its files, their layout, what is collapsed or expanded, the find
/// match, and the views beside lines and headers.
public struct StackedDiffContent {
  /// Files over this many unified lines wait for Show Diff, as the web's `LARGE_DIFF_THRESHOLD`.
  public static let largeDiffLines = 2_000

  /// The files, in order.
  public var files: [StackedDiffFile]
  /// What shows beside lines and headers.
  public var annotations = StackedDiffAnnotations()
  /// Unified or side by side; ``DiffLayoutMode/automatic`` follows the width.
  public var layout = DiffLayoutMode.unified
  /// Files whose diff is hidden.
  public var collapsed: Set<String> = []
  /// Large files the reader chose to show.
  public var shownLargeFiles: Set<String> = []
  /// Expanded context, by path.
  public var context: [String: DiffContextState] = [:]
  /// The active find match.
  public var highlight: DiffFindMatch?
  /// Where to scroll.
  public var scroll: StackedDiffScroll?
  /// A view after the last file, such as comments no file shows.
  public var footer: WorkspaceReviewSlot?

  /// Creates content.
  /// - Parameter files: The files.
  public init(files: [StackedDiffFile]) {
    self.files = files
  }
}

/// What a stacked diff's controls do. `nil` leaves a control out.
public struct StackedDiffActions {
  /// Collapses or expands a file.
  public var toggle: (@MainActor (String) -> Void)?
  /// Expands a gap of unchanged lines; `nil` draws plain hunk headers.
  public var expand: (@MainActor (String, DiffGap, DiffExpansion) -> Void)?
  /// Shows a large file's diff.
  public var showLargeFile: (@MainActor (String) -> Void)?
  /// Told the file at the top of the view as it scrolls.
  public var topFileChanged: (@MainActor (String) -> Void)?
  /// Told a scroll request's token once the diff scrolled to it, so it is not repeated.
  public var scrolled: (@MainActor (Int) -> Void)?

  /// No actions.
  public init() {}
}

// MARK: - Stacked Diff Files, Filtering & Fingerprinting

/// How a file changed, as a pull request's file list says it.
nonisolated public enum ChangedFileKind: Hashable, Sendable {
  /// Added.
  case added
  /// Changed in place.
  case modified
  /// Removed.
  case deleted
  /// Moved, possibly with changes.
  case renamed

  /// The status word, as the web's `STATUS_META` labels it.
  public var title: String {
    switch self {
    case .added: "Added"
    case .modified: "Modified"
    case .deleted: "Deleted"
    case .renamed: "Renamed"
    }
  }
}

/// One file of a stacked diff: its place in the change list and its parsed diff, if any.
nonisolated public struct StackedDiffFile: Hashable, Sendable, Identifiable {
  /// The current path.
  public var path: String
  /// The old path of a renamed file.
  public var previousPath: String?
  /// How it changed.
  public var kind: ChangedFileKind
  /// Added lines; `nil` when unknown.
  public var added: UInt64?
  /// Removed lines; `nil` when unknown.
  public var removed: UInt64?
  /// The file's diff from the patch; `nil` when the patch has no text for it.
  public var diff: FileDiff?

  /// The path.
  public var id: String { path }

  /// Creates a file.
  /// - Parameters:
  ///   - path: Current path.
  ///   - previousPath: Old path of a rename.
  ///   - kind: How it changed.
  ///   - added: Added lines.
  ///   - removed: Removed lines.
  ///   - diff: Its diff.
  public init(
    path: String, previousPath: String? = nil, kind: ChangedFileKind, added: UInt64? = nil,
    removed: UInt64? = nil, diff: FileDiff? = nil
  ) {
    self.path = path
    self.previousPath = previousPath
    self.kind = kind
    self.added = added
    self.removed = removed
    self.diff = diff
  }

  /// A file as its own patch describes it (the web's `changedFilesFromPatch`): the status from
  /// the patch, the counts from its hunks.
  /// - Parameter diff: The parsed diff.
  public init(diff: FileDiff) {
    let previous = diff.oldPath.flatMap { $0 != diff.path ? $0 : nil }
    let kind: ChangedFileKind =
      switch diff.change {
      case .added: .added
      case .deleted: .deleted
      case .modified, .renamed, .copied: previous == nil ? .modified : .renamed
      }
    self.init(
      path: diff.path, previousPath: previous, kind: kind, added: diff.added,
      removed: diff.removed, diff: diff)
  }

  /// The old path to show when it differs from the current one.
  public var renamedFrom: String? {
    let previous = previousPath ?? diff?.oldPath
    return previous.flatMap { $0 != path ? $0 : nil }
  }

  /// Lines a unified view draws for the file.
  public var unifiedLineCount: Int {
    diff?.hunks.reduce(0) { $0 + $1.lines.count } ?? 0
  }
}

/// The path filter of a change list (the web's `filterChangedPaths`).
nonisolated public enum ChangedPathFilter {
  /// Files whose path or old path contains `query`, ignoring case and slash direction.
  /// - Parameters:
  ///   - files: The list.
  ///   - query: The filter text.
  /// - Returns: The matching files, in order.
  public static func filter(_ files: [StackedDiffFile], query: String) -> [StackedDiffFile] {
    files.filter { matches($0, query: query) }
  }

  /// Whether `file`'s path or old path contains `query`.
  /// - Parameters:
  ///   - file: The file.
  ///   - query: The filter text.
  /// - Returns: Whether the filter keeps it.
  public static func matches(_ file: StackedDiffFile, query: String) -> Bool {
    let needle = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
    return needle.isEmpty
      || [file.path, file.previousPath].contains { path in
        path.map { normalized($0).contains(needle) } ?? false
      }
  }

  /// The files the filter matches, without `hidden` (the web's `selectVisibleFiles`).
  /// - Parameters:
  ///   - files: The list.
  ///   - query: The filter text.
  ///   - hidden: Current paths to leave out, such as viewed files.
  /// - Returns: The visible files.
  public static func visible(
    _ files: [StackedDiffFile], query: String, hiding hidden: Set<String>
  ) -> [StackedDiffFile] {
    let matching = filter(files, query: query)
    return hidden.isEmpty ? matching : matching.filter { !hidden.contains($0.path) }
  }

  private static func normalized(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "/").lowercased()
  }
}

/// A file's hunk fingerprint for viewed marks (the web's `patchFileHashes`): a 53-bit hash of
/// its hunk headers and lines, so a mark survives a new head while the file's hunks are the same.
nonisolated public enum DiffFingerprint {
  /// The fingerprint of `diff`'s hunks; `nil` without hunks (binary, a pure rename).
  /// - Parameter diff: The diff.
  /// - Returns: The fingerprint.
  public static func of(_ diff: FileDiff) -> String? {
    guard !diff.hunks.isEmpty else { return nil }
    var lines: [String] = []
    for hunk in diff.hunks {
      lines.append("@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@")
      for line in hunk.lines {
        let marker =
          switch line.kind {
          case .context: " "
          case .added: "+"
          case .removed: "-"
          }
        lines.append(marker + line.text)
      }
    }
    return hash(lines.joined(separator: "\n"))
  }

  /// The fingerprint a file gets when its hunks can't be compared; it matches only on `head`.
  /// - Parameter head: The head shown.
  /// - Returns: The stand-in.
  public static func unverified(head: String) -> String { "unverified:\(head)" }

  /// Whether `fingerprint` came from a file's hunks rather than ``unverified(head:)``.
  /// - Parameter fingerprint: A fingerprint.
  /// - Returns: Whether it can be compared across heads.
  public static func isVerified(_ fingerprint: String) -> Bool {
    !fingerprint.hasPrefix("unverified:")
  }

  /// cyrb53 over UTF-16 code units, as the web computes it.
  static func hash(_ text: String) -> String {
    var first: UInt32 = 0xdead_beef
    var second: UInt32 = 0x41c6_ce57
    for unit in text.utf16 {
      first = (first ^ UInt32(unit)) &* 2_654_435_761
      second = (second ^ UInt32(unit)) &* 1_597_334_677
    }
    first =
      ((first ^ (first >> 16)) &* 2_246_822_507) ^ ((second ^ (second >> 13)) &* 3_266_489_909)
    second =
      ((second ^ (second >> 16)) &* 2_246_822_507) ^ ((first ^ (first >> 13)) &* 3_266_489_909)
    let value = UInt64(second & 0x1f_ffff) << 32 | UInt64(first)
    return String(value, radix: 36)
  }
}
