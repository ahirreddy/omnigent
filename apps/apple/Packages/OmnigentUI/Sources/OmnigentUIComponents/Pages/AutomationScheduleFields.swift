import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The schedule picker, as the web's `ScheduleFields`: the Visual | RRULE switch, then the
/// frequency, the custom unit, interval and days, and the time, or the rule's text. The ending is
/// ``ScheduleEndFields``, which the editor shows on its own row, as the web's Ends. Interval,
/// custom and RRULE schedules and run-count endings need a server with anchored scheduling.
struct ScheduleFields {
  @NativeValue var choice: ScheduleChoice
  var anchoredScheduling = true
  /// The minutes an Interval schedule may repeat every, from the server and where runs go.
  var minuteRange: ClosedRange<Int> = 10...21_960
  /// Custom schedules offer minutes, as where runs go allows schedules under an hour.
  var offersMinutes = true
  /// Includes the ending; the editor shows it on a row of its own.
  var showsEnding = true
  /// Offers the RRULE editor; `nil` shows only the visual controls.
  var rules: ScheduleRuleConversion?
  /// Keeps Custom selected when the user explicitly chooses Custom → Minutes.
  private let customMinutes = NativeValue.local(false)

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

  func makeView(in context: NativeViewContext) -> NativeView {
    let controls = NativeStack(spacing: Theme.Spacing.small)
    if let rules {
      let picker = ScheduleEditorPicker(
        choice: $choice, rules: rules, anchoredScheduling: anchoredScheduling)
      controls.append(picker.makeView(in: context))
    }
    controls.append(
      ObservedContent(
        reading: { Selection(preset: currentPickerPreset, frequency: choice.frequency) },
        render: { _ in
          if choice.isRule {
            return ScheduleRuleFields(
              choice: $choice, rules: rules, anchoredScheduling: anchoredScheduling
            )
            .makeView(in: context)
          }
          return visualFields(in: context)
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

  private func visualFields(in context: NativeViewContext) -> NativeView {
    let controls = NativeStack(spacing: Theme.Spacing.small)
    let activePreset = currentPickerPreset
    let preset = context.formChoice(
      "Frequency", selection: presetSelection, options: presets.map { ($0, $0.title) },
      identifier: "automation-schedule-preset"
    ) { value in
      anchoredScheduling || ![.custom, .interval].contains(value) || activePreset == value
    }
    controls.append(preset)
    if activePreset == .interval {
      controls.append(
        ScheduleStepper(
          intervalBinding, range: minuteRange,
          identifier: "automation-schedule-interval", in: context
        ) { "Every \($0) minutes" })
    }
    if activePreset == .custom { appendCustom(to: controls, in: context) }
    if showsWeekdays { controls.append(weekdays(in: context)) }
    if !isMinutely {
      if isHourly {
        controls.append(
          context.formChoice(
            "At minute", selection: minuteBinding,
            options: (0..<60).map { ($0, $0 < 10 ? ":0\($0)" : ":\($0)") }))
      } else {
        controls.append(
          PageDatePicker(
            choice.preset == .custom ? "Start time" : "Time", selection: time,
            component: .time, identifier: "automation-schedule-time", in: context))
      }
    }
    return controls
  }

  private func appendCustom(to controls: NativeStack, in context: NativeViewContext) {
    let editing = context.setting(\.isEnabled, context.isEnabled && anchoredScheduling)
    controls.append(
      editing.formChoice(
        "Repeats", selection: frequencySelection,
        options: frequencies.map { ($0, $0.title) },
        identifier: "automation-schedule-custom-frequency"))
    controls.append(
      ScheduleStepper(
        intervalBinding, range: intervalRange,
        identifier: "automation-schedule-custom-interval", in: editing
      ) { _ in "Every \(everyText)" })
    if choice.frequency == .yearly {
      controls.append(
        context.formChoice(
          "Month", selection: monthBinding,
          options: (1...12).map { ($0, Calendar.current.monthSymbols[$0 - 1]) }))
    }
    if [.monthly, .yearly].contains(choice.frequency) {
      let field = ContentField("1, 15", value: monthDays.value, in: context) {
        monthDays.value = $0
      }
      field.field.identify("automation-schedule-month-days")
      field.field.describeContent("On")
      controls.append(ContentPair(contentLabel("On", font: context.font(.body)), field))
    }
  }

  /// "1 week", "3 days".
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

  /// Interval and Custom show only on servers that run them, or while chosen.
  private var presets: [PickerPreset] {
    let active = currentPickerPreset
    return PickerPreset.allCases.filter {
      anchoredScheduling || ![.interval, .custom].contains($0) || $0 == active
    }
  }

  private var frequencies: [ScheduleFrequency] {
    ScheduleFrequency.allCases.filter {
      $0 != .rule && ($0 != .minutely || offersMinutes || choice.frequency == .minutely)
    }
  }

  private var intervalRange: ClosedRange<Int> {
    choice.frequency == .minutely ? minuteRange : 1...366
  }

  private var intervalBinding: NativeValue<Int> {
    NativeValue(
      get: { Int(choice.interval) },
      set: { choice.interval = UInt16(clamping: $0) })
  }

  private var minuteBinding: NativeValue<Int> {
    NativeValue(
      get: { Int(choice.minute) },
      set: { choice.minute = UInt8(clamping: $0) })
  }

  private var monthBinding: NativeValue<Int> {
    NativeValue(
      get: { Int(choice.month) },
      set: { choice.month = UInt8(clamping: $0) })
  }

  /// As the web's `changePreset`: Interval starts at the shortest allowed interval, and Custom
  /// carries over the preset's unit and days.
  private var presetSelection: NativeValue<PickerPreset> {
    NativeValue(
      get: { currentPickerPreset },
      set: { preset in
        let previous = choice
        let previousPicker = currentPickerPreset
        switch preset {
        case .interval:
          customMinutes.value = false
          if previous.frequency != .minutely {
            choice.interval = UInt16(clamping: minuteRange.lowerBound)
          }
          choice.preset = .custom
          choice.frequency = .minutely
        case .custom:
          customMinutes.value = true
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
        case .hourly:
          customMinutes.value = false
          choice.preset = .hourly
        case .daily:
          customMinutes.value = false
          choice.preset = .daily
        case .weekdays:
          customMinutes.value = false
          choice.preset = .weekdays
        case .weekly:
          customMinutes.value = false
          choice.preset = .weekly
        }
      })
  }

  /// Minutes start at the shortest allowed interval; leaving them starts over at 1.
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

  private var isMinutely: Bool { choice.isInterval }

  private var isHourly: Bool {
    choice.preset == .hourly || (choice.preset == .custom && choice.frequency == .hourly)
  }

  private var showsWeekdays: Bool {
    choice.preset == .weekly || (choice.preset == .custom && choice.frequency == .weekly)
  }

  /// Monday first, matching rule indices. Calendar symbols start on Sunday.
  private func weekdays(in context: NativeViewContext) -> NativeView {
    let days = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    for (day, weekday) in Weekday.ordered.enumerated() {
      let name = Calendar.current.weekdaySymbols[(day + 1) % 7]
      let selected = ObservedContent(
        reading: { choice.weekdays.contains(weekday) },
        render: { chosen in
          let button = ContentAction(String(name.prefix(1)), in: context) {
            if choice.weekdays.contains(weekday), choice.weekdays.count > 1 {
              choice.weekdays.removeAll { $0 == weekday }
            } else if !choice.weekdays.contains(weekday) {
              choice.weekdays = Weekday.ordered.filter {
                $0 == weekday || choice.weekdays.contains($0)
              }
            }
          }
          button.explain(name)
          button.describeContent(name)
          #if os(macOS)
            button.bezelStyle = .circular
            button.isBordered = chosen
            button.bezelColor = chosen ? context.controlAccent : nil
            button.setAccessibilitySelected(chosen)
          #else
            if chosen {
              button.pageButton(primary: true)
              button.configuration?.cornerStyle = .capsule
              button.configuration?.contentInsets = .zero
              button.accessibilityTraits.insert(.selected)
            }
          #endif
          return button.named("automation-weekday-\(day)")
        })
      days.append(selected, share: 1)
    }
    return ContentPair(contentLabel("On", font: context.font(.body)), days, minimumLeading: 50)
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
        }
        .filter { (1...31).contains($0) }
        .map { UInt16(clamping: $0) }
        if !days.isEmpty { choice.monthDays = days }
      })
  }
}

/// The schedule's frequency and time, or a rule kept as it is until a new one is chosen.
struct AutomationScheduleRows {
  @NativeValue var draft: AutomationDraftState
  let context: AutomationEditorContext

