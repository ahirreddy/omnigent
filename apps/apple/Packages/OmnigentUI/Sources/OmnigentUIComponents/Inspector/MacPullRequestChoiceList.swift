#if os(macOS)
  import AppKit
  import SwiftUI

  nonisolated enum MacPullRequestChoiceRow: Hashable {
    case heading(String)
    case notice(String, failed: Bool)
    case choice(PullRequestChip, typed: Bool = false)

    enum ID: Equatable {
      case heading(String)
      case notice
      case typed
      case choice(String)
    }

    var id: ID {
      switch self {
      case .heading(let title): .heading(title)
      case .notice: .notice
      case .choice(let item, let typed): typed ? .typed : .choice(item.id)
      }
    }

    var item: PullRequestChip? {
      if case .choice(let item, _) = self { return item }
      return nil
    }
  }

  private struct MacChoiceHeightKey: Hashable {
    let row: MacPullRequestChoiceRow
    let width: CGFloat
  }

  struct MacPullRequestChoiceList: NSViewRepresentable {
    let rows: [MacPullRequestChoiceRow]
    let selected: Set<String>
    let label: String
    let toggle: (String, Bool) -> Void

    @ScaledMetric(relativeTo: .body) private var bodySize = NSFont.preferredFont(
      forTextStyle: .body
    ).pointSize
    @ScaledMetric(relativeTo: .caption) private var captionSize = NSFont.preferredFont(
      forTextStyle: .caption1
    ).pointSize

    init(
      rows: [MacPullRequestChoiceRow], selected: Set<String>, label: String,
      toggle: @escaping (String, Bool) -> Void
    ) {
      self.rows = rows
      self.selected = selected
      self.label = label
      self.toggle = toggle
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
      let style = MacChoiceStyle(
        bodySize: bodySize, captionSize: captionSize,
        rtl: context.environment.layoutDirection == .rightToLeft,
        failure: NSColor(Theme.failure.resolve(in: context.environment)))
      context.coordinator.update(self, style: style, enabled: context.environment.isEnabled)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let table = MacPullRequestChoiceTable()
      private var rows: [MacPullRequestChoiceRow] = []
      private var selected: Set<String> = []
      private var heights = BoundedCache<MacChoiceHeightKey, CGFloat>(limit: 512)
      private var style: MacChoiceStyle?
      private var enabled = true
      private var toggle: ((String, Bool) -> Void)?
      lazy var scroll: NSScrollView = {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("choice"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(activateClicked)
        table.activate = { [weak self] row in self?.activate(row) }
        scroll.documentView = table
        return scroll
      }()

      func update(_ list: MacPullRequestChoiceList, style: MacChoiceStyle, enabled: Bool) {
        toggle = list.toggle
        table.setAccessibilityLabel(list.label)
        let previous = rows
        let styleChanged = self.style != style
        guard
          previous != list.rows || selected != list.selected || styleChanged
            || self.enabled != enabled
        else { return }
        let selection =
          previous.indices.contains(table.selectedRow) ? previous[table.selectedRow].item?.id : nil
        let focused = (unsafe table.window)?.firstResponder as? NSButton
        let focusedID =
          focused?.isDescendant(of: table) == true
          ? (unsafe focused?.superview as? MacPullRequestChoiceCell)?.itemID : nil
        if styleChanged { heights = BoundedCache(limit: heights.capacity) }
        self.style = style
        selected = list.selected
        self.enabled = enabled
        rows = list.rows
        if !previous.elementsEqual(rows, by: { $0.id == $1.id }) {
          table.reloadData()
          restore(selection: selection, focused: focusedID)
        } else if styleChanged || previous != rows {
          let changed = IndexSet(
            rows.indices.filter {
              styleChanged
                || (previous[$0] != rows[$0]
                  && height(previous[$0], style: style) != height(rows[$0], style: style))
            })
          if !changed.isEmpty { table.noteHeightOfRows(withIndexesChanged: changed) }
        }
        table.enumerateAvailableRowViews { row, index in
          if let cell = row.view(atColumn: 0) as? MacPullRequestChoiceCell {
            self.show(cell, at: index)
          }
        }
      }

      private func restore(selection: String?, focused: String?) {
        if let selection, let row = rows.firstIndex(where: { $0.item?.id == selection }) {
          table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
          table.deselectAll(nil)
        }
        if let focused, let row = rows.firstIndex(where: { $0.item?.id == focused }) {
          table.scrollRowToVisible(row)
          let cell =
            table.view(atColumn: 0, row: row, makeIfNecessary: true) as? MacPullRequestChoiceCell
          _ = (unsafe table.window)?.makeFirstResponder(cell?.check)
        } else if focused != nil {
          _ = (unsafe table.window)?.makeFirstResponder(table)
        }
      }

      @objc private func activateClicked() { activate(table.clickedRow) }

      private func activate(_ row: Int) {
        guard enabled, rows.indices.contains(row), let item = rows[row].item else { return }
        toggle?(item.id, !selected.contains(item.id))
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].item != nil
      }
      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row), let style else { return 24 }
        return height(rows[row], style: style)
      }
      private func height(_ row: MacPullRequestChoiceRow, style: MacChoiceStyle) -> CGFloat {
        let key = MacChoiceHeightKey(row: row, width: table.tableColumns[0].width)
        return heights.value(for: key) { style.geometry(for: key.row, width: key.width).height }
      }
      func tableViewColumnDidResize(_ notification: Notification) {
        guard table.numberOfRows > 0 else { return }
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
      }
      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        let id = NSUserInterfaceItemIdentifier("pr-choice")
        let cell =
          tableView.makeView(withIdentifier: id, owner: nil) as? MacPullRequestChoiceCell
          ?? MacPullRequestChoiceCell()
        cell.identifier = id
        show(cell, at: row)
        return cell
      }
      private func show(_ cell: MacPullRequestChoiceCell, at row: Int) {
        guard rows.indices.contains(row), let style else { return }
        let model = rows[row]
        cell.apply(
          model, style: style, checked: model.item.map { selected.contains($0.id) } ?? false,
          enabled: enabled)
        cell.toggle = { [weak self, weak cell] in
          guard let self, let cell else { return }
          self.activate(self.table.row(for: cell))
        }
      }
    }
  }

  final class MacPullRequestChoiceTable: NSTableView {
    var activate: ((Int) -> Void)?
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let button = responder as? NSButton, unsafe button.superview is MacPullRequestChoiceCell {
        return true
      }
      return super.validateProposedFirstResponder(responder, for: event)
    }

    override func keyDown(with event: NSEvent) {
      if selectedRow >= 0, [36, 49, 76].contains(event.keyCode),
        event.modifierFlags.isDisjoint(with: [.command, .control, .shift, .option])
      {
        activate?(selectedRow)
      } else {
        super.keyDown(with: event)
      }
    }
  }
#endif
