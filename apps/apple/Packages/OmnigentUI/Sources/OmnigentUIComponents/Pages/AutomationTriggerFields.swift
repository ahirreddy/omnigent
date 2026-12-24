import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a trigger's form says, worded as the web's `TriggerTemplateFields`.
struct AutomationTriggerCopy {
  let template: AutomationTriggerTemplate
  let trigger: AutomationTriggerDraft

  /// The web's `MAX_SESSIONS_PER_RUN` and `OMNIGENT_ATTRIBUTION`.
  static let attribution =
    "Up to 10 matches per run; remaining matches wait for the next run \u{00B7} Posts include \u{201C}Sent with Omnigent\u{201D}."

  var event: TriggerEvent? { template.event(trigger.event) }

  /// The fields the event offers.
  var fields: [TriggerConditionField] {
    let hidden = event?.hiddenFields ?? []
    return template.fields.filter { !hidden.contains($0.id) }
  }

  /// The description's first sentence, shown beside the mark.
  var summary: String {
    let description = event?.description ?? ""
    guard let end = description.range(of: ". ") else { return description }
    return String(description[..<end.lowerBound]) + "."
  }

  /// The rest of the description, under the info button.
  var details: String {
    let description = event?.description ?? ""
    guard let end = description.range(of: ". ") else { return Self.attribution }
    return "\(description[end.upperBound...])\n\n\(Self.attribution)"
  }

  var scopeLabel: String { event?.scopeLabel ?? template.scopeLabel }

  var toolsWarning: String {
    let tools = template.toolsExample.isEmpty ? "access to the service" : template.toolsExample
    return
      "This only works if the agent has \(tools) where this task runs. Without one, each run stops and says so in its reply."
  }

  var sourceWarning: String {
    let action = event?.authorAction.isEmpty == false ? event?.authorAction ?? "" : "add an item"
    let links =
      trigger.linkBack && !template.serviceName.isEmpty
      ? " Links are posted with your \(template.serviceName) account." : ""
    return
      "Anyone who can \(action) may direct the agent using your tools and permissions. Only use trusted sources.\(links)"
  }

  var instructionsTooLong: Bool { trigger.instructions.utf16.count > template.maxInstructions }

  var tooLongMessage: String {
    let recipient =
      trigger.taskSession ? "message to the task session" : "session\u{2019}s first message"
    let hint = template.budgetHint.map { " \($0)" } ?? ""
    return
      "Keep instructions to \(template.maxInstructions.formatted()) characters or fewer so each \(recipient) has room for the item.\(hint)"
  }

  var instructionsLabel: String {
    trigger.taskSession ? "Instructions for the task session" : "Instructions for each session"
  }

  /// A row with no value, or a custom field with no name, can't render the prompt.
  var hasIncompleteCondition: Bool {
    trigger.conditions.contains { condition in
      let field = template.fields.first { $0.id == condition.field }
      let operation = field?.operators.first { $0.operator == condition.operator }
      let needsValue = operation?.isValueless != true
      let needsName = field?.namePlaceholder != nil
      return (needsValue && condition.value.trimmingCharacters(in: .whitespaces).isEmpty)
        || (needsName && (condition.name ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }
  }

  var targetMissing: Bool {
    guard let target = event?.target, target.required else { return false }
    return (trigger.target ?? "").trimmingCharacters(in: .whitespaces).isEmpty
  }
}

/// The trigger form's two panels, as the web's Trigger and Instructions tabs.
enum AutomationTriggerPanel: String, Hashable, CaseIterable, Identifiable {
  case trigger, instructions
  var id: Self { self }
}

/// What a trigger watches, as the first row of its form: the service's mark in its brand color,
/// the event's first sentence with the rest under an info button, and the tags saying what a run
/// needs (the service's MCP) and what to trust.
struct AutomationTriggerHeader {
  let copy: AutomationTriggerCopy
  let source: String
  var mcp: AutomationMcpOption?
  @NativeValue var usesMcp: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let logo = contentIcon(
      copy.template.systemImage, size: 22, color: AutomationStyle.brandColor(source))
    let text = contentLabel(copy.summary, font: context.font(.body)).named(
      "automation-trigger-description")
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .start)
    line.append(text, share: 1)
    line.append(details(in: context))
    let warning = tag(
      "Untrusted source", symbol: "exclamationmark.triangle.fill",
      message: copy.sourceWarning, tint: .warning, in: context)
    let tags = FlowLayout(
      spacing: Theme.Spacing.small,
      views: [
        mcpTag(in: context), warning.named("automation-trigger-untrusted"),
      ])
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
    header.append(logo, fixed: 32)
    header.append(NativeStack(spacing: Theme.Spacing.small, views: [line, tags]), share: 1)
    return header
  }

