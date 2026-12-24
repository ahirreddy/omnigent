import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentStores

private let supervisionServer = "https://omnigent.example.com/api/2.0/omnigent"

private func makeCard(
  _ id: String, kind: DecisionKind = .approval, feedback: Bool = false, answered: Bool = false
) -> DecisionCard {
  let perms = PermissionOptions(
    allowAllEdits: false, allowAutoMode: false, permissionDirectories: ["/Users/me/project"],
    rememberLabel: nil, plan: nil, command: nil, execPolicyAmendment: nil, persistModes: [],
    antigravity: nil, fileChanges: [])
  return DecisionCard(
    id: id, carryingSessionId: "parent", targetSessionId: "parent",
    title: "Run `rm -rf /Users/me/project/build`?",
    detail: "Claude wants to call Bash in /Users/me/project", message: "secret plan",
    toolInput: "Bash({\"command\": \"rm -rf /Users/me/project/build\"})", kind: kind,
    permissions: perms, phase: nil, policyName: nil, acceptsFeedback: feedback, answered: answered)
}
private func makeField(_ key: String, secret: Bool = false) -> FormField {
  FormField(
    key: key, title: key, detail: "", kind: .text, required: true, options: [],
    allowsCustom: false, isSecret: secret, minimum: nil, maximum: nil, minLength: nil,
    maxLength: nil, minItems: nil, maxItems: nil)
}
private func makePayload(
  url: String = supervisionServer, session: String = "parent", decision: String? = "d1",
  kind: SupervisionKind = .approval
) -> SupervisionPayload {
  SupervisionPayload(
    serverURL: url, sessionID: session, openSessionID: "parent", decisionID: decision, kind: kind)
}
private final class FakeDecisionSource: SupervisionDecisionSource {
  var supervisedServerURL: String? = supervisionServer
  var pending: [String: [DecisionCard]] = [:]
  var reads: [String] = []
  var resolved: [(session: String, decision: String, response: DecisionResponse)] = []
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard] {
    await Task.yield()
    reads.append(sessionID)
    return pending[sessionID] ?? []
  }
  func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
  {
    await Task.yield()
    resolved.append((sessionID, decisionID, response))
    pending[sessionID]?.removeAll { $0.id == decisionID }
  }
}

@MainActor
@Suite("Supervision", .timeLimit(.minutes(1)))
struct SupervisionTests {
  private func choiceKind(_ opts: [String]) -> DecisionKind {
    .choice(answerKey: "k", options: opts)
  }
  private func perform(
    _ action: SupervisionAction, decision: String? = "d1", source: FakeDecisionSource
  ) async throws -> DecisionResponse {
    let payload = makePayload(decision: decision)
    return try await SupervisionActionRouter.perform(
      action, text: nil, payload: payload, source: source)
  }

