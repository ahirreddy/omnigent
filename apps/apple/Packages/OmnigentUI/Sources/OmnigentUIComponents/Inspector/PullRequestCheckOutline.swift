#if os(macOS)
  import AppKit
  import SwiftUI

  /// The Summary scroll view owns scrolling; the outline supplies disclosure, selection and reusable rows.
  struct PullRequestCheckOutline: NSViewRepresentable {
    let groups: [PullRequestCheckGroup]
    @Binding var expanded: Set<PullRequestCheckGroup.Bucket>
    let open: (@MainActor (URL) -> Void)?

    func makeCoordinator() -> CheckOutlineController { CheckOutlineController() }
    func makeNSView(context: Context) -> NSOutlineView { context.coordinator.outline }

    func updateNSView(_ outline: NSOutlineView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSOutlineView, context: Context)
      -> CGSize?
    {
      let rows = groups.reduce(0) { $0 + 1 + (expanded.contains($1.bucket) ? $1.runs.count : 0) }
      return CGSize(
        width: proposal.width ?? nsView.frame.width, height: CGFloat(rows) * nsView.rowHeight)
    }
  }

  final class CheckOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Item: NSObject {
      let bucket: PullRequestCheckGroup.Bucket
      let run: PullRequestCheckGroup.Run?
      let title: String
      let runValues: [PullRequestCheckGroup.Run]
      lazy var runs = runValues.map { Item($0, bucket: bucket) }

      init(_ group: PullRequestCheckGroup) {
        bucket = group.bucket
        title = "\(group.count) \(group.bucket.rawValue)"
        run = nil
        runValues = group.runs
      }

      init(_ run: PullRequestCheckGroup.Run, bucket: PullRequestCheckGroup.Bucket) {
        self.bucket = bucket
        self.run = run
        title = run.name
        runValues = []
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

    func update(_ model: PullRequestCheckOutline, environment: EnvironmentValues) {
      let previous = shown
      let palette = model.groups.reduce(into: [PullRequestCheckGroup.Bucket: NSColor]()) {
        $0[$1.bucket] = NSColor(PullRequestChecksSection.color($1.bucket).resolve(in: environment))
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
      var group = items.first { $0.bucket == selected.bucket }
      var target = group
      if let run = selected.run {
        if group?.runValues.contains(run) != true {
          group = items.first { $0.runValues.contains(run) }
        }
        if let group {
          target = outline.isItemExpanded(group) ? group.runs.first { $0.run == run } : group
        }
      }
      guard let target else {
        outline.deselectAll(nil)
        return
      }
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
      (item as? Item)?.runValues.count ?? items.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      (item as? Item)?.runs[index] ?? items[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
      guard let item = item as? Item else { return false }
      return !item.runValues.isEmpty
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
