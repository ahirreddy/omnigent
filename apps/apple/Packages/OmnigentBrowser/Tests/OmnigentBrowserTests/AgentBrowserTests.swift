import CoreGraphics
import Foundation
import Testing

@testable import OmnigentBrowser

private typealias Req = AgentBrowserActionRequest
private typealias Val = AgentJSONValue
private typealias Rules = BrowserURLRules
private let visibleBtn = #"{"x":1,"y":1,"width":5,"height":5,"editable":false,"tag":"button"}"#

extension AgentBrowserController {
  fileprivate func run(_ act: String, _ args: [String: Val] = [:], conv: String = "conv_1") async
    -> AgentBrowserActionResult
  { await perform(Req(actionID: "baction_\(act)", action: act, args: args, conversationID: conv)) }
}

@MainActor
@Suite("Agent browser controller, WebKit, and URL rules", .serialized)
struct AgentBrowserTests {
  private func agentEng() -> FakeEngine { FakeEngine(.chromium, agentMode: true) }
  private func req(_ action: String, _ args: [String: Val] = [:]) -> Req {
    Req(actionID: "baction_\(action)", action: action, args: args, conversationID: "conv_1")
  }
  private func makeAgent(
    _ eng: FakeEngine? = nil, _ policy: any BrowserURLPolicy = Rules(), msec: Int = 2000
  ) -> AgentBrowserController {
    AgentBrowserController(
      provider: eng ?? agentEng(), engine: .chromium, urlPolicy: policy,
      actionTimeout: .milliseconds(msec))
  }
  private func jsonRT<Item: Codable & Equatable>(_ val: Item) throws -> Bool {
    try JSONDecoder().decode(Item.self, from: try JSONEncoder().encode(val)) == val
  }

