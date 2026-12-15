import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
          copy: copy, source: trigger.source, mcp: editor.context.triggerMcp,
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
        "Event", selection: event, options: template.events.map { ($0.id, $0.name) },
        identifier: "automation-trigger-event"))
    if template.scopeOperators.count > 1, copy.event?.isGroup != true {
      let selection = NativeValue(
        get: { trigger.scopeOperator ?? "is" }, set: { trigger.scopeOperator = $0 })
      body.append(
        context.formChoice(
          "Where \(copy.scopeLabel)", selection: selection,
          options: template.scopeOperators.map { ($0.id, $0.name) },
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
