import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

/// Kind of diff line.
public typealias DiffLineKind = OmnigentCoreFFI.DiffLineKind

/// One line of a diff hunk.
public typealias DiffLine = OmnigentCoreFFI.DiffLine

nonisolated extension DiffLine {
  /// Creates a diff line that ends with a newline.
  public init(kind: DiffLineKind, oldNumber: UInt64?, newNumber: UInt64?, text: String) {
    self.init(
      kind: kind, oldNumber: oldNumber, newNumber: newNumber, text: text, missingNewline: false)
  }
}

/// One diff hunk.
public typealias DiffHunk = OmnigentCoreFFI.DiffHunk

nonisolated extension DiffHunk {
  /// Creates a hunk deriving omitted ranges from `header` or `lines`.
  public init(
    header: String, lines: [DiffLine], oldStart: UInt64? = nil, oldCount: UInt64? = nil,
    newStart: UInt64? = nil, newCount: UInt64? = nil
  ) {
    let parsed = Self.ranges(header)
    self.init(
      oldStart: oldStart ?? parsed?.oldStart ?? lines.lazy.compactMap(\.oldNumber).first ?? 0,
      oldCount: oldCount ?? parsed?.oldCount ?? UInt64(lines.count { $0.kind != .added }),
      newStart: newStart ?? parsed?.newStart ?? lines.lazy.compactMap(\.newNumber).first ?? 0,
      newCount: newCount ?? parsed?.newCount ?? UInt64(lines.count { $0.kind != .removed }),
      section: "", header: header, lines: lines)
  }

  struct Ranges: Hashable {
    let oldStart: UInt64
    let oldCount: UInt64
    let newStart: UInt64
    let newCount: UInt64
  }

  static func ranges(_ header: String) -> Ranges? {
    let parts = header.split(separator: " ")
    guard parts.count >= 3, parts[0] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+")
    else { return nil }
    func parse(_ part: Substring) -> (UInt64, UInt64)? {
      let nums = part.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
      guard let start = nums.first.flatMap({ UInt64($0) }) else { return nil }
      return nums.count > 1 ? UInt64(nums[1]).map { (start, $0) } : (start, 1)
    }
    guard let old = parse(parts[1]), let new = parse(parts[2]) else { return nil }
    return Ranges(oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1)
  }

  var oldEnd: UInt64 { oldStart + max(1, oldCount) }
  var newEnd: UInt64 { newStart + max(1, newCount) }
  var oldFirst: UInt64 { oldCount == 0 ? oldStart + 1 : oldStart }
  var newFirst: UInt64 { newCount == 0 ? newStart + 1 : newStart }
}

/// One side of a side-by-side diff row.
public typealias SplitCell = OmnigentCoreFFI.SplitCell

nonisolated extension SplitCell {
  /// Creates a cell without an inline changed span.
  public init(kind: DiffLineKind, number: UInt64, text: String) {
    self.init(kind: kind, number: number, text: text, changed: nil)
  }
}

/// One side-by-side diff row.
public typealias SplitRow = OmnigentCoreFFI.SplitRow

/// How a file changed.
public typealias FileChangeKind = OmnigentCoreFFI.FileChangeKind

/// Diff of one file with stats and side-by-side rows.
public typealias FileDiff = OmnigentCoreFFI.FileDiff

nonisolated extension FileDiff: @retroactive Identifiable {
  /// Display path preferring new path over old path.
  public var path: String { newPath ?? oldPath ?? "" }
  /// Stable identifier matching ``path``.
  public var id: String { path }
}

