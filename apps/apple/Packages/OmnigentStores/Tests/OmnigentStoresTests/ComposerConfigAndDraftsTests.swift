import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
@Suite("Composer configuration, drafts, and mentions", .timeLimit(.minutes(1)))
struct ComposerConfigAndDraftsTests {
  private func loaded(_ fields: String = codexFields) async throws -> LiveComposer {
    let live = try await LiveComposer(fields: fields)
    offerHarnesses(live.server)
    await live.composer.loadConfiguration()
    return live
  }
  private func codex(_ model: String, _ effort: String) -> String {
    codexFields
      .replacingOccurrences(
        of: #""model_override":"sample-balanced""#, with: #""model_override":"\#(model)""#
      )
      .replacingOccurrences(
        of: #""reasoning_effort":"high""#, with: #""reasoning_effort":"\#(effort)""#)
  }
  private func crossRead(_ live: LiveComposer, update: Int) async throws {
    let title = "List update \(update)"
    let status = update.isMultiple(of: 2) ? "running" : "idle"
    let row = #"{"id":"conv_a","title":"\#(title)","status":"\#(status)","created_at":1}"#
    live.server.route(
      "/v1/sessions", .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    live.store.refreshSessions()
    try await eventually("epoch") {
      live.store.sessionList.sessionWithoutActivity("conv_a")?.title == title
    }
  }

  @Test func smartRoutingAndHarnessSwitch() async throws {
    let live = try await loaded()
    let comp = live.composer
    let srv = live.server
    let routed = codexFields + #","cost_control_mode_override":"on""#
    srv.route(sessionPath, method: "PATCH", snapshot(routed))
    await comp.setSmartRouting(true)
    #expect(comp.isSmartRoutingOn)
    srv.route(sessionPath, method: "GET", snapshot(routed))
    try await live.settle()
    srv.fail(sessionPath, method: "PATCH")
    let patchCount = { srv.requests(to: sessionPath, method: "PATCH").count }
    let initial = patchCount()
    await comp.selectModel("sample-fast")
    #expect(comp.configurationError != nil && patchCount() == initial + 1)
    try await live.settle()
    await comp.selectEffort("low")
    #expect(patchCount() == initial + 2 && comp.isSmartRoutingOn)
    await comp.switchHarness(to: "target")
    #expect(comp.configurationError != nil && comp.configuration?.harness == "codex-native")
    try await live.settle()
    let switched = snapshot(
      claudeFields("default").replacingOccurrences(
        of: #""agent_id":"claude""#, with: #""agent_id":"target-clone""#))
    let switchPath = "\(sessionPath)/switch-agent"
    srv.route(switchPath, method: "POST", switched)
    try await whileHeld(srv, path: switchPath, method: "POST") {
      await comp.switchHarness(to: "target")
    } during: {
      #expect(comp.isApplyingConfiguration)
      srv.route(sessionPath, method: "GET", switched)
    }
    #expect(comp.configurationError == nil && !comp.isApplyingConfiguration)
    #expect(comp.configuration?.harness == "claude-native")
  }

  @Test func optimisticChoicesRefusalAndStaleRead() async throws {
    let live = try await loaded()
    let comp = live.composer
    let srv = live.server
    let cfg = { comp.configuration }
    let fastHigh = codex("sample-fast", "high")
    srv.route(sessionPath, method: "PATCH", snapshot(fastHigh))
    try await whileHeld(srv) {
      await comp.selectModel("sample-fast")
    } during: {
      #expect(
        cfg()?.modelOverride == "sample-fast" && cfg()?.effort == "high"
          && comp.isApplyingConfiguration)
    }
    #expect(cfg()?.modelOverride == "sample-fast" && comp.configurationError == nil)
    srv.route(sessionPath, method: "GET", snapshot(fastHigh))
    try await live.settle()
    let fastLow = codex("sample-fast", "low")
    srv.route(sessionPath, method: "PATCH", snapshot(fastLow))
    try await whileHeld(srv) {
      await comp.selectEffort("low")
    } during: {
      #expect(cfg()?.effort == "low")
    }
    #expect(cfg()?.effort == "low" && cfg()?.modelOverride == "sample-fast")
    #expect(comp.configurationError == nil && !comp.isApplyingConfiguration)
    srv.route(sessionPath, method: "GET", snapshot(fastLow))
    try await live.settle()
    let cancelled = Task { await comp.selectEffort("high") }
    cancelled.cancel()
    await cancelled.value
    #expect(!comp.isApplyingConfiguration)
    try await live.settle()
    let writesBefore = srv.requests(to: sessionPath, method: "PATCH").count
    srv.fail(sessionPath, method: "PATCH")
    try await whileHeld(srv) {
      await comp.selectModel("sample-balanced")
    } during: {
      #expect(cfg()?.modelOverride == "sample-balanced")
      comp.harnessReported(mode: "plan")
    }
    #expect(cfg()?.modelOverride == "sample-fast" && cfg()?.effort == "low")
    #expect(
      cfg()?.approvalMode == "plan" && comp.configurationError != nil
        && !comp.isApplyingConfiguration)
    try await live.settle()
    #expect(srv.requests(to: sessionPath, method: "PATCH").count == writesBefore + 1)
    await comp.selectEffort("high")
    #expect(cfg()?.effort == "low" && comp.configurationError != nil)
    try await whileHeld(srv, method: "GET") {
      await comp.loadConfiguration()
    } during: {
      var switched = try #require(live.conversation.header)
      switched.settings?.harness = "claude-native"
      switched.settings?.wrapper = "claude-code-native-ui"
      live.conversation.apply(revision: 2, change: .init(rows: [], header: switched, sections: nil))
    }
    #expect(cfg() == nil && comp.approvalModeMenu == nil && comp.configurationRevision == 1)
  }

  @Test func approvalModeReportedChipAndSnapshotRecovery() async throws {
    let claude = try await loaded(claudeFields("default"))
    let comp = claude.composer
    let srv = claude.server
    let accepting = snapshot(claudeFields("acceptEdits"))
    srv.route(sessionPath, method: "PATCH", accepting)
    try await whileHeld(srv) {
      await comp.selectApprovalMode("acceptEdits")
    } during: {
      #expect(
        comp.configuration?.approvalMode == "acceptEdits"
          && comp.approvalModeMenu?.selected == "acceptEdits")
    }
    #expect(comp.configuration?.approvalMode == "acceptEdits" && comp.configurationError == nil)
    srv.route(sessionPath, method: "GET", accepting)
    try await claude.settle()
    srv.fail(sessionPath, method: "PATCH")
    let refuseGate = srv.hold(sessionPath, method: "PATCH")
    let retryTask = Task { await comp.selectApprovalMode("plan") }
    try await eventually("refuse PATCH") { refuseGate.arrivals == 1 }
    #expect(comp.approvalModeMenu?.selected == "plan")
    let reread = srv.hold(sessionPath, method: "GET")
    refuseGate.release()
    try await eventually("rollback") { comp.configuration?.approvalMode == "acceptEdits" }
    #expect(comp.isApplyingConfiguration)
    reread.release()
    await retryTask.value
    #expect(comp.approvalModeMenu?.selected == "acceptEdits" && comp.configurationError != nil)
    #expect(srv.requests(to: sessionPath, method: "PATCH").count == 2)
    let labelless = try await LiveComposer()
    let lcomp = labelless.composer
    let section: (String, String) -> EventSection = { id, mode in
      let detail = DetailSection(id: "mode", title: "Mode", text: mode, isCode: false)
      return EventSection(id: id, title: id, summary: mode, details: [detail], sessionId: nil)
    }
    let applySec: (UInt64, [EventSection]) -> Void = { rev, sec in
      labelless.conversation.apply(
        revision: rev, change: .init(rows: [], header: nil, sections: sec))
    }
    applySec(90, [section("permission", "acceptEdits")])
    #expect(lcomp.configuration == nil)
    await lcomp.loadConfiguration()
    #expect(lcomp.configuration?.approvalMode == "acceptEdits")
    var codexCfg = makeConfig(
      agentID: "agent", harness: "codex-native", wrapper: "codex-native-ui", host: "host",
      online: true)
    lcomp.configuration = codexCfg
    #expect(lcomp.approvalModeMenu?.selected == nil)
    let reported = section("approval", "approve-for-me")
    applySec(91, [reported])
    #expect(lcomp.approvalModeMenu?.selected == "approve-for-me")
    codexCfg.approvalMode = "full-access"
    lcomp.configuration = codexCfg
    let statusSec = EventSection(
      id: "status", title: "S", summary: "s", details: [], sessionId: nil)
    applySec(92, [reported, statusSec])
    #expect(lcomp.approvalModeMenu?.selected == "full-access")
    let cold = try await LiveComposer(fields: claudeFields("plan"))
    offerHarnesses(cold.server)
    try await whileHeld(cold.server, method: "GET") {
      await cold.composer.loadConfiguration()
    } during: {
      try await crossRead(cold, update: 0)
    }
    #expect(
      cold.composer.configurationError == nil && cold.composer.approvalModeMenu?.selected == "plan")
    let fullAccess =
      #""omnigent.wrapper":"codex-native-ui","omnigent.codex_native.approval_mode":"full-access""#
    let fields = codexFields.replacingOccurrences(
      of: #""omnigent.wrapper":"codex-native-ui""#, with: fullAccess)
    let shared = try await LiveComposer(fields: fields)
    offerHarnesses(shared.server)
    var gate = shared.server.hold(sessionPath, method: "GET")
    let first = Task { await shared.composer.loadConfiguration() }
    let second = Task { await shared.composer.loadConfiguration() }
    for update in 0..<4 {
      try await eventually("shared GET") { gate.arrivals > 0 }
      #expect(gate.arrivals == 1)
      if update != 2 { try await crossRead(shared, update: min(update, 2)) }
      let next = shared.server.hold(sessionPath, method: "GET")
      gate.release()
      gate = next
    }
    gate.release()
    await first.value
    await second.value
    #expect(shared.composer.configurationError == nil && !shared.composer.harnessOptions.isEmpty)
    #expect(shared.composer.approvalModeMenu?.selected == "full-access")
    #expect(shared.server.requests(to: sessionPath, method: "PATCH").isEmpty)
  }

  @Test func slashCommandsMentionsQuotesAndQueries() async throws {
    let (store, id, conv) = try await demoSession()
    defer { store.closeConversation(id) }
    let comp = conv.composer
    await comp.loadConfiguration()
    try #require(comp.configuration != nil)
    let names = comp.slashCommands.map(\.name)
    #expect(names.contains("help") && names.contains("new"))
    comp.text = "/help"
    let help = await comp.send()
    #expect(help == .handled && comp.commandNotice?.contains("/new") == true)
    #expect(comp.text == "/help" && comp.lastError == nil)
    comp.dismissCommandNotice()
    #expect(comp.commandNotice == nil)
    comp.text = "/new"
    let fresh = await comp.send()
    #expect(fresh == .newSession && comp.text.isEmpty)
    comp.text = "/new now"
    let argOutcome = await comp.send()
    #expect(argOutcome == .handled && comp.commandNotice == "/new does not accept arguments")
    var searched: [String] = []
    comp.searchMentions = { query in
      searched.append(query)
      if query == "bad" { throw CoreError.InvalidState(message: "offline") }
      return ["src/\(query).swift"]
    }
    comp.text = "see @old"
    comp.text = "see @ma"
    try await eventually("results") { comp.mentionCandidates == ["src/ma.swift"] }
    #expect(searched == ["ma"])
    comp.text = "see @bad"
    try await eventually("failure") { comp.mentionProblem != nil }
    #expect(comp.mentionCandidates.isEmpty && comp.mentionProblem?.contains("offline") == true)
    comp.text = "see "
    #expect(comp.mentionProblem == nil)
    comp.text = "About this:"
    comp.quote("line one\nline two")
    let expectedQuote = ReplyQuote(before: "About this:", text: "line one\nline two")
    #expect(comp.quotes == [expectedQuote] && comp.text.isEmpty)
    comp.text = "Why?"
    let expected = "About this:\n\n> line one\n> line two\n\nWhy?"
    #expect(comp.draftMessage == expected)
    comp.queueDraft()
    #expect(comp.queue.items.last?.text == expected && comp.quotes.isEmpty && comp.text.isEmpty)
    comp.quote("again")
    comp.removeQuote(at: 0)
    #expect(comp.quotes.isEmpty)
    let queries: [(String, String?)] = [
      ("@", ""), ("look at @src/Ma", "src/Ma"), ("mail me@example", nil),
      ("@src/main.swift and", nil), ("no mention", nil), ("@old\u{2003}@新/🪴", "新/🪴"),
      ("@old\r\nnext", nil), ("@src/@nested", nil), ("@src/@\u{301}", "src/@\u{301}"),
    ]
    for (input, exp) in queries { #expect(ComposerStore.mentionQuery(in: input) == exp) }
    let ent: (String, Bool) -> MentionEntry = { MentionEntry(path: $0, isDirectory: $1) }
    let list = [ent("src/zeta.swift", false), ent("src/model", true), ent("src/main.swift", false)]
    #expect(
      ComposerStore.mentionRows(query: "src/", listing: list) == [
        "src/model/", "src/main.swift", "src/zeta.swift",
      ])
    let hits = [
      ent("src/main.swift", false), ent("src/model/main_view.swift", false),
      ent("docs/main.md", false),
    ]
    #expect(
      ComposerStore.mentionRows(query: "src/ma", listing: list, matches: hits) == [
        "src/main.swift", "src/model/main_view.swift",
      ])
  }

