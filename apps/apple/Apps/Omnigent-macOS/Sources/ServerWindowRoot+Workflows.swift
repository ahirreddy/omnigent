import Foundation
import OmnigentAppUI
import OmnigentBrowser
import OmnigentDesktop
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

extension ServerWindowRoot {
  static func workflow(_ id: String, in session: ServerSession) -> SidebarDestination {
    session.connection.workflows?.requestedWorkflowID = id
    return .workflows
  }
  static func openInvite(_ invite: String, server: URL?, in session: ServerSession) {
    if let server, let link = SceneLinkPlan.inviteLink(server: server, invite: invite) {
      session.signIn.openInvite(link)
    }
  }
  static func find(_ page: BrowserTabModel) -> ServerWindowActions.Find {
    ServerWindowActions.Find(
      show: { page.findSeedingSelection() },
      next: { Task { await page.findNext(forward: true) } },
      previous: { Task { await page.findNext(forward: false) } },
      useSelection: { Task { await page.useSelectionForFind() } })
  }
  static func find(_ table: DataTableFindActions) -> ServerWindowActions.Find {
    ServerWindowActions.Find(
      show: { table.show() }, next: { table.next() }, previous: { table.previous() })
  }
  static func zoom(_ page: BrowserTabModel) -> ServerWindowActions.Zoom {
    ServerWindowActions.Zoom(
      reset: { page.resetZoom() }, zoomIn: { page.zoomIn() }, zoomOut: { page.zoomOut() })
  }
}
