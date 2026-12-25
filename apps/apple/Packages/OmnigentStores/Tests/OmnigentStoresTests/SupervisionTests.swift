import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentStores

private let supSrv = "https://omnigent.example.com/api/2.0/omnigent"
private func makeCard(
  _ id: String, kind: DecisionKind = .approval, feedback: Bool = false, done: Bool = false
) -> DecisionCard {
  .init(
    id: id, carryingSessionId: "parent", targetSessionId: "parent",
    title: "Run `rm -rf /Users/me/project/build`?",
    detail: "Claude wants to call Bash in /Users/me/project", message: "secret plan",
    toolInput: "Bash({\"command\": \"rm -rf /Users/me/project/build\"})", kind: kind,
    permissions: PermissionOptions(
      allowAllEdits: false, allowAutoMode: false, permissionDirectories: ["/Users/me/project"],
      rememberLabel: nil, plan: nil, command: nil, execPolicyAmendment: nil, persistModes: [],
      antigravity: nil, fileChanges: []),
    phase: nil, policyName: nil, acceptsFeedback: feedback, answered: done)
}
private func makeField(_ key: String, secret: Bool = false) -> FormField {
  .init(
    key: key, title: key, detail: "", kind: .text, required: true, options: [], allowsCustom: false,
    isSecret: secret, minimum: nil, maximum: nil, minLength: nil, maxLength: nil, minItems: nil,
    maxItems: nil)
}
private func makePay(
  url: String = supSrv, sid: String = "parent", dec: String? = "d1",
  kind: SupervisionKind = .approval
) -> SupervisionPayload {
  .init(serverURL: url, sessionID: sid, openSessionID: "parent", decisionID: dec, kind: kind)
}
// swiftlint:disable async_without_await
private final class FakeDecisionSource: SupervisionDecisionSource {
  var supervisedServerURL: String? = supSrv
  var pending: [String: [DecisionCard]] = [:]
  var reads: [String] = []
  var resolved: [(session: String, decision: String, response: DecisionResponse)] = []
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard] {
    reads.append(sessionID)
    return pending[sessionID] ?? []
  }
  func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
  {
    resolved.append((sessionID, decisionID, response))
    pending[sessionID]?.removeAll { $0.id == decisionID }
  }
}
// swiftlint:enable async_without_await

