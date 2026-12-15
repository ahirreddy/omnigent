#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
