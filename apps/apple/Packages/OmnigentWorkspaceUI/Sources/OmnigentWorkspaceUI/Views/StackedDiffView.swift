import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Every file of a change set in one scroll, as a pull request's Files view shows it: a header
/// per file that collapses its diff, a menu that jumps to a file, and Collapse All. Views can sit
/// under lines and file headers (review conversations), and line numbers can choose lines.
public struct StackedDiffView: WorkspaceScreen {
  private let files: [FileDiff]
  private let annotations: StackedDiffAnnotations

  /// A stacked diff.
  /// - Parameters:
  ///   - files: The diffs, in patch order.
  ///   - annotations: What shows beside the lines.
  public init(files: [FileDiff], annotations: StackedDiffAnnotations = StackedDiffAnnotations()) {
    self.files = files
    self.annotations = annotations
  }

  /// Which of `anchors` go under which of the file's lines, counted across its hunks: each
  /// under the first line that carries it.
  static func placements(_ file: FileDiff, among anchors: Set<DiffLineAnchor>)
    -> [Int: [DiffLineAnchor]]
  {
    var placed: Set<DiffLineAnchor> = []
    var result: [Int: [DiffLineAnchor]] = [:]
    let lines = file.hunks.flatMap(\.lines)
    for (position, line) in lines.enumerated() {
      for anchor in DiffLineAnchor.all(line, path: file.path)
      where anchors.contains(anchor) && !placed.contains(anchor) {
        placed.insert(anchor)
        result[position, default: []].append(anchor)
      }
    }
    return result
  }

  /// Creates the native stacked diff viewer.
  public func makeView() -> NativeView {
    let pane = StackedViewer(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing stacked diff viewer in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let viewer = view as? StackedViewer else { return }
    viewer.bind(context) { [weak viewer] in viewer?.show(files, annotations: annotations) }
  }
}

private final class StackedViewer: WorkspaceSurface {
  private let jump = WorkspaceMenuButton()
  private let totals = PatchCounts()
  private let all = WorkspaceButton(
    "Collapse all files", symbol: "rectangle.compress.vertical", id: "workspace.diff.collapseAll",
    iconOnly: true)
  #if os(macOS)
    private let divider = NSBox()
  #else
    private let divider = UIView()
  #endif
  private var paths: [String] = []
  private var list: NativeView?
  private var collapsed: Set<String> = []
  private var scroll: StackedDiffScroll?
  private var allCollapsed: Bool { !paths.isEmpty && paths.allSatisfy(collapsed.contains) }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      divider.boxType = .separator
    #else
      divider.backgroundColor = .separator
    #endif
    for child in [jump, totals, all, divider] as [NativeView] { addSubview(child) }
    all.invoke = { [weak self] in self?.toggleAll() }
    jump.commands = { [weak self] in
      self?.paths.map { path in
        WorkspaceCommand(title: path) { [weak self] in self?.go(to: path) }
      } ?? []
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ files: [FileDiff], annotations: StackedDiffAnnotations) {
    paths = files.map(\.path)
    collapsed.formIntersection(paths)
    jump.show(
      files.count == 1 ? "1 file" : "\(files.count) files", symbol: "doc.on.doc",
      help: "Jump to a file")
    totals.show(
      added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
    all.rename(allCollapsed ? "Expand all files" : "Collapse all files")
    all.setSymbol(allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
    var content = StackedDiffContent(files: files.map(StackedDiffFile.init(diff:)))
    content.annotations = annotations
    content.collapsed = collapsed
    content.scroll = scroll
    var actions = StackedDiffActions()
    actions.toggle = { [weak self] path in self?.toggle(path) }
    let screen = StackedDiffList(content: content, actions: actions)
    let view = list ?? screen.makeView()
    screen.update(view, context: context)
    display(view, when: true)
    list = view
  }

  private func toggleAll() {
    collapsed = allCollapsed ? [] : Set(paths)
    refresh()
  }

  private func toggle(_ path: String) {
    if !collapsed.insert(path).inserted { collapsed.remove(path) }
    refresh()
  }

  private func go(to path: String) {
    collapsed.remove(path)
    scroll = StackedDiffScroll(token: (scroll?.token ?? 0) + 1, target: .file(path))
    refresh()
  }

  override func placeContents() {
    let width = bounds.width
    #if os(macOS)
      let height: CGFloat = 34
    #else
      let height = max(44, jump.intrinsicContentSize.height + 6)
    #endif
    let button = min(width / 4, height)
    let span = min(width * 0.48, max(72, jump.intrinsicContentSize.width + 8))
    position(jump, leading: 12, top: 4, width: span, height: height - 8)
    position(totals, leading: 20 + span, top: 0, width: width - span - button - 32, height: height)
    position(all, leading: width - button - 10, top: 0, width: button, height: height)
    divider.place(x: 0, y: height, width: width, height: 1)
    list?.place(x: 0, y: height + 1, width: width, height: bounds.height - height - 1)
  }
}

// MARK: - List

/// Every file of a change set in one scroll, unified or side by side: a header per file that
/// collapses it, its hunks, unchanged context that expands ten lines at a time, views under
/// lines and headers, the active find match, and line numbers that choose lines for a review.
public struct StackedDiffList: WorkspaceScreen {
  private let content: StackedDiffContent
  private let actions: StackedDiffActions

  /// A stacked diff.
  /// - Parameters:
  ///   - content: What it shows.
  ///   - actions: What its controls do.
  public init(content: StackedDiffContent, actions: StackedDiffActions = StackedDiffActions()) {
    self.content = content
    self.actions = actions
  }

  /// Creates the native stacked diff list.
  public func makeView() -> NativeView {
    let view = StackedDiffPane(frame: .zero)
    update(view)
    return view
  }

  /// Updates an existing stacked diff list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? StackedDiffPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(content, actions: actions) }
  }
}

struct StackedDiffPage {
  let layout: StackedDiffLayout
  let content: StackedDiffContent
  let actions: StackedDiffActions
  let split: Bool
  let width: CGFloat
  let height: CGFloat