  private func details(in context: NativeViewContext) -> NativeView {
    let popover = PullRequestPopover()
    let button = ContentAction(
      "More trigger details", symbol: "info.circle", iconOnly: true, in: context
    ) {}
    button.explain(copy.details)
    button.invoke = { [weak button] in
      guard let button else { return }
      let info = contentLabel(copy.details, font: context.font(.callout))
      let stack = NativeStack(insets: .init(Theme.Spacing.medium), views: [info])
      let size = CGSize(width: 300, height: min(400, stack.contentSizeThatFits(width: 300).height))
      popover.present(
        NativeScrollPane(content: stack), size: size, from: button, compact: true, in: context)
    }
    return button.named("automation-trigger-details")
  }

  private func tag(
    _ label: String, symbol: String, message: String, tint: ThemeColor,
    in context: NativeViewContext
  ) -> NativeView {
    let pill = inspectorBadge(label, symbol: symbol, tint: tint, in: context)
    pill.explain(message)
    pill.describeContent("\(label): \(message)")
    return pill
  }

  private func mcpTag(in context: NativeViewContext) -> NativeView {
    guard let mcp else {
      return tag(
        "MCP required", symbol: "info.circle", message: copy.toolsWarning, tint: .secondary,
        in: context
      )
      .named("automation-trigger-tools")
    }
    if usesMcp {
      return tag(
        "Uses \(mcp.title) MCP", symbol: "checkmark.circle.fill",
        message: "Every run, and each session it starts, uses your \(mcp.title) MCP service.",
        tint: .success, in: context
      ).named("automation-trigger-mcp")
    }
    let button = ContentAction("Add \(mcp.title) MCP", symbol: "powerplug", in: context) {
      usesMcp = true
    }
    button.isEnabled = context.isEnabled && mcp.isConnected
    button.explain(
      mcp.isConnected
        ? "Runs only work if the agent can reach \(mcp.title). Add your \(mcp.title) MCP service, or give the agent its tools another way."
        : "Sign in to \(mcp.title) in Settings to add it.")
    return button.pageButton().named("automation-trigger-mcp")
  }
}

// MARK: - AutomationTriggerForm

/// A trigger's event, filters and link-back, with a separate instructions panel.
struct AutomationTriggerFields {
  @NativeValue var editor: AutomationEditorSheet
  @NativeValue var trigger: AutomationTriggerDraft
  let template: AutomationTriggerTemplate
  private let panel = NativeValue.local(AutomationTriggerPanel.trigger)
  private let preview = NativeValue.local(false)

  private var copy: AutomationTriggerCopy {
    AutomationTriggerCopy(template: template, trigger: trigger)
  }

  private var instructionsTooLong: Bool {
    editor.draft.showsInstructions && copy.instructionsTooLong
  }

  private var instructionTitle: String {
    if trigger.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      editor.draft.workflow == nil
    {
      return "Instructions *"
    }
    return instructionsTooLong ? "Instructions ⚠" : "Instructions"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let tabs = ObservedContent(
      reading: { instructionTitle },
      render: { title in
        let index = NativeValue<Int>(
          get: { panel.value == .trigger ? 0 : 1 },
          set: {
            panel.value = $0 == 0 ? .trigger : .instructions
          })
        let selector = ContentSegments(
          "Trigger setup", labels: ["Trigger", title], selection: index, in: context)
        selector.content?.identify("automation-trigger-tabs")
        return selector
      })
    let warning = ObservedContent(
      reading: { instructionsTooLong && panel.value != .instructions },
      render: { needed in
        guard needed else { return nil }
        let note = context.formDetail(copy.tooLongMessage, color: .systemRed)
        let edit = ContentAction("Edit instructions", in: context) { panel.value = .instructions }
        return ContentPair(note, edit).named("automation-trigger-too-long-notice")
      })
    let contents = ObservedContent(
      reading: { panel.value },
      render: { selected in
        switch selected {
        case .trigger:
          return ObservedContent(
            reading: { trigger.event }, render: { _ in triggerSection(in: context) })
        case .instructions: return instructions(in: context)
        }
      })
    return NativeStack(spacing: Theme.Spacing.medium, views: [tabs, warning, contents])
  }

