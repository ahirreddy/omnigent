#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacAgentTreeList: NSViewRepresentable {
    let state: AgentTreeState
    let collapsed: Set<String>
    let open: (@MainActor (String) -> Void)?
    let toggle: @MainActor (String) -> Void

    func makeCoordinator() -> AgentTreeTableController { AgentTreeTableController() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }
  }

  final class AgentTreeTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private enum RowID: Hashable {
      case agent(String)
      case error
      case hint
    }

    private enum Row: Equatable {
      case agent(AgentTreeNode)
      case error(String)
      case hint

      var id: RowID {
        switch self {
        case .agent(let node): .agent(node.id)
        case .error: .error
        case .hint: .hint
        }
      }

      var message: String? {
        switch self {
        case .error(let detail): "Couldn't refresh: \(detail)"
        case .hint: "Sub-agents this session starts appear here."
        case .agent: nil
        }
      }
    }

    private var rows: [Row] = []
    private var displayed: MacAgentTreeList?
    private var style = AgentTreeCellStyle(environment: EnvironmentValues())
    let table = AgentTreeTableView()
    lazy var scrollView: NSScrollView = {
      let column = NSTableColumn(identifier: .init("agent"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.headerView = nil
      table.style = .plain
      table.intercellSpacing = .zero
      table.backgroundColor = .clear
      table.dataSource = self
      table.delegate = self
      table.openSelection = { [weak self] in self?.openSelected() }
      table.setAccessibilityLabel("Agents")
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
      return scroll
    }()

    func update(_ next: MacAgentTreeList, environment: EnvironmentValues) {
      let previous = displayed
      displayed = next
      let nextStyle = AgentTreeCellStyle(environment: environment)
      let styleChanged = style != nextStyle
      style = nextStyle
      if previous?.state.nodes != next.state.nodes || previous?.collapsed != next.collapsed
        || previous?.state.errorMessage != next.state.errorMessage
      {
        var nextRows = next.state.visible(collapsed: next.collapsed).map(Row.agent)
        if let error = next.state.errorMessage { nextRows.insert(.error(error), at: 0) }
        if next.state.nodes.count == 1 { nextRows.append(.hint) }
        apply(nextRows)
      } else if !styleChanged, previous?.state.currentID == next.state.currentID,
        (previous?.open != nil) == (next.open != nil)
      {
        return
      }
      let visible = table.rows(in: table.visibleRect)
      guard visible.location != NSNotFound else { return }
      for row in visible.location..<NSMaxRange(visible) {
        if let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
          configure(view, row: rows[row])
        }
      }
    }

    private func apply(_ next: [Row]) {
      let old = rows
      rows = next
      if old.isEmpty {
        table.reloadData()
        return
      }
      let oldIDs = old.map(\.id)
      let nextIDs = next.map(\.id)
      if nextIDs != oldIDs {
        let difference = nextIDs.difference(from: oldIDs)
        var removed = IndexSet()
        var inserted = IndexSet()
        for change in difference {
          switch change {
          case .remove(let offset, _, _): removed.insert(offset)
          case .insert(let offset, _, _): inserted.insert(offset)
          }
        }
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.insertRows(at: inserted, withAnimation: [])
        table.endUpdates()
      }
      let previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var resized = IndexSet()
      for (index, row) in next.enumerated() {
        if let prior = previous[row.id], prior != row, height(prior) != height(row) {
          resized.insert(index)
        }
      }
      if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(rows[row]) }

    private func height(_ row: Row) -> CGFloat {
      if case .agent(let node) = row { return node.preview == nil ? 30 : 46 }
      let width = max(1, table.tableColumns.first?.width ?? 1)
      let text = NSAttributedString(
        string: row.message ?? "",
        attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)])
      let bounds = text.boundingRect(
        with: NSSize(width: max(1, width - 28), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      return max(28, ceil(bounds.height) + 12)
    }

    func tableViewColumnDidResize(_ notification: Notification) {
      let notes = IndexSet(rows.indices.filter { rows[$0].message != nil })
      if !notes.isEmpty { table.noteHeightOfRows(withIndexesChanged: notes) }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
      if case .agent = rows[row] { return true }
      return false
    }

    private func openSelected() {
      let index = table.selectedRow
      guard rows.indices.contains(index), case .agent(let node) = rows[index] else { return }
      open(node.id)
    }

    private func open(_ id: String) {
      guard let displayed, displayed.state.currentID != id else { return }
      displayed.open?(id)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      let item = rows[row]
      let identifier = NSUserInterfaceItemIdentifier(item.message == nil ? "agent" : "notice")
      let view: NSView
      if let reused = tableView.makeView(withIdentifier: identifier, owner: self) {
        view = reused
      } else if case .agent = item {
        let cell = AgentTreeTableCell()
        cell.open = { [weak self] id in self?.open(id) }
        cell.toggle = { [weak self] id in self?.displayed?.toggle(id) }
        view = cell
      } else {
        view = AgentTreeNoticeCell()
      }
      view.identifier = identifier
      configure(view, row: item)
      return view
    }

    private func configure(_ view: NSView, row: Row) {
      if case .agent(let node) = row, let displayed, let cell = view as? AgentTreeTableCell {
        cell.show(
          node, current: displayed.state.currentID == node.id,
          collapsed: displayed.collapsed.contains(node.id), canOpen: displayed.open != nil,
          style: style)
      } else if let cell = view as? AgentTreeNoticeCell, let message = row.message {
        cell.label.stringValue = message
        cell.label.textColor = row == .hint ? .secondaryLabelColor : NSColor(style.failure)
      }
    }
  }

  private final class AgentTreeNoticeCell: NSTableCellView {
    let label = NSTextField(wrappingLabelWithString: "")

    init() {
      super.init(frame: .zero)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      addSubview(label)
      label.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
        label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        label.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }

  final class AgentTreeTableView: NSTableView {
    var openSelection: (() -> Void)?
    override func keyDown(with event: NSEvent) {
      if selectedRow >= 0,
        event.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control]),
        event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == " "
      {
        openSelection?()
      } else {
        super.keyDown(with: event)
      }
    }
  }
#endif
