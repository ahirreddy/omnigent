#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacRecentSessionsList: NSViewRepresentable {
    let source: RecentSessionsSwitcherView

    func makeNSView(context: Context) -> RecentSessionsScrollView { RecentSessionsScrollView() }

    func updateNSView(_ view: RecentSessionsScrollView, context: Context) { view.update(source) }
  }

  final class RecentSessionsScrollView: NSScrollView, NSTableViewDelegate, NSTableViewDataSource {
    private let rowsView = RecentSessionsTable()
    private var source: RecentSessionsSwitcherView?
    private var pendingReveal: Int?

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      rowsView.style = .plain
      rowsView.headerView = nil
      rowsView.backgroundColor = .clear
      rowsView.selectionHighlightStyle = .none
      rowsView.rowHeight = RecentSessionButton.rowHeight
      rowsView.intercellSpacing = NSSize(width: 0, height: Theme.Spacing.tiny)
      let column = NSTableColumn(identifier: .init("session"))
      column.minWidth = 0
      rowsView.addTableColumn(column)
      rowsView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      rowsView.delegate = self
      rowsView.dataSource = self
      rowsView.setAccessibilityLabel("Recent Sessions")
      documentView = rowsView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ next: RecentSessionsSwitcherView) {
      let previous = source?.state
      let state = next.state
      source = next
      if previous?.rows != state.rows {
        if let previous {
          MacTableRowChanges(from: previous.rows.map(\.id), to: state.rows.map(\.id)).apply(
            to: rowsView)
          rowsView.enumerateAvailableRowViews { row, index in
            if let button = row.view(atColumn: 0) as? RecentSessionButton {
              self.show(button, at: index)
            }
          }
        } else {
          rowsView.reloadData()
        }
      } else if previous?.selected != state.selected {
        if let old = previous?.selected { refreshSelection(at: old) }
        refreshSelection(at: state.selected)
      }
      if previous?.selected != state.selected || previous?.selectedID != state.selectedID {
        pendingReveal = state.rows.indices.contains(state.selected) ? state.selected : nil
        revealSelection()
      }
    }

    override func layout() {
      super.layout()
      revealSelection()
    }

    private func revealSelection() {
      guard let row = pendingReveal, contentSize.height > 0, row < rowsView.numberOfRows else {
        return
      }
      pendingReveal = nil
      rowsView.scrollRowToVisible(row)
    }

    private func refreshSelection(at index: Int) {
      guard index >= 0, index < rowsView.numberOfRows,
        let button = rowsView.view(atColumn: 0, row: index, makeIfNecessary: false)
          as? RecentSessionButton
      else { return }
      show(button, at: index)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { source?.state.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      let id = NSUserInterfaceItemIdentifier("recent-session")
      let button =
        tableView.makeView(withIdentifier: id, owner: nil) as? RecentSessionButton
        ?? RecentSessionButton()
      button.identifier = id
      button.choose = { [weak self, weak button] commit in
        guard let self, let button, let source else { return }
        let index = rowsView.row(for: button)
        guard source.state.rows.indices.contains(index),
          source.state.rows[index].id == button.session?.id
        else { return }
        source.select(index)
        if commit { source.commit() }
      }
      show(button, at: row)
      return button
    }

    private func show(_ button: RecentSessionButton, at index: Int) {
      guard let state = source?.state, state.rows.indices.contains(index) else { return }
      button.update(state.rows[index], selected: index == state.selected)
    }
  }

  private final class RecentSessionsTable: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if responder is RecentSessionButton { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }
#endif