  private func triggerSection(in context: NativeViewContext) -> NativeView {
    let header = ObservedContent(
      reading: { Header(copy: copy, editor: editor) },
      render: { _ in
        AutomationTriggerHeader(
          copy: copy, source: trigger.source.id, mcp: editor.context.triggerMcp,
          usesMcp: editor.usesTriggerMcp
        ).makeView(in: context)
      })
    let body = context.formSection(views: [header])
    let event = NativeValue(
      get: { trigger.event },
      set: { id in
        guard id != trigger.event else { return }
        if let action = editor.context.switchTriggerEvent { action(id) } else { trigger.event = id }
      })
    body.append(
      context.formChoice(
        "Event", selection: event, options: template.events.map { ($0.id, $0.label) },
        identifier: "automation-trigger-event"))
    if template.scopeOperators.count > 1, copy.event?.scopeIsGroup != true {
      let selection = NativeValue<TriggerScopeOperator>(
        get: { trigger.scopeOperator ?? .is }, set: { trigger.scopeOperator = $0 })
      body.append(
        context.formChoice(
          "Where \(copy.scopeLabel)", selection: selection,
          options: template.scopeOperators.map { ($0.operator, $0.label) },
          identifier: "automation-trigger-scope-operator"))
    }
    body.append(scope(in: context))
    appendTarget(to: body, in: context)
    let filters = AutomationTriggerConditions(
      trigger: $trigger, template: template, fields: copy.fields)
    body.append(filters.makeView(in: context))
    let link = NativeValue(
      get: { trigger.linkBack },
      set: {
        trigger.linkBack = $0
        trigger.linkBackTouched = true
      })
    body.append(
      ContentToggle(
        template.linkBackLabel, isOn: link,
        identifier: "automation-trigger-link-back", in: context))
    return body
  }

  private func appendTarget(to body: NativeStack, in context: NativeViewContext) {
    if let target = copy.event?.target {
      let title = "\(target.word.capitalizedFirst) (\(target.label.lowercased()))"
      let text = NativeValue(get: { trigger.target ?? "" }, set: { trigger.target = $0 })
      let field = ContentField(target.placeholder, text: text, in: context)
      field.field.describeContent(title)
      field.field.identify("automation-trigger-target")
      body.append(ContentPair(contentLabel(title, font: context.font(.body)), field))
      if let hint = target.hint {
        body.append(
          ObservedContent(
            reading: { copy.targetMissing },
            render: { missing in
              missing ? context.formDetail(hint) : nil
            }))
      }
    }
  }

  private struct Header: Equatable {
    let usesMcp: Bool
    let mcp: AutomationMcpOption?
    let warning: String
    init(copy: AutomationTriggerCopy, editor: AutomationEditorSheet) {
      usesMcp = editor.usesTriggerMcp.value
      mcp = editor.context.triggerMcp
      warning = copy.sourceWarning
    }
  }

  private func scope(in context: NativeViewContext) -> NativeView {
    let title = copy.scopeLabel.capitalizedFirst
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    if let prefix = copy.event?.scopePrefix, !prefix.isEmpty {
      row.append(context.formDetail(prefix))
    }
    let field = ContentField(
      copy.event?.scopePlaceholder ?? template.scopePlaceholder,
      text: $trigger.scope, in: context)
    field.field.describeContent(title)
    field.field.identify("automation-trigger-scope")
    row.append(field, share: 1)
    return ContentPair(contentLabel(title, font: context.font(.body)), row)
  }

  func instructions(in context: NativeViewContext) -> NativeView {
    let workflow = ObservedContent(
      reading: { Workflow(editor: editor) },
      render: { _ in
        editor.showsWorkflowField ? editor.workflowField.makeView(in: context) : nil
      })
    let details = ObservedContent(
      reading: { instructionLabel },
      render: { label in
        guard let label else { return nil }
        let placeholder =
          editor.draft.workflow != nil
          ? "Leave empty to run the workflow as saved." : template.instructionsPlaceholder
        let field = ContentField(
          placeholder, text: $trigger.instructions, lines: 8...14, in: context)
        field.identifyEditor("automation-trigger-instructions")
        field.describeContent(label)
        let warning = ObservedContent(
          reading: { instructionsTooLong },
          render: { show in
            guard show else { return nil }
            return context.formDetail(copy.tooLongMessage, color: .systemRed)
              .named("automation-trigger-instructions-limit")
          })
        return context.formSection(label, views: [field, warning, prompt(in: context)])
      })
    return NativeStack(spacing: Theme.Spacing.medium, views: [workflow, details])
  }