  @Test func contentPrivacyGroupingCategoriesAndPayloads() throws {
    let dec: (DecisionCard, String, String) -> SupervisionContent = { card, sid, title in
      .decision(
        card, serverURL: supervisionServer, sessionID: sid, openSessionID: "parent",
        sessionTitle: title)
    }
    let req = makeCard("d1")
    let content = dec(req, "child", "Refactor auth")
    #expect(content.title == "Refactor auth" && content.body == "Waiting for your approval")
    let shown = content.title + content.body
    let secrets = [
      req.title, req.detail, req.message ?? "", req.toolInput ?? "", "/Users", "rm -rf",
    ]
    for secret in secrets { #expect(!shown.contains(secret)) }
    let vals = (content.payload.userInfo["omnigent"] as? [String: any Sendable]) ?? [:]
    let keys: Set<String> = [
      "version", "server_url", "session_id", "open_session_id", "kind", "decision_id",
    ]
    #expect(Set(vals.keys) == keys)
    #expect(!vals.values.contains { "\($0)".contains("rm -rf") || "\($0)".contains("/Users") })
    let first = dec(makeCard("d1"), "child-a", "Parent")
    let second = dec(makeCard("d2", kind: choiceKind(["x"])), "child-b", "Parent")
    let turn = SupervisionContent.turnEnded(
      .completed, serverURL: supervisionServer, sessionID: "parent", sessionTitle: "Parent")
    let viaParent = dec(makeCard("d1"), "parent", "Parent")
    #expect(
      first.threadIdentifier == second.threadIdentifier
        && first.threadIdentifier == turn.threadIdentifier)
    #expect(first.identifier != second.identifier && viaParent.identifier == first.identifier)
    #expect(first.payload.openSessionID == "parent" && first.payload.sessionID == "child-a")
    #expect(second.payload.kind == .question)
    let categories: [(DecisionCard, SupervisionCategory)] = [
      (makeCard("a"), .approval), (makeCard("a", feedback: true), .approvalWithReply),
      (makeCard("a", kind: choiceKind([])), .question),
      (makeCard("a", kind: .form(fields: [makeField("why")])), .question),
      (makeCard("a", kind: .form(fields: [makeField("a"), makeField("b")])), .update),
      (makeCard("a", kind: .form(fields: [makeField("pw", secret: true)])), .update),
      (makeCard("a", kind: .unsupported(reason: "", externalUrl: nil)), .update),
    ]
    for (card, expected) in categories { #expect(SupervisionCategory.of(card) == expected) }
    #expect(SupervisionCategory.update.actions.isEmpty)
    let orig = makePayload()
    let upd = SupervisionPayload(
      serverURL: supervisionServer, sessionID: "s", decisionID: nil, kind: .completed)
    let decOrig = try SupervisionPayload(userInfo: orig.userInfo)
    let decUpd = try SupervisionPayload(userInfo: upd.userInfo)
    #expect(decOrig == orig && decUpd == upd)
    let mutations: [(inout [String: Any]) -> Void] = [
      { $0["version"] = 2 }, { $0["kind"] = "delete" }, { $0["session_id"] = "../etc" },
      { $0["decision_id"] = "a/b" }, { $0["session_id"] = String(repeating: "a", count: 300) },
      { $0["server_url"] = nil },
    ]
    for mutate in mutations {
      var inner = orig.userInfo["omnigent"] as? [String: Any] ?? [:]
      mutate(&inner)
      #expect(throws: SupervisionError.self) {
        try SupervisionPayload(userInfo: ["omnigent": inner])
      }
    }
    #expect(throws: SupervisionError.self) { try SupervisionPayload(userInfo: [:]) }
    let mac = makePayload(url: "https://omnigent.example.com", session: "child")
    let noDec = makePayload(url: "https://omnigent.example.com", session: "child", decision: nil)
    let decMac = try SupervisionPayload(context: mac.context)
    let decNoDec = try SupervisionPayload(context: noDec.context)
    #expect(decMac == mac && noDec.context["decision_id"] == nil && decNoDec == noDec)
  }

