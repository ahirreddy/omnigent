import SwiftUI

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

  var accessibilityItems: some View {
    ForEach(accessibleActions, id: \.title) { item in
      Button(item.title, action: item.perform).disabled(!item.enabled)
    }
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

  var items: some View { SessionRowMenuItems(menu: self, includesGadgets: false) }
}
