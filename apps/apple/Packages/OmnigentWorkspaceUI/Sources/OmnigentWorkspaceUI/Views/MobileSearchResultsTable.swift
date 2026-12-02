#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileSearchResultsTable: UIViewControllerRepresentable {
    let result: ContentSearchResult
    let model: ContentSearchModel
    let selection: String?
    let bodyFont: UIFont
    let gutterFont: UIFont
    let pathMenu: (String) -> PathMenu
    let open: (ContentMatch) -> Void

    func makeUIViewController(context: Context) -> MobileSearchController {
      MobileSearchController(style: .plain)
    }

    func updateUIViewController(_ controller: MobileSearchController, context: Context) {
      let direction: UISemanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if controller.view.semanticContentAttribute != direction {
        controller.view.semanticContentAttribute = direction
      }
      controller.update(self, scheme: context.environment.colorScheme)
    }
  }

  final class MobileSearchController: UITableViewController {
    private var page: MobileSearchResultsTable?
    private var scheme: ColorScheme = .light
    private var viewportHeight: CGFloat = 0
    private var pendingReveal = false
    private var locations: [String: IndexPath] = [:]
    private var files: [ContentSearchFile] { page?.result.files ?? [] }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileSearchMatchCell.self, forCellReuseIdentifier: "match")
      tableView.register(MobileSearchFileHeader.self, forHeaderFooterViewReuseIdentifier: "file")
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.sectionHeaderTopPadding = 0
      tableView.sectionHeaderHeight = 24
      tableView.estimatedSectionHeaderHeight = 0
      tableView.sectionFooterHeight = 0
      tableView.estimatedSectionFooterHeight = 0
      tableView.estimatedRowHeight = 0
      tableView.accessibilityLabel = "Search results"
      tableView.accessibilityIdentifier = "workspace.search.results"
      clearsSelectionOnViewWillAppear = false
    }

    func update(_ next: MobileSearchResultsTable, scheme: ColorScheme) {
      loadViewIfNeeded()
      let was = page
      let changed = was?.result.files != next.result.files
      let resized = was?.bodyFont != next.bodyFont || was?.gutterFont != next.gutterFont
      let reshaped =
        changed
        && (was?.result.files.count != next.result.files.count
          || zip(files, next.result.files).contains { $0.matches.count != $1.matches.count })
      let anchor = reshaped || resized ? scrollAnchor() : nil
      let restyle = self.scheme != scheme || resized
      self.scheme = scheme
      page = next
      if changed {
        locations.removeAll(keepingCapacity: true)
        for (section, file) in files.enumerated() {
          for (row, match) in file.matches.enumerated() where locations[match.id] == nil {
            locations[match.id] = IndexPath(row: row, section: section)
          }
        }
      }
      if resized {
        tableView.rowHeight = ceil(max(next.bodyFont.lineHeight, next.gutterFont.lineHeight)) + 6
      }
      if reshaped || resized {
        tableView.reloadData()
        if was?.selection == next.selection, let (id, delta) = anchor, let index = locations[id] {
          tableView.layoutIfNeeded()
          tableView.setContentOffset(
            CGPoint(x: 0, y: tableView.rectForRow(at: index).minY + delta), animated: false)
        }
      } else if changed || restyle {
        refreshVisible()
      }
      select(next.selection, reveal: was?.selection != next.selection)
    }

    private func refreshVisible() {
      let visible = tableView.indexPathsForVisibleRows ?? []
      for section in Set(visible.map(\.section)) {
        (tableView.headerView(forSection: section) as? MobileSearchFileHeader)?.show(
          files[section])
      }
      for index in visible {
        if let cell = tableView.cellForRow(at: index) as? MobileSearchMatchCell {
          show(cell, at: index)
        }
      }
    }

    private func scrollAnchor() -> (String, CGFloat)? {
      guard let index = tableView.indexPathsForVisibleRows?.first, let match = match(at: index)
      else { return nil }
      return (match.id, tableView.contentOffset.y - tableView.rectForRow(at: index).minY)
    }

    private func select(_ selection: String?, reveal: Bool) {
      if let id = selection, let index = locations[id] {
        if tableView.indexPathForSelectedRow != index {
          tableView.selectRow(at: index, animated: false, scrollPosition: .none)
        }
        if reveal {
          if viewportHeight > 0 {
            scrollIntoView(index)
          } else {
            pendingReveal = true
            view.setNeedsLayout()
          }
        }
      } else if let old = tableView.indexPathForSelectedRow {
        tableView.deselectRow(at: old, animated: false)
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let previousHeight = viewportHeight
      viewportHeight = viewport.height
      guard viewport.height > 0, let index = tableView.indexPathForSelectedRow else { return }
      // A newly presented keyboard can shrink the table after selection was already revealed.
      let row = tableView.rectForRow(at: index)
      let wasVisible = row.minY < viewport.minY + previousHeight && row.maxY > viewport.minY
      if pendingReveal || (viewport.height < previousHeight && wasVisible) {
        pendingReveal = false
        scrollIntoView(index)
      }
    }

    private func scrollIntoView(_ index: IndexPath) {
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let row = tableView.rectForRow(at: index)
      if row.minY < viewport.minY + tableView.sectionHeaderHeight {
        tableView.scrollToRow(at: index, at: .top, animated: false)
      } else if row.maxY > viewport.maxY {
        tableView.scrollToRow(at: index, at: .bottom, animated: false)
      }
    }

    private func match(at index: IndexPath) -> ContentMatch? {
      guard files.indices.contains(index.section),
        files[index.section].matches.indices.contains(index.row)
      else { return nil }
      return files[index.section].matches[index.row]
    }
    private func activate(_ index: IndexPath) {
      guard let match = match(at: index) else { return }
      becomeFirstResponder()
      page?.open(match)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { files.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      files[section].matches.count
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int)
      -> UIView?
    {
      guard
        let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "file")
          as? MobileSearchFileHeader
      else { return nil }
      header.show(files[section])
      header.pathMenu = { [weak self] path in self?.page?.pathMenu(path) }
      return header
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "match", for: indexPath)
      if let cell = cell as? MobileSearchMatchCell { show(cell, at: indexPath) }
      return cell
    }
    private func show(_ cell: MobileSearchMatchCell, at index: IndexPath) {
      guard let page, let match = match(at: index) else { return }
      cell.show(match, body: page.bodyFont, gutter: page.gutterFont, scheme: scheme)
      cell.pathMenu = { [weak self] path in self?.page?.pathMenu(path) }
      cell.open = { [weak self, weak cell] in
        guard let self, let cell, let index = tableView.indexPath(for: cell) else { return false }
        activate(index)
        return true
      }
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      activate(indexPath)
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let match = match(at: indexPath) else { return nil }
      return page?.pathMenu(match.path).mobileConfiguration
    }
  }

  extension MobileSearchController {
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand] {
      [
        (UIKeyCommand.inputUpArrow, #selector(previousMatch)),
        (UIKeyCommand.inputDownArrow, #selector(nextMatch)), ("\r", #selector(openMatch)),
      ].map { input, action in
        let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }
    @objc private func previousMatch() { page?.model.moveSelection(by: -1) }
    @objc private func nextMatch() { page?.model.moveSelection(by: 1) }
    @objc private func openMatch() {
      guard let id = page?.model.selection, let index = locations[id] else { return }
      activate(index)
    }
  }
#endif
