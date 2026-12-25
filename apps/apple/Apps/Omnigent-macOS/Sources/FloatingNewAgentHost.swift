import AppKit
import OmnigentAppUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

@MainActor
final class FloatingNewAgentHost {
  private let desktop: DesktopController
  private let browser: BrowserEnvironment
  private let theme: ThemePreferences
  private let panel = FloatingPanelController()
  private var supporting: [UUID: ConnectionStore] = [:]
  private var focusOrder: [UUID] = []
  private weak var shown: ConnectionStore?
  private var settings: [UUID: SettingsNavigator] = [:]

  init(desktop: DesktopController, theme: ThemePreferences, browser: BrowserEnvironment) {
    (self.browser, self.desktop, self.theme) = (browser, desktop, theme)
    desktop.floatingPanelShortcut.onPress = { [weak self] in self?.show() }
  }
  func announce(window: UUID, connection: ConnectionStore?, settings: SettingsNavigator? = nil) {
    (supporting[window], self.settings[window]) = (connection, connection == nil ? nil : settings)
    if connection == nil { focusOrder.removeAll { $0 == window } }
    desktop.floatingPanelShortcut.isAvailable = !supporting.isEmpty
    if let shown, !supporting.values.contains(where: { $0 === shown }) { closePanel() }
  }
  func focused(_ window: UUID) {
    guard supporting[window] != nil else { return }
    focusOrder.removeAll { $0 == window }
    focusOrder.append(window)
  }
  func closed(_ window: UUID) { announce(window: window, connection: nil) }
  var target: ConnectionStore? { targetWindow.flatMap { supporting[$0] } }
  private var targetWindow: UUID? {
    focusOrder.reversed().first { supporting[$0] != nil } ?? supporting.keys.first
  }
  private func openSettings(_ destination: SettingsDestination) {
    guard let window = targetWindow, let navigator = settings[window] else {
      desktop.router.showSettings()
      return
    }
    navigator.open(destination)
    desktop.router.showSettings(in: window)
  }
  func show() {
    guard let connection = target else { return }
    if shown !== connection {
      let pane = content(connection)
      panel.replaceContent(pane)
      panel.show { pane }
    } else {
      panel.show { content(connection) }
    }
    shown = connection
  }
  private func closePanel() {
    panel.hide()
    shown = nil
    panel.replaceContent(NSView())
  }
  private func content(_ connection: ConnectionStore) -> NSView {
    let composer = FloatingNewAgentView(
      connection: connection,
      claimsEscape: { [weak self] in self?.panel.contentClaimsEscape = $0 },
      opened: { [weak self, weak connection] sessionID in
        if let self, let connection { self.launched(sessionID, on: connection) }
      })
    let pane = FloatingComposerPane(frame: .zero)
    var context = NativeViewContext(view: pane)
    context.useThisMachine = desktop.localServer.useThisMachine
    context.remoteHostLaunching(
      available: desktop.localServer.capability.isAvailable, browser: browser)
    context.openSettingsAt = OpenSettingsDestinationAction { [weak self] in self?.openSettings($0) }
    pane.show(composer, theme: theme, context: context)
    return pane
  }
  private func launched(_ sessionID: String, on connection: ConnectionStore) {
    if let url = connection.supervisedServerURL.flatMap(URL.init(string:)) {
      desktop.router.openBehind(.conversation(sessionID: sessionID), onServer: url)
    } else {
      desktop.onIssue(.routingFailed("the panel's session \(sessionID) has no server to open on"))
    }
    panel.hide()
    panel.replaceContent(content(connection))
  }
}

private final class FloatingComposerPane: NativeSlot {
  private let appearanceSettings = NativeObservation()
  func show(_ composer: FloatingNewAgentView, theme: ThemePreferences, context: NativeViewContext) {
    appearanceSettings.observe { [weak self] in
      guard let self else { return }
      var values = context
      values.resolveAppearance(of: self)
      values.appearanceSettings(theme)
      values.apply(theme)
      if let content {
        composer.update(content, in: values)
      } else {
        content = composer.makeView(in: values)
      }
    }
  }
}
