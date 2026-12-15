import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

/// Generic data for the screens sweep G added.
@MainActor
extension SweepLookFixtures {
  /// The schedule picker on RRULE text: a weekday business-hours rule with no phrase of its own,
  /// and a daily rule with its summary.
  static func rruleEditor(in values: NativeViewContext) -> NativeView {
    let conversion = ScheduleRuleConversion(
      text: { _ in "" }, visual: { _ in nil },
      summary: { $0.hasPrefix("FREQ=DAILY") ? "Every day at 8:30 AM" : nil })
    let hours = ScheduleChoice(
      preset: .custom, frequency: .rule,
      rule: "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11,12,13,14,15,16,17;BYMINUTE=0")
    let daily = ScheduleChoice(
      preset: .custom, frequency: .rule, rule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=30")
    let hourly = ScheduleFields(choice: .local(hours), showsEnding: false, rules: conversion)
    let morning = ScheduleFields(choice: .local(daily), showsEnding: false, rules: conversion)
    return LookFixtures.settings(
      NativeStack(
        spacing: Theme.Spacing.medium,
        views: [
          values.formSection("Schedule", views: [hourly.makeView(in: values)]),
          values.formSection(views: [morning.makeView(in: values)]),
        ]))
  }

  /// The floating New Agent panel's composer: the window is its card, its footer sits under a
  /// line, and Command-Return shows beside Send.
  static func floatingPanel(in values: NativeViewContext) -> NativeView {
    var state = PreviewData.startComposer
    state.submitWithCommandReturn = true
    let composer = ComposerView(
      draft: .constant("Summarize this week's open issues and propose a plan"), state: state,
      actions: ComposerActions(send: {})
    ).makeView(in: values.setting(\.composerFillsWindow, true))
    return NativeStack(
      insets: .init(top: 24, leading: 12, bottom: 0, trailing: 12), views: [composer])
  }
}
