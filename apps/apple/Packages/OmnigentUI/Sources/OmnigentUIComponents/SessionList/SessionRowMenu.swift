import Foundation
import OmnigentCoreFFI

#if os(macOS)
  import AppKit
  import OmnigentPlatform
#endif

/// The row menu in the web's order, shared by the context menu and the hover menu.
struct SessionRowMenu {
  let session: SessionSummary
  let isUnread: Bool
  let isShared: Bool
  let pinLimitReached: Bool
  let projects: [SessionProject]
  let actions: SessionListActions
  let rename: () -> Void
  let confirmDelete: () -> Void
  let confirmLeave: () -> Void
  /// Asks before stopping the session.
  let confirmStop: () -> Void
  /// The project it is filed in, if any.
  var project: SessionProject?
  /// Asks for a name and moves the session into a new project; `nil` hides the item.
  var newProject: (() -> Void)?
  /// Why Share is unavailable; it then shows disabled with the reason.
  var shareUnavailableReason: String?
  /// Its place among its group's rows (Pinned, or a project); `nil` hides Reorder.
  var move: @MainActor () -> SessionRowMove? = { nil }
  /// The other nests it can join, one session of each, read when the menu shows.
  var nests: @MainActor () -> [SessionSummary] = { [] }

  /// Hover buttons are Mac-only; touch uses the context menu and swipe actions.
  var showsHoverActions: Bool {
    #if os(macOS)
      offersPin || (actions.setArchived != nil && session.canArchive)
    #else
      false
    #endif
  }

  var mutedByProject: Bool {
    session.isMutedByProject || (!isShared && project?.isMuted == true)
  }
  var isMuted: Bool { session.isMuted || mutedByProject }
  var muteTitle: String {
    mutedByProject ? "Muted with project" : (session.isMuted ? "Unmute" : "Mute")
  }

  /// Pin or Unpin is offered; archived rows omit it, since archive outranks pin (as the web).
  var offersPin: Bool { actions.setPinned != nil && session.canPin && !session.isArchived }

  func togglePin() {
    guard let setPinned = actions.setPinned, offersPin else { return }
    if !session.isPinned, pinLimitReached { return }
    setPinned(session, !session.isPinned)
  }

  /// Actions shared by the drawn AppKit rows and the interactive session controls.
  struct AccessibleAction {
    let title: String
    var enabled = true
    let perform: @MainActor () -> Void
  }

  var accessibleActions: [AccessibleAction] {
    var items: [AccessibleAction] = []
    if offersPin, session.isPinned || !pinLimitReached {
      items.append(.init(title: session.isPinned ? "Unpin" : "Pin", perform: togglePin))
    }
    if let setUnread = actions.setUnread, showsUnread || !isMuted {
      items.append(
        .init(title: showsUnread ? "Mark as read" : "Mark as unread") {
          setUnread(session, !showsUnread)
        })
    }
    if let setMuted = actions.setMuted {
      items.append(
        .init(title: muteTitle, enabled: !mutedByProject) { setMuted(session, !session.isMuted) })
    }
    if let setArchived = actions.setArchived, session.canArchive {
      items.append(
        .init(title: session.isArchived ? "Unarchive" : "Archive") {
          setArchived(session, !session.isArchived)
        })
    }
    if actions.rename != nil, session.canRename {
      items.append(.init(title: String(localized: "Rename"), perform: { rename() }))
    }
    return items
  }

  /// Mark as read applies: the row is unread, or muted with activity the user has not seen.
  var showsUnread: Bool {
    isUnread || (isMuted && actions.hasUnseenWhileMuted?(session.id) == true)
  }

  /// Add nested agent: the owner's, on a session that is not archived (the web's gate).
  var offersNestedAgent: Bool {
    actions.addNestedAgent != nil && !isShared && !session.isArchived
  }

  /// Filing is the owner's; a nested member files with its representative.
  var offersProjects: Bool {
    actions.moveToProject != nil && !isShared && !session.isNestedMember
      && (!projects.isEmpty || newProject != nil)
  }

  /// An owned, active session moves between nests where the server can: into another where it
  /// adds nested agents, and out of its own.
  var offersNests: Bool {
    actions.moveToNest != nil && !isShared && !session.isArchived
      && (actions.canJoinNests || session.family != nil)
  }
}

// MARK: - SessionRowMenuEntries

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

// MARK: - SessionRowMenuItems

#if os(macOS)

  extension SessionRowMenu {
    func nativeMenu(in environment: NativeViewContext, includesGadgets: Bool = true) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      let entries = entries(
        locale: environment.locale, copy: environment.copyWithConfirmation,
        gadgets: includesGadgets ? environment.openGadgets : nil)
      Self.append(entries, to: menu, enabled: environment.isEnabled)
      return menu
    }

    private static func append(_ entries: [Entry], to menu: NSMenu, enabled: Bool) {
      for entry in entries {
        switch entry {
        case .divider:
          menu.addItem(.separator())
        case .label(let title):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          item.isEnabled = false
        case .submenu(let title, let symbol, let children):
          let submenu = menu.sidebarSubmenu(title, symbol: symbol, enabled: enabled)
          append(children(), to: submenu, enabled: enabled)
        case .action(
          let title, let symbol, let available, let reason, let help, let destructive, let perform):
          let item = menu.sidebarAction(
            title, symbol: symbol, enabled: enabled && available, perform: perform)
          item.subtitle = reason
          item.toolTip = help ?? reason
          if destructive {
            item.attributedTitle = NSAttributedString(
              string: title, attributes: [.foregroundColor: NSColor.systemRed])
          }
        }
      }
    }
  }
#endif

// MARK: - SessionRowPaletteActions

