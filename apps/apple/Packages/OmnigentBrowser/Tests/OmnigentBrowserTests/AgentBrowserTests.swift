import Foundation
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
final class RecordingAgentInput: BrowserAgentInput {
  var isRendererDirect: Bool { true }
  var needsHostWindow = false
  private(set) var preparedViewport: CGSize?
  private(set) var holds: [Bool] = []
  private(set) var clicks: [CGPoint] = []
  private(set) var inserted: [String] = []
  private(set) var presses: [(BrowserAgentKey, BrowserAgentModifiers)] = []
  struct Scroll: Equatable {
    let point: CGPoint
    let deltaX: Double
    let deltaY: Double
  }
  private(set) var scrolls: [Scroll] = []
  var onClick: (() -> Void)?

  func prepareForAgent(viewport: CGSize) { preparedViewport = viewport }
  func holdForAgent(_ held: Bool) { holds.append(held) }
  func click(at point: CGPoint, clickCount: Int) throws(BrowserError) { clicks.append(point); onClick?() }
  func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) throws(BrowserError) {
    scrolls.append(Scroll(point: point, deltaX: deltaX, deltaY: deltaY))
  }
  func insertText(_ text: String) throws(BrowserError) { inserted.append(text) }
  func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) throws(BrowserError) {
    presses.append((key, modifiers))
  }
}

@MainActor
final class AgentFakeTab: BrowserTab {
  let engineKind = BrowserEngineKind.chromium
  let profile: BrowserProfile
  let state = BrowserTabState()
  let platformView = BrowserPlatformView(frame: .zero)
  weak var delegate: (any BrowserTabDelegate)?
  var popupPolicy = BrowserPopupPolicy.allow
  var urlPolicy: (any BrowserURLPolicy)?
  let recorder = RecordingAgentInput()
  var agentInput: any BrowserAgentInput { recorder }
  private(set) var loads: [URL] = []
  private(set) var policyAtLoad: [BrowserURLRules?] = []
  private(set) var scripts: [String] = []
  var title = "Agent page"
  var snapshotPNG = Data([0x89, 0x50, 0x4E, 0x47])
  var pageNotReady = false
  var respond: (String) throws(BrowserError) -> BrowserScriptValue = { _ in .undefined }

  init(profile: BrowserProfile) { self.profile = profile }

  func load(_ url: URL) {
    loads.append(url)
    policyAtLoad.append(urlPolicy?.rules)
    state.url = url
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
  func stopFinding() {}
  func setZoomFactor(_ factor: Double) {}
  func setAudioMuted(_ muted: Bool) {}
  func showDevTools() throws(BrowserError) {}
  func close() { state.isClosed = true }
  var navigationHistory: BrowserNavigationHistory { .empty }
  var engineRestoreData: Data? { nil }
  func restoreEngineState(_ data: Data) -> Bool { false }
  func printPage() throws(BrowserError) {}
  func viewSourceURL() throws(BrowserError) -> URL { throw .tabNotReady }
  func takeSnapshotPNG() throws(BrowserError) -> Data { snapshotPNG }
  func find(_ text: String, forward: Bool, caseSensitive: Bool) throws(BrowserError) -> BrowserFindResult {
    BrowserFindResult(matchFound: false, matchCount: nil, activeMatch: nil)
  }
  func evaluateJavaScript(_ script: String) throws(BrowserError) -> BrowserScriptValue {
    scripts.append(script)
    if script.contains("document.readyState") {
      if pageNotReady { pageNotReady = false; throw .tabNotReady }
      return .string(
        #"{"href":"\#(state.url?.absoluteString ?? "about:blank")","readyState":"complete","title":"\#(title)"}"#
      )
    }
    return try respond(script)
  }
}

@MainActor
final class AgentFakeEngine: BrowserEngine, BrowserEngineProvider {
  let kind = BrowserEngineKind.chromium
  private(set) var tabs: [AgentFakeTab] = []
  var configure: (AgentFakeTab) -> Void = { _ in }

