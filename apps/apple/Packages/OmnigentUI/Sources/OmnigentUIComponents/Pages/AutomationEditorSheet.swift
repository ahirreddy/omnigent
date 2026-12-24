import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Creates or edits an automation in the web dialog's order: the name as the title; for a new
/// one, the trigger type and its schedule; the instructions or a trigger's form; where it runs,
/// its agent and permissions; then the optional Advanced settings (model and effort, session
/// continuity, MCP services, the schedule's end, workspace, project and cost limit). Both
/// platforms draw it as a native form: a sheet with Cancel and Create at its bottom right on a
/// Mac, and with them in the bar on iOS.
public struct AutomationEditorSheet {
  @NativeValue var draft: AutomationDraftState
  let context: AutomationEditorContext
  let save: @MainActor () -> Void
  let cancel: @MainActor () -> Void

  /// Creates the sheet.
  /// - Parameters:
  ///   - draft: The fields.
  ///   - context: What the editor offers, server support and the save state.
  ///   - save: Save the fields.
  ///   - cancel: Close without saving.
  public init(
    draft: NativeValue<AutomationDraftState>, context: AutomationEditorContext,
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void
  ) {
    _draft = draft
    self.context = context
    self.save = save
    self.cancel = cancel
  }

  /// Builds the form for creating or editing an automation.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    AutomationEditorForm(self, in: context)
  }

  /// Updates the available choices and validation feedback in the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? AutomationEditorForm)?.show(self, in: context)
  }

  var title: String {
    if draft.sourceSessionID != nil, !context.isEditing {
      return "New automation from \u{201C}\(draft.sourceSessionTitle ?? "this session")\u{201D}"
    }
    return context.isEditing ? "Edit automation" : "New automation"
  }

  var saveTitle: String { context.isEditing ? "Save changes" : "Create" }

  /// Save follows ``saveBlockedReason``, so the button and what it says can't disagree.
  var canSave: Bool { !context.isSaving && saveBlockedReason == nil }

  /// Why Save is off: the first of ``saveBlockers``, which the disabled button explains.
  var saveBlockedReason: String? { saveBlockers.lazy.compactMap(\.self).first }

  /// What keeps Save off, in the form's order (web `submitBlockers`).
  var saveBlockers: [String?] {
    let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let prompt = draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let missingInstructions =
      draft.trigger != nil
      ? context.triggerPrompt.isEmpty : draft.sourceSessionID == nil && prompt.isEmpty
    return [
      name.isEmpty ? "Enter a name in the field at the top." : nil,
      showsTypeRow && !isTrigger ? context.scheduleProblem : nil,
      missingInstructions
        ? (draft.trigger == nil
          ? "Add instructions." : "Fill in the trigger\u{2019}s required fields and instructions.")
        : nil,
      isTrigger && context.triggerScheduleUnsupported ? "Use a supported schedule." : nil,
      context.blocker,
      draft.agentID.isEmpty ? "Pick an agent." : nil,
      context.mcpProblem,
      scheduleInAdvanced ? context.scheduleProblem : nil,
      context.costLimitProblem,
    ]
  }

  /// A trigger polls on the server's interval, so its schedule stays out of the form.
  var isTrigger: Bool { draft.trigger != nil || draft.isTrigger }

  /// A new automation chooses its trigger type and schedule first; an edit or a session copy
  /// keeps its type, and its schedule moves under Advanced settings, as the web's.
  var showsTypeRow: Bool { !context.isEditing && draft.sourceSessionID == nil }

  /// An edit's schedule sits under Advanced settings, as the web's.
  var scheduleInAdvanced: Bool { !isTrigger && !showsTypeRow }

  var workspaceWithoutHost: Bool {
    !draft.runsInSandbox && draft.hostID.isEmpty
      && !draft.workspace.trimmingCharacters(in: .whitespaces).isEmpty
  }

  /// A problem whose explanation or fix is under Advanced settings.
  var advancedNeedsAttention: Bool {
    context.costLimitProblem != nil || workspaceWithoutHost
      || (context.mcpProblem != nil && context.mcpProblem != Self.loadingMcp)
      || (scheduleInAdvanced && context.scheduleProblem != nil)
  }

  private static let loadingMcp = "Loading MCP services\u{2026}"

  /// The schedule button's text, or that it needs attention, as the web's.
  var scheduleSummary: String {
    if context.scheduleProblem != nil { return "Needs attention" }
    if draft.schedule == nil, let kept = draft.keptRule { return kept }
    return context.describe(scheduleBinding.wrappedValue)
  }

  var scheduleBinding: NativeValue<ScheduleChoice> {
    NativeValue(
      get: { draft.schedule ?? ScheduleChoice() },
      set: { draft.schedule = $0 })
  }

  var promptLabel: String {
    if draft.workflow != nil { return "Additional instructions (optional)" }
    if draft.sourceSessionID != nil { return "Additional instructions" }
    return "Instructions"
  }

  var promptPlaceholder: String {
    if draft.workflow != nil { return "Leave empty to run the workflow as saved." }
    return draft.sourceSessionID != nil
      ? "Optional. For example: Use this week\u{2019}s data."
      : "What should the agent do each run?"
  }
}

