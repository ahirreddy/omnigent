#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacPolicyTable: NativeControlConfiguration {
    let rows: [ServerSettingRow]
    let setEnabled: (@MainActor (ServerSettingRow, Bool) -> Void)?
    let remove: (@MainActor (ServerSettingRow) -> Void)?
    let requestRemoval: @MainActor (PolicyRemoval) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ scroll: NSScrollView, context: Context) {
      context.coordinator.update(
        self, enabled: context.environment.isEnabled,
        rightToLeft: context.environment.layoutDirection == .rightToLeft)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let scroll = NSScrollView()
      private let table = NSTableView()
      private let column = NSTableColumn(identifier: .init("policy"))
      private var model: MacPolicyTable?
      private var width: CGFloat = 0
      private var enabled = true
      private var rightToLeft = false

      override init() {
        super.init()
        table.headerView = nil
        table.style = .plain
        table.rowSizeStyle = .custom
        table.rowHeight = 44
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("Default policies")
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
      }

      func update(_ next: MacPolicyTable, enabled: Bool, rightToLeft: Bool) {
        let controlsChanged = self.enabled != enabled || self.rightToLeft != rightToLeft
        self.enabled = enabled
        self.rightToLeft = rightToLeft
        let previous = model
        model = next
        let deletionChanged = (previous?.remove == nil) != (next.remove == nil)
        let rowsChanged = previous?.rows != next.rows
        guard
          rowsChanged || deletionChanged || controlsChanged
            || (previous?.setEnabled == nil) != (next.setEnabled == nil)
        else { return }
        if rowsChanged || deletionChanged {
          let before = previous?.rows.map(\.id) ?? []
          let after = next.rows.map(\.id)
          let anchor = table.visibleSettingsRow(from: before, to: after)
          if before.isEmpty {
            table.reloadData()
            table.resolveSettingsRowPositions()
          } else if before != after || deletionChanged {
            MacTableRowChanges(from: before, to: after).apply(to: table)
            table.refreshSettingsRowHeights()
          } else if let previous {
            let resized = IndexSet(
              next.rows.indices.filter {
                let old = previous.rows[$0]
                let new = next.rows[$0]
                return old.name != new.name || old.policyDetail != new.policyDetail
                  || (next.remove != nil && old.isReadOnly != new.isReadOnly)
              })
            if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
          }
          if let (row, offset) = anchor {
            scroll.contentView.scroll(to: .init(x: 0, y: table.rect(ofRow: row).minY + offset))
            scroll.reflectScrolledClipView(scroll.contentView)
          }
        }
        table.enumerateAvailableRowViews { [self] _, row in
          if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? MacPolicyCell
          {
            bind(cell, at: row)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { model?.rows.count ?? 0 }
      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
      func tableViewColumnDidResize(_ notification: Notification) {
        guard column.width > 0, column.width != width else { return }
        width = column.width
        table.refreshSettingsRowHeights()
      }
      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard let model, model.rows.indices.contains(row), width > 0 else { return table.rowHeight }
        let policy = model.rows[row]
        return MacPolicyCell.height(
          policy, width: width, showsDelete: !policy.isReadOnly && model.remove != nil)
      }
      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        let id = NSUserInterfaceItemIdentifier("policy-row")
        let cell =
          tableView.makeView(withIdentifier: id, owner: nil) as? MacPolicyCell ?? MacPolicyCell()
        cell.identifier = id
        bind(cell, at: row)
        return cell
      }

      private func bind(_ cell: MacPolicyCell, at row: Int) {
        guard let model, model.rows.indices.contains(row) else { return }
        let policy = model.rows[row]
        cell.apply(
          policy, allowsToggle: enabled && model.setEnabled != nil,
          showsDelete: model.remove != nil && !policy.isReadOnly, enabled: enabled,
          rightToLeft: rightToLeft)
        cell.setEnabled = { [weak self] value in
          guard let self, let current = editable(policy.id) else { return }
          self.model?.setEnabled?(current, value)
        }
        cell.remove = { [weak self] in
          guard let self, let current = editable(policy.id) else { return }
          self.model?.requestRemoval(
            PolicyRemoval(name: current.name) { [weak self] in
              guard let self, let latest = editable(policy.id) else { return }
              self.model?.remove?(latest)
            })
        }
      }

      private func editable(_ id: String) -> ServerSettingRow? {
        guard enabled, let row = model?.rows.first(where: { $0.id == id }), !row.isReadOnly else {
          return nil
        }
        return row
      }
    }
  }
#endif
