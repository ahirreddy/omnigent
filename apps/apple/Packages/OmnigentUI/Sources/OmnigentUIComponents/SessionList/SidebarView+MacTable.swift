#if os(macOS)
  import SwiftUI

  extension SidebarView {
    func sidebarTable(
      _ sections: [SidebarSections.Section], selection listed: Binding<SidebarDestination?>,
      gridsExpanded: Binding<Bool>
    ) -> some View {
      var rows = navigationTableRows + gridTableRows(expanded: gridsExpanded)
      for section in sections {
        let expanded = expansion(of: section.title)
        rows.append(
          .init(id: .heading(section.title)) {
            AnyView(tableHeader(sectionHeader(section), title: section.title, expanded: expanded))
          })
        guard expanded.wrappedValue else { continue }
        if section.isProjects {
          rows += projectTableRows
          continue
        }
        let layout = familyLayout(section.sessions, scope: .section(section.title))
        for session in layout.visible {
          rows.append(
            .init(
              id: .session(session.id), destination: state.destination(of: session),
              title: session.title,
              session: {
                let place = rowPlace(session, in: section, layout: layout)
                return tableSession(session, place: place)
              },
              content: {
                AnyView(row(session, place: rowPlace(session, in: section, layout: layout)))
              }))
        }
      }
      let paging = pagingControls(sections)
      if paging.showsSearch(hasPalette: openCommandPalette != nil) || paging.showsLoadMore {
        rows.append(.init(id: .paging) { AnyView(paging) })
      }
      if SidebarEmptyState.content(state: state, searchText: searchText) != .nothing {
        rows.append(
          .init(id: .empty) {
            AnyView(
              SidebarEmptyState(
                state: state, searchText: searchText, setQuickFilter: actions.setQuickFilter))
          })
      }
      return MacSidebarTable(
        rows: rows, selection: listed, rename: renameOnDoubleClick, delete: deleteSelection,
        cancel: cancelSelection)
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
        snapshot: {
          sessionRow(snapshot.current(live: nil, showsDraft: !selected), place: place)
        },
        read: {
          let row = snapshot.current(live: actions.live, showsDraft: !selected)
          return sessionRow(row, place: place)
        },
        drop: { item in
          !isBulkSelecting
            && dropHandler.rowDrop(item, on: summary, zone: .row, target: place.target)
        })
    }

    private var projectTableRows: [MacSidebarTable.Row] {
      guard !state.projects.isEmpty else {
        return [.init(id: .noProjects) { AnyView(Text("No projects").foregroundStyle(.secondary)) }]
      }
      let index = SidebarFamilies.Index(state.list.sessions)
      let expanded = expandedProjects
      return state.projects.flatMap { project in
        // Closed, offscreen folders need neither their sessions nor their family layout.
        let folder = expanded.contains(project.id) ? projectGroup(project, index: index) : nil
        let entries =
          folder?.entries ?? ProjectFolderEntry.collapsed(isComposing: composing(in: project))
        return entries.map { entry in
          var row = entry.tableRow(
            project: project, opensBoard: opensBoard(project), destination: state.destination(of:)
          ) {
            var visible = folder ?? projectGroup(project, index: index)
            visible.entry = entry
            return AnyView(visible)
          }
          if case .folder = entry {
            row.projectFolder = { (folder ?? projectGroup(project, index: index)).nativeHeader }
          }
          if case .session(let session) = entry, let folder,
            case .standalone = folder.layout.family(of: session)
          {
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
          .init(id: .gridsHeading) {
            AnyView(
              tableHeader(
                Text("Grids").font(Theme.Typography.section), title: "Grids",
                expanded: gridsExpanded))
          })
        if gridsExpanded.wrappedValue {
          for grid in state.grids {
            rows.append(
              .init(id: .grid(grid.id), destination: .grid(grid.id), title: grid.title) {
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

    private func tableHeader(_ content: some View, title: String, expanded: Binding<Bool>)
      -> some View
    {
      HStack {
        content
        Spacer(minLength: 0)
        Button {
          expanded.wrappedValue.toggle()
        } label: {
          Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(expanded.wrappedValue ? "Collapse" : "Expand") \(title)")
        .accessibilityIdentifier("sidebar-disclosure-\(title)")
      }
    }
  }
#endif