  private struct Workflow: Equatable {
    let offered: Bool
    let options: [AutomationOption]
    let selected: AutomationOption?
    let locked: Bool
    init(editor: AutomationEditorSheet) {
      offered = editor.showsWorkflowField
      options = editor.context.workflows
      selected = editor.draft.workflow
      locked = editor.draft.workflowLocked
    }
  }

  private var instructionLabel: String? {
    guard editor.draft.showsInstructions else { return nil }
    return editor.draft.workflow == nil
      ? copy.instructionsLabel : "Additional instructions (optional)"
  }

  private func prompt(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { editor.context.triggerPrompt.isEmpty },
      render: { empty in
        guard !empty else { return nil }
        let disclosure = contentDisclosure(
          "Prompt each run sends", identifier: "automation-trigger-prompt-preview",
          expanded: preview, in: context
        ) {
          ObservedContent(
            reading: { editor.context.triggerPrompt },
            render: { text in
              reviewText(text, font: context.font(.caption1), color: .secondaryText)
            })
        }
        let edit = ContentAction("Edit as a prompt", in: context) { editor.editAsPrompt() }
        return NativeStack(
          spacing: Theme.Spacing.small,
          views: [
            disclosure, edit.named("automation-trigger-edit-prompt"),
          ])
      })
  }
}

extension String {
  fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - AutomationTriggerConditions

/// Bind each editor to a condition's ID so removing an earlier condition can't redirect edits.
struct AutomationTriggerConditions {
  @NativeValue var trigger: AutomationTriggerDraft
  let template: AutomationTriggerTemplate
  let fields: [TriggerConditionField]

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = NativeStack(spacing: Theme.Spacing.small)
    let rows = TriggerConditionList(frame: .zero)
    rows.show(self, in: context)
    body.append(rows)
    if let first = fields.first, let operation = first.operators.first {
      let button = ContentAction("Add condition", symbol: "plus", in: context) {
        trigger.appendCondition(
          TriggerCondition(field: first.id, operator: operation.operator, value: "", name: nil))
      }
      body.append(button.named("automation-trigger-add-condition"))
    }
    body.append(
      ObservedContent(
        reading: {
          AutomationTriggerCopy(template: template, trigger: trigger).hasIncompleteCondition
        },
        render: { incomplete in
          guard incomplete else { return nil }
          return context.formDetail("Fill in or remove each condition.").named(
            "automation-trigger-empty-condition")
        }))
    return body
  }

  func binding(for id: UUID, fallback: TriggerCondition) -> NativeValue<TriggerCondition> {
    NativeValue(
      get: {
        guard let index = trigger.conditionIDs.firstIndex(of: id),
          trigger.fields.conditions.indices.contains(index)
        else { return fallback }
        return trigger.fields.conditions[index]
      },
      set: { next in
        guard let index = trigger.conditionIDs.firstIndex(of: id),
          trigger.fields.conditions.indices.contains(index)
        else { return }
        trigger.fields.conditions[index] = next
      })
  }
}

private final class TriggerConditionList: NativeSlot {
  private let observation = NativeObservation()
  private let stack = NativeStack(spacing: Theme.Spacing.medium)
  private var rows: [UUID: NativeView] = [:]

  func show(_ source: AutomationTriggerConditions, in context: NativeViewContext) {
    content = stack
    observation.bind {
      source.trigger.conditionIDs
    } update: { [weak self] ids in
      guard let self else { return }
      self.rows = self.rows.filter { ids.contains($0.key) }
      let conditions = source.trigger.fields.conditions
      let views = zip(ids, conditions).map { id, model -> NativeView in
        if let view = self.rows[id] { return view }
        let row = AutomationTriggerConditionRow(
          id: id,
          condition: source.binding(for: id, fallback: model),
          template: source.template, fields: source.fields
        ) {
          source.trigger.removeCondition(id: id)
        }
        let view = row.makeView(in: context)
        self.rows[id] = view
        return view
      }
      self.stack.setViews(views)
    }
  }
}

