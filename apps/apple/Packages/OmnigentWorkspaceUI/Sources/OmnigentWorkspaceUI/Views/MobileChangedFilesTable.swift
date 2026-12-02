#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileChangedFilesTable: UIViewControllerRepresentable {
    let files: [ChangedFile]
    let selection: String?
    let select: (String) -> Void
    let move: (Int) -> Void
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions

    func makeUIViewController(context: Context) -> MobileChangedFilesController {
      MobileChangedFilesController(style: .plain)
    }

    func updateUIViewController(_ controller: MobileChangedFilesController, context: Context) {
      let direction: UISemanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if controller.view.semanticContentAttribute != direction {
        controller.view.semanticContentAttribute = direction
      }
      controller.update(self, minimumHeight: context.environment.defaultMinListRowHeight)
    }
  }

  final class MobileChangedFilesController: MobileWorkspaceTableController {
    private var page: MobileChangedFilesTable?
    private var files: [ChangedFile] { page?.files ?? [] }
    private var minimumHeight: CGFloat = 44
    private var nestedRowHeight: CGFloat = 60

    override func viewDidLoad() {
      super.viewDidLoad()
      clearsSelectionOnViewWillAppear = false
      tableView.estimatedRowHeight = 0
      tableView.sectionHeaderHeight = 0
      tableView.sectionFooterHeight = 0
      tableView.accessibilityLabel = String(localized: "Changed files")
      tableView.accessibilityIdentifier = "workspace.changes.list"
      tableView.register(MobileChangedFileCell.self, forCellReuseIdentifier: "file")
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateHeight))
      updateHeight()
    }

    @objc private func updateHeight() {
      let nameHeight = UIFont.preferredFont(
        forTextStyle: .caption1, compatibleWith: traitCollection
      ).lineHeight
      let smallHeight = UIFontMetrics(forTextStyle: .caption2)
        .scaledFont(for: .systemFont(ofSize: 10), compatibleWith: traitCollection).lineHeight
      let badgeHeight = max(16, ceil(smallHeight) + 3)
      let scale = max(1, traitCollection.displayScale)
      func rowHeight(_ textHeight: CGFloat) -> CGFloat {
        // Match the plain list's vertical insets plus the row's own padding.
        max(minimumHeight, ceil((max(badgeHeight, textHeight) + 34) * scale) / scale)
      }
      tableView.rowHeight = rowHeight(nameHeight)
      nestedRowHeight = rowHeight(nameHeight + smallHeight)
    }

    func update(_ next: MobileChangedFilesTable, minimumHeight: CGFloat) {
      loadViewIfNeeded()
      let old = files
      let moved = page?.selection != next.selection
      let changed = old != next.files
      let visible = changed ? tableView.indexPathsForVisibleRows ?? [] : []
      let anchor = visible.first.flatMap { index in
        old.indices.contains(index.row)
          ? (old[index.row].path, tableView.rectForRow(at: index).minY - tableView.contentOffset.y)
          : nil
      }
      page = next
      if self.minimumHeight != minimumHeight {
        self.minimumHeight = minimumHeight
        updateHeight()
      }
      if changed {
        let heightsChanged =
          old.count == next.files.count
          && !zip(old, next.files).allSatisfy {
            $0.path == $1.path || $0.path.contains("/") == $1.path.contains("/")
          }
        if old.count != next.files.count {
          tableView.reloadData()
        } else {
          if heightsChanged {
            UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
          }
          for index in visible where old[index.row] != next.files[index.row] {
            (tableView.cellForRow(at: index) as? MobileChangedFileCell)?.show(next.files[index.row])
          }
        }
        if !moved, let (path, offset) = anchor, let first = visible.first,
          heightsChanged || !next.files.indices.contains(first.row)
            || next.files[first.row].path != path,
          let row = next.files.firstIndex(where: { $0.path == path })
        {
          restoreViewport(row: row, offset: offset)
        }
      }
      if moved || changed { syncSelection(next.selection, reveal: moved) }
    }

    private func syncSelection(_ path: String?, reveal: Bool) {
      if let path, let row = files.firstIndex(where: { $0.path == path }) {
        let index = IndexPath(row: row, section: 0)
        if tableView.indexPathForSelectedRow != index {
          tableView.selectRow(at: index, animated: false, scrollPosition: .none)
        }
        if reveal { revealSelection(at: index) }
      } else if let selected = tableView.indexPathForSelectedRow {
        tableView.deselectRow(at: selected, animated: false)
      }
    }

    private func restoreViewport(row: Int, offset: CGFloat) {
      tableView.layoutIfNeeded()
      let proposedOffset =
        tableView.rectForRow(at: IndexPath(row: row, section: 0)).minY - offset
      let low = -tableView.adjustedContentInset.top
      let high = max(
        low,
        tableView.contentSize.height - tableView.bounds.height
          + tableView.adjustedContentInset.bottom)
      tableView.setContentOffset(
        CGPoint(x: 0, y: min(high, max(low, proposedOffset))), animated: false)
    }

    override func tableView(_ tableView: UITableView, heightForRowAt index: IndexPath) -> CGFloat {
      files[index.row].path.contains("/") ? nestedRowHeight : tableView.rowHeight
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      files.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt index: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "file", for: index)
      if let cell = cell as? MobileChangedFileCell {
        cell.show(files[index.row])
        cell.menu = { [weak self] file in self?.menu(for: file) }
        cell.press = { [weak self, weak cell] in
          guard let self, let cell, let index = self.tableView.indexPath(for: cell) else {
            return false
          }
          select(index)
          return true
        }
      }
      return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt index: IndexPath) {
      select(index)
    }

    override func tableView(_ tableView: UITableView, canFocusRowAt index: IndexPath) -> Bool {
      files.indices.contains(index.row)
    }

    override func indexPathForPreferredFocusedView(in tableView: UITableView) -> IndexPath? {
      guard let visible = tableView.indexPathsForVisibleRows else { return nil }
      if let selected = tableView.indexPathForSelectedRow, visible.contains(selected) {
        return selected
      }
      return visible.first
    }

    private func select(_ index: IndexPath) {
      guard files.indices.contains(index.row) else { return }
      becomeFirstResponder()
      tableView.selectRow(at: index, animated: false, scrollPosition: .none)
      page?.select(files[index.row].path)
    }

    private func menu(for file: ChangedFile) -> PathMenu? {
      guard let page else { return nil }
      return PathMenu(file: file, source: page.source, actions: page.actions)
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt index: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      menu(for: files[index.row])?.mobileConfiguration
    }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand] {
      [
        (UIKeyCommand.inputUpArrow, #selector(previousFile)),
        (UIKeyCommand.inputDownArrow, #selector(nextFile)),
      ].map { input, action in
        let key = UIKeyCommand(input: input, modifierFlags: [], action: action)
        key.wantsPriorityOverSystemBehavior = true
        return key
      }
    }

    @objc private func previousFile() { page?.move(-1) }
    @objc private func nextFile() { page?.move(1) }
  }
#endif
