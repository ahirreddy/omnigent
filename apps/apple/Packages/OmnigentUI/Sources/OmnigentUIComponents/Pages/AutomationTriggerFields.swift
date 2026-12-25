import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AutomationTriggerCopy {
  let template: AutomationTriggerTemplate
  let trigger: AutomationTriggerDraft
  static let attribution =
    "Up to 10 matches per run; remaining matches wait for the next run \u{00B7} Posts include \u{201C}Sent with Omnigent\u{201D}."
  var event: TriggerEvent? { template.event(trigger.event) }
  var scopeLabel: String { event?.scopeLabel ?? template.scopeLabel }
  var instructionsTooLong: Bool { trigger.instructions.utf16.count > template.maxInstructions }
  var fields: [TriggerConditionField] {
    let hidden = event?.hiddenFields ?? []
    return template.fields.filter { !hidden.contains($0.id) }
  }
  var summary: String {
    let desc = event?.description ?? ""
    return desc.range(of: ". ").map { String(desc[..<$0.lowerBound]) + "." } ?? desc
  }
  var details: String {
    let desc = event?.description ?? ""
    return desc.range(of: ". ").map { "\(desc[$0.upperBound...])\n\n\(Self.attribution)" }
      ?? Self.attribution
  }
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
  var hasIncompleteCondition: Bool {
    trigger.conditions.contains { condition in
      let field = template.fields.first { $0.id == condition.field }
      let operation = field?.operators.first { $0.operator == condition.operator }
      let emptyVal =
        operation?.isValueless != true
        && condition.value.trimmingCharacters(in: .whitespaces).isEmpty
      let emptyName =
        field?.namePlaceholder != nil
        && (condition.name ?? "").trimmingCharacters(in: .whitespaces).isEmpty
      return emptyVal || emptyName
    }
  }
  var targetMissing: Bool {
    guard let target = event?.target, target.required else { return false }
    return (trigger.target ?? "").trimmingCharacters(in: .whitespaces).isEmpty
  }
}

private enum TriggerPanel: String, Hashable, CaseIterable {
  case trigger
  case instructions
}

struct AutomationTriggerFields {
  @NativeValue var editor: AutomationEditorSheet
  @NativeValue var trigger: AutomationTriggerDraft
  let template: AutomationTriggerTemplate
  private let panel = NativeValue.local(TriggerPanel.trigger)
  private let preview = NativeValue.local(false)
  private var copy: AutomationTriggerCopy {
    AutomationTriggerCopy(template: template, trigger: trigger)
  }
  private var instructionsTooLong: Bool {
    editor.draft.showsInstructions && copy.instructionsTooLong
  }
  private var instructionTitle: String {
    if trigger.instructions.trimmed.isEmpty, editor.draft.workflow == nil {
      return "Instructions *"
    }
    return instructionsTooLong ? "Instructions ⚠" : "Instructions"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    NativeStack.column(
      spacing: Theme.Spacing.medium,
      [
        ObservedContent(
          reading: { instructionTitle },
          render: { title in
            context.segmentedPicker(
              "Trigger setup", options: TriggerPanel.allCases,
              label: { $0 == .trigger ? "Trigger" : title }, selection: panel,
              id: "automation-trigger-tabs")
          }),
        ObservedContent(
          reading: { instructionsTooLong && panel.value != .instructions },
          render: { needed in
            guard needed else { return nil }
            return ContentPair(
              context.formDetail(copy.tooLongMessage, color: .systemRed),
              context.button("Edit instructions") { panel.value = .instructions }
            ).named("automation-trigger-too-long-notice")
          }),
        ObservedContent(
          reading: { panel.value },
          render: {
            switch $0 {
            case .trigger:
              ObservedContent(
                reading: { trigger.event }, render: { _ in triggerSection(in: context) })
            case .instructions: instructions(in: context)
            }
          }),
      ])
  }