  func review(line: DiffLine, path: String, hunk: Int?) -> PatchLineReview? {
    let gutter = (DiffGutter.isCompact(width) ? DiffGutter.compactWidth : DiffGutter.width * 2) + 8
    return PatchLineReview(
      anchor: DiffLineAnchor.of(line, path: path), hunk: hunk, gutter: gutter,
      annotations: content.annotations)
  }

  func review(
    _ cell: SplitCell?, side: DiffLineAnchor.Side, path: String, hunk: Int?
  ) -> PatchLineReview? {
    PatchLineReview(
      anchor: cell.map { DiffLineAnchor(path: path, side: side, line: $0.number) },
      hunk: hunk, gutter: 52, annotations: content.annotations)
  }
}

/// Only changes to the projected rows invalidate the document's geometry.
private final class StackedDiffPane: WorkspaceSurface {
  private let projection = StackedDiffProjection()
  #if os(macOS)
    private let scroll = MacStackedDiffScroll()
  #else
    private let scroll = MobileStackedDiffCollection()
  #endif
  private var content: StackedDiffContent?
  private var actions = StackedDiffActions()
  private var renderedSize: CGSize?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(scroll)
    identify("workspace.stacked-diff")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ content: StackedDiffContent, actions: StackedDiffActions) {
    self.content = content
    self.actions = actions
    _ = CodeTypography.shared.nativeFont(size: 12)
    renderedSize = nil
  }

  override func placeContents() {
    guard let content, bounds.width > 0, renderedSize != bounds.size else { return }
    renderedSize = bounds.size
    scroll.place(in: bounds)
    let split = content.layout.resolved(width: bounds.width) == .split
    let layout = projection.layout(content, split: split, expands: actions.expand != nil)
    let page = StackedDiffPage(
      layout: layout, content: content, actions: actions, split: split,
      width: bounds.width, height: bounds.height)
    scroll.show(page, environment: context)
  }
}

/// A line whose number chooses it for a review: a click takes the line, and on the Mac
/// Shift-click extends the choice within its side and hunk.
struct PatchLineReview {
  let anchor: DiffLineAnchor
  let hunk: Int
  let gutter: CGFloat
  private let annotations: StackedDiffAnnotations
  private let select: @MainActor (DiffLineSelection) -> Void

