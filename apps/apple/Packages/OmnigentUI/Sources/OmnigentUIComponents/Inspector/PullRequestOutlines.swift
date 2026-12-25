import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestOutlineRows {
  struct Row {
    let node: PullRequestFileTree
    let depth: Int
  }
  struct Toggle {
    let expanded: Bool
    let changedRows: Range<Int>
  }
  private var files: [PullRequestTreeFile] = []
  private var roots: [PullRequestFileTree] = []
  private(set) var collapsed: Set<String> = []
  private(set) var rows: [Row] = []

  mutating func update(files: [PullRequestTreeFile], collapsed: Set<String>) -> Bool {
    let changedFiles = files != self.files
    guard changedFiles || collapsed != self.collapsed else { return false }
    if changedFiles { (self.files, roots) = (files, PullRequestFileTree.build(files)) }
    self.collapsed = collapsed
    let previous = rows
    rows = visible(roots, at: 0)
    return !previous.elementsEqual(rows, by: { $0.node.id == $1.node.id })
  }

  mutating func toggle(row index: Int) -> Toggle? {
    guard rows.indices.contains(index), case .folder(_, let path, let children) = rows[index].node
    else { return nil }
    let (depth, start) = (rows[index].depth, index + 1)
    if collapsed.remove(path) != nil {
      let opened = visible(children, at: depth + 1)
      rows.insert(contentsOf: opened, at: start)
      return Toggle(expanded: true, changedRows: start..<(start + opened.count))
    }
    collapsed.insert(path)
    let end = rows[start...].firstIndex { $0.depth <= depth } ?? rows.endIndex
    rows.removeSubrange(start..<end)
    return Toggle(expanded: false, changedRows: start..<end)
  }

  private func visible(_ nodes: [PullRequestFileTree], at depth: Int) -> [Row] {
    var result: [Row] = []
    func append(_ children: [PullRequestFileTree], at level: Int) {
      for node in children {
        result.append(Row(node: node, depth: level))
        if case .folder(_, let path, let descendants) = node, !collapsed.contains(path) {
          append(descendants, at: level + 1)
        }
      }
    }
    append(nodes, at: depth)
    return result
  }
}

struct PullRequestCheckOutline {
  let groups: [PullRequestCheckGroup]
  @NativeValue var expanded: Set<PullRequestCheckGroup.Bucket>
  let open: (@MainActor (URL) -> Void)?
}

struct PullRequestFileOutline {
  let files: [PullRequestTreeFile]
  let activePath: String?
  let viewedPaths: Set<String>
  @NativeValue var collapsed: Set<String>
  let jump: (@MainActor (String) -> Void)?
}

