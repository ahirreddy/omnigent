import CoreGraphics
import Foundation
import Testing

@testable import OmnigentBrowser

private typealias Req = AgentBrowserActionRequest
private typealias Val = AgentJSONValue
private typealias Rules = BrowserURLRules
private let visibleBtn = #"{"x":1,"y":1,"width":5,"height":5,"editable":false,"tag":"button"}"#

@MainActor
@Suite("Agent browser controller, WebKit, and URL rules", .serialized)
struct AgentBrowserTests {
  private func agentEng() -> FakeEngine { FakeEngine(.chromium, agentMode: true) }
  private func req(_ action: String, _ args: [String: Val] = [:], conv: String = "conv_1") -> Req {
    Req(actionID: "baction_\(action)", action: action, args: args, conversationID: conv)
  }
  private func makeAgent(
    _ eng: FakeEngine? = nil, policy: any BrowserURLPolicy = Rules(),
    timeout: Duration = .seconds(2)
  ) -> AgentBrowserController {
    AgentBrowserController(
      provider: eng ?? agentEng(), engine: .chromium, urlPolicy: policy, actionTimeout: timeout)
  }
  private func run(
    _ agent: AgentBrowserController, _ act: String, _ args: [String: Val] = [:],
    conv: String = "conv_1"
  ) async -> AgentBrowserActionResult {
    await agent.perform(req(act, args, conv: conv))
  }
  private func jsonRT<Item: Codable & Equatable>(_ val: Item) throws -> Bool {
    try JSONDecoder().decode(Item.self, from: try JSONEncoder().encode(val)) == val
  }