/// The trigger's form, the session a copy starts from, and what the type row says.
extension AutomationEditorSheet {
  var triggerBinding: NativeValue<AutomationTriggerDraft> {
    NativeValue(
      get: { draft.trigger ?? AutomationTriggerDraft(source: .jira) },
      set: { draft.trigger = $0 })
  }

  var usesTriggerMcp: NativeValue<Bool> {
    NativeValue(
      get: { context.triggerMcp.map { draft.mcpServices.contains($0.id) } ?? false },
      set: { uses in
        guard let id = context.triggerMcp?.id else { return }
        draft.mcpServices.removeAll { $0 == id }
        if uses { draft.mcpServices.append(id) }
      })
  }

  func editAsPrompt() {
    draft.prompt = context.triggerPrompt
    draft.trigger = nil
  }

  var showsTriggerForm: Bool { context.trigger != nil && draft.trigger != nil }

  func startsFrom(in environment: NativeViewContext) -> NativeView? {
    guard let title = draft.sourceSessionTitle, draft.sourceSessionID != nil else { return nil }
    let note =
      context.isEditing
      ? "Each run starts with a copy of this session’s history."
      : "Each run starts with a copy of this session’s history as of now."
    let name = contentLabel(title, font: environment.font(.body), color: environment.controlAccent)
    return environment.formSection(
      "Starts from",
      views: [
        name.named("automation-source-session"),
        environment.formDetail(note),
      ])
  }

  var triggersUnavailable: Bool {
    showsTypeRow && context.triggerTypes.isEmpty && draft.trigger == nil
  }
}