struct AutomationTriggerConditionRow {
  let id: UUID
  @NativeValue var condition: TriggerCondition
  let template: AutomationTriggerTemplate
  let fields: [TriggerConditionField]
  let remove: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { Selection(field: condition.field, operation: condition.operator) },
      render: { _ in
        let field = template.fields.first { $0.id == condition.field }
        let operation = field?.operators.first { $0.operator == condition.operator }
        let row = NativeStack(spacing: Theme.Spacing.extraSmall)
        let name = context.formChoice(
          "Field", selection: fieldSelection, options: fields.map { ($0.id, $0.label) })
        let first = NativeStack(.horizontal, spacing: Theme.Spacing.small)
        first.append(context.formDetail("and"))
        first.append(name, share: 1)
        let delete = ContentAction(
          "Remove condition", symbol: "xmark", iconOnly: true, in: context, action: remove)
        first.append(delete.named("automation-trigger-remove-\(id)"))
        row.append(first)
        if let placeholder = field?.namePlaceholder {
          let value = NativeValue(get: { condition.name ?? "" }, set: { condition.name = $0 })
          let custom = ContentField(placeholder, text: value, in: context)
          custom.field.describeContent("Field name")
          row.append(custom)
        }
        row.append(
          context.formChoice(
            "Comparison", selection: $condition.operator,
            options: (field?.operators ?? []).map { ($0.operator, $0.label) }))
        if operation?.isValueless != true {
          let value = ContentField(
            field?.placeholder ?? "", text: $condition.field(\.value), in: context)
          value.field.describeContent("Value")
          row.append(value)
        }
        return row.named("automation-trigger-condition-\(id)")
      })
  }

  private struct Selection: Equatable {
    let field: String
    let operation: TriggerOperator
  }

  private var fieldSelection: NativeValue<String> {
    NativeValue(
      get: { condition.field },
      set: { id in
        guard id != condition.field else { return }
        let field = template.fields.first { $0.id == id }
        condition.field = id
        condition.operator = field?.operators.first?.operator ?? .is
        condition.name = field?.namePlaceholder == nil ? nil : ""
        condition.value = ""
      })
  }
}

// MARK: - AutomationTriggerWorkerFields

/// What a trigger's worker fields say, as the web's `TriggerWorkerSettingsFields`.
enum AutomationWorkerText {
  /// A new trigger's note on what the fields above run.
  static let pollingIntro =
    "The agent, model, effort, and permissions above run the polling session, which checks for new matches. A lighter model keeps frequent checks cheaper."
  /// The "" permission when matching sessions follow the polling session's mode.
  static let inheritedPermission = "Same as polling session"

  /// The group's name: one task session takes every match, else a session each.
  static func groupName(taskSession: Bool) -> String {
    taskSession ? "Task session" : "Matching sessions"
  }

  /// An edited trigger's note on the polling session's own settings.
  static func pollingNote(reusesSession: Bool) -> String {
    reusesSession
      ? "The current polling session keeps these. Check Start a new session on the next run to change them."
      : "The next run starts a new polling session with these."
  }

  /// The note under the fields: who takes them, and what Default and the modes mean.
  static func footer(
    creating: Bool, taskSession: Bool, followsPolling: Bool, inheritsPolling: Bool,
    offersModes: Bool
  ) -> String {
    var text: String
    switch (creating, taskSession) {
    case (true, true): text = "The task session started for the first match uses these. "
    case (true, false): text = "Each session started for a matching item uses these. "
    case (false, true):
      text =
        "Applies to the next task session. The current task session and the polling session keep their settings; archive the task session so the next match starts one with these. "
    case (false, false):
      text =
        "Applies to new sessions started for matching items. Existing sessions, including the polling session, keep their settings. "
    }
    if followsPolling { text += "They match the polling session until you change them. " }
    text += "Default uses the selected harness\u{2019}s configuration."
    if inheritsPolling {
      text += " Pick another mode so they don\u{2019}t run in the polling session\u{2019}s."
    }
    if offersModes { text += " Modes that skip approval aren\u{2019}t available here." }
    return text
  }

  /// Why a saved mode stops matching sessions from starting.
  static func unapplied(_ mode: String, modesApply: Bool) -> String {
    let reason =
      modesApply
      ? "which this harness doesn\u{2019}t offer here" : "which this server can\u{2019}t apply"
    return "Matching sessions are set to start in \(mode), \(reason), so they won\u{2019}t start."
  }
}

