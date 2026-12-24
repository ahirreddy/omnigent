import CoreGraphics
import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension BrowserPrompt {
  func payload<Prompt>(_ type: Prompt.Type = Prompt.self) -> Prompt? {
    Mirror(reflecting: self).children.first?.value as? Prompt
  }
}
extension BrowserError {
  var tag: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }
}
@MainActor
final class RecordingAgentInput: BrowserAgentInput {
  var isRendererDirect: Bool { true }
  var needsHostWindow = false
  var preparedViewport: CGSize?
  var holds: [Bool] = []
  var clicks: [CGPoint] = []
  var inserted: [String] = []
  var presses: [(BrowserAgentKey, BrowserAgentModifiers)] = []
  var scrolls: [Double] = []
  var onClick: (() -> Void)?
  func prepareForAgent(viewport: CGSize) { preparedViewport = viewport }
  func holdForAgent(_ held: Bool) { holds.append(held) }
  func click(at point: CGPoint, clickCount: Int) {
    clicks.append(point)
    onClick?()
  }
  func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) { scrolls.append(deltaY) }
  func insertText(_ text: String) { inserted.append(text) }
  func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) {
    presses.append((key, modifiers))
  }
}
@MainActor
final class RecordingTabDelegate: BrowserTabDelegate {
  var requested: [BrowserPrompt] = []
  var cancelled: [BrowserPrompt] = []
  var opened: [BrowserPopup] = []
  var blocked: [BrowserBlockedPopup] = []
  var started: [BrowserDownload] = []
  var onPrompt: (BrowserPrompt) -> Void = { _ in }
  func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) {
    requested.append(prompt)
    onPrompt(prompt)
  }
  func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) { cancelled.append(prompt) }
  func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) { opened.append(popup) }
  func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) { blocked.append(popup) }
  func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) { started.append(download) }
  func last<Prompt>(_ type: Prompt.Type = Prompt.self) throws -> Prompt {
    try #require(requested.last?.payload(type))
  }
}
struct RefusingPolicy: BrowserURLPolicy {
  let host: String
  var rules: BrowserURLRules { BrowserURLRules() }
  func evaluate(_ url: URL) -> BrowserURLDecision { url.host == host ? .deny("not here") : .allow }
}
@MainActor
final class FakeTab: BrowserTab {
  let engineKind: BrowserEngineKind
  let profile: BrowserProfile
  let state = BrowserTabState()
  let platformView = BrowserPlatformView(frame: .zero)
  let recorder = RecordingAgentInput()
  var agentInput: any BrowserAgentInput { recorder }
  weak var delegate: (any BrowserTabDelegate)?
  var popupPolicy: BrowserPopupPolicy
  var urlPolicy: (any BrowserURLPolicy)?
  var loads: [URL] = []
  var commands: [String] = []
  var scripts: [String] = []
  var failure: BrowserError?
  var scriptResult = BrowserScriptValue.bool(true)
  var findResult = BrowserFindResult(matchFound: false, matchCount: nil, activeMatch: nil)
  var history = BrowserNavigationHistory.empty
  var restoredData: Data?
  let agentMode: Bool
  var pageNotReady = false
  var respond: ((String) throws(BrowserError) -> BrowserScriptValue)?
  init(
    kind: BrowserEngineKind = .chromium, profile: BrowserProfile, initialURL: URL? = nil,
    agentMode: Bool = false
  ) {
    (engineKind, self.profile, self.agentMode) = (kind, profile, agentMode)
    popupPolicy = agentMode ? .allow : .requireUserGesture
    if !agentMode, let initialURL { load(initialURL) }
  }
  func load(_ url: URL) {
    loads.append(url)
    state.url = url
    guard agentMode else { return }
    state.isLoading = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
      MainActor.assumeIsolated { self.state.isLoading = false }
    }
  }
  func goBack() {}
  func goForward() {}
  func reload() {}
  func reload(ignoringCache: Bool) {}
  func stopLoading() {}
  func stopFinding() { commands.append("stopFinding") }
  func setZoomFactor(_ factor: Double) { state.zoomFactor = factor }
  func setAudioMuted(_ muted: Bool) { state.isMuted = muted }
  func close() { state.isClosed = true }
  func takeSnapshotPNG() -> Data { Data([0x89, 0x50, 0x4E, 0x47]) }
  func showDevTools() throws(BrowserError) { if let failure { throw failure } }
  func printPage() throws(BrowserError) { if let failure { throw failure } }
  func evaluateJavaScript(_ script: String) throws(BrowserError) -> BrowserScriptValue {
    scripts.append(script)
    if let failure { throw failure }
    if agentMode, script.contains("document.readyState") {
      if pageNotReady {
        pageNotReady = false
        throw .tabNotReady
      }
      let href = state.url?.absoluteString ?? "about:blank"
      return .string(#"{"href":"\#(href)","readyState":"complete","title":"Agent page"}"#)
    }
    return try respond?(script) ?? (agentMode ? .undefined : scriptResult)
  }
  func find(_ text: String, forward: Bool, caseSensitive: Bool) throws(BrowserError)
    -> BrowserFindResult
  {
    commands.append("find \(text) \(forward) \(caseSensitive)")
    if let failure { throw failure }
    return findResult
  }
  var navigationHistory: BrowserNavigationHistory {
    if !history.entries.isEmpty { return history }
    return state.url.map {
      BrowserNavigationHistory(
        entries: [BrowserNavigationEntry(url: $0, title: state.title)], currentIndex: 0)
    } ?? .empty
  }
  var engineRestoreData: Data? { nil }
  func restoreEngineState(_ data: Data) -> Bool {
    guard engineKind == .system else { return false }
    restoredData = data
    return true
  }
  func viewSourceURL() throws(BrowserError) -> URL {
    if let failure { throw failure }
    guard let url = state.url else { throw .tabNotReady }
    return url
  }
}
@MainActor
final class FakeEngine: BrowserEngine, BrowserEngineProvider {
  let kind: BrowserEngineKind
  let agentMode: Bool
  var configure: (FakeTab) -> Void = { _ in }
  var tabs: [FakeTab] = []
  var removed: [(BrowserDataTypes, BrowserProfile)] = []
  var deleted: [BrowserProfile] = []
  init(_ kind: BrowserEngineKind, agentMode: Bool = false) {
    (self.kind, self.agentMode) = (kind, agentMode)
  }
  var offeredEngines: [BrowserEngineKind] { [kind] }
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability { .available }
  func engine(for kind: BrowserEngineKind) -> any BrowserEngine { self }
  func makeTab(profile: BrowserProfile, initialURL: URL?) -> any BrowserTab {
    let tab = FakeTab(kind: kind, profile: profile, initialURL: initialURL, agentMode: agentMode)
    configure(tab)
    tabs.append(tab)
    return tab
  }
  func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) { removed.append((types, profile)) }
  func deleteProfileData(_ profile: BrowserProfile) { deleted.append(profile) }
}
@MainActor
final class FakeProvider: BrowserEngineProvider {
  var failures: [BrowserEngineKind: BrowserError] = [:]
  var engines: [BrowserEngineKind: FakeEngine] = [:]
  var requests: [BrowserEngineKind] = []
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
    failures[kind].map { .unavailable($0) } ?? .available
  }
  func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine {
    requests.append(kind)
    if let err = failures[kind] { throw err }
    let eng = engines[kind] ?? FakeEngine(kind)
    engines[kind] = eng
    return eng
  }
}
func testDefaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: "\(UUID())")) }
func testURL(_ string: String) throws -> URL { try #require(URL(string: string)) }
func tmpDir() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appending(path: "btest-\(UUID())")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}
func unwritablePath(_ name: String = "store.json") throws -> URL {
  let blocker = try tmpDir().appending(path: "blocker")
  try Data("x".utf8).write(to: blocker)
  return blocker.appending(path: name)
}
@MainActor
func waitUntil(steps: Int = 500, _ cond: () -> Bool) async throws -> Bool {
  for _ in 0..<steps where !cond() { try await Task.sleep(for: .milliseconds(20)) }
  return cond()
}
@MainActor
func makePresenter(
  _ defs: UserDefaults, creds: any BrowserCredentialStore = InMemoryBrowserCredentialStore()
) -> BrowserPromptPresenter {
  BrowserPromptPresenter(
    permissionStore: BrowserPermissionStore(defaults: defs), credentialStore: creds,
    downloadSettings: BrowserDownloadSettings(defaults: defs),
    downloadCenter: BrowserDownloadCenter())
}
@MainActor
func makeEnv(
  directory: URL? = nil, provider: FakeProvider = FakeProvider(),
  engine: BrowserEngineKind = .chromium
) throws -> (BrowserEnvironment, FakeProvider) {
  #if os(macOS)
    SystemSideEffects.install()
  #endif
  let defs = try testDefaults()
  let env = BrowserEnvironment(
    directory: try directory ?? tmpDir(), provider: provider,
    preferences: BrowserPreferences(defaults: defs, defaultEngine: engine),
    presenter: makePresenter(defs), defaults: defs, extensions: nil)
  return (env, provider)
}
@MainActor
func dlgPrompt(
  _ kind: BrowserDialogKind = .alert, origin: URL? = nil, msg: String = "", def: String = "",
  _ answer: @escaping (Bool, String?) -> Void = { _, _ in }
) -> BrowserDialogPrompt {
  BrowserDialogPrompt(kind: kind, origin: origin, message: msg, defaultText: def, answer: answer)
}
@MainActor
func permPrompt(
  _ perms: BrowserPermissions = .camera, origin: String = "https://a.test",
  _ answer: @escaping (BrowserPermissionAnswer) -> Void = { _ in }
) -> BrowserPermissionPrompt {
  BrowserPermissionPrompt(origin: origin, permissions: perms, answer: answer)
}
func rgbCtx(_ wid: Int, _ hgt: Int, rowBytes: Int = 0) throws -> CGContext {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  return try #require(
    CGContext(
      data: nil, width: wid, height: hgt, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
}
func solidImage(_ wid: Int, _ hgt: Int) throws -> CGImage {
  let ctx = try rgbCtx(wid, hgt)
  ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: wid, height: hgt))
  return try #require(ctx.makeImage())
}
#if os(macOS)
  func squarePNG(size: Int) throws -> Data {
    try BrowserDesignCapture.pngData(try solidImage(size, size))
  }