private final class OutlineFileRowBody: NativeLayoutView {
  struct Style: Equatable {
    let fileFont: NativeFont
    let folderFont: NativeFont
    let statFont: NativeFont
    let added: NativeColor
    let removed: NativeColor
    let selection: NativeColor
    var glyphPointSize: CGFloat?
    var markPointSize: CGFloat?
  }
  struct Info {
    let path: String
    let isFolder: Bool
    let isActive: Bool
    let id: String
    let label: String
    let value: String
  }
  let mark = NativeIcon()
  let glyph = NativeIcon()
  let name = NativeLabel(lines: 1)
  let added = NativeLabel(lines: 1)
  let removed = NativeLabel(lines: 1)
  private let row = prRow(
    spacing: Theme.Spacing.extraSmall, insets: .init(trailing: Theme.Spacing.small))
  var collapseHiddenMark = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    for child in [mark, glyph, name, added, removed] as [NativeView] {
      child.configureAccessibility(isElement: false)
    }
    row.append(mark, fixed: 12)
    row.append(glyph, fixed: platformValue(mac: 14, ios: 16))
    row.append(name, share: 1)
    row.append(added)
    row.append(removed)
    addSubview(row)
  }

  func setLeadingIndent(_ indent: CGFloat) {
    row.insets = ContentInsets(leading: indent, trailing: Theme.Spacing.small)
  }

  func apply(
    _ node: PullRequestFileTree, active: String?, viewed: Set<String>, expanded: Bool,
    markSymbol: (Bool, Bool) -> String?, hideUnviewedMark: Bool = false, style: Style
  ) -> Info {
    (added.font, removed.font, added.textColor, removed.textColor) = (
      style.statFont, style.statFont, style.added, style.removed
    )
    let info: Info
    let isViewed: Bool
    switch node {
    case .folder(let folderName, let folderPath, _):
      isViewed = false
      glyph.show(symbol: "folder", pointSize: style.glyphPointSize, tintColor: .secondaryLabel)
      (name.value, name.font, name.textColor, name.lineBreakMode) = (
        folderName, style.folderFont, .primaryLabel, .byTruncatingHead
      )
      (added.value, removed.value, added.isHidden, removed.isHidden) = ("", "", true, true)
      info = Info(
        path: folderPath, isFolder: true, isActive: false, id: "pr-tree-folder-\(folderPath)",
        label: folderName, value: expanded ? "Expanded" : "Collapsed")
    case .file(let fileName, let file):
      isViewed = viewed.contains(file.path)
      let (plus, minus) = (file.added.map { "+\($0)" }, file.removed.map { "−\($0)" })
      glyph.show(
        symbol: PullRequestFileGlyph.symbol(file.kind), pointSize: style.glyphPointSize,
        tintColor: PullRequestFileGlyph.color(file.kind))
      (name.value, name.font, name.textColor, name.lineBreakMode) = (
        fileName, style.fileFont, isViewed ? .secondaryLabel : .primaryLabel, .byTruncatingMiddle
      )
      (added.value, removed.value, added.isHidden, removed.isHidden) = (
        plus ?? "", minus ?? "", plus == nil, minus == nil
      )
      info = Info(
        path: file.path, isFolder: false, isActive: active == file.path,
        id: "pr-tree-file-\(file.path)", label: isViewed ? "Viewed, \(file.path)" : file.path,
        value: [plus, minus].compactMap { $0 }.joined(separator: " "))
    }
    mark.isHidden = collapseHiddenMark && info.isFolder
    mark.setOpacity(hideUnviewedMark && !isViewed ? 0 : 1)
    mark.show(
      symbol: markSymbol(info.isFolder, isViewed), pointSize: style.markPointSize,
      tintColor: .secondaryLabel)
    setSurface(
      background: info.isActive ? style.selection : nil, cornerRadius: Theme.Radius.small / 2)
    row.invalidateMeasurement()
    return info
  }
}

