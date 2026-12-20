#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacAgentTreeList: NativeControlConfiguration {
    let state: AgentTreeState
    let collapsed: Set<String>
    let open: (@MainActor (String) -> Void)?
    let toggle: @MainActor (String) -> Void

    typealias Coordinator = AgentTreeTableController
    func makeCoordinator() -> AgentTreeTableController { AgentTreeTableController() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }
  }

  final class AgentTreeTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var rows: [AgentTreeListRow] = []
    private var displayed: MacAgentTreeList?
    private var style = AgentTreeCellStyle(environment: NativeViewContext())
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

    func update(_ next: MacAgentTreeList, environment: NativeViewContext) {
      let previous = displayed
      displayed = next
      let nextStyle = AgentTreeCellStyle(environment: environment)
      let styleChanged = style != nextStyle
      style = nextStyle
      if previous?.state.nodes != next.state.nodes || previous?.collapsed != next.collapsed
        || previous?.state.errorMessage != next.state.errorMessage
      {
        apply(next.state.listRows(collapsed: next.collapsed))
      } else if !styleChanged, previous?.state.currentID == next.state.currentID,
        (previous?.open != nil) == (next.open != nil)
      {
        return
      }
      let visible = table.rows(in: table.visibleRect)
      guard visible.location != NSNotFound else { return }
      for row in (visible.location..<NSMaxRange(visible)).clamped(to: rows.indices) {
        if let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
          configure(view, row: rows[row])
        }
      }
    }

    private func apply(_ next: [AgentTreeListRow]) {
      let old = rows
      rows = next
      if old.isEmpty {
        table.reloadData()
        return
      }
      let oldIDs = old.map(\.id)
      let nextIDs = next.map(\.id)
      MacTableRowChanges(from: oldIDs, to: nextIDs).apply(to: table)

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

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      guard rows.indices.contains(row) else { return tableView.rowHeight }
      return height(rows[row])
    }

    private func height(_ row: AgentTreeListRow) -> CGFloat {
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
      guard rows.indices.contains(row) else { return false }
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
      guard rows.indices.contains(row) else { return nil }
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

    private func configure(_ view: NSView, row: AgentTreeListRow) {
      if case .agent(let node) = row, let displayed, let cell = view as? AgentTreeTableCell {
        cell.show(
          node, current: displayed.state.currentID == node.id,
          collapsed: displayed.collapsed.contains(node.id), canOpen: displayed.open != nil,
          style: style)
      } else if let cell = view as? AgentTreeNoticeCell, let message = row.message {
        cell.label.stringValue = message
        cell.label.textColor = row == .hint ? .secondaryLabelColor : style.failure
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
