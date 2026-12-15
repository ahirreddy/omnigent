#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileProjectDirectory: NativeControlConfiguration {
    nonisolated struct Key: Hashable, Sendable {
      let project: String
      let entry: ProjectFolderEntry.ID
    }

    enum Item {
      case header(() -> SidebarProjectSource)
      case session(SessionSummary, () -> SidebarSessionSource)
      case composing(SidebarBoxPart)
      case notice(loading: Bool)
      case more(SidebarProjectMore)
    }

    let sidebar: SidebarView
    private(set) var items: [Key: Item] = [:]
    private(set) var groups: [(name: String, keys: [Key])] = []

    init(sidebar: SidebarView, index: SidebarFamilies.Index? = nil) {
      self.sidebar = sidebar
      let index = index ?? SidebarFamilies.Index(sidebar.state.list.sessions)
      let expanded = sidebar.expandedProjects
      for project in sidebar.state.projects {
        let listed = sidebar.listedProject(
          project, index: index, expanded: expanded.contains(project.id))
        var keys: [Key] = []
        for entry in listed.entries {
          let key = Key(project: project.id, entry: entry.id)
          guard items[key] == nil else { continue }
          switch entry {
          case .folder: items[key] = .header { listed.resolve().nativeHeader }
          case .composing: items[key] = .composing(listed.entries.count > 2 ? .middle : .bottom)
          case .notice: items[key] = .notice(loading: listed.folder?.pages.waitsForSessions == true)
          case .more: items[key] = listed.folder.map { .more($0.nativeMore) }
          case .session(let session):
            guard let folder = listed.folder else { continue }
            items[key] = .session(session) {
              let place = sidebar.rowPlace(session, in: project, layout: folder.layout)
              return sidebar.tableSession(session, place: place, box: folder.boxPart(for: session))
            }
          }
          keys.append(key)
        }
        groups.append((project.name, keys))
      }
    }

    func matching(_ query: String) -> [Key] {
      groups.flatMap { query.isEmpty || $0.name.localizedStandardContains(query) ? $0.keys : [] }
    }

    typealias Coordinator = Void
    typealias Control = MobileProjectDirectoryController
    func makeControl(context: Context) -> MobileProjectDirectoryController {
      MobileProjectDirectoryController(style: .plain)
    }

    func refresh(_ controller: MobileProjectDirectoryController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }

  final class MobileProjectDirectoryController: MobileSessionTableController {
    private typealias Key = MobileProjectDirectory.Key
    private var directory: MobileProjectDirectory?
    private var environment = NativeViewContext()
    private let search = UISearchTextField()
    private let empty = UILabel()
    private var displayed: [Key] = []
    private lazy var source = UITableViewDiffableDataSource<Int, Key>(
      tableView: tableView
    ) { [weak self] table, path, key in
      let cell = table.dequeueReusableCell(withIdentifier: key.reuseID, for: path)
      self?.configure(cell, key: key)
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      registerProjectCells()
      tableView.accessibilityIdentifier = "phone-project-list"
      search.placeholder = String(localized: "Find a project")
      search.accessibilityIdentifier = "phone-project-search"
      search.returnKeyType = .search
      search.autocorrectionType = .no
      search.adjustsFontForContentSizeCategory = true
      search.font = .preferredFont(forTextStyle: .body)
      search.addTarget(self, action: #selector(filterProjects), for: .editingChanged)
      search.addTarget(self, action: #selector(endSearch), for: .editingDidEndOnExit)
      let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48))
      header.addSubview(search)
      tableView.tableHeaderView = header
      empty.textColor = .secondaryLabel
      empty.numberOfLines = 0
      empty.textAlignment = .center
      empty.font = .preferredFont(forTextStyle: .body)
      empty.adjustsFontForContentSizeCategory = true
      tableView.backgroundView = empty
      _ = source
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      guard let header = tableView.tableHeaderView else { return }
      let height = max(48, search.intrinsicContentSize.height + 12)
      if header.frame.height != height {
        header.frame.size.height = height
        tableView.tableHeaderView = header
      }
      search.frame = header.bounds.insetBy(dx: 24, dy: 6)
    }

    func show(_ model: MobileProjectDirectory, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      if directory?.sidebar.state.disclosureAccount != model.sidebar.state.disclosureAccount {
        search.text = ""
      }
      self.environment = environment
      directory = model
      filterProjects()
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      guard let key = source.itemIdentifier(for: path) else { return }
      configure(cell, key: key)
    }

    @objc private func endSearch() { search.resignFirstResponder() }

    @objc private func filterProjects() {
      guard let directory else { return }
      let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let keys = directory.matching(query)
      empty.isHidden = !keys.isEmpty
      if keys.isEmpty {
        empty.text =
          query.isEmpty
          ? String(localized: "No projects") : String(localized: "No matching projects")
      }
      guard displayed != keys else { return }
      displayed = keys
      var snapshot = NSDiffableDataSourceSnapshot<Int, Key>()
      snapshot.appendSections([0])
      snapshot.appendItems(keys)
      source.apply(snapshot, animatingDifferences: false)
    }

    private func configure(_ cell: UITableViewCell, key: Key) {
      didConfigure(cell)
      directory?.configure(cell, key: key, environment: environment)
      (cell as? MobileSidebarHomeController.Cell)?.open = { [weak self, weak cell] in
        guard let self, let cell, let path = tableView.indexPath(for: cell),
          source.itemIdentifier(for: path) == key
        else { return false }
        return directory?.open(cell, key: key, environment: environment) ?? false
      }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path)
      else { return }
      directory?.open(cell, key: key, environment: environment)
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      let cell = tableView.cellForRow(at: path)
      return (cell as? MobileProjectHeaderCell)?.menuConfiguration()
        ?? (cell as? MobileRecentSessionCell)?.menuConfiguration()
    }
  }

  extension MobileProjectDirectory.Key {
    nonisolated var reuseID: String {
      switch entry {
      case .folder: "folder"
      case .session: "sidebar-recent"
      case .more: "more"
      case .notice, .composing: "note"
      }
    }
  }

  extension MobileSessionTableController {
    func registerProjectCells() {
      tableView.register(MobileProjectHeaderCell.self, forCellReuseIdentifier: "folder")
      tableView.register(MobileProjectMoreCell.self, forCellReuseIdentifier: "more")
      tableView.register(MobileSidebarHomeController.Cell.self, forCellReuseIdentifier: "note")
    }
  }

  extension MobileProjectDirectory {
    func configure(_ cell: UITableViewCell, key: Key, environment: NativeViewContext) {
      guard let item = items[key] else { return }
      cell.selectionStyle = .none
      var box = SidebarBoxPart.bottom
      var selected = false
      switch item {
      case .header(let resolve):
        let header = resolve()
        box = header.box
        selected = header.opensBoard && header.pages.isBoardShown
        (cell as? MobileProjectHeaderCell)?.show(
          header, account: sidebar.state.disclosureAccount, environment: environment)
      case .session(let summary, let resolve):
        let model = resolve()
        box = model.box ?? .bottom
        selected = sidebar.rowIsSelected(summary)
        (cell as? MobileRecentSessionCell)?.show(model, environment: environment)
      case .more(let more):
        (cell as? MobileProjectMoreCell)?.show(more, environment: environment)
      case .composing(let part):
        selected = true
        box = part
        cell.showProjectNote(title: String(localized: "New session"), composing: key.project)
      case .notice(let loading):
        cell.showProjectNote(title: loading ? nil : String(localized: "No sessions"))
      }
      cell.showProjectBox(box, selected: selected)
    }

    @discardableResult
    func open(_ cell: UITableViewCell, key: Key, environment: NativeViewContext) -> Bool {
      guard environment.isEnabled, let item = items[key] else {
        return false
      }
      switch item {
      case .header:
        guard let header = (cell as? MobileProjectHeaderCell)?.source else { return false }
        if header.opensBoard {
          sidebar.select(.project(key.project))
        } else {
          header.toggle()
        }
      case .session(let session, _):
        sidebar.select(sidebar.state.destination(of: session))
      case .composing: sidebar.select(.newSession)
      case .more(let more) where !more.isWaiting: more.more()
      default: return false
      }
      return true
    }
  }
#endif