  init?(anchor: DiffLineAnchor?, hunk: Int?, gutter: CGFloat, annotations: StackedDiffAnnotations) {
    guard let anchor, let hunk, let select = annotations.select else { return nil }
    self.anchor = anchor
    self.hunk = hunk
    self.gutter = gutter
    self.annotations = annotations
    self.select = select
  }

  var label: String { "Comment on line \(anchor.line)" }
  var selected: Bool { annotations.selection?.contains(anchor) == true }

  func choose(extend: Bool = false) {
    if extend, let current = annotations.selection {
      select(current.extended(to: anchor, hunk: hunk))
    } else {
      select(
        DiffLineSelection(
          path: anchor.path, side: anchor.side, start: anchor.line, end: anchor.line, hunk: hunk))
    }
  }
}

// MARK: - Rows & Projection

/// Scrolling and selection change frequently while the patch's row positions stay the same.
final class StackedDiffProjection {
  private struct Inputs: Equatable {
    let files: [StackedDiffFile]
    let collapsed: Set<String>
    let shownLargeFiles: Set<String>
    let context: [String: DiffContextState]
    let highlight: DiffFindMatch?
    let fileAnnotations: Set<String>
    let lineAnnotations: Set<DiffLineAnchor>
    let hasFooter: Bool
    let split: Bool
    let expands: Bool
  }
  private var inputs: Inputs?
  private var latest: StackedDiffLayout?

  func layout(_ content: StackedDiffContent, split: Bool, expands: Bool) -> StackedDiffLayout {
    let next = Inputs(
      files: content.files, collapsed: content.collapsed, shownLargeFiles: content.shownLargeFiles,
      context: content.context, highlight: content.highlight,
      fileAnnotations: Set(content.annotations.files.keys),
      lineAnnotations: Set(content.annotations.lines.keys), hasFooter: content.footer != nil,
      split: split, expands: expands)
    if let latest, inputs == next { return latest }
    let layout = StackedDiffLayout(content, split: split, expands: expands)
    inputs = next
    latest = layout
    return layout
  }
}

/// One row of a stacked diff. Every row has an id that stays put while the content around it
/// changes, so scrolling and recycling find it.
nonisolated enum StackedDiffRow: Sendable {
  case header(StackedDiffFile)
  case notice(path: String, text: String)
  case largeFile(path: String, lines: Int)
  case hunk(path: String, index: Int, header: String)
  case gap(path: String, gap: DiffGap, header: String?, hidden: Int?)
  /// A unified line; `hunk` is `nil` for unchanged lines shown by expanding context.
  case line(path: String, hunk: Int?, line: DiffLine, highlight: Range<Int>?)
  case split(
    path: String, hunk: Int?, left: SplitCell?, right: SplitCell?, highlight: SplitHighlight?)
  case annotation(StackedDiffAnnotation)
}

/// Row geometry retains positions; review views and their actions come from the current render.
nonisolated enum StackedDiffAnnotation: Sendable {
  case file(String)
  case line(DiffLineAnchor)
  case footer

  @MainActor func view(in content: StackedDiffContent) -> WorkspaceReviewSlot? {
    switch self {
    case .file(let path): content.annotations.files[path]
    case .line(let anchor): content.annotations.lines[anchor]
    case .footer: content.footer
    }
  }
}

/// The active find match in a side-by-side row.
nonisolated struct SplitHighlight: Hashable, Sendable {
  let side: DiffLineAnchor.Side
  let range: Range<Int>
}

/// A row and its id.
nonisolated struct StackedDiffEntry: Identifiable, Sendable {
  let id: String
  let row: StackedDiffRow
}

/// The rows of a stacked diff, with each row's id, the line rows' ids by anchor, and the file
/// each row belongs to.
final class StackedDiffLayout {
  private var measuredWidth: (font: PlatformFont, source: CGFloat)?

