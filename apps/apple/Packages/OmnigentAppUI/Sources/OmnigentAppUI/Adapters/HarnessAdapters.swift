import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

// MARK: - Harness Catalog

/// The harness page's MCP servers, Skills and Plugins tabs and its skill page, from the core's
/// reads, worded as the web's `HarnessCatalog`.
enum HarnessCatalogAdapter {
  /// Whether `detail`'s page shows the tabs: a Claude, Codex, Cursor or Pi harness that is
  /// ready, or that the user can set up from here.
  static func offersCatalog(_ detail: HarnessDetail) -> Bool {
    offersCatalog(harness: detail.harness, ready: detail.ready, canFix: detail.canFix)
  }

  static func offersCatalog(harness: String, ready: Bool, canFix: Bool) -> Bool {
    harnessInventoryFamily(harness: harness) != nil && (ready || canFix)
  }

  /// The tabs' state; `nil` where the page lists none.
  static func catalog(_ load: CreationLoad<HarnessInventoryRecord>?, detail: HarnessDetail)
    -> HarnessCatalogState?
  {
    catalog(
      load, harness: detail.harness, ready: detail.ready, canFix: detail.canFix,
      host: detail.hostName)
  }

  /// The tabs' state for `harness` on `host`; `nil` where the page lists none.
  static func catalog(
    _ load: CreationLoad<HarnessInventoryRecord>?, harness: String, ready: Bool, canFix: Bool,
    host: String
  ) -> HarnessCatalogState? {
    guard offersCatalog(harness: harness, ready: ready, canFix: canFix) else { return nil }
    var state = HarnessCatalogState()
    state.firstTab = ready ? .mcpServers : .settings
    guard let read = load?.value else {
      if case .failed = load {
        state.serversNotice = "Couldn\u{2019}t load MCP servers from \(host)."
        state.skillsNotice = "Couldn\u{2019}t load skills from \(host)."
        state.pluginsNotice = "Couldn\u{2019}t load plugins from \(host)."
      } else {
        state.isLoading = true
        state.serversNotice = "Loading MCP servers\u{2026}"
        state.skillsNotice = "Loading skills\u{2026}"
        state.pluginsNotice = "Loading plugins\u{2026}"
      }
      return state
    }
    state.skillsOpen = harnessInventoryFamily(harness: harness).map(harnessSkillPagesOpen) ?? false
    state.servers = read.mcpServers
    state.skills = read.skills
    state.plugins = read.plugins.map { plugin($0, host: host) }
    state.serversNotice = notice(
      read.mcpRead, noun: "MCP servers", empty: state.servers.isEmpty, host: host)
    state.skillsNotice = notice(
      read.skillsRead, noun: "skills", empty: state.skills.isEmpty, host: host)
    state.pluginsNotice = notice(
      read.pluginsRead, noun: "plugins", empty: state.plugins.isEmpty, host: host)
    return state
  }

  private static func notice(
    _ read: InventoryReadState, noun: String, empty: Bool, host: String
  ) -> String? {
    switch read {
    case .unsupported where noun == "MCP servers":
      return "Please update host \(host) to list MCP servers."
    case .failed, .unsupported:
      return "Couldn\u{2019}t load \(noun) from \(host)."
    case .loaded:
      return empty ? "No \(noun) found on \(host)." : nil
    }
  }

