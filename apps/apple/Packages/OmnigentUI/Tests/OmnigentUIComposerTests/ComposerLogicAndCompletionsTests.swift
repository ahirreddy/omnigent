import CoreGraphics
import Foundation
import ImageIO
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias Attachment = OmnigentCoreFFI.Attachment
private typealias CState = ComposerViewState
private typealias Samp = ComposerSamples
private typealias Comps = ComposerCompletions
private typealias Rules = HostMoveRules
private typealias Cfg = ComposerConfiguration
private typealias Intent = ComposerSendIntent
private typealias Tok = ComposerTokens

@Suite("Composer rules, configuration & liveness")
@MainActor struct ComposerRulesAndConfigurationTests {
  private func rul(
    _ state: CState, _ draft: String, que: Bool = true, lay: ComposerLayoutStyle = .platformDefault
  ) -> ComposerSendRules {
    ComposerSendRules(state: state, draft: draft, canQueue: que, layout: lay)
  }
  private func comp(_ draft: String, _ cmds: [SlashCommand] = [], _ mnt: [String] = []) -> Comps {
    Comps(draft: draft, commands: cmds, mentions: mnt)
  }
  private func cmd(_ name: String, _ pfx: String = "/", skill: Bool = false) -> SlashCommand {
    SlashCommand(name: name, prefix: pfx, isSkill: skill)
  }

