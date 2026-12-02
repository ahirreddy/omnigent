#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSidebarHeadingSource {
    struct Control {
      let id: String
      let title: String
      let symbol: String
      var hint: String?
      var press: (() -> Void)?
      var menu: ((Locale) -> NSMenu)?
    }

    let title: String
    let expanded: Bool
    let toggle: () -> Void
    var controls: [Control] = []
    var marker: SidebarHiddenMarker?
    var drop: ((SidebarDragItem) -> Bool)?

    init(title: String, expansion: Binding<Bool>) {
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

  extension MacSidebarTable.Row {
    init(id: MacSidebarTable.RowID, heading: @escaping @MainActor () -> MacSidebarHeadingSource) {
      self.init(id: id, heading: heading, content: { AnyView(EmptyView()) })
    }
  }

  extension SidebarView {
    func heading(_ section: SidebarSections.Section, expanded: Binding<Bool>)
      -> MacSidebarHeadingSource
    {
      var source = MacSidebarHeadingSource(title: section.title, expansion: expanded)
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
      if section.isProjects, !isBulkSelecting {
        if actions.createProject != nil {
          source.controls.append(
            .init(
              id: "sidebar-new-project", title: "New project",
              symbol: "plus", press: { paletteControls.beginNewProject() }))
        }
        if !state.projects.isEmpty {
          source.controls.append(
            .init(
              id: "project-list-actions", title: "Project list actions",
              symbol: "ellipsis", menu: { paletteControls.projectsMenu.sectionMenu(locale: $0) }))
        }
      }
      if section.showsDisplayMenu { addSessionControls(to: &source) }
      return source
    }

    private func addSessionControls(to source: inout MacSidebarHeadingSource) {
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
