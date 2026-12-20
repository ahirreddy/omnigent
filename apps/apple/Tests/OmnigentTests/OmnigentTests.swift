import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import Testing
import UIKit

@testable import Omnigent

@MainActor
struct AppConnectionTests {
  @Test func pairedWorkspaceControlsRemainTappableDuringRetry() throws {
    var retries = 0
    var disconnects = 0
    let context = NativeViewContext()
    let status = MacWorkspaceStatus(
      in: context, retry: { retries += 1 }, disconnect: { disconnects += 1 })
    status.frame = CGRect(x: 0, y: 0, width: 320, height: 520)
    var pending: [UIView] = [status]
    var controls: [String: UIButton] = [:]
    while let view = pending.popLast() {
      if let button = view as? UIButton, let id = button.accessibilityIdentifier {
        controls[id] = button
      }
      pending.append(contentsOf: view.subviews)
    }
    let retry = try #require(controls["paired-workspace-retry"])
    let disconnect = try #require(controls["paired-workspace-disconnect"])
    let server = "https://server.example"
    let error = SignInError(category: .transport, message: "Connection timed out.")
    for phase in [
      SignInPhase.discovering(serverUrl: server), .connecting(baseUrl: server),
      .failed(serverUrl: server, error: error), .discovering(serverUrl: server),
    ] {
      status.update(phase, in: context)
      status.layoutIfNeeded()
      for button in [retry, disconnect] {
        let frame = button.convert(button.bounds, to: status)
        #expect(button.isEnabled && frame.height >= 44 && status.bounds.contains(frame))
        let hit = status.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
        #expect(hit?.isDescendant(of: button) == true)
      }
      retry.sendActions(for: .primaryActionTriggered)
    }
    disconnect.sendActions(for: .primaryActionTriggered)
    #expect(retries == 4 && disconnects == 1)
  }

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

/// Dev builds are signed by teams that the HTTPS redirect's associated domain doesn't list, so
/// Debug signs in to Databricks through the loopback redirect; Release keeps the HTTPS one.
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
  /// UIKit can resolve the window’s tint on a background thread.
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

  /// Opening the share sheet encodes the host's traits, tint included, for its scene on a
  /// background queue; encoding a dynamic color calls its provider there.
  @Test func adaptiveColorEncodesOffTheMainThread() async throws {
    let color = UIColor.adaptive(light: .white, dark: .black)
    let data = try await Task.detached {
      try NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true)
    }.value
    #expect(!data.isEmpty)
  }
}
