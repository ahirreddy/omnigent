import enum OmnigentCoreFFI.ApprovalRisk
import enum OmnigentCoreFFI.AttachmentKind
import enum OmnigentCoreFFI.HarnessReadiness
import struct OmnigentCoreFFI.ApprovalModeOption
import struct OmnigentCoreFFI.ReplyQuote
import struct OmnigentCoreFFI.SlashCommand
import Foundation
import Observation
import OmnigentPlatform
import Synchronization
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

@Suite("Composer: approval modes, agent-first configuration, context and send intent")
struct ComposerRulesTests {
  @Test func aNewSessionThatCannotStartStaysEditableButCannotSend() {
    var start = ComposerViewState(purpose: .start)
    start.availability = .unavailable(reason: "Configure this harness on the host.")
    #expect(start.isEditable)
    let rules = ComposerSendRules(state: start, draft: "hello", canQueue: false, layout: .card)
    #expect(rules.blockedReason(for: .send) == "Configure this harness on the host.")

    var session = ComposerViewState(purpose: .session)
    session.availability = .unavailable(reason: "Waiting for the session.")
    #expect(!session.isEditable)
  }

  @Test func aRefusedShellCommandHoldsSendingAndItsHintSaysWhy() {
    var state = ComposerViewState(purpose: .session)
    state.shellHint = ComposerShellHint()
    #expect(state.shellHint?.text == "Shell command")
    let shell = ComposerSendRules(state: state, draft: "!ls", canQueue: true, layout: .card)
    #expect(shell.blockedReason(for: .send) == nil)
    let reason = "Shell commands can't include @mentions; remove them or drop the leading `!`."
    state.shellHint = ComposerShellHint(refusal: reason)
    #expect(state.shellHint?.text == reason)
    let refused = ComposerSendRules(state: state, draft: "!ls", canQueue: true, layout: .card)
    #expect(refused.blockedReason(for: .send) == reason)
    #expect(refused.blockedReason(for: .queue) == reason)
  }

  @Test func aQuickAnswerHoldsSendingAndTheMcpPanelTakesTheCompletions() {
    var state = ComposerViewState(purpose: .session)
    state.quickAnswer = ComposerQuickAnswer(question: "why?", answer: "because")
    let rules = ComposerSendRules(state: state, draft: "hello", canQueue: false, layout: .card)
    #expect(rules.blockedReason(for: .send) == "Close the quick answer to send.")

    state.slashCommands = [
      SlashCommand(name: "mcp", prefix: "/", description: "MCP", isSkill: false),
      SlashCommand(name: "mcp-builder", prefix: "/", description: "Skill", isSkill: true),
    ]
    let offered = { ComposerCompletions.offered(draft: "/mcp", dismissed: nil, state: state) }
    #expect(!offered().items.isEmpty)
    state.mcpPanel = McpServersPanelState()
    #expect(offered().items.isEmpty)
    #expect(McpServersPanelState.isRequested(by: " /mcp "))
    #expect(!McpServersPanelState.isRequested(by: "/mcp all"))
  }

  @Test("Modes read as states with shield symbols; Shift-Tab skips launch-only modes")
  func modesAndCycling() {
    let codex = ComposerSamples.codexModes()
    #expect(codex.selected?.label == "Auto-approve")
    #expect(codex.options.map(\.risk).max() == .fullAccess)
    for risk in ApprovalRisk.allCases {
      #expect(risk.systemImage.contains("shield"))
    }

    var modes = ComposerSamples.claudeModes()
    modes.options.append(
      ApprovalModeOption(
        id: "bypassPermissions", label: "Full access", risk: .fullAccess, isSwitchable: false))
    modes.selectedID = "auto"
    #expect(modes.next?.id == "default")
    modes.selectedID = "bypassPermissions"
    #expect(modes.next == nil)
    modes.selectedID = nil
    #expect(modes.next == nil && modes.selected == nil)
  }

