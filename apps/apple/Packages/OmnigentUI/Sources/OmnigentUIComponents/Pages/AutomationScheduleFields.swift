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
    case interval
    case hourly
    case daily
    case weekdays
    case weekly
    case custom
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let controls = NativeStack.column()
    if let rules { controls.append(editorPicker(rules: rules, in: context)) }
    controls.append(
      ObservedContent(
        reading: { Selection(preset: currentPickerPreset, frequency: choice.frequency) },
        render: { _ in
          choice.isRule
            ? ScheduleRuleFields(
              choice: $choice, rules: rules, anchoredScheduling: anchoredScheduling
            ).makeView(in: context) : visualFields(in: context)
        }))
    if showsEnding {
      controls.append(
        ScheduleEndFields(choice: $choice, anchoredScheduling: anchoredScheduling)
          .makeView(in: context))
    }
    return controls
  }

  private struct Selection: Equatable {
    let preset: PickerPreset
    let frequency: ScheduleFrequency
  }

  private func editorPicker(rules: ScheduleRuleConversion, in context: NativeViewContext)
    -> NativeView
  {
    ObservedContent(
      reading: { choice.isRule },
      render: { isRule in
        let mode = NativeValue<Int>(
          get: { choice.isRule ? 1 : 0 },
          set: { toRule in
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
          "Schedule editor", labels: ["Visual", "RRULE"], selection: mode, in: context)
        picker.content?.identify("automation-schedule-editor")
        (picker.content as? NativeSegments)?.setSegmentEnabled(anchoredScheduling || isRule, at: 1)
        return picker
      })
  }

  private func visualFields(in context: NativeViewContext) -> NativeView {
    let controls = NativeStack.column()
    let activePreset = currentPickerPreset
    let presets = PickerPreset.allCases.filter {
      anchoredScheduling || ![.interval, .custom].contains($0) || $0 == activePreset
    }
    controls.append(
      context.formChoice(
        "Frequency", selection: presetSelection, options: presets.map { ($0, $0.title) },
        identifier: "automation-schedule-preset"
      ) { anchoredScheduling || ![.custom, .interval].contains($0) || activePreset == $0 })
    if activePreset == .interval {
      controls.append(
        ScheduleStepper(
          intBinding(\.interval), range: minuteRange, identifier: "automation-schedule-interval",
          in: context
        ) { "Every \($0) minutes" })
    }
    if activePreset == .custom { appendCustom(to: controls, in: context) }
    if choice.preset == .weekly || (choice.preset == .custom && choice.frequency == .weekly) {
      controls.append(weekdays(in: context))
    }
    if !choice.isInterval {
      if choice.preset == .hourly || (choice.preset == .custom && choice.frequency == .hourly) {
        controls.append(
          context.formChoice(
            "At minute", selection: intBinding(\.minute),
            options: (0..<60).map { ($0, $0 < 10 ? ":0\($0)" : ":\($0)") }))
      } else {
        controls.append(
          PageDatePicker(
            choice.preset == .custom ? "Start time" : "Time", selection: time, component: .time,
            identifier: "automation-schedule-time", in: context))
      }
    }
    return controls
  }

  private func appendCustom(to controls: NativeStack, in context: NativeViewContext) {
    let editing = context.setting(\.isEnabled, context.isEnabled && anchoredScheduling)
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
        context.formChoice(
          "Month", selection: intBinding(\.month),
          options: (1...12).map { ($0, Calendar.current.monthSymbols[$0 - 1]) }))
    }
    if [.monthly, .yearly].contains(choice.frequency) {
      let field = ContentField("1, 15", value: monthDays.value, in: context) {
        monthDays.value = $0
      }
      field.field.identify("automation-schedule-month-days")
      field.field.describeContent("On")
      controls.append(context.labeledPair("On", field))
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

  private func intBinding<Value: FixedWidthInteger>(
    _ path: WritableKeyPath<ScheduleChoice, Value>
  ) -> NativeValue<Int> {
    NativeValue(
      get: { Int(choice[keyPath: path]) }, set: { choice[keyPath: path] = Value(clamping: $0) })
  }

  private var presetSelection: NativeValue<PickerPreset> {
    NativeValue(
      get: { currentPickerPreset },
      set: { preset in
        let previous = choice
        let previousPicker = currentPickerPreset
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
            (choice.frequency, choice.weekdays) = (
              .weekly, [.monday, .tuesday, .wednesday, .thursday, .friday]
            )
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
      get: { choice.frequency },
      set: { frequency in
        if frequency == .minutely {
          customMinutes.value = true
          choice.interval = UInt16(clamping: max(minuteRange.lowerBound, Int(choice.interval)))
        } else if choice.frequency == .minutely {
          choice.interval = 1
        }
        choice.frequency = frequency
      })
  }

  private func weekdays(in context: NativeViewContext) -> NativeView {
    let days = NativeStack.row(spacing: Theme.Spacing.extraSmall)
    for (day, weekday) in Weekday.ordered.enumerated() {
      let name = Calendar.current.weekdaySymbols[(day + 1) % 7]
      days.append(
        ObservedContent(
          reading: { choice.weekdays.contains(weekday) },
          render: { chosen in
            let button = context.button(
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
            button.styleWeekdayPill(selected: chosen, in: context)
            return button
          }), share: 1)
    }
    return context.labeledPair("On", days, minimumLeading: 50)
  }

  private var time: NativeValue<Date> {
    NativeValue(
      get: {
        Calendar.current.date(
          bySettingHour: Int(choice.hour), minute: Int(choice.minute), second: 0,
          of: Date(timeIntervalSince1970: 0)
        ) ?? Date(timeIntervalSince1970: 0)
      },
      set: { date in
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        if let hour = parts.hour { choice.hour = UInt8(clamping: hour) }
        if let minute = parts.minute { choice.minute = UInt8(clamping: minute) }
      })
  }

  private var monthDays: NativeValue<String> {
    NativeValue(
      get: { choice.monthDays.map(String.init).joined(separator: ", ") },
      set: { text in
        let days = text.split(separator: ",").compactMap {
          Int($0.trimmingCharacters(in: .whitespaces))
        }.filter { (1...31).contains($0) }.map { UInt16(clamping: $0) }
        if !days.isEmpty { choice.monthDays = days }
      })
  }
}

struct AutomationScheduleRows {
  @NativeValue var draft: AutomationDraftState
  let context: AutomationEditorContext

  func makeView(in environment: NativeViewContext) -> NativeView {
    if let kept = draft.keptRule, draft.schedule == nil {
      return NativeStack.column([
        environment.labeledPair("Repeats", environment.text(kept)),
        environment.formDetail(
          "This schedule can’t be edited in this form yet. Choose a frequency to replace it.",
          color: .systemRed),
        environment.button("Choose a new schedule", id: "automation-schedule-replace") {
          draft.schedule = ScheduleChoice()
        },
      ])
    }
    let fields = ScheduleFields(
      choice: NativeValue(
        get: { draft.schedule ?? ScheduleChoice() }, set: { draft.schedule = $0 }),
      anchoredScheduling: context.anchoredScheduling, minuteRange: context.minuteRange,
      offersMinutes: context.offersMinutes, showsEnding: false, rules: context.ruleConversion)
    return NativeStack.column([
      fields.makeView(in: environment), timeZonePicker($draft.timezone, in: environment),
    ])
  }
}

struct ScheduleEndFields {
  @NativeValue var choice: ScheduleChoice
  var anchoredScheduling = true
  var inline = false

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { endKind.value },
      render: { kind in
        var options: [(EndKind, String)] = [(.never, "Never"), (.until, "On date")]
        if anchoredScheduling || kind == .count { options.append((.count, "After")) }
        let picker = context.formChoice(
          "Ends", selection: endKind, options: options, identifier: "automation-schedule-end"
        ) { $0 != .count || anchoredScheduling }
        guard let details = details(kind, in: context) else { return picker }
        return inline ? ContentPair(picker, details) : NativeStack.column([picker, details])
      })
  }

  private func details(_ kind: EndKind, in context: NativeViewContext) -> NativeView? {
    switch kind {
    case .never: return nil
    case .until:
      let date = NativeValue<Date>(
        get: { choice.end.untilDate ?? Date() }, set: { choice.end = .until(endOfDay($0)) })
      return PageDatePicker(
        "End date", selection: date, identifier: "automation-schedule-until", showsTitle: !inline,
        in: context)
    case .count:
      let count = NativeValue<Int>(
        get: {
          if case .count(let count) = choice.end { return Int(count) }
          return 2
        }, set: { choice.end = .count($0) })
      return ScheduleStepper(
        count, range: 2...9999, identifier: "automation-schedule-count",
        in: context.setting(\.isEnabled, context.isEnabled && anchoredScheduling)
      ) { "\($0) occurrences" }
    }
  }

  private enum EndKind: Hashable {
    case never
    case until
    case count
  }

  private var endKind: NativeValue<EndKind> {
    NativeValue(
      get: {
        switch choice.end {
        case .never: .never
        case .until: .until
        case .count: .count
        }
      },
      set: { kind in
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let field = context.textField(
      Self.example,
      text: NativeValue(
        get: { choice.rule },
        set: { value in
          guard value.replacingOccurrences(of: "\n", with: "") != choice.rule else { return }
          choice.rule = value
        }), id: "automation-schedule-rule", label: "RRULE string", lines: 1...4)
    field.setFont(.monospaced(size: context.font(.body).pointSize))
    field.setEditable(context.isEnabled && anchoredScheduling)
    field.setVerbatim(uppercase: true)
    let summary = ObservedContent(
      reading: { choice.rule },
      render: {
        context.formDetail(rules?.summary($0) ?? Self.hint)
          .named("automation-schedule-rule-summary")
      })
    return NativeStack.column(spacing: Theme.Spacing.extraSmall, [field, summary])
  }
}

private func timeZonePicker(_ timezone: NativeValue<String>, in context: NativeViewContext)
  -> NativeView
{
  func label(_ zone: String) -> String { zone.replacingOccurrences(of: "_", with: " ") }
  func choice(_ zone: String, title: String) -> TabMenuEntry {
    .item(title, symbol: zone == timezone.value ? "checkmark" : nil) { timezone.value = zone }
  }
  return ObservedContent(
    reading: { timezone.value },
    render: { value in
      let button = contentMenu(
        label(value), symbol: "chevron.up.chevron.down", iconOnly: false, in: context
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
      return context.labeledPair("Timezone", button.named("automation-timezone"))
    })
}
