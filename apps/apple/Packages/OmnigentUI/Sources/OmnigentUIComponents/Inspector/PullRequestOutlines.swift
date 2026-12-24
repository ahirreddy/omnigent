import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The table keeps only rows visible through the current folder expansion.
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

  /// Returns whether the table needs new row identities. File metadata can change in place.
  mutating func update(files: [PullRequestTreeFile], collapsed: Set<String>) -> Bool {
    let changedFiles = files != self.files
    guard changedFiles || collapsed != self.collapsed else { return false }
    if changedFiles {
      self.files = files
      roots = PullRequestFileTree.build(files)
    }
    self.collapsed = collapsed
    let previous = rows
    rows = visible(roots, at: 0)
    return !previous.elementsEqual(rows, by: { $0.node.id == $1.node.id })
  }

  mutating func toggle(row index: Int) -> Toggle? {
    guard rows.indices.contains(index), case .folder(_, let path, let children) = rows[index].node
    else { return nil }
    let depth = rows[index].depth
    let start = index + 1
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

// MARK: - PullRequestOutlineCell

#if os(macOS)

  /// One reusable file or folder. The outline supplies indentation and the native disclosure button.
  final class PullRequestOutlineCell: NSTableCellView {
    private let mark = NSImageView()
    private let glyph = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let added = NSTextField(labelWithString: "")
    private let removed = NSTextField(labelWithString: "")
    private let button = NSButton()
    private var highlighted = false
    var press: (() -> Void)?

    init() {
      super.init(frame: .zero)
      updateStatColors()
      mark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      mark.contentTintColor = .secondaryLabelColor
      let statsFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.smallSystemFontSize, weight: .regular)
      added.font = statsFont
      removed.font = statsFont
      for label in [name, added, removed] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
      }
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      mark.setAccessibilityElement(false)
      glyph.setAccessibilityElement(false)
      let stack = NSStackView(views: [mark, glyph, name, added, removed])
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = Theme.Spacing.extraSmall
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      button.title = ""
      button.isBordered = false
      button.target = self
      button.action = #selector(activate)
      button.translatesAutoresizingMaskIntoConstraints = false
      addSubview(button)
      NSLayoutConstraint.activate([
        mark.widthAnchor.constraint(equalToConstant: 12),
        glyph.widthAnchor.constraint(equalToConstant: 14),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.small),
        stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateStatColors()
    }

    private func updateStatColors() {
      let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      added.textColor = dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
      removed.textColor = dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
    }

    func show(_ node: PullRequestFileTree, active: String?, viewed: Set<String>, expanded: Bool) {
      let path: String
      switch node {
      case .folder(let title, let folderPath, _):
        path = folderPath
        mark.isHidden = true
        glyph.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        glyph.contentTintColor = .secondaryLabelColor
        name.stringValue = title
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingHead
        added.isHidden = true
        removed.isHidden = true
        highlighted = false
        button.setAccessibilityIdentifier("pr-tree-folder-\(path)")
        button.setAccessibilityLabel(title)
        button.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      case .file(let title, let file):
        path = file.path
        let isViewed = viewed.contains(path)
        mark.isHidden = false
        mark.alphaValue = isViewed ? 1 : 0
        glyph.image = NSImage(
          systemSymbolName: PullRequestFileGlyph.symbol(file.kind), accessibilityDescription: nil)
        glyph.contentTintColor = PullRequestFileGlyph.color(file.kind)
        name.stringValue = title
        name.font = .systemFont(ofSize: NSFont.systemFontSize)
        name.textColor = isViewed ? .secondaryLabelColor : .labelColor
        name.lineBreakMode = .byTruncatingMiddle
        added.stringValue = file.added.map { "+\($0)" } ?? ""
        removed.stringValue = file.removed.map { "−\($0)" } ?? ""
        added.isHidden = file.added == nil
        removed.isHidden = file.removed == nil
        highlighted = active == path
        button.setAccessibilityIdentifier("pr-tree-file-\(path)")
        button.setAccessibilityLabel(isViewed ? "Viewed, \(path)" : path)
        button.setAccessibilityValue(
          [added.stringValue, removed.stringValue].filter { !$0.isEmpty }.joined(separator: " "))
      }
      button.toolTip = path
      button.setAccessibilitySelected(highlighted)
      needsDisplay = true
    }

    @objc private func activate() { press?() }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if highlighted {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(
          roundedRect: bounds, xRadius: Theme.Radius.small / 2, yRadius: Theme.Radius.small / 2
        ).fill()
      }
    }
  }