  @Test("Defaults resolve their labels; only the selected agent's models and efforts are offered")
  func configurationLabelsAndValidity() {
    var codex = ComposerSamples.codexConfiguration
    #expect(codex.defaultModelTitle == "Default (GPT-5.2 Codex)")
    #expect(codex.modelTitle == "GPT-5.2 Codex" && codex.isModelInherited)
    #expect(codex.defaultEffortTitle == "Default (Medium)")
    #expect(codex.visibleModels.map(\.id) == ["gpt-5.2-codex", "gpt-5.2"])
    #expect(codex.canSelect(model: nil) && codex.canSelect(model: "gpt-5.2"))
    #expect(!codex.canSelect(model: "o4-mini") && !codex.canSelect(model: "claude-opus"))
    #expect(codex.efforts == ["low", "medium", "high"])
    #expect(codex.effortKept(selecting: "gpt-5.2") == "high")
    codex.selectedEffort = "minimal"
    #expect(codex.effortKept(selecting: "gpt-5.2") == "minimal")
    #expect(codex.effortKept(selecting: "gpt-5.2-codex") == nil)

    codex.selectedModelId = "claude-opus"
    codex.selectedEffort = "max"
    let validated = codex.validated
    #expect(validated.selectedModelId == nil && validated.selectedEffort == nil)
    #expect(codex.harnessChoices.first { $0.id == "agent_pi" }?.unavailableReason != nil)
  }

  @Test("Context summary and server display names hide loopback addresses on Mac")
  func contextAndServerNames() {
    #expect(ComposerSamples.context.summary() == "Codex \u{00B7} Mac Studio \u{00B7} omnigent / auth-refresh")
    #expect(ExecutionContext().summary() == "Execution context")
    #expect(
      ExecutionContext.serverDisplayName(name: "Team", baseURL: "http://127.0.0.1:6767")
        == "Team")
    #expect(
      ExecutionContext.serverDisplayName(
        name: nil, baseURL: "http://127.0.0.1:6767", loopbackName: "This Mac") == "This Mac")
    #expect(
      ExecutionContext.serverDisplayName(
        name: nil, baseURL: "http://127.0.0.1:6767", loopbackName: nil) == "127.0.0.1:6767")
    #expect(
      ExecutionContext.serverDisplayName(
        name: nil, baseURL: "https://omni.example.com:8443/x", loopbackName: "This Mac")
        == "omni.example.com:8443")
  }

  @Test("Send intent resolves steer vs queue vs send and respects always-steer and queue order")
  func intents() {
    typealias Intent = ComposerSendIntent
    #expect(
      Intent.resolve(isRunning: false, canSteer: true, hasQueue: false, canQueue: true) == .send)
    #expect(
      Intent.resolve(isRunning: true, canSteer: true, hasQueue: false, canQueue: true) == .steer)
    #expect(
      Intent.resolve(isRunning: true, canSteer: false, hasQueue: false, canQueue: true) == .queue)
    #expect(
      Intent.resolve(isRunning: true, canSteer: true, hasQueue: true, canQueue: true) == .queue)
    #expect(
      Intent.resolve(
        isRunning: true, canSteer: true, hasQueue: false, canQueue: true, prefersSteer: false)
        == .queue)
    #expect(Intent.steer.alternative(canSteer: true, canQueue: true) == .queue)
    #expect(Intent.queue.alternative(canSteer: true, canQueue: true) == .steer)
    #expect(Intent.queue.alternative(canSteer: false, canQueue: true) == nil)
  }

  @Test("Blocked reasons cover uploading attachments, blank drafts, quotes and in-flight sends")
  func blockedAndSendingRules() {
    var state = ComposerSamples.running
    state.queue = []
    state.attachments = [DraftAttachment(id: "a", title: "trace.json", kind: .file)]
    let ready = ComposerSendRules(state: state, draft: "see attached", canQueue: true)
    #expect(ready.intent == .steer && ready.blockedReason(for: .steer) == nil)
    state.attachments[0].state = .uploading(progress: nil)
    #expect(
      ComposerSendRules(state: state, draft: "see attached", canQueue: true)
        .blockedReason(for: .queue) == "Waiting for attachments to upload.")

    var quoting = ComposerSamples.idle
    quoting.quotes = [ComposerQuote(text: "the error above")]
    #expect(ComposerSendRules(state: quoting, draft: "", canQueue: true).sendBlockedReason == nil)

    var sending = ComposerSamples.idle
    sending.delivery = .sending
    #expect(ComposerSendRules(state: sending, draft: "next", canQueue: true).sendBlockedReason == nil)
    #expect(
      ComposerSendRules(state: sending, draft: "next", canQueue: false).sendBlockedReason
        == "Sending")
    #expect(!DeliveryState.uncertain(message: "Unclear").acceptsSend(canQueue: true))
  }

  @Test("Native slash commands and busy harnesses without queue support resolve directly to send")
  func nativeCommandAndQueueLimits() {
    var state = ComposerSamples.running
    state.queue = []
    state.prefersSteer = true
    state.canSteer = true
    state.configuration = ComposerConfiguration(harness: "codex-native")
    for space in ["", " \t", "\u{00A0}"] {
      #expect(
        ComposerSendRules(state: state, draft: space, canQueue: true).sendBlockedReason
          == "Type a message.")
      let command = ComposerSendRules(
        state: state, draft: space + "/goal ship it", canQueue: true)
      #expect(command.intent == .send && command.sendBlockedReason == nil)
      let prose = ComposerSendRules(state: state, draft: space + "see /goal", canQueue: true)
      #expect(prose.intent == .steer && prose.sendBlockedReason == nil)
    }

    var noQueue = ComposerViewState(isRunning: true)
    noQueue.canQueueWhileRunning = false
    noQueue.prefersSteer = false
    let awaiting = ComposerSendRules(state: noQueue, draft: "draft", canQueue: true)
    #expect(awaiting.intent == .send && awaiting.blockedReason(for: .queue) != nil)
    noQueue.canSteer = true
    let steerOnly = ComposerSendRules(state: noQueue, draft: "draft", canQueue: true)
    #expect(steerOnly.intent == .steer && steerOnly.alternative == nil)
  }
}