/// A trigger's worker fields under Advanced settings: the model, effort and permissions its
/// matching sessions start with, and on an edit their harness.
extension AutomationEditorSheet {
  /// A field of the workers; the first change on a new trigger stops it following the polling
  /// session.
  private func workerBinding(_ field: WritableKeyPath<AutomationTriggerWorker, String>)
    -> NativeValue<String>
  {
    NativeValue(
      get: { (draft.trigger?.worker ?? context.workerDefaults)?[keyPath: field] ?? "" },
      set: { value in
        let isNew = draft.trigger?.worker == nil
        guard var worker = draft.trigger?.worker ?? context.workerDefaults else { return }
        worker[keyPath: field] = value
        if field == \.model,
          !(context.workerOptions?.efforts ?? []).contains(where: { $0.id == worker.effort })
        {
          worker.effort = ""
        }
        draft.trigger?.worker = worker
        if isNew { draft.trigger?.workerFollowsTarget = true }
      })
  }

  var workerRows: [AdvancedRow] {
    guard let trigger = draft.trigger, let options = context.workerOptions,
      let shown = trigger.worker ?? context.workerDefaults
    else { return [] }
    let creating = !context.isEditing
    var rows: [AdvancedRow] = []
    if !creating {
      let reuses = draft.continuesSession && context.hasContinuingSession && !draft.startNewSession
      rows.append(
        AdvancedRow("polling", nil) {
          groupHeading(
            "Polling session", AutomationWorkerText.pollingNote(reusesSession: reuses), in: $0)
        })
    }
    rows.append(
      AdvancedRow("worker", nil) {
        groupHeading(
          AutomationWorkerText.groupName(taskSession: trigger.taskSession),
          creating ? AutomationWorkerText.pollingIntro : nil, in: $0)
      })
    if !creating {
      rows.append(
        AdvancedRow("worker-agent", "Harness for matching sessions") {
          picker(
            "Harness for matching sessions", identifier: "automation-worker-agent",
            selection: workerAgent, options: context.agents, empty: nil, in: $0)
        })
    }
    if options.takesModel || !options.models.isEmpty || !shown.model.isEmpty {
      rows.append(
        AdvancedRow("worker-model", "Model") {
          picker(
            "Model", identifier: "automation-worker-model", selection: workerBinding(\.model),
            options: options.models, in: $0)
        })
    }
    if !options.efforts.isEmpty || !shown.effort.isEmpty {
      rows.append(
        AdvancedRow("worker-effort", "Effort") {
          picker(
            "Effort", identifier: "automation-worker-effort", selection: workerBinding(\.effort),
            options: options.efforts, in: $0)
        })
    }
    rows += permissions(shown, options: options)
    let footer = AutomationWorkerText.footer(
      creating: creating, taskSession: trigger.taskSession,
      followsPolling: creating && trigger.worker == nil,
      inheritsPolling: context.workerInheritsPolling,
      offersModes: !options.permissionModes.isEmpty)
    rows.append(AdvancedRow("worker-footer", nil) { $0.formDetail(footer) })
    return rows
  }

  private func groupHeading(_ title: String, _ note: String?, in environment: NativeViewContext)
    -> NativeView
  {
    let heading = NativeStack(
      spacing: Theme.Spacing.extraSmall, views: [environment.formHeading(title)])
    if let note { heading.append(environment.formDetail(note)) }
    return heading
  }

  private func permissions(_ worker: AutomationTriggerWorker, options: AutomationOverrideOptions)
    -> [AdvancedRow]
  {
    let mode = worker.permissionMode
    guard !options.permissionModes.isEmpty || !mode.isEmpty else { return [] }
    var rows = [
      AdvancedRow("worker-permission", "Permissions") {
        picker(
          "Permissions", identifier: "automation-worker-permission",
          selection: workerBinding(\.permissionMode),
          options: options.permissionModes,
          empty: context.workerInheritsPolling
            ? AutomationWorkerText.inheritedPermission : "Default", in: $0)
      }
    ]
    if !mode.isEmpty, !options.permissionModes.contains(where: { $0.id == mode }) {
      rows.append(
        AdvancedRow("worker-unapplied", nil) { environment in
          let message = AutomationWorkerText.unapplied(mode, modesApply: context.workerModesApply)
          let button = ContentAction("Clear", in: environment) {
            workerBinding(\.permissionMode).value = ""
          }
          return ContentPair(
            environment.formDetail(message, color: .systemRed),
            button.named("automation-worker-permission-clear"))
        })
    }
    return rows
  }

  private var workerAgent: NativeValue<String> {
    NativeValue(
      get: { draft.trigger?.worker?.agentID ?? draft.agentID },
      set: { id in
        guard var worker = draft.trigger?.worker else { return }
        worker.agentID = id
        worker.model = ""
        worker.effort = ""
        worker.permissionMode = ""
        draft.trigger?.worker = worker
      })
  }
}