  var offeredEngines: [BrowserEngineKind] { [.chromium] }
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability { .available }
  func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine { self }

  func makeTab(profile: BrowserProfile, initialURL: URL?) throws(BrowserError) -> any BrowserTab {
    let tab = AgentFakeTab(profile: profile)
    configure(tab)
    tabs.append(tab)
    return tab
  }

  func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) throws(BrowserError) {}

  func deleteProfileData(_ profile: BrowserProfile) throws(BrowserError) {}
}

nonisolated struct AgentInvalidCase: Sendable, CustomTestStringConvertible {
  let action: String
  let args: [String: AgentJSONValue]
  let message: String
  var testDescription: String { "\(action) \(message)" }
}

nonisolated let agentInvalidCases: [AgentInvalidCase] = [
  AgentInvalidCase(action: "frobnicate", args: [:], message: "Unknown browser action: frobnicate"),
  AgentInvalidCase(action: "click", args: ["ref": .number(-1)], message: "ref must be a positive integer"),
  AgentInvalidCase(action: "type", args: ["ref": .number(1)], message: "text is required"),
  AgentInvalidCase(action: "navigate", args: ["url": "not a url"], message: "absolute URL"),
  AgentInvalidCase(action: "press", args: ["key": "Hyper"], message: "Unknown key"),
  AgentInvalidCase(action: "scroll", args: ["delta_x": "far"], message: "delta_x must be a number"),
]

private let visibleButton = #"{"x":1,"y":1,"width":5,"height":5,"editable":false,"tag":"button"}"#

@MainActor
@Suite("Agent browser controller")
struct AgentBrowserControllerTests {
  private func request(
    _ action: String, _ args: [String: AgentJSONValue] = [:], conversation: String = "conv_1"
  ) -> AgentBrowserActionRequest {
    AgentBrowserActionRequest(
      actionID: "baction_\(action)", action: action, args: args, conversationID: conversation)
  }

  private func controller(
    _ engine: AgentFakeEngine, policy: any BrowserURLPolicy = BrowserURLRules(),
    timeout: Duration = .seconds(2)
  ) -> AgentBrowserController {
    AgentBrowserController(
      provider: engine, engine: .chromium, urlPolicy: policy, actionTimeout: timeout)
  }

  private func engine(answering answer: String) -> AgentFakeEngine {
    let engine = AgentFakeEngine()
    engine.configure = { $0.respond = { _ in .string(answer) } }
    return engine
  }

  @Test func navigateRespectsPolicyAndReportsResultOrFailure() async throws {
    let deniedEngine = AgentFakeEngine()
    let rules = BrowserURLRules(allow: ["example.com"])
    let denied = await controller(deniedEngine, policy: rules).perform(
      request("navigate", ["url": .string("https://evil.test/")]))
    #expect(!denied.ok && denied.error?.contains("not on the allow list") == true)
    let deniedTab = try #require(deniedEngine.tabs.first)
    #expect(deniedTab.loads.isEmpty && deniedTab.urlPolicy?.rules == rules)

    let okEngine = AgentFakeEngine()
    let loaded = await controller(okEngine).perform(
      request("navigate", ["url": .string("https://example.com/")]))
    #expect(loaded.ok && loaded.data["final_url"] == .string("https://example.com/"))
    #expect(try #require(okEngine.tabs.first).policyAtLoad == [BrowserURLRules()])

    let failingEngine = AgentFakeEngine()
    failingEngine.configure = {
      $0.state.lastError = .navigationFailed(url: nil, code: -105, message: "name not resolved")
    }
    let failed = await controller(failingEngine).perform(request("wait_for_load"))
    #expect(!failed.ok && failed.error?.contains("name not resolved") == true)
  }

  @Test(arguments: agentInvalidCases)
  func argumentValidation(_ invalid: AgentInvalidCase) async {
    let result = await controller(AgentFakeEngine()).perform(request(invalid.action, invalid.args))
    #expect(!result.ok && result.error?.contains(invalid.message) == true)
  }