nonisolated extension FileDiff {
  /// Creates a diff deriving ``displayPath`` and ``isIdentical``.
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

/// Kind of workspace error.
public typealias WorkspaceErrorKind = OmnigentCoreFFI.WorkspaceErrorKind

/// Structured workspace read failure.
nonisolated public struct WorkspaceFailure: Error, Hashable, Sendable {
  /// Error category.
  public typealias Kind = OmnigentCoreFFI.WorkspaceErrorKind

  /// Failure category.
  public var kind: Kind
  /// Raw failure message.
  public var message: String

  /// Creates a workspace failure.
  public init(_ kind: Kind, message: String) {
    self.kind = kind
    self.message = message
  }

  /// User-facing panel message, turning offline runner errors into a reconnect notice.
  public var displayMessage: String {
    kind == .runnerOffline ? "Send a message in the chat to reconnect." : message
  }

  /// SF Symbol for this failure kind.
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

/// State of an asynchronous workspace read.
nonisolated public enum LoadState<Value: Sendable>: Sendable {
  /// Not requested.
  case idle
  /// In flight.
  case loading
  /// Completed with a value.
  case loaded(Value)
  /// Completed with a failure.
  case failed(WorkspaceFailure)

  /// Loaded value, if present.
  public var value: Value? {
    if case .loaded(let value) = self { return value }
    return nil
  }

  /// Failure value, if present.
  public var failure: WorkspaceFailure? {
    if case .failed(let failure) = self { return failure }
    return nil
  }

  /// Whether the load is currently in flight.
  public var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}

extension LoadState: Equatable where Value: Equatable {}
extension LoadState: Hashable where Value: Hashable {}

/// Direction for expanding hidden unchanged diff lines.
nonisolated public enum DiffExpansion: Hashable, Sendable {
  /// Expand lines upward above the next hunk.
  case above
  /// Expand lines downward below the previous hunk.
  case below
  /// Reveal all hidden lines in the gap.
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

/// Unchanged lines omitted before hunk ``index`` or after the last hunk.
nonisolated public struct DiffGap: Hashable, Sendable {
  /// Hunk index the gap precedes, or the hunk count for a trailing gap.
  public var index: Int
  /// First hidden old-file line number.
  public var oldStart: UInt64
  /// First hidden new-file line number.
  public var newStart: UInt64
  /// Hidden line count, or `nil` for a trailing gap before full text loads.
  public var count: Int?
}

/// Revealed line counts from the top and bottom of a context gap.
nonisolated public struct DiffGapReveal: Hashable, Sendable {
  /// Lines revealed below the previous hunk.
  public var top = 0
  /// Lines revealed above the next hunk.
  public var bottom = 0

  /// Creates a gap reveal record.
  public init(top: Int = 0, bottom: Int = 0) {
    self.top = top
    self.bottom = bottom
  }
}

/// Expanded unchanged context lines and gap reveals for a single diff file.
nonisolated public struct DiffContextState: Hashable, Sendable {
  /// Line count revealed per expansion step.
  public static let step = 10

  /// Head file text lines once loaded.
  public var text: DiffContextText?
  /// Revealed counts indexed by gap index.
  public var reveals: [Int: DiffGapReveal] = [:]
  /// Whether context text is currently loading.
  public var isLoading = false
  /// Failure message if context loading failed.
  public var failure: String?

  /// Creates an empty context state.
  public init() {}

  /// Creates a context state pre-populated with `lines`.
  public init(lines: [String]) { text = DiffContextText(lines: lines) }

  /// Splits text into diff lines without breaks or a trailing empty line.
  public static func lines(of text: String) -> [String] {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last?.isEmpty == true { lines.removeLast() }
    return lines
  }

  /// Returns a copy with `gap` expanded by `expansion`.
  public func expanding(_ gap: DiffGap, _ expansion: DiffExpansion) -> Self {
    guard let count = gap.count ?? text.map({ Self.trailingCount(gap, total: $0.lines.count) })
    else { return self }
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

/// Loaded file lines used when expanding diff context.
nonisolated public struct DiffContextText: Hashable, Sendable {
  /// Lines without line breaks.
  public var lines: [String]

  /// Creates a context text value.
  public init(lines: [String]) { self.lines = lines }
}

/// Computes diff context gaps and revealed unchanged lines.
nonisolated public enum DiffContext {
  /// Computes every non-empty gap before each hunk and after the last hunk.
  public static func gaps(_ diff: FileDiff, lineCount: Int?) -> [DiffGap] {
    guard !diff.hunks.isEmpty, diff.change != .added, diff.change != .deleted else { return [] }
    var gaps: [DiffGap] = []
    var old: UInt64 = 1
    var new: UInt64 = 1
    for (index, hunk) in diff.hunks.enumerated() {
      if hunk.newFirst > new {
        gaps.append(
          DiffGap(index: index, oldStart: old, newStart: new, count: Int(hunk.newFirst - new)))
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

  /// Returns unchanged lines revealed from the top and bottom of `gap`.
  public static func revealed(_ gap: DiffGap, _ reveal: DiffGapReveal, lines: [String])
    -> (top: [DiffLine], bottom: [DiffLine])
  {
    let count = gap.count ?? DiffContextState.trailingCount(gap, total: lines.count)
    let top = min(reveal.top, count)
    let bottom = min(reveal.bottom, count - top)
    func line(_ offset: Int) -> DiffLine? {
      let number = Int(gap.newStart) + offset
      guard (1...lines.count).contains(number) else { return nil }
      return DiffLine(
        kind: .context, oldNumber: gap.oldStart + UInt64(offset), newNumber: UInt64(number),
        text: lines[number - 1])
    }
    return ((0..<top).compactMap(line), ((count - bottom)..<count).compactMap(line))
  }

  /// Remaining hidden line count in `gap`.
  public static func hidden(_ gap: DiffGap, _ reveal: DiffGapReveal?) -> Int? {
    gap.count.map { max($0 - (reveal?.top ?? 0) - (reveal?.bottom ?? 0), 0) }
  }
}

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

/// One searchable path or line target in a patch.
nonisolated public struct DiffFindTarget: Hashable, Sendable {
  /// Target kind.
  public enum Kind: Hashable, Sendable {
    /// File path target.
    case path
    /// Diff line target.
    case line
  }

  /// Current path of the owning file.
  public var path: String
  /// Path or line kind.
  public var kind: Kind
  /// Diff side for line targets.
  public var side: DiffLineAnchor.Side?
  /// 1-based line number for line targets.
  public var line: UInt64?
  /// Searchable display text.
  public var text: String
}

/// One occurrence of a diff find query.
nonisolated public struct DiffFindMatch: Hashable, Sendable {
  /// Matched target.
  public var target: DiffFindTarget
  /// UTF-16 offsets into ``DiffFindTarget/text``.
  public var range: Range<Int>
}

/// Result of searching a diff corpus.
nonisolated public struct DiffFindResult: Hashable, Sendable {
  /// Matches in corpus order.
  public var matches: [DiffFindMatch] = []
  /// Whether matches were truncated at ``DiffFind/limit``.
  public var truncated = false
  /// Whether the regex query was invalid.
  public var invalid = false

  /// Creates an empty find result.
  public init() {}
}

/// Persistent find bar state for a stacked diff.
nonisolated public struct DiffFindState: Hashable, Sendable {
  /// Whether the find bar is open.
  public var isOpen = false
  /// Current search query.
  public var query = ""
  /// Whether matching is case-sensitive.
  public var matchCase = false
  /// Whether the query is a regular expression.
  public var regex = false

  /// Creates a closed find state.
  public init() {}
}

/// Search engine for stacked diffs.
nonisolated public enum DiffFind {
  /// Maximum number of matches retained before truncation.
  public static let limit = 10_000

  /// Builds path and line search targets for `files`.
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

  /// Finds every non-empty match of `query` in `corpus`.
  public static func matches(
    in corpus: [DiffFindTarget], query: String, matchCase: Bool, regex: Bool, limit: Int = limit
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
      for found in expression.matches(
        in: target.text, range: NSRange(location: 0, length: target.text.utf16.count))
      where found.range.length > 0 {
        if result.matches.count == limit {
          result.truncated = true
          return result
        }
        result.matches.append(
          DiffFindMatch(target: target, range: found.range.location..<NSMaxRange(found.range)))
      }
    }
    return result
  }

  /// First match at or below `top` in `paths` order, or `0`.
  public static func firstAtOrBelow(_ matches: [DiffFindMatch], paths: [String], top: String?)
    -> Int
  {
    let order = Dictionary(
      paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    let start = top.flatMap { order[$0] } ?? 0
    return matches.firstIndex { (order[$0.target.path] ?? 0) >= start } ?? 0
  }

  /// Finds `previous` in a refreshed match list, falling back to nearest line or `0`.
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
    let line = Int(target.line ?? 0)
    return (onSide.isEmpty ? inFile : onSide).min {
      abs(Int(matches[$0].target.line ?? 0) - line) < abs(Int(matches[$1].target.line ?? 0) - line)
    } ?? 0
  }

  /// Advances or rewinds to the next match, wrapping around.
  public static func step(from active: Int?, forward: Bool, count: Int) -> Int {
    guard count > 0 else { return 0 }
    guard let active else { return forward ? 0 : count - 1 }
    return (active + (forward ? 1 : -1) + count) % count
  }

  /// Find bar status summary text.
  public static func status(query: String, result: DiffFindResult, position: Int) -> String {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
    if result.invalid { return "Invalid" }
    if result.matches.isEmpty { return "No results" }
    let count = "\(result.matches.count)\(result.truncated ? "+" : "")"
    return position == 0 ? "\(count) matches" : "\(position) of \(count)"
  }
}

/// Inline review slot factory reusing the previous view for the same row when supplied.
public typealias WorkspaceReviewSlot = @MainActor (_ reusable: NativeView?) -> NativeView

/// Numbered line on one side of a file diff.
nonisolated public struct DiffLineAnchor: Hashable, Sendable {
  /// Side of the diff.
  public enum Side: Hashable, Sendable {
    /// Old file side.
    case old
    /// New file side.
    case new
  }

  /// File path.
  public var path: String
  /// Diff side.
  public var side: Side
  /// 1-based line number.
  public var line: UInt64

  /// Creates a line anchor.
  public init(path: String, side: Side, line: UInt64) {
    self.path = path
    self.side = side
    self.line = line
  }

  static func of(_ line: DiffLine, path: String) -> Self? {
    switch line.kind {
    case .removed: line.oldNumber.map { Self(path: path, side: .old, line: $0) }
    case .added, .context: line.newNumber.map { Self(path: path, side: .new, line: $0) }
    }
  }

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

/// Selected line range on one side of a single hunk.
nonisolated public struct DiffLineSelection: Hashable, Sendable {
  /// File path.
  public var path: String
  /// Diff side.
  public var side: DiffLineAnchor.Side
  /// First selected line.
  public var start: UInt64
  /// Last selected line.
  public var end: UInt64
  /// Hunk index containing the selection.
  public var hunk: Int

  /// Creates a normalized line selection.
  public init(path: String, side: DiffLineAnchor.Side, start: UInt64, end: UInt64, hunk: Int) {
    self.path = path
    self.side = side
    self.start = min(start, end)
    self.end = max(start, end)
    self.hunk = hunk
  }

  /// Whether `anchor` falls within the selection.
  public func contains(_ anchor: DiffLineAnchor) -> Bool {
    anchor.path == path && anchor.side == side && (start...end).contains(anchor.line)
  }

  /// Extends the selection within the same hunk side or resets to `anchor`.
  public func extended(to anchor: DiffLineAnchor, hunk index: Int) -> Self {
    guard anchor.path == path, anchor.side == side, index == hunk else {
      return Self(
        path: anchor.path, side: anchor.side, start: anchor.line, end: anchor.line, hunk: index)
    }
    return Self(
      path: path, side: side, start: anchor.line < start ? end : start, end: anchor.line,
      hunk: hunk)
  }
}

/// Review slots and line selection callbacks attached to a stacked diff view.
public struct StackedDiffAnnotations {
  /// Views shown below specific diff lines.
  public var lines: [DiffLineAnchor: WorkspaceReviewSlot] = [:]
  /// Views shown below file headers, keyed by path.
  public var files: [String: WorkspaceReviewSlot] = [:]
  /// Accessory controls beside file headers, keyed by path.
  public var headers: [String: WorkspaceReviewSlot] = [:]
  /// Currently selected line range.
  public var selection: DiffLineSelection?
  /// Callback invoked when choosing lines from the gutter.
  public var select: (@MainActor (DiffLineSelection) -> Void)?

  /// Creates empty diff annotations.
  public init() {}
}

/// Scroll request for a stacked diff view.
nonisolated public struct StackedDiffScroll: Hashable, Sendable {
  /// Scroll target.
  public enum Target: Hashable, Sendable {
    /// Scroll to a file header.
    case file(String)
    /// Center a specific diff line.
    case line(path: String, side: DiffLineAnchor.Side, line: UInt64)
  }

  /// Monotonic token distinguishing repeated requests.
  public var token: Int
  /// Target destination.
  public var target: Target

  /// Creates a scroll request.
  public init(token: Int, target: Target) {
    self.token = token
    self.target = target
  }
}

/// Content state for a stacked diff view.
public struct StackedDiffContent {
  /// Unified line threshold above which files wait for explicit expansion.
  public static let largeDiffLines = 2_000

  /// Files in display order.
  public var files: [StackedDiffFile]
  /// Inline review slots and selection state.
  public var annotations = StackedDiffAnnotations()
  /// Layout mode.
  public var layout = DiffLayoutMode.unified
  /// Paths whose diffs are collapsed.
  public var collapsed: Set<String> = []
  /// Large file paths explicitly expanded by the user.
  public var shownLargeFiles: Set<String> = []
  /// Expanded context state by file path.
  public var context: [String: DiffContextState] = [:]
  /// Active find match highlight.
  public var highlight: DiffFindMatch?
  /// Pending scroll target.
  public var scroll: StackedDiffScroll?
  /// Optional footer slot after the last file.
  public var footer: WorkspaceReviewSlot?

  /// Creates stacked diff content.
  public init(files: [StackedDiffFile]) { self.files = files }
}

/// Callbacks for stacked diff user interactions.
public struct StackedDiffActions {
  /// Toggles collapse state for a path.
  public var toggle: (@MainActor (String) -> Void)?
  /// Expands a context gap.
  public var expand: (@MainActor (String, DiffGap, DiffExpansion) -> Void)?
  /// Expands a large file diff.
  public var showLargeFile: (@MainActor (String) -> Void)?
  /// Reports the top visible file while scrolling.
  public var topFileChanged: (@MainActor (String) -> Void)?
  /// Reports completion of a scroll request token.
  public var scrolled: (@MainActor (Int) -> Void)?

  /// Creates empty stacked diff actions.
  public init() {}
}

/// Pull request file change category.
nonisolated public enum ChangedFileKind: Hashable, Sendable {
  /// File was added.
  case added
  /// File was modified.
  case modified
  /// File was deleted.
  case deleted
  /// File was renamed.
  case renamed

  /// Display title for the status.
  public var title: String {
    switch self {
    case .added: "Added"
    case .modified: "Modified"
    case .deleted: "Deleted"
    case .renamed: "Renamed"
    }
  }
}

/// One file entry in a stacked diff.
nonisolated public struct StackedDiffFile: Hashable, Sendable, Identifiable {
  /// Current file path.
  public var path: String
  /// Previous path for a renamed file.
  public var previousPath: String?
  /// Change kind.
  public var kind: ChangedFileKind
  /// Added line count, if known.
  public var added: UInt64?
  /// Removed line count, if known.
  public var removed: UInt64?
  /// Parsed file diff, if available.
  public var diff: FileDiff?

  /// Stable identifier matching ``path``.
  public var id: String { path }

  /// Creates a stacked diff file entry.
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

  /// Derives status and line counts from a parsed diff.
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

  /// Previous path when it differs from ``path``.
  public var renamedFrom: String? {
    (previousPath ?? diff?.oldPath).flatMap { $0 != path ? $0 : nil }
  }

  /// Total unified diff lines across all hunks.
  public var unifiedLineCount: Int { diff?.hunks.reduce(0) { $0 + $1.lines.count } ?? 0 }
}

/// Path filter for changed file lists.
nonisolated public enum ChangedPathFilter {
  /// Filters files matching `query` against path or previous path.
  public static func filter(_ files: [StackedDiffFile], query: String) -> [StackedDiffFile] {
    files.filter { matches($0, query: query) }
  }

  /// Whether `file` matches `query` ignoring case and slash direction.
  public static func matches(_ file: StackedDiffFile, query: String) -> Bool {
    let needle = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
    return needle.isEmpty
      || [file.path, file.previousPath].contains { path in
        path.map { normalized($0).contains(needle) } ?? false
      }
  }

  /// Matching files excluding paths in `hidden`.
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

/// Computes a 53-bit hunk fingerprint so viewed marks survive unchanged patches.
nonisolated public enum DiffFingerprint {
  /// Computes the hunk fingerprint of `diff`, or `nil` if it has no hunks.
  public static func of(_ diff: FileDiff) -> String? {
    guard !diff.hunks.isEmpty else { return nil }
    var lines: [String] = []
    for hunk in diff.hunks {
      lines.append("@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@")
      for line in hunk.lines {
        let marker = line.kind == .added ? "+" : (line.kind == .removed ? "-" : " ")
        lines.append(marker + line.text)
      }
    }
    return hash(lines.joined(separator: "\n"))
  }

  /// Builds an unverified fingerprint bound to `head`.
  public static func unverified(head: String) -> String { "unverified:\(head)" }

  /// Whether `fingerprint` was derived from hunks rather than ``unverified(head:)``.
  public static func isVerified(_ fingerprint: String) -> Bool {
    !fingerprint.hasPrefix("unverified:")
  }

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
    return String(UInt64(second & 0x1f_ffff) << 32 | UInt64(first), radix: 36)
  }
}
