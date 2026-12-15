import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Virtualizes the browser's library and settings rows. The native table owns scroll position.
final class BrowserRowList: NativeLayoutView {
  private var count = 0
  private var configure: ((BrowserPlatformView?, Int) -> BrowserPlatformView)?
  #if os(macOS)
    private let scroll = NSScrollView()
    private let table = NSTableView()
    var selectionChanged: ((Int) -> Void)?
    var selectionTable: NSTableView { table }
    private let column = NSTableColumn()
    private let reuseID = NSUserInterfaceItemIdentifier("browser.row")
  #else
    private let table = UITableView(frame: .zero, style: .plain)
  #endif

  init(rowHeight: CGFloat) {
    super.init(frame: .zero)
    #if os(macOS)
      column.resizingMask = .autoresizingMask
      column.minWidth = 1
      table.addTableColumn(column)
      table.headerView = nil
      table.style = .plain
      table.intercellSpacing = .zero
      table.usesAlternatingRowBackgroundColors = true
      table.backgroundColor = .clear
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      scroll.documentView = table
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      addSubview(scroll)
    #else
      table.register(Cell.self, forCellReuseIdentifier: "browser.row")
      table.backgroundColor = .clear
      table.separatorInset = .zero
      table.keyboardDismissMode = .onDrag
      addSubview(table)
    #endif
    table.rowHeight = rowHeight
    table.delegate = self
    table.dataSource = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show<Item, Row: BrowserPlatformView>(
    _ items: [Item], make: @escaping () -> Row, update: @escaping (Row, Item) -> Void
  ) {
    count = items.count
    configure = { reusable, index in
      let row = (reusable as? Row) ?? make()
      if items.indices.contains(index) { update(row, items[index]) }
      return row
    }
    table.reloadData()
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      scroll.frame = rect
      let width = max(1, scroll.contentSize.width)
      if column.width != width { column.width = width }
    #else
      table.frame = rect
    #endif
  }
}

#if os(macOS)
  extension BrowserRowList: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
      selectionChanged != nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      selectionChanged?(table.selectedRow)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      let existing = tableView.makeView(withIdentifier: reuseID, owner: self)
      let view = configure?(existing, row)
      view?.identifier = reuseID
      return view
    }
  }
#else
  extension BrowserRowList: UITableViewDataSource, UITableViewDelegate {
    private final class Cell: UITableViewCell {
      var row: UIView? {
        didSet {
          guard row !== oldValue else { return }
          oldValue?.removeFromSuperview()
          row?.pinToBrowserBounds(of: contentView)
        }
      }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "browser.row", for: indexPath)
      guard let cell = cell as? Cell else { return cell }
      cell.selectionStyle = .none
      cell.backgroundColor = .clear
      cell.row = configure?(cell.row, indexPath.row)
      return cell
    }
  }
#endif
