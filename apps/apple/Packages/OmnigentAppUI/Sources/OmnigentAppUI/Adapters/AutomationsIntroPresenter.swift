import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Shows the Automations guide once per server and user, after the page's first successful
/// load, as the web does. Closing it any way marks it seen.
struct AutomationsIntroPresenter {
  let connection: ConnectionStore
  let defaults: UserDefaults
  /// The seen flag's key, or `nil` until the server and user are known.
  static func seenKey(baseURL: String?, userID: String?) -> String? {
    guard let baseURL, let userID else { return nil }
    return "omnigent.automationsIntro.v1.\(baseURL).\(userID)"
  }

  private var key: String? {
    Self.seenKey(
      baseURL: connection.connectedServer?.baseUrl, userID: connection.connectedServer?.userId)
  }

  private var isLoaded: Bool { connection.pages?.automations.value != nil }

  var shouldPresent: Bool {
    guard isLoaded, let key else { return false }
    return !defaults.bool(forKey: key)
  }

  func guide(dismiss: @escaping @MainActor () -> Void) -> AutomationsIntro {
    AutomationsIntro(
      steps: AutomationsIntro.steps(
        sessionModes: connection.pages?.offered?.automationSessionModes == true,
        sandboxes: connection.creationStore?.catalog.value?.managedSandboxes == true,
        triggers: connection.pages?.offered?.automationTriggers == true),
      appName: connection.pages?.offered?.branding?.appName ?? AppBranding.defaultAppName,
      dismiss: dismiss)
  }

  func markSeen() {
    guard let key, !defaults.bool(forKey: key) else { return }
    defaults.set(true, forKey: key)
  }
}

extension PageAdapterContent {
  /// Keep relative dates up to date only while the view is on screen.
  func minuteClock(_ date: NativeValue<Date>) {
    load("time", key: "minute") {
      while !Task.isCancelled {
        date.value = .now
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }
}
