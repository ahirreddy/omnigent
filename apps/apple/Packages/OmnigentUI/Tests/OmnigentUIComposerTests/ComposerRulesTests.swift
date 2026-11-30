import Foundation
import Testing

@testable import OmnigentUIComponents

@Suite("Composer: approval modes, agent-first configuration, context and send intent")
struct ComposerRulesTests {
  // MARK: Approval modes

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
    #expect(!offered().items.isEmpty, "a skill still matches without the panel")
    state.mcpPanel = McpServersPanelState()
    #expect(offered().items.isEmpty, "Return can't apply a row the panel hides")
    #expect(McpServersPanelState.isRequested(by: " /mcp "))
    #expect(!McpServersPanelState.isRequested(by: "/mcp all"))
  }

  @Test("Modes read as states with shield symbols; the riskiest is full access")
  func modePresentation() {
    let codex = ComposerSamples.codexModes()
    #expect(codex.selected?.label == "Auto-approve")
    #expect(codex.selected?.harnessLabel == "Approve for me")
    #expect(codex.options.map(\.label) == ["Auto-edit", "Auto-approve", "Full access"])
    #expect(codex.options.map(\.risk).max() == .fullAccess)
    for risk in ApprovalRisk.allCases {
      #expect(risk.systemImage.contains("shield"))
    }
    #expect(ApprovalModeChip.shortName("Full access") == "Full")
    #expect(ApprovalModeChip.shortName("Auto-edit") == "Auto-edit")
  }

  @Test("Shift-Tab skips launch-only modes and never leaves an unknown or launch-only mode")
  func modeCycling() {
    var modes = ComposerSamples.claudeModes()
    modes.options.append(
      ApprovalModeOption(
        id: "bypassPermissions", label: "Full access", risk: .fullAccess, isSwitchable: false))
    modes.selectedID = "auto"
    #expect(modes.next?.id == "default", "wraps past the launch-only mode")
    modes.selectedID = "bypassPermissions"
    #expect(modes.next == nil)
    modes.selectedID = nil
    #expect(modes.next == nil)
    #expect(modes.selected == nil)
  }

  // MARK: Agent, model, effort

  @Test("A default always says what it resolves to")
  func defaultLabels() {
    let codex = ComposerSamples.codexConfiguration
    #expect(codex.defaultModelTitle == "Default (GPT-5.2 Codex)")
    #expect(codex.modelTitle == "GPT-5.2 Codex")
    #expect(codex.isModelInherited)
    #expect(codex.defaultEffortTitle == "Default (Medium)")
    #expect(codex.title == "Codex \u{00B7} GPT-5.2 Codex \u{00B7} High")

    let reported = ComposerConfiguration(
      harness: "codex-native",
      modelOptions: [ModelOption(id: "gpt-5.2", displayName: "GPT-5.2")], baseModel: "gpt-5.2")
    #expect(reported.defaultModelTitle == "Default (GPT-5.2)")
    let raw = ComposerConfiguration(harness: "codex-native", baseModel: "gpt-6-preview")
    #expect(raw.defaultModelTitle == "Default (gpt-6-preview)")

    let unknown = ComposerConfiguration(harness: "claude-native")
    #expect(unknown.defaultModelTitle == "Agent default")
    #expect(unknown.modelTitle == "Agent default")
    #expect(unknown.defaultEffortTitle == "Agent default")
    #expect(unknown.effortTitle == nil)
    #expect(unknown.agentTitle == "Claude Code")
    for title in [codex.defaultModelTitle, unknown.defaultModelTitle, unknown.modelTitle] {
      #expect(title != "Default")
    }
  }

  @Test("Only the selected agent's models and the selected model's efforts are offered")
  func validity() {
    var codex = ComposerSamples.codexConfiguration
    #expect(codex.visibleModels.map(\.id) == ["gpt-5.2-codex", "gpt-5.2"])
    #expect(codex.canSelect(model: nil))
    #expect(codex.canSelect(model: "gpt-5.2"))
    #expect(!codex.canSelect(model: "o4-mini"), "hidden")
    #expect(!codex.canSelect(model: "claude-opus"), "another agent's model")
    #expect(codex.efforts == ["low", "medium", "high"])
    #expect(codex.effortKept(selecting: "gpt-5.2") == "high")
    codex.selectedEffort = "minimal"
    #expect(codex.effortKept(selecting: "gpt-5.2") == "minimal")
    #expect(codex.effortKept(selecting: "gpt-5.2-codex") == nil)

    codex.selectedModelId = "claude-opus"
    codex.selectedEffort = "max"
    let validated = codex.validated
    #expect(validated.selectedModelId == nil)
    #expect(validated.selectedEffort == nil)
  }

  @Test("Agents that cannot run say why, and the chip names the agent first")
  func agents() {
    let codex = ComposerSamples.codexConfiguration
    #expect(codex.selectedAgent?.name == "Codex")
    #expect(codex.harnessChoices.first { $0.id == "agent_pi" }?.unavailableReason != nil)
    #expect(codex.title.hasPrefix("Codex"))
  }

  // MARK: Execution context

  @Test("The context line is agent, host, repository and branch")
  func contextSummary() {
    let context = ComposerSamples.context
    #expect(context.summary() == "Codex \u{00B7} Mac Studio \u{00B7} omnigent / auth-refresh")
    #expect(ExecutionContext().summary() == "Execution context")
    #expect(ExecutionContext(directory: "/").repository == "/")
  }

  @Test("Servers show their display name, never a loopback address")
  func serverNames() {
    #expect(
      ExecutionContext.serverDisplayName(name: "Team", baseURL: "http://127.0.0.1:6767")
        == "Team")
    let mac = "This Mac"
    func name(_ name: String?, _ baseURL: String?, loopback: String? = mac) -> String {
      ExecutionContext.serverDisplayName(name: name, baseURL: baseURL, loopbackName: loopback)
    }
    #expect(name(nil, "http://127.0.0.1:6767") == mac)
    #expect(name(" ", "http://[::1]:6767/omnigent") == mac)
    #expect(name("localhost", "not a url") == mac)
    #expect(name(nil, "https://omni.example.com:8443/x") == "omni.example.com:8443")
    #expect(name(nil, nil) == "Connected server")
    // On iPhone and iPad a loopback server shows its address, never "This device".
    #expect(name(nil, "http://127.0.0.1:6767", loopback: nil) == "127.0.0.1:6767")
    #expect(name("localhost", "http://localhost:6767", loopback: nil) == "localhost:6767")
    #expect(name("localhost", "not a url", loopback: nil) == "localhost")
    #if os(macOS)
      #expect(ExecutionContext.serverDisplayName(name: nil, baseURL: "http://[::1]:1") == mac)
      #expect(ExecutionContext.hostDisplayName("127.0.0.1") == mac)
    #else
      #expect(ExecutionContext.hostDisplayName("127.0.0.1") == "127.0.0.1")
    #endif
    #expect(ExecutionContext.hostDisplayName("127.example.com") == "127.example.com")
    #expect(ExecutionContext.hostDisplayName("") == nil)
  }

  // MARK: Send intent

  @Test("Send says what it does while the agent works, keeping the queue's order")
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
      Intent.resolve(isRunning: false, canSteer: true, hasQueue: true, canQueue: true) == .queue)
    #expect(
      Intent.resolve(
        isRunning: true, canSteer: true, hasQueue: false, canQueue: true, prefersSteer: false)
        == .queue)
    #expect(
      Intent.resolve(isRunning: true, canSteer: false, hasQueue: false, canQueue: false) == .send)
    #expect(Intent.steer.label == "Send now \u{00B7} steer")
    #expect(Intent.queue.label == "Queued \u{00B7} after this turn")
    #expect(Intent.send.label == nil)
    #expect(Intent.steer.alternative(canSteer: true, canQueue: true) == .queue)
    #expect(Intent.queue.alternative(canSteer: true, canQueue: true) == .steer)
    #expect(Intent.queue.alternative(canSteer: false, canQueue: true) == nil)
    #expect(Intent.send.alternative(canSteer: true, canQueue: true) == nil)
  }

  @Test("Queued messages carry attachments, as steered ones do; uploads must finish first")
  func blockedReasons() {
    var state = ComposerSamples.running
    state.queue = []
    state.attachments = [DraftAttachment(id: "a", title: "trace.json", kind: .file)]
    // The card's placeholder names its keys; touch's never does.
    let rules = ComposerSendRules(
      state: state, draft: "see attached", canQueue: true, layout: .card)
    #expect(rules.intent == .steer)
    #expect(rules.blockedReason(for: .steer) == nil)
    #expect(rules.blockedReason(for: .queue) == nil)
    state.attachments[0].state = .uploading(progress: nil)
    let uploading = ComposerSendRules(state: state, draft: "see attached", canQueue: true)
    #expect(uploading.blockedReason(for: .queue) == "Waiting for attachments to upload.")
    #expect(
      rules.placeholder
        == "Steer the agent \u{2014} \u{21B5} to send now, \u{2325}\u{2318}\u{21B5} to queue for later, "
        + "Esc to stop")
    let empty = ComposerSendRules(state: ComposerSamples.idle, draft: " ", canQueue: true)
    #expect(empty.sendBlockedReason == "Type a message.")
    var quoting = ComposerSamples.idle
    quoting.quotes = [ComposerQuote(text: "the error above")]
    let quoted = ComposerSendRules(state: quoting, draft: "", canQueue: true)
    #expect(quoted.sendBlockedReason == nil && quoted.hasContent)
  }

  @Test("While a message is on its way, the next one may be sent where it can wait in the queue")
  func sendingRules() {
    var state = ComposerSamples.idle
    state.delivery = .sending
    #expect(ComposerSendRules(state: state, draft: "next", canQueue: true).sendBlockedReason == nil)
    #expect(
      ComposerSendRules(state: state, draft: "", canQueue: true).sendBlockedReason == "Sending")
    #expect(
      ComposerSendRules(state: state, draft: " ", canQueue: true).sendBlockedReason
        == "Type a message.")
    #expect(
      ComposerSendRules(state: state, draft: "next", canQueue: false).sendBlockedReason
        == "Sending")
    state.purpose = .start
    #expect(
      ComposerSendRules(state: state, draft: "next", canQueue: true).sendBlockedReason
        == "Starting session")

    #expect(DeliveryState.idle.acceptsSend(canQueue: false))
    #expect(DeliveryState.failed(message: "Refused").acceptsSend(canQueue: false))
    #expect(DeliveryState.sending.acceptsSend(canQueue: true))
    #expect(!DeliveryState.sending.acceptsSend(canQueue: false))
    #expect(!DeliveryState.uncertain(message: "Unclear").acceptsSend(canQueue: true))
  }

  @Test("With Always steer off, a mid-turn send queues and steering is the alternative")
  func alwaysSteerOff() {
    var state = ComposerSamples.running
    state.queue = []
    state.canSteer = true
    state.prefersSteer = false
    let rules = ComposerSendRules(state: state, draft: "next", canQueue: true)
    #expect(rules.intent == .queue)
    #expect(rules.alternative == .steer)
    state.prefersSteer = true
    #expect(ComposerSendRules(state: state, draft: "next", canQueue: true).intent == .steer)
  }
}

