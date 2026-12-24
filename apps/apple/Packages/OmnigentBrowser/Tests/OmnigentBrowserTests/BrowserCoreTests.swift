import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Suite("Profiles and script values")
struct ProfileAndScriptValueTests {
  @Test func storageKeysAndDataStoreIdentifiersAreStableAndDistinct() {
    let alpha = BrowserProfile.server("alpha")
    let beta = BrowserProfile.server("beta")
    #expect(alpha.storageKey == BrowserProfile.server("alpha").storageKey)
    #expect(alpha.storageKey != beta.storageKey)
    #expect(alpha.storageKey.count == 32 && alpha.storageKey.allSatisfy(\.isHexDigit))

    let id = alpha.dataStoreIdentifier
    #expect(id == BrowserProfile.server("alpha").dataStoreIdentifier)
    #expect(id != beta.dataStoreIdentifier)
    let text = id.uuidString
    #expect(text[text.index(text.startIndex, offsetBy: 14)] == "8")
  }

  @Test func scriptValueConversionAndUnsupportedTypes() throws {
    #expect(try BrowserScriptValue(foundationObject: nil) == .undefined)
    #expect(try BrowserScriptValue(foundationObject: NSNull()) == .null)
    #expect(try BrowserScriptValue(foundationObject: true) == .bool(true))
    #expect(try BrowserScriptValue(foundationObject: 1) == .number(1))
    #expect(
      try BrowserScriptValue(jsonData: Data("[1, true]".utf8)) == .array([.number(1), .bool(true)]))
    #expect(
      try BrowserScriptValue(foundationObject: ["a": [1, "x"]])
        == .object(["a": .array([.number(1), .string("x")])]))
    #expect(throws: BrowserError.unsupportedScriptResult("NSObject")) {
      try BrowserScriptValue(foundationObject: NSObject())
    }
    #expect(throws: BrowserError.self) { try BrowserScriptValue(jsonData: Data("{".utf8)) }
  }
}

@MainActor
@Suite("Pinned engine and address display")
struct PinnedEngineAndAddressTests {
  @Test func pinnedEngineOutranksPreferenceUntilUserSwitches() throws {
    let provider = FakeProvider()
    let preferences = BrowserPreferences(defaults: try isolatedDefaults(), defaultEngine: .system)
    let controller = BrowserController(
      profile: .server("a"), preferences: preferences, provider: provider, initialURL: nil,
      pinnedEngine: .chromium)
    controller.activate()
    controller.retry()
    #expect(controller.tab?.engineKind == .chromium)
    #expect(provider.requests.allSatisfy { $0 == .chromium })

    controller.switchEngine(to: .system)
    #expect(controller.pinnedEngine == nil)
    #expect(controller.tab?.engineKind == .system)
  }

  @Test func restoreStateKeepsPinnedEngineAndAgentHoldSurvivesRetry() throws {
    let state = BrowserTabRestoreState(profileID: UUID(), url: nil, engine: .chromium)
    let decoded = try JSONDecoder().decode(
      BrowserTabRestoreState.self, from: try JSONEncoder().encode(state))
    #expect(decoded.engine == .chromium)
    let legacy = Data(#"{"version":1,"id":"\#(UUID())","profileID":"\#(UUID())"}"#.utf8)
    #expect(try JSONDecoder().decode(BrowserTabRestoreState.self, from: legacy).engine == nil)

    let (environment, provider) = try makeEnvironment()
    let model = environment.makeTab(url: try testURL("https://agent.example/"))
    model.activate()
    model.setAgentControl(.idle)
    model.controller.retry()
    let tabs = try #require(provider.engines[.chromium]?.tabs)
    #expect(tabs.count == 2)
    let replacement = try #require(tabs.last?.agentInput as? RecordingAgentInput)
    #expect(replacement.holds == [true])
    model.setAgentControl(nil)
    #expect(replacement.holds == [true, false])
  }

  @Test func addressDisplayExtractsDomainAndSecurity() throws {
    let page = BrowserAddressDisplay(url: try testURL("https://www.example.com/path?q=1"))
    #expect(page.domain == "example.com" && page.isSecure)
    let local = BrowserAddressDisplay(url: try testURL("http://127.0.0.1:6767/c/abc"))
    #expect(local.domain == "127.0.0.1" && !local.isSecure)
    #expect(BrowserAddressDisplay(url: nil).isEmpty)
    #expect(BrowserAddressDisplay(url: try testURL("about:blank")).isEmpty)
    #expect(BrowserAddressDisplay(url: "data:text/html,hi").domain == "data:text/html,hi")
  }
}

@MainActor
final class RecordingTabDelegate: BrowserTabDelegate {
  var prompts: [BrowserPrompt] = []

