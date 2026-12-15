import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
        get: {
          if case .until(let date) = choice.end { return date }
          return Date()
        }, set: { choice.end = .until(endOfDay($0)) })
      return PageDatePicker(
        "End date", selection: date, identifier: "automation-schedule-until",
        showsTitle: !inline, in: context)
    case .count:
      let count = NativeValue<Int>(
        get: {
          if case .count(let count) = choice.end { return count }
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
