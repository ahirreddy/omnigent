import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Bind each editor to a condition's ID so removing an earlier condition can't redirect edits.
struct AutomationTriggerConditions {
  @NativeValue var trigger: AutomationTriggerDraft
  let template: AutomationTriggerTemplate
  let fields: [AutomationTriggerTemplate.Field]

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = NativeStack(spacing: Theme.Spacing.small)
    let rows = TriggerConditionList(frame: .zero)
    rows.show(self, in: context)
    body.append(rows)
    if let first = fields.first, let operation = first.operations.first {
      let button = ContentAction("Add condition", symbol: "plus", in: context) {
        trigger.conditions.append(.init(field: first.id, operation: operation.id))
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

  func binding(for initial: AutomationTriggerCondition) -> NativeValue<AutomationTriggerCondition> {
    let id = initial.id
    return NativeValue(
      get: {
        trigger.conditions.first { $0.id == id } ?? initial
      },
      set: { next in
        guard let index = trigger.conditions.firstIndex(where: { $0.id == id }) else { return }
        trigger.conditions[index] = next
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
      source.trigger.conditions.map(\.id)
    } update: { [weak self] ids in
      guard let self else { return }
      self.rows = self.rows.filter { ids.contains($0.key) }
      let views = source.trigger.conditions.map { model -> NativeView in
        let id = model.id
        if let view = self.rows[id] { return view }
        let row = AutomationTriggerConditionRow(
          condition: source.binding(for: model),
          template: source.template, fields: source.fields
        ) {
          source.trigger.conditions.removeAll { $0.id == id }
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
  @NativeValue var condition: AutomationTriggerCondition
  let template: AutomationTriggerTemplate
  let fields: [AutomationTriggerTemplate.Field]
  let remove: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { [condition.field, condition.operation] },
      render: { _ in
        let field = template.fields.first { $0.id == condition.field }
        let operation = field?.operations.first { $0.id == condition.operation }
        let row = NativeStack(spacing: Theme.Spacing.extraSmall)
        let name = context.formChoice(
          "Field", selection: fieldSelection, options: fields.map { ($0.id, $0.title) })
        let first = NativeStack(.horizontal, spacing: Theme.Spacing.small)
        first.append(context.formDetail("and"))
        first.append(name, share: 1)
        let delete = ContentAction(
          "Remove condition", symbol: "xmark", iconOnly: true, in: context, action: remove)
        first.append(delete.named("automation-trigger-remove-\(condition.id)"))
        row.append(first)
        if let placeholder = field?.namePlaceholder {
          let value = NativeValue(get: { condition.name ?? "" }, set: { condition.name = $0 })
          let custom = ContentField(placeholder, text: value, in: context)
          custom.field.describeContent("Field name")
          row.append(custom)
        }
        row.append(
          context.formChoice(
            "Comparison", selection: $condition.operation,
            options: (field?.operations ?? []).map { ($0.id, $0.title) }))
        if operation?.isValueless != true {
          let value = ContentField(
            field?.placeholder ?? "", text: $condition.field(\.value), in: context)
          value.field.describeContent("Value")
          row.append(value)
        }
        return row.named("automation-trigger-condition-\(condition.id)")
      })
  }

  private var fieldSelection: NativeValue<String> {
    NativeValue(
      get: { condition.field },
      set: { id in
        guard id != condition.field else { return }
        let field = template.fields.first { $0.id == id }
        condition.field = id
        condition.operation = field?.operations.first?.id ?? ""
        condition.name = field?.namePlaceholder == nil ? nil : ""
        condition.value = ""
      })
  }
}
