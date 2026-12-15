import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
