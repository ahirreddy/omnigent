#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSearchResultsTable: NSViewRepresentable {
    let result: ContentSearchResult
    let model: ContentSearchModel
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions
    let onOpen: (ContentMatch) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      let size = proposal.replacingUnspecifiedDimensions()
      guard size.width.isFinite, size.height.isFinite else { return nil }
      return size
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }

    private enum Row {
      case file(Int)
      case match(Int, Int)
    }

    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
      let table = SearchResultsTableView()
      private var files: [ContentSearchFile] = []
      private var rows: [Row] = []
      private var indices: [String: Int] = [:]
      private var browser: MacSearchResultsTable?
      private var environment = EnvironmentValues()
      private var fonts = SearchResultFonts()
      private var updating = false

      lazy var scroll: NSScrollView = {
        table.headerView = nil
        table.style = .plain
        table.floatsGroupRows = true
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("match"))
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clicked)
        table.openSelected = { [weak self] in
          guard let self, let value = match(at: table.selectedRow) else { return }
          open(value)
        }
        table.pathMenu = { [weak self] in self?.menu(at: $0) }
        table.setAccessibilityLabel("Search results")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
      }()

      func update(_ browser: MacSearchResultsTable, environment: EnvironmentValues) {
        updating = true
        defer { updating = false }
        self.browser = browser
        let fonts = SearchResultFonts()
        let styleChanged =
          self.fonts != fonts || self.environment.colorScheme != environment.colorScheme
        self.environment = environment
        self.fonts = fonts
        let selected = match(at: table.selectedRow)?.id
        let origin = scroll.contentView.bounds.origin
        let changed = files != browser.result.files
        let reshaped = changed && replaceFiles(browser.result.files)
        if reshaped {
          table.reloadData()
        } else if changed || styleChanged {
          if styleChanged {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: rows.indices))
          }
          refreshVisibleRows()
        }
        let selection = browser.model.selection
        if let target = selection.flatMap({ indices[$0] }) {
          if table.selectedRow != target {
            table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
          }
          if selected != selection { table.scrollRowToVisible(target) }
        } else if table.selectedRow >= 0 {
          table.deselectAll(nil)
        }
        if reshaped, selected == selection, scroll.contentView.bounds.origin != origin {
          scroll.contentView.scroll(to: origin)
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      }

      private func replaceFiles(_ next: [ContentSearchFile]) -> Bool {
        let reshaped =
          files.count != next.count
          || zip(files, next).contains { $0.matches.count != $1.matches.count }
        files = next
        if reshaped { rows.removeAll(keepingCapacity: true) }
        indices.removeAll(keepingCapacity: true)
        var row = 0
        for (section, file) in files.enumerated() {
          if reshaped { rows.append(.file(section)) }
          row += 1
          for (index, match) in file.matches.enumerated() {
            if indices[match.id] == nil { indices[match.id] = row }
            if reshaped { rows.append(.match(section, index)) }
            row += 1
          }
        }
        return reshaped
      }

      private func refreshVisibleRows() {
        table.enumerateAvailableRowViews { rowView, index in
          guard self.rows.indices.contains(index), let cell = rowView.view(atColumn: 0) else {
            return
          }
          switch self.rows[index] {
          case .file(let section):
            (cell as? MacSearchFileCell)?.show(self.files[section])
          case .match(let section, let line):
            if let cell = cell as? MacSearchMatchCell {
              self.configure(cell, match: self.files[section].matches[line])
            }
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

      func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if rows.indices.contains(row), case .file = rows[row] { return true }
        return false
      }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        match(at: row) != nil
      }

      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if rows.indices.contains(row), case .file = rows[row] { return 24 }
        return fonts.rowHeight
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .file(let section):
          let cell =
            tableView.makeView(withIdentifier: MacSearchFileCell.reuseID, owner: self)
            as? MacSearchFileCell
            ?? MacSearchFileCell()
          cell.identifier = MacSearchFileCell.reuseID
          cell.show(files[section])
          return cell
        case .match(let section, let index):
          let cell =
            tableView.makeView(withIdentifier: MacSearchMatchCell.reuseID, owner: self)
            as? MacSearchMatchCell
            ?? MacSearchMatchCell()
          cell.identifier = MacSearchMatchCell.reuseID
          configure(cell, match: files[section].matches[index])
          return cell
        }
      }

      private func configure(_ cell: MacSearchMatchCell, match: ContentMatch) {
        cell.open = { [weak self] in self?.open($0) }
        cell.show(match, fonts: fonts, scheme: environment.colorScheme)
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        if !updating { browser?.model.selection = match(at: table.selectedRow)?.id }
      }

      @objc private func clicked() {
        if let match = match(at: table.clickedRow) { open(match) }
      }

      private func match(at row: Int) -> ContentMatch? {
        guard rows.indices.contains(row), case .match(let section, let index) = rows[row] else {
          return nil
        }
        return files[section].matches[index]
      }

      private func open(_ match: ContentMatch) {
        browser?.model.selection = match.id
        browser?.onOpen(match)
      }

      private func menu(at row: Int) -> NSMenu? {
        guard let browser, rows.indices.contains(row) else { return nil }
        let path: String
        switch rows[row] {
        case .file(let section): path = files[section].path
        case .match(let section, let index): path = files[section].matches[index].path
        }
        return NSHostingMenu(
          rootView: PathMenu(path: path, source: browser.source, actions: browser.actions)
            .environment(\.self, environment))
      }
    }
  }

  final class SearchResultsTableView: WorkspacePathTableView {
    var openSelected: (() -> Void)?

    override func keyDown(with event: NSEvent) {
      if [36, 76].contains(event.keyCode),
        event.modifierFlags.isDisjoint(with: [.command, .control, .shift, .option])
      {
        openSelected?()
      } else {
        super.keyDown(with: event)
      }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      // A floating group header can cover a match at the same document point.
      if let hit = hitTest(convert(event.locationInWindow, from: nil)), row(for: hit) >= 0 {
        return pathMenu?(row(for: hit))
      }
      return super.menu(for: event)
    }
  }
#endif