extension SessionRowMenu {
  /// QuickPick uses the row's handlers and leaves owner-only actions visible with their reason.
  func paletteActions(ownerIsUnknown: Bool) -> [PagePaletteAction] {
    guard actions.deleteNestedDraft == nil else { return [] }
    let ownerReason =
      ownerIsUnknown
      ? "Waiting for the session’s owner."
      : (isShared ? "Only the session’s owner can do this." : nil)
    return openingActions(ownerReason: ownerReason) + managementActions(ownerReason: ownerReason)
      + closingActions(ownerReason: ownerReason, ownerIsUnknown: ownerIsUnknown)
  }

  private func openingActions(ownerReason: String?) -> [PagePaletteAction] {
    var rows: [PagePaletteAction] = []
    if offersNestedAgent, ownerReason == nil, let addNested = actions.addNestedAgent {
      rows.offer("add-sibling", "Add nested agent", "plus.square.on.square") { addNested(session) }
    }
    if let open = actions.openInNewWindow {
      rows.offer("open-in-new-window", "Open in new window", "macwindow.badge.plus") {
        open(session)
      }
    }
    if offersPin {
      rows.offer(
        session.isPinned ? "unpin" : "pin", session.isPinned ? "Unpin" : "Pin", "pin",
        !session.isPinned && pinLimitReached ? "Unpin a session first." : nil, togglePin)
    }
    if let share = actions.share {
      rows.offer("share", "Share", "person.badge.plus", shareUnavailableReason ?? ownerReason) {
        share(session)
      }
    }
    if let fork = actions.fork {
      rows.offer("fork", "Fork", "arrow.triangle.branch", actions.forkUnavailableReason?(session)) {
        fork(session)
      }
    }
    if actions.rename != nil {
      rows.offer(
        "rename", "Rename", "pencil",
        ownerReason ?? (session.canRename ? nil : "Renaming is unavailable.")
      ) { rename() }
    }
    return rows
  }

  private func managementActions(ownerReason: String?) -> [PagePaletteAction] {
    var rows: [PagePaletteAction] = []
    if let mute = actions.setMuted {
      rows.offer(
        isMuted ? "unmute" : "mute", muteTitle, isMuted ? "bell" : "bell.slash",
        mutedByProject ? "Unmute the project to hear from this session again." : nil
      ) {
        mute(session, !session.isMuted)
      }
    }
    if let unread = actions.setUnread, showsUnread || !isMuted {
      rows.offer(
        showsUnread ? "mark-read" : "mark-unread", showsUnread ? "Mark as read" : "Mark as unread",
        showsUnread ? "envelope.open" : "envelope.badge"
      ) { unread(session, !showsUnread) }
    }
    if ownerReason == nil, !session.isArchived, let create = actions.createAutomation,
      actions.offersCreateAutomation?(session) ?? true
    {
      rows.offer("create-automation", "Create automation", "clock.arrow.circlepath") {
        create(session)
      }
    }
    if ownerReason == nil { rows += filingActions }
    return rows
  }

  private func closingActions(ownerReason: String?, ownerIsUnknown: Bool) -> [PagePaletteAction] {
    var rows: [PagePaletteAction] = []
    if actions.stop != nil, session.canStop {
      rows.offer("stop", "Stop session", "stop.circle", ownerReason) { confirmStop() }
    }
    if let archive = actions.setArchived {
      rows.offer(
        session.isArchived ? "unarchive" : "archive", session.isArchived ? "Unarchive" : "Archive",
        session.isArchived ? "tray.and.arrow.up" : "archivebox",
        ownerReason ?? (session.canArchive ? nil : "Archiving is unavailable.")
      ) {
        archive(session, !session.isArchived)
      }
    }
    if actions.delete != nil, !isShared || ownerIsUnknown {
      rows.offer("delete", "Delete", "trash", ownerReason) { confirmDelete() }
    }
    if actions.leave != nil, isShared || ownerIsUnknown {
      rows.offer(
        "leave", "Leave session", "rectangle.portrait.and.arrow.right",
        ownerIsUnknown ? ownerReason : nil
      ) { confirmLeave() }
    }
    return rows
  }

  private var filingActions: [PagePaletteAction] {
    var rows: [PagePaletteAction] = []
    if offersProjects, let move = actions.moveToProject {
      for target in projects {
        rows.append(
          PagePaletteAction(
            "move-to-project:existing:\(target.id)", "Move to project: \(target.name)",
            symbol: "folder", keywords: ["add to project"], enabled: target.id != project?.id
          ) { move(session, target) })
      }
      if let newProject {
        rows.append(
          PagePaletteAction(
            "move-to-project:new", "Add to a new project…",
            symbol: "folder.badge.plus"
          ) { newProject() })
      }
      if project != nil {
        rows.append(
          PagePaletteAction(
            "move-to-project:remove", "Remove from project",
            symbol: "folder.badge.minus"
          ) { move(session, nil) })
      }
    }
    if offersNests, let move = actions.moveToNest {
      if actions.canJoinNests, let search = actions.searchNests {
        rows.append(
          PagePaletteAction("move-to-nest", "Move to nest…", symbol: "square.on.square") {
            search(session)
          })
      }
      if session.family != nil {
        rows.append(
          PagePaletteAction("remove-from-nest", "Remove from nest", symbol: "square.on.square") {
            move(session, nil)
          })
      }
    }
    return rows
  }
}

extension Array where Element == PagePaletteAction {
  fileprivate mutating func offer(
    _ id: String, _ title: String, _ symbol: String, _ reason: String? = nil,
    _ run: @escaping @MainActor () -> Void
  ) {
    append(
      PagePaletteAction(
        id, title, symbol: symbol, detail: reason ?? "",
        enabled: reason == nil, run: run))
  }
}