  @Test func snapshotClickByRefAndStaleRef() async throws {
    let snapEngine = AgentFakeEngine()
    snapEngine.configure = {
      $0.respond = { script in
        #expect(script.contains("window.__omni_refs__ = new Map()"))
        return .string(
          #"{"snapshot_id":"snap-1","url":"https://example.com/","title":"T","tree":"- button \"Go\" [ref=1]"}"#
        )
      }
    }
    let snap = await controller(snapEngine).perform(request("snapshot"))
    #expect(snap.ok && snap.data["snapshot_id"] == .string("snap-1"))

    let clickEngine = engine(
      answering: #"{"x":40,"y":25,"width":80,"height":30,"editable":false,"tag":"button"}"#)
    let clicked = await controller(clickEngine).perform(
      request("click", ["ref": .number(3), "snapshot_id": .string("snap-9")]))
    #expect(clicked.ok && clickEngine.tabs.first?.recorder.clicks == [CGPoint(x: 40, y: 25)])

    let staleEngine = engine(
      answering: #"{"error":"ref 3 not in snapshot — call browser_snapshot again"}"#)
    let stale = await controller(staleEngine).perform(request("click", ["ref": .number(3)]))
    #expect(!stale.ok && stale.error?.contains("not in snapshot") == true)
    #expect(staleEngine.tabs.first?.recorder.clicks.isEmpty == true)
  }

  @Test func typeVerifiesArrivalAndFailsWhenMissing() async throws {
    func typingEngine(value: String) -> AgentFakeEngine {
      let engine = AgentFakeEngine()
      engine.configure = { tab in
        tab.respond = { script in
          if script.contains("scrollIntoView") {
            return .string(#"{"x":10,"y":12,"width":200,"height":20,"editable":true,"tag":"input"}"#)
          }
          if script.contains("hasValue") { return .string(#"{"value":"\#(value)","hasValue":true}"#) }
          if script.contains("focused") { return .string(#"{"focused":true}"#) }
          return .undefined
        }
      }
      return engine
    }

    let okEngine = typingEngine(value: "hello agent")
    let ok = await controller(okEngine).perform(
      request("type", ["selector": .string("#name"), "text": .string("hello agent")]))
    #expect(ok.ok)
    let tab = try #require(okEngine.tabs.first)
    #expect(tab.recorder.clicks == [CGPoint(x: 10, y: 12)] && tab.recorder.inserted == ["hello agent"])

    let missing = await controller(typingEngine(value: "")).perform(
      request("type", ["selector": .string("#name"), "text": .string("hello")]))
    #expect(!missing.ok && missing.error?.contains("did not reach") == true)
  }

  @Test func pressScrollScreenshotAndEvaluate() async throws {
    let fakeEngine = engine(answering: #"{"x":640,"y":400}"#)
    let agent = controller(fakeEngine)
    let pressed = await agent.perform(
      request("press", ["key": .string("Enter"), "modifiers": .array([.string("Shift")])]))
    let scrolled = await agent.perform(request("scroll", ["delta_y": .number(300)]))
    let shot = await agent.perform(request("screenshot"))
    #expect(pressed.ok && scrolled.ok && shot.dataURL == "data:image/png;base64,iVBORw==")
    let tab = try #require(fakeEngine.tabs.first)
    #expect(tab.recorder.presses.first?.0 == .enter && tab.recorder.presses.first?.1 == .shift)
    #expect(tab.recorder.scrolls.first?.deltaY == 300)

    tab.respond = { _ in .object(["n": .number(.nan), "a": .array([.bool(true), .undefined])]) }
    let eval = await agent.perform(request("evaluate", ["expression": "x"]))
    #expect(eval.data["value"] == .object(["n": .null, "a": .array([.bool(true), .null])]))
  }

  @Test func promptsDownloadsAndStrangerTabsHandledHeadlessly() async throws {
    let fakeEngine = AgentFakeEngine()
    var answers: [String: Bool] = [:]
    fakeEngine.configure = { tab in
      tab.respond = { _ in .string(visibleButton) }
      tab.recorder.onClick = { [weak tab] in
        guard let tab else { return }
        tab.delegate?.tab(
          tab,
          didRequest: .dialog(
            BrowserDialogPrompt(kind: .alert, origin: nil, message: "Hi", defaultText: "") {
              accepted, _ in answers["alert"] = accepted
            }))
        tab.delegate?.tab(
          tab,
          didRequest: .permission(
            BrowserPermissionPrompt(origin: "https://a.test", permissions: .camera) {
              answers["perm"] = ($0 == .deny)
            }))
        tab.delegate?.tab(
          tab,
          didRequest: .certificateError(
            BrowserCertificatePrompt(
              url: URL(string: "https://a.example/"), message: "untrusted", errorCode: 1,
              subject: "", issuer: "", isOverridable: true
            ) { answers["cert"] = !$0 }))
      }
    }
    let agent = controller(fakeEngine)
    let clicked = await agent.perform(request("click", ["selector": "button"]))
    #expect(clicked.ok && answers == ["alert": true, "perm": true, "cert": true])
    guard case .array(let dialogs)? = clicked.data["dialogs"] else {
      Issue.record("expected dialogs array")
      return
    }
    #expect(dialogs.count == 3)

    let tab = try #require(fakeEngine.tabs.first)
    var cancels = 0
    agent.tab(
      tab,
      didStart: BrowserDownload(
        url: try testURL("https://a.example/a"), suggestedName: "a",
        destination: URL(filePath: "/a"), engine: .chromium, totalBytes: nil,
        cancel: { cancels += 1 }))
    #expect(cancels == 1)

    let stranger = AgentFakeTab(profile: .ephemeral("stranger"))
    let strangerPopup = AgentFakeTab(profile: .ephemeral("stranger"))
    agent.tab(
      stranger,
      didOpen: BrowserPopup(
        tab: strangerPopup, opener: stranger, targetURL: nil, disposition: .popup,
        requestedSize: nil))
    #expect(strangerPopup.state.isClosed)
  }

  @Test func conversationsIsolateProfilesPopupsTabsAndRefuseUserProfiles() async throws {
    let fakeEngine = AgentFakeEngine()
    let agent = controller(fakeEngine)
    _ = await agent.perform(request("screenshot", conversation: "conv_a"))
    _ = await agent.perform(request("screenshot", conversation: "conv_b"))
    #expect(fakeEngine.tabs.map(\.profile) == [.ephemeral("agent:conv_a"), .ephemeral("agent:conv_b")])

    let opener = fakeEngine.tabs[0]
    let popup = AgentFakeTab(profile: opener.profile)
    agent.tab(
      opener,
      didOpen: BrowserPopup(
        tab: popup, opener: opener, targetURL: URL(string: "https://example.com/p"),
        disposition: .popup, requestedSize: nil))
    #expect(agent.activeTab(conversationID: "conv_a") === popup)
    popup.close()
    #expect(agent.activeTab(conversationID: "conv_a") === opener)

    let opened = await agent.perform(
      request("tabs", ["action": "new", "url": "https://example.com/"], conversation: "conv_a"))
    let id = try #require(opened.data["tab_id"]?.stringValue)
    let foreign = await agent.perform(
      request("tabs", ["action": "close", "tab_id": .string(id)], conversation: "conv_b"))
    #expect(!foreign.ok)
    let closed = await agent.perform(
      request("tabs", ["action": "close", "tab_id": .string(id)], conversation: "conv_a"))
    #expect(closed.data["closed_tab_id"] == .string(id))

    agent.closeAll()
    #expect(fakeEngine.tabs.allSatisfy { $0.state.isClosed })

    let userProfile = BrowserUserProfile(name: "Person", color: .blue).browserProfile
    let guarded = AgentBrowserController(
      provider: AgentFakeEngine(), engine: .chromium, urlPolicy: BrowserURLRules(),
      profile: { _ in userProfile }, actionTimeout: .seconds(2))
    let refused = await guarded.perform(request("screenshot"))
    #expect(!refused.ok && refused.error?.contains("user's browser profile") == true)
  }

  @Test func badScriptAnswersTimeoutsCancellationAndRecovery() async throws {
    let malformed = await controller(engine(answering: "{")).perform(
      request("click", ["selector": "button"]))
    #expect(malformed.error?.contains("malformed JSON") == true)

    let hidden = await controller(
      engine(answering: #"{"x":1,"y":1,"width":0,"height":0,"editable":false,"tag":"div"}"#)
    ).perform(request("click", ["selector": "button"]))
    #expect(hidden.error?.contains("no visible box") == true)

    let unfocused = await controller(engine(answering: #"{"focused":false}"#)).perform(
      request("press", ["key": "Enter", "selector": "input"]))
    #expect(unfocused.error?.contains("did not take focus") == true)

    let stuck = engine(answering: visibleButton)
    let prevConfig = stuck.configure
    stuck.configure = { tab in
      prevConfig(tab)
      tab.recorder.onClick = { [weak tab] in tab?.state.isLoading = true }
    }
    let timedOut = await controller(stuck, timeout: .milliseconds(50)).perform(
      request("click", ["selector": "a"]))
    #expect(timedOut.error?.contains("did not finish loading") == true)

    let recoveryEngine = AgentFakeEngine()
    let agent = controller(recoveryEngine)
    _ = await agent.perform(request("screenshot"))
    let firstTab = try #require(recoveryEngine.tabs.first)
    firstTab.pageNotReady = true
    #expect(await agent.perform(request("wait_for_load")).ok && !firstTab.pageNotReady)
    firstTab.state.isLoading = true
    let wait = Task { () -> String? in
      do throws(BrowserError) {
        _ = try await agent.waitForLoad(firstTab, expecting: nil, timeout: .seconds(5))
        return nil
      } catch { return error.localizedDescription }
    }
    try await Task.sleep(for: .milliseconds(20))
    wait.cancel()
    #expect(await wait.value?.contains("cancelled") == true)
    firstTab.close()
    #expect(await agent.perform(request("screenshot")).ok && recoveryEngine.tabs.count == 2)
  }

  @Test func wireFormatJSONAndExpandedActions() throws {
    let ref = AgentElementTarget.ref(1, snapshotID: nil)
    #expect(
      try AdvancedBrowserAction.parse(
        action: "click", args: ["ref": .number(1), "button": "right", "double_click": .bool(true)])
        == .click(ref, .right, count: 2))
    #expect(
      try AdvancedBrowserAction.parse(action: "press_key", args: ["key": "Shift+Tab"])
        == .press(.tab, .shift, nil))
    #expect(
      try AdvancedBrowserAction.parse(
        action: "drag", args: ["start_ref": .number(1), "end_selector": "#destination"])
        == .drag(ref, .selector("#destination")))
    #expect(
      try AdvancedBrowserAction.parse(
        action: "scroll", args: ["direction": "down", "amount": .number(100)])
        == .scroll(nil, .down, amount: 100))
    #expect(try AdvancedBrowserAction.parse(action: "go_back", args: [:]) == .history(.back))

    let json = Data(
      #"{"type":"browser.action_request","action_id":"baction_1","action":"type","args":{"ref":2,"text":"hi"}}"#
        .utf8)
    let parsed = try AgentBrowserActionRequest(eventJSON: json, conversationID: "conv_9")
    #expect(parsed.actionID == "baction_1" && parsed.args["text"] == .string("hi"))
    #expect(throws: BrowserError.self) {
      try AgentBrowserActionRequest(
        eventJSON: Data(#"{"type":"ui.open_file","action_id":"b","action":"x"}"#.utf8),
        conversationID: "c")
    }
    let failureData = try AgentBrowserActionResult.failure("boom").jsonData()
    #expect(String(bytes: failureData, encoding: .utf8) == #"{"error":"boom","ok":false}"#)

    let value = AgentJSONValue.object([
      "null": .null, "bool": .bool(true), "number": .number(1.5), "array": .array(["a"]),
    ])
    #expect(try JSONDecoder().decode(AgentJSONValue.self, from: try JSONEncoder().encode(value)) == value)
  }
}

@MainActor
@Suite("Agent browser on WebKit", .serialized)
struct AgentBrowserWebKitTests {
  @Test func navigateTypeClickAndSnapshot() async throws {
    let directory = try temporaryDirectory()
    let page = directory.appending(path: "form.html")
    try """
    <!doctype html><title>Agent form</title><body>
    <input id=name placeholder="Your name">
    <button id=go onclick="window.clicks = (window.clicks || 0) + 1">Go</button>
    </body>
    """.write(to: page, atomically: true, encoding: .utf8)
    let agent = AgentBrowserController(
      provider: DefaultBrowserEngineProvider(), engine: .system,
      urlPolicy: BrowserURLRules.unrestricted)
    defer { agent.closeAll() }
    func run(_ action: String, _ args: [String: AgentJSONValue] = [:]) async
      -> AgentBrowserActionResult
    {
      await agent.perform(
        AgentBrowserActionRequest(
          actionID: "baction_\(action)", action: action, args: args, conversationID: "webkit"))
    }
    let navigated = await run("navigate", ["url": .string(page.absoluteString)])
    #expect(navigated.ok && navigated.data["title"] == "Agent form")
    #expect(await run("type", ["selector": "#name", "text": "hello webkit"]).ok)
    #expect(await run("click", ["selector": "#go"]).ok)
    #expect(await run("evaluate", ["expression": "window.clicks"]).data["value"] == .number(1))

    let snapshot = await run("snapshot")
    let tree = snapshot.data["tree"]?.stringValue ?? ""
    #expect(tree.contains("- textbox \"Your name\" [ref=1]"))
    #expect(tree.contains("- button \"Go\" [ref=2]"))
    #expect(
      await run(
        "type",
        ["ref": .number(1), "snapshot_id": snapshot.data["snapshot_id"] ?? .null, "text": "replaced"]
      ).ok)
    let stale = await run("click", ["ref": .number(1), "snapshot_id": "old"])
    #expect(stale.error?.contains("was superseded") == true)
    let shot = await run("screenshot")
    #expect(shot.dataURL?.hasPrefix("data:image/png;base64,") == true)
  }
}

@Suite("URL rules")
struct AgentURLRulesTests {
  private func allowed(_ rules: BrowserURLRules, _ url: String) throws -> Bool {
    rules.evaluate(try #require(URL(string: url))) == .allow
  }

  @Test func defaultsAllowPublicWebAndBlockPrivateOrUnsafeAddresses() throws {
    let rules = BrowserURLRules()
    #expect(try allowed(rules, "https://example.com/path"))
    #expect(try allowed(rules, "http://93.184.216.34/"))
    #expect(try allowed(rules, "http://[2606:4700::1111]/"))
    #expect(try allowed(rules, "about:blank"))
    for blocked in [
      "file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi",
      "http://localhost:8080/", "http://127.0.0.1/", "http://[::1]/",
      "http://169.254.169.254/latest/meta-data", "http://10.1.2.3/",
      "http://192.168.1.1/", "http://[fd00::1]/", "http://[::ffff:10.0.0.1]/",
    ] {
      #expect(try !allowed(rules, blocked), "\(blocked)")
    }
  }

  @Test func allowDenyPrecedenceLoopbackAndCodable() throws {
    let rules = BrowserURLRules(
      allow: ["example.com", "*.docs.test"], deny: ["admin.example.com"], allowLoopback: true)
    #expect(try allowed(rules, "https://www.example.com/"))
    #expect(try allowed(rules, "https://docs.test/"))
    #expect(try !allowed(rules, "https://admin.example.com/"))
    #expect(try !allowed(rules, "https://other.test/"))
    #expect(try allowed(rules, "http://127.0.0.1:3000/"))
    #expect(try !allowed(rules, "http://10.0.0.1/"))
    #expect(try allowed(.unrestricted, "file:///tmp/x.html"))
    let decoded = try JSONDecoder().decode(
      BrowserURLRules.self, from: try JSONEncoder().encode(rules))
    #expect(decoded == rules)
  }
}