  private func triggerSection(in context: NativeViewContext) -> NativeView {
    let event = NativeValue(
      get: { trigger.event },
      set: { id in
        guard id != trigger.event else { return }
        if let action = editor.context.switchTriggerEvent { action(id) } else { trigger.event = id }
      })
    let scopeOp: NativeView? =
      template.scopeOperators.count > 1 && copy.event?.scopeIsGroup != true
      ? context.formChoice(
        "Where \(copy.scopeLabel)",
        selection: NativeValue<TriggerScopeOperator>(
          get: { trigger.scopeOperator ?? .is }, set: { trigger.scopeOperator = $0 }),
        options: template.scopeOperators.map { ($0.operator, $0.label) },
        identifier: "automation-trigger-scope-operator") : nil
    let target = copy.event?.target
    let targetPair = target.map { spec -> NativeView in
      let title = "\(spec.word.capitalizedFirst) (\(spec.label.lowercased()))"
      return context.labeledPair(
        title,
        context.textField(
          spec.placeholder, text: $trigger.target.orEmpty(), id: "automation-trigger-target",
          label: title))
    }
    let targetHint = target?.hint.map { hint in
      ObservedContent(
        reading: { copy.targetMissing }, render: { $0 ? context.formDetail(hint) : nil })
    }
    let link = NativeValue(
      get: { trigger.linkBack },
      set: { (trigger.linkBack, trigger.linkBackTouched) = ($0, true) })
    return context.cardSection([
      ObservedContent(
        reading: { HeaderKey(copy: copy, editor: editor) },
        render: { _ in triggerHeader(in: context) }),
      context.formChoice(
        "Event", selection: event, options: template.events.map { ($0.id, $0.label) },
        identifier: "automation-trigger-event"),
      scopeOp, scopeRow(in: context), targetPair, targetHint,
      TriggerConditionsView(
        trigger: $trigger, template: template, fields: copy.fields, in: context),
      ContentToggle(
        template.linkBackLabel, isOn: link, identifier: "automation-trigger-link-back",
        in: context),
    ])
  }

  private func triggerHeader(in context: NativeViewContext) -> NativeView {
    let popover = PullRequestPopover()
    let infoButton = context.button(
      "More trigger details", symbol: "info.circle", iconOnly: true, help: copy.details,
      id: "automation-trigger-details"
    ) {}
    infoButton.invoke = { [weak infoButton] in
      guard let infoButton else { return }
      let stack = NativeStack(
        insets: .init(Theme.Spacing.medium), views: [context.text(copy.details, style: .callout)])
      let size = CGSize(width: 300, height: min(400, stack.contentSizeThatFits(width: 300).height))
      popover.present(
        NativeScrollPane(content: stack), size: size, from: infoButton, compact: true, in: context)
    }
    let line = NativeStack.spread(
      context.text(copy.summary).named("automation-trigger-description"), [infoButton],
      spacing: Theme.Spacing.extraSmall, alignment: .start)
    let tags = FlowLayout(
      spacing: Theme.Spacing.small,
      views: [
        mcpTag(in: context),
        triggerTag(
          "Untrusted source", symbol: "exclamationmark.triangle.fill", message: copy.sourceWarning,
          tint: .warning, in: context
        ).named("automation-trigger-untrusted"),
      ])
    return NativeStack.iconRow(
      contentIcon(
        copy.template.systemImage, size: 22, color: AutomationStyle.brandColor(trigger.source.id)),
      fixed: 32, NativeStack.column([line, tags]))
  }

  private func triggerTag(
    _ label: String, symbol: String, message: String, tint: ThemeColor,
    in context: NativeViewContext
  ) -> NativeView {
    let pill = inspectorBadge(label, symbol: symbol, tint: tint, in: context)
    pill.explain(message)
    pill.describeContent("\(label): \(message)")
    return pill
  }

