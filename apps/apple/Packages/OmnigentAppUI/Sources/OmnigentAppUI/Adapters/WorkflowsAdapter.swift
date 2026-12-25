import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum WorkflowsMapping {
  static func run(
    _ run: WorkflowRun, owned: Bool, store: WorkflowsStore, stopping: Set<String>,
    parentSessionID: String? = nil
  ) -> WorkflowRunRowState {
    let (working, isStopping) = (isWorkflowRunWorking(run: run), stopping.contains(run.id))
    let described = describeWorkflowRun(run: run, sessionWorking: working)
    var row = WorkflowRunRowState(
      id: run.id, sessionID: run.sessionId,
      title: run.title.isEmpty ? "Untitled session" : run.title, startedAt: run.startedAt.unixDate,
      glyph: workflowRunGlyphState(kind: described.kind), stateLabel: described.label)
    (row.isWaiting, row.isArchived) = (described.kind == .waiting, run.archived)
    row.isActing = store.runActions.contains(run.id)
    if var starter = workflowRunStarterShown(run: run, parentSessionId: parentSessionID) {
      if starter.title.isEmpty { starter.title = "Untitled session" }
      row.startedBy = starter
    }
    row.control = workflowRunControl(
      run: run, sessionWorking: working, stopping: isStopping, owned: owned)
    let graph = WorkflowGraphState(
      steps: run.steps,
      runSteps: workflowRunSteps(
        run: run, sessionWorking: working, stopping: isStopping, owned: owned))
    (row.steps, row.graph) = (graph.steps, graph)
    if parentSessionID != nil, owned, !run.workflowId.isEmpty {
      row.workflowLinkID = run.workflowId
    }
    if parentSessionID == nil, !run.descendantRuns.isEmpty {
      let all = store.descendants(of: run)
      var descendants = WorkflowDescendantsState(
        label: ranWorkflowsLabel(
          count: run.descendantRunCount > 0 ? run.descendantRunCount : UInt32(all.count)),
        startsOpen: descendantRunsActive(run: run, descendants: all),
        rows: all.map {
          Self.run(
            $0, owned: $0.workflowName != nil, store: store, stopping: stopping,
            parentSessionID: run.sessionId)
        })
      descendants.hasMore = store.hasMoreDescendants(of: run)
      descendants.isLoadingMore = store.loadingDescendants.contains(run.id)
      row.descendants = descendants
    }
    return row
  }
}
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
      run: asyncAction { request in
        let message =
          if let id = request.savedWorkflowID, let workflow = store.listed(id) {
            savedWorkflowMessage(
              skillPrefix: prefix, workflowId: id, workflowName: workflow.name,
              details: request.description, reviewPlanFirst: request.reviewPlanFirst)
          } else {
            workflowMessage(
              skillPrefix: prefix, description: request.description,
              reviewPlanFirst: request.reviewPlanFirst)
          }
        await composer.sendWorkflowMessage(message)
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
enum HarnessCatalogAdapter {
  static func offersCatalog(_ detail: HarnessDetail) -> Bool {
    harnessInventoryFamily(harness: detail.harness) != nil && (detail.ready || detail.canFix)
  }
  static func catalog(_ load: Load<HarnessInventoryRecord>?, detail: HarnessDetail)
    -> HarnessCatalogState?
  {
    guard offersCatalog(detail) else { return nil }
    let (harness, host) = (detail.harness, detail.hostName)
    var state = HarnessCatalogState()
    state.firstTab = detail.ready ? .mcpServers : .settings
    guard let read = load?.value else {
      let failed = if case .failed = load { true } else { false }
      state.isLoading = !failed
      let note = { (noun: String) in
        failed ? "Couldn\u{2019}t load \(noun) from \(host)." : "Loading \(noun)\u{2026}"
      }
      (state.serversNotice, state.skillsNotice) = (note("MCP servers"), note("skills"))
      state.pluginsNotice = note("plugins")
      return state
    }
    func notice(_ read: InventoryReadState, _ noun: String, empty: Bool) -> String? {
      read == .loaded
        ? (empty ? "No \(noun) found on \(host)." : nil)
        : read == .unsupported && noun == "MCP servers"
          ? "Please update host \(host) to list MCP servers."
          : "Couldn\u{2019}t load \(noun) from \(host)."
    }
    state.skillsOpen = harnessInventoryFamily(harness: harness).map(harnessSkillPagesOpen) ?? false
    (state.servers, state.skills) = (read.mcpServers, read.skills)
    state.plugins = read.plugins.map { row in
      var plugin = row
      plugin.skillsNotice = row.skillsNotice?.replacingOccurrences(of: "{host}", with: host)
      plugin.mcpNotice = row.mcpNotice?.replacingOccurrences(of: "{host}", with: host)
      return plugin
    }
    state.serversNotice = notice(read.mcpRead, "MCP servers", empty: state.servers.isEmpty)
    state.skillsNotice = notice(read.skillsRead, "skills", empty: state.skills.isEmpty)
    state.pluginsNotice = notice(read.pluginsRead, "plugins", empty: state.plugins.isEmpty)
    return state
  }
  static func switching(_ catalog: HarnessCatalogState, _ switching: [String: Bool], prefix: String)
    -> HarnessCatalogState
  {
    var shown = catalog
    shown.servers = catalog.servers.map { server in
      guard server.switchHarness != nil, let asked = switching[prefix + server.id] else {
        return server
      }
      var updated = server
      updated.isOff = !asked
      shown.serverSwitches[server.id] = HarnessMcpSwitch(
        isOn: asked, isLocked: server.switchLocked, isSaving: true)
      return updated
    }
    return shown
  }
  static func skillPage(_ skill: InventorySkill, load: Load<SkillContentRecord>?, host: String)
    -> HarnessSkillPageState
  {
    let plugin = skill.name.split(separator: ":", maxSplits: 1).first.map(String.init)
    var page = HarnessSkillPageState(
      name: skill.name, backTitle: skill.name.contains(":") ? plugin ?? "Skills" : "Skills")
    switch load {
    case .loaded(let content):
      (page.description, page.content) = (content.description, content.content)
      page.truncated = content.truncated
    case .failed(let error):
      page.notice =
        error.message.contains("HTTP 501")
        ? "Update \(host) to see skill contents." : "Couldn\u{2019}t load skill contents."
    case .idle, .loading, nil: page.notice = "Loading skill contents\u{2026}"
    }
    return page
  }
  static func probing(
    _ catalog: HarnessCatalogState, tools: [String: Load<McpToolsRead>], prefix: String,
    harness: String, host: String
  ) -> HarnessCatalogState {
    guard let family = harnessInventoryFamily(harness: harness),
      harnessSkillPagesOpen(family: family)
    else { return catalog }
    let probes = catalog.servers.map { tools[prefix + $0.id] }
    if probes.contains(where: { $0 == .loaded(.routeMissing) }) { return catalog }
    var probed = catalog
    probed.probesServers = true
    let failed = HarnessMcpStatus(label: "Failed to connect", tone: .failed)
    func note(_ text: String, _ status: HarnessMcpStatus? = nil) -> (
      HarnessMcpProbe?, HarnessMcpStatus?
    ) { (.notice(text), status) }
    for (server, load) in zip(catalog.servers, probes) {
      let outcome: (HarnessMcpProbe?, HarnessMcpStatus?) =
        switch load {
        case nil, .idle, .loaded(.routeMissing): (nil, nil)
        case .loading: (.loading, nil)
        case .failed: note("Couldn\u{2019}t reach \(server.title).")
        case .loaded(.hostOutdated): note("Update \(host) to list tools.")
        case .loaded(.busy):
          note("Host is busy probing other MCP servers. Collapse and reopen to retry.")
        case .loaded(.probed(let tools, .connected, let truncated)):
          (
            .tools(
              tools.map { HarnessMcpTool(name: $0.name, description: $0.description) },
              truncated: truncated),
            HarnessMcpStatus(
              label: "Connected", tone: .connected,
              toolCount:
                "\(tools.count)\(truncated ? "+" : "") \(tools.count == 1 ? "tool" : "tools")")
          )
        case .loaded(.probed(_, .needsAuth, _)):
          note(
            "Authentication required. Harness sign-in credentials cannot be reused for this probe.",
            HarnessMcpStatus(label: "Needs auth", tone: .attention))
        case .loaded(.probed(_, .unreachable, _)):
          note("Couldn\u{2019}t reach this MCP server.", failed)
        case .loaded(.probed(_, .timeout, _)): note("MCP probe timed out.", failed)
        case .loaded(.probed(_, .unsupported, _)):
          note("This MCP configuration cannot be probed from the host.", failed)
        }
      (probed.serverProbes[server.id], probed.serverStatuses[server.id]) = outcome
    }
    return probed
  }
}
enum HarnessFixAdapter {
  static func detail(_ detail: HarnessDetail, startup: Load<HarnessStartupRead>?, notice: String?)
    -> HarnessDetailState
  {
    let host = detail.hostName
    let startupSection: HarnessDetailState.Startup =
      switch startup {
      case nil, .idle, .loading: .loading
      case .failed: .unavailable("Couldn\u{2019}t load launch settings from \(host).")
      case .loaded(.notReported): .hidden
      case .loaded(.hostOutdated): .unavailable("Update \(host) to see launch settings.")
      case .loaded(.loaded(let loaded)): startupLoaded(loaded, host: host)
      }
    let credAction: String? = detail.credentialAction.map {
      $0 == .switchAccount ? "Switch Account" : $0 == .signInAgain ? "Sign In Again" : "Reconfigure"
    }
    return HarnessDetailState(
      harness: detail.harness, name: detail.name, hostName: host, status: detail.status,
      isReady: detail.ready,
      warning: detail.warning.map {
        HarnessDetailState.Warning(
          message: $0.message, action: detail.canFix ? $0.actionLabel : nil)
      }, credentialLabel: detail.credentialLabel,
      credentialDescription: detail.credentialDescription,
      credentialWarning: detail.credentialWarning, credentialAction: credAction, notice: notice,
      startup: startupSection)
  }
  static func mode(for action: HarnessCredentialAction, detail: HarnessDetail) -> HarnessFixMode {
    action == .switchAccount ? .switch : detail.mode
  }
  private static func startupLoaded(_ loaded: HarnessStartup, host: String)
    -> HarnessDetailState.Startup
  {
    var envNote =
      loaded.environment == nil
      ? (loaded.hostOutdated
        ? "Update \(host) to see environment settings."
        : "Cannot separate environment values for this env wrapper. Command and arguments are shown unchanged.")
      : (loaded.inheritsEnvironment
        ? "Inherited values are not listed." : "Inherited environment cleared.")
    if loaded.environment != nil, !loaded.unset.isEmpty {
      envNote += " Removed before applying overrides: \(loaded.unset.joined(separator: ", "))."
    }
    let count = loaded.argCount
    return .loaded(
      HarnessStartupState(
        command: loaded.command, found: loaded.found, source: loaded.source,
        listsEnvironment: loaded.environment != nil,
        environment: (loaded.environment ?? []).map {
          HarnessStartupState.Variable(name: $0.name, value: $0.value)
        }, environmentNote: envNote, arguments: loaded.args ?? [],
        argumentsNote: loaded.args == nil && count > 0
          ? "\(count) configured argument\(count == 1 ? "" : "s"). Update \(host) to view values."
          : "None configured"))
  }
  static func sheet(
    _ phase: HarnessFixPhase, mode: HarnessFixMode, detail: HarnessDetail, isChecking: Bool
  ) -> HarnessFixSheetState? {
    let (name, host, isClaude) = (detail.name, detail.hostName, detail.harness.contains("claude"))
    guard let sheetPhase = sheetPhase(phase, name: name, isClaude: isClaude) else { return nil }
    let title: String =
      switch phase {
      case .confirmSwitch: "Switch \(name) Account?"
      case .deviceCode, .waitingForOtherSignIn, .runCommand: "Sign In to \(name) on \(host)"
      case .managedGateway: "Set Up Managed Gateway on \(host)"
      case .failed:
        mode == .update
          ? "Couldn\u{2019}t Update \(name)"
          : mode == .install
            ? "Couldn\u{2019}t Install \(name)" : "Couldn\u{2019}t Reconfigure \(name)"
      case .working:
        mode == .switch
          ? "Switching \(name) Account\u{2026}"
          : mode == .update
            ? "Updating \(name)\u{2026}"
            : mode == .install ? "Installing \(name)\u{2026}" : "Reconfiguring \(name)\u{2026}"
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
    case .confirmSwitch(let account): .confirmSwitch(account: account, asksForEmail: isClaude)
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
    let steps = plan.steps.map { step -> HarnessSetupStepState in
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
    }
    return HarnessSetupSheetState(
      name: plan.label, hostName: plan.hostName ?? "the host", steps: steps, allDone: plan.allDone,
      needsOmniSetup: plan.needsOmniSetup, isInstalling: progress.isInstalling,
      isSavingCredential: progress.isSaving,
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
  static func rows(_ inventory: [HarnessInventoryRow]) -> [HarnessesSettingsRow] {
    inventory.map {
      HarnessesSettingsRow(
        id: $0.harness, name: $0.name, description: $0.description, status: $0.status,
        isReady: $0.ready, needsSetup: $0.needsSetup)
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
  static func rows(_ agents: [ManagedAgent]) -> [CustomAgentRow] {
    agents.map {
      CustomAgentRow(
        id: $0.id, name: $0.name, description: $0.description, harness: $0.harnessLabel,
        created: $0.createdAt?.unixDate, edited: $0.updatedAt?.unixDate)
    }
  }
  static func form(_ config: AgentConfig) -> CustomAgentConfigForm {
    CustomAgentConfigForm(
      id: config.id, name: config.name, description: config.description ?? "",
      instructions: config.instructions ?? "", model: config.model ?? "",
      harness: config.harness ?? "",
      mcpServers: config.mcpServers.map { server in
        let target = server.url ?? ([server.command ?? ""] + server.args).joined(separator: " ")
        let edit =
          server.editable
          ? MCPServerEdit(
            name: server.name, originalName: server.name, isNew: false, transport: server.transport,
            description: server.description, url: server.url ?? "", command: server.command ?? "",
            arguments: server.args.joined(separator: " "),
            credentials: server.credentialNames.map { MCPCredentialEdit(name: $0, existing: true) })
          : nil
        return CustomAgentMCPServer(
          id: server.name, summary: "\(server.transport) \u{00B7} \(target)",
          isEditable: server.editable, edit: edit)
      })
  }
  static func edit(_ form: CustomAgentConfigForm) -> AgentConfigEdit {
    AgentConfigEdit(
      description: form.description, instructions: form.instructions, model: form.model,
      harness: form.harness, removedMcpServers: form.removedMCPServers.sorted(),
      mcpServers: form.mcpEdits.values.filter { !form.removedMCPServers.contains($0.name) }.sorted {
        $0.name < $1.name
      }.map { edit in
        McpServerEdit(
          name: edit.name, transport: edit.transport, description: edit.description, url: edit.url,
          command: edit.command,
          args: edit.arguments.split(whereSeparator: \.isWhitespace).map(String.init),
          credentials: edit.credentials.map {
            let action: CredentialAction =
              $0.action == .keep ? .keep : $0.action == .replace ? .replace : .remove
            return CredentialEdit(
              name: $0.name, value: $0.value, action: action, existing: $0.existing)
          })
      })
  }
}