  /// A two-axis scroll view needs the document width before its longest row appears.
  func unifiedWidth(viewport: CGFloat) -> CGFloat {
    Self.unifiedWidth(
      source: self.sourceWidth(font: CodeTypography.shared.nativeFont(size: 12)), viewport: viewport
    )
  }

  func sourceWidth(font: PlatformFont) -> CGFloat {
    if measuredWidth?.font != font {
      let measure = PatchLineMeasure(font: font)
      var widest: CGFloat = 0
      for entry in rows {
        guard case .line(_, _, let line, let highlight) = entry.row else { continue }
        widest = max(widest, measure.width(of: line, highlight: highlight))
      }
      measuredWidth = (font, widest)
    }
    return measuredWidth?.source ?? 0
  }

  static func unifiedWidth(source: CGFloat, viewport: CGFloat) -> CGFloat {
    let gutter = PatchLineFace.unifiedCodeOffset(compact: DiffGutter.isCompact(viewport))
    return max(viewport, gutter + source + 20)
  }

  private(set) var rows: [StackedDiffEntry] = []
  /// The row drawing each numbered line.
  private(set) var lineIDs: [DiffLineAnchor: String] = [:]
  /// The file of each row, by row id, in order.
  private(set) var paths: [String: (index: Int, path: String)] = [:]

  /// The layout of `content`; `split` draws side by side.
  init(_ content: StackedDiffContent, split: Bool, expands: Bool) {
    for file in content.files {
      var builder = FileRows(file: file, content: content, split: split, expands: expands)
      builder.build()
      for (id, row) in builder.rows {
        paths[id] = (rows.count, file.path)
        rows.append(StackedDiffEntry(id: id, row: row))
      }
      lineIDs.merge(builder.lineIDs) { first, _ in first }
    }
    if content.footer != nil {
      rows.append(StackedDiffEntry(id: "footer", row: .annotation(.footer)))
    }
  }

  /// The id of the row `target` names.
  func id(of target: StackedDiffScroll.Target) -> String? {
    switch target {
    case .file(let path): FileRows.headerID(path)
    case .line(let path, let side, let line):
      lineIDs[DiffLineAnchor(path: path, side: side, line: line)] ?? FileRows.headerID(path)
    }
  }
}

/// Builds one file's rows.
private struct FileRows {
  let file: StackedDiffFile
  let content: StackedDiffContent
  let split: Bool
  let expands: Bool
  var rows: [(String, StackedDiffRow)] = []
  var lineIDs: [DiffLineAnchor: String] = [:]
  private var placed: Set<DiffLineAnchor> = []
  private var sequence = 0

  init(file: StackedDiffFile, content: StackedDiffContent, split: Bool, expands: Bool) {
    self.file = file
    self.content = content
    self.split = split
    self.expands = expands
  }

  static func headerID(_ path: String) -> String { "h\u{1}\(path)" }

  private var path: String { file.path }

  private mutating func append(_ row: StackedDiffRow, kind: String) {
    sequence += 1
    rows.append(("\(kind)\u{1}\(path)\u{1}\(sequence)", row))
  }

  mutating func build() {
    rows.append((Self.headerID(path), .header(file)))
    guard !content.collapsed.contains(path) else { return }
    if content.annotations.files[path] != nil { append(.annotation(.file(path)), kind: "f") }
    guard let diff = file.diff else {
      append(.notice(path: path, text: "No text diff available for this file."), kind: "n")
      return
    }
    if diff.binary {
      append(.notice(path: path, text: "Binary file"), kind: "n")
    } else if diff.tooLarge {
      append(.notice(path: path, text: "This change is too large to show."), kind: "n")
    } else if diff.hunks.isEmpty, file.renamedFrom != nil {
      append(.notice(path: path, text: "File renamed without changes."), kind: "n")
    } else if file.unifiedLineCount > StackedDiffContent.largeDiffLines,
      !content.shownLargeFiles.contains(path)
    {
      append(.largeFile(path: path, lines: file.unifiedLineCount), kind: "g")
    } else {
      hunks(diff)
    }
  }