  private func mcpTag(in context: NativeViewContext) -> NativeView {
    guard let mcp = editor.context.triggerMcp else {
      return triggerTag(
        "MCP required", symbol: "info.circle", message: copy.toolsWarning, tint: .secondary,
        in: context
      ).named("automation-trigger-tools")
    }
    if editor.usesTriggerMcp.value {
      return triggerTag(
        "Uses \(mcp.title) MCP", symbol: "checkmark.circle.fill",
        message: "Every run, and each session it starts, uses your \(mcp.title) MCP service.",
        tint: .success, in: context
      ).named("automation-trigger-mcp")
    }
    let help =
      mcp.isConnected
      ? "Runs only work if the agent can reach \(mcp.title). Add your \(mcp.title) MCP service, or give the agent its tools another way."
      : "Sign in to \(mcp.title) in Settings to add it."
    return context.button(
      "Add \(mcp.title) MCP", symbol: "powerplug", style: .secondary, help: help,
      id: "automation-trigger-mcp", enabled: mcp.isConnected
    ) { editor.usesTriggerMcp.value = true }
  }

  private func scopeRow(in context: NativeViewContext) -> NativeView {
    let title = copy.scopeLabel.capitalizedFirst
    let field = context.textField(
      copy.event?.scopePlaceholder ?? template.scopePlaceholder, text: $trigger.scope,
      id: "automation-trigger-scope", label: title)
    let prefix = (copy.event?.scopePrefix).flatMap { $0.isEmpty ? nil : context.formDetail($0) }
    let row =
      prefix.map {
        NativeStack.iconRow($0, field, spacing: Theme.Spacing.extraSmall, alignment: .center)
      } ?? field
    return context.labeledPair(title, row)
  }

  private func instructions(in context: NativeViewContext) -> NativeView {
    NativeStack.column(
      spacing: Theme.Spacing.medium,
      [
        ObservedContent(
          reading: { WorkflowKey(editor: editor) },
          render: { _ in editor.showsWorkflowField ? editor.workflowSection(in: context) : nil }),
        ObservedContent(
          reading: {
            editor.draft.showsInstructions
              ? (editor.draft.workflow == nil
                ? copy.instructionsLabel : "Additional instructions (optional)") : nil
          },
          render: { label in
            guard let label else { return nil }
            let placeholder =
              editor.draft.workflow != nil
              ? "Leave empty to run the workflow as saved." : template.instructionsPlaceholder
            return context.cardSection(
              label,
              [
                context.textField(
                  placeholder, text: $trigger.instructions, id: "automation-trigger-instructions",
                  label: label, lines: 8...14),
                ObservedContent(
                  reading: { instructionsTooLong },
                  render: {
                    $0
                      ? context.formDetail(copy.tooLongMessage, color: .systemRed)
                        .named("automation-trigger-instructions-limit") : nil
                  }),
                promptPreview(in: context),
              ])
          }),
      ])
  }

  private func promptPreview(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { editor.context.triggerPrompt.isEmpty },
      render: { empty in
        guard !empty else { return nil }
        return NativeStack.column([
          contentDisclosure(
            "Prompt each run sends", identifier: "automation-trigger-prompt-preview",
            expanded: preview, in: context
          ) {
            ObservedContent(
              reading: { editor.context.triggerPrompt },
              render: { reviewText($0, font: context.font(.caption1), color: .secondaryText) })
          },
          context.button("Edit as a prompt", id: "automation-trigger-edit-prompt") {
            editor.editAsPrompt()
          },
        ])
      })
  }

  private struct HeaderKey: Equatable {
    let usesMcp: Bool
    let mcp: AutomationMcpOption?
    let warning: String
    init(copy: AutomationTriggerCopy, editor: AutomationEditorSheet) {
      (usesMcp, mcp, warning) = (
        editor.usesTriggerMcp.value, editor.context.triggerMcp, copy.sourceWarning
      )
    }
  }
  private struct WorkflowKey: Equatable {
    let offered: Bool
    let options: [AutomationOption]
    let selected: AutomationOption?
    let locked: Bool
    init(editor: AutomationEditorSheet) {
      (offered, options, selected, locked) = (
        editor.showsWorkflowField, editor.context.workflows, editor.draft.workflow,
        editor.draft.workflowLocked
      )
    }
  }
}

extension String {
  fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

private final class TriggerConditionsView: NativeSlot {
  private let observation = NativeObservation()
  private let stack = NativeStack.column(spacing: Theme.Spacing.medium)
  private var rows: [UUID: NativeView] = [:]

