import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A directory may span many pages. Keep a single scrolling table across pagination.
final class GadgetDirectoryTable: NativeSlot {
  var open: ((String) -> Void)?
  private var rows: [GadgetEntry] = []
  private var ids: Set<String> = []
  var isEmpty: Bool { rows.isEmpty }

  #if os(macOS)
    private let table = NSTableView()
  #else
    private let table = UITableView(frame: .zero, style: .plain)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("gadget"))
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.headerView = nil
      table.selectionHighlightStyle = .regular
      table.intercellSpacing = .zero
      table.target = self
      table.action = #selector(openSelected)
      let scroll = NSScrollView(frame: .zero)
      scroll.documentView = table
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      content = scroll
    #else
      table.register(UITableViewCell.self, forCellReuseIdentifier: "gadget")
      table.rowHeight = UITableView.automaticDimension
      table.estimatedRowHeight = 54
      content = table
    #endif
    table.dataSource = self
    table.delegate = self
    table.identify("gadget-directory")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func clear() {
    rows.removeAll()
    ids.removeAll()
    table.reloadData()
  }

  func append(_ entries: [GadgetEntry]) {
    rows += entries.filter { ids.insert($0.id).inserted }
    table.reloadData()
  }
}

#if os(macOS)
  extension GadgetDirectoryTable: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      let title = NSFont.preferredFont(forTextStyle: .body)
      let detail = NSFont.preferredFont(forTextStyle: .caption1)
      let subtitle = rows[row].sharedSubtitle == nil ? 0 : detail.boundingRectForFont.height + 2
      return ceil(title.boundingRectForFont.height + subtitle) + 16
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      let reuse = NSUserInterfaceItemIdentifier("gadget")
      let cell =
        tableView.makeView(withIdentifier: reuse, owner: self) as? GadgetCell
        ?? GadgetCell(frame: .zero)
      cell.identifier = reuse
      cell.show(rows[row])
      return cell
    }

    @objc private func openSelected() {
      let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
      guard rows.indices.contains(row) else { return }
      open?(rows[row].id)
    }
  }

  private final class GadgetCell: NSTableCellView {
    private let name = contentLabel("", font: .preferredFont(forTextStyle: .body), lines: 1)
    private let detail = contentLabel(
      "", font: .preferredFont(forTextStyle: .caption1), color: .secondaryText, lines: 1)
    private let permission = contentLabel(
      "Read only", font: .preferredFont(forTextStyle: .body), color: .secondaryText, lines: 1)
    private let line = NativeStack(
      .horizontal, spacing: 10, insets: .init(horizontal: 8, vertical: 4))

    override init(frame: CGRect) {
      super.init(frame: frame)
      let labels = NativeStack(spacing: 2, views: [name, detail])
      line.append(labels, share: 1)
      line.append(permission)
      addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ row: GadgetEntry) {
      name.setContent(row.name)
      detail.isHidden = row.sharedSubtitle == nil
      detail.setContent(row.sharedSubtitle ?? "")
      permission.isHidden = row.writeData != false
      toolTip = row.name
      line.requestLayout()
    }

    override func layout() {
      super.layout()
      line.place(in: bounds)
    }
  }
#else
  extension GadgetDirectoryTable: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let row = rows[indexPath.row]
      let cell = tableView.dequeueReusableCell(withIdentifier: "gadget", for: indexPath)
      var configuration = cell.defaultContentConfiguration()
      configuration.text = row.name
      configuration.secondaryText = row.sharedSubtitle
      cell.contentConfiguration = configuration
      cell.accessoryView =
        row.writeData == false
        ? contentLabel(
          "Read only", font: .preferredFont(forTextStyle: .caption1), color: .secondaryText) : nil
      cell.accessoryView?.sizeToFit()
      cell.accessibilityTraits.insert(.button)
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: true)
      open?(rows[indexPath.row].id)
    }
  }
#endif