  @Test func repliesAndActionRouting() async throws {
    let choice = makeCard("c", kind: choiceKind(["Sessions", "Approvals first"]))
    let form = makeCard("f", kind: .form(fields: [makeField("why")]))
    let fbCard = makeCard("a", feedback: true)
    let valid: [(DecisionCard, String, DecisionResponse)] = [
      (fbCard, " Use the tests ", .declineWithFeedback(feedback: "Use the tests")),
      (choice, "approvals FIRST", .answer(value: "Approvals first")),
      (choice, "1", .answer(value: "Sessions")),
      (form, "because", .form(values: ["why": .text(value: "because")])),
    ]
    for (card, text, expected) in valid {
      let response = try SupervisionReply.response(for: card, text: text)
      #expect(response == expected)
    }
    let invalid: [(DecisionCard, String, SupervisionError)] = [
      (choice, "3", .replyDoesNotMatch), (form, "  ", .emptyReply),
      (makeCard("a"), "no", .actionNotOffered),
    ]
    for (card, text, expected) in invalid {
      #expect(throws: expected) { try SupervisionReply.response(for: card, text: text) }
    }
    let source = FakeDecisionSource()
    source.pending["parent"] = [makeCard("d1"), makeCard("d2")]
    let approved = try await perform(.approve, source: source)
    let denied = try await perform(.deny, decision: "d2", source: source)
    #expect(approved == .approve && denied == .decline && source.reads == ["parent", "parent"])
    #expect(source.resolved.map(\.decision) == ["d1", "d2"])
    source.resolved = []
    let choiceOne = makeCard("d1", kind: choiceKind(["a"]))
    let routingErrors: [([DecisionCard], String?, String?, SupervisionError)] = [
      ([makeCard("other")], "d1", supervisionServer, .requestGone),
      ([makeCard("d1", answered: true)], "d1", supervisionServer, .requestGone),
      ([choiceOne], "d1", supervisionServer, .actionNotOffered),
      ([choiceOne], nil, supervisionServer, .actionNotOffered),
      ([makeCard("d1")], "d1", "https://other.example.com", .notConnected),
      ([makeCard("d1")], "d1", nil, .notConnected),
    ]
    for (cards, decID, srvURL, expected) in routingErrors {
      source.pending["parent"] = cards
      source.supervisedServerURL = srvURL
      await #expect(throws: expected) {
        try await perform(.approve, decision: decID, source: source)
      }
    }
    #expect(source.resolved.isEmpty)
    source.supervisedServerURL = supervisionServer + "/"
    let withSlash = try await perform(.approve, source: source)
    #expect(withSlash == .approve)
  }

  @Test func notifierLedgerPreferencesAndDemoCore() async throws {
    try await withDefaults { defaults in
      let prefs = SupervisionPreferences(defaults: defaults)
      let source = FakeDecisionSource()
      source.pending["child"] = [
        makeCard("d1"), makeCard("q1", kind: choiceKind(["a"])), makeCard("done", answered: true),
      ]
      let fetch: (String?) async throws -> [SupervisionContent] = { title in
        try await SupervisionNotifier.decisions(
          in: "child", openSessionID: "parent", sessionTitle: title, source: source,
          isEnabled: prefs.isEnabled)
      }
      let items = try await fetch("Parent")
      #expect(items.map(\.payload.decisionID) == ["d1", "q1"])
      var ledger = SupervisionLedger()
      let first = items.filter { ledger.admit($0) }
      let second = items.filter { ledger.admit($0) }
      ledger.forget(items[0])
      let retried = ledger.admit(items[0])
      #expect(first.count == 2 && second.isEmpty && retried)
      prefs.set(.question, enabled: false)
      #expect(!SupervisionPreferences(defaults: defaults).isEnabled(.question))
      let filtered = try await fetch(nil)
      #expect(filtered.map(\.payload.decisionID) == ["d1"])
    }
    try await withDefaults { defaults in
      let store = try await PreviewData.connectedDemoStore()
      let demoSrv = try #require(store.supervisedServerURL)
      let enabled = SupervisionPreferences(defaults: defaults).isEnabled
      let fetchDemo: (String) async throws -> SupervisionContent = { sid in
        let list = try await SupervisionNotifier.decisions(
          in: sid, openSessionID: sid, sessionTitle: nil, source: store, isEnabled: enabled)
        return try #require(list.first)
      }
      let approval = try await fetchDemo("demo-design")
      #expect(approval.category == .approval && approval.payload.serverURL == demoSrv)
      try await SupervisionActionRouter.perform(
        .approve, text: nil, payload: approval.payload, source: store)
      await #expect(throws: SupervisionError.requestGone) {
        try await SupervisionActionRouter.perform(
          .approve, text: nil, payload: approval.payload, source: store)
      }
      let question = try await fetchDemo("demo-question")
      let answer = try await SupervisionActionRouter.perform(
        .reply, text: "2", payload: question.payload, source: store)
      #expect(question.category == .question && answer == .answer(value: "Approvals first"))
    }
  }
}