  func makeView(in environment: NativeViewContext) -> NativeView {
    if let kept = draft.keptRule, draft.schedule == nil {
      let repeats = ContentPair(
        contentLabel("Repeats", font: environment.font(.body)),
        contentLabel(kept, font: environment.font(.body)))
      let note = environment.formDetail(
        "This schedule can’t be edited in this form yet. Choose a frequency to replace it.",
        color: .systemRed)
      let replace = ContentAction("Choose a new schedule", in: environment) {
        draft.schedule = ScheduleChoice()
      }
      return NativeStack(
        spacing: Theme.Spacing.small,
        views: [repeats, note, replace.named("automation-schedule-replace")])
    }
    let fields = ScheduleFields(
      choice: NativeValue(
        get: { draft.schedule ?? ScheduleChoice() }, set: { draft.schedule = $0 }),
      anchoredScheduling: context.anchoredScheduling, minuteRange: context.minuteRange,
      offersMinutes: context.offersMinutes, showsEnding: false, rules: context.ruleConversion)
    return NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        fields.makeView(in: environment),
        AutomationTimeZonePicker(timezone: $draft.timezone).makeView(in: environment),
      ])
  }
}

// MARK: - AutomationScheduleEnding

/// A schedule can end on a date or after a set number of runs.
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
          "Ends", selection: endKind, options: options,
          identifier: "automation-schedule-end"
        ) { selected in selected != .count || anchoredScheduling }
        guard let details = details(kind, in: context) else { return picker }
        if inline { return ContentPair(picker, details) }
        return NativeStack(spacing: Theme.Spacing.small, views: [picker, details])
      })
  }

  static func summary(_ end: ScheduleChoice.End) -> String {
    switch end {
    case .never: "Never"
    case .until: "On date"
    case .count(let count): "After \(count) occurrences"
    }
  }

  private func details(_ kind: EndKind, in context: NativeViewContext) -> NativeView? {
    switch kind {
    case .never: return nil
    case .until:
      let date = NativeValue<Date>(
        get: { choice.end.untilDate ?? Date() },
        set: { choice.end = .until(endOfDay($0)) })
      return PageDatePicker(
        "End date", selection: date, identifier: "automation-schedule-until",
        showsTitle: !inline, in: context)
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

  private enum EndKind: Hashable { case never, until, count }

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

// MARK: - AutomationScheduleRuleFields

/// Switching editors keeps the ending and the previous visual choice for unrepresentable rules.
struct ScheduleEditorPicker {
  @NativeValue var choice: ScheduleChoice
  let rules: ScheduleRuleConversion
  var anchoredScheduling = true
  private let before = NativeValue<ScheduleChoice?>.local(nil)

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { choice.isRule },
      render: { isRule in
        let mode = NativeValue<Int>(get: { choice.isRule ? 1 : 0 }, set: { selectRule($0 == 1) })
        let picker = ContentSegments(
          "Schedule editor", labels: ["Visual", "RRULE"], selection: mode, in: context)
        picker.content?.identify("automation-schedule-editor")
        #if os(macOS)
          (picker.content as? NSSegmentedControl)?.setEnabled(
            anchoredScheduling || isRule, forSegment: 1)
        #else
          (picker.content as? UISegmentedControl)?.setEnabled(
            anchoredScheduling || isRule, forSegmentAt: 1)
        #endif
        return picker
      })
  }

  func selectRule(_ toRule: Bool) {
    guard toRule != choice.isRule else { return }
    if toRule {
      guard anchoredScheduling else { return }
      before.value = choice
      var next = choice
      next.rule = rules.text(choice)
      next.preset = .custom
      next.frequency = .rule
      choice = next
    } else {
      var next = rules.visual(choice.rule) ?? before.value ?? ScheduleChoice()
      next.end = choice.end
      choice = next
    }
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
    let field = ContentField(Self.example, text: text, lines: 1...4, in: context)
    field.setFont(.monospacedSystemFont(ofSize: context.font(.body).pointSize, weight: .regular))
    field.setEditable(context.isEnabled && anchoredScheduling)
    field.describeContent("RRULE string")
    field.identifyEditor("automation-schedule-rule")
    field.setVerbatim(uppercase: true)
    let summary = ObservedContent(
      reading: { choice.rule },
      render: { value in
        context.formDetail(rules?.summary(value) ?? Self.hint).named(
          "automation-schedule-rule-summary")
      })
    return NativeStack(spacing: Theme.Spacing.extraSmall, views: [field, summary])
  }

  /// Return adds no second line. Pasted lines stay visible so the check can explain them.
  private var text: NativeValue<String> {
    NativeValue(
      get: { choice.rule },
      set: { text in
        guard text.replacingOccurrences(of: "\n", with: "") != choice.rule else { return }
        choice.rule = text
      })
  }
}

