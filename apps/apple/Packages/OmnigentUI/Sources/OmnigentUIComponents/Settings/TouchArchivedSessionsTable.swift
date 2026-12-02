#if os(iOS)
  import OmnigentPlatform
  import SwiftUI
  import UIKit

  struct TouchArchivedSessionsTable<Header: View>: UIViewControllerRepresentable {
    let groups: [ArchivedGroup]
    let selection: Set<String>
    let protectedIDs: Set<String>
    let select: @MainActor (String) -> Void
    let restore: (@MainActor (SessionSummary) -> Void)?
    let remove: (@MainActor (String) -> Void)?
    let loadMore: (@MainActor () -> Void)?
    let header: Header

    func makeUIViewController(context: Context) -> TouchArchiveController<Header> {
      TouchArchiveController(style: .insetGrouped)
    }

    func updateUIViewController(_ controller: TouchArchiveController<Header>, context: Context) {
      controller.apply(self, environment: context.environment)
    }
  }

  final class TouchArchiveController<Header: View>: UITableViewController {
    private var model: TouchArchivedSessionsTable<Header>?
    private var environment = EnvironmentValues()
    private var reveal: SettingsReveal?
    private var positions: [String: IndexPath] = [:]

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.accessibilityIdentifier = "archived-sessions-list"
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 70
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "archive-header")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "archive-page")
      tableView.register(TouchArchivedSessionCell.self, forCellReuseIdentifier: "archived-session")
    }

    func apply(_ next: TouchArchivedSessionsTable<Header>, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let previous = model
      let changed =
        previous?.groups != next.groups || (previous?.loadMore == nil) != (next.loadMore == nil)
      if changed { indexRows(next.groups) }
      let anchor = changed ? visibleAnchor() : nil
      model = next
      self.environment = environment
      if changed {
        UIView.performWithoutAnimation {
          tableView.reloadData()
          if let (path, offset) = anchor {
            tableView.scrollToRow(at: path, at: .top, animated: false)
            tableView.layoutIfNeeded()
            tableView.contentOffset.y = tableView.rectForRow(at: path).minY - offset
          }
        }
      } else {
        for cell in tableView.visibleCells {
          if let path = tableView.indexPath(for: cell) { configure(cell, at: path) }
        }
      }
      let request = environment.settingsRevealRequest?.wrappedValue
      if request != reveal, request?.anchor == "settings.archived.retention" {
        tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
      }
      reveal = request
    }

    private func indexRows(_ groups: [ArchivedGroup]) {
      positions.removeAll(keepingCapacity: true)
      for (section, group) in groups.enumerated() {
        for (row, session) in group.sessions.enumerated() {
          positions[session.id] = IndexPath(row: row, section: section + 1)
        }
      }
    }

    private func visibleAnchor() -> (IndexPath, CGFloat)? {
      guard tableView.contentOffset.y > 0 else { return nil }
      for oldPath in (tableView.indexPathsForVisibleRows ?? []).sorted() {
        if let id = session(at: oldPath)?.id, let newPath = positions[id] {
          return (newPath, tableView.rectForRow(at: oldPath).minY - tableView.contentOffset.y)
        }
      }
      return nil
    }

    private func session(at path: IndexPath) -> SessionSummary? {
      guard let groups = model?.groups, groups.indices.contains(path.section - 1),
        groups[path.section - 1].sessions.indices.contains(path.row)
      else { return nil }
      return groups[path.section - 1].sessions[path.row]
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
      guard let model else { return 0 }
      return 1 + model.groups.count + (model.loadMore == nil ? 0 : 1)
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      guard let groups = model?.groups, groups.indices.contains(section - 1) else { return 1 }
      return groups[section - 1].sessions.count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      guard let groups = model?.groups, groups.indices.contains(section - 1) else { return nil }
      return groups[section - 1].label
    }
    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let reuseID: String
      if path.section == 0 {
        reuseID = "archive-header"
      } else if session(at: path) != nil {
        reuseID = "archived-session"
      } else {
        reuseID = "archive-page"
      }
      let cell = tableView.dequeueReusableCell(withIdentifier: reuseID, for: path)
      configure(cell, at: path)
      return cell
    }

    private func configure(_ cell: UITableViewCell, at path: IndexPath) {
      guard let model else { return }
      if let native = cell as? TouchArchivedSessionCell, let session = session(at: path) {
        let id = session.id
        let canDelete = model.remove != nil && !model.protectedIDs.contains(id)
        native.show(
          session, selected: model.selection.contains(session.id), enabled: environment.isEnabled,
          actions: .init(
            select: { [weak self] in
              guard let self, current(id) != nil else { return }
              self.model?.select(id)
            },
            unarchive: model.restore == nil ? nil : { [weak self] in _ = self?.restore(id) },
            delete: canDelete ? { [weak self] in _ = self?.remove(id) } : nil))
      } else if path.section == 0 {
        let env = environment
        cell.selectionStyle = .none
        cell.contentConfiguration = UIHostingConfiguration { model.header.environment(\.self, env) }
      } else {
        cell.selectionStyle = .default
        var content = cell.defaultContentConfiguration()
        content.text = "Load More"
        content.textProperties.color = .tintColor
        cell.contentConfiguration = content
        cell.accessibilityTraits = .button
      }
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt path: IndexPath) -> IndexPath?
    {
      guard let model, environment.isEnabled, model.loadMore != nil,
        path.section == model.groups.count + 1
      else { return nil }
      return path
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: true)
      guard environment.isEnabled, let model, path.section == model.groups.count + 1 else { return }
      model.loadMore?()
    }

    private func current(_ id: String) -> SessionSummary? {
      guard environment.isEnabled, let path = positions[id] else { return nil }
      return session(at: path)
    }

    private func restore(_ id: String) -> Bool {
      guard let session = current(id), let restore = model?.restore else { return false }
      restore(session)
      return true
    }

    private func remove(_ id: String) -> Bool {
      guard current(id) != nil, let model, !model.protectedIDs.contains(id),
        let remove = model.remove
      else { return false }
      remove(id)
      return true
    }

    private struct MenuAction {
      let title: String
      let symbol: String
      let destructive: Bool
      let run: () -> Bool
    }
    private func actions(at path: IndexPath) -> [MenuAction] {
      guard environment.isEnabled, let model, let id = session(at: path)?.id else { return [] }
      var result: [MenuAction] = []
      if model.remove != nil && !model.protectedIDs.contains(id) {
        result.append(
          MenuAction(title: "Delete…", symbol: "trash", destructive: true) { [weak self] in
            self?.remove(id) ?? false
          })
      }
      if model.restore != nil {
        let restore = MenuAction(
          title: "Unarchive", symbol: "tray.and.arrow.up", destructive: false
        ) { [weak self] in self?.restore(id) ?? false }
        result.append(restore)
      }
      return result
    }

    override func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath
    ) -> UISwipeActionsConfiguration? {
      let actions = actions(at: path).map { item in
        let action = UIContextualAction(
          style: item.destructive ? .destructive : .normal, title: item.title
        ) { _, _, finish in finish(item.run()) }
        action.image = UIImage(systemName: item.symbol)
        return action
      }
      return actions.isEmpty ? nil : UISwipeActionsConfiguration(actions: actions)
    }
    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      let actions = actions(at: path)
      guard !actions.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        UIMenu(
          children: actions.map { item in
            UIAction(
              title: item.title, image: UIImage(systemName: item.symbol),
              attributes: item.destructive ? .destructive : []
            ) { _ in _ = item.run() }
          })
      }
    }
  }
#endif
