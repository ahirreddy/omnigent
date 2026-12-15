#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacComposerSubagentList: NativeControlConfiguration {
    let children: [SubagentChild]
    let label: String
    let open: (@MainActor (String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }

    func refresh(_ scroll: NSScrollView, context: Context) {
      context.coordinator.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      var height = 2 * Theme.Spacing.small
      for child in children {
        height += MacSubagentRow.height(for: child)
        if height >= 380 { return CGSize(width: 360, height: 380) }
      }
      return CGSize(width: 360, height: height)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
      let scroll = NSScrollView()
      private let table = MacSubagentTable()
      private var children: [SubagentChild] = []
      private var open: (@MainActor (String) -> Void)?
      private var environment = NativeViewContext()

      override init() {
        super.init()
        table.style = .plain
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.usesAutomaticRowHeights = false
        table.setAccessibilityIdentifier("composer-subagent-list")
        let column = NSTableColumn(identifier: .init("child"))
        column.minWidth = 1
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.choose = { [weak self] index in
          guard let self, environment.isEnabled, children.indices.contains(index) else { return }
          open?(children[index].id)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(
          top: Theme.Spacing.small, left: 0, bottom: Theme.Spacing.small, right: 0)
        scroll.documentView = table
      }

      func show(_ list: MacComposerSubagentList, environment next: NativeViewContext) {
        let previous = children
        let restyle =
          environment.layoutDirection != next.layoutDirection
          || environment.colorScheme != next.colorScheme
          || environment.colorSchemeContrast != next.colorSchemeContrast
          || environment.accessibilityReduceMotion != next.accessibilityReduceMotion
          || (open != nil) != (list.open != nil) || environment.isEnabled != next.isEnabled
        environment = next
        open = list.open
        table.setAccessibilityLabel(list.label)
        guard restyle || previous != list.children else { return }
        children = list.children
        if previous.isEmpty {
          table.reloadData()
          return
        }
        let sameOrder = previous.elementsEqual(children) { $0.id == $1.id }
        if !sameOrder {
          let selectedID =
            previous.indices.contains(table.selectedRow) ? previous[table.selectedRow].id : nil
          MacTableRowChanges(from: previous.map(\.id), to: children.map(\.id)).apply(to: table)
          if let selectedID, let row = children.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          }
        }
        let oldHeights =
          sameOrder
          ? [:]
          : Dictionary(
            previous.map { ($0.id, MacSubagentRow.height(for: $0)) },
            uniquingKeysWith: { first, _ in first })
        var resized = IndexSet()
        for (index, child) in children.enumerated() {
          let old = sameOrder ? MacSubagentRow.height(for: previous[index]) : oldHeights[child.id]
          if let old, old != MacSubagentRow.height(for: child) { resized.insert(index) }
        }
        if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
        let visible = table.rows(in: table.visibleRect)
        for index in visible.location..<NSMaxRange(visible) where children.indices.contains(index) {
          if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false)
            as? MacSubagentRow
          {
            if restyle || !sameOrder || previous[index] != children[index] {
              configure(cell, at: index)
            }
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { children.count }

      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        MacSubagentRow.height(for: children[row])
      }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        environment.isEnabled && open != nil
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        let id = NSUserInterfaceItemIdentifier("composer-child")
        let cell =
          tableView.makeView(withIdentifier: id, owner: self) as? MacSubagentRow ?? MacSubagentRow()
        cell.identifier = id
        configure(cell, at: row)
        return cell
      }

      private func configure(_ cell: MacSubagentRow, at index: Int) {
        cell.show(
          children[index], environment: environment, enabled: environment.isEnabled && open != nil)
        cell.choose = { [weak self] id in self?.open?(id) }
      }
    }
  }

  private final class MacSubagentTable: NSTableView {
    var choose: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
      if selectedRow >= 0,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == " "
      {
        choose?(selectedRow)
      } else {
        super.keyDown(with: event)
      }
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let button = responder as? MacPressButton, button.isDescendant(of: self) { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }
#endif