#if os(macOS)
  class PullRequestOutlineView: NSOutlineView {
    var activate: ((Int) -> Void)?

    func configure(
      columnID: String, indent: CGFloat, label: String, id: String? = nil,
      owner: any NSOutlineViewDataSource & NSOutlineViewDelegate,
      onActivate: @escaping (Int) -> Void
    ) {
      let column = NSTableColumn(identifier: .init(columnID))
      (column.minWidth, column.resizingMask) = (0, .autoresizingMask)
      addTableColumn(column)
      unsafe outlineTableColumn = column
      (style, rowHeight, intercellSpacing, indentationPerLevel) = (.plain, 22, .zero, indent)
      (headerView, backgroundColor, allowsColumnReordering) = (nil, .clear, false)
      (columnAutoresizingStyle, dataSource, delegate, activate) = (
        .lastColumnOnlyAutoresizingStyle, owner, owner, onActivate
      )
      configureAccessibility(id: id, label: label)
    }

    func makeCell<Cell: NSTableCellView>(_ id: String, make: () -> Cell) -> Cell {
      let identifier = NSUserInterfaceItemIdentifier(id)
      let cell = makeView(withIdentifier: identifier, owner: nil) as? Cell ?? make()
      cell.identifier = identifier
      return cell
    }
    func cell<Cell: NSTableCellView>(for item: Any) -> Cell? {
      let index = row(forItem: item)
      return index >= 0 ? view(atColumn: 0, row: index, makeIfNecessary: false) as? Cell : nil
    }
    func toggleExpanded(_ item: Any) {
      if isItemExpanded(item) { collapseItem(item) } else { expandItem(item) }
    }
    override func keyDown(with event: NSEvent) {
      if selectedRow >= 0,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == " "
      {
        activate?(selectedRow)
      } else {
        super.keyDown(with: event)
      }
    }
  }

  final class OutlineNode<Value>: NSObject {
    let value: Value
    private var buildChildren: (() -> [OutlineNode])?
    private var cached: [OutlineNode]?
    var children: [OutlineNode] {
      if let cached { return cached }
      let built = buildChildren?() ?? []
      (cached, buildChildren) = (built, nil)
      return built
    }
    init(_ value: Value, children: [OutlineNode] = []) { (self.value, cached) = (value, children) }
    init(_ value: Value, lazy: @escaping () -> [OutlineNode]) {
      (self.value, buildChildren) = (value, lazy)
    }
  }

  class OutlineTreeController<Value>: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outline: PullRequestOutlineView
    var rootNodes: [OutlineNode<Value>] = []
    private var restoringExpansion = false

    init(
      outline: PullRequestOutlineView, columnID: String, indent: CGFloat, label: String,
      id: String? = nil
    ) {
      self.outline = outline
      super.init()
      outline.configure(columnID: columnID, indent: indent, label: label, id: id, owner: self) {
        [weak self] row in self?.activate(row: row)
      }
    }

    func view(for node: OutlineNode<Value>) -> NSView? { nil }
    func didToggle(_ node: OutlineNode<Value>, expanded: Bool) {}
    func activate(row: Int) {}
    func node(at row: Int) -> OutlineNode<Value>? {
      row >= 0 ? outline.item(atRow: row) as? OutlineNode<Value> : nil
    }
    func withRestoringExpansion(_ body: () -> Void) {
      restoringExpansion = true
      defer { restoringExpansion = false }
      body()
    }
    func forEachVisibleCell<Cell: NSTableCellView>(_ body: (Cell, OutlineNode<Value>) -> Void) {
      let range = outline.rows(in: outline.visibleRect)
      guard range.location != NSNotFound else { return }
      for row in range.location..<NSMaxRange(range) {
        if let item = node(at: row),
          let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell
        {
          body(cell, item)
        }
      }
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      (item as? OutlineNode<Value>)?.children.count ?? rootNodes.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      ((item as? OutlineNode<Value>)?.children ?? rootNodes)[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
      !((item as? OutlineNode<Value>)?.children.isEmpty ?? true)
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any)
      -> NSView?
    { (item as? OutlineNode<Value>).flatMap(view(for:)) }
    func outlineViewItemDidExpand(_ notification: Notification) { handleToggle(notification, true) }
    func outlineViewItemDidCollapse(_ notification: Notification) {
      handleToggle(notification, false)
    }
    private func handleToggle(_ notification: Notification, _ expanded: Bool) {
      guard !restoringExpansion,
        let node = notification.userInfo?["NSObject"] as? OutlineNode<Value>
      else { return }
      didToggle(node, expanded: expanded)
    }
  }

  final class PullRequestOutlineCell: NSTableCellView {
    private static let rowStyle = OutlineFileRowBody.Style(
      fileFont: .systemFont(ofSize: NSFont.systemFontSize),
      folderFont: .systemFont(ofSize: NSFont.systemFontSize, weight: .medium),
      statFont: .monospacedDigit(size: NSFont.smallSystemFontSize),
      added: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
      },
      removed: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
      },
      selection: .quaternaryLabelColor)
    private let body = OutlineFileRowBody()
    private let button = NSButton()
    var press: (() -> Void)?
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      body.collapseHiddenMark = true
      button.configurePlainPress(target: self, action: #selector(activate))
      addSubview(body)
      addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ node: PullRequestFileTree, active: String?, viewed: Set<String>, expanded: Bool) {
      let info = body.apply(
        node, active: active, viewed: viewed, expanded: expanded,
        markSymbol: { _, _ in "checkmark" }, hideUnviewedMark: true, style: Self.rowStyle)
      button.configureAccessibility(
        id: info.id, label: info.label, value: info.value, selected: info.isActive)
      button.setToolTip(info.path)
      needsLayout = true
    }

    @objc private func activate() { press?() }
    override func layout() {
      super.layout()
      body.place(in: bounds)
      button.place(in: bounds)
    }
  }

  extension PullRequestCheckOutline: NativeControlConfiguration {
    typealias Coordinator = CheckOutlineController
    typealias Control = NSOutlineView
    func makeCoordinator() -> CheckOutlineController { CheckOutlineController() }
    func makeControl(context: Context) -> NSOutlineView { context.coordinator.outline }
    func refresh(_ outline: NSOutlineView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }
    func measure(_ proposal: ControlSizeLimit, control nsView: NSOutlineView, context: Context)
      -> CGSize?
    {
      let rows = groups.reduce(0) { $0 + 1 + (expanded.contains($1.bucket) ? $1.runs.count : 0) }
      return CGSize(
        width: proposal.width ?? nsView.frame.width, height: CGFloat(rows) * nsView.rowHeight)
    }
  }

  struct CheckOutlineItem {
    let key: PullRequestCheckRow
    let title: String
    var bucket: PullRequestCheckGroup.Bucket { key.bucket }
    var run: PullRequestCheckGroup.Run? { key.job }
  }

  final class CheckOutlineController: OutlineTreeController<CheckOutlineItem> {
    private var shown: PullRequestCheckOutline?
    private var colors: [PullRequestCheckGroup.Bucket: NSColor] = [:]
    private var expanded: Set<PullRequestCheckGroup.Bucket> = []

    init() {
      super.init(outline: CheckOutlineView(), columnID: "check", indent: 14, label: "Checks")
    }

    override func view(for node: OutlineNode<CheckOutlineItem>) -> NSView? {
      let cell = outline.makeCell("check") { CheckOutlineCell() }
      configure(cell, node)
      return cell
    }

    override func didToggle(_ node: OutlineNode<CheckOutlineItem>, expanded: Bool) {
      guard let shown else { return }
      if expanded {
        self.expanded.insert(node.value.bucket)
      } else {
        self.expanded.remove(node.value.bucket)
      }
      shown.expanded = self.expanded
      if let cell: CheckOutlineCell = outline.cell(for: node) { configure(cell, node) }
    }

    func update(_ model: PullRequestCheckOutline, environment: NativeViewContext) {
      let previous = shown
      let palette = Dictionary(
        uniqueKeysWithValues: model.groups.map {
          ($0.bucket, PullRequestChecksSection.color($0.bucket).resolve(in: environment))
        })
      let (recolor, reload) = (palette != colors, previous?.groups != model.groups)
      (shown, colors) = (model, palette)
      withRestoringExpansion {
        let selected = node(at: outline.selectedRow)
        if reload {
          rootNodes = model.groups.map { group in
            OutlineNode(
              CheckOutlineItem(
                key: .group(group.bucket), title: "\(group.count) \(group.bucket.rawValue)")
            ) {
              PullRequestCheckRow.jobs(in: group).map {
                OutlineNode(CheckOutlineItem(key: $0, title: $0.job?.name ?? ""))
              }
            }
          }
          outline.reloadData()
        }
        if reload || expanded != model.expanded {
          expanded = model.expanded
          for group in rootNodes {
            if model.expanded.contains(group.value.bucket) {
              outline.expandItem(group)
            } else {
              outline.collapseItem(group)
            }
          }
          restore(selected)
        }
        if recolor && !reload {
          forEachVisibleCell { if let cell = $0 as? CheckOutlineCell { configure(cell, $1) } }
        }
      }
    }

    private func restore(_ selected: OutlineNode<CheckOutlineItem>?) {
      guard let selected else { return }
      guard let model = shown,
        let key = selected.value.key.restored(in: model.groups, expanded: expanded),
        let group = rootNodes.first(where: { $0.value.bucket == key.bucket })
      else {
        outline.deselectAll(nil)
        return
      }
      let target = key.job == nil ? group : group.children.first { $0.value.key == key } ?? group
      let row = outline.row(forItem: target)
      if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
    }

    override func activate(row: Int) {
      guard let item = node(at: row) else { return }
      if let run = item.value.run {
        if let url = run.url { shown?.open?(url) }
      } else {
        outline.toggleExpanded(item)
      }
    }

    private func configure(_ cell: CheckOutlineCell, _ item: OutlineNode<CheckOutlineItem>) {
      let value = item.value
      let symbol = value.run == nil ? PullRequestChecksSection.symbol(value.bucket) : nil
      cell.show(value.title, symbol: symbol, color: colors[value.bucket], url: value.run?.url)
      cell.setAccessibilityValue(
        value.run == nil ? (outline.isItemExpanded(item) ? "Expanded" : "Collapsed") : nil)
      cell.activate = { [weak self, weak item] in
        guard let self, let item else { return }
        activate(row: outline.row(forItem: item))
      }
    }
  }

  final class CheckOutlineView: PullRequestOutlineView {
    private weak var pressed: NSObject?
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit is NSButton ? self : hit
    }
    override func mouseDown(with event: NSEvent) {
      let index = row(at: convert(event.locationInWindow, from: nil))
      guard index >= 0, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
      else {
        super.mouseDown(with: event)
        return
      }
      pressed = item(atRow: index) as? NSObject
      focusKeyboard()
      selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }
    override func mouseUp(with event: NSEvent) {
      guard let pressed else {
        super.mouseUp(with: event)
        return
      }
      self.pressed = nil
      let index = row(at: convert(event.locationInWindow, from: nil))
      if index >= 0, item(atRow: index) as? NSObject === pressed { activate?(index) }
    }
  }

  final class CheckOutlineCell: NSTableCellView {
    private let icon = NativeIcon()
    private let label = NativeLabel(lines: 1)
    private let row = prRow(spacing: Theme.Spacing.extraSmall)
    var activate: (() -> Void)?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [icon, label] as [NativeView] { view.configureAccessibility(isElement: false) }
      row.append(icon, fixed: 14)
      row.append(label, share: 1)
      addSubview(row)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ text: String, symbol: String?, color: NSColor?, url: URL?) {
      let enabled = symbol != nil || url != nil
      (label.value, label.textColor) = (
        text, symbol == nil ? (enabled ? .primaryLabel : .disabledLabel) : color
      )
      icon.isHidden = symbol == nil
      icon.show(symbol: symbol, tintColor: color)
      setToolTip(url.map { "\(text)\n\($0.absoluteString)" } ?? text)
      configureAccessibility(label: text, role: symbol == nil ? .link : .button)
      setAccessibilityURL(url)
      setAccessibilityEnabled(enabled)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      row.place(in: bounds)
    }
    override func accessibilityPerformPress() -> Bool {
      guard isAccessibilityEnabled() else { return false }
      activate?()
      return true
    }
  }

  extension PullRequestFileOutline: NativeControlConfiguration {
    typealias Coordinator = PullRequestFileOutlineController
    typealias Control = NSScrollView
    func makeCoordinator() -> PullRequestFileOutlineController {
      PullRequestFileOutlineController()
    }
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func refresh(_ scrollView: NSScrollView, context: Context) { context.coordinator.update(self) }
  }

  final class PullRequestFileOutlineController: OutlineTreeController<PullRequestFileTree> {
    lazy var scrollView: NSScrollView = {
      let scroll = NSScrollView()
      (scroll.drawsBackground, scroll.hasVerticalScroller, scroll.autohidesScrollers) = (
        false, true, true
      )
      scroll.documentView = outline
      return scroll
    }()
    private var files: [PullRequestTreeFile] = []
    private var collapsed: Set<String> = []
    private var displayed: PullRequestFileOutline?

    init() {
      super.init(
        outline: PullRequestOutlineView(), columnID: "path", indent: 10, label: "Changed files",
        id: "pr-file-outline")
    }

    private static func makeNode(_ tree: PullRequestFileTree) -> OutlineNode<PullRequestFileTree> {
      if case .folder(_, _, let items) = tree {
        return OutlineNode(tree, children: items.map { makeNode($0) })
      }
      return OutlineNode(tree)
    }

    override func view(for node: OutlineNode<PullRequestFileTree>) -> NSView? {
      let cell = outline.makeCell("changed-file") { PullRequestOutlineCell() }
      configure(cell, for: node)
      return cell
    }

    override func didToggle(_ node: OutlineNode<PullRequestFileTree>, expanded: Bool) {
      guard let displayed, case .folder(_, let path, _) = node.value else { return }
      if expanded {
        collapsed.remove(path)
        withRestoringExpansion { restoreExpansion(node.children) }
      } else {
        collapsed.insert(path)
      }
      displayed.collapsed = collapsed
      if let cell: PullRequestOutlineCell = outline.cell(for: node) { configure(cell, for: node) }
    }

    func update(_ next: PullRequestFileOutline) {
      let previous = displayed
      displayed = next
      let (filesChanged, expansionChanged) = (next.files != files, next.collapsed != collapsed)
      if filesChanged || expansionChanged {
        collapsed = next.collapsed
        withRestoringExpansion {
          if filesChanged {
            files = next.files
            rootNodes = PullRequestFileTree.build(files).map { Self.makeNode($0) }
            outline.reloadData()
          }
          if collapsed.isEmpty {
            outline.expandItem(nil, expandChildren: true)
          } else {
            restoreExpansion(rootNodes)
          }
        }
      }
      if filesChanged || expansionChanged || previous?.activePath != next.activePath
        || previous?.viewedPaths != next.viewedPaths
      {
        let diff = filesChanged || expansionChanged ? nil : previous
        forEachVisibleCell { (cell: PullRequestOutlineCell, item) in
          if let diff {
            guard case .file(_, let file) = item.value else { return }
            if (diff.activePath == file.path) == (next.activePath == file.path),
              diff.viewedPaths.contains(file.path) == next.viewedPaths.contains(file.path)
            {
              return
            }
          }
          configure(cell, for: item)
        }
      }
    }

    private func restoreExpansion(_ items: [OutlineNode<PullRequestFileTree>]) {
      for item in items {
        guard case .folder(_, let path, _) = item.value else { continue }
        if collapsed.contains(path) {
          if outline.isItemExpanded(item) { outline.collapseItem(item) }
        } else {
          if !outline.isItemExpanded(item) { outline.expandItem(item) }
          restoreExpansion(item.children)
        }
      }
    }

    private func configure(
      _ cell: PullRequestOutlineCell, for item: OutlineNode<PullRequestFileTree>
    ) {
      guard let displayed else { return }
      cell.show(
        item.value, active: displayed.activePath, viewed: displayed.viewedPaths,
        expanded: outline.isItemExpanded(item))
      cell.press = { [weak self, weak item] in
        guard let self, let item else { return }
        activate(row: outline.row(forItem: item))
      }
    }

    override func activate(row: Int) {
      guard let item = node(at: row) else { return }
      switch item.value {
      case .file(_, let file): displayed?.jump?(file.path)
      case .folder: outline.toggleExpanded(item)
      }
    }
  }
