import SwiftUI

/// One project folder, as the web's: the label with New session in project and the project
/// menu on hover (and in the context menu), then its sessions, five until Show more. A box drawn
/// around the folder's rows groups them; they sit where sessions outside a folder do.
struct ProjectFolder<Row: View>: View {
  let project: SessionProject
  let sessions: [SessionSummary]
  @Binding var isExpanded: Bool
  let pages: ProjectFolderPages
  let menu: ProjectMenu
  let drop: (SidebarDragItem) -> Bool
  /// A session's row, with its part of the folder's box.
  @ViewBuilder let row: (SessionSummary, SidebarBoxPart) -> Row
  /// The strongest state of its sessions, while it is collapsed.
  var folderMarker: SidebarHiddenMarker?
  /// The strongest state of the sessions under Show more.
  var moreMarker: SidebarHiddenMarker?
  /// The rows its page lists, without the members of collapsed families.
  let layout: SidebarFamilyLayout
  private var listed: [SessionSummary] { layout.visible }
  /// Its New session page is open: a "New session" row leads it, collapsed or not.
  var isComposing = false

  var boardsEnabled = false
  var entry: ProjectFolderEntry?

  @State private var isHovered = false
  @Environment(\.defaultMinListRowHeight) private var rowHeight

  var body: some View {
    if let entry {
      content(entry)
    } else {
      ForEach(entries) { entry in
        content(entry)
      }
    }
  }

  func showing(_ entry: ProjectFolderEntry) -> Self {
    var folder = self
    folder.entry = entry
    return folder
  }

  var entries: [ProjectFolderEntry] {
    var result = ProjectFolderEntry.collapsed(isComposing: isComposing)
    guard isExpanded else { return result }
    if sessions.isEmpty, !isComposing { result.append(.notice) }
    result += listed.map(ProjectFolderEntry.session)
    if showsMore { result.append(.more) }
    return result
  }

  func boxPart(for session: SessionSummary) -> SidebarBoxPart {
    session.id == listed.last?.id && !showsMore ? .bottom : .middle
  }

  @ViewBuilder private func content(_ entry: ProjectFolderEntry) -> some View {
    switch entry {
    case .folder: folderRow
    case .composing: composingRow
    case .notice:
      Group {
        if pages.isLoading || (pages.load != nil && !pages.isLoaded) {
          ProgressView().controlSize(.small)
        } else {
          Text("No sessions").foregroundStyle(.secondary)
        }
      }
      .padding(.leading, SessionFamilyMetrics.folderNoteIndent)
      .sidebarProjectBackground(.bottom)
    case .session(let session):
      row(session, boxPart(for: session))
    case .more: showMore.sidebarProjectBackground(.bottom)
    }
  }

  /// The folder's own row: its name, its hover buttons or hidden marker, and its expand button.
  private var folderRow: some View {
    folderLabel(
      hovered: $isHovered,
      placement: ProjectFolderClick(
        project: project, opensBoard: boardsEnabled, isBoardShown: pages.isBoardShown,
        box: isExpanded || isComposing ? .top : .single, toggle: toggle))
  }

  func folderLabel(
    hovered: Binding<Bool>, placement: some ViewModifier
  ) -> some View {
    HStack(spacing: Theme.Spacing.tiny) {
      HStack(spacing: Theme.Spacing.small) {
        folderIcon.frame(width: SessionFamilyMetrics.markWidth)
        Text(project.name).lineLimit(1)
        if project.isMuted {
          Image(systemName: "bell.slash").foregroundStyle(.secondary).accessibilityLabel(
            "Muted project")
        }
      }
      Spacer(minLength: 4)
      if hovered.wrappedValue, !project.isPlaceholder {
        hoverButtons
      } else {
        folderMarker
      }
      expandButton
    }
    // Flush left, where a family's chevron starts, so a folder reads apart from its sessions.
    .contentShape(Rectangle())
    .modifier(placement)
    .onHover { hovered.wrappedValue = $0 }
    .modifier(ProjectFolderChrome(project: project, menu: folderMenu, drop: drop))
    // One element for the folder, around its name, hover buttons and expand button.
    .accessibilityElement(children: .contain)
    .accessibilityActions {
      if let newSession = menu.actions.newSessionInProject, !project.isPlaceholder {
        Button("New session in project") { newSession(project) }
      }
    }
    .accessibilityIdentifier("sidebar-project-\(project.id)")
    // An expanded folder reads its own first page, as the web's (collapsed ones cost nothing).
    .task(id: isExpanded && !pages.isLoaded) {
      if isExpanded, !pages.isLoaded { pages.load?() }
    }
    // Show all reads the folder's remaining pages, one after another.
    .task(
      id: "\(isExpanded) \(pages.showsAll) \(pages.hasMore) \(pages.isLoading) \(sessions.count)"
    ) {
      if isExpanded, pages.showsAll, pages.hasMore, !pages.isLoading { pages.load?() }
    }
  }

