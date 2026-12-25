import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ScheduleFields {
  @NativeValue var choice: ScheduleChoice
  var anchoredScheduling = true
  var minuteRange: ClosedRange<Int> = 10...21_960
  var offersMinutes = true
  var showsEnding = true
  var rules: ScheduleRuleConversion?
  private let customMinutes = NativeValue.local(false)
  private let beforeRule = NativeValue<ScheduleChoice?>.local(nil)
  private enum PickerPreset: Hashable, CaseIterable {
    case interval, hourly, daily, weekdays, weekly, custom
    var title: String {
      switch self {
      case .interval: "Interval"
      case .hourly: "Every hour"
      case .daily: "Every day"
      case .weekdays: "Every weekday"
      case .weekly: "Every week"
      case .custom: "Custom schedule"
      }
    }
  }
  private var currentPickerPreset: PickerPreset {
    switch choice.preset {
    case .hourly: .hourly
    case .daily: .daily
    case .weekdays: .weekdays
    case .weekly: .weekly
    case .custom: choice.frequency == .minutely && !customMinutes.value ? .interval : .custom
    }
  }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let controls = vCol()
    if let rules { controls.append(editorPicker(rules: rules, in: ctx)) }
    controls.append(
      ObservedContent(
        { Selection(preset: currentPickerPreset, frequency: choice.frequency) },
        { _ in
          choice.isRule
            ? ScheduleRuleFields(
              choice: $choice, rules: rules, anchoredScheduling: anchoredScheduling
            ).makeView(in: ctx) : visualFields(in: ctx)
        }))
    if showsEnding {
      controls.append(
        ScheduleEndFields(choice: $choice, anchoredScheduling: anchoredScheduling).makeView(in: ctx)
      )
    }
    return controls
  }
  private struct Selection: Equatable {
    let preset: PickerPreset
    let frequency: ScheduleFrequency
  }
  private func editorPicker(rules: ScheduleRuleConversion, in ctx: NativeViewContext) -> NativeView
  {
    ObservedContent(
      { choice.isRule },
      { isRule in
        let mode = NativeValue<Int>(
          { choice.isRule ? 1 : 0 },
          { toRule in
            let nextRule = toRule == 1
            guard nextRule != choice.isRule else { return }
            if nextRule {
              guard anchoredScheduling else { return }
              beforeRule.value = choice
              var next = choice
              (next.rule, next.preset, next.frequency) = (rules.text(choice), .custom, .rule)
              choice = next
            } else {
              var next = rules.visual(choice.rule) ?? beforeRule.value ?? ScheduleChoice()
              next.end = choice.end
              choice = next
            }
          })
        let picker = ContentSegments(
          "Schedule editor", labels: ["Visual", "RRULE"], selection: mode, in: ctx)
        picker.content?.identify("automation-schedule-editor")
        (picker.content as? NativeSegments)?.setSegmentEnabled(anchoredScheduling || isRule, at: 1)
        return picker
      })
  }
  private func visualFields(in ctx: NativeViewContext) -> NativeView {
    let controls = vCol()
    let activePreset = currentPickerPreset
    let presets = PickerPreset.allCases.filter {
      anchoredScheduling || ![.interval, .custom].contains($0) || $0 == activePreset
    }
    controls.append(
      ctx.formChoice(
        "Frequency", selection: presetSelection, options: presets.map { ($0, $0.title) },
        identifier: "automation-schedule-preset"
      ) { anchoredScheduling || ![.custom, .interval].contains($0) || activePreset == $0 })
    if activePreset == .interval {
      controls.append(
        ScheduleStepper(
          intBinding(\.interval), range: minuteRange, identifier: "automation-schedule-interval",
          in: ctx
        ) { "Every \($0) minutes" })
    }
    if activePreset == .custom { appendCustom(to: controls, in: ctx) }
    if choice.preset == .weekly || (choice.preset == .custom && choice.frequency == .weekly) {
      controls.append(weekdays(in: ctx))
    }
    if !choice.isInterval {
      if choice.preset == .hourly || (choice.preset == .custom && choice.frequency == .hourly) {
        controls.append(
          ctx.formChoice(
            "At minute", selection: intBinding(\.minute),
            options: (0..<60).map { ($0, $0 < 10 ? ":0\($0)" : ":\($0)") }))
      } else {
        controls.append(
          PageDatePicker(
            choice.preset == .custom ? "Start time" : "Time", selection: time, component: .time,
            identifier: "automation-schedule-time", in: ctx))
      }
    }
    return controls
  }
  private func appendCustom(to controls: NativeStack, in ctx: NativeViewContext) {
    let editing = ctx.setting(\.isEnabled, ctx.isEnabled && anchoredScheduling)
    let frequencies = ScheduleFrequency.allCases.filter {
      $0 != .rule && ($0 != .minutely || offersMinutes || choice.frequency == .minutely)
    }
    controls.append(
      editing.formChoice(
        "Repeats", selection: frequencySelection, options: frequencies.map { ($0, $0.title) },
        identifier: "automation-schedule-custom-frequency"))
    controls.append(
      ScheduleStepper(
        intBinding(\.interval), range: choice.frequency == .minutely ? minuteRange : 1...366,
        identifier: "automation-schedule-custom-interval", in: editing
      ) { _ in "Every \(everyText)" })
    if choice.frequency == .yearly {
      controls.append(
        ctx.formChoice(
          "Month", selection: intBinding(\.month),
          options: (1...12).map { ($0, Calendar.current.monthSymbols[$0 - 1]) }))
    }
    if [.monthly, .yearly].contains(choice.frequency) {
      let field = ContentField("1, 15", value: monthDays.value, in: ctx) { monthDays.value = $0 }
      field.field.identify("automation-schedule-month-days", label: "On")
      controls.append(ctx.labeledPair("On", field))
    }
  }
  private var everyText: String {
    let unit =
      switch choice.frequency {
      case .minutely: "minute"
      case .hourly: "hour"
      case .daily: "day"
      case .weekly: "week"
      case .monthly: "month"
      case .yearly: "year"
      case .rule: "time"
      }
    return "\(choice.interval) \(unit)\(choice.interval == 1 ? "" : "s")"
  }
  private func intBinding<Value: FixedWidthInteger>(_ path: WritableKeyPath<ScheduleChoice, Value>)
    -> NativeValue<Int>
  { NativeValue({ Int(choice[keyPath: path]) }, { choice[keyPath: path] = Value(clamping: $0) }) }
  private var presetSelection: NativeValue<PickerPreset> {
    NativeValue(
      { currentPickerPreset },
      { preset in
        let (previous, previousPicker) = (choice, currentPickerPreset)
        customMinutes.value = preset == .custom
        switch preset {
        case .interval:
          if previous.frequency != .minutely {
            choice.interval = UInt16(clamping: minuteRange.lowerBound)
          }
          (choice.preset, choice.frequency) = (.custom, .minutely)
        case .custom:
          choice.preset = .custom
          switch previousPicker {
          case .weekdays:
            choice.frequency = .weekly
            choice.weekdays = [.monday, .tuesday, .wednesday, .thursday, .friday]
          case .hourly: choice.frequency = .hourly
          case .daily: choice.frequency = .daily
          case .weekly: choice.frequency = .weekly
          case .interval, .custom: break
          }
          if previousPicker != .custom, previousPicker != .interval { choice.interval = 1 }
        case .hourly: choice.preset = .hourly
        case .daily: choice.preset = .daily
        case .weekdays: choice.preset = .weekdays
        case .weekly: choice.preset = .weekly
        }
      })
  }
  private var frequencySelection: NativeValue<ScheduleFrequency> {
    NativeValue(
      { choice.frequency },
      { frequency in
        if frequency == .minutely {
          customMinutes.value = true
          choice.interval = UInt16(clamping: max(minuteRange.lowerBound, Int(choice.interval)))
        } else if choice.frequency == .minutely {
          choice.interval = 1
        }
        choice.frequency = frequency
      })
  }
  private func weekdays(in ctx: NativeViewContext) -> NativeView {
    let days = hRow(Theme.Spacing.extraSmall)
    for (day, weekday) in Weekday.ordered.enumerated() {
      let name = Calendar.current.weekdaySymbols[(day + 1) % 7]
      days.append(
        ObservedContent(
          { choice.weekdays.contains(weekday) },
          { chosen in
            let button = ctx.button(
              String(name.prefix(1)), help: name, id: "automation-weekday-\(day)"
            ) {
              if choice.weekdays.contains(weekday), choice.weekdays.count > 1 {
                choice.weekdays.removeAll { $0 == weekday }
              } else if !choice.weekdays.contains(weekday) {
                choice.weekdays = Weekday.ordered.filter {
                  $0 == weekday || choice.weekdays.contains($0)
                }
              }
            }
            button.configureAccessibility(label: name, selected: chosen)
            button.styleWeekdayPill(selected: chosen, in: ctx)
            return button
          }), share: 1)
    }
    return ctx.labeledPair("On", days, minimumLeading: 50)
  }
  private var time: NativeValue<Date> {
    NativeValue(
      {
        Calendar.current.date(
          bySettingHour: Int(choice.hour), minute: Int(choice.minute), second: 0,
          of: Date(timeIntervalSince1970: 0)) ?? Date(timeIntervalSince1970: 0)
      },
      { date in
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        if let hour = parts.hour { choice.hour = UInt8(clamping: hour) }
        if let minute = parts.minute { choice.minute = UInt8(clamping: minute) }
      })
  }
  private var monthDays: NativeValue<String> {
    NativeValue(
      { choice.monthDays.map(String.init).joined(separator: ", ") },
      { text in
        let days = text.split(separator: ",").compactMap { Int($0.trimmedSpaces) }
          .filter { (1...31).contains($0) }.map { UInt16(clamping: $0) }
        if !days.isEmpty { choice.monthDays = days }
      })
  }
}
struct AutomationScheduleRows {
  @NativeValue var draft: AutomationDraftState
  let context: AutomationEditorContext
  func makeView(in ctx: NativeViewContext) -> NativeView {
    if let kept = draft.keptRule, draft.schedule == nil {
      return vCol([
        ctx.labeledPair("Repeats", ctx.text(kept)),
        ctx.errDetail(
          "This schedule can’t be edited in this form yet. Choose a frequency to replace it."),
        ctx.button("Choose a new schedule", id: "automation-schedule-replace") {
          draft.schedule = ScheduleChoice()
        },
      ])
    }
    let fields = ScheduleFields(
      choice: NativeValue({ draft.schedule ?? ScheduleChoice() }, { draft.schedule = $0 }),
      anchoredScheduling: context.anchoredScheduling, minuteRange: context.minuteRange,
      offersMinutes: context.offersMinutes, showsEnding: false, rules: context.ruleConversion)
    return vCol([fields.makeView(in: ctx), timeZonePicker($draft.timezone, in: ctx)])
  }
}
struct ScheduleEndFields {
  @NativeValue var choice: ScheduleChoice
  var anchoredScheduling = true
  var inline = false
  func makeView(in ctx: NativeViewContext) -> NativeView {
    ObservedContent(
      { endKind.value },
      { kind in
        var options: [(EndKind, String)] = [(.never, "Never"), (.until, "On date")]
        if anchoredScheduling || kind == .count { options.append((.count, "After")) }
        let picker = ctx.formChoice(
          "Ends", selection: endKind, options: options, identifier: "automation-schedule-end"
        ) { $0 != .count || anchoredScheduling }
        guard let details = details(kind, in: ctx) else { return picker }
        return inline ? ContentPair(picker, details) : vCol([picker, details])
      })
  }
  private func details(_ kind: EndKind, in ctx: NativeViewContext) -> NativeView? {
    switch kind {
    case .never: return nil
    case .until:
      let date = NativeValue<Date>(
        { choice.end.untilDate ?? Date() }, { choice.end = .until(endOfDay($0)) })
      return PageDatePicker(
        "End date", selection: date, identifier: "automation-schedule-until", showsTitle: !inline,
        in: ctx)
    case .count:
      let count = NativeValue<Int>(
        { if case .count(let n) = choice.end { Int(n) } else { 2 } }, { choice.end = .count($0) })
      return ScheduleStepper(
        count, range: 2...9999, identifier: "automation-schedule-count",
        in: ctx.setting(\.isEnabled, ctx.isEnabled && anchoredScheduling)
      ) { "\($0) occurrences" }
    }
  }
  private enum EndKind: Hashable {
    case never, until, count
  }
  private var endKind: NativeValue<EndKind> {
    NativeValue(
      {
        switch choice.end {
        case .never: .never
        case .until: .until
        case .count: .count
        }
      },
      { kind in
        switch kind {
        case .never: choice.end = .never
        case .until: choice.end = .until(endOfDay(Date().addingTimeInterval(7 * 86_400)))
        case .count: choice.end = .count(2)
        }
      })
  }
  private func endOfDay(_ date: Date) -> Date {
    let start = Calendar.current.startOfDay(for: date)
    return Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: start) ?? date
  }
}
struct ScheduleRuleFields {
  @NativeValue var choice: ScheduleChoice
  let rules: ScheduleRuleConversion?
  var anchoredScheduling = true
  static let example =
    "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11,12,13,14,15,16,17;BYMINUTE=0"
  static let hint = "RFC 5545 RRULE, run in the timezone below. Set the end under Ends."
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let field = ctx.textField(
      Self.example,
      text: NativeValue(
        { choice.rule },
        { if $0.replacingOccurrences(of: "\n", with: "") != choice.rule { choice.rule = $0 } }),
      id: "automation-schedule-rule", label: "RRULE string", lines: 1...4)
    field.setFont(.monospaced(size: ctx.font(.body).pointSize))
    field.setEditable(ctx.isEnabled && anchoredScheduling)
    field.setVerbatim(uppercase: true)
    let summary = ObservedContent(
      { choice.rule },
      { ctx.formDetail(rules?.summary($0) ?? Self.hint).named("automation-schedule-rule-summary") })
    return vCol(Theme.Spacing.extraSmall, [field, summary])
  }
}
private func timeZonePicker(_ timezone: NativeValue<String>, in ctx: NativeViewContext)
  -> NativeView
{
  func label(_ zone: String) -> String { zone.replacingOccurrences(of: "_", with: " ") }
  func choice(_ zone: String, title: String) -> TabMenuEntry {
    .item(title, symbol: zone == timezone.value ? "checkmark" : nil) { timezone.value = zone }
  }
  return ObservedContent(
    { timezone.value },
    { value in
      let button = contentMenu(
        label(value), symbol: "chevron.up.chevron.down", iconOnly: false, in: ctx
      ) {
        let current = TimeZone.current.identifier
        let leading = current == "UTC" || current.isEmpty ? ["UTC"] : ["UTC", current]
        var items = leading.map { choice($0, title: label($0)) } + [.divider]
        let grouped = Dictionary(
          grouping: TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") }
        ) { String($0.prefix { $0 != "/" }) }
        for region in grouped.keys.sorted() {
          let options = (grouped[region] ?? []).sorted().map { zone in
            choice(zone, title: label(String(zone.dropFirst(region.count + 1))))
          }
          items.append(.submenu(region, options))
        }
        return items
      }
      return ctx.labeledPair("Timezone", button.named("automation-timezone"))
    })
}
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
      let op = field?.operators.first { $0.operator == condition.operator }
      let emptyVal = op?.isValueless != true && condition.value.trimmedSpaces.isEmpty
      let emptyName = field?.namePlaceholder != nil && (condition.name ?? "").trimmedSpaces.isEmpty
      return emptyVal || emptyName
    }
  }
  var targetMissing: Bool {
    guard let target = event?.target, target.required else { return false }
    return (trigger.target ?? "").trimmedSpaces.isEmpty
  }
}
private enum TriggerPanel: String, Hashable, CaseIterable {
  case trigger, instructions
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
  func makeView(in ctx: NativeViewContext) -> NativeView {
    vCol(
      Theme.Spacing.medium,
      [
        ObservedContent(
          { instructionTitle },
          { title in
            ctx.segmentedPicker(
              "Trigger setup", options: TriggerPanel.allCases,
              label: { $0 == .trigger ? "Trigger" : title }, selection: panel,
              id: "automation-trigger-tabs")
          }),
        ObservedContent(
          { instructionsTooLong && panel.value != .instructions },
          { needed in
            guard needed else { return nil }
            return ContentPair(
              ctx.errDetail(copy.tooLongMessage),
              ctx.button("Edit instructions") { panel.value = .instructions }
            ).named("automation-trigger-too-long-notice")
          }),
        ObservedContent(
          { panel.value },
          {
            switch $0 {
            case .trigger: ObservedContent({ trigger.event }, { _ in triggerSection(in: ctx) })
            case .instructions: instructions(in: ctx)
            }
          }),
      ])
  }
  private func triggerSection(in ctx: NativeViewContext) -> NativeView {
    let event = NativeValue(
      { trigger.event },
      { id in
        guard id != trigger.event else { return }
        if let action = editor.context.switchTriggerEvent { action(id) } else { trigger.event = id }
      })
    let scopeOp: NativeView? =
      template.scopeOperators.count > 1 && copy.event?.scopeIsGroup != true
      ? ctx.formChoice(
        "Where \(copy.scopeLabel)",
        selection: NativeValue<TriggerScopeOperator>(
          { trigger.scopeOperator ?? .is }, { trigger.scopeOperator = $0 }),
        options: template.scopeOperators.map { ($0.operator, $0.label) },
        identifier: "automation-trigger-scope-operator") : nil
    let target = copy.event?.target
    let targetPair = target.map { spec -> NativeView in
      let title = "\(spec.word.capitalizedFirst) (\(spec.label.lowercased()))"
      return ctx.labeledPair(
        title,
        ctx.textField(
          spec.placeholder, text: $trigger.target.orEmpty(), id: "automation-trigger-target",
          label: title))
    }
    let targetHint = target?.hint.map { hint in
      ObservedContent({ copy.targetMissing }, { $0 ? ctx.formDetail(hint) : nil })
    }
    let link = NativeValue(
      { trigger.linkBack }, { (trigger.linkBack, trigger.linkBackTouched) = ($0, true) })
    return ctx.cardSection([
      ObservedContent({ HeaderKey(copy: copy, editor: editor) }, { _ in triggerHeader(in: ctx) }),
      ctx.formChoice(
        "Event", selection: event, options: template.events.map { ($0.id, $0.label) },
        identifier: "automation-trigger-event"),
      scopeOp, scopeRow(in: ctx), targetPair, targetHint,
      TriggerConditionsView(trigger: $trigger, template: template, fields: copy.fields, in: ctx),
      ContentToggle(
        template.linkBackLabel, isOn: link, identifier: "automation-trigger-link-back", in: ctx),
    ])
  }
  private func triggerHeader(in ctx: NativeViewContext) -> NativeView {
    let popover = PullRequestPopover()
    let infoButton = ctx.button(
      "More trigger details", symbol: "info.circle", iconOnly: true, help: copy.details,
      id: "automation-trigger-details"
    ) {}
    infoButton.invoke = { [weak infoButton] in
      guard let infoButton else { return }
      let stack = NativeStack(
        insets: .init(Theme.Spacing.medium), views: [ctx.text(copy.details, style: .callout)])
      let size = CGSize(width: 300, height: min(400, stack.contentSizeThatFits(width: 300).height))
      popover.present(
        NativeScrollPane(content: stack), size: size, from: infoButton, compact: true, in: ctx)
    }
    let line = NativeStack.spread(
      ctx.text(copy.summary).named("automation-trigger-description"), [infoButton],
      spacing: Theme.Spacing.extraSmall, alignment: .start)
    let tags = FlowLayout(
      spacing: Theme.Spacing.small,
      views: [
        mcpTag(in: ctx),
        triggerTag(
          "Untrusted source", symbol: "exclamationmark.triangle.fill", message: copy.sourceWarning,
          tint: .warning, in: ctx
        ).named("automation-trigger-untrusted"),
      ])
    return NativeStack.iconRow(
      contentIcon(
        copy.template.systemImage, size: 22, color: AutomationStyle.brandColor(trigger.source.id)),
      fixed: 32, vCol([line, tags]))
  }
  private func triggerTag(
    _ label: String, symbol: String, message: String, tint: ThemeColor, in ctx: NativeViewContext
  ) -> NativeView {
    let pill = inspectorBadge(label, symbol: symbol, tint: tint, in: ctx)
    pill.explain(message)
    pill.describeContent("\(label): \(message)")
    return pill
  }
  private func mcpTag(in ctx: NativeViewContext) -> NativeView {
    guard let mcp = editor.context.triggerMcp else {
      return triggerTag(
        "MCP required", symbol: "info.circle", message: copy.toolsWarning, tint: .secondary, in: ctx
      ).named("automation-trigger-tools")
    }
    if editor.usesTriggerMcp.value {
      return triggerTag(
        "Uses \(mcp.title) MCP", symbol: "checkmark.circle.fill",
        message: "Every run, and each session it starts, uses your \(mcp.title) MCP service.",
        tint: .success, in: ctx
      ).named("automation-trigger-mcp")
    }
    let help =
      mcp.isConnected
      ? "Runs only work if the agent can reach \(mcp.title). Add your \(mcp.title) MCP service, or give the agent its tools another way."
      : "Sign in to \(mcp.title) in Settings to add it."
    return ctx.button(
      "Add \(mcp.title) MCP", symbol: "powerplug", style: .secondary, help: help,
      id: "automation-trigger-mcp", enabled: mcp.isConnected
    ) { editor.usesTriggerMcp.value = true }
  }
  private func scopeRow(in ctx: NativeViewContext) -> NativeView {
    let title = copy.scopeLabel.capitalizedFirst
    let field = ctx.textField(
      copy.event?.scopePlaceholder ?? template.scopePlaceholder, text: $trigger.scope,
      id: "automation-trigger-scope", label: title)
    let prefix = (copy.event?.scopePrefix).flatMap { $0.isEmpty ? nil : ctx.formDetail($0) }
    let row =
      prefix.map {
        NativeStack.iconRow($0, field, spacing: Theme.Spacing.extraSmall, alignment: .center)
      } ?? field
    return ctx.labeledPair(title, row)
  }
  private func instructions(in ctx: NativeViewContext) -> NativeView {
    vCol(
      Theme.Spacing.medium,
      [
        ObservedContent(
          { WorkflowKey(editor: editor) },
          { _ in editor.showsWorkflowField ? editor.workflowSection(in: ctx) : nil }),
        ObservedContent(
          {
            editor.draft.showsInstructions
              ? (editor.draft.workflow == nil
                ? copy.instructionsLabel : "Additional instructions (optional)") : nil
          },
          { label in
            guard let label else { return nil }
            let placeholder =
              editor.draft.workflow != nil
              ? "Leave empty to run the workflow as saved." : template.instructionsPlaceholder
            return ctx.cardSection(
              label,
              [
                ctx.textField(
                  placeholder, text: $trigger.instructions, id: "automation-trigger-instructions",
                  label: label, lines: 8...14),
                ObservedContent(
                  { instructionsTooLong },
                  {
                    $0
                      ? ctx.errDetail(copy.tooLongMessage).named(
                        "automation-trigger-instructions-limit") : nil
                  }), promptPreview(in: ctx),
              ])
          }),
      ])
  }
  private func promptPreview(in ctx: NativeViewContext) -> NativeView {
    ObservedContent(
      { editor.context.triggerPrompt.isEmpty },
      { empty in
        guard !empty else { return nil }
        return vCol([
          contentDisclosure(
            "Prompt each run sends", identifier: "automation-trigger-prompt-preview",
            expanded: preview, in: ctx
          ) {
            ObservedContent(
              { editor.context.triggerPrompt },
              { reviewText($0, font: ctx.font(.caption1), color: .secondaryText) })
          },
          ctx.button("Edit as a prompt", id: "automation-trigger-edit-prompt") {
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
      (offered, options, selected) = (
        editor.showsWorkflowField, editor.context.workflows, editor.draft.workflow
      )
      locked = editor.draft.workflowLocked
    }
  }
}
extension String {
  fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
private final class TriggerConditionsView: NativeSlot {
  private let (observation, stack) = (NativeObservation(), vCol(Theme.Spacing.medium))
  private var rows: [UUID: NativeView] = [:]
  init(
    trigger: NativeValue<AutomationTriggerDraft>, template: AutomationTriggerTemplate,
    fields: [TriggerConditionField], in ctx: NativeViewContext
  ) {
    super.init(frame: .zero)
    let addBtn = fields.first.flatMap { first in
      first.operators.first.map { op in
        ctx.button("Add condition", symbol: "plus", id: "automation-trigger-add-condition") {
          trigger.value.appendCondition(
            TriggerCondition(field: first.id, operator: op.operator, value: "", name: nil))
        }
      }
    }
    content = vCol([
      stack, addBtn,
      ObservedContent(
        {
          AutomationTriggerCopy(template: template, trigger: trigger.value).hasIncompleteCondition
        },
        {
          $0
            ? ctx.formDetail("Fill in or remove each condition.").named(
              "automation-trigger-empty-condition") : nil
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
              in: ctx)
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
    template: AutomationTriggerTemplate, fields: [TriggerConditionField], in ctx: NativeViewContext
  ) -> NativeView {
    func conditionIndex() -> Int? {
      guard let index = trigger.value.conditionIDs.firstIndex(of: id),
        trigger.value.fields.conditions.indices.contains(index)
      else { return nil }
      return index
    }
    let condition = NativeValue<TriggerCondition>(
      { conditionIndex().map { trigger.value.fields.conditions[$0] } ?? fallback },
      { if let index = conditionIndex() { trigger.value.fields.conditions[index] = $0 } })
    let fieldSelection = NativeValue<String>(
      { condition.value.field },
      { nextID in
        guard nextID != condition.value.field else { return }
        let field = template.fields.first { $0.id == nextID }
        condition.value.field = nextID
        condition.value.operator = field?.operators.first?.operator ?? .is
        condition.value.name = field?.namePlaceholder == nil ? nil : ""
        condition.value.value = ""
      })
    return ObservedContent(
      { RowKey(field: condition.value.field, operation: condition.value.operator) },
      { _ in
        let field = template.fields.first { $0.id == condition.value.field }
        let op = field?.operators.first { $0.operator == condition.value.operator }
        let first = NativeStack.iconRow(
          ctx.formDetail("and"),
          ctx.formChoice(
            "Field", selection: fieldSelection, options: fields.map { ($0.id, $0.label) }),
          trailing: [
            ctx.button(
              "Remove condition", symbol: "xmark", iconOnly: true,
              id: "automation-trigger-remove-\(id)"
            ) { trigger.value.removeCondition(id: id) }
          ],
          spacing: Theme.Spacing.small, alignment: .center)
        return vCol(
          Theme.Spacing.extraSmall,
          [
            first,
            field?.namePlaceholder.map {
              ctx.textField($0, text: condition.name.orEmpty(), label: "Field name")
            },
            ctx.formChoice(
              "Comparison", selection: condition.operator,
              options: (field?.operators ?? []).map { ($0.operator, $0.label) }),
            op?.isValueless != true
              ? ctx.textField(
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
      { (draft.trigger?.worker ?? context.workerDefaults)?[keyPath: field] ?? "" },
      { value in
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
        { draft.trigger?.worker?.agentID ?? draft.agentID },
        { id in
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
              env.errDetail(
                AutomationWorkerText.unapplied(mode, modesApply: context.workerModesApply)),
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
    vCol(Theme.Spacing.extraSmall, [env.formHeading(title), note.map { env.formDetail($0) }])
  }
}