  /// `catalog` with the switch changes in flight shown as asked, as the web keeps a pending
  /// row's state.
  static func switching(
    _ catalog: HarnessCatalogState, _ switching: [String: Bool], prefix: String
  ) -> HarnessCatalogState {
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

  private static func plugin(_ row: InventoryPlugin, host: String) -> InventoryPlugin {
    var resolved = row
    resolved.skillsNotice = row.skillsNotice?.replacingOccurrences(of: "{host}", with: host)
    resolved.mcpNotice = row.mcpNotice?.replacingOccurrences(of: "{host}", with: host)
    return resolved
  }

  /// The open skill's page: loading, its contents, or why it can't show.
  static func skillPage(
    _ skill: InventorySkill, load: CreationLoad<SkillContentRecord>?, host: String
  ) -> HarnessSkillPageState {
    let plugin = skill.name.split(separator: ":", maxSplits: 1).first.map(String.init)
    let back = skill.name.contains(":") ? plugin ?? "Skills" : "Skills"
    var page = HarnessSkillPageState(name: skill.name, backTitle: back)
    switch load {
    case .loaded(let content):
      page.description = content.description
      page.content = content.content
      page.truncated = content.truncated
    case .failed(let error):
      page.notice =
        error.message.contains("HTTP 501")
        ? "Update \(host) to see skill contents." : "Couldn\u{2019}t load skill contents."
    case .idle, .loading, nil:
      page.notice = "Loading skill contents\u{2026}"
    }
    return page
  }
}

// MARK: - MCP Probe

/// The MCP rows' tool probe, worded as the web's `McpRow`.
extension HarnessCatalogAdapter {
  /// `catalog` with its MCP rows opening to their tools, where the harness's family is probed
  /// (Claude, Codex, Cursor); every row stays static once the server lacks the probe route.
  static func probing(
    _ catalog: HarnessCatalogState, tools: [String: CreationLoad<McpToolsRead>], prefix: String,
    harness: String, host: String
  ) -> HarnessCatalogState {
    guard let family = harnessInventoryFamily(harness: harness),
      harnessSkillPagesOpen(family: family)
    else { return catalog }
    let probes = catalog.servers.map { tools[prefix + $0.id] }
    if probes.contains(where: { $0 == .loaded(.routeMissing) }) { return catalog }
    var probed = catalog
    probed.probesServers = true
    for (server, load) in zip(catalog.servers, probes) {
      let (result, status) = probe(load, title: server.title, host: host)
      probed.serverProbes[server.id] = result
      probed.serverStatuses[server.id] = status
    }
    return probed
  }

  /// What an opened row shows and its badge.
  static func probe(_ load: CreationLoad<McpToolsRead>?, title: String, host: String)
    -> (HarnessMcpProbe?, HarnessMcpStatus?)
  {
    switch load {
    case nil, .idle: return (nil, nil)
    case .loading: return (.loading, nil)
    case .failed: return (.notice("Couldn\u{2019}t reach \(title)."), nil)
    case .loaded(.routeMissing): return (nil, nil)
    case .loaded(.hostOutdated): return (.notice("Update \(host) to list tools."), nil)
    case .loaded(.busy):
      return (
        .notice("Host is busy probing other MCP servers. Collapse and reopen to retry."), nil
      )
    case .loaded(.probed(let tools, let connection, let truncated)):
      return probed(tools, connection: connection, truncated: truncated)
    }
  }

  private static func probed(_ tools: [McpTool], connection: McpConnection, truncated: Bool)
    -> (HarnessMcpProbe?, HarnessMcpStatus?)
  {
    let failed = HarnessMcpStatus(label: "Failed to connect", tone: .failed)
    switch connection {
    case .connected:
      let count = "\(tools.count)\(truncated ? "+" : "") \(tools.count == 1 ? "tool" : "tools")"
      return (
        .tools(
          tools.map { HarnessMcpTool(name: $0.name, description: $0.description) },
          truncated: truncated),
        HarnessMcpStatus(label: "Connected", tone: .connected, toolCount: count)
      )
    case .needsAuth:
      return (
        .notice(
          "Authentication required. Harness sign-in credentials cannot be reused for this probe."
        ),
        HarnessMcpStatus(label: "Needs auth", tone: .attention)
      )
    case .unreachable: return (.notice("Couldn\u{2019}t reach this MCP server."), failed)
    case .timeout: return (.notice("MCP probe timed out."), failed)
    case .unsupported:
      return (.notice("This MCP configuration cannot be probed from the host."), failed)
    }
  }
}

// MARK: - Harness Fix

/// Maps the core's harness details and the fix store to Settings > Harnesses > a harness and
/// the fix sheet.
enum HarnessFixAdapter {
  /// The details page.
  static func detail(
    _ detail: HarnessDetail, startup: CreationLoad<HarnessStartupRead>?, notice: String?
  ) -> HarnessDetailState {
    HarnessDetailState(
      harness: detail.harness, name: detail.name, hostName: detail.hostName,
      status: detail.status, isReady: detail.ready,
      warning: detail.warning.map {
        HarnessDetailState.Warning(
          message: $0.message, action: detail.canFix ? $0.actionLabel : nil)
      },
      credentialLabel: detail.credentialLabel, credentialDescription: detail.credentialDescription,
      credentialWarning: detail.credentialWarning,
      credentialAction: detail.credentialAction.map(actionLabel), notice: notice,
      startup: startupSection(startup, hostName: detail.hostName))
  }