  @Test func navigatePolicyValidationWireAndURLRules() async throws {
    let rules = Rules(allow: ["example.com"])
    let (deniedEng, okEng) = (agentEng(), agentEng())
    let denied = await run(
      makeAgent(deniedEng, policy: rules), "navigate", ["url": "https://evil.test/"])
    let deniedTab = try #require(deniedEng.tabs.first)
    #expect(!denied.ok && denied.error?.contains("not on the allow list") == true)
    #expect(deniedTab.loads.isEmpty && deniedTab.urlPolicy?.rules == rules)
    let loaded = await run(makeAgent(okEng), "navigate", ["url": "https://example.com/"])
    let okTab = try #require(okEng.tabs.first)
    #expect(loaded.ok && loaded.data["final_url"] == "https://example.com/")
    #expect(okTab.urlPolicy?.rules == Rules())
    okTab.state.lastError = .navigationFailed(url: nil, code: -105, message: "name not resolved")
    let failed = await run(makeAgent(okEng), "wait_for_load")
    #expect(!failed.ok && failed.error?.contains("name not resolved") == true)
    for (badReq, msg): (Req, String) in [
      (req("frobnicate"), "Unknown browser action: frobnicate"),
      (req("click", ["ref": .number(-1)]), "ref must be a positive integer"),
      (req("type", ["ref": .number(1)]), "text is required"),
      (req("navigate", ["url": "not a url"]), "absolute URL"),
    ] {
      let res = await makeAgent().perform(badReq)
      #expect(!res.ok && res.error?.contains(msg) == true)
    }
    let ref = AgentElementTarget.ref(1, snapshotID: nil)
    let clickA: [String: Val] = ["ref": .number(1), "button": "right", "double_click": .bool(true)]
    for (item, exp): (Req, AdvancedBrowserAction) in [
      (req("click", clickA), .click(ref, .right, count: 2)),
      (req("press_key", ["key": "Shift+Tab"]), .press(.tab, .shift, nil)),
      (req("drag", ["start_ref": .number(1), "end_selector": "#d"]), .drag(ref, .selector("#d"))),
      (req("scroll", ["direction": "down", "amount": .number(9)]), .scroll(nil, .down, amount: 9)),
      (req("go_back"), .history(.back)),
    ] { #expect(try AdvancedBrowserAction.parse(action: item.action, args: item.args) == exp) }
    let rawEvt =
      #"{"type":"browser.action_request","action_id":"b1","action":"type","args":{"ref":2,"text":"hi"}}"#
    let parsed = try Req(eventJSON: Data(rawEvt.utf8), conversationID: "conv")
    #expect(parsed.actionID == "b1" && parsed.args["text"] == "hi")
    let badEvt = Data(#"{"type":"ui.open_file","action_id":"b","action":"x"}"#.utf8)
    #expect(throws: BrowserError.self) { try Req(eventJSON: badEvt, conversationID: "c") }
    let failData = try AgentBrowserActionResult.failure("boom").jsonData()
    #expect(String(bytes: failData, encoding: .utf8) == #"{"error":"boom","ok":false}"#)
    let val = Val.object(["n": .null, "b": .bool(true), "x": .number(1.5), "a": .array(["a"])])
    #expect(try jsonRT(val))
    func allowed(_ rules: Rules, _ raw: String) throws -> Bool {
      rules.evaluate(try testURL(raw)) == .allow
    }
    let def = Rules()
    for (raw, ok) in [
      ("https://example.com/p", true), ("http://93.184.216.34/", true), ("about:blank", true),
      ("http://[2606:4700::1111]/", true), ("file:///etc/passwd", false),
      ("javascript:alert(1)", false), ("http://localhost:8080/", false), ("http://[::1]/", false),
      ("http://169.254.169.254/m", false), ("http://10.1.2.3/", false),
      ("http://[fd00::1]/", false), ("http://[::ffff:10.0.0.1]/", false),
    ] { #expect(try allowed(def, raw) == ok, "\(raw)") }
    let custom = Rules(
      allow: ["example.com", "*.docs.test"], deny: ["admin.example.com"], allowLoopback: true)
    for (raw, ok) in [
      ("https://www.example.com/", true), ("https://docs.test/", true),
      ("https://admin.example.com/", false), ("https://other.test/", false),
      ("http://127.0.0.1:3000/", true), ("http://10.0.0.1/", false),
    ] { #expect(try allowed(custom, raw) == ok, "\(raw)") }
    #expect(try allowed(.unrestricted, "file:///tmp/x.html"))
    #expect(try jsonRT(custom))
  }

  @Test func snapshotClickTypePressScrollEvaluateAndRecovery() async throws {
    let eng = agentEng()
    let agent = makeAgent(eng)
    let snapJSON =
      #"{"snapshot_id":"snap-1","url":"https://example.com/","title":"T","tree":"- button \"Go\" [ref=1]"}"#
    eng.configure = {
      $0.respond = { script in
        #expect(script.contains("window.__omni_refs__ = new Map()"))
        return .string(snapJSON)
      }
    }
    let snap = await run(agent, "snapshot")
    #expect(snap.ok && snap.data["snapshot_id"] == "snap-1")
    let tab = try #require(eng.tabs.first)
    let btnBox = #"{"x":40,"y":25,"width":80,"height":30,"editable":false,"tag":"button"}"#
    tab.respond = { _ in .string(btnBox) }
    let clicked = await run(agent, "click", ["ref": .number(3), "snapshot_id": "snap-9"])
    #expect(clicked.ok && tab.recorder.clicks == [CGPoint(x: 40, y: 25)])
    let staleErr = #"{"error":"ref 3 not in snapshot — call browser_snapshot again"}"#
    tab.respond = { _ in .string(staleErr) }
    let stale = await run(agent, "click", ["ref": .number(3)])
    #expect(!stale.ok && stale.error?.contains("not in snapshot") == true)
    #expect(tab.recorder.clicks.count == 1)
    func typeResp(_ val: String) -> (String) throws(BrowserError) -> BrowserScriptValue {
      let box = #"{"x":10,"y":12,"width":200,"height":20,"editable":true,"tag":"input"}"#
      return { script in
        if script.contains("scrollIntoView") { return .string(box) }
        if script.contains("hasValue") { return .string(#"{"value":"\#(val)","hasValue":true}"#) }
        return script.contains("focused") ? .string(#"{"focused":true}"#) : .undefined
      }
    }
    tab.respond = typeResp("hello agent")
    let typed = await run(agent, "type", ["selector": "#name", "text": "hello agent"])
    #expect(typed.ok && tab.recorder.clicks.last == CGPoint(x: 10, y: 12))
    #expect(tab.recorder.inserted == ["hello agent"])
    tab.respond = typeResp("")
    let missing = await run(agent, "type", ["selector": "#name", "text": "hello"])
    #expect(!missing.ok && missing.error?.contains("did not reach") == true)
    tab.respond = { _ in .string(#"{"x":640,"y":400}"#) }
    let pressed = await run(agent, "press", ["key": "Enter", "modifiers": .array(["Shift"])])
    let scrolled = await run(agent, "scroll", ["delta_y": .number(300)])
    let shot = await run(agent, "screenshot")
    #expect(pressed.ok && scrolled.ok && shot.dataURL == "data:image/png;base64,iVBORw==")
    #expect(tab.recorder.presses.first?.0 == .enter && tab.recorder.presses.first?.1 == .shift)
    #expect(tab.recorder.scrolls.first == 300)
    tab.respond = { _ in .object(["n": .number(.nan), "a": .array([.bool(true), .undefined])]) }
    let eval = await run(agent, "evaluate", ["expression": "x"])
    #expect(eval.data["value"] == .object(["n": .null, "a": .array([.bool(true), .null])]))
    for (ans, msg) in [
      ("{", "malformed JSON"),
      (#"{"x":1,"y":1,"width":0,"height":0,"editable":false,"tag":"div"}"#, "no visible box"),
    ] {
      tab.respond = { _ in .string(ans) }
      let bad = await run(agent, "click", ["selector": "button"])
      #expect(bad.error?.contains(msg) == true)
    }
    let stuck = agentEng()
    stuck.configure = { stuckTab in
      stuckTab.respond = { _ in .string(visibleBtn) }
      stuckTab.recorder.onClick = { [weak stuckTab] in stuckTab?.state.isLoading = true }
    }
    let timedOut = await run(
      makeAgent(stuck, timeout: .milliseconds(50)), "click", ["selector": "a"])
    #expect(timedOut.error?.contains("did not finish loading") == true)
    tab.pageNotReady = true
    let waited = await run(agent, "wait_for_load")
    #expect(waited.ok && !tab.pageNotReady)
    tab.close()
    let respawn = await run(agent, "screenshot")
    #expect(respawn.ok && eng.tabs.count == 2)
  }

  @Test func headlessPromptsIsolationAndWebKitActions() async throws {
    let eng = agentEng()
    var answers: [String: Bool] = [:]
    eng.configure = { tab in
      tab.respond = { _ in .string(visibleBtn) }
      tab.recorder.onClick = { [weak tab] in
        guard let tab else { return }
        let crt = BrowserCertificatePrompt(
          url: URL(string: "https://a.example/"), message: "u", errorCode: 1, subject: "",
          issuer: "", isOverridable: true
        ) { answers["cert"] = !$0 }
        let items: [BrowserPrompt] = [
          .dialog(dlgPrompt(.alert, msg: "Hi") { acc, _ in answers["alert"] = acc }),
          .permission(permPrompt { answers["perm"] = ($0 == .deny) }), .certificateError(crt),
        ]
        for item in items { tab.delegate?.tab(tab, didRequest: item) }
      }
    }
    let agent = makeAgent(eng)
    let clicked = await run(agent, "click", ["selector": "button"], conv: "conv_a")
    #expect(clicked.ok && answers == ["alert": true, "perm": true, "cert": true])
    if case .array(let dialogs)? = clicked.data["dialogs"] { #expect(dialogs.count == 3) }
    let tab = try #require(eng.tabs.first)
    var cancels = 0
    let dlItem = BrowserDownload(
      url: try testURL("https://a.example/a"), suggestedName: "a", destination: URL(filePath: "/a"),
      engine: .chromium, totalBytes: nil, cancel: { cancels += 1 })
    agent.tab(tab, didStart: dlItem)
    #expect(cancels == 1)
    _ = await run(agent, "screenshot", conv: "conv_b")
    #expect(eng.tabs.map(\.profile) == [.ephemeral("agent:conv_a"), .ephemeral("agent:conv_b")])
    let pop = FakeTab(profile: tab.profile, agentMode: true)
    let popEvt = BrowserPopup(
      tab: pop, opener: tab, targetURL: URL(string: "https://example.com/p"), disposition: .popup,
      requestedSize: nil)
    agent.tab(tab, didOpen: popEvt)
    #expect(agent.activeTab(conversationID: "conv_a") === pop)
    pop.close()
    #expect(agent.activeTab(conversationID: "conv_a") === tab)
    let opened = await run(
      agent, "tabs", ["action": "new", "url": "https://example.com/"], conv: "conv_a")
    let id = try #require(opened.data["tab_id"]?.stringValue)
    let closeArgs: [String: Val] = ["action": "close", "tab_id": .string(id)]
    let foreign = await run(agent, "tabs", closeArgs, conv: "conv_b")
    let closed = await run(agent, "tabs", closeArgs, conv: "conv_a")
    #expect(!foreign.ok && closed.data["closed_tab_id"] == .string(id))
    agent.closeAll()
    #expect(eng.tabs.allSatisfy { $0.state.isClosed })
    let userProf = BrowserUserProfile(name: "Person", color: .blue).browserProfile
    let guarded = AgentBrowserController(
      provider: agentEng(), engine: .chromium, urlPolicy: Rules(), profile: { _ in userProf },
      actionTimeout: .seconds(2))
    let refused = await run(guarded, "screenshot")
    #expect(!refused.ok && refused.error?.contains("user's browser profile") == true)
    let page = try tmpDir().appending(path: "form.html")
    let html =
      #"<!doctype html><title>Agent form</title><body><input id=name placeholder="Your name">"#
      + #"<button id=go onclick="window.clicks=(window.clicks||0)+1">Go</button></body>"#
    try html.write(to: page, atomically: true, encoding: .utf8)
    let wkAgent = AgentBrowserController(
      provider: DefaultBrowserEngineProvider(), engine: .system, urlPolicy: Rules.unrestricted)
    defer { wkAgent.closeAll() }
    let nav = await run(wkAgent, "navigate", ["url": .string(page.absoluteString)])
    let typed = await run(wkAgent, "type", ["selector": "#name", "text": "hello webkit"])
    let wkClick = await run(wkAgent, "click", ["selector": "#go"])
    let clicks = await run(wkAgent, "evaluate", ["expression": "window.clicks"])
    #expect(nav.ok && nav.data["title"] == "Agent form" && typed.ok && wkClick.ok)
    #expect(clicks.data["value"] == .number(1))
    let snap = await run(wkAgent, "snapshot")
    let tree = snap.data["tree"]?.stringValue ?? ""
    #expect(tree.contains("- textbox \"Your name\" [ref=1]"))
    #expect(tree.contains("- button \"Go\" [ref=2]"))
    let snapID = snap.data["snapshot_id"] ?? .null
    let refType = await run(
      wkAgent, "type", ["ref": .number(1), "snapshot_id": snapID, "text": "replaced"])
    let stale = await run(wkAgent, "click", ["ref": .number(1), "snapshot_id": "old"])
    let shot = await run(wkAgent, "screenshot")
    #expect(refType.ok && stale.error?.contains("was superseded") == true)
    #expect(shot.dataURL?.hasPrefix("data:image/png;base64,") == true)
  }
}
