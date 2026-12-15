import OmnigentPlatform

#if os(macOS)
  import Foundation

  extension SidebarView {
    func sidebarTable(
      behavior: SidebarBehavior, selection: NativeValue<SidebarDestination?>,
      gridsExpanded: NativeValue<Bool>, sessionInputs: MacSidebarSessionInputs
    ) -> MacSidebarTable {
      MacSidebarTable(
        makeOutline: { layouts in
          let groups = layouts.groups.snapshot(state, behavior: behavior)
          return tableOutline(groups, gridsExpanded: gridsExpanded, layouts: layouts)
        },
        selection: selection, rename: renameOnDoubleClick, delete: deleteSelection,
        cancel: cancelSelection, sessionInputs: sessionInputs)
    }

    private func tableOutline(
      _ groups: SidebarGroups.Snapshot, gridsExpanded: NativeValue<Bool>,
      layouts: SidebarSectionLayouts
    ) -> MacSidebarOutline {
      layouts.update(state, setCollapsed: actions.setFamilyCollapsed)
      var rows = MacSidebarOutline()
      rows.append(navigationTableRows)
      appendGrids(to: &rows, expanded: gridsExpanded)
      for section in groups.sections {
        let expanded = expansion(of: section.title)
        rows.append([
          .init(id: .heading(section.title), heading: { heading(section, expanded: expanded) })
        ])
        guard expanded.wrappedValue else { continue }
        if section.isProjects {
          rows.append(projectTableRows(index: groups.projectIndex))
          continue
        }
        let layout = layouts.layout(section, state: state)
        rows.append(
          layout.visible, id: { .session($0.id) }, destination: state.destination(of:),
          row: { session in
            .init(
              id: .session(session.id), destination: state.destination(of: session),
              title: session.title,
              session: {
                let place = rowPlace(session, in: section, layout: layout)
                return tableSession(session, place: place)
              })
          })
      }
      let paging = pagingControls(groups.sections)
      let commands = paging.commands(palette: openCommandPalette)
      if commands.search != nil || commands.nextPage != nil {
        rows.append([.init(id: .paging, paging: commands)])
      }
      let empty = SidebarEmptyState.content(state: state, searchText: searchText)
      if let placeholder = MacSidebarPlaceholder(empty, setQuickFilter: actions.setQuickFilter) {
        rows.append([.init(id: .empty, placeholder: placeholder)])
      }
      return rows
    }

    private func projectTableRows(index: SidebarFamilies.Index) -> [MacSidebarTable.Row] {
      guard !state.projects.isEmpty else {
        return [.init(id: .noProjects, notice: .noProjects)]
      }
      let expanded = expandedProjects
      let selected = selection
      return state.projects.flatMap { project in
        let listed = listedProject(
          project, index: index, expanded: expanded.contains(project.id))
        let opensBoard = self.opensBoard(project)
        let folder = listed.folder
        return listed.entries.map { entry in
          var row = entry.tableRow(
            project: project, opensBoard: opensBoard, destination: state.destination(of:)
          )
          if case .composing = entry {
            row.notice = .composing(project.id, listed.entries.count > 2 ? .middle : .bottom)
          }
          if case .folder = entry {
            let closed: MacSidebarProjectRow.Closed? =
              folder == nil
              ? .init(
                id: project.id, composes: composing(in: project), opensBoard: opensBoard,
                selected: selected == .project(project.id)) : nil
            row.projectFolder = .init(closed: closed) {
              listed.resolve().nativeHeader
            }
          }
          if case .notice = entry, let folder {
            row.notice = folder.pages.waitsForSessions ? .loadingSessions : .noSessions
          }
          if case .more = entry, let folder { row.more = folder.nativeMore }
          if case .session(let session) = entry, let folder {
            row.session = {
              let place = rowPlace(session, in: project, layout: folder.layout)
              return tableSession(session, place: place, box: folder.boxPart(for: session))
            }
          }
          return row
        }
      }
    }

    private func appendGrids(to rows: inout MacSidebarOutline, expanded: NativeValue<Bool>) {
      guard !state.grids.isEmpty else { return }
      rows.append([
        .init(
          id: .gridsHeading,
          heading: { MacSidebarHeadingSource(title: "Grids", expansion: expanded) })
      ])
      guard expanded.wrappedValue else { return }
      rows.append(
        state.grids, id: { .grid($0.id) }, destination: { .grid($0.id) },
        row: { grid in
          .init(
            id: .grid(grid.id), destination: .grid(grid.id), title: grid.title,
            navigation: SidebarNavigationSource(
              .grid(grid), state: state, selection: selection, actions: actions)
          )
        })
    }

    private var navigationTableRows: [MacSidebarTable.Row] {
      let items = SidebarNavigationItem.rows(
        state, gadgets: gadgets, filters: actions.setQuickFilter != nil)
      return items.map { item in
        if item == .pagesFailure, let failure = state.pagesFailure {
          return MacSidebarTable.Row(
            id: .navigation(item), placeholder: .init(failure: failure, retry: actions.retryPages))
        }
        return MacSidebarTable.Row(
          id: .navigation(item), destination: item.destination, title: item.title,
          navigation: SidebarNavigationSource(
            item, state: state, selection: selection, actions: actions, gadgets: gadgets)
        )
      }
    }

  }
#endif