  private mutating func hunks(_ diff: FileDiff) {
    let context = content.context[path]
    let gaps = expands ? DiffContext.gaps(diff, lineCount: context?.text?.lines.count) : []
    let byIndex = Dictionary(gaps.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
    let splitRows = split ? Self.splitRows(diff) : [:]
    for (index, hunk) in diff.hunks.enumerated() {
      if let gap = byIndex[index] {
        self.gap(gap, header: hunk.header, context: context)
      } else {
        append(.hunk(path: path, index: index, header: hunk.header), kind: "k")
      }
      if split {
        for (left, right) in splitRows[index] ?? [] {
          lineRow(left: left, right: right, hunk: index)
        }
      } else {
        for line in hunk.lines { lineRow(line, hunk: index) }
      }
    }
    if let trailing = byIndex[diff.hunks.count] {
      gap(trailing, header: nil, context: context)
    }
  }

  /// A gap: the lines shown from its top, its control while lines stay hidden, then the lines
  /// shown from its bottom.
  private mutating func gap(_ gap: DiffGap, header: String?, context: DiffContextState?) {
    let reveal = context?.reveals[gap.index] ?? DiffGapReveal()
    let shown = context?.text.map { DiffContext.revealed(gap, reveal, lines: $0.lines) }
    for line in shown?.top ?? [] { contextRow(line) }
    let hidden = DiffContext.hidden(gap, reveal)
    if hidden != 0 || shown == nil {
      append(.gap(path: path, gap: gap, header: header, hidden: hidden), kind: "p")
    }
    for line in shown?.bottom ?? [] { contextRow(line) }
  }

  private mutating func contextRow(_ line: DiffLine) {
    if split {
      lineRow(
        left: line.oldNumber.map { SplitCell(kind: .context, number: $0, text: line.text) },
        right: line.newNumber.map { SplitCell(kind: .context, number: $0, text: line.text) },
        hunk: nil)
    } else {
      lineRow(line, hunk: nil)
    }
  }

  private mutating func lineRow(_ line: DiffLine, hunk: Int?) {
    let side: DiffLineAnchor.Side = line.kind == .removed ? .old : .new
    let number = side == .old ? line.oldNumber : line.newNumber
    append(
      .line(path: path, hunk: hunk, line: line, highlight: highlight(side, number)), kind: "l")
    record(DiffLineAnchor.all(line, path: path))
  }

  private mutating func lineRow(left: SplitCell?, right: SplitCell?, hunk: Int?) {
    let mark: SplitHighlight? =
      if let range = left.flatMap({ $0.kind == .removed ? highlight(.old, $0.number) : nil }) {
        SplitHighlight(side: .old, range: range)
      } else if let range = right.flatMap({ highlight(.new, $0.number) }) {
        SplitHighlight(side: .new, range: range)
      } else {
        nil
      }
    append(.split(path: path, hunk: hunk, left: left, right: right, highlight: mark), kind: "l")
    var anchors: [DiffLineAnchor] = []
    if let left, left.kind != .added {
      anchors.append(DiffLineAnchor(path: path, side: .old, line: left.number))
    }
    if let right, right.kind != .removed {
      anchors.append(DiffLineAnchor(path: path, side: .new, line: right.number))
    }
    record(anchors)
  }

  /// Notes the row just added as the one drawing `anchors`, and puts their annotations under it.
  private mutating func record(_ anchors: [DiffLineAnchor]) {
    guard let id = rows.last?.0 else { return }
    for anchor in anchors where lineIDs[anchor] == nil { lineIDs[anchor] = id }
    for anchor in anchors where !placed.contains(anchor) {
      guard content.annotations.lines[anchor] != nil else { continue }
      placed.insert(anchor)
      append(.annotation(.line(anchor)), kind: "a")
    }
  }

  private func highlight(_ side: DiffLineAnchor.Side, _ number: UInt64?) -> Range<Int>? {
    guard let match = content.highlight, match.target.kind == .line,
      match.target.path == path, match.target.side == side, match.target.line == number
    else { return nil }
    return match.range
  }

  /// Each hunk's side-by-side pairs, from the core's rows.
  static func splitRows(_ diff: FileDiff) -> [Int: [(SplitCell?, SplitCell?)]] {
    var result: [Int: [(SplitCell?, SplitCell?)]] = [:]
    var current = 0
    for row in diff.splitRows {
      switch row {
      case .hunk(let index, _): current = Int(index)
      case .line(let left, let right): result[current, default: []].append((left, right))
      }
    }
    return result
  }
}

// MARK: - Width Measurement

/// Visible rows can pan immediately while Core Text measures the rest of a long patch.
final class StackedDiffWidth {
  private weak var layout: StackedDiffLayout?
  private var font: NativeFont?
  private var task: Task<Void, Never>?
  private var sourceWidth: CGFloat = 0

