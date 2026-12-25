import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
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
    let (fileFont, folderFont, statFont): (NativeFont, NativeFont, NativeFont)
    let (added, removed, selection): (NativeColor, NativeColor, NativeColor)
    var glyphSize: CGFloat?
    var markSize: CGFloat?
  }
  let (mark, glyph, name) = (NativeIcon(), NativeIcon(), NativeLabel(lines: 1))
  let (added, removed) = (NativeLabel(lines: 1), NativeLabel(lines: 1))
  private let row = hRow(Space.extraSmall, insets: .init(trailing: Space.small))
  var collapseHiddenMark = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    for child: NativeView in [mark, glyph, name, added, removed] {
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
    row.insets = ContentInsets(leading: indent, trailing: Space.small)
  }
  typealias RowInfo = (
    path: String, isFolder: Bool, isActive: Bool, id: String, label: String, value: String
  )
  func apply(
    _ node: PullRequestFileTree, active: String?, viewed: Set<String>, expanded: Bool,
    markSymbol: (Bool, Bool) -> String?, hideUnviewedMark: Bool = false, style: Style
  ) -> RowInfo {
    (added.font, removed.font) = (style.statFont, style.statFont)
    (added.textColor, removed.textColor) = (style.added, style.removed)
    let isViewed: Bool
    let info: RowInfo
    switch node {
    case .folder(let folderName, let folderPath, _):
      isViewed = false
      glyph.show(symbol: "folder", pointSize: style.glyphSize, tintColor: .secondaryLabel)
      (name.value, name.font) = (folderName, style.folderFont)
      (name.textColor, name.lineBreakMode) = (.primaryLabel, .byTruncatingHead)
      (added.value, removed.value, added.isHidden, removed.isHidden) = ("", "", true, true)
      let state = expanded ? "Expanded" : "Collapsed"
      info = (folderPath, true, false, "pr-tree-folder-\(folderPath)", folderName, state)
    case .file(let fileName, let file):
      isViewed = viewed.contains(file.path)
      let (plus, minus) = (file.added.map { "+\($0)" }, file.removed.map { "−\($0)" })
      glyph.show(
        symbol: PullRequestFileGlyph.symbol(file.kind), pointSize: style.glyphSize,
        tintColor: PullRequestFileGlyph.color(file.kind))
      (name.value, name.font) = (fileName, style.fileFont)
      name.textColor = isViewed ? .secondaryLabel : .primaryLabel
      name.lineBreakMode = .byTruncatingMiddle
      (added.value, removed.value) = (plus ?? "", minus ?? "")
      (added.isHidden, removed.isHidden) = (plus == nil, minus == nil)
      let label = isViewed ? "Viewed, \(file.path)" : file.path
      let stat = [plus, minus].compactMap(\.self).joined(separator: " ")
      info = (file.path, false, active == file.path, "pr-tree-file-\(file.path)", label, stat)
    }
    mark.isHidden = collapseHiddenMark && info.isFolder
    mark.setOpacity(hideUnviewedMark && !isViewed ? 0 : 1)
    mark.show(
      symbol: markSymbol(info.isFolder, isViewed), pointSize: style.markSize,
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
      columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      (dataSource, delegate) = (owner, owner)
      activate = onActivate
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
    let children: [OutlineNode]
    init(_ value: Value, children: [OutlineNode] = []) {
      (self.value, self.children) = (value, children)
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
        [weak self] in self?.activate(row: $0)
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
      if !restoringExpansion, let node = notification.userInfo?["NSObject"] as? OutlineNode<Value> {
        didToggle(node, expanded: expanded)
      }
    }
  }
  final class PullRequestOutlineCell: NSTableCellView {
    private static func dynamic(_ color: ThemeColor) -> NSColor {
      NSColor(name: nil) { appearance in
        MainActor.assumeIsolated {
          let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          return color.resolve(
            in: NativeViewContext().setting(\.colorScheme, isDark ? .dark : .light))
        }
      }
    }
    private static let rowStyle = OutlineFileRowBody.Style(
      fileFont: .systemFont(ofSize: NSFont.systemFontSize),
      folderFont: .systemFont(ofSize: NSFont.systemFontSize, weight: .medium),
      statFont: .monospacedDigit(size: NSFont.smallSystemFontSize), added: dynamic(.diffAdded),
      removed: dynamic(.diffRemoved), selection: .quaternaryLabelColor)
    private let (body, button) = (OutlineFileRowBody(), NSButton())
    var press: (() -> Void)?
    override var isFlipped: Bool { true }
    init() {
      super.init(frame: .zero)
      body.collapseHiddenMark = true
      button.configurePlainPress(target: self, action: #selector(activate))
      addSubviews([body, button])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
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
  typealias CheckItem = (key: PullRequestCheckRow, title: String)
  final class CheckOutlineController: OutlineTreeController<CheckItem> {
    private var shown: PullRequestCheckOutline?
    private var colors: [PullRequestCheckGroup.Bucket: NSColor] = [:]
    private var expanded: Set<PullRequestCheckGroup.Bucket> = []
    init() {
      super.init(outline: CheckOutlineView(), columnID: "check", indent: 14, label: "Checks")
    }
    override func view(for node: OutlineNode<CheckItem>) -> NSView? {
      let cell = outline.makeCell("check", make: CheckOutlineCell.init)
      configure(cell, node)
      return cell
    }
    override func didToggle(_ node: OutlineNode<CheckItem>, expanded: Bool) {
      guard let shown else { return }
      self.expanded.setMember(node.value.key.bucket, present: expanded)
      shown.expanded = self.expanded
      if let cell: CheckOutlineCell = outline.cell(for: node) { configure(cell, node) }
    }
    func update(_ model: PullRequestCheckOutline, environment env: NativeViewContext) {
      let pairs = model.groups.map {
        ($0.bucket, env.tint(PullRequestChecksSection.color($0.bucket)))
      }
      let palette = Dictionary(uniqueKeysWithValues: pairs)
      let (recolor, reload) = (palette != colors, shown?.groups != model.groups)
      (shown, colors) = (model, palette)
      withRestoringExpansion {
        let selected = node(at: outline.selectedRow)
        if reload {
          rootNodes = model.groups.map { group in
            let children: [OutlineNode<CheckItem>] = PullRequestCheckRow.jobs(in: group).map {
              OutlineNode((key: $0, title: $0.job?.name ?? ""))
            }
            return OutlineNode(
              (key: .group(group.bucket), title: "\(group.count) \(group.bucket.rawValue)"),
              children: children)
          }
          outline.reloadData()
        }
        if reload || expanded != model.expanded {
          expanded = model.expanded
          for group in rootNodes {
            if model.expanded.contains(group.value.key.bucket) {
              outline.expandItem(group)
            } else {
              outline.collapseItem(group)
            }
          }
          restore(selected)
        }
        if recolor && !reload {
          forEachVisibleCell { (cell: CheckOutlineCell, item) in configure(cell, item) }
        }
      }
    }
    private func restore(_ selected: OutlineNode<CheckItem>?) {
      guard let selected else { return }
      guard let model = shown,
        let key = selected.value.key.restored(in: model.groups, expanded: expanded),
        let group = rootNodes.first(where: { $0.value.key.bucket == key.bucket })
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
      if let run = item.value.key.job {
        if let url = run.url { shown?.open?(url) }
      } else {
        outline.toggleExpanded(item)
      }
    }
    private func configure(_ cell: CheckOutlineCell, _ item: OutlineNode<CheckItem>) {
      let (key, title) = item.value
      let symbol = key.job == nil ? PullRequestChecksSection.symbol(key.bucket) : nil
      cell.show(title, symbol: symbol, color: colors[key.bucket], url: key.job?.url)
      cell.setAccessibilityValue(
        key.job == nil ? (outline.isItemExpanded(item) ? "Expanded" : "Collapsed") : nil)
      cell.activate = { [weak self, weak item] in
        if let self, let item { activate(row: outline.row(forItem: item)) }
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
    private let (icon, label, row) = (NativeIcon(), NativeLabel(lines: 1), hRow(Space.extraSmall))
    var activate: (() -> Void)?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
      super.init(frame: frame)
      for view: NativeView in [icon, label] { view.configureAccessibility(isElement: false) }
      row.append(icon, fixed: 14)
      row.append(label, share: 1)
      addSubview(row)
      setAccessibilityElement(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ text: String, symbol: String?, color: NSColor?, url: URL?) {
      let enabled = symbol != nil || url != nil
      (label.value, label.textColor, icon.isHidden) = (
        text, symbol == nil ? (enabled ? .primaryLabel : .disabledLabel) : color, symbol == nil
      )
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
      (scroll.drawsBackground, scroll.hasVerticalScroller) = (false, true)
      (scroll.autohidesScrollers, scroll.documentView) = (true, outline)
      return scroll
    }()
    private var (files, collapsed) = ([PullRequestTreeFile](), Set<String>())
    private var displayed: PullRequestFileOutline?
    init() {
      super.init(
        outline: PullRequestOutlineView(), columnID: "path", indent: 10, label: "Changed files",
        id: "pr-file-outline")
    }
    private static func makeNode(_ tree: PullRequestFileTree) -> OutlineNode<PullRequestFileTree> {
      if case .folder(_, _, let items) = tree {
        return OutlineNode(tree, children: items.map(makeNode))
      }
      return OutlineNode(tree)
    }
    override func view(for node: OutlineNode<PullRequestFileTree>) -> NSView? {
      let cell = outline.makeCell("changed-file", make: PullRequestOutlineCell.init)
      configure(cell, for: node)
      return cell
    }
    override func didToggle(_ node: OutlineNode<PullRequestFileTree>, expanded: Bool) {
      guard let displayed, case .folder(_, let path, _) = node.value else { return }
      collapsed.setMember(path, present: !expanded)
      if expanded { withRestoringExpansion { restoreExpansion(node.children) } }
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
            (files, rootNodes) = (
              next.files, PullRequestFileTree.build(next.files).map(Self.makeNode)
            )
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
        if let self, let item { activate(row: outline.row(forItem: item)) }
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
    typealias Control = MobilePullRequestCheckListView
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobilePullRequestCheckListView {
      MobilePullRequestCheckListView()
    }
    func refresh(_ view: MobilePullRequestCheckListView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }
  final class MobilePullRequestCheckListView: NativeLayoutView {
    private let stack = vCol(Space.extraSmall)
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(stack)
      configureAccessibility(label: "Checks")
    }
    func update(_ next: PullRequestCheckOutline, environment env: NativeViewContext) {
      stack.reset()
      for group in next.groups {
        let color = env.tint(PullRequestChecksSection.color(group.bucket))
        let expanded = next.expanded.contains(group.bucket)
        let title = "\(group.count) \(group.bucket.rawValue)"
        let row = hRow(Space.extraSmall)
        let icon = NativeIcon(
          symbol: PullRequestChecksSection.symbol(group.bucket), pointSize: 13, tintColor: color)
        row.append(icon, fixed: 18)
        row.append(env.prLabel(title, style: .body, color: color), share: 1)
        if !group.runs.isEmpty {
          let chevron = expanded ? "chevron.down" : "chevron.forward"
          row.append(
            NativeIcon(symbol: chevron, pointSize: 12, tintColor: .secondaryLabel), fixed: 18)
          let press = PressableContent(row, label: title, in: env) {
            var updated = next.expanded
            updated.setMember(group.bucket, present: !expanded)
            next.expanded = updated
          }
          press.button.configureAccessibility(value: expanded ? "Expanded" : "Collapsed")
          stack.append(press)
        } else {
          stack.append(row)
        }
        guard expanded else { continue }
        for run in group.runs {
          let label = env.prLabel(
            run.name, style: .body, color: run.url == nil ? .disabledLabel : .primaryLabel)
          let padded = NativeStack(insets: .init(leading: 26), views: [label])
          if let url = run.url {
            let link = PressableContent(padded, label: run.name, in: env) { next.open?(url) }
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
    typealias Control = MobilePullRequestFileOutlineView
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobilePullRequestFileOutlineView {
      MobilePullRequestFileOutlineView()
    }
    func refresh(_ view: MobilePullRequestFileOutlineView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }
  final class MobilePullRequestFileOutlineView: NativeLayoutView {
    fileprivate struct Row {
      let node: PullRequestFileTree
      let depth: Int
    }
    let list = NativeListView<Int, String>(style: .plain, rowHeight: .automatic(estimated: 30))
    private var files = [PullRequestTreeFile]()
    private var (roots, collapsed) = ([PullRequestFileTree](), Set<String>())
    private var (rows, rowsByID) = ([Row](), [String: Row]())
    private var source: PullRequestFileOutline?
    private var style = MobilePullRequestOutlineRowView.makeStyle(.init())
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      prConfigureList(list, label: "Changed files", reuseID: "file-row")
      list.makeRow = { _ in MobilePullRequestOutlineRowView() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let source, let row = rowsByID[id],
          let cell = view as? MobilePullRequestOutlineRowView
        else { return }
        cell.press = { [weak self] in self?.activate(id: id) ?? false }
        cell.show(row, source: source, collapsed: collapsed, style: style)
      }
      list.onActivate = { [weak self] id, _ in _ = self?.activate(id: id) }
    }
    func update(_ next: PullRequestFileOutline, environment env: NativeViewContext) {
      (source, style) = (next, MobilePullRequestOutlineRowView.makeStyle(env))
      let changedFiles = next.files != files
      if changedFiles { (files, roots) = (next.files, PullRequestFileTree.build(next.files)) }
      let rebuild = changedFiles || next.collapsed != collapsed
      collapsed = next.collapsed
      syncRows(rebuild: rebuild, reload: true)
    }
    private func visible(_ nodes: [PullRequestFileTree], at depth: Int) -> [Row] {
      nodes.flatMap { node -> [Row] in
        if case .folder(_, let path, let children) = node, !collapsed.contains(path) {
          return [Row(node: node, depth: depth)] + visible(children, at: depth + 1)
        }
        return [Row(node: node, depth: depth)]
      }
    }
    private func syncRows(rebuild: Bool, reload: Bool) {
      let previous = rows
      if rebuild {
        rows = visible(roots, at: 0)
        rowsByID = rows.keyed(by: \.node.id)
      }
      if rebuild && !previous.elementsEqual(rows, by: { $0.node.id == $1.node.id }) {
        list.apply(rows: rows.map(\.node.id), forceReload: reload)
      } else {
        list.reconfigureVisible()
      }
    }
    private func activate(id: String) -> Bool {
      guard let source, let row = rowsByID[id] else { return false }
      switch row.node {
      case .file(_, let file):
        guard let jump = source.jump else { return false }
        jump(file.path)
      case .folder(_, let path, _):
        collapsed.toggle(path)
        source.collapsed = collapsed
        syncRows(rebuild: true, reload: false)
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
    static func makeStyle(_ env: NativeViewContext) -> OutlineFileRowBody.Style {
      let fileFont = env.font(.callout)
      let statFont = NativeFont.monospacedDigit(size: env.font(.caption1).pointSize)
      return OutlineFileRowBody.Style(
        fileFont: fileFont, folderFont: .systemFont(ofSize: fileFont.pointSize, weight: .medium),
        statFont: statFont, added: env.tint(.diffAdded), removed: env.tint(.diffRemoved),
        selection: env.tint(Theme.selection), glyphSize: fileFont.pointSize,
        markSize: statFont.pointSize)
    }
    func show(
      _ row: MobilePullRequestFileOutlineView.Row, source: PullRequestFileOutline,
      collapsed: Set<String>, style: OutlineFileRowBody.Style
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
