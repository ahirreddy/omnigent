import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import Testing
import UIKit

@testable import Omnigent

@MainActor
struct AppConnectionTests {
  @Test func reconnectPreservesTheExistingWorkspace() throws {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let delegate = try #require(scene.delegate as? PhoneSceneDelegate)
    let window = try #require(delegate.window)
    let controller = try #require(window.rootViewController)
    delegate.attach(to: scene)
    #expect(delegate.window === window)
    #expect(delegate.window?.rootViewController === controller)
  }

  @Test func coreReportsVersion() {
    #expect(!coreVersion().isEmpty)
  }

  @Test func storeDiscoversThroughRustCore() async throws {
    let store = ConnectionStore(
      transport: FakeHttpTransport(routes: [
        "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth)
      ])
    )

    await store.discover(serverURL: "http://127.0.0.1:6767")

    let discovery = try #require(store.discovery, "state: \(store.state)")
    #expect(discovery.serverName == "Local Omnigent")
    #expect(discovery.authMode == .unauthenticated)
  }
}

/// Dev builds use the loopback redirect because their signing teams are not listed on the HTTPS
/// associated domain; Release keeps the HTTPS redirect.
struct DatabricksRedirectTests {
  @Test func redirectMatchesTheBuildConfiguration() {
    let info = Bundle.main
    #expect(info.object(forInfoDictionaryKey: "DatabricksOAuthClientID") as? String == "omnigent")
    let redirect = info.object(forInfoDictionaryKey: "DatabricksOAuthRedirectURL") as? String
    #if DEBUG
      #expect(redirect == "http://localhost")
    #else
      #expect(redirect == "https://login.databricks.com/mobile-redirect")
    #endif
  }
}

@MainActor
struct WindowTintTests {
  /// UIKit can resolve the window's tint on a background thread.
  @Test func adaptiveColorResolvesOffTheMainThread() async {
    let color = UIColor.adaptive(light: .white, dark: .black)
    let (light, dark) = await Task.detached {
      (
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)),
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
      )
    }.value
    #expect(light == .white)
    #expect(dark == .black)
  }
}
