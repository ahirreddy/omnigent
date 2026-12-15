import OmnigentPlatform

/// The visible entries of one completed host directory read.
final class FolderBrowserPage {
  let path: String?
  let parent: String?
  let folders: [FolderListing.Entry]

  init(_ listing: FolderListing) {
    path = listing.path
    parent = listing.parent
    folders = listing.visibleFolders
  }

  subscript(index: Int) -> FolderListing.Entry? {
    folders.indices.contains(index) ? folders[index] : nil
  }
}

struct HostFolderList {
  let page: FolderBrowserPage?
  let select: (String?) -> Void
  let open: (String) -> Void
}

#if os(macOS)
  import AppKit

  extension HostFolderList: NativeControlConfiguration {
    typealias Coordinator = MacFolderTable
    func makeCoordinator() -> MacFolderTable { MacFolderTable() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }
  }

  final class MacFolderTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    private let table = NSTableView()
    private var source: HostFolderList?
    private var replacingPage = false

    override init() {
      super.init()
      table.headerView = nil
      table.style = .inset
      table.rowSizeStyle = .medium
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      let column = NSTableColumn(identifier: .init("folder"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.setAccessibilityLabel("Folders")
      table.dataSource = self
      table.delegate = self
      table.target = self
      table.doubleAction = #selector(openClickedFolder)
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
    }

    func update(_ next: HostFolderList) {
      let previous = source?.page
      source = next
      guard previous !== next.page else { return }
      replacingPage = true
      defer { replacingPage = false }
      table.deselectAll(nil)
      table.reloadData()
      if table.numberOfRows > 0 { table.scrollRowToVisible(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { source?.page?.folders.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let entry = source?.page?[row] else { return nil }
      let key = NSUserInterfaceItemIdentifier("folder")
      let cell =
        tableView.makeView(withIdentifier: key, owner: nil) as? FolderNameCell
        ?? FolderNameCell()
      cell.identifier = key
      cell.label.stringValue = entry.name
      cell.setAccessibilityIdentifier("folder-browser-row-\(entry.name)")
      return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !replacingPage, let source else { return }
      source.select(source.page?[table.selectedRow]?.path)
    }

    @objc private func openClickedFolder() {
      guard let source, let entry = source.page?[table.clickedRow] else { return }
      source.open(entry.path)
    }
  }

  private final class FolderNameCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    override var backgroundStyle: NSView.BackgroundStyle {
      didSet { label.cell?.backgroundStyle = backgroundStyle }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      let symbol = NSImageView()
      symbol.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
      symbol.contentTintColor = .controlAccentColor
      label.lineBreakMode = .byTruncatingTail
      for view in [symbol as NSView, label] {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
      }
      NSLayoutConstraint.activate([
        symbol.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.small),
        symbol.centerYAnchor.constraint(equalTo: centerYAnchor),
        label.leadingAnchor.constraint(
          equalTo: symbol.trailingAnchor, constant: Theme.Spacing.small),
        label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        label.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
      symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }
  }
#elseif os(iOS)
  import UIKit

  extension HostFolderList: NativeControlConfiguration {
    typealias Control = MobileFolderTable
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobileFolderTable {
      MobileFolderTable(style: .plain)
    }
    func refresh(_ controller: MobileFolderTable, context: Context) {
      controller.update(self)
    }
  }

  final class MobileFolderTable: UITableViewController {
    private var source: HostFolderList?

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.accessibilityLabel = "Folders"
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "folder")
    }

    func update(_ next: HostFolderList) {
      loadViewIfNeeded()
      let previous = source?.page
      source = next
      guard previous !== next.page else { return }
      tableView.reloadData()
      if let path = tableView.indexPathForSelectedRow {
        tableView.deselectRow(at: path, animated: false)
      }
      tableView.setContentOffset(
        CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      source?.page?.folders.count ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "folder", for: path)
      guard let entry = source?.page?[path.row] else { return cell }
      var content = cell.defaultContentConfiguration()
      content.text = entry.name
      content.image = UIImage(systemName: "folder")
      cell.contentConfiguration = content
      cell.accessibilityIdentifier = "folder-browser-row-\(entry.name)"
      return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      source?.select(source?.page?[path.row]?.path)
    }

    override func tableView(_ tableView: UITableView, didDeselectRowAt path: IndexPath) {
      if tableView.indexPathForSelectedRow == nil { source?.select(nil) }
    }

    override func tableView(_ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath)
    {
      guard let source, let entry = source.page?[path.row] else { return }
      source.open(entry.path)
    }
  }
#endif
