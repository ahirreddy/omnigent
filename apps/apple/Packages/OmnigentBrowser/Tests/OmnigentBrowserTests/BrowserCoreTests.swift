import CoreGraphics
import Foundation
import OmnigentViewTesting
import Security
import Testing
import WebKit

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

typealias AnyTab = any BrowserTab
typealias AgMods = BrowserAgentModifiers
typealias BErr = BrowserError
typealias SVal = BrowserScriptValue
typealias BProf = BrowserProfile

nonisolated func chk(_ flags: Bool..., at loc: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: loc) }
}
nonisolated func req<Val>(_ val: Val?, at loc: SourceLocation = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
nonisolated func bad<Err: Error, Out>(_ kind: Err.Type, _ act: @autoclosure () throws -> Out)
  -> Bool
{ if case .failure(let err) = Result(catching: act) { err is Err } else { false } }
nonisolated func bad<Err: Error & Equatable, Out>(_ err: Err, _ act: @autoclosure () throws -> Out)
  -> Bool
{ if case .failure(let got) = Result(catching: act) { (got as? Err) == err } else { false } }
func mkDir(_ url: URL) throws {
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}
func put(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }
@MainActor func waitOK(_ steps: Int = 500, _ cond: () -> Bool) async throws {
  #expect(try await wait(steps: steps, cond))
}
extension BrowserPrompt {
  func payload<Prompt>(_ type: Prompt.Type = Prompt.self) -> Prompt? {
    Mirror(reflecting: self).children.first?.value as? Prompt
  }
}
extension BrowserError {
  var tag: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }
}
@MainActor final class RecordingAgentInput: BrowserAgentInput {
  let isRendererDirect = true
  var (needsHostWindow, preparedViewport) = (false, nil as CGSize?)
  var (holds, clicks, inserted) = ([] as [Bool], [] as [CGPoint], [] as [String])
  var (presses, scrolls) = ([] as [(BrowserAgentKey, AgMods)], [] as [Double])
  var onClick: (() -> Void)?
  func prepareForAgent(viewport: CGSize) { preparedViewport = viewport }
  func holdForAgent(_ held: Bool) { holds.append(held) }
  func click(at point: CGPoint, clickCount: Int) { _ = (clicks.append(point), onClick?()) }
  func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) { scrolls.append(deltaY) }
  func insertText(_ text: String) { inserted.append(text) }
  func press(_ key: BrowserAgentKey, modifiers: AgMods) { presses.append((key, modifiers)) }
}
@MainActor final class RecordingTabDelegate: BrowserTabDelegate {
  var (requested, cancelled) = ([] as [BrowserPrompt], [] as [BrowserPrompt])
  var (opened, blocked) = ([] as [BrowserPopup], [] as [BrowserBlockedPopup])
  var (started, onPrompt) = ([] as [BrowserDownload], { (_: BrowserPrompt) in })
  func tab(_ tab: AnyTab, didRequest prompt: BrowserPrompt) {
    _ = (requested.append(prompt), onPrompt(prompt))
  }
  func tab(_ tab: AnyTab, didCancel prompt: BrowserPrompt) { cancelled.append(prompt) }
  func tab(_ tab: AnyTab, didOpen popup: BrowserPopup) { opened.append(popup) }
  func tab(_ tab: AnyTab, didBlock popup: BrowserBlockedPopup) { blocked.append(popup) }
  func tab(_ tab: AnyTab, didStart download: BrowserDownload) { started.append(download) }
  func last<Prompt>(_ type: Prompt.Type = Prompt.self) throws -> Prompt {
    try req(requested.last?.payload(type))
  }
}
struct RefusingPolicy: BrowserURLPolicy {
  let host: String
  var rules: BrowserURLRules { BrowserURLRules() }
  func evaluate(_ url: URL) -> BrowserURLDecision { url.host == host ? .deny("not here") : .allow }
}
@MainActor final class FakeTab: BrowserTab {
  let (engineKind, profile): (BrowserEngineKind, BProf)
  let agentMode: Bool
  let (state, recorder) = (BrowserTabState(), RecordingAgentInput())
  let platformView = BrowserPlatformView(frame: .zero)
  var agentInput: any BrowserAgentInput { recorder }
  weak var delegate: (any BrowserTabDelegate)?
  var popupPolicy: BrowserPopupPolicy
  var urlPolicy: (any BrowserURLPolicy)?
  var (loads, commands, scripts) = ([] as [URL], [] as [String], [] as [String])
  var (failure, scriptResult, restoredData) = (nil as BErr?, SVal.bool(true), nil as Data?)
  var findResult = BrowserFindResult(matchFound: false, matchCount: nil, activeMatch: nil)
  var (history, pageNotReady) = (BrowserNavigationHistory.empty, false)
  var respond: ((String) throws(BErr) -> SVal)?
  init(
    kind: BrowserEngineKind = .chromium, profile: BProf, initialURL: URL? = nil,
    agentMode: Bool = false
  ) {
    (engineKind, self.profile, self.agentMode) = (kind, profile, agentMode)
    popupPolicy = agentMode ? .allow : .requireUserGesture
    if !agentMode, let initialURL { load(initialURL) }
  }
  func load(_ url: URL) {
    (loads, state.url) = (loads + [url], url)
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
  func showDevTools() throws(BErr) { if let failure { throw failure } }
  func printPage() throws(BErr) { if let failure { throw failure } }
  func evaluateJavaScript(_ script: String) throws(BErr) -> SVal {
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
  func find(_ text: String, forward: Bool, caseSensitive: Bool) throws(BErr) -> BrowserFindResult {
    commands.append("find \(text) \(forward) \(caseSensitive)")
    if let failure { throw failure }
    return findResult
  }
  var navigationHistory: BrowserNavigationHistory {
    if !history.entries.isEmpty { return history }
    return state.url.map {
      BrowserNavigationHistory(entries: [.init(url: $0, title: state.title)], currentIndex: 0)
    } ?? .empty
  }
  var engineRestoreData: Data? { nil }
  func restoreEngineState(_ data: Data) -> Bool {
    guard engineKind == .system else { return false }
    restoredData = data
    return true
  }
  func viewSourceURL() throws(BErr) -> URL {
    if let failure { throw failure }
    guard let url = state.url else { throw .tabNotReady }
    return url
  }
}
@MainActor final class FakeEngine: BrowserEngine, BrowserEngineProvider {
  let (kind, agentMode): (BrowserEngineKind, Bool)
  var configure: (FakeTab) -> Void = { _ in }
  var (tabs, deleted) = ([] as [FakeTab], [] as [BProf])
  var removed: [(BrowserDataTypes, BProf)] = []
  init(_ kind: BrowserEngineKind, agentMode: Bool = false) {
    (self.kind, self.agentMode) = (kind, agentMode)
  }
  var offeredEngines: [BrowserEngineKind] { [kind] }
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability { .available }
  func engine(for kind: BrowserEngineKind) -> any BrowserEngine { self }
  func makeTab(profile: BProf, initialURL: URL?) -> AnyTab {
    let tab = FakeTab(kind: kind, profile: profile, initialURL: initialURL, agentMode: agentMode)
    _ = (configure(tab), tabs.append(tab))
    return tab
  }
  func removeData(_ types: BrowserDataTypes, for prof: BProf, since: Date?, origins: [URL]) {
    removed.append((types, prof))
  }
  func deleteProfileData(_ profile: BProf) { deleted.append(profile) }
}
@MainActor final class FakeProvider: BrowserEngineProvider {
  var (failures, requests) = ([:] as [BrowserEngineKind: BErr], [] as [BrowserEngineKind])
  var engines: [BrowserEngineKind: FakeEngine] = [:]
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
    failures[kind].map { .unavailable($0) } ?? .available
  }
  func engine(for kind: BrowserEngineKind) throws(BErr) -> any BrowserEngine {
    requests.append(kind)
    if let err = failures[kind] { throw err }
    let eng = engines[kind] ?? FakeEngine(kind)
    engines[kind] = eng
    return eng
  }
  func tab(_ kind: BrowserEngineKind = .chromium, last: Bool = false) throws -> FakeTab {
    try req(last ? engines[kind]?.tabs.last : engines[kind]?.tabs.first)
  }
}
func pnt(_ xVal: Double, _ yVal: Double) -> CGPoint { CGPoint(x: xVal, y: yVal) }
func dim(_ wid: Double, _ hgt: Double) -> CGSize { CGSize(width: wid, height: hgt) }
func testDefaults() throws -> UserDefaults { try req(UserDefaults(suiteName: "\(UUID())")) }
func testURL(_ string: String) throws -> URL { try req(URL(string: string)) }
func tmpDir() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appending(path: "btest-\(UUID())")
  try mkDir(url)
  return url
}
func unwritablePath(_ name: String = "store.json") throws -> URL {
  let blocker = try tmpDir().appending(path: "blocker")
  try put("x", blocker)
  return blocker.appending(path: name)
}
@MainActor func wait(steps: Int = 500, _ cond: () -> Bool) async throws -> Bool {
  for _ in 0..<steps where !cond() { try await Task.sleep(for: .milliseconds(20)) }
  return cond()
}
@MainActor func makePresenter(
  _ defs: UserDefaults, creds: any BrowserCredentialStore = InMemoryBrowserCredentialStore()
) -> BrowserPromptPresenter {
  BrowserPromptPresenter(
    permissionStore: BrowserPermissionStore(defaults: defs), credentialStore: creds,
    downloadSettings: BrowserDownloadSettings(defaults: defs),
    downloadCenter: BrowserDownloadCenter())
}
@MainActor func makeEnv(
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
@MainActor func openTab(
  _ env: BrowserEnvironment, _ prov: FakeProvider, _ raw: String = "https://a.example/"
) throws -> (BrowserTabModel, FakeTab) {
  let mod = env.makeTab(url: try testURL(raw))
  mod.activate()
  return (mod, try prov.tab(last: true))
}
@MainActor func dlgPrompt(
  _ kind: BrowserDialogKind = .alert, origin: URL? = nil, msg: String = "", def: String = "",
  _ answer: @escaping (Bool, String?) -> Void = { _, _ in }
) -> BrowserDialogPrompt {
  BrowserDialogPrompt(kind: kind, origin: origin, message: msg, defaultText: def, answer: answer)
}
@MainActor func permPrompt(
  _ perms: BrowserPermissions = .camera, origin: String = "https://a.test",
  _ answer: @escaping (BrowserPermissionAnswer) -> Void = { _ in }
) -> BrowserPermissionPrompt {
  BrowserPermissionPrompt(origin: origin, permissions: perms, answer: answer)
}
func rgbCtx(_ wid: Int, _ hgt: Int, rowBytes: Int = 0) throws -> CGContext {
  let space = try req(CGColorSpace(name: CGColorSpace.sRGB))
  return try req(
    CGContext(
      data: nil, width: wid, height: hgt, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
}
func solidImage(_ wid: Int, _ hgt: Int) throws -> CGImage {
  let ctx = try rgbCtx(wid, hgt)
  ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: wid, height: hgt))
  return try req(ctx.makeImage())
}
#if os(macOS)
  func squarePNG(size: Int) throws -> Data {
    try BrowserDesignCapture.pngData(try solidImage(size, size))
  }
#endif

@MainActor @Suite("Core browser profiles, preferences, controller, and external apps")
struct CoreBrowserTests {
  #if os(macOS)
    private final class FakeFactory: BrowserEngineFactory {
      let (kind, startError): (BrowserEngineKind, BErr?)
      var starts = 0
      init(_ err: BErr? = nil) { (kind, startError) = (.chromium, err) }
      func availability() -> BrowserEngineAvailability { .available }
      func start() throws(BErr) -> any BrowserEngine {
        starts += 1
        if let startError { throw startError }
        return FakeEngine(kind)
      }
    }
  #endif

  @Test func profilesScriptValuesPreferencesAndProviders() throws {
    let (alpha, dup, beta) = (BProf.server("alpha"), BProf.server("alpha"), BProf.server("beta"))
    let (key, defs) = (alpha.storageKey, try testDefaults())
    let engKey = BrowserPreferences.engineDefaultsKey
    defs.set("gecko", forKey: engKey)
    let prefs = BrowserPreferences(defaults: defs, defaultEngine: .chromium)
    let defProv = DefaultBrowserEngineProvider()
    let (sys1, sys2) = (try defProv.engine(for: .system), try defProv.engine(for: .system))
    let unavail = BrowserEngineAvailability.unavailable(.engineNotBundled(.chromium, reason: "no"))
    #if os(macOS)
      let expDefault = BrowserEngineKind.chromium
    #else
      let expDefault = BrowserEngineKind.system
    #endif
    try chk(
      key == dup.storageKey, key != beta.storageKey, key.count == 32, key.allSatisfy(\.isHexDigit),
      alpha.dataStoreIdentifier == dup.dataStoreIdentifier,
      alpha.dataStoreIdentifier != beta.dataStoreIdentifier,
      SVal(jsonData: Data("[1, true]".utf8)) == .array([.number(1), .bool(true)]),
      bad(BErr.unsupportedScriptResult("NSObject"), try SVal(foundationObject: NSObject())),
      bad(BErr.self, try SVal(jsonData: Data("{".utf8))),
      BrowserPreferences.defaultEngine(chromiumAvailability: unavail) == .system,
      BrowserPreferences.defaultEngine(chromiumAvailability: .available) == expDefault,
      prefs.storedEngine == nil, prefs.engine == .chromium)
    for (obj, exp): (Any?, SVal) in [
      (nil, .undefined), (NSNull(), .null), (true, .bool(true)), (1, .number(1)),
      (["a": [1, "x"]], .object(["a": .array([.number(1), .string("x")])])),
    ] { #expect(try SVal(foundationObject: obj) == exp) }
    prefs.engine = .system
    chk(BrowserPreferences(defaults: defs, defaultEngine: .chromium).engine == .system)
    _ = (prefs.resetToDefault(), defs.set("chromium", forKey: engKey))
    chk(
      prefs.engine == .chromium, prefs.storedEngine == nil, defProv.offeredEngines == [.system],
      sys1 === sys2, bad(BErr.self, try defProv.engine(for: .chromium)),
      BrowserPreferences(defaults: defs, provider: defProv).engine == .system)
    #if os(macOS)
      let (fac, err) = (FakeFactory(), BErr.engineFailedToStart(.chromium, reason: "boom"))
      let custom = DefaultBrowserEngineProvider(additionalEngines: [fac])
      let badFac = FakeFactory(err)
      let (chr1, chr2) = (try custom.engine(for: .chromium), try custom.engine(for: .chromium))
      let badProv = DefaultBrowserEngineProvider(additionalEngines: [badFac])
      chk(
        custom.offeredEngines == [.chromium, .system], chr1 === chr2, fac.starts == 1,
        bad(err, try badProv.engine(for: .chromium)), badFac.starts == 1,
        badProv.availability(of: .chromium) == .unavailable(err))
    #endif
  }

  @Test func controllerFallbackSwitchingPinnedAddressesAndExternalApps() async throws {
    let (url, next) = (try testURL("https://example.com"), try testURL("https://example.org/page"))
    let (prov, fail) = (FakeProvider(), BErr.engineFailedToStart(.chromium, reason: "boom"))
    prov.failures[.chromium] = fail
    let prefs = BrowserPreferences(defaults: try testDefaults(), defaultEngine: .chromium)
    let ctrl = BrowserController(
      profile: .server("a"), preferences: prefs, provider: prov, initialURL: url)
    ctrl.activate()
    let isDown = if case .engineUnavailable(.chromium, fail) = ctrl.content { true } else { false }
    chk(isDown, prefs.engine == .chromium, ctrl.tab == nil)
    _ = (ctrl.switchEngine(to: .system), ctrl.activate())
    let sysTab = try req(ctrl.tab as? FakeTab)
    chk(sysTab.engineKind == .system, sysTab.loads == [url], prefs.storedEngine == .system)
    prov.failures = [:]
    _ = (sysTab.load(next), ctrl.switchEngine(to: .chromium))
    let (chrTab, pinProv) = (try req(ctrl.tab as? FakeTab), FakeProvider())
    let pinned = BrowserController(
      profile: .server("a"), preferences: prefs, provider: pinProv, initialURL: nil,
      pinnedEngine: .chromium)
    _ = (pinned.activate(), pinned.retry())
    chk(
      prov.engines[.system]?.tabs.count == 1, sysTab.state.isClosed, chrTab.loads == [next],
      pinned.tab?.engineKind == .chromium, pinProv.requests == [.chromium, .chromium])
    pinned.switchEngine(to: .system)
    let ((env, envProv), del) = (try makeEnv(), RecordingTabDelegate())
    let (model, _) = try openTab(env, envProv, "https://example.com")
    _ = (model.setAgentControl(.idle), model.controller.retry())
    let repl = try envProv.tab(last: true).recorder
    chk(
      pinned.pinnedEngine == nil, pinned.tab?.engineKind == .system,
      envProv.engines[.chromium]?.tabs.count == 2, repl.holds == [true])
    model.setAgentControl(nil)
    let page = BrowserAddressDisplay(url: try testURL("https://www.example.com/path?q=1"))
    let local = BrowserAddressDisplay(url: try testURL("http://127.0.0.1:6767/c/abc"))
    let blank = BrowserAddressDisplay(url: try testURL("about:blank"))
    func ask(_ raw: String, _ origin: URL? = nil, _ kind: BrowserEngineKind = .system) throws
      -> FakeTab
    {
      let tab = FakeTab(kind: kind, profile: .ephemeral("ext"))
      BrowserExternalApplication.request(try testURL(raw), origin: origin, from: tab, delegate: del)
      return tab
    }
    try chk(
      repl.holds == [true, false], page.domain == "example.com", page.isSecure,
      local.domain == "127.0.0.1", !local.isSecure, BrowserAddressDisplay(url: nil).isEmpty,
      blank.isEmpty,
      ask("https://a.example/", nil, .chromium).state.lastError?.tag == "featureUnsupported",
      del.requested.isEmpty)
    for (raw, exp) in [
      (" example.com ", "https://example.com"), ("http://localhost:8080", "http://localhost:8080"),
    ] { #expect(try BrowserController.url(fromAddressText: raw).absoluteString == exp) }
    for badRaw in ["two words", ""] {
      #expect(bad(BErr.invalidURL(badRaw), try BrowserController.url(fromAddressText: badRaw)))
    }
    for (raw, ext) in [
      ("zoommtg://join", true), ("https://a.example/", false), ("file:///tmp/x", false),
      ("javascript:1", false), ("about:blank", false),
    ] { #expect(BrowserExternalApplication.isExternal(try testURL(raw)) == ext) }
    #if os(macOS)
      defer { SystemSideEffects.reset() }
      let (mail, decTab) = ("mailto:owl@example.com", try ask("mailto:owl@example.com", url))
      let confirm: BrowserDialogPrompt = try del.last()
      _ = (confirm.cancel(), SystemSideEffects.answer(opensFail: true))
      let failTab = try ask(mail, url)
      try del.last(BrowserDialogPrompt.self).accept()
      chk(confirm.kind == .confirm, decTab.state.pendingPrompts.isEmpty)
      try await waitOK { failTab.state.lastError?.tag == "engineError" }
    #endif
  }
}

private typealias ActPol = WKNavigationActionPolicy
private typealias ResPol = WKNavigationResponsePolicy
private typealias ChalAns = (URLSession.AuthChallengeDisposition?, URLCredential?)

/// WebKit's dealloc destroys an internal object a subclass never built, so fakes stay alive.
private func fake<Obj: NSObject>(_ obj: Obj, _ edit: (Obj) -> Void = { _ in }) -> Obj {
  _ = (edit(obj), Unmanaged.passRetained(obj))
  return obj
}
private final class FakeFrame: WKFrameInfo {
  var main = true
  override var isMainFrame: Bool { main }
  override var request: URLRequest { URLRequest(url: URL(filePath: "/")) }
}
private final class FakeNavigationAction: WKNavigationAction {
  var (req, shouldDL) = (URLRequest(url: URL(filePath: "/")), false)
  let src: WKFrameInfo = fake(FakeFrame())
  override var request: URLRequest { req }
  override var shouldPerformDownload: Bool { shouldDL }
  override var sourceFrame: WKFrameInfo { src }
}
private final class FakeNavigationResponse: WKNavigationResponse {
  var (res, main, show) = (URLResponse(), true, true)
  override var response: URLResponse { res }
  override var isForMainFrame: Bool { main }
  override var canShowMIMEType: Bool { show }
}
// swiftlint:disable legacy_objc_type
private final class FakeWindowFeatures: WKWindowFeatures {
  var size: CGSize?
  override var width: NSNumber? { size.map { NSNumber(value: Double($0.width)) } }
  override var height: NSNumber? { size.map { NSNumber(value: Double($0.height)) } }
  override var toolbarsVisibility: NSNumber? { nil }
}
// swiftlint:enable legacy_objc_type
private final class FakeOpenPanelParameters: WKOpenPanelParameters {
  var multi = false
  override var allowsDirectories: Bool { false }
  override var allowsMultipleSelection: Bool { multi }
}
private final class FakeProtectionSpace: URLProtectionSpace, @unchecked Sendable {
  private let trust: SecTrust?
  init(_ method: String, _ trust: SecTrust? = nil) {
    self.trust = trust
    super.init(
      host: "a.example", port: 8443, protocol: "https", realm: "r", authenticationMethod: method)
  }
  required init?(coder: NSCoder) { nil }
  override var serverTrust: SecTrust? { trust }
}
private final class SilentChallengeSender: NSObject, URLAuthenticationChallengeSender {
  func use(_: URLCredential, for _: URLAuthenticationChallenge) {}
  func continueWithoutCredential(for _: URLAuthenticationChallenge) {}
  func cancel(_: URLAuthenticationChallenge) {}
}
private enum UntrustedCertificate {
  private static let b64 =
    "MIIC8jCCAdqgAwIBAgIUdXkLoaQpQBw25qJYVZpPK/IJLjowDQYJKoZIhvcNAQELBQAwGDEWMBQGA1UEAwwNb21uaWdl"
    + "bnQudGVzdDAgFw0yNjExMDkwOTI0NDRaGA8yMTI2MTAxNjA5MjQ0NFowGDEWMBQGA1UEAwwNb21uaWdlbnQudGVzdD"
    + "CCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAIWSp1Ly9UHBNMMzjS5dzYUwRm/WzdlFSbN4aEtyYC4eVEqU"
    + "b1PcHOR7wdSCYBTKJ56kIF/+cq23IZrlx0ubgUNTYTpioWAL31UxwLmk48Zh268+NCIoZjTV1fvxPOKJcDY/ysQZaa"
    + "fZql0nJgdZOrzylJ2lEY6QKEMvvub+461fTNDb3XO6skP2hLHJfy5LBRJ4nXDfJu3S7FyAskgvPoK49ea83YfOPiRt"
    + "TLj5DysKIFjXIv4u+aWkrOPHOLNY2V0KLnotHE5DSr4FGsB5g7xx+WY2QjcZ9owwosgLkP3abLTXdDwG0H+M4djOib"
    + "38EktnvCodU7VkP3m+D3WbHLkCAwEAAaMyMDAwHQYDVR0OBBYEFMi/tRXgimcEGpqBo2PiK+tSrXfgMA8GA1UdEwEB"
    + "/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEBAHso0M0ccA6YTfc7F7/jTcY/PL+G/LNakPgU4zIdyTmeiE9f/diPA1"
    + "K5s9XgJ6gkuRCkSZJqtV5D6tXGuP/s0U7EQWt5BttxuDBRqmrussV/W14TR72nRkmp0A07vWPdFLw6GgPcdyvf7llS"
    + "nHjbEGPCOFmmjzMF37pfmrcFInbmSQeMwDtPbTUP/9Ea8YNJBoty8dfrq8vUn0zriOezJOZKtpiWdSoJde12LSnrre"
    + "iasACA4fJilA9Nx0/XciqFHuUnYYmBzfc4itHrlabpSRhL1LherEK9MmloiPF9GpXGDc7gA2l6Sg/aOIq3AjassI2T"
    + "Yy59phlmb3POvTAJb+8="
  static func trust() throws -> SecTrust {
    let cert = try req(
      SecCertificateCreateWithData(nil, try req(Data(base64Encoded: b64)) as CFData))
    var trust: SecTrust?
    try #require(SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == 0)
    return try req(trust)
  }
}
@MainActor private final class Box<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}
@MainActor private func makeSysTab() throws -> (SystemBrowserTab, RecordingTabDelegate) {
  let (rec, prof) = (RecordingTabDelegate(), BProf.ephemeral("sys-\(UUID())"))
  let tab = try req(
    try SystemBrowserEngine().makeTab(profile: prof, initialURL: nil) as? SystemBrowserTab)
  tab.delegate = rec
  return (tab, rec)
}
@MainActor private func loadHTML(_ tab: SystemBrowserTab, _ html: String) async throws {
  tab.webView.loadHTMLString(html, baseURL: URL(string: "https://a.example/"))
  try #require(try await wait { tab.webView.url != nil && !tab.webView.isLoading })
}
@MainActor private final class FrameCatcher: NSObject, WKUIDelegate {
  var frame: WKFrameInfo?
  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable () -> Void
  ) {
    self.frame = frame
    completionHandler()
  }
}
@MainActor private func fakeAction(_ url: URL, dlFlag: Bool = false) -> FakeNavigationAction {
  fake(FakeNavigationAction()) { ($0.req, $0.shouldDL) = (URLRequest(url: url), dlFlag) }
}
#if os(macOS)
  private final class FailingWebView: WKWebView {
    override func takeSnapshot(
      with snapshotConfiguration: WKSnapshotConfiguration?,
      completionHandler: @escaping @MainActor (NSImage?, (any Error)?) -> Void
    ) { completionHandler(nil, CocoaError(.featureUnsupported)) }
  }
#endif

@MainActor @Suite("System engine, bridge, input, downloads, and delegates", .serialized)
struct SystemEngineTests {
  #if os(macOS)
    private struct RemovalRefused: Error {}
    init() { SystemSideEffects.install() }
  #endif

  @Test func navigationRestoreJSBridgeInputAndData() async throws {
    let (dir, engine) = (try tmpDir(), SystemBrowserEngine())
    let (one, two) = (dir.appending(path: "1.html"), dir.appending(path: "2.html"))
    _ = try (put("<title>One</title>", one), put("<title>Two</title>", two))
    let navTab = try engine.makeTab(profile: .ephemeral("nav"), initialURL: one)
    defer { navTab.close() }
    try await waitOK { !navTab.state.isLoading && navTab.state.title == "One" }
    navTab.load(two)
    try await waitOK { !navTab.state.isLoading && navTab.state.title == "Two" }
    let (rData, tab) = (try req(navTab.engineRestoreData), try makeSysTab().0)
    defer { tab.close() }
    chk(
      navTab.state.canGoBack, navTab.navigationHistory.entries.map(\.title) == ["One", "Two"],
      tab.restoreEngineState(rData))
    try await waitOK { !tab.state.isLoading && tab.state.title == "Two" }
    tab.goBack()
    try await waitOK { tab.state.title == "One" && tab.state.canGoForward }
    tab.load(dir.appending(path: "missing.html"))
    try await waitOK { tab.state.lastError?.tag == "navigationFailed" }
    let input = tab.agentInput
    let html =
      "<link rel='icon' sizes='64x64' href='/b.png'><link rel='icon' sizes='32x32' href='/i.png'>"
      + #"<body style="margin:0"><p id=t>Needle</p><div style="height:3000px"></div>"#
      + #"<input id=a style="position:absolute;left:10px;top:10px;width:200px;height:30px"></body>"#
    _ = (tab.setAudioMuted(true), input.prepareForAgent(viewport: dim(400, 300)))
    try await loadHTML(tab, html)
    func eval(_ code: String) async throws -> SVal { try await tab.evaluateJavaScript(code) }
    try await waitOK {
      tab.state.faviconURL?.lastPathComponent == "i.png" && !tab.bridgeFrames.isEmpty
    }
    try await chk(
      tab.state.isMuted, !input.isRendererDirect, input.needsHostWindow,
      eval("t.textContent") == .string("Needle"))
    await #expect(throws: BErr.scriptFailed(message: "Error: boom")) {
      try await eval("throw new Error('boom')")
    }
    let src = try req(try await tab.viewSourceURL().absoluteString.split(separator: ",").last)
    let raw = try req(Data(base64Encoded: String(src)))
    let hit = try await tab.find("Needle", forward: true, caseSensitive: true).matchFound
    let miss = try await tab.find("needle", forward: true, caseSensitive: true).matchFound
    tab.setZoomFactor(1.25)
    chk(
      String(data: raw, encoding: .utf8)?.contains("Needle") == true, hit, !miss,
      tab.state.zoomFactor == 1.25,
      bad(BErr.printFailed("The page is not in a window."), try tab.printPage()))
    await #expect(throws: BErr.agentActionFailed("no element is focused")) {
      try await input.insertText("early")
    }
    _ = try await (input.click(at: pnt(20, 20), clickCount: 1), input.insertText("he\\llo"))
    _ = try await eval(
      "document.addEventListener('keydown',e=>{window.k=[e.key,e.metaKey,e.ctrlKey]});1")
    try await input.press(.character("k"), modifiers: [.command, .control])
    try await input.scroll(at: pnt(300, 200), deltaX: 0, deltaY: 120)
    let (frame, sub) = (fake(FakeFrame()), fake(FakeFrame()) { $0.main = false })
    let inp = try await eval("[a.value,window.k.join(),window.scrollY]")
    tab.bridgeMessage(["type": "audio", "frame": "a", "audible": true], frame: frame)
    chk(
      inp == .array([.string("he\\llo"), .string("k,true,true"), .number(120)]), tab.state.isAudible
    )
    tab.bridgeMessage(["type": "gone", "frame": "a"], frame: frame)
    tab.bridgeMessage(
      ["type": "favicon", "frame": "s", "url": "https://sub.example/i"], frame: sub)
    chk(!tab.state.isAudible, tab.state.faviconURL?.lastPathComponent == "i.png")
    tab.close()
    chk(
      tab.state.isClosed, !tab.restoreEngineState(Data()), bad(BErr.tabClosed, try tab.printPage()))
    await #expect(throws: BErr.tabClosed) { try await eval("1") }
    await #expect(throws: BErr.tabClosed) { try await input.click(at: .zero, clickCount: 1) }
    let prof = BProf.ephemeral("data-\(UUID())")
    let store = engine.dataStore(for: prof)
    let cProps: [HTTPCookiePropertyKey: Any] = [
      .name: "s", .value: "1", .domain: "a.example", .path: "/",
    ]
    await store.httpCookieStore.setCookie(try req(HTTPCookie(properties: cProps)))
    try await engine.removeData(.cache, for: prof, since: Date(), origins: [])
    #expect(await store.httpCookieStore.allCookies().count == 1)
    try await engine.removeData(.cookies, for: prof, since: nil, origins: [])
    #expect(await store.httpCookieStore.allCookies().isEmpty)
    try await engine.deleteProfileData(prof)
    #expect(engine.dataStore(for: prof) !== store)
  }

  @Test func downloadsAndHostLifecycle() async throws {
    let ((tab, del), dir) = (try makeSysTab(), try tmpDir())
    defer { tab.close() }
    let dataURL = try testURL("data:text/plain;base64,\(Data("hello".utf8).base64EncodedString())")
    let box = Box<WKDownload?>(nil)
    for _ in 0..<3 where box.value == nil {
      tab.webView.startDownload(using: URLRequest(url: dataURL)) { [weak tab] dlItem in
        guard let tab else { return }
        tab.webView(tab.webView, navigationAction: fakeAction(dataURL), didBecome: dlItem)
        box.value = dlItem
      }
      _ = try await wait(steps: 150) { box.value != nil }
    }
    let (dlObj, dest) = (try req(box.value), dir.appending(path: "a.txt"))
    try await waitOK { !del.requested.isEmpty }
    try del.last(BrowserDownloadPrompt.self).save(to: dest)
    let rec = try req(del.started.first)
    try await waitOK { rec.state == .complete }
    let tracker = SystemDownloadTracker(tab: tab, download: dlObj)
    let res = URLResponse(
      url: dest, mimeType: "application/zip", expectedContentLength: 10, textEncodingName: nil)
    tracker.download(dlObj, decideDestinationUsing: res, suggestedFilename: "f.zip") { _ in }
    try del.last(BrowserDownloadPrompt.self).save(to: dir.appending(path: "b.txt"))
    let tracked = try req(del.started.last)
    let cErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
    tracker.download(dlObj, didFailWithError: BErr.downloadFailed("full"), resumeData: nil)
    chk(
      try String(contentsOf: dest, encoding: .utf8) == "hello", tab.downloadTrackers.isEmpty,
      Mirror(reflecting: tracked.state).children.first?.label == "failed")
    tracker.download(dlObj, didFailWithError: cErr, resumeData: nil)
    chk(tracked.state == .cancelled)
    tracker.downloadDidFinish(dlObj)
    var gone: SystemBrowserTab? = try makeSysTab().0
    let orph = SystemDownloadTracker(tab: try req(gone), download: dlObj)
    gone?.close()
    gone = nil
    var answered: URL? = dest
    orph.download(dlObj, decideDestinationUsing: res, suggestedFilename: "f.zip") { answered = $0 }
    chk(
      tracked.state == .complete, tracked.receivedBytes == 10, bad(BErr.self, try tracked.cancel()),
      answered == nil)
    #if os(macOS)
      let cfg = WKWebViewConfiguration()
      cfg.websiteDataStore = .nonPersistent()
      let failing = SystemBrowserTab(
        profile: .ephemeral("snap-\(UUID())"), configuration: cfg,
        makeWebView: { FailingWebView(frame: .zero, configuration: $0) })
      defer { failing.close() }
      await #expect { try await failing.takeSnapshotPNG() } throws: {
        ($0 as? BErr)?.tag == "snapshotFailed"
      }
      let (defs, key) = (try testDefaults(), SystemBrowserEngine.pendingRemovalKey)
      let (stuck, freed) = (UUID(), UUID())
      var attempts = 0
      let fail: @MainActor (UUID) throws -> Void = {
        if $0 == stuck {
          attempts += 1
          throw RemovalRefused()
        }
      }
      await SystemBrowserEngine.removeStore(
        stuck, remove: fail, retryDelay: .milliseconds(1), defaults: defs)
      chk(attempts == 5, defs.stringArray(forKey: key) == [stuck.uuidString])
      defs.set([stuck.uuidString, freed.uuidString, "bad"], forKey: key)
      await SystemBrowserEngine.removeQueuedStores(remove: fail, defaults: defs)
      let needed = FakeTab(profile: .ephemeral("p"), agentMode: true)
      needed.recorder.needsHostWindow = true
      let page = AgentPage(tab: needed, viewport: dim(640, 480))
      let panel = try req(needed.platformView.window as? NSPanel)
      chk(
        defs.stringArray(forKey: key) == [stuck.uuidString], panel.ignoresMouseEvents,
        !panel.canBecomeKey, needed.recorder.preparedViewport == dim(640, 480))
      page.close()
      chk(needed.state.isClosed, needed.platformView.window == nil)
    #endif
  }

  @Test func delegatePoliciesErrorsExternalLinksAndChallenges() async throws {
    let ((tab, del), page) = (try makeSysTab(), try testURL("https://a.example/"))
    let web = tab.webView
    defer { tab.close() }
    func decAct(_ url: URL, dlFlag: Bool = false) -> ActPol? {
      var res: ActPol?
      tab.webView(web, decidePolicyFor: fakeAction(url, dlFlag: dlFlag)) { res = $0 }
      return res
    }
    func decRes(_ hdr: [String: String] = [:], main: Bool = true, show: Bool = true) throws
      -> ResPol?
    {
      let nav = fake(FakeNavigationResponse())
      nav.res = try req(
        HTTPURLResponse(
          url: page, statusCode: 200, httpVersion: nil, headerFields: hdr.isEmpty ? nil : hdr))
      (nav.main, nav.show) = (main, show)
      var ans: ResPol?
      tab.webView(web, decidePolicyFor: nav) { ans = $0 }
      return ans
    }
    func chal(_ method: String, _ trust: SecTrust? = nil) -> Box<ChalAns> {
      let box = Box<ChalAns>((nil, nil))
      let req = URLAuthenticationChallenge(
        protectionSpace: FakeProtectionSpace(method, trust), proposedCredential: nil,
        previousFailureCount: 0, failureResponse: nil, error: nil, sender: SilentChallengeSender())
      tab.webView(web, didReceive: req) { box.value = ($0, $1) }
      return box
    }
    let att = ["Content-Disposition": "Attachment; filename=a.zip"]
    let down = try testURL("https://down.example/")
    let err = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost,
      userInfo: [NSURLErrorFailingURLErrorKey: down])
    let inter = NSError(
      domain: WKErrorDomain, code: SystemBrowserTab.frameLoadInterruptedByPolicyChange)
    chk(decAct(page) == .allow, decAct(page, dlFlag: true) == .download)
    tab.urlPolicy = RefusingPolicy(host: "a.example")
    chk(
      decAct(page) == .cancel,
      tab.state.lastError == .navigationBlocked(url: page, reason: "not here"))
    tab.urlPolicy = nil
    for (hdr, main, show, exp) in [
      ([:] as [String: String], true, true, ResPol.allow), (att, true, true, .download),
      ([:], true, false, .download), (att, false, true, .allow),
    ] { #expect(try decRes(hdr, main: main, show: show) == exp) }
    tab.webView(web, didFailProvisionalNavigation: nil, withError: err)
    if case .navigationFailed(let rep, _, _) = tab.state.lastError { #expect(rep == down) }
    tab.webView(web, didStartProvisionalNavigation: nil)
    tab.webView(web, didFail: nil, withError: inter)
    #expect(tab.state.lastError == nil)
    tab.webViewWebContentProcessDidTerminate(web)
    let (basic, trust) = (NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodServerTrust)
    let signed = chal(basic)
    let prompt: BrowserAuthPrompt = try del.last()
    prompt.respond(BrowserCredential(username: "user", password: "pw"))
    let authCancel = chal(basic)
    try del.last(BrowserAuthPrompt.self).cancel()
    let (count, trusted) = (del.requested.count, try UntrustedCertificate.trust())
    let badTrust = try UntrustedCertificate.trust()
    let setAnchor =
      SecTrustSetAnchorCertificates(trusted, try req(SecTrustCopyCertificateChain(trusted)))
      == errSecSuccess
    let (okTrust, certCancel) = (chal(trust, trusted), chal(trust, badTrust))
    let firstCert: BrowserCertificatePrompt = try del.last()
    firstCert.cancel()
    let certProc = chal(trust, badTrust)
    try del.last(BrowserCertificatePrompt.self).proceed()
    let (after, cached) = (del.requested.count, chal(trust, badTrust))
    chk(
      tab.state.lastError?.tag == "contentProcessTerminated", prompt.space.host == "a.example",
      prompt.space.isSecure, signed.value.0 == .useCredential, signed.value.1?.user == "user",
      authCancel.value.0 == .cancelAuthenticationChallenge, setAnchor,
      okTrust.value.0 == .performDefaultHandling, del.requested.count == count,
      firstCert.isOverridable, certCancel.value.0 == .cancelAuthenticationChallenge,
      certProc.value.0 == .useCredential, cached.value.0 == .useCredential,
      del.requested.count == after)
    #if os(macOS)
      SystemSideEffects.reset()
      let link = try testURL("mailto:a@example.com")
      chk(decAct(link) == .cancel, SystemSideEffects.record.openedURLs.isEmpty)
      try del.last(BrowserDialogPrompt.self).accept()
      try await waitOK { SystemSideEffects.record.openedURLs == [link] }
      tab.delegate = nil
      chk(decAct(link) == .cancel, tab.state.lastError?.tag == "featureUnsupported")
    #endif
  }

  @Test func delegateDialogsPermissionsChooserPopupsAndWithdrawal() async throws {
    let (tab, del) = try makeSysTab()
    let web = tab.webView
    defer { tab.close() }
    try await loadHTML(tab, "<p>p</p>")
    var (seen, accept, replyText) = ([] as [BrowserDialogPrompt], true, nil as String?)
    del.onPrompt = { prompt in
      guard let dlg: BrowserDialogPrompt = prompt.payload() else { return }
      seen.append(dlg)
      if accept { dlg.accept(text: dlg.kind == .prompt ? replyText : nil) } else { dlg.cancel() }
    }
    func eval(_ code: String) async throws -> SVal { try await tab.evaluateJavaScript(code) }
    _ = try await eval("alert('careful')")
    try await chk(
      seen.last?.kind == .alert, seen.last?.message == "careful",
      eval("confirm('really?')") == .bool(true))
    replyText = "typed"
    #expect(try await eval("prompt('name?', 'init')") == .string("typed"))
    accept = false
    try await chk(eval("prompt('name?') === null") == .bool(true), tab.state.pendingPrompts.isEmpty)
    let (cap, prevUI) = (FrameCatcher(), web.uiDelegate)
    (del.onPrompt, web.uiDelegate) = ({ _ in }, cap)
    _ = try await eval("alert('hi'); 1")
    web.uiDelegate = prevUI
    let frame = try req(cap.frame)
    var permDec: WKPermissionDecision?
    tab.webView(
      web, requestMediaCapturePermissionFor: frame.securityOrigin, initiatedByFrame: frame,
      type: .cameraAndMicrophone
    ) { permDec = $0 }
    let perm: BrowserPermissionPrompt = try del.last()
    _ = (perm.allow(), chk(perm.permissions == [.camera, .microphone], permDec == .grant))
    #if os(macOS)
      var chosen: [URL] = []
      tab.webView(
        web, runOpenPanelWith: fake(FakeOpenPanelParameters()) { $0.multi = true },
        initiatedByFrame: frame
      ) { chosen = $0 ?? [] }
      let chooser: BrowserFileChooserPrompt = try del.last()
      chooser.choose([URL(filePath: "/tmp/a.txt")])
      chk(chooser.mode == .openMultiple, chosen == [URL(filePath: "/tmp/a.txt")])
    #endif
    func openPopup(_ size: CGSize? = nil) throws -> WKWebView? {
      let cfg = WKWebViewConfiguration()
      cfg.websiteDataStore = .nonPersistent()
      return tab.webView(
        web, createWebViewWith: cfg, for: fakeAction(try testURL("https://a.example/popup")),
        windowFeatures: fake(FakeWindowFeatures()) { $0.size = size })
    }
    tab.popupPolicy = .block
    chk(try openPopup() == nil, del.blocked.count == 1)
    (tab.popupPolicy, tab.urlPolicy) = (.allow, RefusingPolicy(host: "a.example"))
    chk(try openPopup() == nil, tab.state.lastError?.tag == "navigationBlocked")
    tab.urlPolicy = RefusingPolicy(host: "other.example")
    _ = try openPopup()
    chk(del.opened.last?.disposition == .foregroundTab)
    _ = try openPopup(dim(300, 200))
    chk(del.opened.last?.disposition == .popup, del.opened.last?.requestedSize == dim(300, 200))
    let (prevReq, orphan) = (del.requested.count, try makeSysTab().0)
    var (scriptEnded, denied) = (false, false)
    Task {
      _ = try? await eval("alert('wait'); 1")
      scriptEnded = true
    }
    try await waitOK { del.requested.count > prevReq }
    tab.close()
    chk(del.cancelled.count == 1, tab.state.pendingPrompts.isEmpty)
    try await waitOK(150) { scriptEnded }
    orphan.delegate = nil
    orphan.present(.permission(permPrompt(origin: "o") { denied = ($0 == .deny) }))
    chk(denied, orphan.state.lastError?.tag == "featureUnsupported")
    orphan.webViewDidClose(orphan.webView)
    chk(orphan.state.isClosed, orphan.webView.uiDelegate == nil)
  }
}