#else
  extension PullRequestCheckOutline: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobilePullRequestCheckListView
    func makeControl(context: Context) -> MobilePullRequestCheckListView {
      MobilePullRequestCheckListView()
    }
    func refresh(_ view: MobilePullRequestCheckListView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MobilePullRequestCheckListView: NativeLayoutView {
    private let stack = NativeStack(spacing: Theme.Spacing.extraSmall)

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(stack)
      configureAccessibility(label: "Checks")
    }

    func update(_ next: PullRequestCheckOutline, environment: NativeViewContext) {
      stack.reset()
      for group in next.groups {
        let color = PullRequestChecksSection.color(group.bucket).resolve(in: environment)
        let expanded = next.expanded.contains(group.bucket)
        let title = "\(group.count) \(group.bucket.rawValue)"
        let row = prRow(spacing: Theme.Spacing.extraSmall)
        row.append(
          NativeIcon(
            symbol: PullRequestChecksSection.symbol(group.bucket), pointSize: 13, tintColor: color),
          fixed: 18)
        row.append(prLabel(title, style: .body, color: color, in: environment), share: 1)
        if !group.runs.isEmpty {
          row.append(
            NativeIcon(
              symbol: expanded ? "chevron.down" : "chevron.forward", pointSize: 12,
              tintColor: .secondaryLabel), fixed: 18)
          let press = PressableContent(row, label: title, in: environment) {
            var updated = next.expanded
            if !updated.insert(group.bucket).inserted { updated.remove(group.bucket) }
            next.expanded = updated
          }
          press.button.configureAccessibility(value: expanded ? "Expanded" : "Collapsed")
          stack.append(press)
        } else {
          stack.append(row)
        }
        guard expanded else { continue }
        for run in group.runs {
          let label = prLabel(
            run.name, style: .body, color: run.url == nil ? .disabledLabel : .primaryLabel,
            in: environment)
          let padded = NativeStack(insets: .init(leading: 26), views: [label])
          if let url = run.url {
            let link = PressableContent(padded, label: run.name, in: environment) {
              next.open?(url)
            }
            link.button.configureAccessibility(help: url.absoluteString, role: .link)
            stack.append(link)
          } else {
            stack.append(padded)
          }
        }
      }
      invalidateMeasurement()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      stack.preferredSize(in: limit)
    }
  }

  extension PullRequestFileOutline: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobilePullRequestFileOutlineView
    func makeControl(context: Context) -> MobilePullRequestFileOutlineView {
      MobilePullRequestFileOutlineView()
    }
    func refresh(_ view: MobilePullRequestFileOutlineView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MobilePullRequestFileOutlineView: NativeLayoutView {
    let list = NativeListView<Int, String>(style: .plain, rowHeight: .automatic(estimated: 30))
    private var outline = PullRequestOutlineRows()
    private var rowsByID: [String: PullRequestOutlineRows.Row] = [:]
    private var source: PullRequestFileOutline?
    private var style = MobilePullRequestOutlineRowView.makeStyle(.init())

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      prConfigureList(list, label: "Changed files", reuseID: "file-row")
      list.makeRow = { _ in MobilePullRequestOutlineRowView() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let source = self.source, let row = self.rowsByID[id],
          let cell = view as? MobilePullRequestOutlineRowView
        else { return }
        cell.press = { [weak self] in self?.activate(id: id) ?? false }
        cell.show(row, source: source, collapsed: self.outline.collapsed, style: self.style)
      }
      list.onActivate = { [weak self] id, _ in _ = self?.activate(id: id) }
    }

    func update(_ next: PullRequestFileOutline, environment: NativeViewContext) {
      (source, style) = (next, MobilePullRequestOutlineRowView.makeStyle(environment))
      syncRows(apply: outline.update(files: next.files, collapsed: next.collapsed), reload: true)
    }

    private func syncRows(apply: Bool, reload: Bool) {
      rowsByID = Dictionary(
        outline.rows.map { ($0.node.id, $0) }, uniquingKeysWith: { first, _ in first })
      if apply {
        list.apply(rows: outline.rows.map(\.node.id), forceReload: reload)
      } else {
        list.reconfigureVisible()
      }
    }

    private func activate(id: String) -> Bool {
      guard let source, let index = outline.rows.firstIndex(where: { $0.node.id == id }) else {
        return false
      }
      switch outline.rows[index].node {
      case .file(_, let file):
        guard let jump = source.jump else { return false }
        jump(file.path)
      case .folder:
        guard outline.toggle(row: index) != nil else { return false }
        source.collapsed = outline.collapsed
        syncRows(apply: true, reload: false)
      }
      return true
    }
  }

  private final class MobilePullRequestOutlineRowView: PullRequestPressableRow {
    private let body = OutlineFileRowBody()
    var press: (() -> Bool)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = true
      addSubview(body)
    }

    static func makeStyle(_ environment: NativeViewContext) -> OutlineFileRowBody.Style {
      let fileFont = environment.font(.callout)
      let statFont = NativeFont.monospacedDigit(size: environment.font(.caption1).pointSize)
      return OutlineFileRowBody.Style(
        fileFont: fileFont, folderFont: .systemFont(ofSize: fileFont.pointSize, weight: .medium),
        statFont: statFont, added: ThemeColor.diffAdded.resolve(in: environment),
        removed: ThemeColor.diffRemoved.resolve(in: environment),
        selection: Theme.selection.resolve(in: environment),
        glyphPointSize: fileFont.pointSize, markPointSize: statFont.pointSize)
    }

    func show(
      _ row: PullRequestOutlineRows.Row, source: PullRequestFileOutline, collapsed: Set<String>,
      style: OutlineFileRowBody.Style
    ) {
      let expanded: Bool =
        if case .folder(_, let path, _) = row.node { !collapsed.contains(path) } else { false }
      body.setLeadingIndent(CGFloat(row.depth) * 10 + 8)
      let info = body.apply(
        row.node, active: source.activePath, viewed: source.viewedPaths, expanded: expanded,
        markSymbol: { isFolder, isViewed in
          isFolder
            ? (expanded ? "chevron.down" : "chevron.forward") : (isViewed ? "checkmark" : nil)
        }, style: style)
      setToolTip(info.path)
      configureAccessibility(
        id: info.id, label: info.label, value: info.value, role: .button, selected: info.isActive)
      setAccessibilityActive(info.isFolder || source.jump != nil)
      requestLayout()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? bounds.width, height: max(30, body.name.font.lineHeight + 8))
    }
    override func performAccessibilityPress() -> Bool { press?() ?? false }
  }
#endif
