#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileFileTreeTable: UIViewControllerRepresentable {
    let model: FileTreeModel
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions
    let openFile: ((WorkspaceEntry) -> Void)?

    func makeUIViewController(context: Context) -> MobileFileTreeController {
      MobileFileTreeController(style: .plain)
    }

    func updateUIViewController(_ controller: MobileFileTreeController, context: Context) {
      let direction: UISemanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if controller.view.semanticContentAttribute != direction {
        controller.view.semanticContentAttribute = direction
      }
      controller.update(self)
    }
  }

  final class MobileFileTreeController: UITableViewController {
    private var tree: MobileFileTreeTable?
    private var rows: [FileTreeModel.Row] = []
    private var selection: String?

    override func loadView() {
      let list = MobileFileTreeList(frame: .zero, style: .plain)
      list.command = { [weak self] key in self?.navigate(key) }
      tableView = list
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.delegate = self
      tableView.dataSource = self
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.estimatedRowHeight = 0
      tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
      tableView.accessibilityLabel = String(localized: "Files")
      tableView.accessibilityIdentifier = "workspace.tree"
      tableView.register(MobileFileTreeCell.self, forCellReuseIdentifier: "entry")
      tableView.register(MobileFileTreeStatusCell.self, forCellReuseIdentifier: "status")
      updateHeight()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateHeight))
    }

    @objc private func updateHeight() {
      tableView.rowHeight = ceil(
        UIFontMetrics(forTextStyle: .caption1).scaledValue(
          for: 22, compatibleWith: traitCollection))
    }

    func update(_ next: MobileFileTreeTable) {
      loadViewIfNeeded()
      tree = next
      let newRows = next.model.rows
      if rows != newRows { replaceRows(newRows) }
      let path = next.model.selection
      let moved = path != selection
      selection = path
      if let selected = tableView.indexPathForSelectedRow, rows.indices.contains(selected.row),
        rows[selected.row].entry?.path == path
      {
        return
      }
      if let path, let index = rows.firstIndex(where: { $0.entry?.path == path }) {
        let target = IndexPath(row: index, section: 0)
        tableView.selectRow(at: target, animated: false, scrollPosition: .none)
        if moved && !(tableView.indexPathsForVisibleRows?.contains(target) ?? false) {
          tableView.scrollToRow(at: target, at: .none, animated: false)
        }
      } else if let old = tableView.indexPathForSelectedRow {
        tableView.deselectRow(at: old, animated: false)
      }
    }

    private func replaceRows(_ next: [FileTreeModel.Row]) {
      let previous = rows
      let visible = tableView.indexPathsForVisibleRows ?? []
      let anchor = visible.first.flatMap { path in
        previous.indices.contains(path.row)
          ? (previous[path.row].id, tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
          : nil
      }
      rows = next
      if previous.count != next.count {
        tableView.reloadData()
        if let (id, offset) = anchor, let index = next.firstIndex(where: { $0.id == id }),
          index != visible.first?.row
        {
          tableView.layoutIfNeeded()
          let origin = tableView.rectForRow(at: IndexPath(row: index, section: 0)).minY - offset
          let lower = -tableView.adjustedContentInset.top
          let upper = max(
            lower,
            tableView.contentSize.height - tableView.bounds.height
              + tableView.adjustedContentInset.bottom)
          tableView.contentOffset.y = min(upper, max(lower, origin))
        }
        return
      }
      var replaced: [IndexPath] = []
      for path in visible where previous[path.row] != next[path.row] {
        if let cell = tableView.cellForRow(at: path), configure(cell, row: next[path.row]) {
          continue
        }
        replaced.append(path)
      }
      if !replaced.isEmpty { tableView.reloadRows(at: replaced, with: .none) }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let row = rows[path.row]
      let cell = tableView.dequeueReusableCell(
        withIdentifier: row.entry == nil ? "status" : "entry", for: path)
      _ = configure(cell, row: row)
      return cell
    }

    private func configure(_ cell: UITableViewCell, row: FileTreeModel.Row) -> Bool {
      if let entry = row.entry, let cell = cell as? MobileFileTreeCell {
        cell.show(row, entry: entry)
        cell.press = { [weak self] in self?.activate(row) ?? false }
        cell.disclose = { [weak self] in
          guard let model = self?.tree?.model else { return }
          Task { await model.toggle(entry.path) }
        }
        cell.pathActions = { [weak self] in
          self?.menu(for: entry)?.mobileAccessibilityActions ?? []
        }
        return true
      }
      if let status = FileTreeStatus(row.content), let cell = cell as? MobileFileTreeStatusCell {
        cell.show(status, depth: row.depth)
        cell.press = { [weak self] in self?.activate(row) ?? false }
        return true
      }
      return false
    }

    private func activate(_ row: FileTreeModel.Row) -> Bool {
      guard let tree else { return false }
      if let entry = row.entry {
        tree.model.selection = entry.path
        tableView.becomeFirstResponder()
        Task { await tree.model.activate(entry, openFile: tree.openFile) }
      } else if let action = FileTreeStatus(row.content)?.action {
        Task { await action.perform(in: row.directory, model: tree.model) }
      } else {
        return false
      }
      return true
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt path: IndexPath) -> IndexPath?
    {
      let row = rows[path.row]
      if row.entry != nil { return path }
      _ = activate(row)
      return nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      _ = activate(rows[path.row])
    }

    private func navigate(_ key: String) {
      guard let tree else { return }
      switch key {
      case UIKeyCommand.inputUpArrow: tree.model.moveSelection(by: -1)
      case UIKeyCommand.inputDownArrow: tree.model.moveSelection(by: 1)
      case UIKeyCommand.inputLeftArrow: tree.model.stepOut()
      case UIKeyCommand.inputRightArrow: Task { await tree.model.stepIn() }
      case "\r": Task { await tree.model.activateSelection(openFile: tree.openFile) }
      default: break
      }
    }

    private func menu(for entry: WorkspaceEntry) -> PathMenu? {
      guard let tree else { return nil }
      let root = PathMenu.Command(
        title: String(localized: "Show Folder as Tree Root"), symbol: "folder"
      ) {
        Task { await tree.model.showFolder(entry.path) }
      }
      return PathMenu(
        path: entry.path, source: tree.source, actions: tree.actions,
        isFile: !entry.kind.isDirectory, leadingCommands: entry.kind.isDirectory ? [root] : [])
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      rows[path.row].entry.flatMap(menu(for:))?.mobileConfiguration
    }
  }

  private final class MobileFileTreeList: UITableView {
    var command: ((String) -> Void)?
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand.inputDownArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputLeftArrow,
        UIKeyCommand.inputRightArrow, "\r",
      ].map { input in
        let key = UIKeyCommand(input: input, modifierFlags: [], action: #selector(navigate(_:)))
        key.wantsPriorityOverSystemBehavior = true
        return key
      } + (super.keyCommands ?? [])
    }

    @objc private func navigate(_ sender: UIKeyCommand) {
      if let input = sender.input { command?(input) }
    }
  }
#endif