  func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) { prompts.append(prompt) }
  func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) {}
  func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) {}
  func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) {}
  func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) {}
}

@MainActor
@Suite("External applications")
struct ExternalApplicationTests {
  @Test func onlyNonWebSchemesLeaveBrowserAndWebSchemesAreRefused() throws {
    #expect(BrowserExternalApplication.isExternal(try testURL("com-okta-authenticator:/challenge")))
    #expect(BrowserExternalApplication.isExternal(try testURL("zoommtg://join")))
    for webURL in ["https://a.example/", "http://a.example/", "file:///tmp/x", "javascript:1", "about:blank"] {
      #expect(!BrowserExternalApplication.isExternal(try testURL(webURL)), "\(webURL)")
    }

    let tab = FakeTab(kind: .chromium, profile: .ephemeral("external"), initialURL: nil)
    let delegate = RecordingTabDelegate()
    BrowserExternalApplication.request(
      try testURL("https://a.example/"), origin: nil, from: tab, delegate: delegate)
    #expect(delegate.prompts.isEmpty)
    guard case .featureUnsupported? = tab.state.lastError else {
      Issue.record("expected featureUnsupported")
      return
    }
  }

  #if os(macOS)
    @Test func externalSchemesConfirmOrReportFailures() async throws {
      SystemSideEffects.install()
      defer { SystemSideEffects.reset() }
      let delegate = RecordingTabDelegate()

      let unregisteredTab = FakeTab(kind: .chromium, profile: .ephemeral("ext"), initialURL: nil)
      BrowserExternalApplication.request(
        try testURL("omnigent-unregistered-test-scheme:x"), origin: nil, from: unregisteredTab,
        delegate: delegate)
      guard case .featureUnsupported(let feature, _)? = unregisteredTab.state.lastError else {
        Issue.record("expected featureUnsupported for unregistered scheme")
        return
      }
      #expect(feature.contains("No app opens"))

      let declineTab = FakeTab(kind: .system, profile: .ephemeral("ext"), initialURL: nil)
      BrowserExternalApplication.request(
        try testURL("mailto:owl@example.com"), origin: try testURL("https://a.example/"),
        from: declineTab, delegate: delegate)
      guard case .dialog(let confirm)? = delegate.prompts.last else {
        Issue.record("expected confirmation dialog")
        return
      }
      #expect(confirm.kind == .confirm && declineTab.state.pendingPrompts.count == 1)
      confirm.cancel()
      #expect(declineTab.state.pendingPrompts.isEmpty && declineTab.state.lastError == nil)

      SystemSideEffects.answer(opensFail: true)
      let failingTab = FakeTab(kind: .system, profile: .ephemeral("ext"), initialURL: nil)
      BrowserExternalApplication.request(
        try testURL("mailto:owl@example.com"), origin: try testURL("https://a.example/"),
        from: failingTab, delegate: delegate)
      guard case .dialog(let accept)? = delegate.prompts.last else {
        Issue.record("expected confirmation dialog")
        return
      }
      accept.accept()
      for _ in 0..<200 where failingTab.state.lastError == nil { await Task.yield() }
      guard case .engineError(_, let message)? = failingTab.state.lastError else {
        Issue.record("expected engineError on failed open")
        return
      }
      #expect(message.hasPrefix("Could not open mailto: link"))
    }
  #endif
}

@MainActor
final class FakeTab: BrowserTab {
  let engineKind: BrowserEngineKind
  let profile: BrowserProfile
  let state = BrowserTabState()
  let platformView = BrowserPlatformView(frame: .zero)
  private(set) var loads: [URL] = []
  weak var delegate: (any BrowserTabDelegate)?
  var popupPolicy = BrowserPopupPolicy.requireUserGesture
  var urlPolicy: (any BrowserURLPolicy)?
  let agentInput: any BrowserAgentInput = RecordingAgentInput()
  private(set) var commands: [String] = []
  var failure: BrowserError?
  var scriptFailure: BrowserError?
  var scriptResult = BrowserScriptValue.bool(true)
  var snapshotPNG = Data()
  var findResult = BrowserFindResult(matchFound: false, matchCount: nil, activeMatch: nil)
  private(set) var scripts: [String] = []
  var history = BrowserNavigationHistory.empty
  var restoreData: Data?
  private(set) var restoredData: Data?

  init(kind: BrowserEngineKind, profile: BrowserProfile, initialURL: URL?) {
    engineKind = kind
    self.profile = profile
    if let initialURL { load(initialURL) }
  }