  deinit { task?.cancel() }

  func prepare(_ model: StackedDiffPage, changed: @escaping @MainActor () -> Void) {
    let next = model.split ? nil : model.layout
    let nextFont = CodeTypography.shared.nativeFont(size: 12)
    guard layout !== next || font != nextFont else { return }
    task?.cancel()
    layout = next
    font = nextFont
    sourceWidth = 0
    guard let next else { return }
    let visibleRows = min(
      CGFloat(next.rows.count), ceil(model.height / WorkspaceTheme.lineHeight) + 1)
    let firstPage = Int(max(1, visibleRows))
    let measure = PatchLineMeasure(font: nextFont)
    for entry in next.rows.prefix(firstPage) {
      if case .line(_, _, let line, let mark) = entry.row {
        sourceWidth = max(sourceWidth, measure.width(of: line, highlight: mark))
      }
    }
    guard firstPage < next.rows.count else { return }
    sourceWidth = max(sourceWidth, markedWidth(in: model, font: nextFont))
    let rows = next.rows
    let name = nextFont.fontName
    let size = nextFont.pointSize
    task = Task.detached { [weak self] in
      let measured = Self.measure(rows, name: name, size: size)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        guard let self, !Task.isCancelled, let layout = self.layout, let font = self.font else {
          return
        }
        self.sourceWidth = max(self.sourceWidth, measured ?? layout.sourceWidth(font: font))
        changed()
      }
    }
  }

  func includeVisible(_ width: CGFloat) -> Bool {
    guard width > sourceWidth else { return false }
    sourceWidth = width
    return true
  }

  func width(viewport: CGFloat) -> CGFloat {
    StackedDiffLayout.unifiedWidth(source: sourceWidth, viewport: viewport)
  }

  private func markedWidth(in model: StackedDiffPage, font: NativeFont) -> CGFloat {
    guard let match = model.content.highlight, let side = match.target.side,
      let line = match.target.line,
      let row = model.layout.id(of: .line(path: match.target.path, side: side, line: line)),
      let index = model.layout.paths[row]?.index,
      case .line(_, _, let value, let mark) = model.layout.rows[index].row
    else { return 0 }
    return PatchLineMeasure(font: font).width(of: value, highlight: mark)
  }

  nonisolated private static func measure(_ rows: [StackedDiffEntry], name: String, size: CGFloat)
    -> CGFloat?
  {
    guard let font = NativeFont(name: name, size: size) else { return nil }
    let measure = PatchLineMeasure(font: font)
    var widest: CGFloat = 0
    for entry in rows {
      guard !Task.isCancelled else { return nil }
      if case .line(_, _, let line, _) = entry.row {
        widest = max(widest, measure.width(of: line))
      }
    }
    return widest
  }
}

// MARK: - File Header

private final class PatchCounts: WorkspaceSurface {
  private let plus = WorkspaceLabel(style: .caption, lines: 1)
  private let minus = WorkspaceLabel(style: .caption, lines: 1)