// MARK: - AutomationEditorControls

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
    if let source = draft.trigger?.source.id, !options.contains(where: { $0.0 == source }) {
      let name = context.trigger?.serviceName ?? ""
      options.append((source, name.isEmpty ? source : name))
    }
    let selection = NativeValue(
      get: { draft.trigger?.source.id ?? "schedule" },
      set: { id in
        guard id != (draft.trigger?.source.id ?? "schedule") else { return }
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

// MARK: - AutomationEditorForm

/// A draft can publish on each keystroke. Keep text fields, steppers and the active trigger
/// panel mounted while the available controls and validation notes change around them.
final class AutomationEditorForm: NativeSlot {
  private let source: NativeValue<AutomationEditorSheet>
  private let form: PageSheet
  private let draft: NativeValue<AutomationDraftState>
  private let advanced: NativeValue<Bool>
  private let attention = NativeObservation()
  private let structure = NativeObservation()
  private let name: NativeView
  private let schedule: NativeStack
  private let options: NativeStack
  private let optionsHeading: NativeView
  private var prepared: [String: Prepared] = [:]

  init(_ input: AutomationEditorSheet, showsAdvanced: Bool = false, in context: NativeViewContext) {
    advanced = .local(showsAdvanced)
    let source = NativeValue.local(input)
    let draft = NativeValue(get: { source.value.draft }, set: { source.value.draft = $0 })
    self.source = source
    self.draft = draft
    form = PageSheet(
      input.title, action: input.saveTitle, identifier: "automation-save", in: context,
      cancel: { source.value.cancel() },
      submit: {
        if source.value.canSave { source.value.save() }
      })
    let field = ContentField("Name your automation", text: draft.name, in: context)
    field.identifyEditor("automation-name")
    field.field.describeContent("Name")
    name = context.formSection(views: [field])
    schedule = context.formSection()
    options = context.formSection()
    optionsHeading = Self.disclosure(advanced, in: context)
    super.init(frame: .zero)
    content = form
    form.validate {
      let model = source.value
      return .init(
        enabled: model.canSave, busy: model.context.isSaving, reason: model.saveBlockedReason)
    }
    attention.bind {
      source.value.advancedNeedsAttention
    } update: { [advanced] needsAttention in
      if needsAttention { advanced.value = true }
    }
    observe(in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: AutomationEditorSheet, in context: NativeViewContext) {
    source.value = next
    observe(in: context)
  }

  private func observe(in context: NativeViewContext) {
    structure.bind { [draft, advanced] in
      Structure(draft: draft.value, advanced: advanced.value)
    } update: { [weak self] _ in
      self?.render(in: context)
    }
  }

  /// Edits to free text only affect validation. Their own controls observe them directly.
  private struct Structure: Equatable {
    var draft: AutomationDraftState
    let advanced: Bool
    let hasWorkspace: Bool
    let hasSchedule: Bool

    init(draft: AutomationDraftState, advanced: Bool) {
      self.draft = draft
      self.advanced = advanced
      self.hasWorkspace = !draft.workspace.isEmpty
      self.hasSchedule = draft.schedule != nil
      self.draft.name = ""
      self.draft.prompt = ""
      self.draft.maxCost = ""
      self.draft.workspace = ""
      self.draft.schedule = nil
      self.draft.trigger?.scope = ""
      self.draft.trigger?.instructions = ""
      self.draft.trigger?.conditions = []
      self.draft.trigger?.conditionIDs = []
      self.draft.trigger?.target = nil
    }
  }

  private func render(in context: NativeViewContext) {
    let value = source.value
    let model = AutomationEditorSheet(
      draft: draft, context: value.context, save: value.save, cancel: value.cancel)
    var sections: [NativeView] = [name]
    if let from = model.startsFrom(in: context) { sections.append(from) }
    if model.showsTypeRow { sections.append(typeAndSchedule(model, in: context)) }
    if model.isTrigger, model.context.triggerScheduleUnsupported {
      sections.append(context.formSection(views: [model.triggerScheduleReplacement(in: context)]))
    }
    if let template = model.context.trigger, model.draft.trigger != nil {
      let trigger = control("trigger", key: .trigger(template)) {
        AutomationTriggerFields(editor: source, trigger: model.triggerBinding, template: template)
          .makeView(in: context)
      }
      sections.append(trigger)
    } else {
      prepared["trigger"] = nil
      if model.showsWorkflowField { sections.append(model.workflowField.makeView(in: context)) }
      if model.draft.showsInstructions {
        let prompt = control("prompt", key: .prompt(model.promptLabel)) {
          let field = ContentField(
            model.promptPlaceholder, text: draft.prompt, lines: 6...12, in: context)
          field.identifyEditor("automation-prompt")
          return context.formSection(model.promptLabel, views: [field])
        }
        sections.append(prompt)
      }
    }
    sections.append(model.runSettings(in: context))
    sections.append(advancedSection(model, in: context))
    if let message = model.context.error {
      let error = AutomationErrorBanner(message: message).makeView(in: context)
      sections.append(error.named("automation-error"))
    }
    form.fields.setViews(sections)
  }

  private func typeAndSchedule(_ model: AutomationEditorSheet, in context: NativeViewContext)
    -> NativeView
  {
    var rows: [NativeView] = [model.triggerTypePicker(in: context)]
    if !model.isTrigger {
      rows.append(
        control("schedule", key: .schedule(ScheduleOptions(model))) {
          AutomationScheduleRows(draft: draft, context: model.context).makeView(in: context)
        })
    }
    if model.triggersUnavailable {
      rows.append(context.formDetail("Integration triggers aren’t available on this server."))
    }
    if !model.isTrigger {
      if let problem = model.context.scheduleProblem {
        rows.append(
          context.formDetail(problem, color: .systemRed).named("automation-schedule-problem"))
      } else {
        rows.append(
          ObservedContent(
            reading: { model.scheduleSummary },
            render: { summary in
              context.formDetail(summary).named("automation-schedule-summary")
            }))
      }
    }
    schedule.setViews(rows)
    return schedule
  }

  private static func disclosure(_ expanded: NativeValue<Bool>, in context: NativeViewContext)
    -> NativeView
  {
    ObservedContent(
      reading: { expanded.value },
      render: { shown in
        let button = ContentAction(
          "Advanced settings (optional)", symbol: shown ? "chevron.down" : "chevron.forward",
          in: context
        ) { expanded.value.toggle() }
        #if os(macOS)
          button.alignment = .natural
          button.setAccessibilityValue(shown ? "Expanded" : "Collapsed")
        #else
          button.contentHorizontalAlignment = .leading
          button.accessibilityValue = shown ? "Expanded" : "Collapsed"
        #endif
        return button.named("automation-advanced")
      })
  }

  private func advancedSection(_ model: AutomationEditorSheet, in context: NativeViewContext)
    -> NativeView
  {
    var views: [NativeView] = [optionsHeading]
    if advanced.value {
      for row in model.advancedRows() {
        let view = control(row.id, key: retentionKey(row.id, model: model)) {
          let body = row.build(context)
          guard row.label != nil else { return body }
          return NativeSlot(content: body).named("automation-advanced-\(row.id)")
        }
        views.append(view)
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
      anchored = model.context.anchoredScheduling
      minutes = model.context.minuteRange
      offersMinutes = model.context.offersMinutes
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

  private struct Prepared {
    let key: Key
    let view: NativeView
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
    prepared[id] = Prepared(key: key, view: view)
    return view
  }
}