  @Test func navigatePolicyValidationWireAndURLRules() async throws {
    let (rules, deniedEng, okEng) = (Rules(allow: ["example.com"]), agentEng(), agentEng())
    let denied = await makeAgent(deniedEng, rules).run("navigate", ["url": "https://evil.test/"])
    let deniedTab = try #require(deniedEng.tabs.first)
    #expect(!denied.ok && denied.error?.contains("not on the allow list") == true)
    #expect(deniedTab.loads.isEmpty && deniedTab.urlPolicy?.rules == rules)
    let loaded = await makeAgent(okEng).run("navigate", ["url": "https://example.com/"])
    let okTab = try #require(okEng.tabs.first)
    #expect(loaded.ok && loaded.data["final_url"] == "https://example.com/")
    #expect(okTab.urlPolicy?.rules == Rules())
    okTab.state.lastError = .navigationFailed(url: nil, code: -105, message: "name not resolved")
    let failed = await makeAgent(okEng).run("wait_for_load")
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
    #expect(throws: BErr.self) { try Req(eventJSON: badEvt, conversationID: "c") }
    let failData = try AgentBrowserActionResult.failure("boom").jsonData()
    #expect(String(bytes: failData, encoding: .utf8) == #"{"error":"boom","ok":false}"#)
    let val = Val.object(["n": .null, "b": .bool(true), "x": .number(1.5), "a": .array(["a"])])
    #expect(try jsonRT(val))
    func ok(_ rls: Rules, _ raw: String) throws -> Bool { rls.evaluate(try testURL(raw)) == .allow }
    let def = Rules()
    for (raw, exp) in [
      ("https://example.com/p", true), ("http://93.184.216.34/", true), ("about:blank", true),
      ("http://[2606:4700::1111]/", true), ("file:///etc/passwd", false),
      ("javascript:alert(1)", false), ("http://localhost:8080/", false), ("http://[::1]/", false),
      ("http://169.254.169.254/m", false), ("http://10.1.2.3/", false),
      ("http://[fd00::1]/", false), ("http://[::ffff:10.0.0.1]/", false),
    ] { #expect(try ok(def, raw) == exp, "\(raw)") }
    let custom = Rules(
      allow: ["example.com", "*.docs.test"], deny: ["admin.example.com"], allowLoopback: true)
    for (raw, exp) in [
      ("https://www.example.com/", true), ("https://docs.test/", true),
      ("https://admin.example.com/", false), ("https://other.test/", false),
      ("http://127.0.0.1:3000/", true), ("http://10.0.0.1/", false),
    ] { #expect(try ok(custom, raw) == exp, "\(raw)") }
    #expect(try ok(.unrestricted, "file:///tmp/x.html"))
    #expect(try jsonRT(custom))
  }

  @Test func snapshotClickTypePressScrollEvaluateAndRecovery() async throws {
    let eng = agentEng()
    let agent = makeAgent(eng)
    let snapJSON =
      #"{"snapshot_id":"snap-1","url":"https://example.com/","title":"T","tree":"- button \"Go\" [ref=1]"}"#
    eng.configure = {
      $0.respond = {
        #expect($0.contains("window.__omni_refs__ = new Map()"))
        return .string(snapJSON)
      }
    }
    let snap = await agent.run("snapshot")
    #expect(snap.ok && snap.data["snapshot_id"] == "snap-1")
    let tab = try #require(eng.tabs.first)
    let rec = tab.recorder
    let btnBox = #"{"x":40,"y":25,"width":80,"height":30,"editable":false,"tag":"button"}"#
    tab.respond = { _ in .string(btnBox) }
    let clicked = await agent.run("click", ["ref": .number(3), "snapshot_id": "snap-9"])
    #expect(clicked.ok && rec.clicks == [pnt(40, 25)])
    let staleErr = #"{"error":"ref 3 not in snapshot — call browser_snapshot again"}"#
    tab.respond = { _ in .string(staleErr) }
    let stale = await agent.run("click", ["ref": .number(3)])
    #expect(!stale.ok && stale.error?.contains("not in snapshot") == true && rec.clicks.count == 1)
    func typeResp(_ val: String) -> (String) throws(BErr) -> SVal {
      let box = #"{"x":10,"y":12,"width":200,"height":20,"editable":true,"tag":"input"}"#
      return { script in
        if script.contains("scrollIntoView") { return .string(box) }
        if script.contains("hasValue") { return .string(#"{"value":"\#(val)","hasValue":true}"#) }
        return script.contains("focused") ? .string(#"{"focused":true}"#) : .undefined
      }
    }
    tab.respond = typeResp("hello agent")
    let typed = await agent.run("type", ["selector": "#name", "text": "hello agent"])
    #expect(typed.ok && rec.clicks.last == pnt(10, 12) && rec.inserted == ["hello agent"])
    tab.respond = typeResp("")
    let missing = await agent.run("type", ["selector": "#name", "text": "hello"])
    #expect(!missing.ok && missing.error?.contains("did not reach") == true)
    tab.respond = { _ in .string(#"{"x":640,"y":400}"#) }
    let pressed = await agent.run("press", ["key": "Enter", "modifiers": .array(["Shift"])])
    let scrolled = await agent.run("scroll", ["delta_y": .number(300)])
    let shot = await agent.run("screenshot")
    #expect(pressed.ok && scrolled.ok && shot.dataURL == "data:image/png;base64,iVBORw==")
    #expect(rec.presses.first?.0 == .enter && rec.presses.first?.1 == .shift)
    #expect(rec.scrolls == [300])
    tab.respond = { _ in .object(["n": .number(.nan), "a": .array([.bool(true), .undefined])]) }
    let eval = await agent.run("evaluate", ["expression": "x"])
    #expect(eval.data["value"] == .object(["n": .null, "a": .array([.bool(true), .null])]))
    for (ans, msg) in [
      ("{", "malformed JSON"),
      (#"{"x":1,"y":1,"width":0,"height":0,"editable":false,"tag":"div"}"#, "no visible box"),
    ] {
      tab.respond = { _ in .string(ans) }
      #expect(await agent.run("click", ["selector": "button"]).error?.contains(msg) == true)
    }
    let stuck = agentEng()
    stuck.configure = { stuckTab in
      stuckTab.respond = { _ in .string(visibleBtn) }
      stuckTab.recorder.onClick = { [weak stuckTab] in stuckTab?.state.isLoading = true }
    }
    let timedOut = await makeAgent(stuck, msec: 50).run("click", ["selector": "a"])
    #expect(timedOut.error?.contains("did not finish loading") == true)
    tab.pageNotReady = true
    #expect(await agent.run("wait_for_load").ok && !tab.pageNotReady)
    tab.close()
    #expect(await agent.run("screenshot").ok && eng.tabs.count == 2)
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
        for item: BrowserPrompt in [
          .dialog(dlgPrompt(.alert, msg: "Hi") { acc, _ in answers["alert"] = acc }),
          .permission(permPrompt { answers["perm"] = ($0 == .deny) }), .certificateError(crt),
        ] { tab.delegate?.tab(tab, didRequest: item) }
      }
    }
    let agent = makeAgent(eng)
    let clicked = await agent.run("click", ["selector": "button"], conv: "a")
    let dlgs = if case .array(let arr) = clicked.data["dialogs"] { arr.count } else { -1 }
    #expect(clicked.ok && answers == ["alert": true, "perm": true, "cert": true] && dlgs == 3)
    let tab = try #require(eng.tabs.first)
    var cancels = 0
    let dlItem = BrowserDownload(
      url: try testURL("https://a.example/a"), suggestedName: "a", destination: URL(filePath: "/a"),
      engine: .chromium, totalBytes: nil, cancel: { cancels += 1 })
    agent.tab(tab, didStart: dlItem)
    #expect(cancels == 1)
    _ = await agent.run("screenshot", conv: "b")
    #expect(eng.tabs.map(\.profile) == [.ephemeral("agent:a"), .ephemeral("agent:b")])
    let pop = FakeTab(profile: tab.profile, agentMode: true)
    let popEvt = BrowserPopup(
      tab: pop, opener: tab, targetURL: URL(string: "https://example.com/p"), disposition: .popup,
      requestedSize: nil)
    agent.tab(tab, didOpen: popEvt)
    #expect(agent.activeTab(conversationID: "a") === pop)
    pop.close()
    #expect(agent.activeTab(conversationID: "a") === tab)
    let opened = await agent.run("tabs", ["action": "new", "url": "https://a.test/"], conv: "a")
    let id = try #require(opened.data["tab_id"]?.stringValue)
    let closeArgs: [String: Val] = ["action": "close", "tab_id": .string(id)]
    let foreign = await agent.run("tabs", closeArgs, conv: "b")
    let closed = await agent.run("tabs", closeArgs, conv: "a")
    #expect(!foreign.ok && closed.data["closed_tab_id"] == .string(id))
    agent.closeAll()
    #expect(eng.tabs.allSatisfy { $0.state.isClosed })
    let guarded = AgentBrowserController(
      provider: agentEng(), engine: .chromium, urlPolicy: Rules(),
      profile: { _ in BrowserUserProfile(name: "Person", color: .blue).browserProfile },
      actionTimeout: .seconds(2))
    let refused = await guarded.run("screenshot")
    #expect(!refused.ok && refused.error?.contains("user's browser profile") == true)
    let page = try tmpDir().appending(path: "form.html")
    let html =
      #"<!doctype html><title>Agent form</title><body><input id=name placeholder="Your name">"#
      + #"<button id=go onclick="window.clicks=(window.clicks||0)+1">Go</button></body>"#
    try html.write(to: page, atomically: true, encoding: .utf8)
    let wkAgent = AgentBrowserController(
      provider: DefaultBrowserEngineProvider(), engine: .system, urlPolicy: Rules.unrestricted)
    defer { wkAgent.closeAll() }
    let nav = await wkAgent.run("navigate", ["url": .string(page.absoluteString)])
    let typed = await wkAgent.run("type", ["selector": "#name", "text": "hello webkit"])
    let wkClick = await wkAgent.run("click", ["selector": "#go"])
    let clicks = await wkAgent.run("evaluate", ["expression": "window.clicks"])
    #expect(nav.ok && nav.data["title"] == "Agent form" && typed.ok && wkClick.ok)
    #expect(clicks.data["value"] == .number(1))
    let snap = await wkAgent.run("snapshot")
    let tree = snap.data["tree"]?.stringValue ?? ""
    #expect(tree.contains("- textbox \"Your name\" [ref=1]"))
    #expect(tree.contains("- button \"Go\" [ref=2]"))
    let snapID = snap.data["snapshot_id"] ?? .null
    let refType = await wkAgent.run(
      "type", ["ref": .number(1), "snapshot_id": snapID, "text": "replaced"])
    let stale = await wkAgent.run("click", ["ref": .number(1), "snapshot_id": "old"])
    let shot = await wkAgent.run("screenshot")
    #expect(refType.ok && stale.error?.contains("was superseded") == true)
    #expect(shot.dataURL?.hasPrefix("data:image/png;base64,") == true)
  }
}
