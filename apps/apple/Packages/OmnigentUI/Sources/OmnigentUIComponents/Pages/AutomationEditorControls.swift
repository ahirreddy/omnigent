import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension AutomationEditorSheet {
  static let sandboxTag = "\u{0}sandbox"

  /// Said about where it runs, only where it changes what a run does.
  private var hostNote: String? {
    if draft.runsInSandbox {
      return draft.continuesSession
        ? "Keeps one sandbox for every run, including a session started after a reset. Shutdown follows the server\u{2019}s sandbox configuration."
        : "Provisions a fresh sandbox for each run. Shutdown follows the server\u{2019}s sandbox configuration."
    }
    if draft.hostID.isEmpty, context.isEditing {
      return "Runs on the connected host you used most recently. Pick a host to pin it."
    }
    if context.hosts.first(where: { $0.id == draft.hostID })?.name.hasSuffix("(offline)") == true {
      return "This host is offline. Runs fail until it reconnects."
    }
    return nil
  }

  static let costHelp =
    "Each run gets a fresh budget, including when continuing an existing session: its recorded spend at the start of the run plus this amount. Reaching that threshold blocks further model requests and tool calls, but an in-progress response can overshoot it. Leave blank for no automation cost limit. Changes apply to future runs."

  func triggerTypePicker(in environment: NativeViewContext) -> NativeView {
    var options = [("schedule", "Schedule")] + context.triggerTypes.map { ($0.id, $0.name) }
    if let source = draft.trigger?.source, !options.contains(where: { $0.0 == source }) {
      let name = context.trigger?.serviceName ?? ""
      options.append((source, name.isEmpty ? source : name))
    }
    let selection = NativeValue(
      get: { draft.trigger?.source ?? "schedule" },
      set: { id in
        guard id != (draft.trigger?.source ?? "schedule") else { return }
        context.switchTriggerType?(id == "schedule" ? nil : id)
      })
    let enabled = environment.isEnabled && context.switchTriggerType != nil && !context.isSaving
    return environment.setting(\.isEnabled, enabled).formChoice(
      "Trigger type", selection: selection,
      options: options, identifier: "automation-trigger-type")
  }

  func triggerScheduleReplacement(in environment: NativeViewContext) -> NativeView {
    let note = contentLabel(
      "This automation’s saved schedule isn’t supported by the current run setup.",
      font: environment.font(.callout))
    guard let replace = context.useSupportedTriggerSchedule else { return note }
    let button = ContentAction("Use supported schedule", in: environment, action: replace)
    return ContentPair(note, button.named("automation-trigger-schedule-replacement"))
  }

  private func hostPicker(in environment: NativeViewContext) -> NativeView {
    var options: [(String, String)] = []
    if draft.hostID.isEmpty, !draft.runsInSandbox {
      options.append(("", context.isEditing ? "Most recently active host" : "Pick a host"))
    }
    if let sandbox = context.sandboxLabel ?? (draft.runsInSandbox ? "New Sandbox" : nil) {
      options.append((Self.sandboxTag, sandbox))
    }
    options.append(contentsOf: context.hosts.map { ($0.id, $0.name) })
    if !draft.hostID.isEmpty, !context.hosts.contains(where: { $0.id == draft.hostID }) {
      options.append((draft.hostID, draft.hostID))
    }
    return environment.formChoice(
      "Run on", selection: hostSelection, options: options, identifier: "automation-host")
  }

  var hostSelection: NativeValue<String> {
    NativeValue(
      get: { draft.runsInSandbox ? Self.sandboxTag : draft.hostID },
      set: { tag in
        var updated = draft
        if tag == Self.sandboxTag {
          updated.runsInSandbox = true
          updated.hostID = ""
          updated.workspace = ""
        } else {
          updated.runsInSandbox = false
          updated.hostID = tag
        }
        if draft.hostID != updated.hostID || updated.runsInSandbox { updated.baseBranch = nil }
        draft = updated
      })
  }

  var offersPermissions: Bool {
    guard let options = context.overrides else { return false }
    return !options.permissionModes.isEmpty || !draft.permissionMode.isEmpty
  }

  func runSettings(in environment: NativeViewContext) -> NativeView {
    let section = environment.formSection(views: [hostPicker(in: environment)])
    section.append(
      picker(
        "Agent", identifier: "automation-agent", selection: $draft.agentID,
        options: context.agents, empty: draft.agentID.isEmpty ? "Choose an agent" : nil,
        in: environment))
    if offersPermissions {
      section.append(
        picker(
          "Permissions", identifier: "automation-permission-mode", selection: $draft.permissionMode,
          options: context.overrides?.permissionModes ?? [], empty: "Default permissions",
          in: environment))
    }
    if let blocker = context.blocker {
      section.append(environment.formDetail(blocker, color: .systemRed).named("automation-blocker"))
    }
    if let hostNote { section.append(environment.formDetail(hostNote)) }
    if let note = context.agentNote { section.append(environment.formDetail(note)) }
    return section
  }

  func picker(
    _ title: String, identifier: String, selection: NativeValue<String>,
    options: [AutomationOption], empty: String? = "Default", in environment: NativeViewContext
  ) -> NativeView {
    var items = options.map { ($0.id, $0.name) }
    if let empty { items.insert(("", empty), at: 0) }
    let current = selection.value
    if !current.isEmpty, !options.contains(where: { $0.id == current }) {
      items.append((current, current))
    }
    return environment.formChoice(
      title, selection: selection, options: items, identifier: identifier)
  }

  /// The id is stable as controls above an editor appear or disappear.
  struct AdvancedRow: Identifiable {
    let id: String
    let label: String?
    let build: @MainActor (NativeViewContext) -> NativeView

    init(
      _ id: String, _ label: String?, build: @escaping @MainActor (NativeViewContext) -> NativeView
    ) {
      self.id = id
      self.label = label
      self.build = build
    }
  }

  func advancedRows() -> [AdvancedRow] {
    var rows = overrideRows
    if context.supportsSessionModes, !isTrigger, draft.sourceSessionID == nil {
      rows.append(
        AdvancedRow("session", "Session continuity") { sessionPicker(task: false, in: $0) })
    }
    if draft.trigger != nil, !context.isEditing {
      rows.append(
        AdvancedRow("task-session", "Session continuity") { sessionPicker(task: true, in: $0) })
    }
    if context.isEditing, draft.continuesSession, context.hasContinuingSession {
      let title = "Start a new session on the next run"
      rows.append(
        AdvancedRow("reset", title) {
          ContentToggle(
            title, isOn: $draft.startNewSession, identifier: "automation-start-new-session", in: $0)
        })
    }
    if !context.mcpServices.isEmpty {
      rows.append(AdvancedRow("mcp", "MCP services") { mcpMenu(in: $0) })
    }
    if scheduleInAdvanced {
      rows.append(
        AdvancedRow("schedule", nil) {
          AutomationScheduleRows(draft: $draft, context: context).makeView(in: $0)
        })
    }
    if !isTrigger, draft.schedule != nil {
      rows.append(
        AdvancedRow("ends", "Ends") {
          ScheduleEndFields(
            choice: scheduleBinding, anchoredScheduling: context.anchoredScheduling, inline: true
          )
          .makeView(in: $0)
        })
    }
    rows += workspaceRows
    rows.append(AdvancedRow("cost", "Cost limit per run (USD)") { costField(in: $0) })
    return rows + workerRows
  }

  private var workspaceRows: [AdvancedRow] {
    var rows: [AdvancedRow] = []
    if !draft.runsInSandbox {
      rows.append(
        AdvancedRow("workspace", "Workspace") { environment in
          let field = AutomationWorkspaceField(draft: $draft, browse: context.browseWorkspace)
          return ContentPair(
            contentLabel("Workspace", font: environment.font(.body)),
            field.makeView(in: environment))
        })
    }
    if AutomationWorktreeRow.shows(draft, check: context.worktreeCheck) {
      rows.append(
        AdvancedRow("worktree", nil) {
          AutomationWorktreeRow(draft: $draft, check: context.worktreeCheck).makeView(in: $0)
        })
    }
    if context.supportsProjects {
      rows.append(
        AdvancedRow("project", "Project") { environment in
          let menu = AutomationProjectMenu(draft: $draft, projects: context.projects).makeView(
            in: environment)
          return ContentPair(contentLabel("Project", font: environment.font(.body)), menu)
        })
    }
    return rows
  }

  private var overrideRows: [AdvancedRow] {
    guard let options = context.overrides else { return [] }
    var rows: [AdvancedRow] = []
    if options.takesModel || !options.models.isEmpty || !draft.model.isEmpty {
      rows.append(
        AdvancedRow("model", "Model") {
          picker(
            "Model", identifier: "automation-model", selection: $draft.model,
            options: options.models, in: $0)
        })
    }
    if !options.efforts.isEmpty || !draft.effort.isEmpty {
      rows.append(
        AdvancedRow("effort", "Effort") {
          picker(
            "Effort", identifier: "automation-effort", selection: $draft.effort,
            options: options.efforts, in: $0)
        })
    }
    return rows
  }

  private func sessionPicker(task: Bool, in environment: NativeViewContext) -> NativeView {
    let shared =
      task
      ? NativeValue(
        get: { draft.trigger?.taskSession ?? false }, set: { draft.trigger?.taskSession = $0 })
      : $draft.continuesSession
    let fixed = task ? context.workflowNeedsNewWorkers : context.workflowNeedsNewSessions
    let options =
      task
      ? [(false, "New session for each match"), (true, "One task session for all matches")]
      : [(false, "New session each run"), (true, "Continue one session")]
    let selection = fixed ? NativeValue<Bool>.constant(false) : shared
    return environment.setting(\.isEnabled, environment.isEnabled && !fixed).formChoice(
      "Session continuity", selection: selection, options: options,
      identifier: task ? "automation-trigger-session-mode" : "automation-session-mode")
  }

  private func mcpMenu(in environment: NativeViewContext) -> NativeView {
    let offered = draft.mcpServices.filter { id in context.mcpServices.contains { $0.id == id } }
    let title = offered.isEmpty ? "No MCPs" : "MCPs · \(offered.count)"
    let menu = contentMenu(title, symbol: "powerplug", iconOnly: false, in: environment) {
      context.mcpServices.map { service in
        let title = service.isConnected ? service.title : "\(service.title) (Not signed in)"
        let selected = draft.mcpServices.contains(service.id)
        return .action(
          .init(
            title: title, symbol: selected ? "checkmark" : nil,
            identifier: "automation-mcp-\(service.id)"
          ) {
            draft.mcpServices.removeAll { $0 == service.id }
            if !selected { draft.mcpServices.append(service.id) }
          })
      }
    }
    menu.explain("Every run starts with these. Runs are unattended, so sign in to each one now.")
    return ContentPair(
      contentLabel("MCP services", font: environment.font(.body)),
      menu.named("automation-mcp-services"))
  }

  private func costField(in environment: NativeViewContext) -> NativeView {
    let label = "Cost limit per run (USD)"
    let field = ContentField("No limit", text: $draft.maxCost, in: environment)
    field.identifyEditor("automation-cost-limit")
    field.field.describeContent(label)
    field.field.explain(Self.costHelp)
    return ContentPair(
      contentLabel(label, font: environment.font(.body)), SizedContent(field, width: 128))
  }

  func advancedNotes(in environment: NativeViewContext) -> [NativeView] {
    var notes: [NativeView] = []
    if let problem = context.costLimitProblem {
      notes.append(
        environment.formDetail(problem, color: .systemRed).named("automation-cost-limit-problem"))
    }
    if let message = context.overrides?.catalogMessage {
      notes.append(environment.formDetail(message))
    }
    if let problem = context.mcpProblem {
      notes.append(environment.formDetail(problem, color: .systemRed))
    }
    if draft.runsInSandbox, let notice = context.sandboxNotice {
      notes.append(environment.formDetail(notice).named("automation-sandbox-notice"))
    }
    if scheduleInAdvanced, let problem = context.scheduleProblem {
      notes.append(
        environment.formDetail(problem, color: .systemRed).named("automation-schedule-problem"))
    }
    return notes
  }
}
