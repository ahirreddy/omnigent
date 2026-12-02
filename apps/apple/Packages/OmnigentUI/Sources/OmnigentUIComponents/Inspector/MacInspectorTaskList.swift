#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacInspectorTaskList: NSViewRepresentable {
    let source: InspectorTaskList

    func makeCoordinator() -> MacTaskTableController { MacTaskTableController() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) {
      context.coordinator.update(source, environment: context.environment)
    }
  }

  final class MacTaskTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var source: InspectorTaskList?
    private var environment = EnvironmentValues()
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

    func update(_ next: InspectorTaskList, environment: EnvironmentValues) {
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
      let task: Bool
      if case .task = ids[row] { task = true } else { task = false }
      let key = NSUserInterfaceItemIdentifier(task ? "task" : "task-slot")
      let cell =
        tableView.makeView(withIdentifier: key, owner: nil)
        ?? (task ? MacInspectorTaskCell() : MacTaskSlotCell())
      cell.identifier = key
      configure(cell, at: row)
      return cell
    }

    private func configure(_ cell: NSView, at index: Int) {
      guard let source else { return }
      let id = ids[index]
      if case .task(let key) = id, let row = source.rows.tasks[key],
        let cell = cell as? MacInspectorTaskCell
      {
        cell.show(
          row, expanded: source.expanded.contains(key), flashed: source.jump?.id == key,
          environment: environment, width: table.tableColumns.first?.width ?? table.bounds.width)
        cell.open = { [weak self] in self?.source?.showInChat($0) }
        cell.toggle = { [weak self] in self?.source?.toggle($0) }
        cell.perform = { [weak self] in self?.source?.perform($0, action: $1) }
      } else if let cell = cell as? MacTaskSlotCell {
        let width: CGFloat? = if case .history = id { table.tableColumns.first?.width } else { nil }
        cell.show(
          AnyView(
            source.slot(id).frame(width: width).fixedSize(horizontal: false, vertical: true)
              .id(id).environment(\.self, environment)), measuresHeight: width != nil)
      }
    }

    func tableViewColumnDidResize(_ notification: Notification) {
      table.enumerateAvailableRowViews { view, index in
        if let cell = view.view(atColumn: 0) as? MacInspectorTaskCell {
          cell.measure(width: self.table.tableColumns.first?.width ?? 0)
        } else if self.ids.indices.contains(index), case .history = self.ids[index],
          let cell = view.view(atColumn: 0) as? MacTaskSlotCell
        {
          self.configure(cell, at: index)
        }
      }
    }
  }

  private final class MacTaskSlotCell: NSTableCellView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private lazy var historyHeight = heightAnchor.constraint(equalToConstant: 0)
    private var measuresHeight = false
    private var measurementPending = false

    func show(_ content: AnyView, measuresHeight: Bool) {
      self.measuresHeight = measuresHeight
      host.rootView = content
      if !measuresHeight { historyHeight.isActive = false }
      scheduleMeasurement()
    }

    override func layout() {
      super.layout()
      scheduleMeasurement()
    }

    // The fitted height depends on the table column. Apply it after the hosting layout pass.
    private func scheduleMeasurement() {
      guard measuresHeight, !measurementPending else { return }
      measurementPending = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.measurementPending = false
          guard self.measuresHeight else { return }
          let height = ceil(self.host.intrinsicContentSize.height)
          guard height > 0, !self.historyHeight.isActive || self.historyHeight.constant != height
          else { return }
          self.historyHeight.constant = height
          self.historyHeight.isActive = true
        }
      }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      host.sizingOptions = [.intrinsicContentSize]
      host.translatesAutoresizingMaskIntoConstraints = false
      addSubview(host)
      NSLayoutConstraint.activate([
        host.leadingAnchor.constraint(equalTo: leadingAnchor),
        host.trailingAnchor.constraint(equalTo: trailingAnchor),
        host.topAnchor.constraint(equalTo: topAnchor),
        host.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }
#endif
