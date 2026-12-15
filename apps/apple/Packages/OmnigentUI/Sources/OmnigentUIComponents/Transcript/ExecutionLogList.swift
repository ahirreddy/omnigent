import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Both streams and stored items use reusable cells. Only open rows measure their JSON.
final class ExecutionLogList: NativeSlot {
  struct Entry {
    let number: UInt64
    let timestamp: String?
    let compact: String
    let pretty: String
  }

  let context: NativeViewContext
  private let stream: Bool
  private let message = NativeSlot(frame: .zero)
  private let body = NativeSlot(frame: .zero)
  private var entries = [Entry]()
  private var opened = Set<UInt64>()
  private var heights = [UInt64: CGFloat]()
  private var width: CGFloat = 0
  private var watcher: Task<Void, Never>?
  var empty: NativeView? { didSet { if entries.isEmpty { body.content = empty } } }
  var more: (() -> Void)?
  var hasMore = false
  #if os(macOS)
    private let scroll = NSScrollView()
    private let table = NSTableView()
  #else
    private let table = UITableView(frame: .zero, style: .plain)
  #endif

  init(stream: Bool, in context: NativeViewContext) {
    self.stream = stream
    self.context = context
    super.init(frame: .zero)
    #if os(macOS)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.selectionHighlightStyle = .none
      let column = NSTableColumn(identifier: .init("item"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      scroll.documentView = table
    #else
      table.backgroundColor = .clear
      table.estimatedRowHeight = 40
      table.allowsSelection = false
      table.register(UITableViewCell.self, forCellReuseIdentifier: "item")
    #endif
    table.dataSource = self
    table.delegate = self
    let columnView = NativeStack(.vertical)
    columnView.append(message)
    columnView.append(body, share: 1)
    content = columnView
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func follow(_ read: @escaping @MainActor () async -> Void) {
    attachmentDidChange = { [weak self] mounted in
      self?.watcher?.cancel()
      self?.watcher = mounted ? Task { await read() } : nil
    }
  }

  func showFailure(_ failure: String, retry: @escaping @MainActor () -> Void) {
    let line = NativeStack(.horizontal, spacing: 8, insets: .init(10), alignment: .center)
    line.append(
      contentCaption(
        "Failed to Load Items\n\(failure)", symbol: "exclamationmark.triangle",
        in: context, color: Theme.failure.resolve(in: context)), share: 1)
    line.append(ContentAction("Retry", in: context, action: retry))
    message.content = line
    if entries.isEmpty { body.content = nil }
  }

  func clearFailure() { message.content = nil }

  func replace(_ rows: [Entry]) {
    entries = rows
    heights.removeAll(keepingCapacity: true)
    if !opened.isEmpty { opened.formIntersection(rows.map(\.number)) }
    guard !entries.isEmpty else {
      body.content = empty
      return
    }
    #if os(macOS)
      body.content = scroll
    #else
      body.content = table
    #endif
    table.reloadData()
    if stream {
      Task { [weak self] in
        guard let self, let last = entries.indices.last else { return }
        #if os(macOS)
          table.scrollRowToVisible(last)
        #else
          table.scrollToRow(at: IndexPath(row: last, section: 0), at: .bottom, animated: false)
        #endif
      }
    }
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    if width != rect.width {
      width = rect.width
      heights.removeAll(keepingCapacity: true)
      if !opened.isEmpty { table.reloadData() }
    }
  }

  private var rowHeight: CGFloat {
    #if os(macOS)
      30
    #else
      44
    #endif
  }

  private func height(_ row: Int) -> CGFloat {
    let entry = entries[row]
    guard opened.contains(entry.number) else { return rowHeight }
    if let height = heights[entry.number] { return height }
    let size = cell(row).contentSizeThatFits(width: max(1, table.bounds.width))
    heights[entry.number] = size.height
    return size.height
  }

  private func cell(_ row: Int) -> NativeView {
    let entry = entries[row]
    let expanded = opened.contains(entry.number)
    let line = NativeStack(
      .horizontal, spacing: 6, insets: .init(horizontal: 12, vertical: 0), alignment: .center)
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.callout).pointSize, weight: .regular)
    line.append(contentIcon(expanded ? "chevron.down" : "chevron.right", size: 12))
    let title = "#\(entry.number)" + (entry.timestamp.map { " \($0)" } ?? "")
    line.append(contentLabel(title, font: font, color: .secondaryText, lines: 1))
    if !expanded { line.append(contentLabel(entry.compact, font: font, lines: 1), share: 1) }
    let action = PressableContent(line, label: title, in: context) { [weak self] in
      self?.toggle(row)
    }
    action.button.identify(stream ? "execution-log-event" : "execution-log-entry")
    let column = NativeStack(.vertical)
    column.append(action, fixed: rowHeight)
    if expanded {
      #if os(macOS)
        let detail = contentLabel(entry.pretty, font: font, selectable: true)
      #else
        let detail = UITextView()
        detail.isScrollEnabled = false
        detail.isEditable = false
        detail.backgroundColor = .clear
        detail.font = font
        detail.text = entry.pretty
      #endif
      column.append(
        NativeStack(.vertical, insets: .init(horizontal: 18, vertical: 4), views: [detail]))
    }
    return column
  }

  private func toggle(_ row: Int) {
    guard entries.indices.contains(row) else { return }
    let number = entries[row].number
    if !opened.insert(number).inserted { opened.remove(number) }
    #if os(macOS)
      let rows = IndexSet(integer: row)
      table.noteHeightOfRows(withIndexesChanged: rows)
      table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
    #else
      table.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
    #endif
  }

  private func displayed(_ row: Int) {
    if hasMore, row == entries.count - 1 {
      Task { [weak self] in self?.more?() }
    }
  }
}

#if os(macOS)
  extension ExecutionLogList: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(row) }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      displayed(row)
      let key = NSUserInterfaceItemIdentifier("item")
      let view =
        tableView.makeView(withIdentifier: key, owner: nil) as? NativeSlot
        ?? NativeSlot(frame: .zero)
      view.identifier = key
      view.content = cell(row)
      return view
    }
  }
#else
  extension ExecutionLogList: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      entries.count
    }
    func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
      height(path.row)
    }
    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      let holder = tableView.dequeueReusableCell(withIdentifier: "item", for: path)
      holder.backgroundColor = .clear
      for old in holder.contentView.subviews { old.removeFromSuperview() }
      let row = cell(path.row)
      row.frame = holder.contentView.bounds
      row.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      holder.contentView.addSubview(row)
      return holder
    }
    func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt path: IndexPath
    ) {
      displayed(path.row)
    }
  }
#endif
