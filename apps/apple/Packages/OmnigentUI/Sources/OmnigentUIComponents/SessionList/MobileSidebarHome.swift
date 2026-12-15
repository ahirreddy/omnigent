import OmnigentPlatform

#if os(iOS)
  import UIKit

  /// Home navigation on the folding phone. Projects and All Sessions keep their own directories.
  struct MobileSidebarHome: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileSidebarHomeController
    let sidebar: SidebarView
    @NativeValue var section: PhoneSidebarSection

    func makeControl(context: Context) -> MobileSidebarHomeController {
      MobileSidebarHomeController(style: .plain)
    }

    func refresh(_ controller: MobileSidebarHomeController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }

  class MobileSessionTableController: UITableViewController {
    // UIKit may prepare a cell before it appears, then keep it through a model update.
    private var currentCells: Set<ObjectIdentifier> = []

    func beginCellUpdates() {
      currentCells.removeAll(keepingCapacity: true)
    }

    func didConfigure(_ cell: UITableViewCell) {
      currentCells.insert(ObjectIdentifier(cell))
    }

    func refreshVisibleCells() {
      for cell in tableView.visibleCells where !currentCells.contains(ObjectIdentifier(cell)) {
        if let path = tableView.indexPath(for: cell) { refresh(cell, at: path) }
      }
    }

    func refresh(_ cell: UITableViewCell, at path: IndexPath) {}

    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) {
      if !currentCells.contains(ObjectIdentifier(cell)) { refresh(cell, at: indexPath) }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileRecentSessionCell.self, forCellReuseIdentifier: "sidebar-recent")
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.keyboardDismissMode = .interactive
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 48
      tableView.sectionHeaderTopPadding = 0
      tableView.selectionFollowsFocus = false
    }

    override func tableView(
      _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
      (tableView.cellForRow(at: indexPath) as? MobileRecentSessionCell)?.swipeActions(leading: true)
    }

    override func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
      (tableView.cellForRow(at: indexPath) as? MobileRecentSessionCell)?.swipeActions(
        leading: false)
    }
  }

  final class MobileSidebarHomeController: MobileSessionTableController {
    nonisolated enum Group: Hashable, Sendable { case top, recents, tools, grids }
    nonisolated enum Row: Hashable, Sendable {
      case projects, allSessions
      case session(String)
      case navigation(String)
    }

    private struct Content {
      let home: MobileSidebarHome
      let environment: NativeViewContext
      let recent: [String: SessionSummary]
    }

    private var content: Content?
    private var home: MobileSidebarHome? { content?.home }

    private var sections: [[Row]] = []
    private var routes: [String: SidebarNavigationItem] = [:]
    private lazy var source = UITableViewDiffableDataSource<Group, Row>(
      tableView: tableView
    ) { [weak self] table, path, row in
      let reuse = if case .session = row { "sidebar-recent" } else { "sidebar-home-row" }
      let cell = table.dequeueReusableCell(withIdentifier: reuse, for: path)
      if let cell = cell as? Cell { self?.configure(cell, for: row) }
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(Cell.self, forCellReuseIdentifier: "sidebar-home-row")
      tableView.accessibilityIdentifier = "phone-sidebar-home"
    }

    func show(_ home: MobileSidebarHome, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      let state = home.sidebar.state
      let recents = SidebarSections.recents(state)
      let recent = Dictionary(recents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      content = Content(home: home, environment: environment, recent: recent)
      let items = SidebarNavigationItem.rows(
        state, gadgets: home.sidebar.gadgets,
        filters: home.sidebar.actions.setQuickFilter != nil)
      var groups: [Group] = [.top, .recents, .tools]
      var next: [[Row]] = [
        [.navigation("sidebar-new-session"), .projects],
        recents.map { .session($0.id) } + [.allSessions],
        items.filter { $0 != .newSession }.map { .navigation($0.homeKey) },
      ]
      let grids = state.grids.map(SidebarNavigationItem.grid)
      if !grids.isEmpty {
        groups.append(.grids)
        next.append(grids.map { .navigation($0.homeKey) })
      }
      routes = Dictionary(
        (items + grids).map { ($0.homeKey, $0) }, uniquingKeysWith: { first, _ in first })
      var seen: Set<Row> = []
      next = next.map { $0.filter { seen.insert($0).inserted } }
      if sections != next {
        sections = next
        var snapshot = NSDiffableDataSourceSnapshot<Group, Row>()
        snapshot.appendSections(groups)
        for (group, rows) in zip(groups, next) { snapshot.appendItems(rows, toSection: group) }
        source.apply(snapshot, animatingDifferences: false)
      }
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      guard let cell = cell as? Cell, let row = source.itemIdentifier(for: path) else { return }
      configure(cell, for: row)
    }

    private func configure(_ cell: Cell, for row: Row) {
      didConfigure(cell)
      guard let content else { return }
      let sidebar = content.home.sidebar
      cell.begin(row)
      let accessory: UITableViewCell.AccessoryType = row == .projects ? .disclosureIndicator : .none
      cell.accessoryType = accessory
      cell.selectionStyle = .none
      var selected = false
      switch row {
      case .projects:
        cell.nativeLabel(
          title: String(localized: "Projects"), symbol: "folder", id: "phone-sidebar-projects"
        )
      case .allSessions:
        cell.nativeLabel(
          title: String(localized: "View all sessions"), symbol: nil,
          id: "phone-sidebar-all-sessions")
      case .session(let id):
        guard let session = content.recent[id], let recent = cell as? MobileRecentSessionCell
        else { return }
        selected = sidebar.rowIsSelected(session)
        let place = SidebarRowPlace(family: .standalone, target: nil, detail: nil)
        var environment = content.environment
        environment.isPhoneRecentSession = true
        recent.show(sidebar.tableSession(session, place: place), environment: environment)
      case .navigation(let key):
        guard let item = routes[key] else { return }
        selected = item.isSelected(in: sidebar.state, selection: sidebar.selection)
        item.configure(cell, in: sidebar, environment: content.environment)
      }
      cell.open = { [weak self] in self?.open(row) ?? false }
      cell.markSelected(selected, environment: content.environment)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      if let row = source.itemIdentifier(for: indexPath) { _ = open(row) }
    }

    private func open(_ row: Row) -> Bool {
      guard let home, content?.environment.isEnabled == true else { return false }
      switch row {
      case .projects: home.section = .projects
      case .allSessions: home.section = .allSessions
      case .session(let id):
        guard let session = content?.recent[id] else { return false }
        home.sidebar.select(home.sidebar.state.destination(of: session))
      case .navigation(let key):
        guard let item = routes[key] else { return false }
        return item.open(in: home.sidebar)
      }
      return true
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let recent = tableView.cellForRow(at: indexPath) as? MobileRecentSessionCell {
        return recent.menuConfiguration()
      }
      guard case .navigation(let key) = source.itemIdentifier(for: indexPath),
        let home, let item = routes[key]
      else { return nil }
      return item.menuConfiguration(in: home.sidebar)
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int)
      -> UIView?
    {
      let title: String
      switch source.sectionIdentifier(for: section) {
      case .recents: title = String(localized: "Recents")
      case .grids: title = String(localized: "Grids")
      default: return nil
      }
      let header = UITableViewHeaderFooterView(reuseIdentifier: nil)
      var label = UIListContentConfiguration.header()
      label.text = title
      label.textProperties.font = .preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      label.textProperties.color = PhoneSidebarStyle.caption
      label.directionalLayoutMargins.leading = 28
      header.contentConfiguration = label
      header.backgroundConfiguration = .clear()
      header.accessibilityTraits = .header
      return header
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int)
      -> CGFloat
    {
      switch source.sectionIdentifier(for: section) {
      case .recents, .grids: UITableView.automaticDimension
      default: .leastNormalMagnitude
      }
    }
  }

  extension SidebarNavigationItem {
    func configure(
      _ cell: MobileSidebarHomeController.Cell, in sidebar: SidebarView,
      environment: NativeViewContext
    ) {
      let item = self
      if item == .pagesFailure, let failure = sidebar.state.pagesFailure {
        cell.showPagesFailure(failure, retry: sidebar.actions.retryPages)
      } else if let model = SidebarNavigationSource(
        item, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
        gadgets: sidebar.gadgets)
      {
        cell.showNavigation(model, environment: environment)
      }
    }

    func open(in sidebar: SidebarView) -> Bool {
      let item = self
      if item == .pagesFailure {
        guard let retry = sidebar.actions.retryPages else { return false }
        retry()
      } else if let destination = item.destination {
        sidebar.select(destination)
      } else {
        guard
          let toggle = SidebarNavigationSource(
            item, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
            gadgets: sidebar.gadgets)?
            .toggle
        else { return false }
        toggle()
      }
      return true
    }

    func menuConfiguration(in sidebar: SidebarView) -> UIContextMenuConfiguration? {
      let item = self
      if item == .gadgets, let gadgets = sidebar.gadgets {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
          let refresh = UIAction(
            title: SidebarGadgets.refreshTitle,
            image: UIImage(systemName: "arrow.clockwise")
          ) { _ in gadgets.action.refresh() }
          return UIMenu(title: gadgets.snapshot.failure ?? "", children: [refresh])
        }
      }
      guard case .grid(let grid) = item, let remove = grid.deleteAction(in: sidebar.actions)
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        UIMenu(children: [
          UIAction(
            title: SidebarGrid.deleteTitle, image: UIImage(systemName: "trash"),
            attributes: .destructive
          ) { _ in remove() }
        ])
      }
    }

    var homeKey: String {
      labelInfo?.identifier ?? "sidebar-pages-failure"
    }
  }
#endif