extension ComposerRulesTests {
  @Test("Native slash commands and blank drafts keep their meaning after Unicode whitespace")
  func nativeCommandDrafts() {
    var state = ComposerSamples.running
    state.queue = []
    state.prefersSteer = true
    state.canSteer = true
    for harness in ["codex-native", "claude-native"] {
      state.configuration = ComposerConfiguration(harness: harness)
      for space in ["", " \t", "\u{00A0}", "\r\n"] {
        let blank = ComposerSendRules(state: state, draft: space, canQueue: true)
        #expect(blank.sendBlockedReason == "Type a message.")
        let command = ComposerSendRules(
          state: state, draft: space + "/goal ship it", canQueue: true)
        #expect(command.intent == .send && command.sendBlockedReason == nil)
        let prose = ComposerSendRules(state: state, draft: space + "see /goal", canQueue: true)
        #expect(prose.intent == .steer && prose.sendBlockedReason == nil)
      }
    }
  }

  @Test func busyNativeModesNeverOfferAnUnreportedQueue() {
    var state = ComposerViewState(isRunning: true)
    state.canQueueWhileRunning = false
    state.prefersSteer = false
    let awaiting = ComposerSendRules(state: state, draft: "draft", canQueue: true)
    #expect(awaiting.intent == .send)
    #expect(awaiting.blockedReason(for: .send) == nil)
    #expect(awaiting.blockedReason(for: .queue) != nil)
    #expect(awaiting.alternative == nil)
    state.slashCommands = [SlashCommand(name: "help", description: "Help")]
    let help = ComposerSendRules(state: state, draft: "/help", canQueue: true)
    #expect(help.intent == .send)
    #expect(help.blockedReason(for: help.intent) == nil)
    let shell = ComposerSendRules(
      state: state.withShellHint(ComposerShellHint()), draft: "!pwd", canQueue: true)
    #expect(shell.intent == .send)
    for text in ["!hello", "/etc/hosts"] {
      let plain = ComposerSendRules(state: state, draft: text, canQueue: true)
      #expect(plain.intent == .send)
      #expect(plain.blockedReason(for: plain.intent) == nil)
    }
    state.canSteer = true
    let steerOnly = ComposerSendRules(state: state, draft: "draft", canQueue: true)
    #expect(steerOnly.intent == .steer)
    #expect(steerOnly.blockedReason(for: .steer) == nil)
    #expect(steerOnly.alternative == nil)
    #expect(steerOnly.blockedReason(for: .queue) != nil)
  }
}
