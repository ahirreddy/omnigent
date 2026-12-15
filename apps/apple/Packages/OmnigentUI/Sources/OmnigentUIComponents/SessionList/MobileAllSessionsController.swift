#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileAllSessionsController: MobileSessionTableController {
    private typealias Group = MobileAllSessions.Group
    private typealias Row = MobileAllSessions.Row
    private typealias Cell = MobileSidebarHomeController.Cell
    private var list: MobileAllSessions?
    private var environment = NativeViewContext()
    private lazy var source = UITableViewDiffableDataSource<Group, Row>(
      tableView: tableView
    ) { [weak self] table, path, key in
      let cell = table.dequeueReusableCell(withIdentifier: key.reuseID, for: path)
      self?.configure(cell, key: key)
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      registerProjectCells()
      tableView.register(Cell.self, forCellReuseIdentifier: "navigation")
      tableView.register(MobileSidebarHeadingCell.self, forCellReuseIdentifier: "heading")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "no-projects")
      tableView.register(MobileSidebarPagingCell.self, forCellReuseIdentifier: "paging")
      tableView.register(MobileSidebarEmptyCell.self, forCellReuseIdentifier: "empty")
      tableView.accessibilityIdentifier = "sidebar"
    }

    func show(_ model: MobileAllSessions, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      let changed = list?.blocks != model.blocks
      self.environment = environment
      list = model
      if changed {
        var snapshot = NSDiffableDataSourceSnapshot<Group, Row>()
        for block in model.blocks {
          snapshot.appendSections([block.group])
          snapshot.appendItems(block.rows, toSection: block.group)
        }
        source.apply(snapshot, animatingDifferences: false)
      }
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      guard let key = source.itemIdentifier(for: path) else { return }
      configure(cell, key: key)
    }

    private func configure(_ cell: UITableViewCell, key: Row) {
      didConfigure(cell)
      guard let list else { return }
      let sidebar = list.sidebar
      cell.selectionStyle = .none
      switch key {
      case .gridsHeading:
        (cell as? MobileSidebarHeadingCell)?.showGrids(sidebar: sidebar, environment: environment)
      case .heading(let title):
        guard let section = list.headings[title] else { return }
        (cell as? MobileSidebarHeadingCell)?.show(
          section, sidebar: sidebar, environment: environment)
      case .project(let project):
        list.projects?.configure(cell, key: project, environment: environment)
      case .navigation(let route):
        configureRoute(route, in: cell, list: list)
      case .session:
        configureSession(key, in: cell, list: list)
      case .paging:
        (cell as? MobileSidebarPagingCell)?.show(list.paging, environment: environment)
      case .empty:
        (cell as? MobileSidebarEmptyCell)?.show(
          list.empty, setQuickFilter: sidebar.actions.setQuickFilter, environment: environment)
      case .noProjects:
        cell.backgroundColor = .clear
        cell.showProjectNote(title: String(localized: "No projects"))
      }
      configureAction(cell, key: key)
    }

    private func configureAction(_ cell: UITableViewCell, key: Row) {
      (cell as? Cell)?.open = { [weak self, weak cell] in
        guard let self, let cell, let path = tableView.indexPath(for: cell),
          source.itemIdentifier(for: path) == key
        else { return false }
        return open(cell, key: key)
      }
    }

    private func configureSession(_ key: Row, in cell: UITableViewCell, list: MobileAllSessions) {
      let sidebar = list.sidebar
      guard let (summary, place) = list.session(key), let cell = cell as? MobileRecentSessionCell
      else { return }
      cell.begin(.session(summary.id))
      cell.show(sidebar.tableSession(summary, place: place), environment: environment)
      cell.markSelected(sidebar.rowIsSelected(summary), environment: environment)
    }

    private func configureRoute(_ route: String, in cell: UITableViewCell, list: MobileAllSessions)
    {
      let sidebar = list.sidebar
      guard let item = list.routes[route], let cell = cell as? Cell else { return }
      cell.begin(.navigation(route))
      item.configure(cell, in: sidebar, environment: environment)
      cell.markSelected(
        item.isSelected(in: sidebar.state, selection: sidebar.selection), environment: environment
      )
    }

    @discardableResult
    private func open(_ cell: UITableViewCell, key: Row) -> Bool {
      guard let list, environment.isEnabled else { return false }
      switch key {
      case .navigation(let route): return list.routes[route]?.open(in: list.sidebar) ?? false
      case .project(let project):
        return list.projects?.open(cell, key: project, environment: environment) ?? false
      case .gridsHeading: list.sidebar.expansion(of: "Grids").wrappedValue.toggle()
      case .heading(let title): list.sidebar.expansion(of: title).wrappedValue.toggle()
      case .session:
        guard let (session, _) = list.session(key) else { return false }
        list.sidebar.select(list.sidebar.state.destination(of: session))
      case .noProjects, .empty, .paging: return false
      }
      return true
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path)
      else { return }
      open(cell, key: key)
    }

    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) {
      super.tableView(tableView, willDisplay: cell, forRowAt: indexPath)
      (cell as? MobileSidebarPagingCell)?.willDisplay()
    }

    override func tableView(
      _ tableView: UITableView, didEndDisplaying cell: UITableViewCell,
      forRowAt indexPath: IndexPath
    ) {
      (cell as? MobileSidebarPagingCell)?.didEndDisplaying()
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let list, environment.isEnabled else { return nil }
      if case .navigation(let route) = source.itemIdentifier(for: path) {
        return list.routes[route]?.menuConfiguration(in: list.sidebar)
      }
      let cell = tableView.cellForRow(at: path)
      return (cell as? MobileProjectHeaderCell)?.menuConfiguration()
        ?? (cell as? MobileRecentSessionCell)?.menuConfiguration()
    }
  }
#endif