struct ComposerCompletionsTests {
  private let commands = [
    SlashCommand(name: "compact"), SlashCommand(name: "context"),
    SlashCommand(name: "triage", isSkill: true), SlashCommand(name: "commit", isSkill: true),
  ]

  @Test func commandsAndSkillsHaveHeadersAndAreNotCapped() {
    let many = (0..<12).map { SlashCommand(name: "skill\($0)", isSkill: true) }
    let completions = ComposerCompletions(draft: "/", commands: commands + many, mentions: [])
    #expect(completions.items.count == 16)
    #expect(completions.items.first?.section == "Commands")
    #expect(completions.items[2].section == "Skills")
    #expect(completions.items[2].title == "/triage")
    #expect(completions.items.filter { $0.section != nil }.count == 2)
  }

  @Test func onlySkillsCompleteAfterOtherText() {
    let completions = ComposerCompletions(
      draft: "please run /co", commands: commands, mentions: [])
    #expect(completions.items.map(\.title) == ["/commit"])
    #expect(completions.applying(completions.items[0]) == "please run /commit ")
    #expect(ComposerCompletions(draft: "a /usr/bin", commands: commands, mentions: []).items.isEmpty)
    #expect(ComposerCompletions(draft: "/co ", commands: commands, mentions: []).items.isEmpty)
    #expect(ComposerCompletions(draft: "/co", commands: commands, mentions: []).items.count == 3)
  }

  @Test func mentionsBrowseFoldersAndOpenThemOnReturn() {
    let mentions = ["src/", "docs/", "README.md", "src/main.swift"]
    let root = ComposerCompletions(draft: "see @", commands: [], mentions: mentions)
    #expect(root.mentionFolder?.isEmpty == true)
    #expect(root.items.map(\.title) == ["src/", "docs/", "README.md", "src/main.swift"])
    let folder = root.items[0]
    #expect(folder.isFolder)
    #expect(root.applying(folder) == "see @src/")
    #expect(root.removingToken() == "see ")
    let inside = ComposerCompletions(draft: "@src/", commands: [], mentions: mentions)
    #expect(inside.mentionFolder == "src")
    #expect(inside.items.map(\.title) == ["src/main.swift"])
    let filtered = ComposerCompletions(draft: "@src/ma", commands: [], mentions: mentions)
    #expect(filtered.applying(filtered.items[0]) == "@src/main.swift ")
  }

  @Test func mentionRowsStopAtLimitAndCacheFollowsCatalog() {
    let mentions = (0..<80).map { "file\($0).txt" }
    #expect(
      ComposerCompletions(draft: "@", commands: [], mentions: mentions).items.count
        == ComposerCompletions.mentionLimit)

    let cache = ComposerCompletionCache()
    let list = [SlashCommand(name: "first")]
    func titles(_ draft: String, _ options: [SlashCommand], _ paths: [String]) -> [String] {
      cache.result(draft: draft, commands: options, mentions: paths).items.map(\.title)
    }
    #expect(titles("/", list, []) == ["/first"])
    #expect(titles("/", [], []).isEmpty)
    #expect(titles("@", list, ["first.swift"]) == ["first.swift"])
    #expect(titles("@", list, ["next.swift"]) == ["next.swift"])
  }

  @Test func smartRoutingNamesTheChipAndClearsTheChecks() {
    var configuration = ComposerConfiguration(
      modelOptions: [ModelOption(id: "fast", supportedReasoningEfforts: ["low", "high"])],
      selectedModelId: "fast", selectedEffort: "high")
    #expect(configuration.modelTitle == "fast" && configuration.pickedModelId == "fast")
    configuration.smartRouting = .enabled
    #expect(configuration.modelTitle == "Smart Routing")
    #expect(configuration.effortTitle == nil && !configuration.isModelInherited)
  }
}

