import OmnigentPlatform

#if os(macOS)
  import AppKit

  struct MacInspectorTaskList: NativeControlConfiguration {
    typealias Coordinator = MacTaskTableController
    typealias Control = NSScrollView
    let source: InspectorTaskList

    func makeCoordinator() -> MacTaskTableController { MacTaskTableController() }
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.update(source, environment: context.environment)
    }
  }

  final class MacTaskTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var source: InspectorTaskList?
    private var environment = NativeViewContext()
    private var ids: [InspectorTaskRows.ID] = []
    lazy var scroll: NSScrollView = {
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      scroll.contentInsets.bottom = Theme.Spacing.medium
      table.headerView = nil
      table.style = .plain
      table.intercellSpacing = .zero
      table.usesAutomaticRowHeights = true
      table.rowHeight = 38
      table.backgroundColor = .clear
      table.selectionHighlightStyle = .none
      let column = NSTableColumn(identifier: .init("content"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.delegate = self
      table.dataSource = self
      table.setAccessibilityLabel("Tasks")
      scroll.documentView = table
      return scroll
    }()

    func update(_ next: InspectorTaskList, environment: NativeViewContext) {
      let previousJump = source?.jump
      self.environment = environment
      source = next
      let changes = MacTableRowChanges(from: ids, to: next.rows.ids)
      ids = next.rows.ids
      changes.apply(to: table)
      table.enumerateAvailableRowViews { view, index in
        if let cell = view.view(atColumn: 0) as? NSView, self.ids.indices.contains(index) {
          self.configure(cell, at: index)
        }
      }
      if let jump = next.jump, jump != previousJump { center(jump) }
    }

    private func center(_ jump: TaskListJump) {
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.source?.jump == jump,
            let index = self.ids.firstIndex(of: .task(jump.id))
          else { return }
          self.table.scrollRowToVisible(index)
          let clip = self.scroll.contentView
          var rect = clip.bounds
          rect.origin.y = self.table.rect(ofRow: index).midY - rect.height / 2
          clip.scroll(to: clip.constrainBoundsRect(rect).origin)
          self.scroll.reflectScrolledClipView(clip)
        }
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { ids.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard ids.indices.contains(row) else { return nil }
      let key: NSUserInterfaceItemIdentifier
      let make: () -> NSView
      switch ids[row] {
      case .header:
        key = .init("task-header")
        make = { MacTaskHeaderCell() }
      case .task:
        key = .init("task")
        make = { MacInspectorTaskCell() }
      case .history, .formattedHistory:
        key = .init("task-history")
        make = { MacTaskHistoryCell() }
      case .workflows:
        key = .init("task-slot")
        make = { MacTaskSlotCell() }
      }
      let cell = tableView.makeView(withIdentifier: key, owner: nil) ?? make()
      cell.identifier = key
      configure(cell, at: row)
      return cell
    }

    private func configure(_ cell: NSView, at index: Int) {
      guard let source, ids.indices.contains(index) else { return }
      let id = ids[index]
      let width = table.tableColumns.first?.width ?? table.bounds.width
      if let cell = cell as? MacTaskHeaderCell {
        cell.show(source, environment: environment, width: width)
      } else if case .task(let key) = id, let row = source.rows.tasks[key],
        let cell = cell as? MacInspectorTaskCell
      {
        cell.show(
          row, expanded: source.expanded.contains(key), flashed: source.jump?.id == key,
          environment: environment, width: width)
        cell.open = { [weak self] in self?.source?.showInChat($0) }
        cell.toggle = { [weak self] in self?.source?.toggle($0) }
        cell.perform = { [weak self] in self?.source?.perform($0, action: $1) }
      } else if let cell = cell as? MacTaskHistoryCell {
        switch id {
        case .history(let key), .formattedHistory(let key):
          guard let row = source.rows.tasks[key] else { return }
          cell.show(
            row, formatted: id == .formattedHistory(key), environment: environment, width: width)
        default: return
        }
      } else if let cell = cell as? MacTaskSlotCell {
        cell.show(source, in: environment, width: width)
      }
    }

    func tableViewColumnDidResize(_ notification: Notification) {
      table.enumerateAvailableRowViews { view, _ in
        if let cell = view.view(atColumn: 0) as? MacTaskHeaderCell {
          cell.measure(width: self.table.tableColumns.first?.width ?? 0)
        } else if let cell = view.view(atColumn: 0) as? MacInspectorTaskCell {
          cell.measure(width: self.table.tableColumns.first?.width ?? 0)
        } else if let cell = view.view(atColumn: 0) as? MacTaskHistoryCell {
          cell.measure(width: self.table.tableColumns.first?.width ?? 0)
        } else if let cell = view.view(atColumn: 0) as? MacTaskSlotCell {
          cell.measure(width: self.table.tableColumns.first?.width ?? 0)
        }
      }
    }
  }

  final class MacTaskHistoryCell: NSTableCellView {
    let card = TaskHistoryCard(frame: .zero)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(card)
      card.heightChanged = { [weak self] width in self?.measure(width: width) }
      measuredHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TaskRowState, formatted: Bool, environment: NativeViewContext, width: CGFloat)
    {
      card.updateFormattedGoal(formatted ? row : nil, environment: environment)
      card.show(row, environment: environment)
      measure(width: width)
    }

    func measure(width: CGFloat) {
      guard width > 1 else { return }
      let height = card.place(width: width)
      if height != measuredHeight.constant { measuredHeight.constant = height }
    }
  }

  private final class MacTaskSlotCell: NSTableCellView {
    private let content = WorkflowTaskSlot(frame: .zero)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    override var isFlipped: Bool { true }

    func show(_ source: InspectorTaskList, in context: NativeViewContext, width: CGFloat) {
      content.show(source, in: context)
      measure(width: width)
    }

    func measure(width: CGFloat) {
      guard width > 1 else { return }
      let height = ceil(content.preferredSize(in: .init(width: width)).height)
      content.place(in: CGRect(x: 0, y: 0, width: width, height: height))
      if height != measuredHeight.constant { measuredHeight.constant = height }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(content)
      content.sizeDidChange = { [weak self] in
        guard let self else { return }
        self.measure(width: self.content.frame.width)
      }
      measuredHeight.isActive = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }
#endif