  @Test func draftArchiveRoundTripFailureAndPrecedence() async throws {
    let folder = makeTempDir("draft-archive")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let acct = "server|alice"
    let file = folder.appending(path: "drafts.json")
    try Data(#"{"server|alice":{"conv_old":"plain text"}}"#.utf8).write(to: file)
    let archive = ComposerDraftArchive(fileURL: file)
    #expect(
      archive.lastError == nil
        && archive.draft(account: acct, session: "conv_old") == SavedDraft(text: "plain text"))
    let draft = SavedDraft(
      text: "reply", quotes: [.init(before: "", text: "a quote")], mentions: ["docs/"])
    let quoteOnly = SavedDraft(text: " ", quotes: [.init(before: "", text: "q")])
    archive.record(draft, account: acct, session: "conv_new")
    archive.record(quoteOnly, account: acct, session: "conv_quote")
    archive.record(SavedDraft(text: "  "), account: acct, session: "conv_old")
    archive.flush()
    let reopened = ComposerDraftArchive(fileURL: file)
    #expect(archive.lastError == nil && reopened.draft(account: acct, session: "conv_new") == draft)
    #expect(reopened.draft(account: acct, session: "conv_quote") == quoteOnly)
    #expect(
      reopened.sessions(account: acct) == ["conv_new", "conv_quote"]
        && draft.message == "> a quote\n\nreply")
    let blocker = folder.appending(path: "blocker")
    try Data().write(to: blocker)
    let unwritable = ComposerDraftArchive(
      fileURL: blocker.appending(path: "composer-drafts.json"), saveDelay: .milliseconds(1))
    var reported: [String] = []
    unwritable.record(SavedDraft(text: "hello"), account: "a", session: "s") { reported.append($0) }
    try await eventually("save failure") { unwritable.lastError != nil }
    #expect(reported.count == 1 && reported.first?.contains("could not be saved") == true)
    #expect(unwritable.draft(account: "a", session: "s")?.text == "hello")
    let store = try await connectedStore(RouteServer())
    let account = try #require(store.connectedServer?.accountId)
    let mem = ComposerDraftArchive(
      fileURL: folder.appending(path: "m.json"), saveDelay: .seconds(60))
    mem.record(SavedDraft(text: "saved"), account: account, session: "conv_a") { _ in }
    store.draftArchive = mem
    let firstConv = try #require(store.conversation("conv_a"))
    #expect(firstConv.composer.text == "saved")
    store.closeConversation("conv_a")
    let core = try #require(store.core)
    try core.updateComposer(sessionId: "conv_a", text: "typed since")
    let reopenedConv = try #require(store.conversation("conv_a"))
    #expect(reopenedConv.composer.text != "saved")
  }

  @Test(arguments: [false, true])
  func editDuringWrite(flush: Bool) async throws {
    let folder = makeTempDir("draft-write")
    let fileURL = folder.appending(path: "composer-drafts.json")
    defer { try? FileManager.default.removeItem(at: folder) }
    let (started, signal) = AsyncStream<Bool>.makeStream()
    let resume = DispatchSemaphore(value: 0)
    let archive = ComposerDraftArchive(fileURL: fileURL, saveDelay: .milliseconds(1)) {
      drafts, url in
      if drafts["a"]?["s"]?.text == "first" {
        signal.yield(Thread.isMainThread)
        guard resume.wait(timeout: .now() + 5) == .success else { return "Writer timed out" }
        if flush { return "Superseded write failed" }
      }
      return ComposerDraftArchive.writeFile(drafts, to: url)
    }
    var errors: [String] = []
    archive.record(SavedDraft(text: "first"), account: "a", session: "s") { errors.append($0) }
    var starts = started.makeAsyncIterator()
    #expect(await starts.next() == false)
    archive.record(SavedDraft(text: "second"), account: "a", session: "s")
    let last = SavedDraft(
      text: "last", quotes: [.init(before: "reply", text: "quoted")], mentions: ["docs/"])
    archive.record(last, account: "a", session: "s")
    resume.signal()
    let disk: (String) -> SavedDraft? = {
      ComposerDraftArchive(fileURL: fileURL).draft(account: "a", session: $0)
    }
    if flush {
      archive.flush()
      #expect(disk("s") == last)
      let next = SavedDraft(text: "after flush")
      archive.record(next, account: "a", session: "another-session")
      try await eventually("after flush") { disk("another-session") == next }
    }
    try await eventually("newest draft") { disk("s") == last }
    #expect(archive.lastError == nil && errors.isEmpty)
  }
}
