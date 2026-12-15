import Foundation

extension SessionRowMenu {
  enum Entry {
    case action(
      _ title: String, _ symbol: String? = nil, enabled: Bool = true,
      reason: String? = nil, help: String? = nil, destructive: Bool = false,
      perform: @MainActor () -> Void)
    case submenu(_ title: String, _ symbol: String? = nil, children: @MainActor () -> [Self])
    case label(String)
    case divider
  }

  func entries(locale: Locale, copy: CopyAction, gadgets: OpenGadgetsAction?) -> [Entry] {
    primaryEntries(locale: locale) + activityEntries + placementEntries(locale: locale) + [.divider]
      + managementEntries(locale: locale) + [.divider]
      + openingEntries(locale: locale, copy: copy, gadgets: gadgets)
  }

  private func primaryEntries(locale: Locale) -> [Entry] {
    var items: [Entry] = []
    if let delete = actions.deleteNestedDraft {
      items.append(
        .action(String(localized: "Delete Draft", locale: locale), "trash", destructive: true) {
          delete(session)
        })
    }
    if offersNestedAgent, let add = actions.addNestedAgent {
      items.append(
        .action(String(localized: "Add nested agent", locale: locale), "plus.square.on.square") {
          add(session)
        })
      items.append(.divider)
    }
    if offersPin {
      let canPin = session.isPinned || !pinLimitReached
      items.append(
        .action(
          session.isPinned ? "Unpin" : "Pin", session.isPinned ? "pin.slash" : "pin",
          enabled: canPin,
          help: canPin ? nil : String(localized: "Unpin a session first", locale: locale),
          perform: togglePin))
    }
    if let share = actions.share, !isShared {
      items.append(
        .action(
          "Share", "person.badge.plus", enabled: shareUnavailableReason == nil,
          reason: shareUnavailableReason
        ) { share(session) })
    }
    if let fork = actions.fork {
      let reason = actions.forkUnavailableReason?(session)
      items.append(
        .action("Fork", "arrow.triangle.branch", enabled: reason == nil, reason: reason) {
          fork(session)
        })
    }
    if let create = actions.createAutomation, !isShared, !session.isArchived,
      actions.offersCreateAutomation?(session) ?? true
    {
      items.append(
        .action(String(localized: "Create automation", locale: locale), "clock.arrow.circlepath") {
          create(session)
        })
    }
    if actions.rename != nil, session.canRename {
      items.append(
        .action(String(localized: "Rename…", locale: locale), "pencil", perform: { rename() }))
    }
    return items
  }

  private var activityEntries: [Entry] {
    var items: [Entry] = []
    if let mute = actions.setMuted {
      items.append(
        .action(muteTitle, isMuted ? "bell" : "bell.slash", enabled: !mutedByProject) {
          mute(session, !session.isMuted)
        })
    }
    if let unread = actions.setUnread, showsUnread || !isMuted {
      let read = showsUnread
      items.append(
        .action(read ? "Mark as read" : "Mark as unread", read ? "envelope.open" : "envelope.badge")
        { unread(session, !read) })
    }
    return items
  }

  private func placementEntries(locale: Locale) -> [Entry] {
    var items: [Entry] = []
    if offersNests, let move = actions.moveToNest {
      items.append(
        .submenu(String(localized: "Move session", locale: locale), "folder") {
          var targets: [Entry] = []
          if offersProjects {
            targets.append(
              .submenu(String(localized: "Projects", locale: locale), "folder") {
                projectEntries(locale: locale)
              })
          }
          targets.append(
            .submenu(String(localized: "Nests", locale: locale), "square.on.square") {
              nestEntries(locale: locale, move: move)
            })
          return targets
        })
    } else if offersProjects {
      items.append(
        .submenu(project == nil ? "Add to project" : "Move session", "folder") {
          projectEntries(locale: locale)
        })
    }
    if let reorder = move() {
      items.append(
        .submenu("Reorder", "arrow.up.arrow.down") {
          let rows = reorder.rows()
          return ProjectMove.allCases.map { position in
            let moved = rows.moved(session.id, position)
            return .action(position.title, enabled: !moved.isEmpty) { reorder.save(moved) }
          }
        })
    }
    return items
  }

