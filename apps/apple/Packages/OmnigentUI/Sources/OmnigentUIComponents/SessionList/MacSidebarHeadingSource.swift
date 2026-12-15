#if os(macOS) || os(iOS)
  import OmnigentPlatform
  import Foundation

  #if os(macOS)
    typealias MacSidebarHeadingSource = SidebarHeadingSource
  #endif

  struct SidebarHeadingSource {
    struct Control {
      let id: String
      let title: String
      let symbol: String
      var hint: String?
      var press: (() -> Void)?
      var menu: ((Locale) -> SidebarHeadingMenu)?
    }

    let title: String
    let expanded: Bool
    let toggle: () -> Void
    var controls: [Control] = []
    var marker: SidebarHiddenMarker?
    var drop: ((SidebarDragItem) -> Bool)?

    init(title: String, expansion: NativeValue<Bool>) {
      self.title = title
      expanded = expansion.wrappedValue
      toggle = { expansion.wrappedValue.toggle() }
    }

    var disclosure: Control {
      Control(
        id: "sidebar-disclosure-\(title)", title: "\(expanded ? "Collapse" : "Expand") \(title)",
        symbol: expanded ? "chevron.down" : "chevron.forward", press: toggle)
    }
  }

  extension SidebarView {
    func heading(_ section: SidebarSections.Section, expanded: NativeValue<Bool>)
      -> SidebarHeadingSource
    {
      var source = SidebarHeadingSource(title: section.title, expansion: expanded)
      if !source.expanded { source.marker = sectionMarker(section) }
      if !isBulkSelecting, let target = dropHandler.sectionTarget(section) {
        source.drop = { dropHandler.drop($0, on: target) }
      }
      if section.isPinned, !isBulkSelecting, let set = actions.setGroupSort {
        source.controls.append(
          .init(
            id: "sidebar-sort-pinned", title: "Sort pinned sessions",
            symbol: "arrow.up.arrow.down",
            menu: { locale in
              GroupSortPicker(sort: state.sort(of: .pinned)) { set(.pinned, $0) }.sectionMenu(
                locale: locale)
            }))
      }
      if section.isProjects, !isBulkSelecting { source.controls += projectHeadingControls }
      if section.showsDisplayMenu { addSessionControls(to: &source) }
      return source
    }

    var projectHeadingControls: [SidebarHeadingSource.Control] {
      var controls: [SidebarHeadingSource.Control] = []
      if actions.createProject != nil {
        controls.append(
          .init(
            id: "sidebar-new-project", title: "New project",
            symbol: "plus", press: { paletteControls.beginNewProject() }))
      }
      if !state.projects.isEmpty {
        controls.append(
          .init(
            id: "project-list-actions", title: "Project list actions",
            symbol: "ellipsis", menu: { paletteControls.projectsMenu.sectionMenu(locale: $0) }))
      }
      return controls
    }

    private func addSessionControls(to source: inout SidebarHeadingSource) {
      if !isBulkSelecting {
        if let new = actions.sessions.newSession {
          source.controls.append(
            .init(
              id: "sessions-new-session", title: "New session",
              symbol: "plus.bubble", press: new))
        }
        source.controls.append(
          .init(
            id: "toggle-selection-mode", title: "Select sessions",
            symbol: "checklist", press: beginSessionSelection))
      }
      if let set = actions.setDisplay {
        source.controls.append(
          .init(
            id: "sidebar-display-menu", title: "Group, sort, and filter sessions",
            symbol: "line.3.horizontal.decrease",
            hint: "Chooses which sessions show, how they are grouped and sorted",
            menu: { DisplayMenu(state: state, actions: actions, set: set).sectionMenu(locale: $0) })
        )
      }
    }
  }
#endif
