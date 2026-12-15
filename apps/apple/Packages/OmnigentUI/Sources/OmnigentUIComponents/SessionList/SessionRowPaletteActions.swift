import Foundation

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