@Suite("Composer draft handed through the conversation screen")
struct ComposerDraftTests {
  @Observable
  final class Model {
    var text = ""
  }

  final class Changes: Sendable {
    let count = Mutex(0)
  }

  @Test("Making the draft reads nothing; the composer's binding reads and writes the text")
  func readsOnlyInTheComposer() {
    let model = Model()
    let changes = Changes()
    let draft = withObservationTracking {
      ComposerDraft(get: { model.text }, set: { model.text = $0 })
    } onChange: {
      changes.count.withLock { $0 += 1 }
    }
    model.text = "typed"
    #expect(changes.count.withLock { $0 } == 0)
    let binding = draft.binding
    #expect(binding.wrappedValue == "typed")
    binding.wrappedValue = "edited"
    #expect(model.text == "edited")
  }

  @Test("HasText ignores whitespace and editor snapshots preserve UTF-8 bytes")
  func draftTextAndSnapshots() {
    #expect(!ComposerDraftText.hasText("") && !ComposerDraftText.hasText(" \n\t"))
    #expect(ComposerDraftText.hasText(" a "))
    let pasted = String(repeating: "Cafe\u{301} ☕️\r\n👩‍💻\t確認\n", count: 64)
    let storage = NSMutableAttributedString(string: pasted)
    let snapshot = ComposerDraft.editorText(storage.string)
    storage.mutableString.append("more")
    #expect(snapshot.isContiguousUTF8 && snapshot.utf8.elementsEqual(pasted.utf8))
  }
}

struct ComposerRecallTests {
  @Test func upWalksBackAndDownReturnsToTheOriginalText() {
    var recall = PromptRecall()
    let prompts = ["first", "second", "third"]
    #expect(recall.older(draft: "", prompts: prompts) == "third")
    #expect(recall.older(draft: "third", prompts: prompts) == "second")
    #expect(recall.older(draft: "second", prompts: prompts) == "first")
    #expect(recall.older(draft: "first", prompts: prompts) == nil)
    #expect(recall.newer(draft: "first", prompts: prompts) == "second")
    #expect(recall.newer(draft: "second", prompts: prompts) == "third")
    #expect(recall.newer(draft: "third", prompts: prompts)?.isEmpty == true)
    #expect(recall.newer(draft: "", prompts: prompts) == nil)
  }

  @Test func typingEndsBrowsingAndTextIsNeverReplaced() {
    var recall = PromptRecall()
    let prompts = ["first", "second"]
    #expect(recall.older(draft: "draft", prompts: prompts) == nil)
    #expect(recall.older(draft: "", prompts: prompts) == "second")
    #expect(recall.isBrowsing("second") && !recall.isBrowsing("second, edited"))
    #expect(recall.newer(draft: "second, edited", prompts: prompts) == nil)
    #expect(recall.older(draft: "second, edited", prompts: prompts) == nil)
  }

  @Test func modelAndEffortCycleThroughThePickerAndWrap() {
    let efforts = ["low", "medium", "high"]
    var configuration = ComposerConfiguration(
      modelOptions: [
        ModelOption(id: "a", defaultReasoningEffort: "medium", supportedReasoningEfforts: efforts),
        ModelOption(id: "hidden", hidden: true),
        ModelOption(id: "b", supportedReasoningEfforts: efforts, isDefault: true),
      ])
    #expect(configuration.nextModelID == "a")
    configuration.selectedModelId = "a"
    #expect(configuration.nextModelID == "b")
    #expect(configuration.nextEffort == "high")
    configuration.selectedEffort = "high"
    #expect(configuration.nextEffort == "low")
    #expect(ComposerConfiguration(modelOptions: [ModelOption(id: "only")]).nextModelID == nil)
  }
}