#endif

// MARK: - PullRequestCheckOutline

#if os(macOS)

  /// The Summary scroll view owns scrolling; the outline supplies disclosure, selection and reusable rows.
  struct PullRequestCheckOutline: NativeControlConfiguration {
    let groups: [PullRequestCheckGroup]
    @NativeValue var expanded: Set<PullRequestCheckGroup.Bucket>
    let open: (@MainActor (URL) -> Void)?

    typealias Coordinator = CheckOutlineController
    func makeCoordinator() -> CheckOutlineController { CheckOutlineController() }
    typealias Control = NSOutlineView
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

  final class CheckOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Item: NSObject {
      let key: PullRequestCheckRow
      let title: String
      let group: PullRequestCheckGroup?
      var bucket: PullRequestCheckGroup.Bucket { key.bucket }
      var run: PullRequestCheckGroup.Run? { key.job }
      var childCount: Int { group?.runs.count ?? 0 }
      lazy var runs = group.map { PullRequestCheckRow.jobs(in: $0).map { Item(key: $0) } } ?? []

      init(_ group: PullRequestCheckGroup) {
        self.group = group
        key = .group(group.bucket)
        title = "\(group.count) \(group.bucket.rawValue)"
      }

      private init(key: PullRequestCheckRow) {
        self.key = key
        group = nil
        title = key.job?.name ?? ""
      }
    }

    let outline = CheckOutlineView()
    private var items: [Item] = []
    private var shown: PullRequestCheckOutline?
    private var colors: [PullRequestCheckGroup.Bucket: NSColor] = [:]
    private var restoringExpansion = false
    private var expanded: Set<PullRequestCheckGroup.Bucket> = []

    override init() {
      super.init()
      let column = NSTableColumn(identifier: .init("check"))
      column.minWidth = 0
      column.resizingMask = .autoresizingMask
      outline.addTableColumn(column)
      unsafe outline.outlineTableColumn = column
      outline.style = .plain
      outline.rowHeight = 22
      outline.intercellSpacing = .zero
      outline.indentationPerLevel = 14
      outline.headerView = nil
      outline.backgroundColor = .clear
      outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      outline.dataSource = self
      outline.delegate = self
      outline.setAccessibilityLabel("Checks")
      outline.activate = { [weak self] row in self?.activate(row) }
    }

    func update(_ model: PullRequestCheckOutline, environment: NativeViewContext) {
      let previous = shown
      let palette = model.groups.reduce(into: [PullRequestCheckGroup.Bucket: NSColor]()) {
        $0[$1.bucket] = PullRequestChecksSection.color($1.bucket).resolve(in: environment)
      }
      let recolor = palette != colors
      shown = model
      colors = palette
      restoringExpansion = true
      defer { restoringExpansion = false }
      let reload = previous?.groups != model.groups
      let selected = outline.item(atRow: outline.selectedRow) as? Item
      if reload {
        items = model.groups.map(Item.init)
        outline.reloadData()
      }
      if reload || expanded != model.expanded {
        expanded = model.expanded
        for group in items {
          if model.expanded.contains(group.bucket) {
            outline.expandItem(group)
          } else {
            outline.collapseItem(group)
          }
        }
        restore(selected)
      }
      if recolor && !reload {
        outline.enumerateAvailableRowViews { view, row in
          if let item = self.outline.item(atRow: row) as? Item,
            let cell = view.view(atColumn: 0) as? CheckOutlineCell
          {
            self.configure(cell, item)
          }
        }
      }
    }

    private func restore(_ selected: Item?) {
      guard let selected else { return }
      guard let model = shown,
        let key = selected.key.restored(in: model.groups, expanded: expanded),
        let group = items.first(where: { $0.bucket == key.bucket })
      else {
        outline.deselectAll(nil)
        return
      }
      let target = key.job == nil ? group : group.runs.first { $0.key == key } ?? group
      let row = outline.row(forItem: target)
      if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
    }

    private func activate(_ row: Int) {
      guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }
      if let run = item.run {
        if let url = run.url { shown?.open?(url) }
      } else if outline.isItemExpanded(item) {
        outline.collapseItem(item)
      } else {
        outline.expandItem(item)
      }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      (item as? Item)?.childCount ?? items.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      (item as? Item)?.runs[index] ?? items[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
      guard let item = item as? Item else { return false }
      return item.childCount > 0
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any)
      -> NSView?
    {
      guard let item = item as? Item else { return nil }
      let id = NSUserInterfaceItemIdentifier("check")
      let cell =
        outline.makeView(withIdentifier: id, owner: nil) as? CheckOutlineCell ?? CheckOutlineCell()
      cell.identifier = id
      configure(cell, item)
      return cell
    }

    private func configure(_ cell: CheckOutlineCell, _ item: Item) {
      let symbol = item.run == nil ? PullRequestChecksSection.symbol(item.bucket) : nil
      cell.show(item.title, symbol: symbol, color: colors[item.bucket], url: item.run?.url)
      if item.run == nil {
        cell.setAccessibilityValue(outline.isItemExpanded(item) ? "Expanded" : "Collapsed")
      } else {
        cell.setAccessibilityValue(nil)
      }
      cell.activate = { [weak self, weak item] in
        guard let self, let item else { return }
        activate(outline.row(forItem: item))
      }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
      setExpanded(true, event: notification)
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
      setExpanded(false, event: notification)
    }

    private func setExpanded(_ expanded: Bool, event: Notification) {
      guard !restoringExpansion, let shown, let item = event.userInfo?["NSObject"] as? Item else {
        return
      }
      if expanded { self.expanded.insert(item.bucket) } else { self.expanded.remove(item.bucket) }
      shown.expanded = self.expanded
      let row = outline.row(forItem: item)
      if row >= 0,
        let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? CheckOutlineCell
      {
        configure(cell, item)
      }
    }
  }

  /// The disclosure and its label share the whole group row as a click target.
  final class CheckOutlineView: PullRequestOutlineView {
    private weak var pressed: NSObject?

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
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
      unsafe window?.makeFirstResponder(self)
      selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    override func mouseUp(with event: NSEvent) {
      guard let pressed else {
        super.mouseUp(with: event)
        return
      }
      self.pressed = nil
      let index = row(at: convert(event.locationInWindow, from: nil))
      guard index >= 0, item(atRow: index) as? NSObject === pressed else { return }
      activate?(index)
    }
  }

  final class CheckOutlineCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    var activate: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      icon.setAccessibilityElement(false)
      label.setAccessibilityElement(false)
      label.lineBreakMode = .byTruncatingTail
      addSubview(icon)
      addSubview(label)
      setAccessibilityElement(true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ text: String, symbol: String?, color: NSColor?, url: URL?) {
      label.stringValue = text
      let enabled = symbol != nil || url != nil
      label.textColor = symbol == nil ? (enabled ? .labelColor : .disabledControlTextColor) : color
      icon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      icon.contentTintColor = color
      toolTip = url.map { "\(text)\n\($0.absoluteString)" } ?? text
      setAccessibilityRole(symbol == nil ? .link : .button)
      setAccessibilityLabel(text)
      setAccessibilityURL(url)
      setAccessibilityEnabled(enabled)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let offset: CGFloat = icon.image == nil ? 0 : 18
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      icon.frame = CGRect(
        x: rtl ? bounds.width - 14 : 0, y: floor((bounds.height - 14) / 2), width: 14, height: 14)
      label.frame = CGRect(
        x: rtl ? 0 : offset, y: floor((bounds.height - label.intrinsicContentSize.height) / 2),
        width: max(0, bounds.width - offset), height: label.intrinsicContentSize.height)
    }

    override func accessibilityPerformPress() -> Bool {
      guard isAccessibilityEnabled() else { return false }
      activate?()
      return true
    }
  }