  init(
    trigger: NativeValue<AutomationTriggerDraft>, template: AutomationTriggerTemplate,
    fields: [TriggerConditionField], in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    let addBtn = fields.first.flatMap { first in
      first.operators.first.map { operation in
        context.button("Add condition", symbol: "plus", id: "automation-trigger-add-condition") {
          trigger.value.appendCondition(
            TriggerCondition(field: first.id, operator: operation.operator, value: "", name: nil))
        }
      }
    }
    content = NativeStack.column([
      stack, addBtn,
      ObservedContent(
        reading: {
          AutomationTriggerCopy(template: template, trigger: trigger.value).hasIncompleteCondition
        },
        render: {
          $0
            ? context.formDetail("Fill in or remove each condition.")
              .named("automation-trigger-empty-condition") : nil
        }),
    ])
    observation.bind(
      { trigger.value.conditionIDs },
      update: { [weak self] ids in
        guard let self else { return }
        rows = rows.filter { ids.contains($0.key) }
        stack.setViews(
          zip(ids, trigger.value.fields.conditions).map { id, fallback in
            if let view = rows[id] { return view }
            let view = Self.makeRow(
              id: id, trigger: trigger, fallback: fallback, template: template, fields: fields,
              in: context)
            rows[id] = view
            return view
          })
      })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private struct RowKey: Equatable {
    let field: String
    let operation: TriggerOperator
  }

  private static func makeRow(
    id: UUID, trigger: NativeValue<AutomationTriggerDraft>, fallback: TriggerCondition,
    template: AutomationTriggerTemplate, fields: [TriggerConditionField],
    in context: NativeViewContext
  ) -> NativeView {
    func conditionIndex() -> Int? {
      guard let index = trigger.value.conditionIDs.firstIndex(of: id),
        trigger.value.fields.conditions.indices.contains(index)
      else { return nil }
      return index
    }
    let condition = NativeValue<TriggerCondition>(
      get: { conditionIndex().map { trigger.value.fields.conditions[$0] } ?? fallback },
      set: { if let index = conditionIndex() { trigger.value.fields.conditions[index] = $0 } })
    let fieldSelection = NativeValue<String>(
      get: { condition.value.field },
      set: { nextID in
        guard nextID != condition.value.field else { return }
        let field = template.fields.first { $0.id == nextID }
        condition.value.field = nextID
        condition.value.operator = field?.operators.first?.operator ?? .is
        condition.value.name = field?.namePlaceholder == nil ? nil : ""
        condition.value.value = ""
      })
    return ObservedContent(
      reading: { RowKey(field: condition.value.field, operation: condition.value.operator) },
      render: { _ in
        let field = template.fields.first { $0.id == condition.value.field }
        let operation = field?.operators.first { $0.operator == condition.value.operator }
        let first = NativeStack.iconRow(
          context.formDetail("and"),
          context.formChoice(
            "Field", selection: fieldSelection, options: fields.map { ($0.id, $0.label) }),
          trailing: [
            context.button(
              "Remove condition", symbol: "xmark", iconOnly: true,
              id: "automation-trigger-remove-\(id)"
            ) { trigger.value.removeCondition(id: id) }
          ],
          spacing: Theme.Spacing.small, alignment: .center)
        return NativeStack.column(
          spacing: Theme.Spacing.extraSmall,
          [
            first,
            field?.namePlaceholder.map {
              context.textField($0, text: condition.name.orEmpty(), label: "Field name")
            },
            context.formChoice(
              "Comparison", selection: condition.operator,
              options: (field?.operators ?? []).map { ($0.operator, $0.label) }),
            operation?.isValueless != true
              ? context.textField(
                field?.placeholder ?? "", text: condition.field(\.value), label: "Value") : nil,
          ]
        ).named("automation-trigger-condition-\(id)")
      })
  }
}

enum AutomationWorkerText {
  static let pollingIntro =
    "The agent, model, effort, and permissions above run the polling session, which checks for new matches. A lighter model keeps frequent checks cheaper."
  static let inheritedPermission = "Same as polling session"
  static func groupName(taskSession: Bool) -> String {
    taskSession ? "Task session" : "Matching sessions"
  }
  static func pollingNote(reusesSession: Bool) -> String {
    reusesSession
      ? "The current polling session keeps these. Check Start a new session on the next run to change them."
      : "The next run starts a new polling session with these."
  }
  static func footer(
    creating: Bool, taskSession: Bool, followsPolling: Bool, inheritsPolling: Bool,
    offersModes: Bool
  ) -> String {
    var text =
      switch (creating, taskSession) {
      case (true, true): "The task session started for the first match uses these. "
      case (true, false): "Each session started for a matching item uses these. "
      case (false, true):
        "Applies to the next task session. The current task session and the polling session keep their settings; archive the task session so the next match starts one with these. "
      case (false, false):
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
  static func unapplied(_ mode: String, modesApply: Bool) -> String {
    let reason =
      modesApply
      ? "which this harness doesn\u{2019}t offer here" : "which this server can\u{2019}t apply"
    return "Matching sessions are set to start in \(mode), \(reason), so they won\u{2019}t start."
  }
}

extension AutomationEditorSheet {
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
        AdvancedRow(id: "polling", wrap: false) {
          groupHeading(
            "Polling session", AutomationWorkerText.pollingNote(reusesSession: reuses), in: $0)
        })
    }
    rows.append(
      AdvancedRow(id: "worker", wrap: false) {
        groupHeading(
          AutomationWorkerText.groupName(taskSession: trigger.taskSession),
          creating ? AutomationWorkerText.pollingIntro : nil, in: $0)
      })
    if !creating {
      let workerAgent = NativeValue(
        get: { draft.trigger?.worker?.agentID ?? draft.agentID },
        set: { id in
          guard var worker = draft.trigger?.worker else { return }
          (worker.agentID, worker.model, worker.effort, worker.permissionMode) = (id, "", "", "")
          draft.trigger?.worker = worker
        })
      rows.append(
        AdvancedRow(id: "worker-agent") {
          picker(
            "Harness for matching sessions", identifier: "automation-worker-agent",
            selection: workerAgent, options: context.agents, empty: nil, in: $0)
        })
    }
    appendOverridePickers(
      to: &rows, options: options, model: workerBinding(\.model), effort: workerBinding(\.effort),
      prefix: "worker-")
    let mode = shown.permissionMode
    if !options.permissionModes.isEmpty || !mode.isEmpty {
      rows.append(
        AdvancedRow(id: "worker-permission") {
          picker(
            "Permissions", identifier: "automation-worker-permission",
            selection: workerBinding(\.permissionMode), options: options.permissionModes,
            empty: context.workerInheritsPolling
              ? AutomationWorkerText.inheritedPermission : "Default", in: $0)
        })
      if !mode.isEmpty, !options.permissionModes.contains(where: { $0.id == mode }) {
        rows.append(
          AdvancedRow(id: "worker-unapplied", wrap: false) { env in
            ContentPair(
              env.formDetail(
                AutomationWorkerText.unapplied(mode, modesApply: context.workerModesApply),
                color: .systemRed),
              env.button("Clear", id: "automation-worker-permission-clear") {
                workerBinding(\.permissionMode).value = ""
              })
          })
      }
    }
    let footer = AutomationWorkerText.footer(
      creating: creating, taskSession: trigger.taskSession,
      followsPolling: creating && trigger.worker == nil,
      inheritsPolling: context.workerInheritsPolling, offersModes: !options.permissionModes.isEmpty)
    rows.append(AdvancedRow(id: "worker-footer", wrap: false) { $0.formDetail(footer) })
    return rows
  }

  private func groupHeading(_ title: String, _ note: String?, in env: NativeViewContext)
    -> NativeView
  {
    NativeStack.column(
      spacing: Theme.Spacing.extraSmall, [env.formHeading(title), note.map { env.formDetail($0) }])
  }
}