  func load(_ url: URL) { loads.append(url); state.url = url }
  func goBack() { commands.append("back") }
  func goForward() { commands.append("forward") }
  func reload() { commands.append("reload") }
  func reload(ignoringCache: Bool) { commands.append(ignoringCache ? "hardReload" : "reload") }
  func stopLoading() { commands.append("stop") }
  func stopFinding() { commands.append("stopFinding") }
  func setZoomFactor(_ factor: Double) { state.zoomFactor = factor }
  func setAudioMuted(_ muted: Bool) { state.isMuted = muted }
  func close() { state.isClosed = true }
  func takeSnapshotPNG() throws(BrowserError) -> Data { snapshotPNG }
  func showDevTools() throws(BrowserError) {
    commands.append("devtools")
    if let failure { throw failure }
  }
  func printPage() throws(BrowserError) {
    commands.append("print")
    if let failure { throw failure }
  }
  func evaluateJavaScript(_ script: String) throws(BrowserError) -> BrowserScriptValue {
    scripts.append(script)
    if let scriptFailure { throw scriptFailure }
    return scriptResult
  }
  func find(_ text: String, forward: Bool, caseSensitive: Bool) throws(BrowserError) -> BrowserFindResult {
    commands.append("find \(text) \(forward ? "forward" : "backward") \(caseSensitive)")
    if let failure { throw failure }
    return findResult
  }
  var navigationHistory: BrowserNavigationHistory {
    if !history.entries.isEmpty { return history }
    guard let url = state.url else { return .empty }
    return BrowserNavigationHistory(
      entries: [BrowserNavigationEntry(url: url, title: state.title)], currentIndex: 0)
  }
  var engineRestoreData: Data? { restoreData }
  func restoreEngineState(_ data: Data) -> Bool {
    guard engineKind == .system else { return false }
    restoredData = data
    return true
  }
  func viewSourceURL() throws(BrowserError) -> URL {
    commands.append("viewSource")
    if let failure { throw failure }
    guard let url = state.url else { throw .tabNotReady }
    return url
  }
}

@MainActor
final class FakeEngine: BrowserEngine {
  let kind: BrowserEngineKind
  private(set) var tabs: [FakeTab] = []
  private(set) var removed: [(BrowserDataTypes, BrowserProfile)] = []
  private(set) var deleted: [BrowserProfile] = []

  init(kind: BrowserEngineKind) { self.kind = kind }

  func makeTab(profile: BrowserProfile, initialURL: URL?) throws(BrowserError) -> any BrowserTab {
    let tab = FakeTab(kind: kind, profile: profile, initialURL: initialURL)
    tabs.append(tab)
    return tab
  }

  func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) throws(BrowserError) {
    removed.append((types, profile))
  }

  func deleteProfileData(_ profile: BrowserProfile) throws(BrowserError) {
    deleted.append(profile)
  }
}

@MainActor
final class FakeProvider: BrowserEngineProvider {
  var failures: [BrowserEngineKind: BrowserError] = [:]
  var engines: [BrowserEngineKind: FakeEngine] = [:]
  private(set) var requests: [BrowserEngineKind] = []

  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
    failures[kind].map { .unavailable($0) } ?? .available
  }

  func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine {
    requests.append(kind)
    if let failure = failures[kind] { throw failure }
    if let engine = engines[kind] { return engine }
    let engine = FakeEngine(kind: kind)
    engines[kind] = engine
    return engine
  }
}

@MainActor
final class FakeFactory: BrowserEngineFactory {
  let kind: BrowserEngineKind
  var startError: BrowserError?
  private(set) var starts = 0

  init(kind: BrowserEngineKind) { self.kind = kind }

  func availability() -> BrowserEngineAvailability { .available }

  func start() throws(BrowserError) -> any BrowserEngine {
    starts += 1
    if let startError { throw startError }
    return FakeEngine(kind: kind)
  }
}

func isolatedDefaults() throws -> UserDefaults {
  let suite = "OmnigentBrowserTests.\(UUID().uuidString)"
  return try #require(UserDefaults(suiteName: suite))
}

func testURL(_ string: String) throws -> URL {
  try #require(URL(string: string))
}

