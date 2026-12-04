#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacPaletteResults: NSViewRepresentable {
    let content: PaletteResultList

    func makeCoordinator() -> MacPaletteTable { MacPaletteTable() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ view: NSScrollView, context: Context) {
      context.coordinator.update(content, environment: context.environment)
    }
  }

  private final class PaletteTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
  }

  final class MacPaletteTable: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    let scroll = NSScrollView()
    private let table = PaletteTableView()
    private enum Row {
      case header(String)
      case entry(PaletteEntry)
      case status
    }
    private var rows: [Row] = []
    private var entryRows: [String: Int] = [:]
    private var results: PaletteResultList?
    private var selectionColor = NSColor.clear

    override init() {
      super.init()
      table.style = .plain
      table.headerView = nil
      table.intercellSpacing = .zero
      table.rowHeight = 44
      table.usesAutomaticRowHeights = true
      table.backgroundColor = .clear
      table.selectionHighlightStyle = .none
      table.floatsGroupRows = true
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      let column = NSTableColumn(identifier: .init("palette"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.delegate = self
      table.dataSource = self
      table.setAccessibilityIdentifier("palette-results")
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
    }

    func update(_ next: PaletteResultList, environment: EnvironmentValues) {
      let previous = results
      results = next
      let color = NSColor(ThemeColor.selection.resolve(in: environment))
      let colorChanged = color != selectionColor
      selectionColor = color
      if previous?.sections != next.sections {
        rows.removeAll(keepingCapacity: true)
        entryRows.removeAll(keepingCapacity: true)
        for section in next.sections {
          rows.append(.header(section.title))
          for entry in section.entries {
            if entryRows[entry.id] == nil { entryRows[entry.id] = rows.count }
            rows.append(.entry(entry))
          }
        }
        if next.status != nil { rows.append(.status) }
        table.reloadData()
      } else {
        updateStatus(previous?.status, next.status)
        let newHighlight = previous?.query != next.query || previous?.quickPick != next.quickPick
        if newHighlight || colorChanged {
          table.enumerateAvailableRowViews { view, index in
            guard let cell = view.view(atColumn: 0) as? MacPaletteResultCell,
              self.rows.indices.contains(index), case .entry(let entry) = self.rows[index]
            else { return }
            if newHighlight {
              self.configure(cell, entry)
            } else {
              cell.mark(entry.id == next.selection, color: color)
            }
          }
        } else if previous?.selection != next.selection {
          mark(previous?.selection, selected: false)
          mark(next.selection, selected: true)
        }
      }
      if previous?.selection != next.selection, let id = next.selection, let row = entryRows[id] {
        table.scrollRowToVisible(row)
      }
    }

    private func updateStatus(_ old: PaletteSearchStatus?, _ next: PaletteSearchStatus?) {
      if old == nil, next != nil {
        rows.append(.status)
        table.insertRows(at: IndexSet(integer: rows.count - 1), withAnimation: [])
      } else if old != nil, next == nil {
        rows.removeLast()
        table.removeRows(at: IndexSet(integer: rows.count), withAnimation: [])
      } else if let next,
        let cell = table.view(atColumn: 0, row: rows.count - 1, makeIfNecessary: false)
          as? MacPaletteStatusCell
      {
        cell.show(next)
        if old?.content != next.content {
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: rows.count - 1))
        }
      }
    }

    private func mark(_ id: String?, selected: Bool) {
      guard let id, let row = entryRows[id],
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
          as? MacPaletteResultCell
      else { return }
      cell.mark(selected, color: selectionColor)
    }

    private func configure(_ cell: MacPaletteResultCell, _ entry: PaletteEntry) {
      guard let results else { return }
      cell.show(entry, highlighted: results.highlighted(entry))
      cell.mark(entry.id == results.selection, color: selectionColor)
      cell.activate = { [weak self, weak cell] id in
        guard let self, let cell else { return }
        let index = table.row(for: cell)
        guard rows.indices.contains(index), case .entry(let current) = rows[index],
          current.id == id, current.isEnabled
        else { return }
        self.results?.activate(current)
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      if case .header = rows[row] { return true }
      return false
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      switch rows[row] {
      case .header(let title):
        let key = NSUserInterfaceItemIdentifier("palette-header")
        let label =
          table.makeView(withIdentifier: key, owner: nil) as? NSTextField
          ?? NSTextField(labelWithString: "")
        label.identifier = key
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabelColor
        label.stringValue = title
        return label
      case .entry(let entry):
        let key = NSUserInterfaceItemIdentifier("palette-result")
        let cell =
          table.makeView(withIdentifier: key, owner: nil) as? MacPaletteResultCell
          ?? MacPaletteResultCell()
        cell.identifier = key
        configure(cell, entry)
        return cell
      case .status:
        guard let status = results?.status else { return nil }
        let key = NSUserInterfaceItemIdentifier("palette-status")
        let cell =
          tableView.makeView(withIdentifier: key, owner: nil) as? MacPaletteStatusCell
          ?? MacPaletteStatusCell()
        cell.identifier = key
        cell.show(status)
        return cell
      }
    }
  }
#endif
