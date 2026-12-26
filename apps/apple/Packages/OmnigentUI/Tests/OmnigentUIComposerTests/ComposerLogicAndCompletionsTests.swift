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
@Suite("Composer rules, configuration & liveness") @MainActor
struct ComposerRulesAndConfigurationTests {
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
  @Test func sendRulesModesConfigAndNames() {
    let refusal = "Shell commands can't include @mentions; remove them or drop the leading `!`."
    var (start, sess, readOnly, shell, quick) = (
      CState(purpose: .start), CState(purpose: .session), CState(purpose: .session),
      CState(purpose: .session), CState(purpose: .session)
    )
    start.availability = .unavailable(reason: "Configure this harness on the host.")
    sess.availability = .unavailable(reason: "x")
    readOnly.isReadOnly = true
    shell.shellHint = ComposerShellHint(refusal: refusal)
    quick.quickAnswer = ComposerQuickAnswer(question: "w", answer: "b")
    quick.slashCommands = [cmd("mcp")]
    let hadMCP = !Comps.offered(draft: "/mcp", dismissed: nil, state: quick).items.isEmpty
    quick.mcpPanel = McpServersPanelState()
    var modes = Samp.claudeModes()
    modes.options.append(
      .init(id: "bypassPermissions", label: "Full access", risk: .fullAccess, isSwitchable: false))
    modes.selectedID = "auto"
    let nextDef = modes.next?.id
    modes.selectedID = "bypassPermissions"
    var (run, quote, send, cfg) = (Samp.running, Samp.idle, Samp.idle, Samp.codexConfiguration)
    (run.queue, run.attachments) = ([], [.init(id: "a", title: "a", kind: .file)])
    let ready = rul(run, "see")
    (run.attachments[0].state, quote.quotes, send.delivery) = (
      .uploading(progress: nil), [.init(text: "q")], .sending
    )
    let cfgOK =
      cfg.defaultModelTitle == "Default (GPT-5.2 Codex)" && cfg.isModelInherited
      && cfg.visibleModels.map(\.id) == ["gpt-5.2-codex", "gpt-5.2"]
      && !cfg.canSelect(model: "o4-mini") && cfg.effortKept(selecting: "gpt-5.2") == "high"
    (cfg.selectedModelId, cfg.selectedEffort) = ("claude-opus", "max")
    var routed = Cfg(
      modelOptions: [.init(id: "fast", supportedReasoningEfforts: ["low", "high"])],
      selectedModelId: "fast", selectedEffort: "high")
    routed.smartRouting = .enabled
    func blk(_ state: CState, _ txt: String, _ que: Bool = true) -> String? {
      rul(state, txt, que: que, lay: .card).blockedReason(for: .send)
    }
    chk(
      start.isEditable, blk(start, "hi", false) == "Configure this harness on the host.",
      sess.isEditable, blk(sess, "hi", false) == "x", !readOnly.isEditable,
      blk(shell, "!ls") == refusal,
      blk(quick, "hi", false) == "Close the quick answer to send.", hadMCP,
      Comps.offered(draft: "/mcp", dismissed: nil, state: quick).items.isEmpty,
      McpServersPanelState.isRequested(by: " /mcp "),
      !McpServersPanelState.isRequested(by: "/mcp all"), nextDef == "default", modes.next == nil,
      Intent.resolve(
        isRunning: true, canSteer: true, hasQueue: false, canQueue: true, prefersSteer: true)
        == .steer,
      Intent.resolve(
        isRunning: true, canSteer: true, hasQueue: true, canQueue: true, prefersSteer: true)
        == .queue, Intent.steer.alternative(canSteer: true, canQueue: true) == .queue,
      ready.intent == .steer,
      rul(run, "see").blockedReason(for: .queue) == "Waiting for attachments to upload.",
      rul(quote, "").sendBlockedReason == nil, rul(send, "n").sendBlockedReason == nil,
      rul(send, "n", que: false).sendBlockedReason == "Sending",
      !DeliveryState.uncertain(message: "x").acceptsSend(canQueue: true), cfgOK,
      routed.modelTitle == "Smart Routing",
      routed.effortTitle == nil,
      Samp.context.summary() == "Codex · Mac Studio · omnigent / auth-refresh",
      ExecutionContext.serverDisplayName(
        name: nil, baseURL: "http://127.0.0.1:6767", loopbackName: "This Mac") == "This Mac",
      ExecutionContext.serverDisplayName(
        name: nil, baseURL: "https://omni.example.com:8443/x", loopbackName: nil)
        == "omni.example.com:8443")
  }
  @Test func completionsCachePerformAndTokens() {
    let cmds = [
      cmd("compact"), cmd("context"), cmd("triage", skill: true), cmd("commit", skill: true),
    ]
    let full = comp("/", cmds + (0..<12).map { cmd("skill\($0)", skill: true) })
    let mid = comp("please run /co", cmds)
    let paths = ["src/", "docs/", "README.md", "src/main.swift"]
    let (root, inside, cache) = (
      comp("see @", [], paths), comp("@src/", [], paths), ComposerCompletionCache()
    )
    var shared = CState(
      slashCommands: [cmd("help"), cmd("context")],
      mentionCandidates: ["Sources/App.swift", "Sources/"])
    var (mntOnly, sent, queued) = (CState(), 0, 0)
    (shared.slashCommandsNote, shared.mentionsNote, mntOnly.mentions) = (
      "Skills load", "File search failed", ["Sources/App.swift"]
    )
    let acts = ComposerActions(send: { sent += 1 }, extras: .init(queueDraft: { queued += 1 }))
    let tokCmds = [cmd("review"), cmd("lint", "$", skill: true)]
    let mPaths = ["src/app.swift:3-9", "README.md"]
    func hit(_ txt: String, _ cmds: [SlashCommand] = [], _ mnt: [String] = []) -> [String] {
      cache.result(draft: txt, commands: cmds, mentions: mnt).items.map(\.title)
    }
    func tok(_ kind: Tok.Kind, _ rng: Range<Int>) -> Tok.Token { Tok.Token(kind: kind, range: rng) }
    chk(
      full.items.count == 16 && full.items.first?.section == "Commands"
        && full.items[2].section == "Skills",
      mid.items.map(\.title) == ["/commit"] && mid.applying(mid.items[0]) == "please run /commit ",
      comp("a /usr/bin", cmds).items.isEmpty, root.items.map(\.title) == paths,
      root.applying(root.items[0]) == "see @src/", root.removingToken() == "see ",
      inside.mentionFolder == "src", inside.items.map(\.title) == ["src/main.swift"],
      comp("@", [], (0..<80).map { "f\($0).txt" }).items.count == Comps.mentionLimit,
      hit("/", [cmd("first")]) == ["/first"], hit("@", [], ["a.swift"]) == ["a.swift"],
      Comps.offered(draft: "/", dismissed: "/", state: shared).items.isEmpty,
      Comps.note(draft: "/", state: shared) == "Skills load",
      Comps.failedMentionNote(draft: "@zzz", dismissed: nil, state: shared) == "File search failed",
      !acts.perform(.send, rules: rul(CState(), " ")),
      acts.perform(.send, rules: rul(CState(), "hi")),
      acts.perform(.send, rules: rul(mntOnly, "")),
      acts.perform(.queue, rules: rul(CState(isRunning: true), "n")), sent == 2, queued == 1,
      ([
        ("/REVIEW x", false, [], [tok(.command, 0..<7)]),
        ("$lint src", false, [], [tok(.command, 0..<5)]),
        ("!git status", true, [], [tok(.shell, 0..<1)]),
        (
          "/review @src/app.swift:3-9, and @README.md.", false, mPaths,
          [tok(.command, 0..<7), tok(.mention, 8..<26), tok(.mention, 32..<42)]
        ), ("x@README.md", false, mPaths, []),
      ] as [(String, Bool, [String], [Tok.Token])]).allSatisfy {
        Tok(draft: $0.0, source: .init(commands: tokCmds, isShell: $0.1, mentions: $0.2)).tokens
          == $0.3
      })
  }
  @Observable fileprivate final class DraftModel { var text = "" }
  @Test func draftRecallCreatorsHarnessMenusAndLiveness() throws {
    let model = DraftModel()
    let changes = Mutex(0)
    let draft = withObservationTracking {
      ComposerDraft(get: { model.text }, set: { model.text = $0 })
    } onChange: {
      changes.withLock { $0 += 1 }
    }
    model.text = "typed"
    let (binding, pasted) = (draft.binding, rep("Cafe\u{301} ☕️\r\n👩‍💻\t確認\n", 16))
    let typedVal = binding.wrappedValue
    binding.wrappedValue = "edited"
    let storage = NSMutableAttributedString(string: pasted)
    let snap = ComposerDraft.editorText(storage.string)
    storage.mutableString.append("more")
    var recall = PromptRecall()
    let prompts = ["first", "second"]
    let recallOK =
      recall.older(draft: "d", prompts: prompts) == nil
      && recall.older(draft: "", prompts: prompts) == "second"
      && recall.older(draft: "second", prompts: prompts) == "first"
      && recall.newer(draft: "first", prompts: prompts) == "second"
      && recall.newer(draft: "second", prompts: prompts) == ""
    let effs = ["low", "medium", "high"]
    var cycle = Cfg(modelOptions: [
      .init(id: "a", defaultReasoningEffort: "medium", supportedReasoningEfforts: effs),
      .init(id: "h", hidden: true),
      .init(id: "b", supportedReasoningEfforts: effs, isDefault: true),
    ])
    cycle.selectedModelId = "a"
    let midCycle = (cycle.nextModelID, cycle.nextEffort)
    var sels: [String] = []
    var acts = ComposerActions(
      send: {}, selectModel: { sels.append($0 ?? "defM") },
      selectEffort: { sels.append($0 ?? "defE") })
    acts.extras.selectApprovalMode = { sels.append($0.id) }
    var state = CState(
      configuration: Cfg(
        modelOptions: [.init(id: "m", supportedReasoningEfforts: ["low", "high"])],
        selectedModelId: "m", selectedEffort: "high"), approvalModes: Samp.codexModes())
    let menus = try req(SessionHarnessMenus(state: state, actions: acts))
    menus.configuration?.actions.selectModel?(nil)
    menus.configuration?.actions.selectEffort?("low")
    menus.approval?.choose("approve-for-me")
    state.isReadOnly = true
    typealias Sig = SessionLiveness.Signals
    func drv(_ sig: Sig, _ edit: (inout Sig) -> Void = { _ in }) -> SessionLiveness {
      var val = sig
      edit(&val)
      return SessionLiveness.derive(val)
    }
    let offSig = Sig(runnerOnline: false, hostOnline: false, hostID: "h")
    let noHost = Sig(runnerOnline: false, hostOnline: nil, hostID: nil)
    let ind = ComposerTaskIndicators(subagents: [
      .init(id: "a", sectionID: "c-a", title: "a", status: .working),
      .init(id: "b", sectionID: "c-b", title: "b", status: .failed),
    ])
    let online = [
      HostMoveTarget(id: "old", name: "old", isOnline: true),
      .init(id: "here", name: "here", isOnline: true),
      .sandbox("modal", name: "Modal"),
    ]
    let swK = HostMoveKind.switchHost(currentHostID: "old")
    let resK = HostMoveKind.resume(preferredHostID: "here", workspace: nil)
    chk(
      changes.withLock { $0 } == 0, typedVal == "typed", model.text == "edited",
      snap.isContiguousUTF8, snap.utf8.elementsEqual(pasted.utf8), recallOK,
      midCycle == ("b", "high"),
      ModelCreator.of(id: "claude-opus-4", model: nil, displayName: nil).id == "anthropic",
      ModelCreator.of(id: "house-model", model: nil, displayName: "Gemini 2.5").id == "google",
      sels == ["defM", "low", "approve-for-me"],
      SessionHarnessMenus(state: state, actions: acts) == nil,
      drv(Sig(runnerOnline: true, hostOnline: false, hostID: "h")) == .online,
      drv(offSig) { $0.hostResumable = true } == .asleep,
      drv(offSig) { ($0.hostResumable, $0.isTurnActive) = (true, true) } == .starting,
      drv(offSig) { $0.isOwner = false } == .hostOffline(isOwner: false), drv(noHost) == .stranded,
      drv(noHost) { $0.isSubagent = true } == .asleep,
      SessionLivenessNotice(
        liveness: .stranded, sessionID: "s1", serverURL: "https://a.b/x y",
        wrapper: "codex-native-ui", harness: "codex-native"
      ).command == "omnigent codex \\\n  --resume s1 \\\n  --server 'https://a.b/x y'",
      ind.subagentAlert == .failed,
      ComposerGoal.usage(tokensUsed: 1_200, tokenBudget: 40_000, seconds: 125)
        == "1,200 / 40,000 tokens · 2 min",
      Rules.targets(online, kind: swK, stranded: false).map(\.id) == ["__sandbox__:modal", "here"],
      Rules.defaultHost(Rules.targets(online, kind: swK, stranded: false), kind: swK) == "here",
      Rules.defaultHost(Rules.targets(online, kind: resK, stranded: false), kind: resK) == "here",
      Rules.resolvedWorkspace("~/src", home: "/Users/me/") == "/Users/me/src",
      Rules.resolvedWorkspace("src", home: "/Users/me") == nil,
      ErrorSignInActions.display(.opened(code: "ABCD-1234"), previousCode: nil).0 == "ABCD-1234",
      ErrorSignInActions.display(.notPending, previousCode: "ABCD-1234").0 == nil)
  }
  @Test func attachmentsAndPastedImages() async throws {
    let bytes = Data([1, 2, 3])
    var (reads, failed) = ([] as [String], 0)
    let previews = AttachmentPreviews { id in also({ reads.append(id) }, bytes) }
    async let first = previews.data(for: "f1")
    async let second = previews.data(for: "f1")
    let (dat1, dat2) = try await (first, second)
    previews.invalidate()
    await #expect(throws: CancellationError.self) { try await previews.data(for: "f1") }
    struct Offline: Error {}
    let failing = AttachmentPreviews { _ in
      failed += 1
      throw Offline()
    }
    for _ in 0..<2 { await #expect(throws: Offline.self) { try await failing.data(for: "f1") } }
    let sig = Data([0x89, 0x50, 0x4E, 0x47])
    let pixel = try req(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
      ))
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
    let png = try req(enc(.png))
    let kept = try PastedImage.normalized(png, type: .png)
    let conv = try PastedImage.normalized(req(enc(.tiff)), type: .tiff)
    #expect(throws: PastedImage.ConversionError.self) {
      try PastedImage.normalized(Data("bad".utf8), type: .tiff)
    }
    let tiff = try req(enc(.tiff))
    let item = NSItemProvider()
    for (type, fail): (UTType, Bool) in [(.png, true), (.tiff, false)] {
      item.registerDataRepresentation(for: type, visibility: .all) { done in
        done(fail ? nil : tiff, fail ? CocoaError(.fileReadUnknown) : nil)
        return nil
      }
    }
    guard
      case .data(let data, let name, let type) = try await ItemProviderLoader.load(item, index: 0)
    else {
      Issue.record("expected image data")
      return
    }
    chk(
      dat1 == bytes, dat2 == bytes, reads == ["f1"], failed == 2,
      Attachment(id: "a", kind: .image, title: "a", reference: "f1").previewableImage == "f1",
      Attachment(id: "c", kind: .file, title: "c", reference: "f2").previewableImage == nil,
      PastedImage.readingOrder([.tiff, .plainText, .jpeg, .heic, .png]) == [
        .jpeg, .png, .tiff, .heic,
      ], kept.data == png, conv.type == .png, conv.data.prefix(4) == sig, type == .png,
      name == "Pasted item 1.png", data.prefix(4) == sig)
  }
}