@MainActor
@Suite("Preferences and provider")
struct PreferencesAndProviderTests {
  @Test func defaultEngineFollowsAvailabilityAndPersistsChoice() throws {
    let unavailable = BrowserEngineAvailability.unavailable(
      .engineNotBundled(.chromium, reason: "missing"))
    #expect(BrowserPreferences.defaultEngine(chromiumAvailability: unavailable) == .system)
    #if os(macOS)
      #expect(BrowserPreferences.defaultEngine(chromiumAvailability: .available) == .chromium)
    #else
      #expect(BrowserPreferences.defaultEngine(chromiumAvailability: .available) == .system)
    #endif

    let defaults = try isolatedDefaults()
    defaults.set("gecko", forKey: BrowserPreferences.engineDefaultsKey)
    let preferences = BrowserPreferences(defaults: defaults, defaultEngine: .chromium)
    #expect(preferences.storedEngine == nil && preferences.engine == .chromium)

    preferences.engine = .system
    #expect(BrowserPreferences(defaults: defaults, defaultEngine: .chromium).engine == .system)
    preferences.resetToDefault()
    #expect(preferences.engine == .chromium && preferences.storedEngine == nil)
  }

  @Test func defaultProviderOffersSystemAndIgnoresUnavailableStoredChoice() throws {
    let provider = DefaultBrowserEngineProvider()
    #expect(provider.offeredEngines == [.system])
    #expect(provider.availability(of: .system) == .available)
    #expect(throws: BrowserError.self) { try provider.engine(for: .chromium) }
    let first = try provider.engine(for: .system)
    #expect(first === (try provider.engine(for: .system)))

    let defaults = try isolatedDefaults()
    defaults.set("chromium", forKey: BrowserPreferences.engineDefaultsKey)
    let preferences = BrowserPreferences(defaults: defaults, provider: provider)
    #expect(preferences.storedEngine == nil && preferences.engine == .system)
  }

  #if os(macOS)
    @Test func registeredEngineIsCachedAndStartFailureIsSticky() throws {
      let factory = FakeFactory(kind: .chromium)
      let provider = DefaultBrowserEngineProvider(additionalEngines: [factory])
      #expect(provider.offeredEngines == [.chromium, .system])
      let first = try provider.engine(for: .chromium)
      #expect(first === (try provider.engine(for: .chromium)) && factory.starts == 1)

      let failing = FakeFactory(kind: .chromium)
      let failure = BrowserError.engineFailedToStart(.chromium, reason: "boom")
      failing.startError = failure
      let failingProvider = DefaultBrowserEngineProvider(additionalEngines: [failing])
      #expect(throws: failure) { try failingProvider.engine(for: .chromium) }
      #expect(throws: failure) { try failingProvider.engine(for: .chromium) }
      #expect(failing.starts == 1 && failingProvider.availability(of: .chromium) == .unavailable(failure))
    }
  #endif
}

@MainActor
@Suite("Controller fallback")
struct ControllerTests {
  @Test func failedEngineIsSurfacedAndExplicitSwitchPersists() throws {
    let provider = FakeProvider()
    let failure = BrowserError.engineFailedToStart(.chromium, reason: "boom")
    provider.failures[.chromium] = failure
    let preferences = BrowserPreferences(defaults: try isolatedDefaults(), defaultEngine: .chromium)
    let url = try testURL("https://example.com")
    let controller = BrowserController(
      profile: .server("a"), preferences: preferences, provider: provider, initialURL: url)
    controller.activate()

    guard case .engineUnavailable(.chromium, let error) = controller.content else {
      Issue.record("expected engineUnavailable, got \(controller.content)")
      return
    }
    #expect(error == failure && preferences.engine == .chromium && controller.tab == nil)

    controller.switchEngine(to: .system)
    let tab = try #require(controller.tab as? FakeTab)
    #expect(tab.engineKind == .system && tab.loads == [url] && preferences.storedEngine == .system)
  }

  @Test func switchingPreservesURLClosesOldTabAndActivateIsIdempotent() throws {
    let provider = FakeProvider()
    let preferences = BrowserPreferences(defaults: try isolatedDefaults(), defaultEngine: .system)
    let controller = BrowserController(
      profile: .server("a"), preferences: preferences, provider: provider,
      initialURL: try testURL("https://example.com"))
    controller.activate()
    controller.activate()
    #expect(provider.engines[.system]?.tabs.count == 1)

    let first = try #require(controller.tab as? FakeTab)
    let navigated = try testURL("https://example.org/page")
    first.load(navigated)
    controller.switchEngine(to: .chromium)
    let second = try #require(controller.tab as? FakeTab)
    #expect(first.state.isClosed && second.engineKind == .chromium && second.loads == [navigated])
  }

  @Test func addressParsing() throws {
    #expect(try BrowserController.url(fromAddressText: " example.com ").absoluteString == "https://example.com")
    #expect(try BrowserController.url(fromAddressText: "http://localhost:8080").absoluteString == "http://localhost:8080")
    #expect(throws: BrowserError.invalidURL("two words")) { try BrowserController.url(fromAddressText: "two words") }
    #expect(throws: BrowserError.invalidURL("")) { try BrowserController.url(fromAddressText: "") }
  }
}