  init() {
    super.init(frame: .zero)
    plus.textColor = .systemGreen
    minus.textColor = .systemRed
    #if os(macOS)
      plus.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      minus.font = plus.font
    #endif
    addSubview(plus)
    addSubview(minus)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(added: UInt64?, removed: UInt64?) {
    plus.value = added.map { "+\($0)" } ?? ""
    minus.value = removed.map { "-\($0)" } ?? ""
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = plus.intrinsicContentSize.width + minus.intrinsicContentSize.width
    return CGSize(
      width: width + 4,
      height: max(plus.intrinsicContentSize.height, minus.intrinsicContentSize.height))
  }

  override func placeContents() {
    let first = min(bounds.width, plus.intrinsicContentSize.width)
    plus.place(x: 0, y: 0, width: first, height: bounds.height)
    minus.place(x: first + 4, y: 0, width: bounds.width - first - 4, height: bounds.height)
  }
}

final class StackedFileHeader: WorkspaceSurface {
  private let chevron = WorkspaceSymbol()
  private let icon = WorkspaceSymbol()
  private let name = WorkspaceLabel(style: .heading, lines: 1)
  private let path = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let stats = PatchCounts()
  private let button = WorkspaceButton("", iconOnly: true)
  private var accessory: NativeView?
  private var currentPath: String?
  #if os(macOS)
    private let divider = NSBox()
  #else
    private let divider = UIView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    path.lineBreakMode = .byTruncatingHead
    #if os(macOS)
      wantsLayer = true
      divider.boxType = .separator
      button.isTransparent = true
      button.setAccessibilityHelp("Shows or hides this file's changes")
    #else
      backgroundColor = .secondarySystemBackground
      divider.backgroundColor = .separator
      button.accessibilityHint = "Shows or hides this file's changes"
    #endif
    for child in [chevron, icon, name, path, stats, divider, button] as [NativeView] {
      addSubview(child)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ file: StackedDiffFile, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    let collapsed = model.content.collapsed.contains(file.path)
    chevron.show(symbol: collapsed ? "chevron.forward" : "chevron.down")
    icon.show(symbol: Self.symbol(file.kind))
    #if os(macOS)
      icon.contentTintColor = Self.color(file.kind)
      layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    #else
      icon.tintColor = Self.color(file.kind)
    #endif
    name.value = WorkspacePaths.name(of: file.path)
    path.value = Self.subtitle(file)
    stats.show(added: file.added, removed: file.removed)
    stats.isHidden = file.added == nil && file.removed == nil
    button.rename("\(file.path), \(collapsed ? "collapsed" : "expanded")")
    button.isEnabled = context.isEnabled
    #if os(macOS)
      button.toolTip = file.renamedFrom.map { "\($0) \u{2192} \(file.path)" } ?? file.path
    #endif
    let toggle = model.actions.toggle
    button.invoke = { toggle?(file.path) }
    let slot = model.content.annotations.headers[file.path]
    let next = slot?(file.path == currentPath ? accessory : nil)
    currentPath = file.path
    if next !== accessory {
      accessory?.removeFromSuperview()
      accessory = next
      if let next { addSubview(next) }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let height = accessory?.contentSizeThatFits(width: width * 0.5).height ?? 0
    #if os(macOS)
      let minimum: CGFloat = 28
    #else
      let minimum: CGFloat = 44
    #endif
    return CGSize(
      width: width, height: max(minimum, height + 4, name.intrinsicContentSize.height + 12))
  }

  override func placeContents() {
    let width = bounds.width
    let height = bounds.height
    let span = accessory?.contentSizeThatFits(width: width * 0.5).width ?? 0
    if let accessory {
      position(accessory, leading: width - 10 - span, top: 2, width: span, height: height - 4)
    }
    let end = width - 10 - (span > 0 ? span + 6 : 0)
    position(chevron, leading: 10, top: (height - 12) / 2, width: 12, height: 12)
    position(icon, leading: 28, top: (height - 15) / 2, width: 15, height: 15)
    let counts = stats.isHidden ? 0 : min(stats.intrinsicContentSize.width, max(0, end - 90))
    position(stats, leading: end - counts, top: 0, width: counts, height: height)
    let remainder = max(0, end - counts - 57)
    let title = min(name.intrinsicContentSize.width, remainder)
    position(name, leading: 49, top: 0, width: title, height: height)
    position(path, leading: 55 + title, top: 0, width: remainder - title - 6, height: height)
    divider.place(x: 0, y: height - 1, width: width, height: 1)
    position(button, leading: 0, top: 0, width: end, height: height)
  }

  private static func subtitle(_ file: StackedDiffFile) -> String {
    if let previous = file.renamedFrom { return "\(previous) \u{2192} \(file.path)" }
    switch file.kind {
    case .added: return "new file"
    case .deleted: return "deleted"
    case .renamed, .modified: return WorkspacePaths.directory(of: file.path)
    }
  }

  /// A file glyph carrying the change, as the web's status icons.
  static func symbol(_ kind: ChangedFileKind) -> String {
    switch kind {
    case .added: "doc.badge.plus"
    case .modified: "doc.badge.ellipsis"
    case .deleted: "doc.badge.minus"
    case .renamed: "arrow.right.doc.on.clipboard"
    }
  }

  /// The glyph's color: green added, amber modified, red deleted, blue renamed.
  static func color(_ kind: ChangedFileKind) -> NativeColor {
    switch kind {
    case .added: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .renamed: .systemBlue
    }
  }
}

// MARK: - Review Row

/// Reuses a control only for its own review anchor so active drafts survive header updates.
final class StackedReviewRow: WorkspaceSurface {
  private var item: NativeView?
  private var action: WorkspaceButton?
  private var identity: String?
  private var margins = ContentInsets.zero