@Suite("Composer behaviour shared by both transcript styles")
@MainActor
struct ComposerSharedTests {
  private static func state(mentionsNote: String? = nil) -> ComposerViewState {
    var state = ComposerViewState()
    state.slashCommands = [SlashCommand(name: "help"), SlashCommand(name: "context")]
    state.mentionCandidates = ["Sources/App.swift", "Sources/"]
    state.slashCommandsNote = "Skills load when the agent starts"
    state.mentionsNote = mentionsNote
    return state
  }

  @Test("completions dismiss per exact draft and notes follow what is typed")
  func completionsAndNotes() {
    let state = Self.state(mentionsNote: "File search failed")
    #expect(ComposerCompletions.offered(draft: "/", dismissed: nil, state: state).items.count == 2)
    #expect(ComposerCompletions.offered(draft: "/", dismissed: "/", state: state).items.isEmpty)
    #expect(
      ComposerCompletions.offered(draft: "/c", dismissed: "/", state: state).items.map(\.title)
        == ["/context"])
    #expect(ComposerCompletions.note(draft: "/", state: state) == state.slashCommandsNote)
    #expect(
      ComposerCompletions.failedMentionNote(draft: "@zzz", dismissed: nil, state: state)
        == "File search failed")
    #expect(
      ComposerCompletions.failedMentionNote(draft: "@zzz", dismissed: "@zzz", state: state) == nil)
  }

  @Test("perform sends, queues, or does nothing while the rules block it")
  func perform() {
    var sent = 0
    var queued = 0
    let actions = ComposerActions(
      send: { sent += 1 }, extras: ComposerExtraActions(queueDraft: { queued += 1 }))
    let idle = ComposerViewState()
    #expect(
      !actions.perform(.send, rules: ComposerSendRules(state: idle, draft: " ", canQueue: true)))
    #expect(
      actions.perform(.send, rules: ComposerSendRules(state: idle, draft: "hi", canQueue: true)))
    var mentionOnly = idle
    mentionOnly.mentions = ["Sources/App.swift"]
    #expect(
      actions.perform(
        .send, rules: ComposerSendRules(state: mentionOnly, draft: "", canQueue: true)))
    let running = ComposerViewState(isRunning: true)
    #expect(
      actions.perform(
        .queue, rules: ComposerSendRules(state: running, draft: "next", canQueue: true)))
    #expect(queued == 1 && sent == 2)
  }
}

@Suite("Composer: model creators and harness menus")
@MainActor
struct ModelAndHarnessMenuTests {
  @Test func creatorsGroupLongCatalogsInOrder() {
    func creator(_ id: String, name: String? = nil) -> String {
      ModelCreator.of(id: id, model: nil, displayName: name).id
    }
    #expect(creator("claude-opus-4") == "anthropic")
    #expect(creator("us.anthropic.claude-sonnet") == "anthropic")
    #expect(creator("databricks-kimi-k2") == "moonshotai")
    #expect(creator("openrouter/meta-llama/llama-3") == "meta")
    #expect(creator("o3-mini") == "openai")
    #expect(creator("house-model", name: "Gemini 2.5") == "google")

    func model(_ id: String) -> ModelOption {
      ModelOption(
        id: id, model: nil, displayName: nil, defaultReasoningEffort: nil,
        supportedReasoningEfforts: [], isDefault: false, hidden: false)
    }
    let long =
      ["house-a", "gpt-5", "claude-opus-4", "gemini-2", "claude-haiku"]
      + (1...6).map { "gpt-4.\($0)" }
    let groups = ModelCreator.groups(long.map(model))
    #expect(groups.map(\.creator.id) == ["anthropic", "openai", "google", "other"])
  }

  @Test func harnessMenuFollowsSelectedHarnessAndGating() throws {
    let config = ComposerConfiguration(
      modelOptions: [ModelOption(id: "model", supportedReasoningEfforts: ["low", "high"])],
      selectedModelId: "model", selectedEffort: "high")
    var selections: [String] = []
    var actions = ComposerActions(
      send: {}, selectModel: { selections.append($0 ?? "default model") },
      selectEffort: { selections.append($0 ?? "default effort") })
    actions.extras.selectApprovalMode = { selections.append($0.id) }
    var state = ComposerViewState(
      configuration: config, approvalModes: ComposerSamples.codexModes())
    let menus = try #require(SessionHarnessMenus(state: state, actions: actions))
    #expect(menus.offersModel && menus.offersEffort)
    menus.configuration?.actions.selectModel?(nil)
    menus.configuration?.actions.selectEffort?("low")
    menus.approval?.choose("approve-for-me")

    state.approvalModes = ComposerSamples.claudeModes()
    state.configuration?.smartRouting = .enabled
    let next = try #require(SessionHarnessMenus(state: state, actions: actions))
    #expect(next.offersModel && !next.offersEffort)
    next.approval?.choose("acceptEdits")
    #expect(selections == ["default model", "low", "approve-for-me", "acceptEdits"])

    state.isReadOnly = true
    #expect(SessionHarnessMenus(state: state, actions: actions) == nil)
    state.isReadOnly = false
    state.availability = .unavailable(reason: "Disconnected")
    #expect(SessionHarnessMenus(state: state, actions: actions) == nil)
  }
}