  @Test func sendRulesModesAndConfig() {
    let refusal = "Shell commands can't include @mentions; remove them or drop the leading `!`."
    var (start, sess, shell, quick) = (
      CState(purpose: .start), CState(purpose: .session), CState(purpose: .session),
      CState(purpose: .session)
    )
    (start.availability, sess.availability, shell.shellHint, quick.quickAnswer) = (
      .unavailable(reason: "Configure this harness on the host."), .unavailable(reason: "x"),
      ComposerShellHint(refusal: nil), ComposerQuickAnswer(question: "w", answer: "b")
    )
    var shellRef = shell
    (shellRef.shellHint, quick.slashCommands) = (
      ComposerShellHint(refusal: refusal), [cmd("mcp"), cmd("mcp-builder", skill: true)]
    )
    let (refused, hadMCP, codexModes) = (
      rul(shellRef, "!ls", lay: .card),
      !Comps.offered(draft: "/mcp", dismissed: nil, state: quick).items.isEmpty, Samp.codexModes()
    )
    quick.mcpPanel = McpServersPanelState()
    var modes = Samp.claudeModes()
    modes.options.append(
      .init(id: "bypassPermissions", label: "Full access", risk: .fullAccess, isSwitchable: false))
    modes.selectedID = "auto"
    let nextDef = modes.next?.id
    modes.selectedID = "bypassPermissions"
    let nextByp = modes.next
    modes.selectedID = nil
    func blk(_ state: CState, _ txt: String, _ que: Bool = true) -> String? {
      rul(state, txt, que: que, lay: .card).blockedReason(for: .send)
    }
    func alt(_ itn: Intent, _ steer: Bool) -> Intent? {
      itn.alternative(canSteer: steer, canQueue: true)
    }
    #expect(
      start.isEditable && blk(start, "hi", false) == "Configure this harness on the host."
        && !sess.isEditable && shell.shellHint?.text == "Shell command" && blk(shell, "!ls") == nil
        && shellRef.shellHint?.text == refusal && refused.blockedReason(for: .send) == refusal
        && refused.blockedReason(for: .queue) == refusal
        && blk(quick, "hi", false) == "Close the quick answer to send." && hadMCP
        && Comps.offered(draft: "/mcp", dismissed: nil, state: quick).items.isEmpty
        && McpServersPanelState.isRequested(by: " /mcp ")
        && !McpServersPanelState.isRequested(by: "/mcp all")
        && codexModes.selected?.label == "Auto-approve"
        && codexModes.options.map(\.risk).max() == .fullAccess
        && ApprovalRisk.allCases.allSatisfy { $0.systemImage.contains("shield") }
        && nextDef == "default" && nextByp == nil && modes.next == nil && modes.selected == nil
        && [
          (false, true, false, true, Intent.send), (true, true, false, true, .steer),
          (true, false, false, true, .queue), (true, true, true, true, .queue),
          (true, true, false, false, .queue),
        ].allSatisfy {
          Intent.resolve(
            isRunning: $0.0, canSteer: $0.1, hasQueue: $0.2, canQueue: true, prefersSteer: $0.3)
            == $0.4
        } && alt(.steer, true) == .queue && alt(.queue, true) == .steer && alt(.queue, false) == nil
    )
  }

  @Test func blockedSendsConfigurationAndNames() {
    var (run, quote, send, noQ, cfg, nat) = (
      Samp.running, Samp.idle, Samp.idle, CState(isRunning: true), Samp.codexConfiguration,
      Samp.running
    )
    (run.queue, run.attachments) = ([], [.init(id: "a", title: "a", kind: .file)])
    let ready = rul(run, "see")
    (
      run.attachments[0].state, quote.quotes, send.delivery, noQ.canQueueWhileRunning,
      noQ.prefersSteer
    ) = (.uploading(progress: nil), [.init(text: "q")], .sending, false, false)
    let awaiting = rul(noQ, "d")
    noQ.canSteer = true
    let steerOnly = rul(noQ, "d")
    let cfgOK =
      cfg.defaultModelTitle == "Default (GPT-5.2 Codex)" && cfg.modelTitle == "GPT-5.2 Codex"
      && cfg.isModelInherited && cfg.defaultEffortTitle == "Default (Medium)"
      && cfg.visibleModels.map(\.id) == ["gpt-5.2-codex", "gpt-5.2"] && cfg.canSelect(model: nil)
      && cfg.canSelect(model: "gpt-5.2") && !cfg.canSelect(model: "o4-mini")
      && !cfg.canSelect(model: "claude-opus") && cfg.efforts == ["low", "medium", "high"]
      && cfg.effortKept(selecting: "gpt-5.2") == "high"
    cfg.selectedEffort = "minimal"
    let minOK =
      cfg.effortKept(selecting: "gpt-5.2") == "minimal"
      && cfg.effortKept(selecting: "gpt-5.2-codex") == nil
    (cfg.selectedModelId, cfg.selectedEffort) = ("claude-opus", "max")
    var routed = Cfg(
      modelOptions: [.init(id: "fast", supportedReasoningEfforts: ["low", "high"])],
      selectedModelId: "fast", selectedEffort: "high")
    let unrouted = (routed.modelTitle, routed.pickedModelId)
    routed.smartRouting = .enabled
    (nat.queue, nat.prefersSteer, nat.canSteer, nat.configuration) = (
      [], true, true, Cfg(harness: "codex-native")
    )
    #expect(
      ready.intent == .steer && ready.blockedReason(for: .steer) == nil
        && rul(run, "see").blockedReason(for: .queue) == "Waiting for attachments to upload."
        && rul(quote, "").sendBlockedReason == nil && rul(send, "n").sendBlockedReason == nil
        && rul(send, "n", que: false).sendBlockedReason == "Sending"
        && !DeliveryState.uncertain(message: "x").acceptsSend(canQueue: true)
        && awaiting.intent == .send && awaiting.blockedReason(for: .queue) != nil
        && steerOnly.intent == .steer && steerOnly.alternative == nil && cfgOK && minOK
        && cfg.validated.selectedModelId == nil && cfg.validated.selectedEffort == nil
        && cfg.harnessChoices.first { $0.id == "agent_pi" }?.unavailableReason != nil
        && unrouted == ("fast", "fast") && routed.modelTitle == "Smart Routing"
        && routed.effortTitle == nil && !routed.isModelInherited
        && Samp.context.summary() == "Codex \u{00B7} Mac Studio \u{00B7} omnigent / auth-refresh"
        && ExecutionContext().summary() == "Execution context"
        && ["", " \t", "\u{00A0}"].allSatisfy { spc in
          rul(nat, spc).sendBlockedReason == "Type a message."
            && rul(nat, spc + "/goal x").intent == .send
            && rul(nat, spc + "/goal x").sendBlockedReason == nil
            && rul(nat, spc + "see /goal").intent == .steer
            && rul(nat, spc + "see /goal").sendBlockedReason == nil
        }
        && [
          ("Team" as String?, "http://127.0.0.1:6767", "This Mac" as String?, "Team"),
          (nil, "http://127.0.0.1:6767", "This Mac", "This Mac"),
          (nil, "http://127.0.0.1:6767", nil, "127.0.0.1:6767"),
          (nil, "https://omni.example.com:8443/x", "This Mac", "omni.example.com:8443"),
        ].allSatisfy {
          ExecutionContext.serverDisplayName(name: $0.0, baseURL: $0.1, loopbackName: $0.2) == $0.3
        })
  }

  @Test func completionsCachePerformAndTokens() {
    let cmds = [
      cmd("compact"), cmd("context"), cmd("triage", skill: true), cmd("commit", skill: true),
    ]
    let (full, mid, paths) = (
      comp("/", cmds + (0..<12).map { cmd("skill\($0)", skill: true) }),
      comp("please run /co", cmds), ["src/", "docs/", "README.md", "src/main.swift"]
    )
    let (root, inside, flt, cache) = (
      comp("see @", [], paths), comp("@src/", [], paths), comp("@src/ma", [], paths),
      ComposerCompletionCache()
    )
    var (shared, mntOnly, sent, queued) = (
      CState(
        slashCommands: [cmd("help"), cmd("context")],
        mentionCandidates: ["Sources/App.swift", "Sources/"]), CState(), 0, 0
    )
    (shared.slashCommandsNote, shared.mentionsNote, mntOnly.mentions) = (
      "Skills load", "File search failed", ["Sources/App.swift"]
    )
    let acts = ComposerActions(send: { sent += 1 }, extras: .init(queueDraft: { queued += 1 }))
    let tokCmds = [
      cmd("review"), cmd("compact"), cmd("deploy-notes", skill: true),
      cmd("lint", "$", skill: true),
    ]
    let mPaths = ["src/app.swift", "src/app.swift:3-9", "README.md"]
    func hit(_ txt: String, _ cmds: [SlashCommand] = [], _ mnt: [String] = []) -> [String] {
      cache.result(draft: txt, commands: cmds, mentions: mnt).items.map(\.title)
    }
    func off(_ txt: String, _ dis: String? = nil) -> [String] {
      Comps.offered(draft: txt, dismissed: dis, state: shared).items.map(\.title)
    }
    func tok(_ kind: Tok.Kind, _ rng: Range<Int>) -> Tok.Token { Tok.Token(kind: kind, range: rng) }
    func run(_ itn: Intent, _ state: CState, _ txt: String) -> Bool {
      acts.perform(itn, rules: rul(state, txt))
    }
    func run(_ itn: Intent, _ txt: String) -> Bool { run(itn, CState(), txt) }
    #expect(
      full.items.count == 16 && full.items.first?.section == "Commands"
        && full.items[2].section == "Skills" && full.items[2].title == "/triage"
        && full.items.count { $0.section != nil } == 2 && mid.items.map(\.title) == ["/commit"]
        && mid.applying(mid.items[0]) == "please run /commit "
        && comp("a /usr/bin", cmds).items.isEmpty && comp("/co ", cmds).items.isEmpty
        && comp("/co", cmds).items.count == 3 && root.mentionFolder?.isEmpty == true
        && root.items.map(\.title) == paths && root.items[0].isFolder
        && root.applying(root.items[0]) == "see @src/" && root.removingToken() == "see "
        && inside.mentionFolder == "src" && inside.items.map(\.title) == ["src/main.swift"]
        && flt.applying(flt.items[0]) == "@src/main.swift "
        && comp("@", [], (0..<80).map { "f\($0).txt" }).items.count == Comps.mentionLimit
        && hit("/", [cmd("first")]) == ["/first"] && hit("/").isEmpty
        && hit("@", [], ["a.swift"]) == ["a.swift"] && hit("@", [], ["b.swift"]) == ["b.swift"]
        && off("/").count == 2 && off("/", "/").isEmpty && off("/c", "/") == ["/context"]
        && Comps.note(draft: "/", state: shared) == "Skills load"
        && Comps.failedMentionNote(draft: "@zzz", dismissed: nil, state: shared)
          == "File search failed"
        && Comps.failedMentionNote(draft: "@zzz", dismissed: "@zzz", state: shared) == nil
        && !run(.send, " ") && run(.send, "hi") && run(.send, mntOnly, "")
        && run(.queue, CState(isRunning: true), "n") && sent == 2 && queued == 1
        && ([
          ("/review x", false, [], [tok(.command, 0..<7)]),
          ("/REVIEW x", false, [], [tok(.command, 0..<7)]), ("/Deploy-notes", false, [], []),
          ("hi /review", false, [], []), ("!git status", false, [], []),
          ("$lint src", false, [], [tok(.command, 0..<5)]),
          ("!git status", true, [], [tok(.shell, 0..<1)]),
          (
            "/review @src/app.swift:3-9, and @README.md.", false, mPaths,
            [tok(.command, 0..<7), tok(.mention, 8..<26), tok(.mention, 32..<42)]
          ), ("x@README.md", false, mPaths, []), ("@README.mdx", false, mPaths, []),
        ] as [(String, Bool, [String], [Tok.Token])]).allSatisfy {
          Tok(draft: $0.0, source: .init(commands: tokCmds, isShell: $0.1, mentions: $0.2)).tokens
            == $0.3
        })
  }

  @Observable fileprivate final class DraftModel { var text = "" }

  @Test func draftRecallCreatorsAndHarnessMenus() throws {
    let model = DraftModel()
    let changes = Mutex(0)
    let draft = withObservationTracking {
      ComposerDraft(get: { model.text }, set: { model.text = $0 })
    } onChange: {
      changes.withLock { $0 += 1 }
    }
    model.text = "typed"
    let (binding, pasted) = (
      draft.binding, String(repeating: "Cafe\u{301} ☕️\r\n👩‍💻\t確認\n", count: 64)
    )
    let typedVal = binding.wrappedValue
    binding.wrappedValue = "edited"
    let storage = NSMutableAttributedString(string: pasted)
    let snap = ComposerDraft.editorText(storage.string)
    storage.mutableString.append("more")
    var recall = PromptRecall()
    let prompts = ["first", "second", "third"]
    let recallOK =
      ([
        (true, "d", nil), (true, "", "third"), (true, "third", "second"), (true, "second", "first"),
        (true, "first", nil), (false, "first", "second"), (false, "second", "third"),
        (false, "third", ""), (false, "", nil), (true, "", "third"),
      ] as [(Bool, String, String?)]).allSatisfy {
        ($0.0
          ? recall.older(draft: $0.1, prompts: prompts)
          : recall.newer(draft: $0.1, prompts: prompts)) == $0.2
      }
    let effs = ["low", "medium", "high"]
    var cycle = Cfg(modelOptions: [
      .init(id: "a", defaultReasoningEffort: "medium", supportedReasoningEfforts: effs),
      .init(id: "h", hidden: true),
      .init(id: "b", supportedReasoningEfforts: effs, isDefault: true),
    ])
    let firstNext = cycle.nextModelID
    cycle.selectedModelId = "a"
    let midCycle = (cycle.nextModelID, cycle.nextEffort)
    cycle.selectedEffort = "high"
    let long =
      ["house-a", "gpt-5", "claude-opus-4", "gemini-2", "claude-haiku"]
      + (1...6).map { "gpt-4.\($0)" }
    var sels: [String] = []
    var acts = ComposerActions(
      send: {}, selectModel: { sels.append($0 ?? "defM") },
      selectEffort: { sels.append($0 ?? "defE") })
    acts.extras.selectApprovalMode = { sels.append($0.id) }
    var state = CState(
      configuration: Cfg(
        modelOptions: [.init(id: "m", supportedReasoningEfforts: ["low", "high"])],
        selectedModelId: "m", selectedEffort: "high"), approvalModes: Samp.codexModes())
    let menus = try #require(SessionHarnessMenus(state: state, actions: acts))
    menus.configuration?.actions.selectModel?(nil)
    menus.configuration?.actions.selectEffort?("low")
    menus.approval?.choose("approve-for-me")
    state.approvalModes = Samp.claudeModes()
    state.configuration?.smartRouting = .enabled
    let next = try #require(SessionHarnessMenus(state: state, actions: acts))
    next.approval?.choose("acceptEdits")
    state.isReadOnly = true
    let roMenus = SessionHarnessMenus(state: state, actions: acts)
    (state.isReadOnly, state.availability) = (false, .unavailable(reason: "x"))
    let hasT = ComposerDraftText.hasText
    #expect(
      recallOK
        && [
          ("claude-opus-4", nil as String?, "anthropic"),
          ("us.anthropic.claude-sonnet", nil, "anthropic"),
          ("databricks-kimi-k2", nil, "moonshotai"), ("openrouter/meta-llama/llama-3", nil, "meta"),
          ("o3-mini", nil, "openai"), ("house-model", "Gemini 2.5", "google"),
        ].allSatisfy { ModelCreator.of(id: $0.0, model: nil, displayName: $0.1).id == $0.2 }
        && changes.withLock { $0 } == 0 && typedVal == "typed" && model.text == "edited"
        && !hasT("") && !hasT(" \n\t") && hasT(" a ") && snap.isContiguousUTF8
        && snap.utf8.elementsEqual(pasted.utf8) && recall.isBrowsing("third")
        && !recall.isBrowsing("third, edited")
        && recall.newer(draft: "third, edited", prompts: prompts) == nil
        && recall.older(draft: "third, edited", prompts: prompts) == nil && firstNext == "a"
        && midCycle == ("b", "high") && cycle.nextEffort == "low"
        && Cfg(modelOptions: [.init(id: "only")]).nextModelID == nil
        && ModelCreator.groups(long.map { ModelOption(id: $0) }).map(\.creator.id) == [
          "anthropic", "openai", "google", "other",
        ] && menus.offersModel && menus.offersEffort && next.offersModel && !next.offersEffort
        && sels == ["defM", "low", "approve-for-me", "acceptEdits"] && roMenus == nil
        && SessionHarnessMenus(state: state, actions: acts) == nil)
  }

  @Test func livenessIndicatorsAndHostMove() {
    typealias Sig = SessionLiveness.Signals
    func drv(
      _ sig: Sig = Sig(runnerOnline: false, hostOnline: false, hostID: "h"),
      _ edit: (inout Sig) -> Void = { _ in }
    ) -> SessionLiveness {
      var val = sig
      edit(&val)
      return SessionLiveness.derive(val)
    }
    func chd(_ id: String, _ act: AgentTreeActivity) -> SubagentChild {
      SubagentChild(id: id, sectionID: "child-\(id)", title: id, status: act)
    }
    func hst(_ id: String, _ online: Bool = true) -> HostMoveTarget {
      HostMoveTarget(id: id, name: id, isOnline: online)
    }
    func ntc(_ live: SessionLiveness, _ url: String, _ wrp: String? = nil, _ hrn: String? = nil)
      -> String?
    {
      SessionLivenessNotice(
        liveness: live, sessionID: "s1", serverURL: url, wrapper: wrp, harness: hrn
      ).command
    }
    let ind = ComposerTaskIndicators(subagents: [
      chd("a", .working), chd("b", .needsYou), chd("c", .launching), chd("d", .disconnected),
      chd("e", .failed),
    ])
    let (hosts, online) = (
      [hst("old", false), hst("here"), hst("lab")], [hst("old"), hst("here"), hst("lab")]
    )
    let (swK, resK) = (
      HostMoveKind.switchHost(currentHostID: "old"),
      HostMoveKind.resume(preferredHostID: "lab", workspace: nil)
    )
    let withSbx = online + [.sandbox("modal", name: "Modal")]
    let (sbxTgt, resTgt) = (
      Rules.targets(withSbx, kind: swK, stranded: false),
      Rules.targets(withSbx, kind: resK, stranded: false)
    )
    let (opened, gone) = (
      ErrorSignInActions.display(.opened(code: "ABCD-1234"), previousCode: nil),
      ErrorSignInActions.display(.notPending, previousCode: "ABCD-1234")
    )
    let noHost = Sig(runnerOnline: false, hostOnline: nil, hostID: nil)
    #expect(
      drv(Sig(runnerOnline: true, hostOnline: false, hostID: "h")) == .online
        && drv { $0.hostResumable = true } == .asleep
        && drv { ($0.hostResumable, $0.isTurnActive) = (true, true) } == .starting
        && drv(Sig(runnerOnline: nil, hostOnline: false, hostID: "h"))
          == .hostOffline(isOwner: true)
        && drv { $0.isOwner = false } == .hostOffline(isOwner: false) && drv(noHost) == .stranded
        && drv(noHost) { $0.isSubagent = true } == .asleep
        && ntc(.hostOffline(isOwner: true), "http://127.0.0.1:6767")
          == "omnigent host \\\n  --server http://127.0.0.1:6767"
        && ntc(.stranded, "https://a.b/x y", "codex-native-ui", "codex-native")
          == "omnigent codex \\\n  --resume s1 \\\n  --server 'https://a.b/x y'"
        && ind.subagentSummary
          == "5 sub-agents: 2 active, 1 awaiting input, 1 disconnected, 1 needs attention"
        && ind.subagentAlert == .failed
        && ComposerTaskIndicators(subagents: [chd("a", .needsYou)]).subagentAlert == .needsYou
        && ComposerTaskIndicators(subagents: [chd("a", .working)]).subagentAlert == nil
        && ComposerTaskIndicators().isEmpty
        && ComposerGoal.usage(tokensUsed: 1_200, tokenBudget: 40_000, seconds: 125)
          == "1,200 / 40,000 tokens \u{00B7} 2 min"
        && Rules.targets(online, kind: swK, stranded: false).map(\.id) == ["here", "lab"]
        && Rules.targets(online, kind: swK, stranded: true).map(\.id) == ["old", "here", "lab"]
        && Rules.defaultHost(Rules.targets(hosts, kind: swK, stranded: false), kind: swK) == "here"
        && sbxTgt.map(\.id) == ["__sandbox__:modal", "here", "lab"]
        && Rules.defaultHost(sbxTgt, kind: swK) == "here"
        && resTgt.map(\.id) == ["old", "here", "lab"]
        && Rules.defaultHost(resTgt, kind: resK) == "lab" && opened.0 == "ABCD-1234"
        && opened.1 == nil && gone.0 == nil && gone.1?.hasPrefix("No sign-in is pending") == true
        && [
          (" /work/app/ ", nil as String?, "/work/app" as String?),
          ("~/src", "/Users/me/", "/Users/me/src"), ("~/src", nil, nil), ("src", "/Users/me", nil),
        ].allSatisfy { Rules.resolvedWorkspace($0.0, home: $0.1) == $0.2 })
  }

  @Test func attachmentsAndPastedImages() async throws {
    let bytes = Data([1, 2, 3])
    var (reads, failed) = ([] as [String], 0)
    let previews = AttachmentPreviews {
      reads.append($0)
      return bytes
    }
    async let first = previews.data(for: "f1")
    async let second = previews.data(for: "f1")
    let (dat1, dat2) = try await (first, second)
    _ = try await previews.data(for: "f1")
    previews.invalidate()
    await #expect(throws: CancellationError.self) { try await previews.data(for: "f1") }
    struct Offline: Error {}
    let failing = AttachmentPreviews { _ in
      failed += 1
      throw Offline()
    }
    for _ in 0..<2 { await #expect(throws: Offline.self) { try await failing.data(for: "f1") } }
    let (sig, pixel) = (
      Data([0x89, 0x50, 0x4E, 0x47]),
      try #require(
        Data(
          base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
        ))
    )
    func enc(_ type: UTType) -> Data? {
      guard let src = CGImageSourceCreateWithData(pixel as CFData, nil),
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
      else { return nil }
      let out = NSMutableData()
      guard let dst = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(dst, img, nil)
      return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
    func att(
      _ id: String, _ kind: AttachmentKind = .image, _ ref: String? = nil, _ emb: Bool = false
    ) -> Attachment { Attachment(id: id, kind: kind, title: id, reference: ref, isEmbedded: emb) }
    let png = try #require(enc(.png))
    let kept = try PastedImage.normalized(png, type: .png)
    #expect(
      dat1 == bytes && dat2 == bytes && reads == ["f1"] && failed == 2
        && [
          (att("a", .image, "f1"), "f1" as String?), (att("b", .image, nil, true), nil),
          (att("d", .image, "message-image/msg_a/2", true), "message-image/msg_a/2"),
          (att("c", .file, "f2"), nil),
        ].allSatisfy { $0.0.previewableImage == $0.1 }
        && PastedImage.readingOrder([.tiff, .plainText, .jpeg, .heic, .png]) == [
          .jpeg, .png, .tiff, .heic,
        ] && kept.data == png && kept.type == .png)
    for type in [UTType.tiff, .heic] {
      let conv = try PastedImage.normalized(try #require(enc(type)), type: type)
      #expect(conv.type == .png && conv.data.prefix(4) == sig)
    }
    #expect(throws: PastedImage.ConversionError.self) {
      try PastedImage.normalized(Data("bad".utf8), type: .tiff)
    }
    func prov(_ types: [UTType], fail: Set<UTType>, data: @escaping @Sendable (UTType) -> Data)
      -> NSItemProvider
    {
      let item = NSItemProvider()
      for type in types {
        item.registerDataRepresentation(for: type, visibility: .all) { done in
          done(
            fail.contains(type) ? nil : data(type),
            fail.contains(type) ? CocoaError(.fileReadUnknown) : nil)
          return nil
        }
      }
      return item
    }
    let tiff = try #require(enc(.tiff))
    guard
      case .data(let data, let name, let type) = try await ItemProviderLoader.load(
        prov([.png, .tiff], fail: [.png]) { _ in tiff }, index: 0)
    else {
      Issue.record("expected image data")
      return
    }
    #expect(type == .png && name == "Pasted item 1.png" && data.prefix(4) == sig)
    do {
      _ = try await ItemProviderLoader.load(
        prov([.png, .jpeg], fail: [.png, .jpeg]) { _ in Data() }, index: 2)
      Issue.record("expected failure")
    } catch {
      #expect(
        error.localizedDescription.hasPrefix("Pasted item 3 could not be read as an image")
          && error.localizedDescription.components(separatedBy: ";").count == 3)
    }
  }
}