  static func actionLabel(_ action: HarnessCredentialAction) -> String {
    switch action {
    case .switchAccount: "Switch Account"
    case .signInAgain: "Sign In Again"
    case .reconfigure: "Reconfigure"
    }
  }

  /// The fix the credential row's button runs.
  static func mode(for action: HarnessCredentialAction, detail: HarnessDetail) -> HarnessFixMode {
    action == .switchAccount ? .switch : detail.mode
  }

  static func startupSection(_ load: CreationLoad<HarnessStartupRead>?, hostName: String)
    -> HarnessDetailState.Startup
  {
    switch load {
    case nil, .idle, .loading: .loading
    case .failed: .unavailable("Couldn\u{2019}t load launch settings from \(hostName).")
    case .loaded(.notReported): .hidden
    case .loaded(.hostOutdated): .unavailable("Update \(hostName) to see launch settings.")
    case .loaded(.loaded(let startup)): .loaded(startupState(startup, hostName: hostName))
    }
  }

  static func startupState(_ startup: HarnessStartup, hostName: String) -> HarnessStartupState {
    var environmentNote: String
    if startup.environment == nil {
      environmentNote =
        startup.hostOutdated
        ? "Update \(hostName) to see environment settings."
        : "Cannot separate environment values for this env wrapper. Command and arguments are shown unchanged."
    } else {
      environmentNote =
        startup.inheritsEnvironment
        ? "Inherited values are not listed." : "Inherited environment cleared."
      if !startup.unset.isEmpty {
        environmentNote +=
          " Removed before applying overrides: \(startup.unset.joined(separator: ", "))."
      }
    }
    let count = startup.argCount
    let argumentsNote =
      startup.args == nil && count > 0
      ? "\(count) configured argument\(count == 1 ? "" : "s"). Update \(hostName) to view values."
      : "None configured"
    return HarnessStartupState(
      command: startup.command, found: startup.found, source: startup.source,
      listsEnvironment: startup.environment != nil,
      environment: (startup.environment ?? []).map {
        HarnessStartupState.Variable(name: $0.name, value: $0.value)
      },
      environmentNote: environmentNote, arguments: startup.args ?? [],
      argumentsNote: argumentsNote)
  }

  /// The fix sheet for `phase`; `nil` while idle.
  static func sheet(
    _ phase: HarnessFixPhase, mode: HarnessFixMode, detail: HarnessDetail, isChecking: Bool
  ) -> HarnessFixSheetState? {
    let name = detail.name
    let host = detail.hostName
    let isClaude = detail.harness.contains("claude")
    let sheetPhase: HarnessFixSheetState.Phase
    switch phase {
    case .idle: return nil
    case .confirmSwitch(let account):
      sheetPhase = .confirmSwitch(account: account, asksForEmail: isClaude)
    case .working(let message): sheetPhase = .working(message)
    case .deviceCode(let login):
      sheetPhase = .deviceCode(
        link: secureLink(login.verificationUrl), code: login.userCode,
        expiresAt: Date(timeIntervalSince1970: TimeInterval(login.expiresAt)))
    case .waitingForOtherSignIn: sheetPhase = .waitingForOtherSignIn
    case .runCommand(let command, let stillNotReady):
      let hint =
        isClaude
        ? "Open the link it prints, then paste the code from your browser back into the terminal."
        : "Open the link it prints and enter the one-time code."
      sheetPhase = .runCommand(command: command, hint: hint, stillNotReady: stillNotReady)
    case .managedGateway(let stillNotReady):
      sheetPhase = .runCommand(
        command: "omni setup",
        hint: "Choose \(name), then select the Databricks Unity Gateway credential.",
        stillNotReady: stillNotReady)
    case .needsSetup(let message): sheetPhase = .needsSetup(message)
    case .failed(let message): sheetPhase = .failed(message)
    case .done(let message): sheetPhase = .done(message)
    }
    return HarnessFixSheetState(
      title: title(phase, mode: mode, name: name, host: host), hostName: host, phase: sheetPhase,
      isChecking: isChecking)
  }

