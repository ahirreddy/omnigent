import Foundation

extension SidebarView {
  func deleteSelection() {
    guard !isBulkSelecting, let id = selection?.sessionID, let session = current(id),
      session.canArchive, let setArchived = actions.sessions.setArchived
    else { return }
    setArchived(session, !session.isArchived)
  }

  func composing(in project: SessionProject) -> Bool {
    selection == .newSession && state.composingFolderID == project.id
  }

  func opensBoard(_ project: SessionProject) -> Bool {
    allowsProjectBoards && !project.isPlaceholder
  }
}
