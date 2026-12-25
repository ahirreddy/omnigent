import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Sheet for creating or editing a scheduled or trigger-backed automation.
public struct AutomationEditorSheet {
  @NativeValue var draft: AutomationDraftState
  let context: AutomationEditorContext
  let save: @MainActor () -> Void
  let cancel: @MainActor () -> Void
  /// Creates the sheet for editing or creating an automation.
  public init(
    draft: NativeValue<AutomationDraftState>, context: AutomationEditorContext,
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void
  ) { (_draft, self.context, self.save, self.cancel) = (draft, context, save, cancel) }
  /// Builds the form for creating or editing an automation.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    AutomationEditorForm(self, in: context)
  }
  /// Updates the available choices and validation feedback in the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? AutomationEditorForm)?.show(self, in: context)
  }
  static let sandboxTag = "\u{0}sandbox"
  private static let loadingMcp = "Loading MCP services\u{2026}"
  static let costHelp =
    "Each run gets a fresh budget, including when continuing an existing session: its recorded spend at the start of the run plus this amount. Reaching that threshold blocks further model requests and tool calls, but an in-progress response can overshoot it. Leave blank for no automation cost limit. Changes apply to future runs."
  var title: String {
    if draft.sourceSessionID != nil, !context.isEditing {
      return "New automation from \u{201C}\(draft.sourceSessionTitle ?? "this session")\u{201D}"
    }
    return context.isEditing ? "Edit automation" : "New automation"
  }
  var saveTitle: String { context.isEditing ? "Save changes" : "Create" }
  var canSave: Bool { !context.isSaving && saveBlockedReason == nil }
  var saveBlockedReason: String? { saveBlockers.lazy.compactMap(\.self).first }
  var isTrigger: Bool { draft.trigger != nil || draft.isTrigger }
  var showsTypeRow: Bool { !context.isEditing && draft.sourceSessionID == nil }
  var scheduleInAdvanced: Bool { !isTrigger && !showsTypeRow }
  var triggersUnavailable: Bool {
    showsTypeRow && context.triggerTypes.isEmpty && draft.trigger == nil
  }
  var workspaceWithoutHost: Bool {
    !draft.runsInSandbox && draft.hostID.isEmpty && !draft.workspace.trimmedSpaces.isEmpty
  }
  var advancedNeedsAttention: Bool {
    context.costLimitProblem != nil || workspaceWithoutHost
      || (context.mcpProblem != nil && context.mcpProblem != Self.loadingMcp)
      || (scheduleInAdvanced && context.scheduleProblem != nil)
  }
  var scheduleSummary: String {
    if context.scheduleProblem != nil { return "Needs attention" }
    if draft.schedule == nil, let kept = draft.keptRule { return kept }
    return context.describe(scheduleBinding.wrappedValue)
  }
  var scheduleBinding: NativeValue<ScheduleChoice> {
    NativeValue({ draft.schedule ?? ScheduleChoice() }, { draft.schedule = $0 })
  }
  var promptLabel: String {
    draft.workflow != nil
      ? "Additional instructions (optional)"
      : (draft.sourceSessionID != nil ? "Additional instructions" : "Instructions")
  }
  var promptPlaceholder: String {
    draft.workflow != nil
      ? "Leave empty to run the workflow as saved."
      : (draft.sourceSessionID != nil
        ? "Optional. For example: Use this week\u{2019}s data."
        : "What should the agent do each run?")
  }
  var triggerBinding: NativeValue<AutomationTriggerDraft> {
    NativeValue({ draft.trigger ?? AutomationTriggerDraft(source: .jira) }, { draft.trigger = $0 })
  }
  var usesTriggerMcp: NativeValue<Bool> {
    NativeValue(
      { context.triggerMcp.map { draft.mcpServices.contains($0.id) } ?? false },
      { uses in
        guard let id = context.triggerMcp?.id else { return }
        draft.mcpServices.removeAll { $0 == id }
        if uses { draft.mcpServices.append(id) }
      })
  }
  var saveBlockers: [String?] {
    let missing =
      draft.trigger != nil
      ? context.triggerPrompt.isEmpty : draft.sourceSessionID == nil && draft.prompt.trimmed.isEmpty
    return [
      draft.name.trimmed.isEmpty ? "Enter a name in the field at the top." : nil,
      showsTypeRow && !isTrigger ? context.scheduleProblem : nil,
      missing
        ? (draft.trigger == nil
          ? "Add instructions." : "Fill in the trigger\u{2019}s required fields and instructions.")
        : nil,
      isTrigger && context.triggerScheduleUnsupported ? "Use a supported schedule." : nil,
      context.blocker, draft.agentID.isEmpty ? "Pick an agent." : nil, context.mcpProblem,
      scheduleInAdvanced ? context.scheduleProblem : nil, context.costLimitProblem,
    ]
  }
  func editAsPrompt() { (draft.prompt, draft.trigger) = (context.triggerPrompt, nil) }
  func startsFrom(in env: NativeViewContext) -> NativeView? {
    guard let title = draft.sourceSessionTitle, draft.sourceSessionID != nil else { return nil }
    let note =
      context.isEditing
      ? "Each run starts with a copy of this session’s history."
      : "Each run starts with a copy of this session’s history as of now."
    return env.cardSection(
      "Starts from",
      [
        env.text(title, color: env.controlAccent).named("automation-source-session"),
        env.formDetail(note),
      ])
  }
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
  func triggerTypePicker(in env: NativeViewContext) -> NativeView {
    var options = [("schedule", "Schedule")] + context.triggerTypes.map { ($0.id, $0.name) }
    if let source = draft.trigger?.source.id, !options.contains(where: { $0.0 == source }) {
      let name = context.trigger?.serviceName ?? ""
      options.append((source, name.isEmpty ? source : name))
    }
    let selection = NativeValue(
      { draft.trigger?.source.id ?? "schedule" },
      { id in
        guard id != (draft.trigger?.source.id ?? "schedule") else { return }
        context.switchTriggerType?(id == "schedule" ? nil : id)
      })
    let enabled = env.isEnabled && context.switchTriggerType != nil && !context.isSaving
    return env.setting(\.isEnabled, enabled).formChoice(
      "Trigger type", selection: selection, options: options, identifier: "automation-trigger-type")
  }
  func triggerScheduleReplacement(in env: NativeViewContext) -> NativeView {
    let note = env.text(
      "This automation’s saved schedule isn’t supported by the current run setup.", style: .callout)
    guard let replace = context.useSupportedTriggerSchedule else { return note }
    return ContentPair(
      note,
      env.button(
        "Use supported schedule", id: "automation-trigger-schedule-replacement", action: replace))
  }
  private func hostPicker(in env: NativeViewContext) -> NativeView {
    var options: [(String, String)] = []
    if draft.hostID.isEmpty, !draft.runsInSandbox {
      options.append(("", context.isEditing ? "Most recently active host" : "Pick a host"))
    }
    if let sandbox = context.sandboxLabel ?? (draft.runsInSandbox ? "New Sandbox" : nil) {
      options.append((Self.sandboxTag, sandbox))
    }
    options += context.hosts.map { ($0.id, $0.name) }
    if !draft.hostID.isEmpty, !context.hosts.contains(where: { $0.id == draft.hostID }) {
      options.append((draft.hostID, draft.hostID))
    }
    let hostSelection = NativeValue(
      { draft.runsInSandbox ? Self.sandboxTag : draft.hostID },
      { tag in
        var updated = draft
        if tag == Self.sandboxTag {
          (updated.runsInSandbox, updated.hostID, updated.workspace) = (true, "", "")
        } else {
          (updated.runsInSandbox, updated.hostID) = (false, tag)
        }
        if draft.hostID != updated.hostID || updated.runsInSandbox { updated.baseBranch = nil }
        draft = updated
      })
    return env.formChoice(
      "Run on", selection: hostSelection, options: options, identifier: "automation-host")
  }
  func runSettings(in env: NativeViewContext) -> NativeView {
    let perms = context.overrides.flatMap { options -> NativeView? in
      guard !options.permissionModes.isEmpty || !draft.permissionMode.isEmpty else { return nil }
      return picker(
        "Permissions", identifier: "automation-permission-mode", selection: $draft.permissionMode,
        options: options.permissionModes, empty: "Default permissions", in: env)
    }
    return env.cardSection([
      hostPicker(in: env),
      picker(
        "Agent", identifier: "automation-agent", selection: $draft.agentID, options: context.agents,
        empty: draft.agentID.isEmpty ? "Choose an agent" : nil, in: env), perms,
      context.blocker.map { env.errDetail($0).named("automation-blocker") },
      hostNote.map { env.formDetail($0) }, context.agentNote.map { env.formDetail($0) },
    ])
  }
  func picker(
    _ title: String, identifier: String, selection: NativeValue<String>,
    options: [AutomationOption], empty: String? = "Default", in env: NativeViewContext
  ) -> NativeView {
    var items = options.map { ($0.id, $0.name) }
    if let empty { items.insert(("", empty), at: 0) }
    let current = selection.value
    if !current.isEmpty, !options.contains(where: { $0.id == current }) {
      items.append((current, current))
    }
    return env.formChoice(title, selection: selection, options: items, identifier: identifier)
  }
  struct AdvancedRow {
    let id: String
    var wrap = true
    let build: @MainActor (NativeViewContext) -> NativeView
  }
  func appendOverridePickers(
    to rows: inout [AdvancedRow], options: AutomationOverrideOptions, model: NativeValue<String>,
    effort: NativeValue<String>, prefix: String = ""
  ) {
    if options.takesModel || !options.models.isEmpty || !model.value.isEmpty {
      rows.append(
        AdvancedRow(id: "\(prefix)model") {
          picker(
            "Model", identifier: "automation-\(prefix)model", selection: model,
            options: options.models, in: $0)
        })
    }
    if !options.efforts.isEmpty || !effort.value.isEmpty {
      rows.append(
        AdvancedRow(id: "\(prefix)effort") {
          picker(
            "Effort", identifier: "automation-\(prefix)effort", selection: effort,
            options: options.efforts, in: $0)
        })
    }
  }
  func advancedRows() -> [AdvancedRow] {
    var rows: [AdvancedRow] = []
    if let options = context.overrides {
      appendOverridePickers(to: &rows, options: options, model: $draft.model, effort: $draft.effort)
    }
    if context.supportsSessionModes, !isTrigger, draft.sourceSessionID == nil {
      rows.append(AdvancedRow(id: "session") { sessionPicker(task: false, in: $0) })
    }
    if draft.trigger != nil, !context.isEditing {
      rows.append(AdvancedRow(id: "task-session") { sessionPicker(task: true, in: $0) })
    }
    if context.isEditing, draft.continuesSession, context.hasContinuingSession {
      rows.append(
        AdvancedRow(id: "reset") {
          ContentToggle(
            "Start a new session on the next run", isOn: $draft.startNewSession,
            identifier: "automation-start-new-session", in: $0)
        })
    }
    if !context.mcpServices.isEmpty { rows.append(AdvancedRow(id: "mcp") { mcpMenu(in: $0) }) }
    if scheduleInAdvanced {
      rows.append(
        AdvancedRow(id: "schedule", wrap: false) {
          AutomationScheduleRows(draft: $draft, context: context).makeView(in: $0)
        })
    }
    if !isTrigger, draft.schedule != nil {
      rows.append(
        AdvancedRow(id: "ends") {
          ScheduleEndFields(
            choice: scheduleBinding, anchoredScheduling: context.anchoredScheduling, inline: true
          ).makeView(in: $0)
        })
    }
    if !draft.runsInSandbox {
      rows.append(
        AdvancedRow(id: "workspace") { $0.labeledPair("Workspace", workspaceField(in: $0)) })
    }
    if showsWorktreeRow {
      rows.append(AdvancedRow(id: "worktree", wrap: false) { worktreeRow(in: $0) })
    }
    if context.supportsProjects {
      rows.append(AdvancedRow(id: "project") { $0.labeledPair("Project", projectMenu(in: $0)) })
    }
    rows.append(AdvancedRow(id: "cost") { costField(in: $0) })
    return rows + workerRows
  }
  private func sessionPicker(task: Bool, in env: NativeViewContext) -> NativeView {
    let shared =
      task
      ? NativeValue({ draft.trigger?.taskSession ?? false }, { draft.trigger?.taskSession = $0 })
      : $draft.continuesSession
    let fixed = task ? context.workflowNeedsNewWorkers : context.workflowNeedsNewSessions
    let options =
      task
      ? [(false, "New session for each match"), (true, "One task session for all matches")]
      : [(false, "New session each run"), (true, "Continue one session")]
    return env.setting(\.isEnabled, env.isEnabled && !fixed).formChoice(
      "Session continuity", selection: fixed ? .constant(false) : shared, options: options,
      identifier: task ? "automation-trigger-session-mode" : "automation-session-mode")
  }
  private func mcpMenu(in env: NativeViewContext) -> NativeView {
    let offered = draft.mcpServices.filter { id in context.mcpServices.contains { $0.id == id } }
    let title = offered.isEmpty ? "No MCPs" : "MCPs · \(offered.count)"
    let menu = contentMenu(title, symbol: "powerplug", iconOnly: false, in: env) {
      context.mcpServices.map { service in
        let selected = draft.mcpServices.contains(service.id)
        return .item(
          service.isConnected ? service.title : "\(service.title) (Not signed in)",
          symbol: selected ? "checkmark" : nil, id: "automation-mcp-\(service.id)"
        ) {
          draft.mcpServices.removeAll { $0 == service.id }
          if !selected { draft.mcpServices.append(service.id) }
        }
      }
    }
    menu.explain("Every run starts with these. Runs are unattended, so sign in to each one now.")
    return env.labeledPair("MCP services", menu.named("automation-mcp-services"))
  }
  private func costField(in env: NativeViewContext) -> NativeView {
    let label = "Cost limit per run (USD)"
    let field = env.textField(
      "No limit", text: $draft.maxCost, id: "automation-cost-limit", label: label)
    field.field.explain(Self.costHelp)
    return env.labeledPair(label, SizedContent(field, width: 128))
  }
  func advancedNotes(in env: NativeViewContext) -> [NativeView] {
    [
      context.costLimitProblem.map { env.errDetail($0).named("automation-cost-limit-problem") },
      context.overrides?.catalogMessage.map { env.formDetail($0) },
      context.mcpProblem.map { env.errDetail($0) },
      draft.runsInSandbox
        ? context.sandboxNotice.map { env.formDetail($0).named("automation-sandbox-notice") } : nil,
      scheduleInAdvanced
        ? context.scheduleProblem.map {
          env.errDetail($0).named("automation-schedule-problem")
        } : nil,
    ].compactMap(\.self)
  }
  private func projectMenu(in env: NativeViewContext) -> NativeView {
    ObservedContent(
      {
        draft.projectID.isEmpty
          ? (draft.projectName ?? "No project")
          : (context.projects.first { $0.id == draft.projectID }?.name ?? "Project unavailable")
      },
      { name in
        contentMenu(name, symbol: "chevron.up.chevron.down", iconOnly: false, in: env) {
          projectEntries(in: env)
        }.named("automation-project")
      })
  }
  private func projectEntries(in env: NativeViewContext) -> [TabMenuEntry] {
    let projects = context.projects
    let none = draft.projectID.isEmpty && draft.projectName == nil
    var items: [TabMenuEntry] = [
      .item("No project", symbol: none ? "checkmark" : nil) {
        (draft.projectID, draft.projectName) = ("", nil)
      }
    ]
    if !projects.isEmpty { items.append(.divider) }
    items += projects.map { project in
      let selected =
        draft.projectID.isEmpty ? project.name == draft.projectName : project.id == draft.projectID
      return .item(project.name, symbol: selected ? "checkmark" : nil) {
        (draft.projectID, draft.projectName) = (project.id, nil)
      }
    }
    if let name = draft.projectName, !projects.contains(where: { $0.name == name }) {
      items.append(
        .item(name, symbol: draft.projectID.isEmpty ? "checkmark" : nil) { draft.projectID = "" })
    }
    items += [
      .divider,
      .item("New Project…") {
        env.presentSheet("New Project", size: CGSize(width: 400, height: 220), showsDone: false) {
          sheet in
          let text = NativeValue.local("")
          let submit: @MainActor () -> Void = {
            let name = text.value.trimmed
            guard !name.isEmpty else { return }
            (draft.projectID, draft.projectName) = ("", name)
            sheet.dismiss()
          }
          let form = PageSheet(
            "New Project", action: "Create", identifier: "automation-project-create", in: sheet,
            cancel: sheet.dismiss, submit: submit)
          let field = sheet.textField("Name", text: text, focus: true)
          field.onSubmit = submit
          form.fields.set([
            field, sheet.formDetail("The project is made when you save the automation."),
          ])
          form.validate { .init(enabled: !text.value.trimmed.isEmpty) }
          return form
        }
      },
    ]
    return items
  }
  var showsWorkflowField: Bool {
    context.offersWorkflows && (!context.workflows.isEmpty || draft.workflow != nil)
  }
  func workflowSection(in env: NativeViewContext) -> NativeView {
    let row: NativeView
    if draft.workflowLocked, let workflow = draft.workflow {
      row = env.labeledPair("Workflow", contentCaption(workflow.name, symbol: "flowchart", in: env))
        .named("automation-workflow")
    } else {
      let options =
        draft.workflow.flatMap { chosen in
          context.workflows.contains(where: { $0.id == chosen.id })
            ? nil : [chosen] + context.workflows
        } ?? context.workflows
      let items: [(String?, String)] = [(nil, "No workflow")] + options.map { ($0.id, $0.name) }
      let choice = NativeValue<String?>(
        { draft.workflow?.id },
        { id in draft.workflow = id.flatMap { id in options.first { $0.id == id } } })
      row = env.formChoice(
        "Workflow", selection: choice, options: items, identifier: "automation-workflow")
    }
    return env.cardSection([
      row,
      draft.workflow != nil && !draft.showsInstructions
        ? env.formDetail("Each run follows this workflow as saved.").named(
          "automation-workflow-note") : nil,
    ])
  }
  var showsWorktreeRow: Bool {
    !draft.runsInSandbox && !draft.workspace.isEmpty
      && (context.worktreeCheck == .repository || draft.baseBranch != nil)
  }
  private func worktreeRow(in env: NativeViewContext) -> NativeView {
    if context.worktreeCheck == .repository {
      let isOn = NativeValue({ draft.baseBranch != nil }, { draft.baseBranch = $0 ? "HEAD" : nil })
      let help =
        draft.continuesSession
        ? "Creates a randomly named worktree from the repository\u{2019}s current HEAD when starting a session. Later runs reuse it."
        : "Creates a fresh randomly named worktree from the repository\u{2019}s current HEAD for each run."
      return vCol(
        Theme.Spacing.extraSmall,
        [
          ContentToggle(
            "Random worktree", isOn: isOn, identifier: "automation-random-worktree", in: env),
          env.formDetail(help),
        ])
    }
    return vCol(
      Theme.Spacing.extraSmall,
      [
        env.formDetail("Random worktree is enabled. \(context.worktreeCheck.status)"),
        env.button("Turn Off Random Worktree", id: "automation-random-worktree-off") {
          draft.baseBranch = nil
        },
      ])
  }
  private func workspaceField(in env: NativeViewContext) -> NativeView {
    let field = env.textField(
      "No workspace", text: $draft.workspace, id: "automation-workspace", label: "Workspace",
      verbatim: true)
    field.field.explain("An absolute path on the host. Empty runs in the host’s home directory.")
    let browseBtn = context.browseWorkspace.map { browse in
      env.button(
        "Browse…", style: .secondary,
        help: draft.hostID.isEmpty ? "Pick a host before pinning a workspace." : nil,
        id: "automation-workspace-browse", enabled: !draft.hostID.isEmpty
      ) {
        env.presentSheet("Workspace", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: draft.workspace.isEmpty ? nil : draft.workspace, load: browse,
            choose: { path in
              draft.workspace = path
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(in: sheet)
        }
      }
    }
    return WorkspaceSelection(
      NativeStack.spread(field, [browseBtn]), field: field, draft: $draft, in: env)
  }
}
private final class WorkspaceSelection: NativeSlot {
  private let observer = NativeObservation()
  init(
    _ content: NativeView, field: ContentField, draft: NativeValue<AutomationDraftState>,
    in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    self.content = content
    var previous = [draft.value.hostID, draft.value.workspace]
    observer.bind(
      { [draft.value.hostID, draft.value.workspace] },
      update: { path in
        field.setEditable(context.isEnabled && (!path[0].isEmpty || !path[1].isEmpty))
        guard previous != path else { return }
        previous = path
        if draft.value.baseBranch != nil { draft.value.baseBranch = nil }
      })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
final class AutomationEditorForm: NativeSlot {
  private let source: NativeValue<AutomationEditorSheet>
  private let form: PageSheet
  private let draft: NativeValue<AutomationDraftState>
  private let advanced: NativeValue<Bool>
  private let (attention, structure) = (NativeObservation(), NativeObservation())
  private let name: NativeView
  private let schedule: NativeStack
  private let options: NativeStack
  private let optionsHeading: NativeView
  private var prepared: [String: (key: Key, view: NativeView)] = [:]
  init(_ input: AutomationEditorSheet, showsAdvanced: Bool = false, in context: NativeViewContext) {
    advanced = .local(showsAdvanced)
    let source = NativeValue.local(input)
    let draft = NativeValue({ source.value.draft }, { source.value.draft = $0 })
    (self.source, self.draft) = (source, draft)
    form = PageSheet(
      input.title, action: input.saveTitle, identifier: "automation-save", in: context,
      cancel: { source.value.cancel() },
      submit: { if source.value.canSave { source.value.save() } })
    name = context.cardSection([
      context.textField(
        "Name your automation", text: draft.name, id: "automation-name", label: "Name")
    ])
    (schedule, options) = (context.formSection(), context.formSection())
    optionsHeading = ObservedContent(
      { [advanced] in advanced.value },
      { [advanced] shown in
        let button = context.disclosureToggle(
          "Advanced settings (optional)", expanded: shown, id: "automation-advanced"
        ) { advanced.value.toggle() }
        button.setLeadingAlignment()
        return button
      })
    super.init(frame: .zero)
    content = form
    form.validate {
      let model = source.value
      return .init(
        enabled: model.canSave, busy: model.context.isSaving, reason: model.saveBlockedReason)
    }
    attention.bind(
      { source.value.advancedNeedsAttention },
      update: { [advanced] in if $0 { advanced.value = true } })
    observe(in: context)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(_ next: AutomationEditorSheet, in context: NativeViewContext) {
    source.value = next
    observe(in: context)
  }
  private func observe(in context: NativeViewContext) {
    structure.bind(
      { [draft, advanced] in Structure(draft: draft.value, advanced: advanced.value) },
      update: { [weak self] _ in self?.render(in: context) })
  }
  private struct Structure: Equatable {
    var draft: AutomationDraftState
    let advanced: Bool
    let hasWorkspace: Bool
    let hasSchedule: Bool
    init(draft: AutomationDraftState, advanced: Bool) {
      (self.draft, self.advanced, hasWorkspace, hasSchedule) = (
        draft, advanced, !draft.workspace.isEmpty, draft.schedule != nil
      )
      (self.draft.name, self.draft.prompt, self.draft.maxCost) = ("", "", "")
      (self.draft.workspace, self.draft.schedule) = ("", nil)
      self.draft.trigger?.scope = ""
      self.draft.trigger?.instructions = ""
      self.draft.trigger?.target = nil
      self.draft.trigger?.conditions = []
      self.draft.trigger?.conditionIDs = []
    }
  }
  private func render(in context: NativeViewContext) {
    let value = source.value
    let model = AutomationEditorSheet(
      draft: draft, context: value.context, save: value.save, cancel: value.cancel)
    var sections: [NativeView?] = [
      name, model.startsFrom(in: context),
      model.showsTypeRow ? typeAndSchedule(model, in: context) : nil,
      model.isTrigger && model.context.triggerScheduleUnsupported
        ? context.cardSection([model.triggerScheduleReplacement(in: context)]) : nil,
    ]
    if let template = model.context.trigger, model.draft.trigger != nil {
      sections.append(
        control("trigger", key: .trigger(template)) {
          AutomationTriggerFields(editor: source, trigger: model.triggerBinding, template: template)
            .makeView(in: context)
        })
    } else {
      prepared["trigger"] = nil
      if model.showsWorkflowField { sections.append(model.workflowSection(in: context)) }
      if model.draft.showsInstructions {
        sections.append(
          control("prompt", key: .prompt(model.promptLabel)) {
            context.cardSection(
              model.promptLabel,
              [
                context.textField(
                  model.promptPlaceholder, text: draft.prompt, id: "automation-prompt",
                  lines: 6...12)
              ])
          })
      }
    }
    sections += [
      model.runSettings(in: context), advancedSection(model, in: context),
      model.context.error.map { context.errorBanner($0, id: "automation-error") },
    ]
    form.fields.set(sections)
  }
  private func typeAndSchedule(_ model: AutomationEditorSheet, in context: NativeViewContext)
    -> NativeView
  {
    let status: NativeView? =
      model.isTrigger
      ? nil
      : (model.context.scheduleProblem.map {
        context.errDetail($0).named("automation-schedule-problem")
      }
        ?? ObservedContent(
          { model.scheduleSummary }, { context.formDetail($0).named("automation-schedule-summary") }
        ))
    schedule.set([
      model.triggerTypePicker(in: context),
      !model.isTrigger
        ? control("schedule", key: .schedule(ScheduleOptions(model))) {
          AutomationScheduleRows(draft: draft, context: model.context).makeView(in: context)
        } : nil,
      model.triggersUnavailable
        ? context.formDetail("Integration triggers aren’t available on this server.") : nil,
      status,
    ])
    return schedule
  }
  private func advancedSection(_ model: AutomationEditorSheet, in context: NativeViewContext)
    -> NativeView
  {
    var views: [NativeView] = [optionsHeading]
    if advanced.value {
      views += model.advancedRows().map { row in
        control(row.id, key: retentionKey(row.id, model: model)) {
          let body = row.build(context)
          return row.wrap ? NativeSlot(content: body).named("automation-advanced-\(row.id)") : body
        }
      }
      views += model.advancedNotes(in: context)
    }
    options.setViews(views)
    return options
  }
  private struct ScheduleOptions: Equatable {
    let kept: String?
    let anchored: Bool
    let minutes: ClosedRange<Int>
    let offersMinutes: Bool
    let rules: Bool
    init(_ model: AutomationEditorSheet) {
      kept = model.draft.schedule == nil ? model.draft.keptRule : nil
      (anchored, minutes, offersMinutes) = (
        model.context.anchoredScheduling, model.context.minuteRange, model.context.offersMinutes
      )
      rules = model.context.ruleConversion != nil
    }
  }
  private enum Key: Equatable {
    case trigger(AutomationTriggerTemplate)
    case prompt(String)
    case schedule(ScheduleOptions)
    case ending(Bool)
    case workspace(String, Bool)
    case cost
  }
  private func retentionKey(_ id: String, model: AutomationEditorSheet) -> Key? {
    switch id {
    case "workspace": .workspace(model.draft.hostID, model.context.browseWorkspace != nil)
    case "schedule": .schedule(ScheduleOptions(model))
    case "ends": .ending(model.context.anchoredScheduling)
    case "cost": .cost
    default: nil
    }
  }
  private func control(_ id: String, key: Key?, build: () -> NativeView) -> NativeView {
    guard let key else { return build() }
    if let old = prepared[id], old.key == key { return old.view }
    let view = build()
    prepared[id] = (key, view)
    return view
  }
}
