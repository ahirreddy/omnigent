import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentStores
import OmnigentTerminalUI
import OmnigentUIComponents
import SwiftUI

// Clicked links to this server's web app open where the app shows them. The opener has one
// case per route, so a new route fails to compile here instead of opening the browser.
// swiftlint:disable cyclomatic_complexity
extension ConnectedServerView {
  func terminalTab(_ id: String, sessionID: String, terminalID: String, routes: WindowTabs)
    -> some View
  {
    let owner = session.tabs.tab(id)?.sessionID ?? sessionID
    let opener = linkOpener(from: .tab(id), in: owner)
    return TerminalTabView(
      session: session, sessionID: sessionID, terminalID: terminalID,
      showChat: { routes.showConversation(sessionID, fromTab: id) }
    )
    .environment(\.openTerminalURL, TerminalLinkOpener(opener.open))
  }

  /// Opens links to the connected server's web app (`…/c/<id>`, `?message=`, `/settings/<x>`,
  /// `/usage`) in this window, and everything else with `fallback`.
  /// - Parameters:
  ///   - fallback: The browser opener.
  ///   - openSettings: The window's Settings, for settings links.
  /// - Returns: The opener.
  func serverLinkOpener(
    _ fallback: ExternalURLOpener, openSettings: OpenSettingsDestinationAction?
  ) -> ExternalURLOpener {
    let account = connection.connectedServer?.accountId
    let baseURL = connection.connectedServer?.baseUrl
    let server = baseURL.flatMap(URL.init(string:))
    // iPhone and iPad Settings show the scene's own server.
    #if os(macOS)
      let settingsServer = baseURL
    #else
      let settingsServer: String? = nil
    #endif
    let selection = selectionBinding
    let session = session
    let focus = session.transcriptFocus
    return ExternalURLOpener { url in
      guard let server, let route = DeepLinkRoute(webURL: url, server: server) else {
        return await fallback.open(url)
      }
      switch route {
      case .home, .register:
        selection.wrappedValue = nil
      case .conversation(let sessionID):
        selection.wrappedValue = await session.showLinkedSession(sessionID)
      case .file(let sessionID, let path, let commentID):
        guard session.connection.connectedServer?.accountId == account,
          let destination = await session.showLinkedFile(path, commentID: commentID, in: sessionID)
        else { return false }
        selection.wrappedValue = destination
      case .message(let sessionID, let messageID):
        focus.focus(messageID, in: sessionID)
        selection.wrappedValue = await session.showLinkedSession(sessionID)
      case .page(let page):
        selection.wrappedValue = DeepLinkDestinations.selection(for: page)
      case .automation(let id):
        session.connection.pages?.requestedAutomationID = id
        selection.wrappedValue = .automations
      case .workflow(let id):
        session.connection.workflows?.requestedWorkflowID = id
        selection.wrappedValue = .workflows
      case .canvas(let board, let sessionID):
        session.connection.canvas?.requestedLink = CanvasLinkRequest(
          board: board, sessionID: sessionID)
        selection.wrappedValue = .canvas
      case .extensionPage(let extensionID, let route):
        selection.wrappedValue = .extensionPage(extensionID: extensionID, route: route)
      case .settings(let section):
        guard let openSettings else { return await fallback.open(url) }
        openSettings(DeepLinkDestinations.settings(section: section, server: settingsServer))
      case .approval:
        session.approvalLink = ApprovalLinkRequest(route)
      }
      return true
    }
  }
}
// swiftlint:enable cyclomatic_complexity