// MARK: - AutomationTimeZonePicker

/// The schedule's Timezone row (the web's timezone combobox): UTC and this device's zone first,
/// then every zone by region, as submenus.
struct AutomationTimeZonePicker {
  @NativeValue var timezone: String

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { timezone },
      render: { value in
        let button = contentMenu(
          Self.label(value), symbol: "chevron.up.chevron.down", iconOnly: false, in: context
        ) {
          entries()
        }
        return ContentPair(
          contentLabel("Timezone", font: context.font(.body)), button.named("automation-timezone"))
      })
  }

  private func entries() -> [TabMenuEntry] {
    let top = Self.leading(current: TimeZone.current.identifier)
    var items = top.map { choice($0, title: Self.label($0)) }
    items.append(.divider)
    for region in Self.regions(TimeZone.knownTimeZoneIdentifiers) {
      let options = region.zones.map { zone in
        choice(zone, title: Self.label(String(zone.dropFirst(region.name.count + 1))))
      }
      items.append(.submenu(region.name, options))
    }
    return items
  }

  private func choice(_ zone: String, title: String) -> TabMenuEntry {
    .action(.init(title: title, symbol: zone == timezone ? "checkmark" : nil) { timezone = zone })
  }

  /// A zone as the web shows it: "America/New York".
  static func label(_ zone: String) -> String {
    zone.replacingOccurrences(of: "_", with: " ")
  }

  /// UTC, then this device's zone when it is another.
  static func leading(current: String) -> [String] {
    current == "UTC" || current.isEmpty ? ["UTC"] : ["UTC", current]
  }

  /// The zones grouped by their region ("Africa", "America"), each sorted; zones without a
  /// region ("UTC") are left to the top of the menu.
  static func regions(_ zones: [String]) -> [(name: String, zones: [String])] {
    let grouped = Dictionary(grouping: zones.filter { $0.contains("/") }) {
      String($0.prefix { $0 != "/" })
    }
    return grouped.keys.sorted().map { (name: $0, zones: (grouped[$0] ?? []).sorted()) }
  }
}
