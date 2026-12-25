import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Renders every file in a change set in a single scrollable diff view.
public struct StackedDiffView: WorkspaceScreen {
  private let files: [FileDiff], annotations: StackedDiffAnnotations
  /// Creates a stacked diff screen.
  public init(files: [FileDiff], annotations: StackedDiffAnnotations = StackedDiffAnnotations()) { (self.files, self.annotations) = (files, annotations) }
  static func placements(_ file: FileDiff, among anchors: Set<DiffLineAnchor>) -> [Int: [DiffLineAnchor]] {
    var (placed, result): (Set<DiffLineAnchor>, [Int: [DiffLineAnchor]]) = ([], [:])
    for (position, line) in file.hunks.flatMap(\.lines).enumerated() {
      for anchor in DiffLineAnchor.all(line, path: file.path) where anchors.contains(anchor) && placed.insert(anchor).inserted {
        result[position, default: []].append(anchor)
      }
    }
    return result
  }
  /// Creates the native stacked diff viewer.
  public func makeView() -> NativeView { makeBoundView(StackedViewer(frame: .zero)) }
  /// Updates an existing stacked diff viewer in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: StackedViewer.self, context: context) { $0.show(files, annotations: annotations) } }
}
private final class StackedViewer: WorkspaceSurface {
  private let jump = WorkspaceMenuButton(), totals = WorkspaceLabel(style: .caption, lines: 1), divider = NativeRule()
  private let all = WorkspaceButton("Collapse all files", symbol: "rectangle.compress.vertical", id: "workspace.diff.collapseAll", iconOnly: true)
  private var paths: [String] = [], list: NativeView?, collapsed: Set<String> = [], scroll: StackedDiffScroll?
  private var allCollapsed: Bool { !paths.isEmpty && paths.allSatisfy(collapsed.contains) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([jump, totals, all, divider])
    all.invoke = { [weak self] in
      guard let self else { return }
      collapsed = allCollapsed ? [] : Set(paths)
      refresh()
    }
    jump.commands = { [weak self] in
      self?.paths.map { path in
        WorkspaceCommand(title: path) { [weak self] in
          guard let self else { return }
          collapsed.remove(path)
          scroll = StackedDiffScroll(token: (scroll?.token ?? 0) + 1, target: .file(path))
          refresh()
        }
      } ?? []
    }
  }
  func show(_ files: [FileDiff], annotations: StackedDiffAnnotations) {
    paths = files.map(\.path)
    collapsed.formIntersection(paths)
    jump.show(files.count == 1 ? "1 file" : "\(files.count) files", symbol: "doc.on.doc", help: "Jump to a file")
    totals.attributedText = diffCountsText(added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
    all.setLabel(allCollapsed ? "Expand all files" : "Collapse all files", symbol: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
    var content = StackedDiffContent(files: files.map(StackedDiffFile.init(diff:))), actions = StackedDiffActions()
    (content.annotations, content.collapsed, content.scroll) = (annotations, collapsed, scroll)
    actions.toggle = { [weak self] path in
      guard let self else { return }
      if !collapsed.insert(path).inserted { collapsed.remove(path) }
      refresh()
    }
    let screen = StackedDiffList(content: content, actions: actions), view = list ?? screen.makeView()
    screen.update(view, context: context)
    display(view, when: true)
    list = view
  }
  override func placeContents() {
    let width = bounds.width, height: CGFloat = platformValue(mac: 34, touch: max(44, jump.intrinsicContentSize.height + 6))
    let (button, span) = (min(width / 4, height), min(width * 0.48, max(72, jump.intrinsicContentSize.width + 8)))
    position(jump, leading: 12, top: 4, width: span, height: height - 8)
    position(totals, leading: 20 + span, top: 0, width: width - span - button - 32, height: height)
    position(all, leading: width - button - 10, top: 0, width: button, height: height)
    divider.place(x: 0, y: height, width: width, height: 1)
    list?.place(x: 0, y: height + 1, width: width, height: bounds.height - height - 1)
  }
}
/// Scrollable multi-file diff list with collapsible headers, expansion, and review slots.
public struct StackedDiffList: WorkspaceScreen {
  private let content: StackedDiffContent, actions: StackedDiffActions
  /// Creates a stacked diff list screen.
  public init(content: StackedDiffContent, actions: StackedDiffActions = StackedDiffActions()) { (self.content, self.actions) = (content, actions) }
  /// Creates the native stacked diff list.
  public func makeView() -> NativeView { makeBoundView(StackedDiffPane(frame: .zero)) }
  /// Updates an existing stacked diff list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: StackedDiffPane.self, context: context) { $0.show(content, actions: actions) } }
}
struct StackedDiffPage {
  let layout: StackedDiffLayout, content: StackedDiffContent, actions: StackedDiffActions, split: Bool, width: CGFloat, height: CGFloat
  func review(line: DiffLine, path: String, hunk: Int?) -> PatchLineReview? {
    PatchLineReview(anchor: DiffLineAnchor.of(line, path: path), hunk: hunk,
      gutter: (DiffGutter.isCompact(width) ? DiffGutter.compactWidth : DiffGutter.width * 2) + 8, annotations: content.annotations)
  }
  func review(_ cell: SplitCell?, side: DiffLineAnchor.Side, path: String, hunk: Int?) -> PatchLineReview? {
    PatchLineReview(anchor: cell.map { DiffLineAnchor(path: path, side: side, line: $0.number) }, hunk: hunk, gutter: 52, annotations: content.annotations)
  }
}
private final class StackedDiffPane: WorkspaceSurface {
  private let projection = StackedDiffProjection(), scroll = PlatformStackedDiffScroll()
  private var content: StackedDiffContent?, actions = StackedDiffActions(), renderedSize: CGSize?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(scroll)
    identify("workspace.stacked-diff")
  }
  func show(_ content: StackedDiffContent, actions: StackedDiffActions) {
    (self.content, self.actions, renderedSize) = (content, actions, nil)
    _ = CodeTypography.shared.nativeFont(size: 12)
  }
  override func placeContents() {
    guard let content, bounds.width > 0, renderedSize != bounds.size else { return }
    renderedSize = bounds.size
    scroll.place(in: bounds)
    let split = content.layout.resolved(width: bounds.width) == .split
    scroll.show(StackedDiffPage(layout: projection.layout(content, split: split, expands: actions.expand != nil),
      content: content, actions: actions, split: split, width: bounds.width, height: bounds.height), environment: context)
  }
}
struct PatchLineReview {
  let anchor: DiffLineAnchor, hunk: Int, gutter: CGFloat
  private let annotations: StackedDiffAnnotations, select: @MainActor (DiffLineSelection) -> Void
  init?(anchor: DiffLineAnchor?, hunk: Int?, gutter: CGFloat, annotations: StackedDiffAnnotations) {
    guard let anchor, let hunk, let select = annotations.select else { return nil }
    (self.anchor, self.hunk, self.gutter, self.annotations, self.select) = (anchor, hunk, gutter, annotations, select)
  }
  var label: String { "Comment on line \(anchor.line)" }
  var selected: Bool { annotations.selection?.contains(anchor) == true }
  func choose(extend: Bool = false) {
    let single = DiffLineSelection(path: anchor.path, side: anchor.side, start: anchor.line, end: anchor.line, hunk: hunk)
    select(extend ? annotations.selection?.extended(to: anchor, hunk: hunk) ?? single : single)
  }
}
final class StackedDiffProjection {
  private struct Inputs: Equatable {
    let files: [StackedDiffFile], collapsed: Set<String>, shownLargeFiles: Set<String>, context: [String: DiffContextState]
    let highlight: DiffFindMatch?, fileAnnotations: Set<String>, lineAnnotations: Set<DiffLineAnchor>, hasFooter: Bool, split: Bool, expands: Bool
  }
  private var inputs: Inputs?, latest: StackedDiffLayout?
  func layout(_ content: StackedDiffContent, split: Bool, expands: Bool) -> StackedDiffLayout {
    let next = Inputs(files: content.files, collapsed: content.collapsed, shownLargeFiles: content.shownLargeFiles, context: content.context,
      highlight: content.highlight, fileAnnotations: Set(content.annotations.files.keys), lineAnnotations: Set(content.annotations.lines.keys),
      hasFooter: content.footer != nil, split: split, expands: expands)
    if let latest, inputs == next { return latest }
    let layout = StackedDiffLayout(content, split: split, expands: expands)
    (inputs, latest) = (next, layout)
    return layout
  }
}
nonisolated enum StackedDiffRow: Sendable {
  case header(StackedDiffFile), notice(path: String, text: String), largeFile(path: String, lines: Int)
  case hunk(path: String, index: Int, header: String), gap(path: String, gap: DiffGap, header: String?, hidden: Int?)
  case line(path: String, hunk: Int?, line: DiffLine, highlight: Range<Int>?)
  case split(path: String, hunk: Int?, left: SplitCell?, right: SplitCell?, highlight: SplitHighlight?)
  case annotation(StackedDiffAnnotation)
}
nonisolated enum StackedDiffAnnotation: Sendable {
  case file(String), line(DiffLineAnchor), footer
  @MainActor func view(in content: StackedDiffContent) -> WorkspaceReviewSlot? {
    switch self {
    case .file(let path): content.annotations.files[path]
    case .line(let anchor): content.annotations.lines[anchor]
    case .footer: content.footer
    }
  }
}
nonisolated struct SplitHighlight: Hashable, Sendable { let side: DiffLineAnchor.Side, range: Range<Int> }
nonisolated struct StackedDiffEntry: Identifiable, Sendable { let id: String, row: StackedDiffRow }
final class StackedDiffLayout {
  private var measuredWidth: (font: NativeFont, source: CGFloat)?
  private(set) var rows: [StackedDiffEntry] = [], lineIDs: [DiffLineAnchor: String] = [:], paths: [String: (index: Int, path: String)] = [:]
  func unifiedWidth(viewport: CGFloat) -> CGFloat {
    Self.unifiedWidth(source: sourceWidth(font: CodeTypography.shared.nativeFont(size: 12)), viewport: viewport)
  }
  func sourceWidth(font: NativeFont) -> CGFloat {
    if measuredWidth?.font != font {
      let measure = PatchLineMeasure(font: font)
      measuredWidth = (font, rows.reduce(CGFloat.zero) { widest, entry in
        if case .line(_, _, let line, let mark) = entry.row { max(widest, measure.width(of: line, highlight: mark)) } else { widest }
      })
    }
    return measuredWidth?.source ?? 0
  }
  static func unifiedWidth(source: CGFloat, viewport: CGFloat) -> CGFloat {
    max(viewport, PatchLineFace.unifiedCodeOffset(compact: DiffGutter.isCompact(viewport)) + source + 20)
  }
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
    if content.footer != nil { rows.append(StackedDiffEntry(id: "footer", row: .annotation(.footer))) }
  }
  func id(of target: StackedDiffScroll.Target) -> String? {
    switch target {
    case .file(let path): FileRows.headerID(path)
    case .line(let path, let side, let line): lineIDs[DiffLineAnchor(path: path, side: side, line: line)] ?? FileRows.headerID(path)
    }
  }
  func rowIndex(of target: StackedDiffScroll.Target) -> Int? { id(of: target).flatMap { paths[$0]?.index } }
  func filePath(at index: Int) -> String? { rows.indices.contains(index) ? paths[rows[index].id]?.path : nil }
}
private struct FileRows {
  let file: StackedDiffFile, content: StackedDiffContent, split: Bool, expands: Bool
  var rows: [(String, StackedDiffRow)] = [], lineIDs: [DiffLineAnchor: String] = [:]
  private var placed: Set<DiffLineAnchor> = [], sequence = 0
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
    let notice: String? = if let diff = file.diff {
      diff.binary ? "Binary file" : diff.tooLarge ? "This change is too large to show."
        : (diff.hunks.isEmpty && file.renamedFrom != nil ? "File renamed without changes." : nil)
    } else { "No text diff available for this file." }
    if let notice { append(.notice(path: path, text: notice), kind: "n") }
    else if file.unifiedLineCount > StackedDiffContent.largeDiffLines, !content.shownLargeFiles.contains(path) {
      append(.largeFile(path: path, lines: file.unifiedLineCount), kind: "g")
    } else if let diff = file.diff { hunks(diff) }
  }
  private mutating func hunks(_ diff: FileDiff) {
    let context = content.context[path], gaps = expands ? DiffContext.gaps(diff, lineCount: context?.text?.lines.count) : []
    let byIndex = Dictionary(gaps.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first }), splitRows = split ? Self.splitRows(diff) : [:]
    for (index, hunk) in diff.hunks.enumerated() {
      if let gap = byIndex[index] { self.gap(gap, header: hunk.header, context: context) }
      else { append(.hunk(path: path, index: index, header: hunk.header), kind: "k") }
      if split { for (left, right) in splitRows[index] ?? [] { lineRow(left: left, right: right, hunk: index) } }
      else { for line in hunk.lines { lineRow(line, hunk: index) } }
    }
    if let trailing = byIndex[diff.hunks.count] { gap(trailing, header: nil, context: context) }
  }
  private mutating func gap(_ gap: DiffGap, header: String?, context: DiffContextState?) {
    let reveal = context?.reveals[gap.index] ?? DiffGapReveal()
    let shown = context?.text.map { DiffContext.revealed(gap, reveal, lines: $0.lines) }, hidden = DiffContext.hidden(gap, reveal)
    for line in shown?.top ?? [] { contextRow(line) }
    if hidden != 0 || shown == nil { append(.gap(path: path, gap: gap, header: header, hidden: hidden), kind: "p") }
    for line in shown?.bottom ?? [] { contextRow(line) }
  }
  private mutating func contextRow(_ line: DiffLine) {
    if split {
      lineRow(left: line.oldNumber.map { SplitCell(kind: .context, number: $0, text: line.text) },
        right: line.newNumber.map { SplitCell(kind: .context, number: $0, text: line.text) }, hunk: nil)
    } else { lineRow(line, hunk: nil) }
  }
  private mutating func lineRow(_ line: DiffLine, hunk: Int?) {
    let side: DiffLineAnchor.Side = line.kind == .removed ? .old : .new
    append(.line(path: path, hunk: hunk, line: line, highlight: highlight(side, side == .old ? line.oldNumber : line.newNumber)), kind: "l")
    record(DiffLineAnchor.all(line, path: path))
  }
  private mutating func lineRow(left: SplitCell?, right: SplitCell?, hunk: Int?) {
    let mark: SplitHighlight? =
      if let range = left.flatMap({ $0.kind == .removed ? highlight(.old, $0.number) : nil }) { SplitHighlight(side: .old, range: range) }
      else if let range = right.flatMap({ highlight(.new, $0.number) }) { SplitHighlight(side: .new, range: range) }
      else { nil }
    append(.split(path: path, hunk: hunk, left: left, right: right, highlight: mark), kind: "l")
    var anchors: [DiffLineAnchor] = []
    if let left, left.kind != .added { anchors.append(DiffLineAnchor(path: path, side: .old, line: left.number)) }
    if let right, right.kind != .removed { anchors.append(DiffLineAnchor(path: path, side: .new, line: right.number)) }
    record(anchors)
  }
  private mutating func record(_ anchors: [DiffLineAnchor]) {
    guard let id = rows.last?.0 else { return }
    for anchor in anchors where lineIDs[anchor] == nil { lineIDs[anchor] = id }
    for anchor in anchors where content.annotations.lines[anchor] != nil && placed.insert(anchor).inserted { append(.annotation(.line(anchor)), kind: "a") }
  }
  private func highlight(_ side: DiffLineAnchor.Side, _ number: UInt64?) -> Range<Int>? {
    guard let match = content.highlight, match.target.kind == .line, match.target.path == path, match.target.side == side, match.target.line == number else { return nil }
    return match.range
  }
  static func splitRows(_ diff: FileDiff) -> [Int: [(SplitCell?, SplitCell?)]] {
    var (result, current): ([Int: [(SplitCell?, SplitCell?)]], Int) = ([:], 0)
    for row in diff.splitRows {
      switch row {
      case .hunk(let index, _): current = Int(index)
      case .line(let left, let right): result[current, default: []].append((left, right))
      }
    }
    return result
  }
}
final class StackedDiffWidth {
  private weak var layout: StackedDiffLayout?
  private var font: NativeFont?, task: Task<Void, Never>?, sourceWidth: CGFloat = 0
  deinit { task?.cancel() }
  func prepare(_ model: StackedDiffPage, changed: @escaping @MainActor () -> Void) {
    let (next, nextFont) = (model.split ? nil : model.layout, CodeTypography.shared.nativeFont(size: 12))
    guard layout !== next || font != nextFont else { return }
    task?.cancel()
    (layout, font, sourceWidth) = (next, nextFont, 0)
    guard let next else { return }
    let firstPage = Int(max(1, min(CGFloat(next.rows.count), ceil(model.height / WorkspaceTheme.lineHeight) + 1))), measure = PatchLineMeasure(font: nextFont)
    for entry in next.rows.prefix(firstPage) {
      if case .line(_, _, let line, let mark) = entry.row { sourceWidth = max(sourceWidth, measure.width(of: line, highlight: mark)) }
    }
    guard firstPage < next.rows.count else { return }
    sourceWidth = max(sourceWidth, markedWidth(in: model, font: nextFont))
    let (rows, name, size) = (next.rows, nextFont.fontName, nextFont.pointSize)
    task = Task.detached { [weak self] in
      let measured = Self.measure(rows, name: name, size: size)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        guard let self, !Task.isCancelled, let layout = self.layout, let font = self.font else { return }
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
  func width(viewport: CGFloat) -> CGFloat { StackedDiffLayout.unifiedWidth(source: sourceWidth, viewport: viewport) }
  private func markedWidth(in model: StackedDiffPage, font: NativeFont) -> CGFloat {
    guard let match = model.content.highlight, let side = match.target.side, let line = match.target.line,
      let index = model.layout.rowIndex(of: .line(path: match.target.path, side: side, line: line)),
      case .line(_, _, let value, let mark) = model.layout.rows[index].row else { return 0 }
    return PatchLineMeasure(font: font).width(of: value, highlight: mark)
  }
  nonisolated private static func measure(_ rows: [StackedDiffEntry], name: String, size: CGFloat) -> CGFloat? {
    guard let font = NativeFont(name: name, size: size) else { return nil }
    let measure = PatchLineMeasure(font: font)
    var widest: CGFloat = 0
    for entry in rows {
      guard !Task.isCancelled else { return nil }
      if case .line(_, _, let line, _) = entry.row { widest = max(widest, measure.width(of: line)) }
    }
    return widest
  }
}
private final class StackedFileHeader: WorkspaceSurface {
  private let chevron = WorkspaceSymbol(), icon = WorkspaceSymbol(), name = WorkspaceLabel(style: .heading, lines: 1)
  private let path = WorkspaceLabel(style: .caption, secondary: true, lines: 1), stats = WorkspaceLabel(style: .caption, lines: 1)
  private let button = WorkspaceButton("", iconOnly: true), divider = NativeRule()
  private var accessory: NativeView?, currentPath: String?
  override init(frame: CGRect) {
    super.init(frame: frame)
    path.lineBreakMode = .byTruncatingHead
    setSurface(background: .surfaceFill)
    button.setHelp("Shows or hides this file's changes")
    button.makeTransparent()
    addSubviews([chevron, icon, name, path, stats, divider, button])
  }
  func show(_ file: StackedDiffFile, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    let collapsed = model.content.collapsed.contains(file.path), (symbol, color) = Self.badge(file.kind)
    chevron.show(symbol: collapsed ? "chevron.forward" : "chevron.down")
    icon.show(symbol: symbol, tintColor: color)
    setSurface(background: .surfaceFill)
    let subtitle = file.renamedFrom.map { "\($0) \u{2192} \(file.path)" } ?? (file.kind == .added ? "new file" : file.kind == .deleted ? "deleted" : WorkspacePaths.directory(of: file.path))
    (name.value, path.value, stats.isHidden, button.isEnabled) = (WorkspacePaths.name(of: file.path), subtitle, file.added == nil && file.removed == nil, context.isEnabled)
    stats.attributedText = diffCountsText(added: file.added, removed: file.removed)
    button.rename("\(file.path), \(collapsed ? "collapsed" : "expanded")")
    button.setToolTip(file.renamedFrom.map { "\($0) \u{2192} \(file.path)" } ?? file.path)
    let toggle = model.actions.toggle, next = model.content.annotations.headers[file.path]?(file.path == currentPath ? accessory : nil)
    currentPath = file.path
    button.invoke = { toggle?(file.path) }
    installChild(&accessory, next)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width, height = accessory?.contentSizeThatFits(width: width * 0.5).height ?? 0
    return CGSize(width: width, height: max(platformValue(mac: 28, touch: 44), height + 4, name.intrinsicContentSize.height + 12))
  }
  override func placeContents() {
    let (width, height) = (bounds.width, bounds.height), span = accessory?.contentSizeThatFits(width: width * 0.5).width ?? 0
    if let accessory { position(accessory, leading: width - 10 - span, top: 2, width: span, height: height - 4) }
    let end = width - 10 - (span > 0 ? span + 6 : 0), counts = stats.isHidden ? 0 : min(stats.intrinsicContentSize.width, max(0, end - 90))
    let remainder = max(0, end - counts - 57), title = min(name.intrinsicContentSize.width, remainder)
    position(chevron, leading: 10, top: (height - 12) / 2, width: 12, height: 12)
    position(icon, leading: 28, top: (height - 15) / 2, width: 15, height: 15)
    position(stats, leading: end - counts, top: 0, width: counts, height: height)
    position(name, leading: 49, top: 0, width: title, height: height)
    position(path, leading: 55 + title, top: 0, width: remainder - title - 6, height: height)
    divider.place(x: 0, y: height - 1, width: width, height: 1)
    position(button, leading: 0, top: 0, width: end, height: height)
  }
  private static func badge(_ kind: ChangedFileKind) -> (String, NativeColor) {
    switch kind {
    case .added: ("doc.badge.plus", .systemGreen)
    case .modified: ("doc.badge.ellipsis", .systemOrange)
    case .deleted: ("doc.badge.minus", .systemRed)
    case .renamed: ("arrow.right.doc.on.clipboard", .systemBlue)
    }
  }
}
final class StackedReviewRow: WorkspaceMeasuredSurface {
  private var item: NativeView?, action: WorkspaceButton?, identity: String?, margins = ContentInsets.zero
  func show(_ entry: StackedDiffEntry, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    let previous = entry.id == identity ? item : nil
    identity = entry.id
    var child: NativeView?, expand: (@MainActor () -> Void)?
    switch entry.row {
    case .header(let file):
      let header = previous as? StackedFileHeader ?? StackedFileHeader(frame: .zero)
      header.show(file, model: model, context: context)
      (child, margins) = (header, .zero)
    case .annotation(let location): (child, margins) = (location.view(in: model.content)?(previous), ContentInsets(horizontal: 12, vertical: 4))
    case .notice(_, let text): (child, margins) = (label(text, reusing: previous), ContentInsets(10))
    case .largeFile(let path, let lines):
      (child, margins) = (label("Large diff \u{2014} \(lines.formatted()) lines", reusing: previous), ContentInsets(10))
      if let show = model.actions.showLargeFile { expand = { show(path) } }
    default: return
    }
    installChild(&item, child)
    if let expand {
      let button = reuseChild(&action) { WorkspaceButton("Show diff") }
      button.isEnabled = context.isEnabled
      button.invoke = { expand() }
    } else { installChild(&action, nil) }
    requestLayout()
  }
  private func label(_ text: String, reusing previous: NativeView?) -> WorkspaceLabel {
    let label = previous as? WorkspaceLabel ?? WorkspaceLabel(style: .caption, secondary: true)
    label.setSelectable()
    label.value = text
    return label
  }
  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let inner = max(1, width - margins.horizontal), button = action?.contentSizeThatFits(width: inner / 2) ?? .zero
    let available = max(1, inner - (action == nil ? 0 : 12 + button.width)), itemHeight = item?.contentSizeThatFits(width: available).height ?? 0
    let total = ceil(max(itemHeight, button.height) + margins.vertical)
    if place {
      let height = bounds.height
      if let item { position(item, leading: margins.leading, top: margins.top, width: available, height: max(0, height - margins.vertical)) }
      if let action { position(action, leading: width - margins.trailing - button.width, top: floor((height - button.height) / 2), width: button.width, height: button.height) }
    }
    return CGSize(width: width, height: total)
  }
}
