import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct SessionRowMenu {
  private static let leaveSym = "rectangle.portrait.and.arrow.right"
  let (session, isUnread, isShared, pinLimitReached): (SessionSummary, Bool, Bool, Bool)
  let (projects, actions): ([SessionProject], SessionListActions)
  let (rename, confirmDelete, confirmLeave, confirmStop):
    (
      @MainActor () -> Void, @MainActor () -> Void, @MainActor () -> Void, @MainActor () -> Void
    )
  var project: SessionProject?
  var newProject: (@MainActor () -> Void)?
  var shareUnavailableReason: String?
  var move: @MainActor () -> SessionRowMove? = { nil }
  var nests: @MainActor () -> [SessionSummary] = { [] }
  var mutedByProject: Bool { session.isMutedByProject || (!isShared && project?.isMuted == true) }
  var isMuted: Bool { session.isMuted || mutedByProject }
  var muteTitle: String {
    mutedByProject ? "Muted with project" : (session.isMuted ? "Unmute" : "Mute")
  }
  var pinTitle: String { session.isPinned ? "Unpin" : "Pin" }
  var archiveTitle: String { session.isArchived ? "Unarchive" : "Archive" }
  var unreadTitle: String { showsUnread ? "Mark as read" : "Mark as unread" }
  var pinSym: String { session.isPinned ? "pin.slash" : "pin" }
  var muteSym: String { isMuted ? "bell" : "bell.slash" }
  var unreadSym: String { showsUnread ? "envelope.open" : "envelope.badge" }
  var archSym: String { session.isArchived ? "tray.and.arrow.up" : "archivebox" }
  var offersPin: Bool { actions.setPinned != nil && session.canPin && !session.isArchived }
  var canPin: Bool { session.isPinned || !pinLimitReached }
  var canArchive: Bool { actions.setArchived != nil && session.canArchive }
  var canUnread: Bool { actions.setUnread != nil && (showsUnread || !isMuted) }
  var showsUnread: Bool {
    isUnread || (isMuted && actions.hasUnseenWhileMuted?(session.id) == true)
  }
  var offersNestedAgent: Bool { actions.addNestedAgent != nil && !isShared && !session.isArchived }
  var offersProjects: Bool {
    actions.moveToProject != nil && !isShared && !session.isNestedMember
      && (!projects.isEmpty || newProject != nil)
  }
  var offersNests: Bool {
    actions.moveToNest != nil && !isShared && !session.isArchived
      && (actions.canJoinNests || session.family != nil)
  }
  func togglePin() {
    if let set = actions.setPinned, offersPin, canPin { set(session, !session.isPinned) }
  }
  func toggleMute() { actions.setMuted?(session, !session.isMuted) }
  func toggleUnread() { actions.setUnread?(session, !showsUnread) }
  func toggleArchive() { actions.setArchived?(session, !session.isArchived) }
  private func call(_ run: (@MainActor (SessionSummary) -> Void)?) -> (@MainActor () -> Void)? {
    run.map { action in { @MainActor in action(session) } }
  }
  struct AccessibleAction {
    let title: String
    var enabled = true
    let perform: @MainActor () -> Void
  }
  var accessibleActions: [AccessibleAction] {
    var items: [AccessibleAction] = []
    func put(
      _ ok: Bool, _ title: String, enabled: Bool = true, _ run: @escaping @MainActor () -> Void
    ) {
      if ok { items.append(.init(title: title, enabled: enabled, perform: run)) }
    }
    put(offersPin && canPin, pinTitle, togglePin)
    put(canUnread, unreadTitle, toggleUnread)
    put(actions.setMuted != nil, muteTitle, enabled: !mutedByProject, toggleMute)
    put(canArchive, archiveTitle, toggleArchive)
    put(actions.rename != nil && session.canRename, sloc("Rename"), rename)
    return items
  }
  enum Entry {
    case action(
      _ title: String, _ symbol: String? = nil, enabled: Bool = true, reason: String? = nil,
      help: String? = nil, destructive: Bool = false, perform: @MainActor () -> Void)
    case submenu(_ title: String, _ symbol: String? = nil, children: @MainActor () -> [Self])
    case label(String)
    case divider
  }
  func entries(locale: Locale, copy: CopyAction, gadgets: OpenGadgetsAction?) -> [Entry] {
    let loc: (String.LocalizationValue) -> String = { locale.loc($0) }
    var items: [Entry] = []
    func act(
      _ ok: Bool, _ title: String, _ sym: String? = nil, enabled: Bool? = nil,
      why: String? = nil, help: String? = nil, dest: Bool = false, _ run: (@MainActor () -> Void)?
    ) {
      guard ok, let run else { return }
      items.append(
        .action(
          title, sym, enabled: enabled ?? (why == nil), reason: why, help: help, destructive: dest,
          perform: run))
    }
    func act(
      _ title: String, _ sym: String? = nil, enabled: Bool? = nil,
      why: String? = nil, help: String? = nil, dest: Bool = false, _ run: (@MainActor () -> Void)?
    ) { act(true, title, sym, enabled: enabled, why: why, help: help, dest: dest, run) }
    act(loc("Delete Draft"), "trash", dest: true, call(actions.deleteNestedDraft))
    if offersNestedAgent, let run = call(actions.addNestedAgent) {
      items += [.action(loc("Add nested agent"), "plus.square.on.square", perform: run), .divider]
    }
    act(
      offersPin, pinTitle, pinSym, enabled: canPin,
      help: canPin ? nil : loc("Unpin a session first"),
      togglePin)
    act(!isShared, "Share", "person.badge.plus", why: shareUnavailableReason, call(actions.share))
    let forkWhy = actions.forkUnavailableReason?(session)
    act("Fork", "arrow.triangle.branch", why: forkWhy, call(actions.fork))
    let canAuto =
      !isShared && !session.isArchived && (actions.offersCreateAutomation?(session) ?? true)
    act(canAuto, loc("Create automation"), "clock.arrow.circlepath", call(actions.createAutomation))
    act(actions.rename != nil && session.canRename, loc("Rename…"), "pencil", rename)
    act(actions.setMuted != nil, muteTitle, muteSym, enabled: !mutedByProject, toggleMute)
    act(canUnread, unreadTitle, unreadSym, toggleUnread)
    appendPlacement(to: &items, loc: loc)
    items.append(.divider)
    let stopHelp = isShared ? loc("Only the owner can stop this session") : nil
    act(
      actions.stop != nil && session.canStop, loc("Stop session"), "stop.circle",
      enabled: !isShared, help: stopHelp, confirmStop)
    act(canArchive, archiveTitle, archSym, toggleArchive)
    act(actions.delete != nil && !isShared, loc("Delete…"), "trash", dest: true, confirmDelete)
    act(
      actions.leave != nil && isShared, loc("Leave session…"), Self.leaveSym, dest: true,
      confirmLeave)
    items.append(.divider)
    act(loc("Open in New Window"), "macwindow.badge.plus", call(actions.openInNewWindow))
    let grids = actions.gridTargetsForMenu?() ?? actions.gridTargets
    if let open = actions.openInGrid, !session.isArchived, !grids.isEmpty,
      !grids.contains(where: { $0.id == session.id })
    {
      items.append(
        .submenu(loc("Open in Grid"), "square.grid.2x2") {
          grids.map { target in
            .submenu(target.title) {
              TabPaneEdge.allCases.map { edge in
                .action(loc("Split \(edge.label)")) { open(session.id, target.id, edge) }
              }
            }
          }
        })
    }
    act(
      !session.isArchived, loc("Open in Split View"), "rectangle.split.2x1",
      call(actions.openInSplit))
    if let url = actions.webURL?(session) {
      act("Copy Link", "link", { copy(url.absoluteString, confirmation: "Link copied") })
    }
    act("Copy Session ID", "number", { copy(session.id, confirmation: "Session ID copied") })
    if let gadgets { act(loc("Session Gadgets…"), "rectangle.3.group", { gadgets(session.id) }) }
    return items
  }
  private func appendPlacement(
    to items: inout [Entry], loc: @escaping (String.LocalizationValue) -> String
  ) {
    if offersNests, let move = actions.moveToNest {
      items.append(
        .submenu(loc("Move session"), "folder") {
          let projs: [Entry] =
            offersProjects ? [.submenu(loc("Projects"), "folder") { projectEntries(loc: loc) }] : []
          let nest = Entry.submenu(loc("Nests"), "square.on.square") {
            nestEntries(loc: loc, move: move)
          }
          return projs + [nest]
        })
    } else if offersProjects {
      items.append(
        .submenu(project == nil ? "Add to project" : "Move session", "folder") {
          projectEntries(loc: loc)
        })
    }
    if let reorder = move() {
      items.append(
        .submenu("Reorder", "arrow.up.arrow.down") {
          let rows = reorder.rows()
          return ProjectMove.allCases.map { pos in
            let moved = rows.moved(session.id, pos)
            return .action(pos.title, enabled: !moved.isEmpty) { reorder.save(moved) }
          }
        })
    }
  }
  private func projectEntries(loc: (String.LocalizationValue) -> String) -> [Entry] {
    guard let move = actions.moveToProject else { return [] }
    var items: [Entry] = projects.map { target in
      .action(target.name, enabled: target.id != project?.id) { move(session, target) }
    }
    if let newProject {
      if !items.isEmpty { items.append(.divider) }
      items.append(.action(loc("New project…"), "folder.badge.plus", perform: newProject))
    }
    if project != nil {
      items += [.divider, .action(loc("Remove from project")) { move(session, nil) }]
    }
    return items
  }
  private func nestEntries(
    loc: (String.LocalizationValue) -> String,
    move: @escaping @MainActor (SessionSummary, SessionSummary?) -> Void
  ) -> [Entry] {
    var items: [Entry] = []
    if actions.canJoinNests {
      items = nests().map { nest in
        .action(nest.family?.representativeTitle ?? nest.title) { move(session, nest) }
      }
      if items.isEmpty { items.append(.label(loc("No other nests"))) }
      if let run = call(actions.searchNests) {
        items += [.divider, .action(loc("Search Nests…"), "magnifyingglass", perform: run)]
      }
    }
    if session.family != nil {
      if actions.canJoinNests { items.append(.divider) }
      items.append(.action(loc("Remove from nest"), Self.leaveSym) { move(session, nil) })
    }
    return items
  }
  private func menuEntries(in env: NativeViewContext, gadgets: Bool) -> [Entry] {
    entries(
      locale: env.locale, copy: env.copyWithConfirmation, gadgets: gadgets ? env.openGadgets : nil)
  }
  #if os(macOS)
    var showsHoverActions: Bool { offersPin || canArchive }
    func nativeMenu(in env: NativeViewContext, includesGadgets: Bool = true) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      Self.append(menuEntries(in: env, gadgets: includesGadgets), to: menu, enabled: env.isEnabled)
      return menu
    }
    private static func append(_ entries: [Entry], to menu: NSMenu, enabled: Bool) {
      for entry in entries {
        switch entry {
        case .divider: menu.addItem(.separator())
        case .label(let title):
          menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        case .submenu(let title, let sym, let children):
          let sub = menu.sidebarSubmenu(title, symbol: sym, enabled: enabled)
          append(children(), to: sub, enabled: enabled)
        case .action(let title, let sym, let avail, let reason, let help, let dest, let run):
          let item = menu.sidebarAction(
            title, symbol: sym, enabled: enabled && avail, destructive: dest, perform: run)
          (item.subtitle, item.toolTip) = (reason, help ?? reason)
        }
      }
    }
  #else
    var showsHoverActions: Bool { false }
    func nativeMenu(
      in env: NativeViewContext, includesGadgets: Bool = true,
      isCurrent: @escaping @MainActor () -> Bool
    ) -> UIMenu {
      let items = menuEntries(in: env, gadgets: includesGadgets)
      return UIMenu(children: Self.groups(items, enabled: env.isEnabled, isCurrent: isCurrent))
    }
    private static func groups(
      _ entries: [Entry], enabled: Bool, isCurrent: @escaping @MainActor () -> Bool
    ) -> [UIMenuElement] {
      entries.split { if case .divider = $0 { true } else { false } }.map { chunk in
        let kids: [UIMenuElement] = chunk.compactMap { entry in
          switch entry {
          case .divider: return nil
          case .label(let title): return UIAction(title: title, attributes: .disabled) { _ in }
          case .submenu(let title, let sym, let children):
            let sub = Self.groups(children(), enabled: enabled, isCurrent: isCurrent)
            return UIMenu(title: title, image: sym.flatMap(NativeImage.sym), children: sub)
          case .action(let title, let sym, let avail, let reason, let help, let dest, let run):
            var attrs: UIMenuElement.Attributes = dest ? .destructive : []
            if !enabled || !avail { attrs.insert(.disabled) }
            let act = UIAction(
              title: title, image: sym.flatMap(NativeImage.sym), attributes: attrs
            ) { _ in if isCurrent() { run() } }
            act.subtitle = reason ?? help
            return act
          }
        }
        return UIMenu(options: .displayInline, children: kids)
      }
    }
  #endif
  func paletteActions(ownerIsUnknown: Bool) -> [PagePaletteAction] {
    guard actions.deleteNestedDraft == nil else { return [] }
    let ownerWhy =
      ownerIsUnknown
      ? "Waiting for the session’s owner."
      : (isShared ? "Only the session’s owner can do this." : nil)
    var rows: [PagePaletteAction] = []
    func put(
      _ ok: Bool, _ id: String, _ title: String, _ sym: String, why: String? = nil,
      _ run: (@MainActor () -> Void)?
    ) {
      if ok, let run {
        rows.append(.init(id, title, symbol: sym, detail: why ?? "", enabled: why == nil, run: run))
      }
    }
    func put(
      _ id: String, _ title: String, _ sym: String, why: String? = nil,
      _ run: (@MainActor () -> Void)?
    ) { put(true, id, title, sym, why: why, run) }
    put(
      offersNestedAgent && ownerWhy == nil, "add-sibling", "Add nested agent",
      "plus.square.on.square", call(actions.addNestedAgent))
    put(
      "open-in-new-window", "Open in new window", "macwindow.badge.plus",
      call(actions.openInNewWindow))
    let pinWhy = canPin ? nil : "Unpin a session first."
    put(offersPin, session.isPinned ? "unpin" : "pin", pinTitle, "pin", why: pinWhy, togglePin)
    put(
      "share", "Share", "person.badge.plus", why: shareUnavailableReason ?? ownerWhy,
      call(actions.share))
    let forkWhy = actions.forkUnavailableReason?(session)
    put("fork", "Fork", "arrow.triangle.branch", why: forkWhy, call(actions.fork))
    let renWhy = ownerWhy ?? (session.canRename ? nil : "Renaming is unavailable.")
    put(actions.rename != nil, "rename", "Rename", "pencil", why: renWhy, rename)
    let muteWhy = mutedByProject ? "Unmute the project to hear from this session again." : nil
    let muteID = isMuted ? "unmute" : "mute"
    put(actions.setMuted != nil, muteID, muteTitle, muteSym, why: muteWhy, toggleMute)
    put(
      canUnread, showsUnread ? "mark-read" : "mark-unread", unreadTitle, unreadSym, toggleUnread)
    let canAuto =
      ownerWhy == nil && !session.isArchived && (actions.offersCreateAutomation?(session) ?? true)
    put(
      canAuto, "create-automation", "Create automation", "clock.arrow.circlepath",
      call(actions.createAutomation))
    if ownerWhy == nil {
      if offersProjects, let move = actions.moveToProject {
        rows += projects.map { target in
          PagePaletteAction(
            "move-to-project:existing:\(target.id)", "Move to project: \(target.name)",
            symbol: "folder", keywords: ["add to project"], enabled: target.id != project?.id
          ) { move(session, target) }
        }
        put("move-to-project:new", "Add to a new project…", "folder.badge.plus", newProject)
        put(
          project != nil, "move-to-project:remove", "Remove from project", "folder.badge.minus",
          { move(session, nil) })
      }
      if offersNests, let move = actions.moveToNest {
        put(
          actions.canJoinNests, "move-to-nest", "Move to nest…", "square.on.square",
          call(actions.searchNests))
        put(
          session.family != nil, "remove-from-nest", "Remove from nest", "square.on.square",
          { move(session, nil) })
      }
    }
    put(
      actions.stop != nil && session.canStop, "stop", "Stop session", "stop.circle", why: ownerWhy,
      confirmStop)
    let archWhy = ownerWhy ?? (session.canArchive ? nil : "Archiving is unavailable.")
    let archID = session.isArchived ? "unarchive" : "archive"
    put(actions.setArchived != nil, archID, archiveTitle, archSym, why: archWhy, toggleArchive)
    let canDel = actions.delete != nil && (!isShared || ownerIsUnknown)
    put(canDel, "delete", "Delete", "trash", why: ownerWhy, confirmDelete)
    let canLeave = actions.leave != nil && (isShared || ownerIsUnknown)
    put(
      canLeave, "leave", "Leave session", Self.leaveSym, why: ownerIsUnknown ? ownerWhy : nil,
      confirmLeave)
    return rows
  }
}