  /// The web's `dialogTitle`.
  static func title(_ phase: HarnessFixPhase, mode: HarnessFixMode, name: String, host: String)
    -> String
  {
    switch phase {
    case .confirmSwitch: "Switch \(name) Account?"
    case .deviceCode, .waitingForOtherSignIn, .runCommand: "Sign In to \(name) on \(host)"
    case .managedGateway: "Set Up Managed Gateway on \(host)"
    case .failed: failureTitle(mode, name: name)
    case .working: workingTitle(mode, name: name)
    case .idle, .needsSetup, .done: "Set Up \(name) on \(host)"
    }
  }

  private static func failureTitle(_ mode: HarnessFixMode, name: String) -> String {
    switch mode {
    case .update: "Couldn\u{2019}t Update \(name)"
    case .install: "Couldn\u{2019}t Install \(name)"
    case .reconfigure, .switch: "Couldn\u{2019}t Reconfigure \(name)"
    }
  }

  private static func workingTitle(_ mode: HarnessFixMode, name: String) -> String {
    switch mode {
    case .switch: "Switching \(name) Account\u{2026}"
    case .update: "Updating \(name)\u{2026}"
    case .install: "Installing \(name)\u{2026}"
    case .reconfigure: "Reconfiguring \(name)\u{2026}"
    }
  }

  /// `text` as a URL only when it is `https` with a host; the core already checked.
  static func secureLink(_ text: String) -> URL? {
    guard let url = URL(string: text), url.scheme == "https", url.host() != nil else { return nil }
    return url
  }
}

// MARK: - Harness Setup

/// Maps the core's harness setup plan and inventory to the setup sheet and the Settings rows.
enum HarnessSetupAdapter {
  /// What the store says besides the plan: the catalog load, detected credentials, writes in
  /// flight and the last write's outcome.
  struct Progress {
    var catalog: CreationLoad<HarnessSetupCatalog>
    var detected: [DetectedCredential] = []
    var isInstalling = false
    var isSaving = false
    var notice: String?
    var error: String?
  }

  /// The setup sheet for `plan`, or a loading or failed sheet before it exists.
  static func sheet(_ plan: HarnessSetupPlan?, progress: Progress) -> HarnessSetupSheetState {
    guard let plan else {
      var loadError: String?
      if case .failed(let failure) = progress.catalog { loadError = failure.message }
      return HarnessSetupSheetState(
        name: "Harness", hostName: "Host", isLoading: loadError == nil,
        errorMessage: loadError ?? progress.error)
    }
    return HarnessSetupSheetState(
      name: plan.label, hostName: plan.hostName ?? "the host",
      steps: plan.steps.map(step), allDone: plan.allDone, needsOmniSetup: plan.needsOmniSetup,
      isInstalling: progress.isInstalling, isSavingCredential: progress.isSaving,
      adoptableSource: adoptableHarnessCredential(
        harness: plan.harness, detected: progress.detected)?.source,
      notice: progress.notice, errorMessage: progress.error)
  }