#endif

@MainActor
@Suite("Core browser profiles, preferences, controller, and external apps")
struct CoreBrowserTests {
  #if os(macOS)
    private final class FakeFactory: BrowserEngineFactory {
      let kind = BrowserEngineKind.chromium
      let startError: BrowserError?
      var starts = 0
      init(_ err: BrowserError? = nil) { startError = err }
      func availability() -> BrowserEngineAvailability { .available }
      func start() throws(BrowserError) -> any BrowserEngine {
        starts += 1
        if let startError { throw startError }
        return FakeEngine(kind)
      }
    }
  #endif

  @Test func profilesScriptValuesPreferencesAndProviders() throws {
    let (alpha, dup) = (BrowserProfile.server("alpha"), BrowserProfile.server("alpha"))
    let (beta, key) = (BrowserProfile.server("beta"), alpha.storageKey)
    #expect(key == dup.storageKey && key != beta.storageKey && key.count == 32)
    #expect(key.allSatisfy(\.isHexDigit) && alpha.dataStoreIdentifier == dup.dataStoreIdentifier)
    #expect(alpha.dataStoreIdentifier != beta.dataStoreIdentifier)
    for (obj, exp): (Any?, BrowserScriptValue) in [
      (nil, .undefined), (NSNull(), .null), (true, .bool(true)), (1, .number(1)),
      (["a": [1, "x"]], .object(["a": .array([.number(1), .string("x")])])),
    ] { #expect(try BrowserScriptValue(foundationObject: obj) == exp) }
    let parsed = try BrowserScriptValue(jsonData: Data("[1, true]".utf8))
    #expect(parsed == .array([.number(1), .bool(true)]))
    #expect(throws: BrowserError.unsupportedScriptResult("NSObject")) {
      try BrowserScriptValue(foundationObject: NSObject())
    }
    #expect(throws: BrowserError.self) { try BrowserScriptValue(jsonData: Data("{".utf8)) }
    let unavail = BrowserEngineAvailability.unavailable(.engineNotBundled(.chromium, reason: "no"))
    #expect(BrowserPreferences.defaultEngine(chromiumAvailability: unavail) == .system)
    #if os(macOS)
      #expect(BrowserPreferences.defaultEngine(chromiumAvailability: .available) == .chromium)
    #else
      #expect(BrowserPreferences.defaultEngine(chromiumAvailability: .available) == .system)
    #endif
    let defs = try testDefaults()
    let engKey = BrowserPreferences.engineDefaultsKey
    defs.set("gecko", forKey: engKey)
    let prefs = BrowserPreferences(defaults: defs, defaultEngine: .chromium)
    #expect(prefs.storedEngine == nil && prefs.engine == .chromium)
    prefs.engine = .system
    #expect(BrowserPreferences(defaults: defs, defaultEngine: .chromium).engine == .system)
    prefs.resetToDefault()
    #expect(prefs.engine == .chromium && prefs.storedEngine == nil)
    let defProv = DefaultBrowserEngineProvider()
    let (sys1, sys2) = (try defProv.engine(for: .system), try defProv.engine(for: .system))
    #expect(defProv.offeredEngines == [.system] && sys1 === sys2)
    #expect(throws: BrowserError.self) { try defProv.engine(for: .chromium) }
    defs.set("chromium", forKey: engKey)
    #expect(BrowserPreferences(defaults: defs, provider: defProv).engine == .system)
    #if os(macOS)
      let fac = FakeFactory()
      let custom = DefaultBrowserEngineProvider(additionalEngines: [fac])
      let (chr1, chr2) = (try custom.engine(for: .chromium), try custom.engine(for: .chromium))
      #expect(custom.offeredEngines == [.chromium, .system] && chr1 === chr2 && fac.starts == 1)
      let err = BrowserError.engineFailedToStart(.chromium, reason: "boom")
      let bad = FakeFactory(err)
      let badProv = DefaultBrowserEngineProvider(additionalEngines: [bad])
      #expect(throws: err) { try badProv.engine(for: .chromium) }
      #expect(bad.starts == 1 && badProv.availability(of: .chromium) == .unavailable(err))
    #endif
  }

