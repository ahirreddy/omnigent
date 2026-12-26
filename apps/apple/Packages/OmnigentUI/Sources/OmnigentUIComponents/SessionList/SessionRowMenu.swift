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
  let (rename, confirmDelete, confirmLeave, confirmStop): (@MainActor () -> Void, @MainActor () -> Void, @MainActor () -> Void, @MainActor () -> Void)
  var project: SessionProject?
  var newProject: (@MainActor () -> Void)?
  var shareUnavailableReason: String?
  var move: @MainActor () -> SessionRowMove? = { nil }
  var nests: @MainActor () -> [SessionSummary] = { [] }
  var mutedByProject: Bool { session.isMutedByProject || (!isShared && project?.isMuted == true) }
  var isMuted: Bool { session.isMuted || mutedByProject }
  var muteTitle: String { mutedByProject ? "Muted with project" : (session.isMuted ? "Unmute" : "Mute") }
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
  var showsUnread: Bool { isUnread || (isMuted && actions.hasUnseenWhileMuted?(session.id) == true) }
  var offersNestedAgent: Bool { actions.addNestedAgent != nil && !isShared && !session.isArchived }
  var offersProjects: Bool { actions.moveToProject != nil && !isShared && !session.isNestedMember && (!projects.isEmpty || newProject != nil) }
  var offersNests: Bool { actions.moveToNest != nil && !isShared && !session.isArchived && (actions.canJoinNests || session.family != nil) }
  func togglePin() { if let set = actions.setPinned, offersPin, canPin { set(session, !session.isPinned) } }
  func toggleMute() { actions.setMuted?(session, !session.isMuted) }
  func toggleUnread() { actions.setUnread?(session, !showsUnread) }
  func toggleArchive() { actions.setArchived?(session, !session.isArchived) }
  private func call(_ run: (@MainActor (SessionSummary) -> Void)?) -> (@MainActor () -> Void)? { run.map { action in { @MainActor in action(session) } } }
  struct AccessibleAction {
    let title: String
    var enabled = true
    let perform: @MainActor () -> Void
  }
  var accessibleActions: [AccessibleAction] {
    var items: [AccessibleAction] = []
    func put(_ ok: Bool, _ title: String, enabled: Bool = true, _ run: @escaping @MainActor () -> Void) {
      if ok { items.append(.init(title: title, enabled: enabled, perform: run)) }
    }
    put(offersPin && canPin, pinTitle, togglePin)
    put(canUnread, unreadTitle, toggleUnread)
    put(actions.setMuted != nil, muteTitle, enabled: !mutedByProject, toggleMute)
    put(canArchive, archiveTitle, toggleArchive)
    put(actions.rename != nil && session.canRename, sloc("Rename"), rename)
    return items
  }
  func entries(locale: Locale, copy: CopyAction, gadgets: OpenGadgetsAction?) -> [TabMenuEntry] {
    let loc: (String.LocalizationValue) -> String = { locale.loc($0) }
    var items: [TabMenuEntry] = []
    func act(_ ok: Bool, _ title: String, _ sym: String? = nil, enabled: Bool? = nil, why: String? = nil, help: String? = nil, dest: Bool = false, _ run: (@MainActor () -> Void)?) {
      guard ok, let run else { return }
      items.append(.item(title, subtitle: why, symbol: sym, toolTip: help ?? why, enabled: enabled ?? (why == nil), destructive: dest, run: run))
    }
    func act(_ title: String, _ sym: String? = nil, enabled: Bool? = nil, why: String? = nil, help: String? = nil, dest: Bool = false, _ run: (@MainActor () -> Void)?) {
      act(true, title, sym, enabled: enabled, why: why, help: help, dest: dest, run)
    }
    act(loc("Delete Draft"), "trash", dest: true, call(actions.deleteNestedDraft))
    if offersNestedAgent, let run = call(actions.addNestedAgent) { items += [.item(loc("Add nested agent"), symbol: "plus.square.on.square", run: run), .divider] }
    act(offersPin, pinTitle, pinSym, enabled: canPin, help: canPin ? nil : loc("Unpin a session first"), togglePin)
    act(!isShared, "Share", "person.badge.plus", why: shareUnavailableReason, call(actions.share))
    act("Fork", "arrow.triangle.branch", why: actions.forkUnavailableReason?(session), call(actions.fork))
    act(!isShared && !session.isArchived && (actions.offersCreateAutomation?(session) ?? true), loc("Create automation"), "clock.arrow.circlepath", call(actions.createAutomation))
    act(actions.rename != nil && session.canRename, loc("Rename…"), "pencil", rename)
    act(actions.setMuted != nil, muteTitle, muteSym, enabled: !mutedByProject, toggleMute)
    act(canUnread, unreadTitle, unreadSym, toggleUnread)
    appendPlacement(to: &items, loc: loc)
    items.append(.divider)
    act(actions.stop != nil && session.canStop, loc("Stop session"), "stop.circle", enabled: !isShared, help: isShared ? loc("Only the owner can stop this session") : nil, confirmStop)
    act(canArchive, archiveTitle, archSym, toggleArchive)
    act(actions.delete != nil && !isShared, loc("Delete…"), "trash", dest: true, confirmDelete)
    act(actions.leave != nil && isShared, loc("Leave session…"), Self.leaveSym, dest: true, confirmLeave)
    items.append(.divider)
    act(loc("Open in New Window"), "macwindow.badge.plus", call(actions.openInNewWindow))
    let grids = actions.gridTargetsForMenu?() ?? actions.gridTargets
    if let open = actions.openInGrid, !session.isArchived, !grids.isEmpty, !grids.contains(where: { $0.id == session.id }) {
      items.append(.submenu(loc("Open in Grid"), grids.map { target in
        .submenu(target.title, TabPaneEdge.allCases.map { edge in .item(loc("Split \(edge.label)")) { open(session.id, target.id, edge) } })
      }, symbol: "square.grid.2x2"))
    }
    act(!session.isArchived, loc("Open in Split View"), "rectangle.split.2x1", call(actions.openInSplit))
    if let url = actions.webURL?(session) { act("Copy Link", "link", { copy(url.absoluteString, confirmation: "Link copied") }) }
    act("Copy Session ID", "number", { copy(session.id, confirmation: "Session ID copied") })
    if let gadgets { act(loc("Session Gadgets…"), "rectangle.3.group", { gadgets(session.id) }) }
    return items
  }
  private func appendPlacement(to items: inout [TabMenuEntry], loc: @escaping (String.LocalizationValue) -> String) {
    if offersNests, let move = actions.moveToNest {
      let children: [TabMenuEntry] = (offersProjects ? [.submenu(loc("Projects"), projectEntries(loc: loc), symbol: "folder")] : [])
        + [.submenu(loc("Nests"), nestEntries(loc: loc, move: move), symbol: "square.on.square")]
      items.append(.submenu(loc("Move session"), children, symbol: "folder"))
    } else if offersProjects {
      items.append(.submenu(project == nil ? "Add to project" : "Move session", projectEntries(loc: loc), symbol: "folder"))
    }
    if let reorder = move() {
      let rows = reorder.rows()
      items.append(.submenu("Reorder", ProjectMove.allCases.map { pos in
        let moved = rows.moved(session.id, pos)
        return .item(pos.title, enabled: !moved.isEmpty) { reorder.save(moved) }
      }, symbol: "arrow.up.arrow.down"))
    }
  }
  private func projectEntries(loc: (String.LocalizationValue) -> String) -> [TabMenuEntry] {
    guard let move = actions.moveToProject else { return [] }
    var items: [TabMenuEntry] = projects.map { target in .item(target.name, enabled: target.id != project?.id) { move(session, target) } }
    if let newProject {
      if !items.isEmpty { items.append(.divider) }
      items.append(.item(loc("New project…"), symbol: "folder.badge.plus", run: newProject))
    }
    if project != nil { items += [.divider, .item(loc("Remove from project")) { move(session, nil) }] }
    return items
  }
  private func nestEntries(loc: (String.LocalizationValue) -> String, move: @escaping @MainActor (SessionSummary, SessionSummary?) -> Void) -> [TabMenuEntry] {
    var items: [TabMenuEntry] = []
    if actions.canJoinNests {
      items = nests().map { nest in .item(nest.family?.representativeTitle ?? nest.title) { move(session, nest) } }
      if items.isEmpty { items.append(.label(loc("No other nests"))) }
      if let run = call(actions.searchNests) { items += [.divider, .item(loc("Search Nests…"), symbol: "magnifyingglass", run: run)] }
    }
    if session.family != nil {
      if actions.canJoinNests { items.append(.divider) }
      items.append(.item(loc("Remove from nest"), symbol: Self.leaveSym) { move(session, nil) })
    }
    return items
  }
  private func menuEntries(in env: NativeViewContext, gadgets: Bool) -> [TabMenuEntry] {
    entries(locale: env.locale, copy: env.copyWithConfirmation, gadgets: gadgets ? env.openGadgets : nil)
  }
  #if os(macOS)
    var showsHoverActions: Bool { offersPin || canArchive }
    func nativeMenu(in env: NativeViewContext, includesGadgets: Bool = true) -> NSMenu {
      MacTabMenu.menu(menuEntries(in: env, gadgets: includesGadgets), enabled: env.isEnabled)
    }
  #else
    var showsHoverActions: Bool { false }
    func nativeMenu(in env: NativeViewContext, includesGadgets: Bool = true, isCurrent: @escaping @MainActor () -> Bool) -> UIMenu {
      UIMenu(children: MobileTabMenu.elements(menuEntries(in: env, gadgets: includesGadgets), enabled: env.isEnabled, isCurrent: isCurrent))
    }
  #endif
  func paletteActions(ownerIsUnknown: Bool) -> [PagePaletteAction] {
    guard actions.deleteNestedDraft == nil else { return [] }
    let ownerWhy = ownerIsUnknown ? "Waiting for the session’s owner." : (isShared ? "Only the session’s owner can do this." : nil)
    var rows: [PagePaletteAction] = []
    func put(_ ok: Bool, _ id: String, _ title: String, _ sym: String, why: String? = nil, _ run: (@MainActor () -> Void)?) {
      if ok, let run { rows.append(.init(id, title, symbol: sym, detail: why ?? "", enabled: why == nil, run: run)) }
    }
    func put(_ id: String, _ title: String, _ sym: String, why: String? = nil, _ run: (@MainActor () -> Void)?) { put(true, id, title, sym, why: why, run) }
    put(offersNestedAgent && ownerWhy == nil, "add-sibling", "Add nested agent", "plus.square.on.square", call(actions.addNestedAgent))
    put("open-in-new-window", "Open in new window", "macwindow.badge.plus", call(actions.openInNewWindow))
    put(offersPin, session.isPinned ? "unpin" : "pin", pinTitle, "pin", why: canPin ? nil : "Unpin a session first.", togglePin)
    put("share", "Share", "person.badge.plus", why: shareUnavailableReason ?? ownerWhy, call(actions.share))
    put("fork", "Fork", "arrow.triangle.branch", why: actions.forkUnavailableReason?(session), call(actions.fork))
    put(actions.rename != nil, "rename", "Rename", "pencil", why: ownerWhy ?? (session.canRename ? nil : "Renaming is unavailable."), rename)
    put(actions.setMuted != nil, isMuted ? "unmute" : "mute", muteTitle, muteSym, why: mutedByProject ? "Unmute the project to hear from this session again." : nil, toggleMute)
    put(canUnread, showsUnread ? "mark-read" : "mark-unread", unreadTitle, unreadSym, toggleUnread)
    put(ownerWhy == nil && !session.isArchived && (actions.offersCreateAutomation?(session) ?? true), "create-automation", "Create automation", "clock.arrow.circlepath", call(actions.createAutomation))
    if ownerWhy == nil {
      if offersProjects, let move = actions.moveToProject {
        rows += projects.map { target in
          PagePaletteAction("move-to-project:existing:\(target.id)", "Move to project: \(target.name)", symbol: "folder", keywords: ["add to project"], enabled: target.id != project?.id) { move(session, target) }
        }
        put("move-to-project:new", "Add to a new project…", "folder.badge.plus", newProject)
        put(project != nil, "move-to-project:remove", "Remove from project", "folder.badge.minus", { move(session, nil) })
      }
      if offersNests, let move = actions.moveToNest {
        put(actions.canJoinNests, "move-to-nest", "Move to nest…", "square.on.square", call(actions.searchNests))
        put(session.family != nil, "remove-from-nest", "Remove from nest", "square.on.square", { move(session, nil) })
      }
    }
    put(actions.stop != nil && session.canStop, "stop", "Stop session", "stop.circle", why: ownerWhy, confirmStop)
    put(actions.setArchived != nil, session.isArchived ? "unarchive" : "archive", archiveTitle, archSym, why: ownerWhy ?? (session.canArchive ? nil : "Archiving is unavailable."), toggleArchive)
    put(actions.delete != nil && (!isShared || ownerIsUnknown), "delete", "Delete", "trash", why: ownerWhy, confirmDelete)
    put(actions.leave != nil && (isShared || ownerIsUnknown), "leave", "Leave session", Self.leaveSym, why: ownerIsUnknown ? ownerWhy : nil, confirmLeave)
    return rows
  }
}
