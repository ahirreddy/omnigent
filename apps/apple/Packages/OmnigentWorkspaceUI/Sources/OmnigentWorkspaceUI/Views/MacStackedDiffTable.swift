#if os(macOS)
  import AppKit
  import SwiftUI

  /// All files share a single scroll position. Only visible code and review rows own views.
  struct MacStackedDiffTable: NSViewRepresentable {
    let layout: StackedDiffLayout
    let content: StackedDiffContent
    let actions: StackedDiffActions
    let split: Bool
    let width: CGFloat
    let height: CGFloat

    func makeNSView(context: Context) -> MacStackedDiffScroll { MacStackedDiffScroll() }

    func updateNSView(_ scroll: MacStackedDiffScroll, context: Context) {
      scroll.show(self, environment: context.environment)
    }
  }

  final class MacStackedDiffScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = StackedPatchTable()
    private let column = NSTableColumn(identifier: .init("patch"))
    private let extent = MacStackedDiffWidth()
    private var model: MacStackedDiffTable?
    private var environment = EnvironmentValues()
    private var reportedPath: String?
    private var reportPending = false
    private var pendingJump: StackedDiffScroll?

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.usesAutomaticRowHeights = true
      table.selectionHighlightStyle = .none
      table.columnAutoresizingStyle = .noColumnAutoresizing
      column.minWidth = 0
      column.maxWidth = .greatestFiniteMagnitude
      column.resizingMask = []
      table.addTableColumn(column)
      table.dataSource = self
      table.delegate = self
      table.setAccessibilityLabel("File changes")
      documentView = table
      contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(scheduleReport), name: NSView.boundsDidChangeNotification,
        object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ next: MacStackedDiffTable, environment: EnvironmentValues) {
      let previous = model
      self.environment = environment
      let lineHeight = WorkspaceTheme.lineHeight
      if table.rowHeight != lineHeight { table.rowHeight = lineHeight }
      model = next
      let switched = previous?.split != next.split
      let top = switched ? topFile(in: previous?.layout) : nil
      hasHorizontalScroller = !next.split
      extent.prepare(next) { [weak self] in self?.sizeColumn() }
      sizeColumn()
      let changed = previous?.layout !== next.layout
      if changed {
        if let previous, !switched {
          updateRows(from: previous.layout, to: next.layout)
        } else {
          table.reloadData()
        }
      }
      table.enumerateAvailableRowViews { row, index in
        if let cell = row.view(atColumn: 0) as? NSView { self.configure(cell, at: index) }
      }
      if let request = next.content.scroll, previous?.content.scroll != request {
        pendingJump = request
        DispatchQueue.main.async { [weak self] in self?.perform(request) }
      } else if let top, next.content.scroll == nil {
        reveal(.file(top))
      }
      scheduleReport()
    }

    private func sizeColumn() {
      guard let model else { return }
      let viewport = max(
        1, model.width - (scrollerStyle == .legacy ? verticalScroller?.frame.width ?? 0 : 0))
      let width = model.split ? viewport : extent.width(viewport: viewport)
      if column.width != width {
        column.width = width
        table.setFrameSize(CGSize(width: width, height: table.frame.height))
      }
    }

    private func updateRows(from old: StackedDiffLayout, to new: StackedDiffLayout) {
      let oldIDs = old.rows.map(\.id)
      let newIDs = new.rows.map(\.id)
      guard oldIDs != newIDs else { return }
      let changes = newIDs.difference(from: oldIDs)
      let removed = IndexSet(
        changes.removals.compactMap { change in
          if case .remove(let offset, _, _) = change { return offset }
          return nil
        })
      let inserted = IndexSet(
        changes.insertions.compactMap { change in
          if case .insert(let offset, _, _) = change { return offset }
          return nil
        })
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.insertRows(at: inserted, withAnimation: [])
        table.endUpdates()
      }
    }

    private func perform(_ request: StackedDiffScroll) {
      guard pendingJump == request, model?.content.scroll == request else { return }
      reveal(request.target)
      pendingJump = nil
      model?.actions.scrolled?(request.token)
    }

    private func reveal(_ target: StackedDiffScroll.Target) {
      guard let layout = model?.layout, let id = layout.id(of: target),
        let index = layout.paths[id]?.index
      else { return }
      // Materializing the destination resolves the height of its header and review content.
      table.scrollRowToVisible(index)
      table.layoutSubtreeIfNeeded()
      let row = table.rect(ofRow: index)
      let clip = contentView.bounds
      let targetY: CGFloat = if case .line = target { row.midY - clip.height / 2 } else { row.minY }
      let origin = contentView.constrainBoundsRect(
        CGRect(origin: CGPoint(x: clip.minX, y: targetY), size: clip.size)
      ).origin
      contentView.scroll(to: origin)
      reflectScrolledClipView(contentView)
    }

    @objc private func scheduleReport() {
      guard !reportPending, model?.actions.topFileChanged != nil else { return }
      reportPending = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        reportPending = false
        guard let model, let path = topFile(in: model.layout), reportedPath != path else { return }
        reportedPath = path
        model.actions.topFileChanged?(path)
      }
    }

    private func topFile(in layout: StackedDiffLayout?) -> String? {
      let visible = table.rows(in: documentVisibleRect)
      guard visible.length > 0, let layout, layout.rows.indices.contains(visible.location) else {
        return nil
      }
      return layout.paths[layout.rows[visible.location].id]?.path
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model?.layout.rows.count ?? 0 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let model, model.layout.rows.indices.contains(row) else { return nil }
      let kind = MacStackedCellKind(model.layout.rows[row].row)
      let identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
      let cell = table.makeView(withIdentifier: identifier, owner: nil) ?? kind.makeView()
      cell.identifier = identifier
      configure(cell, at: row)
      return cell
    }

    private func configure(_ cell: NSView, at index: Int) {
      guard let model, model.layout.rows.indices.contains(index) else { return }
      let entry = model.layout.rows[index]
      if let code = cell as? MacStackedCodeCell {
        code.show(entry.row, model: model, environment: environment)
        if let width = code.sourceWidth, extent.includeVisible(width) {
          DispatchQueue.main.async { [weak self] in self?.sizeColumn() }
        }
      } else if let context = cell as? MacStackedContextCell {
        context.show(entry.row, model: model, environment: environment)
      } else if let hosted = cell as? MacStackedReviewCell {
        hosted.show(entry, model: model, environment: environment)
      }
    }
  }

  private final class StackedPatchTable: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let control = responder as? NSControl, control.isDescendant(of: self) { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }
#endif
