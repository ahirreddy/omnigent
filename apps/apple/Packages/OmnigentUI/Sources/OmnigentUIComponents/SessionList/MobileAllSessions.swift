#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The full directory is shared by the phone's All Sessions page and the tablet sidebar.
  struct MobileAllSessions: NativeControlConfiguration {
    nonisolated enum Group: Hashable, Sendable {
      case navigation, gridsHeading, grids
      case heading(String)
      case members(String)
      case footer
    }

    nonisolated enum Row: Hashable, Sendable {
      case navigation(String)
      case gridsHeading
      case heading(String)
      case project(MobileProjectDirectory.Key)
      case session(section: String, id: String)
      case noProjects, paging, empty

      var reuseID: String {
        switch self {
        case .navigation: "navigation"
        case .gridsHeading, .heading: "heading"
        case .project(let key): key.reuseID
        case .session: "sidebar-recent"
        case .noProjects: "no-projects"
        case .paging: "paging"
        case .empty: "empty"
        }
      }
    }

    nonisolated struct Block: Equatable {
      let group: Group
      let rows: [Row]
    }

    let sidebar: SidebarView
    let paging: SidebarPagingCommands
    let empty: SidebarEmptyState.Content
    private(set) var blocks: [Block] = []
    private(set) var routes: [String: SidebarNavigationItem] = [:]
    private(set) var projects: MobileProjectDirectory?
    private(set) var headings: [String: SidebarSections.Section] = [:]
    private var families: [String: SidebarFamilyLayout] = [:]
    private var positions: [Row: Int] = [:]

    init(sidebar: SidebarView, behavior: SidebarBehavior, layouts: SidebarSectionLayouts) {
      self.sidebar = sidebar
      let state = sidebar.state
      let groups = layouts.groups.snapshot(state, behavior: behavior)
      layouts.update(state, setCollapsed: sidebar.actions.setFamilyCollapsed)
      paging = sidebar.pagingControls(groups.sections).commands(palette: sidebar.openCommandPalette)
      empty = SidebarEmptyState.content(state: state, searchText: sidebar.searchText)
      appendRoutes(
        SidebarNavigationItem.rows(
          state, gadgets: sidebar.gadgets, filters: sidebar.actions.setQuickFilter != nil),
        to: .navigation)
      if !state.grids.isEmpty {
        blocks.append(Block(group: .gridsHeading, rows: [.gridsHeading]))
        if sidebar.expansion(of: "Grids").wrappedValue {
          appendRoutes(state.grids.map(SidebarNavigationItem.grid), to: .grids)
        }
      }
      for section in groups.sections where headings[section.title] == nil {
        headings[section.title] = section
        guard appendHeading(section.title) else { continue }
        if section.isProjects {
          let directory = MobileProjectDirectory(sidebar: sidebar, index: groups.projectIndex)
          projects = directory
          let rows = directory.matching("").map(Row.project)
          blocks.append(
            Block(group: .members(section.title), rows: rows.isEmpty ? [.noProjects] : rows))
        } else {
          appendSessions(section, layout: layouts.layout(section, state: state))
        }
      }
      var footer: [Row] = []
      if paging.search != nil || paging.nextPage != nil { footer.append(.paging) }
      if empty != .nothing { footer.append(.empty) }
      if !footer.isEmpty { blocks.append(Block(group: .footer, rows: footer)) }
    }

    private mutating func appendHeading(_ title: String) -> Bool {
      blocks.append(Block(group: .heading(title), rows: [.heading(title)]))
      return sidebar.expansion(of: title).wrappedValue
    }

    private mutating func appendRoutes(_ items: [SidebarNavigationItem], to group: Group) {
      var rows: [Row] = []
      for item in items where routes[item.homeKey] == nil {
        routes[item.homeKey] = item
        rows.append(.navigation(item.homeKey))
      }
      blocks.append(Block(group: group, rows: rows))
    }

    private mutating func appendSessions(
      _ section: SidebarSections.Section, layout: SidebarFamilyLayout
    ) {
      families[section.title] = layout
      var rows: [Row] = []
      rows.reserveCapacity(layout.visible.count)
      for (index, session) in layout.visible.enumerated() {
        let key = Row.session(section: section.title, id: session.id)
        guard positions[key] == nil else { continue }
        positions[key] = index
        rows.append(key)
      }
      blocks.append(Block(group: .members(section.title), rows: rows))
    }

    func session(_ key: Row) -> (SessionSummary, SidebarRowPlace)? {
      guard case .session(let title, _) = key, let position = positions[key],
        let layout = families[title], let section = headings[title]
      else { return nil }
      let summary = layout.visible[position]
      return (summary, sidebar.rowPlace(summary, in: section, layout: layout))
    }

    typealias Coordinator = Void
    typealias Control = MobileAllSessionsController
    func makeControl(context: Context) -> MobileAllSessionsController {
      MobileAllSessionsController(style: .plain)
    }

    func refresh(_ controller: MobileAllSessionsController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }
#endif
