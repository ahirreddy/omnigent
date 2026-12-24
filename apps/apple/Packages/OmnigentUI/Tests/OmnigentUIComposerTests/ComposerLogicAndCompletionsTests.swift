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

@Suite("Composer rules, configuration & liveness")
@MainActor struct ComposerRulesAndConfigurationTests {
  private func rules(
    _ state: ComposerViewState, _ draft: String, queue: Bool = true,
    layout: ComposerLayoutStyle = .platformDefault
  ) -> ComposerSendRules {
    ComposerSendRules(state: state, draft: draft, canQueue: queue, layout: layout)
  }
  private func comp(
    _ draft: String, cmds: [SlashCommand] = [], mentions: [String] = []
  ) -> ComposerCompletions {
    ComposerCompletions(draft: draft, commands: cmds, mentions: mentions)
  }

  @Test func sendRulesModesAndConfig() {
    var (start, session, shell, quick) = (
      ComposerViewState(purpose: .start), ComposerViewState(purpose: .session),
      ComposerViewState(purpose: .session), ComposerViewState(purpose: .session)
    )
    start.availability = .unavailable(reason: "Configure this harness on the host.")
    session.availability = .unavailable(reason: "Waiting for the session.")
    shell.shellHint = ComposerShellHint(refusal: nil)
    let refusal = "Shell commands can't include @mentions; remove them or drop the leading `!`."
    var shellRefused = shell
    shellRefused.shellHint = ComposerShellHint(refusal: refusal)
    let refused = rules(shellRefused, "!ls", layout: .card)
    quick.quickAnswer = ComposerQuickAnswer(question: "why?", answer: "because")
    quick.slashCommands = [
      SlashCommand(name: "mcp", description: "MCP"),
      SlashCommand(name: "mcp-builder", description: "Skill", isSkill: true),
    ]
    let hadMCP = !ComposerCompletions.offered(draft: "/mcp", dismissed: nil, state: quick).items
      .isEmpty
    quick.mcpPanel = McpServersPanelState()
    let codexModes = ComposerSamples.codexModes()
    #expect(
      start.isEditable
        && rules(start, "hello", queue: false, layout: .card).blockedReason(for: .send)
          == "Configure this harness on the host."
        && !session.isEditable && shell.shellHint?.text == "Shell command"
        && rules(shell, "!ls", layout: .card).blockedReason(for: .send) == nil
        && shellRefused.shellHint?.text == refusal && refused.blockedReason(for: .send) == refusal
        && refused.blockedReason(for: .queue) == refusal
        && rules(quick, "hi", queue: false, layout: .card).blockedReason(for: .send)
          == "Close the quick answer to send."
        && hadMCP
        && ComposerCompletions.offered(draft: "/mcp", dismissed: nil, state: quick).items.isEmpty
        && McpServersPanelState.isRequested(by: " /mcp ")
        && !McpServersPanelState.isRequested(by: "/mcp all")
        && codexModes.selected?.label == "Auto-approve"
        && codexModes.options.map(\.risk).max() == .fullAccess
        && ApprovalRisk.allCases.allSatisfy { $0.systemImage.contains("shield") })
    var modes = ComposerSamples.claudeModes()
    modes.options.append(
      ApprovalModeOption(
        id: "bypassPermissions", label: "Full access", risk: .fullAccess, isSwitchable: false))
    modes.selectedID = "auto"
    let nextDefault = modes.next?.id
    modes.selectedID = "bypassPermissions"
    let nextBypass = modes.next
    modes.selectedID = nil
    typealias Intent = ComposerSendIntent
    #expect(
      nextDefault == "default" && nextBypass == nil && modes.next == nil && modes.selected == nil
        && [
          (false, true, false, true, Intent.send), (true, true, false, true, .steer),
          (true, false, false, true, .queue), (true, true, true, true, .queue),
          (true, true, false, false, .queue),
        ].allSatisfy {
          Intent.resolve(
            isRunning: $0.0, canSteer: $0.1, hasQueue: $0.2, canQueue: true, prefersSteer: $0.3)
            == $0.4
        } && Intent.steer.alternative(canSteer: true, canQueue: true) == .queue
        && Intent.queue.alternative(canSteer: true, canQueue: true) == .steer
        && Intent.queue.alternative(canSteer: false, canQueue: true) == nil)
  }

  @Test func blockedSendsConfigurationAndNames() {
    var (running, quoting, sending, noQueue) = (
      ComposerSamples.running, ComposerSamples.idle, ComposerSamples.idle,
      ComposerViewState(isRunning: true)
    )
    running.queue = []
    running.attachments = [DraftAttachment(id: "a", title: "trace.json", kind: .file)]
    let ready = rules(running, "see attached")
    running.attachments[0].state = .uploading(progress: nil)
    quoting.quotes = [ComposerQuote(text: "the error above")]
    sending.delivery = .sending
    (noQueue.canQueueWhileRunning, noQueue.prefersSteer) = (false, false)
    let awaiting = rules(noQueue, "draft")
    noQueue.canSteer = true
    let steerOnly = rules(noQueue, "draft")
    var codex = ComposerSamples.codexConfiguration
    let (codexDef, codexTitle, codexInh, codexEff, codexVis, codexCan, codexEffs, codexKept) = (
      codex.defaultModelTitle, codex.modelTitle, codex.isModelInherited, codex.defaultEffortTitle,
      codex.visibleModels.map(\.id),
      codex.canSelect(model: nil) && codex.canSelect(model: "gpt-5.2")
        && !codex.canSelect(model: "o4-mini") && !codex.canSelect(model: "claude-opus"),
      codex.efforts, codex.effortKept(selecting: "gpt-5.2")
    )
    codex.selectedEffort = "minimal"
    let minKept = (
      codex.effortKept(selecting: "gpt-5.2"), codex.effortKept(selecting: "gpt-5.2-codex")
    )
    (codex.selectedModelId, codex.selectedEffort) = ("claude-opus", "max")
    var routed = ComposerConfiguration(
      modelOptions: [ModelOption(id: "fast", supportedReasoningEfforts: ["low", "high"])],
      selectedModelId: "fast", selectedEffort: "high")
    let unrouted = (routed.modelTitle, routed.pickedModelId)
    routed.smartRouting = .enabled
    #expect(
      ready.intent == .steer && ready.blockedReason(for: .steer) == nil
        && rules(running, "see attached").blockedReason(for: .queue)
          == "Waiting for attachments to upload."
        && rules(quoting, "").sendBlockedReason == nil
        && rules(sending, "next").sendBlockedReason == nil
        && rules(sending, "next", queue: false).sendBlockedReason == "Sending"
        && !DeliveryState.uncertain(message: "Unclear").acceptsSend(canQueue: true)
        && awaiting.intent == .send && awaiting.blockedReason(for: .queue) != nil
        && steerOnly.intent == .steer && steerOnly.alternative == nil
        && codexDef == "Default (GPT-5.2 Codex)" && codexTitle == "GPT-5.2 Codex" && codexInh
        && codexEff == "Default (Medium)" && codexVis == ["gpt-5.2-codex", "gpt-5.2"] && codexCan
        && codexEffs == ["low", "medium", "high"] && codexKept == "high"
        && minKept.0 == "minimal" && minKept.1 == nil && codex.validated.selectedModelId == nil
        && codex.validated.selectedEffort == nil
        && codex.harnessChoices.first { $0.id == "agent_pi" }?.unavailableReason != nil
        && unrouted == ("fast", "fast") && routed.modelTitle == "Smart Routing"
        && routed.effortTitle == nil && !routed.isModelInherited
        && ComposerSamples.context.summary()
          == "Codex \u{00B7} Mac Studio \u{00B7} omnigent / auth-refresh"
        && ExecutionContext().summary() == "Execution context")
    var native = ComposerSamples.running
    (native.queue, native.prefersSteer, native.canSteer, native.configuration) = (
      [], true, true, ComposerConfiguration(harness: "codex-native")
    )
    #expect(
      ["", " \t", "\u{00A0}"].allSatisfy { space in
        let (cmd, prose) = (
          rules(native, space + "/goal ship it"), rules(native, space + "see /goal")
        )
        return rules(native, space).sendBlockedReason == "Type a message." && cmd.intent == .send
          && cmd.sendBlockedReason == nil && prose.intent == .steer
          && prose.sendBlockedReason == nil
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
      SlashCommand(name: "compact"), SlashCommand(name: "context"),
      SlashCommand(name: "triage", isSkill: true), SlashCommand(name: "commit", isSkill: true),
    ]
    let many = (0..<12).map { SlashCommand(name: "skill\($0)", isSkill: true) }
    let (full, mid) = (comp("/", cmds: cmds + many), comp("please run /co", cmds: cmds))
    let paths = ["src/", "docs/", "README.md", "src/main.swift"]
    let (root, inside) = (comp("see @", mentions: paths), comp("@src/", mentions: paths))
    let (filtered, cache) = (comp("@src/ma", mentions: paths), ComposerCompletionCache())
    var shared = ComposerViewState(
      slashCommands: [SlashCommand(name: "help"), SlashCommand(name: "context")],
      mentionCandidates: ["Sources/App.swift", "Sources/"])
    shared.slashCommandsNote = "Skills load when the agent starts"
    shared.mentionsNote = "File search failed"
    #expect(
      full.items.count == 16 && full.items.first?.section == "Commands"
        && full.items[2].section == "Skills" && full.items[2].title == "/triage"
        && full.items.count { $0.section != nil } == 2 && mid.items.map(\.title) == ["/commit"]
        && mid.applying(mid.items[0]) == "please run /commit "
        && comp("a /usr/bin", cmds: cmds).items.isEmpty && comp("/co ", cmds: cmds).items.isEmpty
        && comp("/co", cmds: cmds).items.count == 3 && root.mentionFolder?.isEmpty == true
        && root.items.map(\.title) == paths && root.items[0].isFolder
        && root.applying(root.items[0]) == "see @src/" && root.removingToken() == "see "
        && inside.mentionFolder == "src" && inside.items.map(\.title) == ["src/main.swift"]
        && filtered.applying(filtered.items[0]) == "@src/main.swift "
        && comp("@", mentions: (0..<80).map { "file\($0).txt" }).items.count
          == ComposerCompletions.mentionLimit
        && cache.result(draft: "/", commands: [SlashCommand(name: "first")], mentions: []).items
          .map(\.title) == ["/first"]
        && cache.result(draft: "/", commands: [], mentions: []).items.isEmpty
        && cache.result(draft: "@", commands: [], mentions: ["first.swift"]).items.map(\.title)
          == ["first.swift"]
        && cache.result(draft: "@", commands: [], mentions: ["next.swift"]).items.map(\.title)
          == ["next.swift"]
        && ComposerCompletions.offered(draft: "/", dismissed: nil, state: shared).items.count == 2
        && ComposerCompletions.offered(draft: "/", dismissed: "/", state: shared).items.isEmpty
        && ComposerCompletions.offered(draft: "/c", dismissed: "/", state: shared).items
          .map(\.title) == ["/context"]
        && ComposerCompletions.note(draft: "/", state: shared) == shared.slashCommandsNote
        && ComposerCompletions.failedMentionNote(draft: "@zzz", dismissed: nil, state: shared)
          == "File search failed"
        && ComposerCompletions.failedMentionNote(draft: "@zzz", dismissed: "@zzz", state: shared)
          == nil
    )
    var (sent, queued) = (0, 0)
    let actions = ComposerActions(
      send: { sent += 1 }, extras: ComposerExtraActions(queueDraft: { queued += 1 }))
    let idle = ComposerViewState()
    var mentionOnly = idle
    mentionOnly.mentions = ["Sources/App.swift"]
    let tokenCmds = [
      SlashCommand(name: "review"), SlashCommand(name: "compact"),
      SlashCommand(name: "deploy-notes", isSkill: true),
      SlashCommand(name: "lint", prefix: "$", isSkill: true),
    ]
    let mentionPaths = ["src/app.swift", "src/app.swift:3-9", "README.md"]
    #expect(
      !actions.perform(.send, rules: rules(idle, " "))
        && actions.perform(.send, rules: rules(idle, "hi"))
        && actions.perform(.send, rules: rules(mentionOnly, ""))
        && actions.perform(.queue, rules: rules(ComposerViewState(isRunning: true), "next"))
        && sent == 2 && queued == 1
        && ([
          ("/review the store", false, [], [.init(kind: .command, range: 0..<7)]),
          ("/REVIEW now", false, [], [.init(kind: .command, range: 0..<7)]),
          ("/Deploy-notes", false, [], []), ("please /review", false, [], []),
          ("!git status", false, [], []),
          ("$lint src", false, [], [.init(kind: .command, range: 0..<5)]),
          ("!git status", true, [], [.init(kind: .shell, range: 0..<1)]),
          (
            "/review @src/app.swift:3-9, and @README.md.", false, mentionPaths,
            [
              .init(kind: .command, range: 0..<7), .init(kind: .mention, range: 8..<26),
              .init(kind: .mention, range: 32..<42),
            ]
          ), ("x@README.md", false, mentionPaths, []), ("@README.mdx", false, mentionPaths, []),
        ] as [(String, Bool, [String], [ComposerTokens.Token])]).allSatisfy {
          ComposerTokens(
            draft: $0.0,
            source: ComposerTokenSource(commands: tokenCmds, isShell: $0.1, mentions: $0.2)
          ).tokens == $0.3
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
    let binding = draft.binding
    let typedVal = binding.wrappedValue
    binding.wrappedValue = "edited"
    let pasted = String(repeating: "Cafe\u{301} ☕️\r\n👩‍💻\t確認\n", count: 64)
    let storage = NSMutableAttributedString(string: pasted)
    let snapshot = ComposerDraft.editorText(storage.string)
    storage.mutableString.append("more")
    var recall = PromptRecall()
    let prompts = ["first", "second", "third"]
    let recallOK =
      ([
        (true, "draft", nil), (true, "", "third"), (true, "third", "second"),
        (true, "second", "first"), (true, "first", nil), (false, "first", "second"),
        (false, "second", "third"), (false, "third", ""), (false, "", nil), (true, "", "third"),
      ] as [(Bool, String, String?)]).allSatisfy {
        ($0.0
          ? recall.older(draft: $0.1, prompts: prompts)
          : recall.newer(draft: $0.1, prompts: prompts))
          == $0.2
      }
    let efforts = ["low", "medium", "high"]
    var cycle = ComposerConfiguration(
      modelOptions: [
        ModelOption(id: "a", defaultReasoningEffort: "medium", supportedReasoningEfforts: efforts),
        ModelOption(id: "hidden", hidden: true),
        ModelOption(id: "b", supportedReasoningEfforts: efforts, isDefault: true),
      ])
    let firstNext = cycle.nextModelID
    cycle.selectedModelId = "a"
    let midCycle = (cycle.nextModelID, cycle.nextEffort)
    cycle.selectedEffort = "high"
    #expect(
      recallOK
        && [
          ("claude-opus-4", nil as String?, "anthropic"),
          ("us.anthropic.claude-sonnet", nil, "anthropic"),
          ("databricks-kimi-k2", nil, "moonshotai"), ("openrouter/meta-llama/llama-3", nil, "meta"),
          ("o3-mini", nil, "openai"), ("house-model", "Gemini 2.5", "google"),
        ].allSatisfy { ModelCreator.of(id: $0.0, model: nil, displayName: $0.1).id == $0.2 })
    let long =
      ["house-a", "gpt-5", "claude-opus-4", "gemini-2", "claude-haiku"]
      + (1...6).map { "gpt-4.\($0)" }
    var selections: [String] = []
    var actions = ComposerActions(
      send: {}, selectModel: { selections.append($0 ?? "default model") },
      selectEffort: { selections.append($0 ?? "default effort") })
    actions.extras.selectApprovalMode = { selections.append($0.id) }
    var state = ComposerViewState(
      configuration: ComposerConfiguration(
        modelOptions: [ModelOption(id: "model", supportedReasoningEfforts: ["low", "high"])],
        selectedModelId: "model", selectedEffort: "high"),
      approvalModes: ComposerSamples.codexModes())
    let menus = try #require(SessionHarnessMenus(state: state, actions: actions))
    menus.configuration?.actions.selectModel?(nil)
    menus.configuration?.actions.selectEffort?("low")
    menus.approval?.choose("approve-for-me")
    state.approvalModes = ComposerSamples.claudeModes()
    state.configuration?.smartRouting = .enabled
    let next = try #require(SessionHarnessMenus(state: state, actions: actions))
    next.approval?.choose("acceptEdits")
    state.isReadOnly = true
    let roMenus = SessionHarnessMenus(state: state, actions: actions)
    (state.isReadOnly, state.availability) = (false, .unavailable(reason: "Disconnected"))
    #expect(
      changes.withLock { $0 } == 0 && typedVal == "typed" && model.text == "edited"
        && !ComposerDraftText.hasText("") && !ComposerDraftText.hasText(" \n\t")
        && ComposerDraftText.hasText(" a ") && snapshot.isContiguousUTF8
        && snapshot.utf8.elementsEqual(pasted.utf8) && recall.isBrowsing("third")
        && !recall.isBrowsing("third, edited")
        && recall.newer(draft: "third, edited", prompts: prompts) == nil
        && recall.older(draft: "third, edited", prompts: prompts) == nil
        && firstNext == "a" && midCycle == ("b", "high") && cycle.nextEffort == "low"
        && ComposerConfiguration(modelOptions: [ModelOption(id: "only")]).nextModelID == nil
        && ModelCreator.groups(long.map { ModelOption(id: $0) }).map(\.creator.id) == [
          "anthropic", "openai", "google", "other",
        ] && menus.offersModel && menus.offersEffort && next.offersModel && !next.offersEffort
        && selections == ["default model", "low", "approve-for-me", "acceptEdits"]
        && roMenus == nil && SessionHarnessMenus(state: state, actions: actions) == nil)
  }

  @Test func livenessIndicatorsAndHostMove() {
    func derive(
      runner: Bool?, host: Bool?, hostID: String? = "host_1",
      _ edit: (inout SessionLiveness.Signals) -> Void = { _ in }
    ) -> SessionLiveness {
      var signals = SessionLiveness.Signals(runnerOnline: runner, hostOnline: host, hostID: hostID)
      edit(&signals)
      return SessionLiveness.derive(signals)
    }
    func child(_ id: String, _ status: AgentTreeActivity) -> SubagentChild {
      SubagentChild(id: id, sectionID: "child-\(id)", title: id, status: status)
    }
    let indicators = ComposerTaskIndicators(
      subagents: [
        child("a", .working), child("b", .needsYou), child("c", .launching),
        child("d", .disconnected), child("e", .failed),
      ])
    let hosts = [
      HostMoveTarget(id: "old", name: "Old Mac", isOnline: false),
      HostMoveTarget(id: "here", name: "This Mac", isOnline: true),
      HostMoveTarget(id: "lab", name: "Lab", isOnline: true),
    ]
    let online = hosts.map { HostMoveTarget(id: $0.id, name: $0.name, isOnline: true) }
    let switchKind = HostMoveKind.switchHost(currentHostID: "old")
    let withSandbox = online + [HostMoveTarget.sandbox("modal", name: "Modal Sandbox")]
    let sandboxTargets = HostMoveRules.targets(withSandbox, kind: switchKind, stranded: false)
    let resumeKind = HostMoveKind.resume(preferredHostID: "lab", workspace: nil)
    let resumeTargets = HostMoveRules.targets(withSandbox, kind: resumeKind, stranded: false)
    let opened = ErrorSignInActions.display(.opened(code: "ABCD-1234"), previousCode: nil)
    let gone = ErrorSignInActions.display(.notPending, previousCode: "ABCD-1234")
    #expect(
      derive(runner: true, host: false) == .online
        && derive(runner: false, host: false) { $0.hostResumable = true } == .asleep
        && derive(runner: false, host: false) {
          ($0.hostResumable, $0.isTurnActive) = (true, true)
        } == .starting
        && derive(runner: nil, host: false) == .hostOffline(isOwner: true)
        && derive(runner: false, host: false) { $0.isOwner = false } == .hostOffline(isOwner: false)
        && derive(runner: false, host: nil, hostID: nil) == .stranded
        && derive(runner: false, host: nil, hostID: nil) { $0.isSubagent = true } == .asleep
        && SessionLivenessNotice(
          liveness: .hostOffline(isOwner: true), sessionID: "s1",
          serverURL: "http://127.0.0.1:6767", wrapper: nil, harness: nil
        ).command == "omnigent host \\\n  --server http://127.0.0.1:6767"
        && SessionLivenessNotice(
          liveness: .stranded, sessionID: "s1", serverURL: "https://a.b/x y",
          wrapper: "codex-native-ui", harness: "codex-native"
        ).command == "omnigent codex \\\n  --resume s1 \\\n  --server 'https://a.b/x y'"
        && indicators.subagentSummary
          == "5 sub-agents: 2 active, 1 awaiting input, 1 disconnected, 1 needs attention"
        && indicators.subagentAlert == .failed
        && ComposerTaskIndicators(subagents: [child("a", .needsYou)]).subagentAlert == .needsYou
        && ComposerTaskIndicators(subagents: [child("a", .working)]).subagentAlert == nil
        && ComposerTaskIndicators().isEmpty
        && ComposerGoal.usage(tokensUsed: 1_200, tokenBudget: 40_000, seconds: 125)
          == "1,200 / 40,000 tokens \u{00B7} 2 min"
        && HostMoveRules.targets(online, kind: switchKind, stranded: false).map(\.id)
          == ["here", "lab"]
        && HostMoveRules.targets(online, kind: switchKind, stranded: true).map(\.id)
          == ["old", "here", "lab"]
        && HostMoveRules.defaultHost(
          HostMoveRules.targets(hosts, kind: switchKind, stranded: false), kind: switchKind)
          == "here"
        && sandboxTargets.map(\.id) == ["__sandbox__:modal", "here", "lab"]
        && HostMoveRules.defaultHost(sandboxTargets, kind: switchKind) == "here"
        && resumeTargets.map(\.id) == ["old", "here", "lab"]
        && HostMoveRules.defaultHost(resumeTargets, kind: resumeKind) == "lab"
        && opened.0 == "ABCD-1234" && opened.1 == nil && gone.0 == nil
        && gone.1?.hasPrefix("No sign-in is pending") == true
        && [
          (" /work/app/ ", nil as String?, "/work/app" as String?),
          ("~/src", "/Users/me/", "/Users/me/src"), ("~/src", nil, nil), ("src", "/Users/me", nil),
        ].allSatisfy { HostMoveRules.resolvedWorkspace($0.0, home: $0.1) == $0.2 })
  }

  @Test func attachmentsAndPastedImages() async throws {
    let bytes = Data([1, 2, 3])
    var reads: [String] = []
    let previews = AttachmentPreviews { ref in
      reads.append(ref)
      return bytes
    }
    async let first = previews.data(for: "file_1")
    async let second = previews.data(for: "file_1")
    let (firstData, secondData) = try await (first, second)
    _ = try await previews.data(for: "file_1")
    #expect(firstData == bytes && secondData == bytes && reads == ["file_1"])
    previews.invalidate()
    await #expect(throws: CancellationError.self) { try await previews.data(for: "file_1") }
    struct Offline: Error {}
    var failedCount = 0
    let failing = AttachmentPreviews { _ in
      failedCount += 1
      throw Offline()
    }
    for _ in 0..<2 { await #expect(throws: Offline.self) { try await failing.data(for: "file_1") } }
    #expect(failedCount == 2)
    for (att, want) in [
      (Attachment(id: "a", kind: .image, title: "a.png", reference: "file_1"), "file_1" as String?),
      (Attachment(id: "b", kind: .image, title: "b.png", isEmbedded: true), nil),
      (
        Attachment(
          id: "d", kind: .image, title: "d.png", reference: "message-image/msg_a/2",
          isEmbedded: true), "message-image/msg_a/2"
      ), (Attachment(id: "c", kind: .file, title: "c.pdf", reference: "file_2"), nil),
    ] { #expect(att.previewableImage == want) }
    let pngSig = Data([0x89, 0x50, 0x4E, 0x47])
    let pixel = try #require(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
      ))
    func encode(_ type: UTType) -> Data? {
      guard let src = CGImageSourceCreateWithData(pixel as CFData, nil),
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
      else { return nil }
      let out = NSMutableData()
      guard let dst = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(dst, img, nil)
      return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
    let png = try #require(encode(.png))
    let kept = try PastedImage.normalized(png, type: .png)
    #expect(
      PastedImage.readingOrder([.tiff, .plainText, .jpeg, .heic, .png]) == [
        .jpeg, .png, .tiff, .heic,
      ] && kept.data == png && kept.type == .png)
    for type in [UTType.tiff, .heic] {
      let encoded = try #require(encode(type))
      let converted = try PastedImage.normalized(encoded, type: type)
      #expect(converted.type == .png && converted.data.prefix(4) == pngSig)
    }
    #expect(throws: PastedImage.ConversionError.self) {
      try PastedImage.normalized(Data("not an image".utf8), type: .tiff)
    }
    func provider(
      _ types: [UTType], failing: Set<UTType>, data: @escaping @Sendable (UTType) -> Data
    ) -> NSItemProvider {
      let item = NSItemProvider()
      for type in types {
        item.registerDataRepresentation(for: type, visibility: .all) { done in
          if failing.contains(type) {
            done(nil, CocoaError(.fileReadUnknown))
          } else {
            done(data(type), nil)
          }
          return nil
        }
      }
      return item
    }
    let tiff = try #require(encode(.tiff))
    let loaded = try await ItemProviderLoader.load(
      provider([.png, .tiff], failing: [.png]) { _ in tiff }, index: 0)
    guard case .data(let data, let name, let type) = loaded else {
      Issue.record("expected image data")
      return
    }
    #expect(type == .png && name == "Pasted item 1.png" && data.prefix(4) == pngSig)
    do {
      _ = try await ItemProviderLoader.load(
        provider([.png, .jpeg], failing: [.png, .jpeg]) { _ in Data() }, index: 2)
      Issue.record("expected failure")
    } catch {
      #expect(
        error.localizedDescription.hasPrefix("Pasted item 3 could not be read as an image")
          && error.localizedDescription.components(separatedBy: ";").count == 3)
    }
  }
}
