import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import Testing
import UIKit

@testable import Omnigent

@MainActor
struct AppConnectionTests {
  @Test func reconnectVersionAndRustCoreDiscovery() async throws {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let delegate = try #require(scene.delegate as? PhoneSceneDelegate)
    let window = try #require(delegate.window)
    let controller = try #require(window.rootViewController)
    delegate.attach(to: scene)
    let store = ConnectionStore(
      transport: FakeHttpTransport(routes: [
        "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth)
      ]))
    await store.discover(serverURL: "http://127.0.0.1:6767")
    let discovery = try #require(store.discovery, "state: \(store.state)")
    let info = Bundle.main
    let redirect = info.object(forInfoDictionaryKey: "DatabricksOAuthRedirectURL") as? String
    #if DEBUG
      let wantRedirect = "http://localhost"
    #else
      let wantRedirect = "https://login.databricks.com/mobile-redirect"
    #endif
    let color = UIColor.adaptive(light: .white, dark: .black)
    let (light, dark) = await Task.detached {
      (
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)),
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
      )
    }.value
    #expect(
      delegate.window === window && delegate.window?.rootViewController === controller
        && !coreVersion().isEmpty && discovery.serverName == "Local Omnigent"
        && discovery.authMode == .unauthenticated
        && info.object(forInfoDictionaryKey: "DatabricksOAuthClientID") as? String == "omnigent"
        && redirect == wantRedirect && light == .white && dark == .black)
  }
}
