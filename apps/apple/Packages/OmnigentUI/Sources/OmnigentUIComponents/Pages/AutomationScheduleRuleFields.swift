import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
