import Foundation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentTestSupport
import Testing

// Shared by OmnigentMacTests (Developer ID host, OMNIGENT_CHROMIUM) and
// OmnigentMacAppStoreTests (App Store host). Each runs inside its own edition's app.
#if OMNIGENT_CHROMIUM
  import OmnigentBrowserChromium
  import OmnigentWebLayer
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

@MainActor
struct AppConnectionTests {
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
    #expect(store.isConnected)
    #expect(discovery.serverName == "Local Omnigent")
    #expect(discovery.authMode == .unauthenticated)
  }
}

@MainActor
struct EditionTests {
  @Test func editionMatchesBuild() {
    #if OMNIGENT_CHROMIUM
      #expect(AppEdition.current == .developerID)
    #else
      #expect(AppEdition.current == .appStore)
    #endif
  }

  @Test func offersOnlyTheEditionsEngines() throws {
    let provider = AppEdition.makeBrowserProvider()
    #if OMNIGENT_CHROMIUM
      #expect(provider.offeredEngines == [.chromium, .system])
      // The host app embeds CEF and its helpers, so Chromium is startable and the default.
      #expect(provider.availability(of: .chromium) == .available)
    #else
      #expect(provider.offeredEngines == [.system])
      #expect(!provider.availability(of: .chromium).isAvailable)
    #endif
    let defaults = try isolatedDefaults()
    defaults.set("chromium", forKey: BrowserPreferences.engineDefaultsKey)
    let preferences = BrowserPreferences(defaults: defaults, provider: provider)
    #if OMNIGENT_CHROMIUM
      #expect(preferences.defaultEngine == .chromium)
      #expect(preferences.engine == .chromium)
    #else
      #expect(preferences.defaultEngine == .system)
      // A stored Chromium choice never applies to a build without it.
      #expect(preferences.engine == .system)
    #endif
  }

  #if OMNIGENT_CHROMIUM
    @Test func bundledHostStartsForAnEphemeralTab() async throws {
      let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
      defer {
        do { try FileManager.default.removeItem(at: cache) }
        catch { Issue.record(error) }
      }
      var configuration = ChromiumConfiguration.standard()
      configuration.session.rootCacheURL = cache
      let engine = try ChromiumBrowserEngine.start(configuration: configuration)
      defer { engine.session.shutdown() }

      let tab = engine.makeTab(profile: .ephemeral("hosted-test"), initialURL: nil)
      defer { tab.close() }
      try await engine.session.waitUntilReady()
      #expect(engine.hostVersion?.isEmpty == false)
      let surface = try #require(tab.platformView as? WebLayerView)
      let deadline = ContinuousClock.now + .seconds(10)
      while surface.webView.status != .live && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(surface.webView.status == .live)
    }
  #endif

  @Test func sandboxMatchesEdition() {
    let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    #if OMNIGENT_CHROMIUM
      #expect(!sandboxed)
    #else
      #expect(sandboxed)
    #endif
  }

  @Test func managedPreferenceDomains() throws {
    let bundleID = try #require(Bundle.main.bundleIdentifier)
    let domains = ManagedPreferences.domains(for: .main)
    #if OMNIGENT_CHROMIUM
      #expect(domains.first == bundleID)
      #expect(domains.contains("ai.omnigent.mac"))
      #expect(domains.contains("ai.omnigent.desktop"))
    #else
      #expect(bundleID.hasPrefix("ai.omnigent.mac.appstore"))
      #expect(domains == [bundleID])
    #endif
  }

  @Test func browserTabsKeepPagesUntilClosed() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let host = scratch.services.browserTabs
    let serverURL = try #require(URL(string: "http://127.0.0.1:6767/workspace"))
    let page = host.makePage(url: serverURL)
    #expect(page.state != nil)
    #expect(host.status(of: page.id) != nil)
    let closed = try #require(try host.close(page.id))
    let state = try JSONDecoder().decode(BrowserTabRestoreState.self, from: closed)
    #expect(state.id == page.id)
    #expect(host.status(of: page.id) == nil)
    #expect(try host.close(page.id) == nil)
  }
}

@MainActor
struct RecentServersTests {
  @Test func recordsMostRecentFirstWithoutDuplicates() throws {
    let defaults = try isolatedDefaults()
    let recents = RecentServers(defaults: defaults)
    let first = try #require(URL(string: "http://127.0.0.1:6767"))
    let second = try #require(URL(string: "https://omnigent.example.com"))
    recents.record(first)
    recents.record(second)
    recents.record(first)
    #expect(recents.urls == [first, second])
    #expect(RecentServers(defaults: defaults).urls == [first, second])
  }

  @Test func keepsAtMostTheLimit() throws {
    let recents = RecentServers(defaults: try isolatedDefaults())
    for port in 0..<(RecentServers.limit + 3) {
      recents.record(try #require(URL(string: "http://127.0.0.1:\(7000 + port)")))
    }
    #expect(recents.urls.count == RecentServers.limit)
    #expect(recents.urls.first?.port == 7000 + RecentServers.limit + 2)
  }

  @Test func reportsStoredEntriesThatAreNotURLs() throws {
    let defaults = try isolatedDefaults()
    defaults.set(["http://127.0.0.1:6767", "not a url"], forKey: RecentServers.defaultsKey)
    let recents = RecentServers(defaults: defaults)
    #expect(recents.urls.map(\.absoluteString) == ["http://127.0.0.1:6767"])
    #expect(recents.rejectedEntries == ["not a url"])
  }

  @Test func knownServersIncludeRecentsAndDefault() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let desktop = scratch.desktop
    let recent = try #require(URL(string: "http://127.0.0.1:6767"))
    let preferred = try #require(URL(string: "https://omnigent.example.com"))
    services.recentServers.record(recent)
    desktop.preferences.defaultServerURL = preferred
    #expect(services.knownServers() == [preferred, recent])
  }
}

private func isolatedDefaults() throws -> UserDefaults {
  let suite = "OmnigentMacTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defaults.removePersistentDomain(forName: suite)
  return defaults
}