@Suite("Session liveness")
struct SessionLivenessTests {
  private enum Seen {
    case online, offline, unreported

    var reported: Bool? {
      switch self {
      case .online: true
      case .offline: false
      case .unreported: nil
      }
    }
  }

  private func derive(
    runner: Seen, host: Seen, hostID: String? = "host_1",
    _ adjust: (inout SessionLiveness.Signals) -> Void = { _ in }
  ) -> SessionLiveness {
    var signals = SessionLiveness.Signals(
      runnerOnline: runner.reported, hostOnline: host.reported, hostID: hostID)
    adjust(&signals)
    return SessionLiveness.derive(signals)
  }

  @Test("follows the web's truth table and builds reconnect commands")
  func truthTableAndCommands() {
    #expect(derive(runner: .online, host: .offline) == .online)
    #expect(derive(runner: .offline, host: .offline) { $0.hostResumable = true } == .asleep)
    #expect(
      derive(runner: .offline, host: .offline) {
        $0.hostResumable = true
        $0.isTurnActive = true
      } == .starting)
    #expect(derive(runner: .unreported, host: .offline) == .hostOffline(isOwner: true))
    #expect(
      derive(runner: .offline, host: .offline) { $0.isOwner = false }
        == .hostOffline(isOwner: false))
    #expect(derive(runner: .offline, host: .unreported, hostID: nil) == .stranded)
    #expect(
      derive(runner: .offline, host: .unreported, hostID: nil) { $0.isSubagent = true } == .asleep)

    let host = SessionLivenessNotice(
      liveness: .hostOffline(isOwner: true), sessionID: "s1", serverURL: "http://127.0.0.1:6767",
      wrapper: nil, harness: nil)
    #expect(host.command == "omnigent host \\\n  --server http://127.0.0.1:6767")
    let codex = SessionLivenessNotice(
      liveness: .stranded, sessionID: "s1", serverURL: "https://a.b/x y",
      wrapper: "codex-native-ui", harness: "codex-native")
    #expect(codex.command == "omnigent codex \\\n  --resume s1 \\\n  --server 'https://a.b/x y'")
  }
}

@Suite("Composer: tinted commands, shell commands and mentions")
@MainActor
struct ComposerTokenTests {
  private let commands = [
    SlashCommand(name: "review"), SlashCommand(name: "compact"),
    SlashCommand(name: "deploy-notes", isSkill: true),
    SlashCommand(name: "lint", prefix: "$", isSkill: true),
  ]

  private func tokens(_ draft: String, shell: Bool = false, mentions: [String] = [])
    -> [ComposerTokens.Token]
  {
    ComposerTokens(
      draft: draft,
      source: ComposerTokenSource(commands: commands, isShell: shell, mentions: mentions)
    ).tokens
  }

  @Test("Leading commands, shell `!` and tagged `@` mentions tint at word boundaries")
  func tokenRanges() {
    #expect(tokens("/review the store") == [.init(kind: .command, range: 0..<7)])
    #expect(tokens("/REVIEW now") == [.init(kind: .command, range: 0..<7)])
    #expect(tokens("/Deploy-notes").isEmpty)
    #expect(tokens("$lint src") == [.init(kind: .command, range: 0..<5)])
    #expect(tokens("please /review").isEmpty)
    #expect(tokens("!git status", shell: true) == [.init(kind: .shell, range: 0..<1)])
    #expect(tokens("!git status").isEmpty)

    let paths = ["src/app.swift", "src/app.swift:3-9", "README.md"]
    #expect(
      tokens("/review @src/app.swift:3-9, and @README.md.", mentions: paths) == [
        .init(kind: .command, range: 0..<7), .init(kind: .mention, range: 8..<26),
        .init(kind: .mention, range: 32..<42),
      ])
    #expect(tokens("x@README.md", mentions: paths).isEmpty)
    #expect(tokens("@README.mdx", mentions: paths).isEmpty)
  }
}
