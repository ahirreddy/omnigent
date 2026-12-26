import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum WorkflowComposerAdapter {
  static func runSource(
    composer: ComposerStore, store: WorkflowsStore?, sharing: Bool,
    blockedReason: @escaping @MainActor () -> String?
  ) -> WorkflowRunSource? {
    guard let store, workflowSkills(skillNames: composer.skills.map(\.name)).runs else {
      return nil
    }
    let prefix = skillInvocationPrefix(harness: composer.configuration?.harness)
    return WorkflowRunSource(
      choices: { search in
        let all = (store.owned.value ?? []) + (store.shared.value ?? [])
        var out = RunWorkflowChoices()
        out.rows = runnableWorkflows(workflows: all, query: search).map { WorkflowRowState($0) }
        out.hasAny = !runnableWorkflows(workflows: all, query: "").isEmpty
        out.hasMore = store.ownedCursor != nil || store.sharedCursor != nil
        out.isLoadingMore = store.isLoadingMoreOwned || store.isLoadingMoreShared
        return out
      },
      loadMore: asyncAction {
        if store.ownedCursor != nil {
          await store.loadMoreOwned()
        } else {
          await store.loadMoreShared()
        }
      }, refresh: asyncAction { await store.loadLists(sharing: sharing) },
      blockedReason: blockedReason,
      run: asyncAction { req in
        let msg =
          if let id = req.savedWorkflowID, let wf = store.listed(id) {
            savedWorkflowMessage(
              skillPrefix: prefix, workflowId: id, workflowName: wf.name,
              details: req.description, reviewPlanFirst: req.reviewPlanFirst)
          } else {
            workflowMessage(
              skillPrefix: prefix, description: req.description,
              reviewPlanFirst: req.reviewPlanFirst)
          }
        await composer.sendWorkflowMessage(msg)
      }, draft: { composer.text })
  }
  static func saveSource(
    composer: ComposerStore, offered: Bool, planName: String?, workflowID: String?,
    blockedReason: @escaping @MainActor () -> String?
  ) -> WorkflowSaveSource? {
    guard offered, workflowSkills(skillNames: composer.skills.map(\.name)).saves else { return nil }
    let prefix = skillInvocationPrefix(harness: composer.configuration?.harness)
    return WorkflowSaveSource(
      initialName: planName ?? "",
      disabledReason: workflowID == nil
        ? nil : "Already saved as a workflow. Open the workflow to edit it.",
      blockedReason: blockedReason,
      save: asyncAction {
        await composer.sendWorkflowMessage(saveWorkflowMessage(skillPrefix: prefix, name: $0))
      })
  }
}
enum HarnessFixAdapter {
  static func sheet(
    _ phase: HarnessFixPhase, detail: HarnessDetail, isChecking: Bool
  ) -> HarnessFixSheetState? {
    let (name, host, isClaude) = (detail.name, detail.hostName, detail.harness.contains("claude"))
    guard let sheetPhase = sheetPhase(phase, name: name, isClaude: isClaude) else { return nil }
    let title: String =
      switch phase {
      case .deviceCode, .waitingForOtherSignIn, .runCommand: "Sign In to \(name) on \(host)"
      case .managedGateway: "Set Up Managed Gateway on \(host)"
      case .failed: "Couldn\u{2019}t Reconfigure \(name)"
      case .working: "Reconfiguring \(name)\u{2026}"
      case .idle, .needsSetup, .done: "Set Up \(name) on \(host)"
      }
    return HarnessFixSheetState(
      title: title, hostName: host, phase: sheetPhase, isChecking: isChecking)
  }
  private static func sheetPhase(_ phase: HarnessFixPhase, name: String, isClaude: Bool)
    -> HarnessFixSheetState.Phase?
  {
    switch phase {
    case .idle: nil
    case .working(let message): .working(message)
    case .deviceCode(let login):
      .deviceCode(
        link: URL(string: login.verificationUrl).flatMap {
          $0.scheme == "https" && $0.host() != nil ? $0 : nil
        }, code: login.userCode, expiresAt: login.expiresAt.unixDate)
    case .waitingForOtherSignIn: .waitingForOtherSignIn
    case .runCommand(let command, let stillNotReady):
      .runCommand(
        command: command,
        hint: isClaude
          ? "Open the link it prints, then paste the code from your browser back into the terminal."
          : "Open the link it prints and enter the one-time code.", stillNotReady: stillNotReady)
    case .managedGateway(let stillNotReady):
      .runCommand(
        command: "omni setup",
        hint: "Choose \(name), then select the Databricks Unity Gateway credential.",
        stillNotReady: stillNotReady)
    case .needsSetup(let message): .needsSetup(message)
    case .failed(let message): .failed(message)
    case .done(let message): .done(message)
    }
  }
}
enum HarnessSetupAdapter {
  struct Progress {
    var catalog: Load<HarnessSetupCatalog>
    var detected: [DetectedCredential] = []
    var isInstalling = false
    var isSaving = false
    var notice, error: String?
  }
  static func sheet(_ plan: HarnessSetupPlan?, progress: Progress) -> HarnessSetupSheetState {
    guard let plan else {
      let loadError = progress.catalog.errorMessage
      return HarnessSetupSheetState(
        name: "Harness", hostName: "Host", isLoading: loadError == nil,
        errorMessage: loadError ?? progress.error)
    }
    return HarnessSetupSheetState(
      name: plan.label, hostName: plan.hostName ?? "the host",
      steps: plan.steps.map { step in
        let status: HarnessSetupStepState.Status =
          step.status == .done ? .done : step.status == .todo ? .todo : .unknown
        let control: HarnessSetupStepState.Control =
          switch step.control {
          case .none: .none
          case .install: .install
          case .credential(let enabled): .credential(enabled: enabled)
          case .command(let command): .command(command)
          }
        return HarnessSetupStepState(
          id: step.kind, title: step.title, detail: step.detail, status: status, control: control,
          loginCommand: step.command)
      }, allDone: plan.allDone, needsOmniSetup: plan.needsOmniSetup,
      isInstalling: progress.isInstalling, isSavingCredential: progress.isSaving,
      adoptableSource: adoptableHarnessCredential(
        harness: plan.harness, detected: progress.detected)?.source, notice: progress.notice,
      errorMessage: progress.error)
  }
  static func credential(
    _ choice: HarnessCredentialChoice, harness: String, detected: [DetectedCredential]
  ) -> HarnessCredentialInput? {
    switch choice {
    case .apiKey(let key): .key(secret: key)
    case .gateway(let url, let key): .gateway(baseUrl: url, secret: key)
    case .adopt:
      adoptableHarnessCredential(harness: harness, detected: detected)?.envVar.map {
        .adopt(envVar: $0)
      }
    }
  }
}
enum CustomAgentsAdapter {
  static var harnesses: [AgentHarnessOption] {
    agentHarnessChoices().map { AgentHarnessOption(id: $0.id, label: $0.label) }
  }
  static func draft(_ form: AgentForm) -> AgentDraft {
    AgentDraft(
      name: form.name, description: form.description, instructions: form.instructions,
      harness: form.harness, model: form.model,
      mcpServers: form.mcpServers.map {
        McpServerForm(
          name: $0.name, transport: $0.transport == .http ? .http : .stdio, command: $0.command,
          arguments: $0.arguments, environment: $0.environment, url: $0.url, headers: $0.headers)
      })
  }
  static func problem(_ form: AgentForm) -> String? { agentDraftProblem(draft: draft(form)) }
}