  private func projectEntries(locale: Locale) -> [Entry] {
    guard let move = actions.moveToProject else { return [] }
    var items: [Entry] = projects.map { target in
      .action(target.name, enabled: target.id != project?.id) { move(session, target) }
    }
    if let newProject {
      if !items.isEmpty { items.append(.divider) }
      items.append(
        .action(
          String(localized: "New project…", locale: locale), "folder.badge.plus",
          perform: { newProject() }))
    }
    if project != nil {
      items.append(.divider)
      items.append(
        .action(String(localized: "Remove from project", locale: locale)) { move(session, nil) })
    }
    return items
  }

  private func nestEntries(
    locale: Locale, move: @escaping @MainActor (SessionSummary, SessionSummary?) -> Void
  ) -> [Entry] {
    var items: [Entry] = []
    if actions.canJoinNests {
      items = nests().map { nest in
        .action(nest.family?.representativeTitle ?? nest.title) { move(session, nest) }
      }
      if items.isEmpty { items.append(.label(String(localized: "No other nests", locale: locale))) }
      if let search = actions.searchNests {
        items.append(.divider)
        items.append(
          .action(String(localized: "Search Nests…", locale: locale), "magnifyingglass") {
            search(session)
          })
      }
    }
    if session.family != nil {
      if actions.canJoinNests { items.append(.divider) }
      items.append(
        .action(
          String(localized: "Remove from nest", locale: locale),
          "rectangle.portrait.and.arrow.right"
        ) { move(session, nil) })
    }
    return items
  }

  private func managementEntries(locale: Locale) -> [Entry] {
    var items: [Entry] = []
    if actions.stop != nil, session.canStop {
      items.append(
        .action(
          String(localized: "Stop session", locale: locale), "stop.circle", enabled: !isShared,
          help: isShared
            ? String(localized: "Only the owner can stop this session", locale: locale) : nil,
          perform: { confirmStop() }))
    }
    if let archive = actions.setArchived, session.canArchive {
      items.append(
        .action(
          session.isArchived ? "Unarchive" : "Archive",
          session.isArchived ? "tray.and.arrow.up" : "archivebox"
        ) {
          archive(session, !session.isArchived)
        })
    }
    if actions.delete != nil, !isShared {
      items.append(
        .action(
          String(localized: "Delete…", locale: locale), "trash", destructive: true,
          perform: { confirmDelete() }))
    }
    if actions.leave != nil, isShared {
      items.append(
        .action(
          String(localized: "Leave session…", locale: locale), "rectangle.portrait.and.arrow.right",
          destructive: true, perform: { confirmLeave() }))
    }
    return items
  }

  private func openingEntries(locale: Locale, copy: CopyAction, gadgets: OpenGadgetsAction?)
    -> [Entry]
  {
    var items: [Entry] = []
    if let open = actions.openInNewWindow {
      items.append(
        .action(String(localized: "Open in New Window", locale: locale), "macwindow.badge.plus") {
          open(session)
        })
    }
    let grids = actions.gridTargetsForMenu?() ?? actions.gridTargets
    if let open = actions.openInGrid, !session.isArchived, !grids.isEmpty,
      !grids.contains(where: { $0.id == session.id })
    {
      items.append(
        .submenu(String(localized: "Open in Grid", locale: locale), "square.grid.2x2") {
          grids.map { target in
            .submenu(target.title) {
              TabPaneEdge.allCases.map { edge in
                .action(String(localized: "Split \(edge.label)", locale: locale)) {
                  open(session.id, target.id, edge)
                }
              }
            }
          }
        })
    }
    if let split = actions.openInSplit, !session.isArchived {
      items.append(
        .action(String(localized: "Open in Split View", locale: locale), "rectangle.split.2x1") {
          split(session)
        })
    }
    if let url = actions.webURL?(session) {
      items.append(
        .action("Copy Link", "link") { copy(url.absoluteString, confirmation: "Link copied") })
    }
    items.append(
      .action("Copy Session ID", "number") { copy(session.id, confirmation: "Session ID copied") })
    if let gadgets {
      items.append(
        .action(String(localized: "Session Gadgets…", locale: locale), "rectangle.3.group") {
          gadgets(session.id)
        })
    }
    return items
  }
}
