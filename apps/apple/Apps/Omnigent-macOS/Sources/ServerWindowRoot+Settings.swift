import Foundation
import OmnigentAppUI
import OmnigentDesktop
import OmnigentStores
import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

extension ServerWindowRoot {
  func settingsPage(_ settings: SettingsNavigator) -> AppSettingsView {
    #if OMNIGENT_CHROMIUM
      AppSettingsView(services: services, updater: updater, navigator: settings)
    #else
      AppSettingsView(services: services, navigator: settings)
    #endif
  }
  static func windowPage(_ settings: SettingsNavigator) -> WindowSettingsPage {
    WindowSettingsPage(
      isShown: { settings.isPresented },
      setShown: { if $0 { settings.open() } else { settings.close() } })
  }
  static func leavesSettings(_ route: OmnigentDesktop.DeepLinkRoute) -> Bool {
    if case .settings = route { return false }
    return true
  }
  func follow(
    _ route: OmnigentDesktop.DeepLinkRoute, in session: ServerSession, settings: SettingsNavigator
  ) {
    if Self.leavesSettings(route) { settings.close() }
    apply(route, in: session, openSettingsAt: .settingsPage(settings))
  }
  static func itemPage(_ route: OmnigentDesktop.DeepLinkRoute, in session: ServerSession)
    -> SidebarDestination?
  {
    switch route {
    case .automation(let id): return automation(id, in: session)
    case .workflow(let id): return workflow(id, in: session)
    case .canvas(let board, let sessionID):
      session.connection.canvas?.requestedLink = CanvasLinkRequest(
        board: board, sessionID: sessionID)
      return .canvas
    default: return nil
    }
  }
}
