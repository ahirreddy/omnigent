#if os(iOS)
  import SwiftUI
  import UIKit

  /// Home navigation on the folding phone. Projects and All Sessions keep their own directories.
  struct MobileSidebarHome: UIViewControllerRepresentable {
    let sidebar: SidebarView
    let inboxBadge: String?
    @Binding var section: PhoneSidebarSection

    func makeUIViewController(context: Context) -> MobileSidebarHomeController {
      MobileSidebarHomeController(style: .plain)
    }

    func updateUIViewController(_ controller: MobileSidebarHomeController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }

  final class MobileSidebarHomeController: UITableViewController {
    nonisolated enum Group: Hashable, Sendable { case top, recents, tools, grids }
    nonisolated enum Row: Hashable, Sendable {
      case projects, allSessions
      case session(String)
      case navigation(String)
    }

    fileprivate struct Content {
      let home: MobileSidebarHome
      let environment: EnvironmentValues
      let recent: [String: SessionSummary]
    }

    @Observable fileprivate final class HostedRows {
      var content: Content?
    }

    fileprivate final class Cell: UITableViewCell {
      var hostedID: Row?
      var open: (() -> Bool)?

      override func accessibilityActivate() -> Bool {
        open?() ?? super.accessibilityActivate()
      }
    }

    private let hosted = HostedRows()
    // UIKit reads its snapshot without subscribing the representable to its own updates.
    private var content: Content?
    private var home: MobileSidebarHome? { content?.home }

    private var sections: [[Row]] = []
    private var routes: [String: SidebarNavigationItem] = [:]
    private lazy var source = UITableViewDiffableDataSource<Group, Row>(
      tableView: tableView
    ) { [weak self] table, path, row in
      let cell = table.dequeueReusableCell(withIdentifier: "sidebar-home-row", for: path)
      if let cell = cell as? Cell { self?.configure(cell, for: row) }
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(Cell.self, forCellReuseIdentifier: "sidebar-home-row")
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.keyboardDismissMode = .interactive
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 48
      tableView.sectionHeaderTopPadding = 0
      tableView.selectionFollowsFocus = false
      tableView.accessibilityIdentifier = "phone-sidebar-home"
    }

    func show(_ home: MobileSidebarHome, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let state = home.sidebar.state
      let recents = SidebarSections.recents(state)
      let recent = Dictionary(recents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      content = Content(home: home, environment: environment, recent: recent)
      hosted.content = content
      let items = SidebarNavigationItem.rows(
        state, gadgets: environment.openGadgets != nil,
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
      for case let cell as Cell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell), let row = source.itemIdentifier(for: path)
        else { continue }
        configure(cell, for: row)
      }
    }

    private func configure(_ cell: Cell, for row: Row) {
      guard let content else { return }
      let sidebar = content.home.sidebar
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
        guard let session = content.recent[id] else { return }
        selected = sidebar.rowIsSelected(session)
        host(cell, row: row) { [hosted] in
          if let sidebar = hosted.content?.home.sidebar, let session = hosted.content?.recent[id] {
            sidebar.row(session, place: .init(family: .standalone, target: nil, detail: nil))
              .environment(\.isPhoneRecentSession, true)
              .accessibilityAddTraits(.isButton)
              .accessibilityAction { sidebar.select(sidebar.state.destination(of: session)) }
          }
        }
      case .navigation(let key):
        guard let item = routes[key] else { return }
        selected = item.isSelected(in: sidebar.state, selection: sidebar.selection)
        configureNavigation(cell, item: item, row: row)
      }
      if cell.hostedID == nil {
        cell.open = { [weak self] in self?.open(row) ?? false }
      }
      cell.markSelected(selected, environment: content.environment)
    }

    private func configureNavigation(
      _ cell: Cell, item: SidebarNavigationItem, row: Row
    ) {
      switch item {
      case .gadgets:
        host(cell, row: row) { [hosted] in
          VStack(alignment: .leading, spacing: 0) {
            hosted.content?.environment.openGadgets?.sidebarRows()
          }
          .labelStyle(PhoneHomeLabelStyle())
        }
      case .filter, .pagesFailure:
        host(cell, row: row) { [hosted] in
          if let sidebar = hosted.content?.home.sidebar {
            SidebarNavigationRow(
              item: item, state: sidebar.state, selection: sidebar.selection,
              actions: sidebar.actions
            )
            .labelStyle(PhoneHomeLabelStyle())
          }
        }
      default:
        guard let info = item.labelInfo else { return }
        cell.nativeLabel(
          title: info.title, symbol: info.symbol, id: info.identifier,
          badge: item == .inbox ? home?.inboxBadge : nil, medium: item == .newSession)
      }
    }

    private func host<Content: View>(
      _ cell: Cell, row: Row, @ViewBuilder content: @escaping () -> Content
    ) {
      guard cell.hostedID != row else { return }
      cell.hostedID = row
      cell.open = nil
      cell.accessibilityIdentifier = nil
      cell.accessibilityTraits.remove(.button)
      cell.contentConfiguration = UIHostingConfiguration {
        ObservationScope("phone sidebar row") { [hosted] in
          content().frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .environment(\.self, hosted.content?.environment ?? EnvironmentValues())
        }
      }.margins(.vertical, 4).margins(.horizontal, 28)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      if let row = source.itemIdentifier(for: indexPath) { _ = open(row) }
    }

    private func open(_ row: Row) -> Bool {
      guard let home else { return false }
      switch row {
      case .projects: home.section = .projects
      case .allSessions: home.section = .allSessions
      case .session(let id):
        guard let session = content?.recent[id] else { return false }
        home.sidebar.select(home.sidebar.state.destination(of: session))
      case .navigation(let key):
        guard let destination = routes[key]?.destination else { return false }
        home.sidebar.select(destination)
      }
      return true
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard case .navigation(let key) = source.itemIdentifier(for: indexPath),
        case .grid(let grid) = routes[key],
        let home, let remove = grid.deleteAction(in: home.sidebar.actions)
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
      label.textProperties.color = UIColor(PhoneSidebarStyle.caption)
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

  extension MobileSidebarHomeController.Cell {
    fileprivate func markSelected(_ selected: Bool, environment: EnvironmentValues) {
      var fill = UIBackgroundConfiguration.clear()
      if selected {
        fill.cornerRadius = Theme.Radius.large
        fill.backgroundInsets = NSDirectionalEdgeInsets(
          top: 1, leading: 20, bottom: 1, trailing: 20)
        fill.backgroundColor = UIColor.label.withAlphaComponent(
          environment.colorScheme == .dark ? 0.16 : 0.05)
        if environment.colorSchemeContrast == .increased {
          fill.strokeColor = UIColor(ThemeColor.border.resolve(in: environment))
          fill.strokeWidth = 1
        }
      }
      if self.backgroundConfiguration != fill { self.backgroundConfiguration = fill }
      if selected {
        self.accessibilityTraits.insert(.selected)
      } else {
        self.accessibilityTraits.remove(.selected)
      }
    }

    fileprivate func nativeLabel(
      title: String, symbol: String?, id: String, badge: String? = nil,
      medium: Bool = false
    ) {
      self.hostedID = nil
      var label = UIListContentConfiguration.valueCell()
      label.text = title
      label.secondaryText = badge
      label.image = symbol.flatMap { UIImage(systemName: $0) }
      label.imageProperties.tintColor = PhoneSidebarStyle.ink
      label.imageProperties.reservedLayoutSize = CGSize(width: symbol == nil ? 0 : 24, height: 0)
      label.imageToTextPadding = 16
      label.textProperties.color = PhoneSidebarStyle.ink
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      label.textProperties.font =
        medium ? .systemFont(ofSize: font.pointSize, weight: .medium) : font
      label.directionalLayoutMargins = .init(top: 12, leading: 28, bottom: 12, trailing: 28)
      if self.contentConfiguration as? UIListContentConfiguration != label {
        self.contentConfiguration = label
      }
      self.accessibilityIdentifier = id
      self.accessibilityTraits.insert(.button)
    }
  }

  private struct PhoneHomeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: 16) {
        configuration.icon.frame(width: 24)
        configuration.title
      }.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
    }
  }

  extension SidebarNavigationItem {
    fileprivate var homeKey: String {
      labelInfo?.identifier ?? (self == .pagesFailure ? "sidebar-pages-failure" : "sidebar-gadgets")
    }
  }
#endif
