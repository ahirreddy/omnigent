import enum OmnigentCoreFFI.ApprovalRisk
import struct OmnigentCoreFFI.ApprovalModeOption
import Foundation

@testable import OmnigentUIComponents

/// Sample composer state: the approval modes per harness, configuration, execution context, and queue.
enum ComposerSamples {
  /// Codex's live approval modes.
  static func codexModes(selected: String? = "approve-for-me") -> ApprovalModes {
    ApprovalModes(
      title: "Codex approvals",
      options: [
        ApprovalModeOption(
          id: "ask-for-approval", label: "Auto-edit",
          detail: "Edits and runs in the workspace; asks before network access or outside edits",
          harnessLabel: "Ask for approval", risk: .autoEdit),
        ApprovalModeOption(
          id: "approve-for-me", label: "Auto-approve",
          detail: "Asks only for actions it detects as unsafe", harnessLabel: "Approve for me",
          risk: .autoApprove),
        ApprovalModeOption(
          id: "full-access", label: "Full access",
          detail: "Edits any file and uses the internet without asking",
          harnessLabel: "Full Access", risk: .fullAccess),
      ], selectedID: selected)
  }

  /// Claude Code's shift+tab modes.
  static func claudeModes(selected: String? = "default") -> ApprovalModes {
    ApprovalModes(
      title: "Claude Code approvals",
      options: [
        ApprovalModeOption(
          id: "default", label: "Ask first", detail: "Asks before edits and commands",
          harnessLabel: "Manual", risk: .ask),
        ApprovalModeOption(
          id: "acceptEdits", label: "Auto-edit",
          detail: "Applies file edits without asking; commands still ask",
          harnessLabel: "Accept edits", risk: .autoEdit),
        ApprovalModeOption(
          id: "plan", label: "Plan only", detail: "Plans and reads; makes no edits",
          harnessLabel: "Plan", risk: .readOnly),
        ApprovalModeOption(
          id: "auto", label: "Auto-approve",
          detail: "Runs without asking; a classifier blocks risky actions", harnessLabel: "Auto",
          risk: .autoApprove),
      ], selectedID: selected)
  }

  static let codexConfiguration = ComposerConfiguration(
    harness: "codex-native", agentName: "Codex",
    harnessChoices: [
      HarnessChoice(id: "agent_codex", name: "Codex", harness: "codex-native"),
      HarnessChoice(id: "agent_claude", name: "Claude Code", harness: "claude-native"),
      HarnessChoice(
        id: "agent_pi", name: "Pi", harness: "pi-native",
        unavailableReason:
          "Authentication required. Sign in or add credentials on the selected host before using "
          + "this harness."),
    ], selectedAgentId: "agent_codex", modelOptions: PreviewData.models, selectedModelId: nil,
    selectedEffort: "high")

  static let context = ExecutionContext(
    agent: "Codex", harness: "codex-native", host: "Mac Studio", isHostOnline: true,
    server: "Omnigent (team)", directory: "/Users/ahir/src/omnigent", branch: "auth-refresh",
    sandbox: "None (runs on the host)")

  static var idle: ComposerViewState {
    ComposerViewState(
      configuration: codexConfiguration,
      hosts: ComposerHosts(hosts: PreviewData.hosts.hosts, selectedID: "host_mbp", isLocked: true),
      approvalModes: codexModes(),
      tray: ComposerTray(pullRequest: "#2041", contextFraction: 0.38),
      slashCommands: PreviewData.slashCommands, context: context, canSteer: true)
  }

  static var running: ComposerViewState {
    var state = idle
    state.isRunning = true
    state.tray?.contextFraction = 0.66
    state.queue = [
      QueuedMessage(id: "q1", text: "Also update the changelog when you're done"),
      QueuedMessage(
        id: "q2", text: "Then run the auth tests on the CI runner",
        state: .failed(message: "The host is offline.")),
    ]
    return state
  }
}