  func toggle() {
    withAnimation { isExpanded.toggle() }
  }

  /// Shows or hides the folder's sessions: an expand or collapse symbol at the row's end, not a
  /// chevron, so it reads apart from the chevron that leads a session family.
  private var expandButton: some View {
    let label = isExpanded ? "Collapse project" : "Expand project"
    return Button(action: toggle) {
      Image(
        systemName: isExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
      )
      .contentTransition(.symbolEffect(.replace))
      .frame(width: SessionFamilyMetrics.markWidth, height: SessionFamilyMetrics.markWidth)
      .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .help(label)
    .accessibilityLabel(label)
    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    .accessibilityIdentifier("sidebar-project-toggle-\(project.id)")
  }

  /// The project menu, with Show All Sessions for this folder.
  var folderMenu: ProjectMenu {
    var menu = menu
    menu.showAll = Binding(get: { pages.showsAll }, set: pages.setShowsAll)
    return menu
  }

  /// Show more follows the listed rows: some are left to show, here or on the server.
  private var showsMore: Bool {
    pages.visibleCount < sessions.count || (pages.hasMore && !sessions.isEmpty)
  }

  /// The folder's emoji, else a folder; decorative, as its name says which folder it is.
  @ViewBuilder private var folderIcon: some View {
    if let icon = project.icon {
      Text(icon).accessibilityHidden(true)
    } else {
      // The window's accent: the theme's, or the system's under Use system accent.
      Image(systemName: "folder").foregroundStyle(ThemeColor.controlTint)
        .accessibilityHidden(true)
    }
  }

  private var showMore: some View {
    // Waiting on the next server page, with no loaded rows left to reveal.
    let isWaiting = pages.isLoading && pages.visibleCount >= sessions.count
    let title = isWaiting ? "Loading\u{2026}" : "Show more"
    // The click area reaches the row's edges above and below the text; the rows beside it
    // clip what reaches past.
    let reach = rowHeight / 2
    return Button(action: pages.showMore) {
      HStack {
        Text(title)
        Spacer(minLength: 4)
        // Drawn only: the button takes its clicks and says its state.
        moreMarker?.inButton()
      }
      .padding(.leading, SessionFamilyMetrics.folderNoteIndent)
      .padding(.vertical, reach)
      .contentShape(Rectangle())
    }
    .padding(.vertical, -reach)
    .help(moreMarker?.help ?? "")
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .disabled(isWaiting)
    .accessibilityLabel(
      [title, moreMarker?.accessibilityText].compactMap(\.self).joined(separator: ", ")
    )
    .accessibilityIdentifier("project-show-more-\(project.id)")
  }

  /// The folder's open New session page, as the web's ghost row: italic, drawn selected, with
  /// no menu or drag; a click stays on the page.
  private var composingRow: some View {
    Label("New session", systemImage: "plus.bubble")
      .italic()
      .neutralSidebarIcon()
      .padding(.leading, SessionFamilyMetrics.folderNoteIndent)
      .tag(SidebarDestination.newSession)
      .sidebarSelection(true, box: isExpanded && !listed.isEmpty ? .middle : .bottom)
      .accessibilityIdentifier("sidebar-project-new-session-\(project.id)")
  }

  @ViewBuilder private var hoverButtons: some View {
    HStack(spacing: Theme.Spacing.tiny) {
      if let newSession = menu.actions.newSessionInProject {
        Button("New session in \(project.name)", systemImage: "plus.bubble") {
          newSession(project)
        }
        .help("New session in project")
        .accessibilityIdentifier("project-new-session")
      }
      Menu {
        folderMenu.items
      } label: {
        Label("Project actions", systemImage: "ellipsis")
      }
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Project actions")
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
  }
}

/// A folder's menu, drag and drop; a placeholder takes none.
private struct ProjectFolderChrome: ViewModifier {
  let project: SessionProject
  let menu: ProjectMenu
  let drop: (SidebarDragItem) -> Bool

  func body(content: Content) -> some View {
    if project.isPlaceholder {
      content
    } else {
      content
        .contextMenu { menu.items }
        .draggable(SidebarDragItem.project(project.id).payload)
        .sidebarDropTarget(drop)
    }
  }
}

/// What a click on a folder's row does: without boards it shows or hides the folder's sessions,
/// as the web's project header; with them the row is the list's selection for the project's
/// board, drawn selected while the board shows.
struct ProjectFolderClick: ViewModifier {
  let project: SessionProject
  let opensBoard: Bool
  let isBoardShown: Bool
  let box: SidebarBoxPart
  let toggle: () -> Void

  func body(content: Content) -> some View {
    if opensBoard {
      content
        .tag(SidebarDestination.project(project.id))
        .sidebarSelection(isBoardShown, box: box)
    } else {
      content
        .onTapGesture(perform: toggle)
        .accessibilityAddTraits(.isButton)
        .sidebarProjectBackground(box)
    }
  }
}

/// A project's menu in the web's order: New session, Rename, Project settings, Move, Delete;
/// and how its sessions sort.
struct ProjectMenu {
  let project: SessionProject
  let projects: [SessionProject]
  /// How its sessions sort now.
  let sort: SessionGroupSort
  let actions: SidebarActions
  let rename: () -> Void
  let confirmDelete: () -> Void
  /// Whether the open folder lists every session; offered where the folder sets it.
  var showAll: Binding<Bool>?

  @ViewBuilder var items: some View {
    if let newSession = actions.newSessionInProject {
      Button("New session", systemImage: "plus.bubble") { newSession(project) }
    }
    if actions.renameProject != nil {
      Button("Rename project\u{2026}", systemImage: "pencil", action: rename)
    }
    ProjectMuteButton(project: project, actions: actions)
    if let settings = actions.openProjectSettings {
      Button("Project settings\u{2026}", systemImage: "slider.horizontal.3") { settings(project) }
    }
    if let setSort = actions.setGroupSort {
      GroupSortPicker(sort: sort) { setSort(.project(project.id), $0) }
    }
    if let showAll {
      Toggle("Show All Sessions", isOn: showAll)
    }
    if let reorder = actions.reorderProjects, projects.count > 1 {
      MoveMenu(items: { projects }, id: project.id, save: reorder)
    }
    if actions.deleteProject != nil {
      Divider()
      Button("Delete project\u{2026}", systemImage: "trash", role: .destructive) {
        confirmDelete()
      }
    }
  }
}

/// The viewer's mute control, shared by the sidebar and the project board.
struct ProjectMuteButton: View {
  let project: SessionProject
  let actions: SidebarActions

  var body: some View {
    if let setMuted = actions.setProjectMuted {
      Button(
        project.isMuted ? "Unmute project" : "Mute project",
        systemImage: project.isMuted ? "bell" : "bell.slash"
      ) {
        setMuted(project, !project.isMuted)
      }
    }
  }
}

/// The Projects header's "…" menu: Sort projects by, Expand all, Collapse all and Select
/// sessions, each shown only when it would do something.
struct ProjectsHeaderMenu: View {
  let state: SidebarViewState
  let actions: SidebarActions
  let expanded: Set<String>
  let setExpanded: (Set<String>) -> Void
  let selectSessions: () -> Void

  @ViewBuilder var items: some View {
    let ids = state.projects.map(\.id)
    let allExpanded = !ids.isEmpty && ids.allSatisfy(expanded.contains)
    let anyExpanded = ids.contains(where: expanded.contains)
    let hasSessions = state.projects.contains { !$0.sessionIds.isEmpty }
    if let setSort = actions.setProjectSort {
      Picker(
        "Sort projects by",
        selection: Binding(
          get: { state.projectSort ?? .alphabetical },
          set: { sort in if sort != state.projectSort { setSort(sort) } })
      ) {
        ForEach(ProjectSort.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .disabled(state.projectSort == nil)
    }
    if !allExpanded {
      Button("Expand all", systemImage: "arrow.up.left.and.arrow.down.right") {
        setExpanded(expanded.union(ids))
      }
    }
    if anyExpanded {
      Button("Collapse all", systemImage: "arrow.down.right.and.arrow.up.left") {
        setExpanded(expanded.subtracting(ids))
      }
    }
    if hasSessions {
      Button("Select sessions", systemImage: "checklist", action: selectSessions)
    }
  }

  var body: some View {
    if !state.projects.isEmpty {
      Menu {
        items
      } label: {
        Label("Project list actions", systemImage: "ellipsis")
      }
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Project list actions")
      .accessibilityIdentifier("project-list-actions")
    }
  }
}