#endif

// MARK: - PullRequestFileOutline

#if os(macOS)

  /// The changed-files tree owns its rows and scroll position while the surrounding diff updates.
  struct PullRequestFileOutline: NativeControlConfiguration {
    let files: [PullRequestTreeFile]
    let activePath: String?
    let viewedPaths: Set<String>
    @NativeValue var collapsed: Set<String>
    let jump: (@MainActor (String) -> Void)?

    typealias Coordinator = PullRequestFileOutlineController
    func makeCoordinator() -> PullRequestFileOutlineController {
      PullRequestFileOutlineController()
    }

    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scrollView }

    func refresh(_ scrollView: NSScrollView, context: Context) {
      context.coordinator.update(self)
    }
  }

  final class PullRequestFileOutlineController: NSObject, NSOutlineViewDataSource,
    NSOutlineViewDelegate
  {
    private final class Item: NSObject {
      let node: PullRequestFileTree
      let children: [Item]

      init(_ node: PullRequestFileTree) {
        self.node = node
        if case .folder(_, _, let children) = node {
          self.children = children.map(Self.init)
        } else {
          self.children = []
        }
      }
    }

    let outline = PullRequestOutlineView()
    lazy var scrollView: NSScrollView = {
      let column = NSTableColumn(identifier: .init("path"))
      column.resizingMask = .autoresizingMask
      column.minWidth = 0
      outline.addTableColumn(column)
      unsafe outline.outlineTableColumn = column
      outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      outline.style = .plain
      outline.headerView = nil
      outline.rowHeight = 22
      outline.intercellSpacing = .zero
      outline.indentationPerLevel = 10
      outline.backgroundColor = .clear
      outline.allowsColumnReordering = false
      outline.dataSource = self
      outline.delegate = self
      outline.activate = { [weak self] row in self?.activate(row: row) }
      outline.setAccessibilityLabel("Changed files")
      outline.setAccessibilityIdentifier("pr-file-outline")
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = outline
      return scroll
    }()

    private var roots: [Item] = []
    private var files: [PullRequestTreeFile] = []
    private var collapsed: Set<String> = []
    private var displayed: PullRequestFileOutline?
    private var restoringExpansion = false

    func update(_ next: PullRequestFileOutline) {
      let previous = displayed
      displayed = next
      let filesChanged = next.files != files
      let expansionChanged = next.collapsed != collapsed
      if filesChanged || expansionChanged {
        collapsed = next.collapsed
        restoringExpansion = true
        if filesChanged {
          files = next.files
          roots = PullRequestFileTree.build(files).map(Item.init)
          outline.reloadData()
        }
        if collapsed.isEmpty {
          outline.expandItem(nil, expandChildren: true)
        } else {
          restoreExpansion(roots)
        }
        restoringExpansion = false
      }
      if filesChanged || expansionChanged || previous?.activePath != next.activePath
        || previous?.viewedPaths != next.viewedPaths
      {
        refreshVisibleRows(previous: filesChanged || expansionChanged ? nil : previous, next: next)
      }
    }

    private func restoreExpansion(_ items: [Item]) {
      for item in items {
        guard case .folder(_, let path, _) = item.node else { continue }
        if collapsed.contains(path) {
          if outline.isItemExpanded(item) { outline.collapseItem(item) }
        } else {
          if !outline.isItemExpanded(item) { outline.expandItem(item) }
          restoreExpansion(item.children)
        }
      }
    }

    private func refreshVisibleRows(previous: PullRequestFileOutline?, next: PullRequestFileOutline)
    {
      let range = outline.rows(in: outline.visibleRect)
      guard range.location != NSNotFound else { return }
      for row in range.location..<NSMaxRange(range) {
        guard let item = outline.item(atRow: row) as? Item,
          let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false)
            as? PullRequestOutlineCell
        else { continue }
        if let previous {
          guard case .file(_, let file) = item.node else { continue }
          let wasActive = previous.activePath == file.path
          let isActive = next.activePath == file.path
          if wasActive == isActive,
            previous.viewedPaths.contains(file.path) == next.viewedPaths.contains(file.path)
          {
            continue
          }
        }
        configure(cell, for: item)
      }
    }

    private func configure(_ cell: PullRequestOutlineCell, for item: Item) {
      guard let displayed else { return }
      cell.show(
        item.node, active: displayed.activePath, viewed: displayed.viewedPaths,
        expanded: outline.isItemExpanded(item))
      cell.press = { [weak self, weak item] in
        guard let self, let item else { return }
        activate(row: outline.row(forItem: item))
      }
    }

    private func activate(row: Int) {
      guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }
      switch item.node {
      case .file(_, let file):
        displayed?.jump?(file.path)
      case .folder:
        if outline.isItemExpanded(item) {
          outline.collapseItem(item)
        } else {
          outline.expandItem(item)
        }
      }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      (item as? Item)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      ((item as? Item)?.children ?? roots)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
      guard let item = item as? Item else { return false }
      return !item.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any)
      -> NSView?
    {
      guard let item = item as? Item else { return nil }
      let identifier = NSUserInterfaceItemIdentifier("changed-file")
      let cell =
        outlineView.makeView(withIdentifier: identifier, owner: self) as? PullRequestOutlineCell
        ?? PullRequestOutlineCell()
      cell.identifier = identifier
      configure(cell, for: item)
      return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
      rememberExpansion(notification, expanded: true)
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
      rememberExpansion(notification, expanded: false)
    }

    private func rememberExpansion(_ notification: Notification, expanded: Bool) {
      guard !restoringExpansion, let displayed,
        let item = notification.userInfo?["NSObject"] as? Item,
        case .folder(_, let path, _) = item.node
      else { return }
      if expanded {
        collapsed.remove(path)
        restoringExpansion = true
        restoreExpansion(item.children)
        restoringExpansion = false
      } else {
        collapsed.insert(path)
      }
      displayed.collapsed = collapsed
      let row = outline.row(forItem: item)
      if row >= 0,
        let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false)
          as? PullRequestOutlineCell
      {
        configure(cell, for: item)
      }
    }
  }

  class PullRequestOutlineView: NSOutlineView {
    var activate: ((Int) -> Void)?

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
#else

  // MARK: - iOS Check Outline

  struct PullRequestCheckOutline: NativeControlConfiguration {
    let groups: [PullRequestCheckGroup]
    @NativeValue var expanded: Set<PullRequestCheckGroup.Bucket>
    let open: (@MainActor (URL) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobilePullRequestCheckListView

    func makeControl(context: Context) -> MobilePullRequestCheckListView {
      MobilePullRequestCheckListView(frame: .zero)
    }

    func refresh(_ view: MobilePullRequestCheckListView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MobilePullRequestCheckListView: NativeLayoutView {
    private let list = NativeListView<Int, PullRequestCheckRow>(
      style: .plain, scrolls: false, rowHeight: .automatic(estimated: 32))
    private var model: PullRequestCheckOutline?
    private var palette: [PullRequestCheckGroup.Bucket: UIColor] = [:]
    private var font = UIFont.preferredFont(forTextStyle: .body)

    override init(frame: CGRect) {
      super.init(frame: frame)
      list.showsSeparators = false
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.tableView.accessibilityLabel = "Checks"
      list.rowHeight = .measured(estimated: 32) { [weak self] row, width in
        guard let self, let group = self.group(for: row) else { return 32 }
        let title = row.job?.name ?? "\(group.count) \(group.bucket.rawValue)"
        return MobilePullRequestCheckRowView.height(
          title, isGroup: row.job == nil, width: width, font: self.font)
      }
      list.makeRow = { _ in MobilePullRequestCheckRowView(frame: .zero) }
      list.configureRow = { [weak self] view, row, _ in
        guard let self, let group = self.group(for: row),
          let cell = view as? MobilePullRequestCheckRowView
        else { return }
        cell.show(
          row, group: group, expanded: self.model?.expanded.contains(group.bucket) == true,
          color: self.palette[group.bucket], font: self.font)
        cell.press = { [weak self] in self?.activate(row) ?? false }
      }
      list.canSelect = { [weak self] row in self?.isActionable(row) ?? false }
      list.onActivate = { [weak self] row, _ in _ = self?.activate(row) }
      addSubview(list)
    }

    func update(_ next: PullRequestCheckOutline, environment: NativeViewContext) {
      model = next
      font = environment.font(.body)
      palette = next.groups.reduce(into: [:]) {
        $0[$1.bucket] = PullRequestChecksSection.color($1.bucket).resolve(in: environment)
      }
      list.apply(rows: PullRequestCheckRow.visible(in: next.groups, expanded: next.expanded))
      invalidateMeasurement()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      list.preferredSize(in: limit)
    }

    private func group(for row: PullRequestCheckRow) -> PullRequestCheckGroup? {
      model?.groups.first { $0.bucket == row.bucket }
    }

    private func isActionable(_ row: PullRequestCheckRow) -> Bool {
      if let run = row.job { return run.url != nil }
      return group(for: row)?.runs.isEmpty == false
    }

    private func activate(_ row: PullRequestCheckRow) -> Bool {
      guard isActionable(row), let model else { return false }
      if let url = row.job?.url {
        model.open?(url)
      } else {
        var next = model.expanded
        if !next.insert(row.bucket).inserted { next.remove(row.bucket) }
        model.expanded = next
        list.apply(rows: PullRequestCheckRow.visible(in: model.groups, expanded: next))
        invalidateMeasurement()
      }
      return true
    }
  }

  private final class MobilePullRequestCheckRowView: NativeLayoutView {
    private static let iconWidth: CGFloat = 18
    private static let indent = Theme.Spacing.extraSmall + iconWidth + Theme.Spacing.extraSmall
    private let label = NativeLabel()
    private let icon = NativeIcon()
    private let disclosure = NativeIcon()
    private var showsGroup = false
    var press: (() -> Bool)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      for view in [label, icon, disclosure] as [NativeView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      isAccessibilityElement = true
    }

    static func height(_ title: String, isGroup: Bool, width: CGFloat, font: UIFont) -> CGFloat {
      let trailing = isGroup ? iconWidth + Theme.Spacing.extraSmall : 0
      let available = max(1, width - indent - trailing)
      let bounds = title.boundingRect(
        with: CGSize(width: available, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font],
        context: nil)
      return ceil(max(font.lineHeight, bounds.height)) + 2 * Theme.Spacing.extraSmall
    }

    func show(
      _ row: PullRequestCheckRow, group: PullRequestCheckGroup, expanded: Bool, color: UIColor?,
      font: UIFont
    ) {
      let run = row.job
      showsGroup = run == nil
      let title = run?.name ?? "\(group.count) \(group.bucket.rawValue)"
      let actionable = run.map { $0.url != nil } ?? !group.runs.isEmpty
      label.value = title
      label.font = font
      label.textColor = showsGroup ? color ?? .label : (actionable ? .label : .tertiaryLabel)
      icon.isHidden = !showsGroup
      disclosure.isHidden = !showsGroup || !actionable
      if showsGroup {
        icon.show(symbol: PullRequestChecksSection.symbol(group.bucket), pointSize: 13, tintColor: color)
        disclosure.show(
          symbol: expanded ? "chevron.down" : "chevron.forward", pointSize: 12,
          tintColor: .secondaryLabel)
      }
      configureAccessibility(
        label: title, value: showsGroup && actionable ? (expanded ? "Expanded" : "Collapsed") : nil,
        help: run?.url?.absoluteString, role: showsGroup ? .button : .link)
      if !actionable { accessibilityTraits.insert(.notEnabled) }
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let trailing = showsGroup ? Self.iconWidth + Theme.Spacing.extraSmall : 0
      let inset = Theme.Spacing.extraSmall
      label.place(
        x: rtl ? trailing : Self.indent, y: inset,
        width: rect.width - Self.indent - trailing, height: rect.height - 2 * inset)
      guard showsGroup else { return }
      let far = max(0, rect.width - Self.iconWidth)
      icon.place(x: rtl ? far : 0, y: 0, width: Self.iconWidth, height: rect.height)
      disclosure.place(x: rtl ? 0 : far, y: 0, width: Self.iconWidth, height: rect.height)
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }

  // MARK: - iOS File Outline

  struct PullRequestFileOutline: NativeControlConfiguration {
    let files: [PullRequestTreeFile]
    let activePath: String?
    let viewedPaths: Set<String>
    @NativeValue var collapsed: Set<String>
    let jump: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobilePullRequestFileOutlineView

    func makeControl(context: Context) -> MobilePullRequestFileOutlineView {
      MobilePullRequestFileOutlineView(frame: .zero)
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
    private var style = MobilePullRequestOutlineRowView.Style(.init())

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      list.showsSeparators = false
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.tableView.accessibilityLabel = "Changed files"
      list.makeRow = { _ in MobilePullRequestOutlineRowView(frame: .zero) }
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
      source = next
      style = .init(environment)
      let changed = outline.update(files: next.files, collapsed: next.collapsed)
      rowsByID = Dictionary(
        outline.rows.map { ($0.node.id, $0) }, uniquingKeysWith: { first, _ in first })
      if changed {
        list.apply(rows: outline.rows.map(\.node.id), forceReload: true)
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
        rowsByID = Dictionary(
          outline.rows.map { ($0.node.id, $0) }, uniquingKeysWith: { first, _ in first })
        list.apply(rows: outline.rows.map(\.node.id))
      }
      return true
    }
  }

  private final class MobilePullRequestOutlineRowView: NativeLayoutView {
    struct Style: Equatable {
      let fileFont: UIFont
      let folderFont: UIFont
      let statFont: UIFont
      let added: UIColor
      let removed: UIColor
      let selection: UIColor

      init(_ environment: NativeViewContext) {
        fileFont = environment.font(.callout)
        folderFont = .systemFont(ofSize: fileFont.pointSize, weight: .medium)
        statFont = .monospacedDigit(size: environment.font(.caption1).pointSize, weight: .regular)
        added = ThemeColor.diffAdded.resolve(in: environment)
        removed = ThemeColor.diffRemoved.resolve(in: environment)
        selection = Theme.selection.resolve(in: environment)
      }
    }

    private let mark = NativeIcon()
    private let glyph = NativeIcon()
    private let name = NativeLabel(lines: 1)
    private let added = NativeLabel(lines: 1)
    private let removed = NativeLabel(lines: 1)
    private var depth = 0
    var press: (() -> Bool)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = true
      for view in [mark, glyph, name, added, removed] as [NativeView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
    }

    func show(
      _ row: PullRequestOutlineRows.Row, source: PullRequestFileOutline, collapsed: Set<String>,
      style: Style
    ) {
      depth = row.depth
      added.font = style.statFont
      removed.font = style.statFont
      added.textColor = style.added
      removed.textColor = style.removed
      switch row.node {
      case .folder(let title, let path, _):
        let expanded = !collapsed.contains(path)
        setToolTip(path)
        mark.show(
          symbol: expanded ? "chevron.down" : "chevron.forward",
          pointSize: style.statFont.pointSize, tintColor: .secondaryLabel)
        glyph.show(symbol: "folder", pointSize: style.fileFont.pointSize, tintColor: .secondaryLabel)
        name.value = title
        name.font = style.folderFont
        name.textColor = .label
        name.lineBreakMode = .byTruncatingHead
        added.isHidden = true
        removed.isHidden = true
        setSurface(background: nil)
        configureAccessibility(
          id: "pr-tree-folder-\(path)", label: title,
          value: expanded ? "Expanded" : "Collapsed", role: .button, selected: false)
      case .file(let title, let file):
        let viewed = source.viewedPaths.contains(file.path)
        let active = source.activePath == file.path
        setToolTip(file.path)
        mark.show(
          symbol: viewed ? "checkmark" : nil, pointSize: style.statFont.pointSize,
          tintColor: .secondaryLabel)
        glyph.show(
          symbol: PullRequestFileGlyph.symbol(file.kind), pointSize: style.fileFont.pointSize,
          tintColor: PullRequestFileGlyph.color(file.kind))
        name.value = title
        name.font = style.fileFont
        name.textColor = viewed ? .secondaryLabel : .label
        name.lineBreakMode = .byTruncatingMiddle
        added.value = file.added.map { "+\($0)" } ?? ""
        removed.value = file.removed.map { "−\($0)" } ?? ""
        added.isHidden = file.added == nil
        removed.isHidden = file.removed == nil
        setSurface(
          background: active ? style.selection : nil, cornerRadius: Theme.Radius.small / 2)
        configureAccessibility(
          id: "pr-tree-file-\(file.path)", label: viewed ? "Viewed, \(file.path)" : file.path,
          value: [added.isHidden ? nil : added.value, removed.isHidden ? nil : removed.value]
            .compactMap { $0 }.joined(separator: " "),
          role: .button, selected: active)
        if source.jump == nil { accessibilityTraits.insert(.notEnabled) }
      }
      requestLayout()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? bounds.width, height: max(30, name.font.lineHeight + 8))
    }

    override func arrange(in rect: CGRect) {
      let gap = Theme.Spacing.extraSmall
      let indent = CGFloat(depth) * 10 + 8
      let midY = rect.midY
      let markW: CGFloat = 12
      let glyphW: CGFloat = 16
      let removedW: CGFloat = removed.isHidden ? 0 : removed.lineWidth
      let addedW: CGFloat = added.isHidden ? 0 : added.lineWidth
      let trailing = Theme.Spacing.small
      var rightEdge = rect.width - trailing
      if !removed.isHidden {
        removed.place(x: rightEdge - removedW, y: midY - 8, width: removedW, height: 16)
        rightEdge -= removedW + gap
      }
      if !added.isHidden {
        added.place(x: rightEdge - addedW, y: midY - 8, width: addedW, height: 16)
        rightEdge -= addedW + gap
      }
      mark.place(x: indent, y: midY - 6, width: markW, height: 12)
      glyph.place(x: indent + markW + gap, y: midY - 8, width: glyphW, height: 16)
      let nameX = indent + markW + gap + glyphW + gap
      name.place(x: nameX, y: Theme.Spacing.tiny, width: rightEdge - nameX, height: rect.height - 2 * Theme.Spacing.tiny)
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }
#endif