  func show(_ entry: StackedDiffEntry, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    let same = entry.id == identity
    let previous = same ? item : nil
    identity = entry.id
    var child: NativeView?
    var expand: (@MainActor () -> Void)?
    switch entry.row {
    case .header(let file):
      let header = previous as? StackedFileHeader ?? StackedFileHeader(frame: .zero)
      header.show(file, model: model, context: context)
      child = header
      margins = .zero
    case .annotation(let location):
      child = location.view(in: model.content)?(previous)
      margins = ContentInsets(horizontal: 12, vertical: 4)
    case .notice(_, let text):
      child = label(text, reusing: previous)
      margins = ContentInsets(10)
    case .largeFile(let path, let lines):
      child = label("Large diff \u{2014} \(lines.formatted()) lines", reusing: previous)
      if let show = model.actions.showLargeFile { expand = { show(path) } }
      margins = ContentInsets(10)
    default: return
    }
    if child !== item {
      item?.removeFromSuperview()
      item = child
      if let child { addSubview(child) }
    }
    if let expand {
      let button = action ?? WorkspaceButton("Show diff")
      button.invoke = expand
      button.isEnabled = context.isEnabled
      display(button, when: true)
      action = button
    } else {
      action?.removeFromSuperview()
      action = nil
    }
    requestLayout()
  }

  private func label(_ text: String, reusing previous: NativeView?) -> WorkspaceLabel {
    let label = previous as? WorkspaceLabel ?? WorkspaceLabel(style: .caption, secondary: true)
    #if os(macOS)
      label.isSelectable = true
    #endif
    label.value = text
    return label
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let fitting = measure(width)
    return CGSize(
      width: width,
      height: ceil(max(fitting.item.height, fitting.button.height) + margins.vertical))
  }

  private func measure(_ width: CGFloat) -> (item: CGSize, button: CGSize) {
    let inner = max(1, width - margins.horizontal)
    let button = action?.contentSizeThatFits(width: inner / 2) ?? .zero
    let available = max(1, inner - (action == nil ? 0 : 12 + button.width))
    let size = item?.contentSizeThatFits(width: available) ?? .zero
    return (CGSize(width: available, height: size.height), button)
  }

  override func placeContents() {
    let sizes = measure(bounds.width)
    if let item {
      position(
        item, leading: margins.leading, top: margins.top, width: sizes.item.width,
        height: max(0, bounds.height - margins.vertical))
    }
    if let action {
      position(
        action, leading: bounds.width - margins.trailing - sizes.button.width,
        top: floor((bounds.height - sizes.button.height) / 2),
        width: sizes.button.width, height: sizes.button.height)
    }
  }
}
