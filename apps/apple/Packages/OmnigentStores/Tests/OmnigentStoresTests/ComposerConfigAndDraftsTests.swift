import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@Suite("Composer configuration, drafts, and mentions", .timeLimit(.minutes(1)))
struct ComposerConfigAndDraftsTests {
  private func loaded(_ fields: String = codexFields()) async throws -> Live {
    let live = try await Live(fields: fields)
    offerHarnesses(live.srv)
    await live.comp.loadConfiguration()
    return live
  }
  private func crossRead(_ live: Live, _ upd: Int) async throws {
    let (title, status) = ("List update \(upd)", upd.isMultiple(of: 2) ? "running" : "idle")
    live.srv.list(
      "/v1/sessions", #"{"id":"conv_a","title":"\#(title)","status":"\#(status)","created_at":1}"#)
    live.store.refreshSessions()
    try await waitFor { live.store.sessionList.sessionWithoutActivity("conv_a")?.title == title }
  }
  private func applyHeld(
    _ live: Live, _ res: HttpRes, _ act: @escaping () async -> Void,
    _ mid: () async throws -> Void
  ) async throws {
    live.srv.patch(convA, res)
    try await held(live.srv, act, mid)
    live.srv.get(convA, res)
    try await live.settle()
  }
  @Test func smartRoutingAndHarnessSwitch() async throws {
    let live = try await loaded()
    let (comp, srv) = (live.comp, live.srv)
    let routed = snap(codexFields(extra: #""cost_control_mode_override":"on""#))
    srv.patch(convA, routed)
    await comp.setSmartRouting(true)
    #expect(comp.isSmartRoutingOn)
    srv.get(convA, routed)
    try await live.settle()
    srv.fail(convA, "PATCH")
    let base = srv.hits(convA, "PATCH")
    await comp.selectModel("sample-fast")
    #expect(comp.cfgErr != nil && srv.hits(convA, "PATCH") == base + 1)
    try await live.settle()
    await comp.selectEffort("low")
    #expect(srv.hits(convA, "PATCH") == base + 2 && comp.isSmartRoutingOn)
    await comp.switchHarness(to: "target")
    #expect(comp.cfgErr != nil && comp.cfg?.harness == "codex-native")
    try await live.settle()
    let (switched, path) = (snap(claudeFields(agent: "target-clone")), "\(convA)/switch-agent")
    srv.post(path, switched)
    try await held(
      srv, path, "POST", { await comp.switchHarness(to: "target") },
      {
        #expect(comp.applying)
        srv.get(convA, switched)
      })
    #expect(comp.cfgErr == nil && !comp.applying && comp.cfg?.harness == "claude-native")
  }
  @Test func optimisticChoicesRefusalAndStaleRead() async throws {
    let live = try await loaded()
    let (comp, srv) = (live.comp, live.srv)
    try await applyHeld(
      live, snap(codexFields(model: "sample-fast")),
      {
        await comp.selectModel("sample-fast")
      },
      {
        #expect(
          comp.cfg?.modelOverride == "sample-fast" && comp.cfg?.effort == "high" && comp.applying)
      })
    #expect(comp.cfg?.modelOverride == "sample-fast" && comp.cfgErr == nil)
    try await applyHeld(
      live, snap(codexFields(model: "sample-fast", effort: "low")),
      { await comp.selectEffort("low") }, { #expect(comp.cfg?.effort == "low") })
    #expect(
      comp.cfg?.effort == "low" && comp.cfg?.modelOverride == "sample-fast" && comp.cfgErr == nil
        && !comp.applying)
    let cancelled = Task { await comp.selectEffort("high") }
    cancelled.cancel()
    await cancelled.value
    #expect(!comp.applying)
    try await live.settle()
    let writes = srv.hits(convA, "PATCH")
    srv.fail(convA, "PATCH")
    try await held(
      srv, { await comp.selectModel("sample-balanced") },
      {
        #expect(comp.cfg?.modelOverride == "sample-balanced")
        comp.harnessReported(mode: "plan")
      })
    #expect(comp.cfg?.modelOverride == "sample-fast" && comp.cfg?.effort == "low")
    #expect(comp.cfg?.approvalMode == "plan" && comp.cfgErr != nil && !comp.applying)
    try await live.settle()
    #expect(srv.hits(convA, "PATCH") == writes + 1)
    await comp.selectEffort("high")
    #expect(comp.cfg?.effort == "low" && comp.cfgErr != nil)
    try await held(
      srv, convA, "GET", { await comp.loadConfiguration() },
      {
        var hdr = try #require(live.conv.header)
        hdr.settings?.harness = "claude-native"
        hdr.settings?.wrapper = "claude-code-native-ui"
        live.conv.applyRows(2, [], hdr: hdr)
      })
    #expect(comp.cfg == nil && comp.approvalModeMenu == nil && comp.configurationRevision == 1)
  }
  @Test func approvalModeReportedChipAndSnapshotRecovery() async throws {
    let claude = try await loaded(claudeFields())
    let (comp, srv) = (claude.comp, claude.srv)
    try await applyHeld(
      claude, snap(claudeFields("acceptEdits")), { await comp.selectApprovalMode("acceptEdits") },
      { #expect(comp.cfg?.approvalMode == "acceptEdits" && comp.modeSel == "acceptEdits") })
    #expect(comp.cfg?.approvalMode == "acceptEdits" && comp.cfgErr == nil)
    srv.fail(convA, "PATCH")
    let refuse = srv.hold(convA, "PATCH")
    let retry = Task { await comp.selectApprovalMode("plan") }
    try await waitFor { refuse.arrivals == 1 }
    #expect(comp.modeSel == "plan")
    let reread = srv.hold(convA, "GET")
    refuse.release()
    try await waitFor { comp.cfg?.approvalMode == "acceptEdits" }
    #expect(comp.applying)
    reread.release()
    await retry.value
    #expect(comp.modeSel == "acceptEdits" && comp.cfgErr != nil && srv.hits(convA, "PATCH") == 2)
    let bare = try await Live()
    let bcomp = bare.comp
    let sec: (String, String) -> EventSection = {
      EventSection(
        id: $0, title: $0, summary: $1,
        details: [DetailSection(id: "mode", title: "Mode", text: $1, isCode: false)],
        sessionId: nil)
    }
    bare.conv.applySec(90, [sec("permission", "acceptEdits")])
    #expect(bcomp.cfg == nil)
    await bcomp.loadConfiguration()
    #expect(bcomp.cfg?.approvalMode == "acceptEdits")
    var cCfg = makeConfig(
      agent: "agent", harness: "codex-native", wrapper: "codex-native-ui", host: "host",
      online: true)
    bcomp.configuration = cCfg
    #expect(bcomp.modeSel == nil)
    let rep = sec("approval", "approve-for-me")
    bare.conv.applySec(91, [rep])
    #expect(bcomp.modeSel == "approve-for-me")
    cCfg.approvalMode = "full-access"
    bcomp.configuration = cCfg
    let stSec = EventSection(id: "status", title: "S", summary: "s", details: [], sessionId: nil)
    bare.conv.applySec(92, [rep, stSec])
    #expect(bcomp.modeSel == "full-access")
    let cold = try await Live(fields: claudeFields("plan"))
    offerHarnesses(cold.srv)
    try await held(
      cold.srv, convA, "GET", { await cold.comp.loadConfiguration() },
      { try await crossRead(cold, 0) })
    #expect(cold.comp.cfgErr == nil && cold.comp.modeSel == "plan")
    let full = codexFields(label: #""omnigent.codex_native.approval_mode":"full-access""#)
    let shared = try await Live(fields: full)
    offerHarnesses(shared.srv)
    var gate = shared.srv.hold(convA, "GET")
    let (one, two) = (
      Task { await shared.comp.loadConfiguration() }, Task { await shared.comp.loadConfiguration() }
    )
    for upd in 0..<4 {
      try await waitFor { gate.arrivals > 0 }
      #expect(gate.arrivals == 1)
      if upd != 2 { try await crossRead(shared, min(upd, 2)) }
      let next = shared.srv.hold(convA, "GET")
      gate.release()
      gate = next
    }
    gate.release()
    _ = await (one.value, two.value)
    #expect(shared.comp.cfgErr == nil && !shared.comp.harnessOptions.isEmpty)
    #expect(shared.comp.modeSel == "full-access" && shared.srv.hits(convA, "PATCH") == 0)
  }
  @Test func slashCommandsMentionsQuotesAndQueries() async throws {
    let (store, id, conv) = try await demoSession()
    defer { store.closeConversation(id) }
    let comp = conv.composer
    await comp.loadConfiguration()
    #expect(comp.cfg != nil && Set(["help", "new"]).isSubset(of: comp.slashCommands.map(\.name)))
    let help = await comp.sendText("/help")
    #expect(help == .handled && comp.commandNotice?.contains("/new") == true)
    #expect(comp.text == "/help" && comp.lastError == nil)
    comp.dismissCommandNotice()
    let fresh = await comp.sendText("/new")
    #expect(comp.commandNotice == nil && fresh == .newSession && comp.text.isEmpty)
    let argOut = await comp.sendText("/new now")
    #expect(argOut == .handled && comp.commandNotice == "/new does not accept arguments")
    var searched: [String] = []
    comp.searchMentions = { qry in
      searched.append(qry)
      if qry == "bad" { throw CoreError.InvalidState(message: "offline") }
      return ["src/\(qry).swift"]
    }
    (comp.text, comp.text) = ("see @old", "see @ma")
    try await waitFor { comp.mentionCandidates == ["src/ma.swift"] }
    #expect(searched == ["ma"])
    comp.text = "see @bad"
    try await waitFor { comp.mentionProblem != nil }
    #expect(comp.mentionCandidates.isEmpty && comp.mentionProblem?.contains("offline") == true)
    (comp.text, comp.text) = ("see ", "About this:")
    #expect(comp.mentionProblem == nil)
    comp.quote("line one\nline two")
    #expect(comp.quotes == [ReplyQuote(before: "About this:", text: "line one\nline two")])
    #expect(comp.text.isEmpty)
    comp.text = "Why?"
    let exp = "About this:\n\n> line one\n> line two\n\nWhy?"
    #expect(comp.draftMessage == exp)
    comp.queueDraft()
    #expect(comp.qItems.last?.text == exp && comp.quotes.isEmpty && comp.text.isEmpty)
    comp.quote("again")
    comp.removeQuote(at: 0)
    #expect(comp.quotes.isEmpty)
    let queries: [(String, String?)] = [
      ("@", ""), ("look at @src/Ma", "src/Ma"), ("mail me@example", nil),
      ("@src/main.swift and", nil), ("no mention", nil), ("@old\u{2003}@新/🪴", "新/🪴"),
      ("@old\r\nnext", nil), ("@src/@nested", nil), ("@src/@\u{301}", "src/@\u{301}"),
    ]
    for (inp, res) in queries { #expect(ComposerStore.mentionQuery(in: inp) == res) }
    let ent: (String, Bool) -> MentionEntry = { .init(path: $0, isDirectory: $1) }
    let list = [ent("src/zeta.swift", false), ent("src/model", true), ent("src/main.swift", false)]
    let hits = [
      ent("src/main.swift", false), ent("src/model/main_view.swift", false),
      ent("docs/main.md", false),
    ]
    #expect(
      ComposerStore.mentionRows(query: "src/", listing: list) == [
        "src/model/", "src/main.swift", "src/zeta.swift",
      ])
    #expect(
      ComposerStore.mentionRows(query: "src/ma", listing: list, matches: hits) == [
        "src/main.swift", "src/model/main_view.swift",
      ])
  }
  @Test func draftArchiveRoundTripFailureAndPrecedence() async throws {
    let dir = makeTempDir("draft-archive")
    defer { rmDir(dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let (acct, file) = ("server|alice", dir.appending(path: "drafts.json"))
    try Data(#"{"server|alice":{"conv_old":"plain text"}}"#.utf8).write(to: file)
    let arch = ComposerDraftArchive(fileURL: file)
    #expect(
      arch.lastError == nil && arch.draft(account: acct, session: "conv_old")?.text == "plain text")
    let draft = SavedDraft(
      text: "reply", quotes: [.init(before: "", text: "a quote")], mentions: ["docs/"])
    let quoteOnly = SavedDraft(text: " ", quotes: [.init(before: "", text: "q")])
    for (sid, val) in [
      ("conv_new", draft), ("conv_quote", quoteOnly), ("conv_old", SavedDraft(text: "  ")),
    ] { arch.record(val, account: acct, session: sid) }
    arch.flush()
    let rep = ComposerDraftArchive(fileURL: file)
    #expect(arch.lastError == nil && rep.draft(account: acct, session: "conv_new") == draft)
    #expect(rep.draft(account: acct, session: "conv_quote") == quoteOnly)
    #expect(rep.sessions(account: acct) == ["conv_new", "conv_quote"])
    #expect(draft.message == "> a quote\n\nreply")
    let blk = dir.appending(path: "blocker")
    try Data().write(to: blk)
    let bad = ComposerDraftArchive(
      fileURL: blk.appending(path: "d.json"), saveDelay: .milliseconds(1))
    var reported: [String] = []
    bad.record(SavedDraft(text: "hello"), account: "a", session: "s") { reported.append($0) }
    try await waitFor { bad.lastError != nil }
    #expect(reported.count == 1 && reported.first?.contains("could not be saved") == true)
    #expect(bad.draft(account: "a", session: "s")?.text == "hello")
    let store = try await liveStore(Server())
    let mem = ComposerDraftArchive(fileURL: dir.appending(path: "m.json"), saveDelay: .seconds(60))
    mem.record(
      SavedDraft(text: "saved"), account: try #require(store.connectedServer?.accountId),
      session: "conv_a"
    ) { _ in }
    store.draftArchive = mem
    #expect(try store.conv().composer.text == "saved")
    store.closeConversation("conv_a")
    try #require(store.core).updateComposer(sessionId: "conv_a", text: "typed since")
    #expect(try store.conv().composer.text != "saved")
  }
  @Test func editDuringWrite() async throws {
    for flush in [false, true] {
      let dir = makeTempDir("draft-write")
      let file = dir.appending(path: "composer-drafts.json")
      defer { rmDir(dir) }
      let ((started, signal), resume) = (
        AsyncStream<Bool>.makeStream(), DispatchSemaphore(value: 0)
      )
      let arch = ComposerDraftArchive(fileURL: file, saveDelay: .milliseconds(1)) { drafts, url in
        if drafts["a"]?["s"]?.text == "first" {
          signal.yield(Thread.isMainThread)
          guard resume.wait(timeout: .now() + 5) == .success else { return "Writer timed out" }
          if flush { return "Superseded write failed" }
        }
        return ComposerDraftArchive.writeFile(drafts, to: url)
      }
      var errs: [String] = []
      arch.record(SavedDraft(text: "first"), account: "a", session: "s") { errs.append($0) }
      var iter = started.makeAsyncIterator()
      #expect(await iter.next() == false)
      let last = SavedDraft(
        text: "last", quotes: [.init(before: "reply", text: "quoted")], mentions: ["docs/"])
      arch.record(SavedDraft(text: "second"), account: "a", session: "s")
      arch.record(last, account: "a", session: "s")
      resume.signal()
      let disk: (String) -> SavedDraft? = {
        ComposerDraftArchive(fileURL: file).draft(account: "a", session: $0)
      }
      if flush {
        arch.flush()
        #expect(disk("s") == last)
        let next = SavedDraft(text: "after flush")
        arch.record(next, account: "a", session: "another-session")
        try await waitFor { disk("another-session") == next }
      }
      try await waitFor { disk("s") == last }
      #expect(arch.lastError == nil && errs.isEmpty)
    }
  }
}
