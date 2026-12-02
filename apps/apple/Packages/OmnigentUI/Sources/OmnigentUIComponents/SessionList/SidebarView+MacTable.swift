#if os(macOS)
  import SwiftUI

  extension SidebarView {
    func sidebarTable(
      _ sections: [SidebarSections.Section], selection listed: Binding<SidebarDestination?>,
      gridsExpanded: Binding<Bool>, sessionInputs: MacSidebarSessionInputs
    ) -> some View {
      // The native table resolves the destination against its installed rows immediately.
      let tableSelection = Binding(
        get: { isBulkSelecting ? nil : selection }, set: { listed.wrappedValue = $0 })
      return MacSidebarTable(
        makeOutline: { tableOutline(sections, gridsExpanded: gridsExpanded, layouts: $0) },
        selection: tableSelection, rename: renameOnDoubleClick, delete: deleteSelection,
        cancel: cancelSelection, sessionInputs: sessionInputs)
    }

    private func tableOutline(
      _ sections: [SidebarSections.Section], gridsExpanded: Binding<Bool>,
      layouts: MacSidebarSectionLayouts
    ) -> MacSidebarOutline {
      layouts.update(state, setCollapsed: actions.setFamilyCollapsed)
      var rows = MacSidebarOutline()
      rows.append(navigationTableRows + gridTableRows(expanded: gridsExpanded))
      for section in sections {
        let expanded = expansion(of: section.title)
        rows.append([
          .init(id: .heading(section.title), heading: { heading(section, expanded: expanded) })
        ])
        guard expanded.wrappedValue else { continue }
        if section.isProjects {
          rows.append(projectTableRows)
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
              },
              content: {
                AnyView(row(session, place: rowPlace(session, in: section, layout: layout)))
              })
          })
      }
      let paging = pagingControls(sections)
      if paging.showsSearch(hasPalette: openCommandPalette != nil) || paging.showsLoadMore {
        rows.append([.init(id: .paging) { AnyView(paging) }])
      }
      if SidebarEmptyState.content(state: state, searchText: searchText) != .nothing {
        rows.append([
          .init(id: .empty) {
            AnyView(
              SidebarEmptyState(
                state: state, searchText: searchText, setQuickFilter: actions.setQuickFilter))
          }
        ])
      }
      return rows
    }

    private func tableSession(
      _ summary: SessionSummary, place: SidebarRowPlace, box: SidebarBoxPart? = nil
    )
      -> MacSidebarSessionSource
    {
      let selected =
        selection == state.destination(of: summary) || state.gridSessions.contains(summary.id)
      let snapshot = state.rowContent(summary)
      let drag = rowDrag(summary, family: place.family)
      return MacSidebarSessionSource(
        selected: selected, drag: drag, box: box,
        snapshot: snapshot, live: actions.live,
        row: { content in
          sessionRow(content.current(live: nil, showsDraft: !selected), place: place)
        },
        drop: { item, zone in
          !isBulkSelecting
            && dropHandler.rowDrop(item, on: summary, zone: zone, target: place.target)
        })
    }

    private var projectTableRows: [MacSidebarTable.Row] {
      guard !state.projects.isEmpty else {
        return [.init(id: .noProjects) { AnyView(Text("No projects").foregroundStyle(.secondary)) }]
      }
      let index = projectSections.projectIndex
      let expanded = expandedProjects
      let selected = selection
      return state.projects.flatMap { project in
        // Closed, offscreen folders need neither their sessions nor their family layout.
        let folder = expanded.contains(project.id) ? projectGroup(project, index: index) : nil
        let composes = folder?.isComposing ?? composing(in: project)
        let opensBoard = self.opensBoard(project)
        let entries = folder?.entries ?? ProjectFolderEntry.collapsed(isComposing: composes)
        return entries.map { entry in
          var row = entry.tableRow(
            project: project, opensBoard: opensBoard, destination: state.destination(of:)
          ) {
            AnyView((folder ?? projectGroup(project, index: index)).showing(entry))
          }
          if case .folder = entry {
            let closed: MacSidebarProjectRow.Closed? =
              folder == nil
              ? .init(
                id: project.id, composes: composes, opensBoard: opensBoard,
                selected: selected == .project(project.id)) : nil
            row.projectFolder = .init(closed: closed) {
              (folder ?? projectGroup(project, index: index)).nativeHeader
            }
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

    private func gridTableRows(expanded gridsExpanded: Binding<Bool>) -> [MacSidebarTable.Row] {
      var rows: [MacSidebarTable.Row] = []
      if !state.grids.isEmpty {
        rows.append(
          .init(
            id: .gridsHeading,
            heading: {
              MacSidebarHeadingSource(title: "Grids", expansion: gridsExpanded)
            }))
        if gridsExpanded.wrappedValue {
          for grid in state.grids {
            rows.append(
              .init(
                id: .grid(grid.id), destination: .grid(grid.id), title: grid.title,
                navigation: MacSidebarNavigationSource(
                  .grid(grid), state: state, selection: selection, actions: actions)
              ) {
                AnyView(gridRow(grid))
              })
          }
        }
      }
      return rows
    }

    private var navigationTableRows: [MacSidebarTable.Row] {
      let items = SidebarNavigationItem.rows(
        state, gadgets: openGadgets != nil, filters: actions.setQuickFilter != nil)
      return items.map { item in
        MacSidebarTable.Row(
          id: .navigation(item), destination: item.destination, title: item.title,
          navigation: MacSidebarNavigationSource(
            item, state: state, selection: selection, actions: actions)
        ) {
          AnyView(
            SidebarNavigationRow(item: item, state: state, selection: selection, actions: actions))
        }
      }
    }

  }
#endif
