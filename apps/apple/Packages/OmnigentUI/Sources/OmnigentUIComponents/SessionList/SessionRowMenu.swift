import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct SessionRowMenu {
  let session: SessionSummary
  let isUnread: Bool
  let isShared: Bool
  let pinLimitReached: Bool
  let projects: [SessionProject]
  let actions: SessionListActions
  let rename: @MainActor () -> Void
  let confirmDelete: @MainActor () -> Void
  let confirmLeave: @MainActor () -> Void
  let confirmStop: @MainActor () -> Void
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
  var offersPin: Bool { actions.setPinned != nil && session.canPin && !session.isArchived }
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
    guard let setPinned = actions.setPinned, offersPin, session.isPinned || !pinLimitReached else {
      return
    }
    setPinned(session, !session.isPinned)
  }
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
      items.append(.init(title: String(localized: "Rename"), perform: rename))
    }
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
  private func text(_ key: String.LocalizationValue, _ locale: Locale) -> String {
    String(localized: key, locale: locale)
  }
  func entries(locale: Locale, copy: CopyAction, gadgets: OpenGadgetsAction?) -> [Entry] {
    primaryEntries(locale: locale) + activityEntries + placementEntries(locale: locale) + [.divider]
      + managementEntries(locale: locale) + [.divider]
      + openingEntries(locale: locale, copy: copy, gadgets: gadgets)
  }
  private func primaryEntries(locale: Locale) -> [Entry] {
    var items: [Entry] = []
    if let delete = actions.deleteNestedDraft {
      items.add(text("Delete Draft", locale), "trash", destructive: true) { delete(session) }
    }
    if offersNestedAgent, let add = actions.addNestedAgent {
      items.add(text("Add nested agent", locale), "plus.square.on.square") { add(session) }
      items.append(.divider)
    }
    if offersPin {
      let canPin = session.isPinned || !pinLimitReached
      items.add(
        session.isPinned ? "Unpin" : "Pin", session.isPinned ? "pin.slash" : "pin", enabled: canPin,
        help: canPin ? nil : text("Unpin a session first", locale), perform: togglePin)
    }
    if let share = actions.share, !isShared {
      items.add(
        "Share", "person.badge.plus", enabled: shareUnavailableReason == nil,
        reason: shareUnavailableReason
      ) { share(session) }
    }
    if let fork = actions.fork {
      let reason = actions.forkUnavailableReason?(session)
      items.add("Fork", "arrow.triangle.branch", enabled: reason == nil, reason: reason) {
        fork(session)
      }
    }
    if let create = actions.createAutomation, !isShared, !session.isArchived,
      actions.offersCreateAutomation?(session) ?? true
    {
      items.add(text("Create automation", locale), "clock.arrow.circlepath") { create(session) }
    }
    if actions.rename != nil, session.canRename {
      items.add(text("Rename…", locale), "pencil", perform: rename)
    }
    return items
  }
  private var activityEntries: [Entry] {
    var items: [Entry] = []
    if let mute = actions.setMuted {
      items.add(muteTitle, isMuted ? "bell" : "bell.slash", enabled: !mutedByProject) {
        mute(session, !session.isMuted)
      }
    }
    if let unread = actions.setUnread, showsUnread || !isMuted {
      let read = showsUnread
      items.add(read ? "Mark as read" : "Mark as unread", read ? "envelope.open" : "envelope.badge")
      { unread(session, !read) }
    }
    return items
  }
  private func placementEntries(locale: Locale) -> [Entry] {
    var items: [Entry] = []
    if offersNests, let move = actions.moveToNest {
      items.sub(text("Move session", locale), "folder") {
        (offersProjects
          ? [.submenu(text("Projects", locale), "folder") { projectEntries(locale: locale) }] : [])
          + [
            .submenu(text("Nests", locale), "square.on.square") {
              nestEntries(locale: locale, move: move)
            }
          ]
      }
    } else if offersProjects {
      items.sub(project == nil ? "Add to project" : "Move session", "folder") {
        projectEntries(locale: locale)
      }
    }
    if let reorder = move() {
      items.sub("Reorder", "arrow.up.arrow.down") {
        let rows = reorder.rows()
        return ProjectMove.allCases.map { position in
          let moved = rows.moved(session.id, position)
          return .action(position.title, enabled: !moved.isEmpty) { reorder.save(moved) }
        }
      }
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
      items.add(text("New project…", locale), "folder.badge.plus", perform: newProject)
    }
    if project != nil {
      items.append(.divider)
      items.add(text("Remove from project", locale)) { move(session, nil) }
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
      if items.isEmpty { items.append(.label(text("No other nests", locale))) }
      if let search = actions.searchNests {
        items.append(.divider)
        items.add(text("Search Nests…", locale), "magnifyingglass") { search(session) }
      }
    }
    if session.family != nil {
      if actions.canJoinNests { items.append(.divider) }
      items.add(text("Remove from nest", locale), "rectangle.portrait.and.arrow.right") {
        move(session, nil)
      }
    }
    return items
  }
  private func managementEntries(locale: Locale) -> [Entry] {
    var items: [Entry] = []
    if actions.stop != nil, session.canStop {
      items.add(
        text("Stop session", locale), "stop.circle", enabled: !isShared,
        help: isShared ? text("Only the owner can stop this session", locale) : nil,
        perform: confirmStop)
    }
    if let archive = actions.setArchived, session.canArchive {
      items.add(
        session.isArchived ? "Unarchive" : "Archive",
        session.isArchived ? "tray.and.arrow.up" : "archivebox"
      ) { archive(session, !session.isArchived) }
    }
    if actions.delete != nil, !isShared {
      items.add(text("Delete…", locale), "trash", destructive: true, perform: confirmDelete)
    }
    if actions.leave != nil, isShared {
      items.add(
        text("Leave session…", locale), "rectangle.portrait.and.arrow.right", destructive: true,
        perform: confirmLeave)
    }
    return items
  }
  private func openingEntries(locale: Locale, copy: CopyAction, gadgets: OpenGadgetsAction?)
    -> [Entry]
  {
    var items: [Entry] = []
    if let open = actions.openInNewWindow {
      items.add(text("Open in New Window", locale), "macwindow.badge.plus") { open(session) }
    }
    let grids = actions.gridTargetsForMenu?() ?? actions.gridTargets
    if let open = actions.openInGrid, !session.isArchived, !grids.isEmpty,
      !grids.contains(where: { $0.id == session.id })
    {
      items.sub(text("Open in Grid", locale), "square.grid.2x2") {
        grids.map { target in
          .submenu(target.title) {
            TabPaneEdge.allCases.map { edge in
              .action(text("Split \(edge.label)", locale)) { open(session.id, target.id, edge) }
            }
          }
        }
      }
    }
    if let split = actions.openInSplit, !session.isArchived {
      items.add(text("Open in Split View", locale), "rectangle.split.2x1") { split(session) }
    }
    if let url = actions.webURL?(session) {
      items.add("Copy Link", "link") { copy(url.absoluteString, confirmation: "Link copied") }
    }
    items.add("Copy Session ID", "number") { copy(session.id, confirmation: "Session ID copied") }
    if let gadgets {
      items.add(text("Session Gadgets…", locale), "rectangle.3.group") { gadgets(session.id) }
    }
    return items
  }
  #if os(macOS)
    var showsHoverActions: Bool { offersPin || (actions.setArchived != nil && session.canArchive) }
    func nativeMenu(in environment: NativeViewContext, includesGadgets: Bool = true) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      Self.append(
        entries(
          locale: environment.locale, copy: environment.copyWithConfirmation,
          gadgets: includesGadgets ? environment.openGadgets : nil), to: menu,
        enabled: environment.isEnabled)
      return menu
    }
    private static func append(_ entries: [Entry], to menu: NSMenu, enabled: Bool) {
      for entry in entries {
        switch entry {
        case .divider: menu.addItem(.separator())
        case .label(let title):
          menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        case .submenu(let title, let symbol, let children):
          append(
            children(), to: menu.sidebarSubmenu(title, symbol: symbol, enabled: enabled),
            enabled: enabled)
        case .action(
          let title, let symbol, let available, let reason, let help, let destructive, let perform):
          let item = menu.sidebarAction(
            title, symbol: symbol, enabled: enabled && available, destructive: destructive,
            perform: perform)
          (item.subtitle, item.toolTip) = (reason, help ?? reason)
        }
      }
    }
  #else
    var showsHoverActions: Bool { false }
    func nativeMenu(
      in environment: NativeViewContext, includesGadgets: Bool = true,
      isCurrent: @escaping @MainActor () -> Bool
    ) -> UIMenu {
      UIMenu(
        children: Self.groups(
          entries(
            locale: environment.locale, copy: environment.copyWithConfirmation,
            gadgets: includesGadgets ? environment.openGadgets : nil),
          enabled: environment.isEnabled, isCurrent: isCurrent))
    }
    private static func groups(
      _ entries: [Entry], enabled: Bool, isCurrent: @escaping @MainActor () -> Bool
    ) -> [UIMenuElement] {
      var (groups, section) = ([UIMenuElement](), [UIMenuElement]())
      func flush() {
        guard !section.isEmpty else { return }
        groups.append(UIMenu(options: .displayInline, children: section))
        section.removeAll(keepingCapacity: true)
      }
      for entry in entries {
        switch entry {
        case .divider: flush()
        case .label(let title):
          section.append(UIAction(title: title, attributes: .disabled) { _ in })
        case .submenu(let title, let symbol, let children):
          section.append(
            UIMenu(
              title: title, image: symbol.flatMap { UIImage(systemName: $0) },
              children: Self.groups(children(), enabled: enabled, isCurrent: isCurrent)))
        case .action(
          let title, let symbol, let available, let reason, let help, let destructive, let perform):
          var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
          if !enabled || !available { attributes.insert(.disabled) }
          let action = UIAction(
            title: title, image: symbol.flatMap { UIImage(systemName: $0) }, attributes: attributes
          ) { _ in if isCurrent() { perform() } }
          action.subtitle = reason ?? help
          section.append(action)
        }
      }
      flush()
      return groups
    }
  #endif
  func paletteActions(ownerIsUnknown: Bool) -> [PagePaletteAction] {
    guard actions.deleteNestedDraft == nil else { return [] }
    let ownerReason =
      ownerIsUnknown
      ? "Waiting for the session’s owner."
      : (isShared ? "Only the session’s owner can do this." : nil)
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
        ownerReason ?? (session.canRename ? nil : "Renaming is unavailable."), rename)
    }
    if let mute = actions.setMuted {
      rows.offer(
        isMuted ? "unmute" : "mute", muteTitle, isMuted ? "bell" : "bell.slash",
        mutedByProject ? "Unmute the project to hear from this session again." : nil
      ) { mute(session, !session.isMuted) }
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
    if actions.stop != nil, session.canStop {
      rows.offer("stop", "Stop session", "stop.circle", ownerReason, confirmStop)
    }
    if let archive = actions.setArchived {
      rows.offer(
        session.isArchived ? "unarchive" : "archive", session.isArchived ? "Unarchive" : "Archive",
        session.isArchived ? "tray.and.arrow.up" : "archivebox",
        ownerReason ?? (session.canArchive ? nil : "Archiving is unavailable.")
      ) { archive(session, !session.isArchived) }
    }
    if actions.delete != nil, !isShared || ownerIsUnknown {
      rows.offer("delete", "Delete", "trash", ownerReason, confirmDelete)
    }
    if actions.leave != nil, isShared || ownerIsUnknown {
      rows.offer(
        "leave", "Leave session", "rectangle.portrait.and.arrow.right",
        ownerIsUnknown ? ownerReason : nil, confirmLeave)
    }
    return rows
  }
  private var filingActions: [PagePaletteAction] {
    var rows: [PagePaletteAction] = []
    if offersProjects, let move = actions.moveToProject {
      rows += projects.map { target in
        PagePaletteAction(
          "move-to-project:existing:\(target.id)", "Move to project: \(target.name)",
          symbol: "folder", keywords: ["add to project"], enabled: target.id != project?.id
        ) { move(session, target) }
      }
      if let newProject {
        rows.offer(
          "move-to-project:new", "Add to a new project…", "folder.badge.plus", nil, newProject)
      }
      if project != nil {
        rows.offer("move-to-project:remove", "Remove from project", "folder.badge.minus") {
          move(session, nil)
        }
      }
    }
    if offersNests, let move = actions.moveToNest {
      if actions.canJoinNests, let search = actions.searchNests {
        rows.offer("move-to-nest", "Move to nest…", "square.on.square") { search(session) }
      }
      if session.family != nil {
        rows.offer("remove-from-nest", "Remove from nest", "square.on.square") {
          move(session, nil)
        }
      }
    }
    return rows
  }
}
extension Array where Element == SessionRowMenu.Entry {
  fileprivate mutating func add(
    _ title: String, _ symbol: String? = nil, enabled: Bool = true, reason: String? = nil,
    help: String? = nil, destructive: Bool = false, perform: @escaping @MainActor () -> Void
  ) {
    append(
      .action(
        title, symbol, enabled: enabled, reason: reason, help: help, destructive: destructive,
        perform: perform))
  }
  fileprivate mutating func sub(
    _ title: String, _ symbol: String? = nil, children: @escaping @MainActor () -> [Element]
  ) { append(.submenu(title, symbol, children: children)) }
}
extension Array where Element == PagePaletteAction {
  fileprivate mutating func offer(
    _ id: String, _ title: String, _ symbol: String, _ reason: String? = nil,
    _ run: @escaping @MainActor () -> Void
  ) {
    append(
      PagePaletteAction(
        id, title, symbol: symbol, detail: reason ?? "", enabled: reason == nil, run: run))
  }
}