@Suite("Supervision", .timeLimit(.minutes(1)))
struct SupervisionTests {
  private typealias Router = SupervisionActionRouter
  private typealias Pay = SupervisionPayload
  private func choice(_ opts: [String]) -> DecisionKind { .choice(answerKey: "k", options: opts) }
  private func run(_ act: SupervisionAction, dec: String? = "d1", src: FakeDecisionSource)
    async throws -> DecisionResponse
  { try await Router.perform(act, text: nil, payload: makePay(dec: dec), source: src) }
  private func fetch(
    _ sid: String, open: String? = nil, title: String? = nil, src: any SupervisionDecisionSource,
    enabled: (SupervisionKind) -> Bool
  ) async throws -> [SupervisionContent] {
    try await SupervisionNotifier.decisions(
      in: sid, openSessionID: open ?? sid, sessionTitle: title, source: src, isEnabled: enabled)
  }
  @Test func contentPrivacyGroupingCategoriesAndPayloads() throws {
    let dec: (DecisionCard, String, String) -> SupervisionContent = {
      .decision($0, serverURL: supSrv, sessionID: $1, openSessionID: "parent", sessionTitle: $2)
    }
    let req = makeCard("d1")
    let content = dec(req, "child", "Refactor auth")
    let shown = content.title + content.body
    #expect(content.title == "Refactor auth" && content.body == "Waiting for your approval")
    for sec in [req.title, req.detail, req.message ?? "", req.toolInput ?? "", "/Users", "rm -rf"] {
      #expect(!shown.contains(sec))
    }
    let vals = (content.payload.userInfo["omnigent"] as? [String: any Sendable]) ?? [:]
    let keys: Set<String> = [
      "version", "server_url", "session_id", "open_session_id", "kind", "decision_id",
    ]
    let clean = !vals.values.contains { "\($0)".contains("rm -rf") || "\($0)".contains("/Users") }
    #expect(Set(vals.keys) == keys && clean)
    let (one, two, via) = (
      dec(makeCard("d1"), "child-a", "Parent"),
      dec(makeCard("d2", kind: choice(["x"])), "child-b", "Parent"),
      dec(makeCard("d1"), "parent", "Parent")
    )
    let turn = SupervisionContent.turnEnded(
      .completed, serverURL: supSrv, sessionID: "parent", sessionTitle: "Parent")
    #expect(
      one.threadIdentifier == two.threadIdentifier && one.threadIdentifier == turn.threadIdentifier)
    #expect(one.identifier != two.identifier && via.identifier == one.identifier)
    #expect(one.payload.openSessionID == "parent" && one.payload.sessionID == "child-a")
    #expect(two.payload.kind == .question && SupervisionCategory.update.actions.isEmpty)
    for (card, exp) in [
      (makeCard("a"), SupervisionCategory.approval),
      (makeCard("a", feedback: true), .approvalWithReply),
      (makeCard("a", kind: choice([])), .question),
      (makeCard("a", kind: .form(fields: [makeField("why")])), .question),
      (makeCard("a", kind: .form(fields: [makeField("a"), makeField("b")])), .update),
      (makeCard("a", kind: .form(fields: [makeField("pw", secret: true)])), .update),
      (makeCard("a", kind: .unsupported(reason: "", externalUrl: nil)), .update),
    ] { #expect(SupervisionCategory.of(card) == exp) }
    let (orig, upd) = (
      makePay(), Pay(serverURL: supSrv, sessionID: "s", decisionID: nil, kind: .completed)
    )
    for pay in [orig, upd] { #expect(try Pay(userInfo: pay.userInfo) == pay) }
    for (key, val) in [
      ("version", 2 as Any?), ("kind", "delete"), ("session_id", "../etc"), ("decision_id", "a/b"),
      ("session_id", String(repeating: "a", count: 300)), ("server_url", nil),
    ] {
      var map = orig.userInfo["omnigent"] as? [String: Any] ?? [:]
      map[key] = val
      #expect(throws: SupervisionError.self) { try Pay(userInfo: ["omnigent": map]) }
    }
    #expect(throws: SupervisionError.self) { try Pay(userInfo: [:]) }
    let (mac, noDec) = (
      makePay(url: "https://omnigent.example.com", sid: "child"),
      makePay(url: "https://omnigent.example.com", sid: "child", dec: nil)
    )
    #expect(noDec.context["decision_id"] == nil)
    for pay in [mac, noDec] { #expect(try Pay(context: pay.context) == pay) }
  }
  @Test func repliesAndActionRouting() async throws {
    let (chCard, fCard) = (
      makeCard("c", kind: choice(["Sessions", "Approvals first"])),
      makeCard("f", kind: .form(fields: [makeField("why")]))
    )
    for (card, txt, exp) in [
      (
        makeCard("a", feedback: true), " Use the tests ",
        DecisionResponse.declineWithFeedback(feedback: "Use the tests")
      ),
      (chCard, "approvals FIRST", .answer(value: "Approvals first")),
      (chCard, "1", .answer(value: "Sessions")),
      (fCard, "because", .form(values: ["why": .text(value: "because")])),
    ] { #expect(try SupervisionReply.response(for: card, text: txt) == exp) }
    for (card, txt, exp) in [
      (chCard, "3", SupervisionError.replyDoesNotMatch), (fCard, "  ", .emptyReply),
      (makeCard("a"), "no", .actionNotOffered),
    ] { #expect(throws: exp) { try SupervisionReply.response(for: card, text: txt) } }
    let src = FakeDecisionSource()
    src.pending["parent"] = [makeCard("d1"), makeCard("d2")]
    let (app, den) = (try await run(.approve, src: src), try await run(.deny, dec: "d2", src: src))
    #expect(
      app == .approve && den == .decline && src.reads == ["parent", "parent"]
        && src.resolved.map(\.decision) == ["d1", "d2"])
    src.resolved = []
    let oneCh = makeCard("d1", kind: choice(["a"]))
    for (cards, decID, url, exp) in [
      ([makeCard("other")], "d1" as String?, supSrv as String?, SupervisionError.requestGone),
      ([makeCard("d1", done: true)], "d1", supSrv, .requestGone),
      ([oneCh], "d1", supSrv, .actionNotOffered), ([oneCh], nil, supSrv, .actionNotOffered),
      ([makeCard("d1")], "d1", "https://other.example.com", .notConnected),
      ([makeCard("d1")], "d1", nil, .notConnected),
    ] {
      (src.pending["parent"], src.supervisedServerURL) = (cards, url)
      await #expect(throws: exp) { try await run(.approve, dec: decID, src: src) }
    }
    src.supervisedServerURL = supSrv + "/"
    #expect(try await run(.approve, src: src) == .approve)
    #expect(src.resolved.count == 1)
  }
  @Test func notifierLedgerPreferencesAndDemoCore() async throws {
    try await withDefaults { defs in
      let (prefs, src) = (SupervisionPreferences(defaults: defs), FakeDecisionSource())
      src.pending["child"] = [
        makeCard("d1"), makeCard("q1", kind: choice(["a"])), makeCard("done", done: true),
      ]
      let items = try await fetch(
        "child", open: "parent", title: "Parent", src: src, enabled: prefs.isEnabled)
      var ledger = SupervisionLedger()
      let (first, second) = (items.filter { ledger.admit($0) }, items.filter { ledger.admit($0) })
      ledger.forget(items[0])
      #expect(
        items.map(\.payload.decisionID) == ["d1", "q1"] && first.count == 2 && second.isEmpty
          && ledger.admit(items[0]))
      prefs.set(.question, enabled: false)
      let filt = try await fetch("child", open: "parent", src: src, enabled: prefs.isEnabled)
      #expect(
        !SupervisionPreferences(defaults: defs).isEnabled(.question)
          && filt.map(\.payload.decisionID) == ["d1"])
      prefs.set(.question, enabled: true)
      let store = try await PreviewData.connectedDemoStore()
      let app = try #require(
        try await fetch("demo-design", src: store, enabled: prefs.isEnabled).first)
      #expect(app.category == .approval && app.payload.serverURL == store.supervisedServerURL)
      try await Router.perform(.approve, text: nil, payload: app.payload, source: store)
      await #expect(throws: SupervisionError.requestGone) {
        try await Router.perform(.approve, text: nil, payload: app.payload, source: store)
      }
      let ques = try #require(
        try await fetch("demo-question", src: store, enabled: prefs.isEnabled).first)
      let ans = try await Router.perform(.reply, text: "2", payload: ques.payload, source: store)
      #expect(ques.category == .question && ans == .answer(value: "Approvals first"))
    }
  }
}