  @Test func controllerFallbackSwitchingPinnedAddressesAndExternalApps() async throws {
    let (url, prov) = (try testURL("https://example.com"), FakeProvider())
    let fail = BrowserError.engineFailedToStart(.chromium, reason: "boom")
    prov.failures[.chromium] = fail
    let prefs = BrowserPreferences(defaults: try testDefaults(), defaultEngine: .chromium)
    let ctrl = BrowserController(
      profile: .server("a"), preferences: prefs, provider: prov, initialURL: url)
    ctrl.activate()
    guard case .engineUnavailable(.chromium, fail) = ctrl.content else {
      Issue.record("expected engineUnavailable")
      return
    }
    #expect(prefs.engine == .chromium && ctrl.tab == nil)
    ctrl.switchEngine(to: .system)
    ctrl.activate()
    let sysTab = try #require(ctrl.tab as? FakeTab)
    #expect(sysTab.engineKind == .system && sysTab.loads == [url] && prefs.storedEngine == .system)
    let next = try testURL("https://example.org/page")
    sysTab.load(next)
    prov.failures.removeAll()
    ctrl.switchEngine(to: .chromium)
    let chrTab = try #require(ctrl.tab as? FakeTab)
    #expect(prov.engines[.system]?.tabs.count == 1 && sysTab.state.isClosed)
    #expect(chrTab.loads == [next])
    let pinProv = FakeProvider()
    let pinned = BrowserController(
      profile: .server("a"), preferences: prefs, provider: pinProv, initialURL: nil,
      pinnedEngine: .chromium)
    pinned.activate()
    pinned.retry()
    #expect(pinned.tab?.engineKind == .chromium && pinProv.requests == [.chromium, .chromium])
    pinned.switchEngine(to: .system)
    #expect(pinned.pinnedEngine == nil && pinned.tab?.engineKind == .system)
    let (env, envProv) = try makeEnv()
    let model = env.makeTab(url: url)
    model.activate()
    model.setAgentControl(.idle)
    model.controller.retry()
    let repl = try #require(envProv.engines[.chromium]?.tabs.last?.recorder)
    #expect(envProv.engines[.chromium]?.tabs.count == 2 && repl.holds == [true])
    model.setAgentControl(nil)
    #expect(repl.holds == [true, false])
    for (raw, exp) in [
      (" example.com ", "https://example.com"), ("http://localhost:8080", "http://localhost:8080"),
    ] { #expect(try BrowserController.url(fromAddressText: raw).absoluteString == exp) }
    for bad in ["two words", ""] {
      #expect(throws: BrowserError.invalidURL(bad)) {
        try BrowserController.url(fromAddressText: bad)
      }
    }
    let page = BrowserAddressDisplay(url: try testURL("https://www.example.com/path?q=1"))
    let local = BrowserAddressDisplay(url: try testURL("http://127.0.0.1:6767/c/abc"))
    #expect(page.domain == "example.com" && page.isSecure && local.domain == "127.0.0.1")
    #expect(!local.isSecure && BrowserAddressDisplay(url: nil).isEmpty)
    #expect(try BrowserAddressDisplay(url: testURL("about:blank")).isEmpty)
    for (raw, ext) in [
      ("zoommtg://join", true), ("https://a.example/", false), ("file:///tmp/x", false),
      ("javascript:1", false), ("about:blank", false),
    ] { #expect(BrowserExternalApplication.isExternal(try testURL(raw)) == ext, "\(raw)") }
    let del = RecordingTabDelegate()
    func ask(_ raw: String, origin: URL? = nil, kind: BrowserEngineKind = .system) throws -> FakeTab
    {
      let tab = FakeTab(kind: kind, profile: .ephemeral("ext"))
      BrowserExternalApplication.request(try testURL(raw), origin: origin, from: tab, delegate: del)
      return tab
    }
    let webTab = try ask("https://a.example/", kind: .chromium)
    #expect(webTab.state.lastError?.tag == "featureUnsupported" && del.requested.isEmpty)
    #if os(macOS)
      defer { SystemSideEffects.reset() }
      let mail = "mailto:owl@example.com"
      let decTab = try ask(mail, origin: url)
      let confirm: BrowserDialogPrompt = try del.last()
      confirm.cancel()
      #expect(confirm.kind == .confirm && decTab.state.pendingPrompts.isEmpty)
      SystemSideEffects.answer(opensFail: true)
      let failTab = try ask(mail, origin: url)
      try del.last(BrowserDialogPrompt.self).accept()
      #expect(try await waitUntil { failTab.state.lastError?.tag == "engineError" })
    #endif
  }
}
