#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