  static func step(_ step: ResolvedSetupStep) -> HarnessSetupStepState {
    let status: HarnessSetupStepState.Status =
      switch step.status {
      case .done: .done
      case .todo: .todo
      case .unknown: .unknown
      }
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

  /// The credential to write for `choice`; `nil` for adopting when nothing adoptable was found.
  static func credential(
    _ choice: HarnessCredentialChoice, harness: String, detected: [DetectedCredential]
  ) -> HarnessCredentialInput? {
    switch choice {
    case .apiKey(let key):
      return .key(secret: key)
    case .gateway(let url, let key):
      return .gateway(baseUrl: url, secret: key)
    case .adopt:
      guard
        let variable = adoptableHarnessCredential(harness: harness, detected: detected)?.envVar
      else { return nil }
      return .adopt(envVar: variable)
    }
  }

  /// The Settings rows.
  static func rows(_ inventory: [HarnessInventoryRow]) -> [HarnessesSettingsRow] {
    inventory.map {
      HarnessesSettingsRow(
        id: $0.harness, name: $0.name, description: $0.description, status: $0.status,
        isReady: $0.ready, needsSetup: $0.needsSetup)
    }
  }
}

// MARK: - Custom Agents

/// Maps the core's custom agents to the create sheet and Settings, and the forms back.
enum CustomAgentsAdapter {
  /// The harnesses a custom agent can run on, the default first.
  static var harnesses: [AgentHarnessOption] {
    agentHarnessChoices().map { AgentHarnessOption(id: $0.id, label: $0.label) }
  }

  /// The core's draft for the form.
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

  /// Why the form cannot be saved yet.
  static func problem(_ form: AgentForm) -> String? {
    agentDraftProblem(draft: draft(form))
  }

  static func rows(_ agents: [ManagedAgent]) -> [CustomAgentRow] {
    agents.map {
      CustomAgentRow(
        id: $0.id, name: $0.name, description: $0.description, harness: $0.harnessLabel,
        created: $0.createdAt.map(date), edited: $0.updatedAt.map(date))
    }
  }

  static func form(_ config: AgentConfig) -> CustomAgentConfigForm {
    CustomAgentConfigForm(
      id: config.id, name: config.name, description: config.description ?? "",
      instructions: config.instructions ?? "", model: config.model ?? "",
      harness: config.harness ?? "",
      mcpServers: config.mcpServers.map {
        let target = $0.url ?? ([$0.command ?? ""] + $0.args).joined(separator: " ")
        return CustomAgentMCPServer(
          id: $0.name, summary: "\($0.transport) \u{00B7} \(target)", isEditable: $0.editable,
          edit: $0.editable ? serverEdit($0) : nil)
      })
  }

  /// What the MCP server editor starts from for a stored server; credentials by name only.
  static func serverEdit(_ server: AgentMcpServer) -> MCPServerEdit {
    MCPServerEdit(
      name: server.name, originalName: server.name, isNew: false, transport: server.transport,
      description: server.description, url: server.url ?? "", command: server.command ?? "",
      arguments: server.args.joined(separator: " "),
      credentials: server.credentialNames.map { MCPCredentialEdit(name: $0, existing: true) })
  }

  static func edit(_ form: CustomAgentConfigForm) -> AgentConfigEdit {
    AgentConfigEdit(
      description: form.description, instructions: form.instructions, model: form.model,
      harness: form.harness, removedMcpServers: form.removedMCPServers.sorted(),
      mcpServers: form.mcpEdits.values
        .filter { !form.removedMCPServers.contains($0.name) }
        .sorted { $0.name < $1.name }
        .map(mcpEdit))
  }

  /// The core's patch input for an added or changed server.
  static func mcpEdit(_ edit: MCPServerEdit) -> McpServerEdit {
    McpServerEdit(
      name: edit.name, transport: edit.transport, description: edit.description, url: edit.url,
      command: edit.command,
      args: edit.arguments.split(whereSeparator: \.isWhitespace).map(String.init),
      credentials: edit.credentials.map { credential in
        CredentialEdit(
          name: credential.name, value: credential.value, action: action(credential.action),
          existing: credential.existing)
      })
  }

  private static func action(_ action: MCPCredentialEdit.Action) -> CredentialAction {
    switch action {
    case .keep: .keep
    case .replace: .replace
    case .remove: .remove
    }
  }

  private static func date(_ seconds: UInt64) -> Date {
    Date(timeIntervalSince1970: TimeInterval(seconds))
  }
}
