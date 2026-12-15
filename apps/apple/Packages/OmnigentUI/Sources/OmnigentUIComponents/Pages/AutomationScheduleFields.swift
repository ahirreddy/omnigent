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

  func makeView(in context: NativeViewContext) -> NativeView {
    let controls = NativeStack(spacing: Theme.Spacing.small)
    if let rules {
      let picker = ScheduleEditorPicker(
        choice: $choice, rules: rules, anchoredScheduling: anchoredScheduling)
      controls.append(picker.makeView(in: context))
    }
    controls.append(
      ObservedContent(
        reading: { Selection(preset: choice.preset, frequency: choice.frequency) },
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
    let preset: ScheduleChoice.Preset
    let frequency: ScheduleChoice.Frequency
  }

  private func visualFields(in context: NativeViewContext) -> NativeView {
    let controls = NativeStack(spacing: Theme.Spacing.small)
    let preset = context.formChoice(
      "Frequency", selection: presetSelection, options: presets.map { ($0, $0.title) },
      identifier: "automation-schedule-preset"
    ) { value in
      anchoredScheduling || ![.custom, .interval].contains(value) || choice.preset == value
    }
    controls.append(preset)
    if choice.preset == .interval {
      controls.append(
        ScheduleStepper(
          $choice.interval, range: minuteRange,
          identifier: "automation-schedule-interval", in: context
        ) { "Every \($0) minutes" })
    }
    if choice.preset == .custom { appendCustom(to: controls, in: context) }
    if showsWeekdays { controls.append(weekdays(in: context)) }
    if !isMinutely {
      if isHourly {
        controls.append(
          context.formChoice(
            "At minute", selection: $choice.minute,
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
        $choice.interval, range: intervalRange,
        identifier: "automation-schedule-custom-interval", in: editing
      ) { _ in "Every \(everyText)" })
    if choice.frequency == .yearly {
      controls.append(
        context.formChoice(
          "Month", selection: $choice.month,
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
  private var presets: [ScheduleChoice.Preset] {
    ScheduleChoice.Preset.allCases.filter {
      anchoredScheduling || ![.interval, .custom].contains($0) || $0 == choice.preset
    }
  }

  private var frequencies: [ScheduleChoice.Frequency] {
    ScheduleChoice.Frequency.allCases.filter {
      $0 != .rule && ($0 != .minutely || offersMinutes || choice.frequency == .minutely)
    }
  }

  private var intervalRange: ClosedRange<Int> {
    choice.frequency == .minutely ? minuteRange : 1...366
  }

  /// As the web's `changePreset`: Interval starts at the shortest allowed interval, and Custom
  /// carries over the preset's unit and days.
  private var presetSelection: NativeValue<ScheduleChoice.Preset> {
    NativeValue(
      get: { choice.preset },
      set: { preset in
        let previous = choice
        choice.preset = preset
        switch preset {
        case .interval:
          if previous.frequency != .minutely { choice.interval = minuteRange.lowerBound }
          choice.frequency = .minutely
        case .custom:
          switch previous.preset {
          case .weekdays:
            choice.frequency = .weekly
            choice.weekdays = [0, 1, 2, 3, 4]
          case .hourly: choice.frequency = .hourly
          case .daily: choice.frequency = .daily
          case .weekly: choice.frequency = .weekly
          case .interval, .custom: break
          }
          if previous.preset != .custom, previous.preset != .interval { choice.interval = 1 }
        case .hourly, .daily, .weekdays, .weekly:
          break
        }
      })
  }

  /// Minutes start at the shortest allowed interval; leaving them starts over at 1.
  private var frequencySelection: NativeValue<ScheduleChoice.Frequency> {
    NativeValue(
      get: { choice.frequency },
      set: { frequency in
        if frequency == .minutely {
          choice.interval = max(minuteRange.lowerBound, choice.interval)
        } else if choice.frequency == .minutely {
          choice.interval = 1
        }
        choice.frequency = frequency
      })
  }

  private var isMinutely: Bool {
    choice.preset == .interval || (choice.preset == .custom && choice.frequency == .minutely)
  }

  private var isHourly: Bool {
    choice.preset == .hourly || (choice.preset == .custom && choice.frequency == .hourly)
  }

  private var showsWeekdays: Bool {
    choice.preset == .weekly || (choice.preset == .custom && choice.frequency == .weekly)
  }

  /// Monday first, matching rule indices. Calendar symbols start on Sunday.
  private func weekdays(in context: NativeViewContext) -> NativeView {
    let days = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    for day in 0..<7 {
      let name = Calendar.current.weekdaySymbols[(day + 1) % 7]
      let selected = ObservedContent(
        reading: { choice.weekdays.contains(day) },
        render: { chosen in
          let button = ContentAction(String(name.prefix(1)), in: context) {
            if choice.weekdays.contains(day), choice.weekdays.count > 1 {
              choice.weekdays.remove(day)
            } else {
              choice.weekdays.insert(day)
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
          bySettingHour: choice.hour, minute: choice.minute, second: 0,
          of: Date(timeIntervalSince1970: 0)
        ) ?? Date(timeIntervalSince1970: 0)
      },
      set: { date in
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        choice.hour = parts.hour ?? choice.hour
        choice.minute = parts.minute ?? choice.minute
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
