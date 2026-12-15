import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

/// Generic data for the composer and Automations screens sweep E changed.
@MainActor
extension SweepLookFixtures {
  /// A Codex native draft that runs as a shell command, with the agent working and two
  /// background shells still running.
  static func shellComposer(in values: NativeViewContext) -> NativeView {
    var state = ComposerViewState(purpose: .session)
    state.isRunning = true
    state.shellHint = ComposerShellHint()
    var tray = ComposerTray()
    tray.indicators = ComposerTaskIndicators(backgroundTasks: 2)
    tray.indicators.agentWorking = true
    state.tray = tray
    return NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
      views: [
        ComposerView(
          draft: .constant("!git status --short"), state: state,
          actions: ComposerActions(send: {})
        ).makeView(in: values),
        ComposerView(
          draft: .constant("!ls @src/app.swift"), state: refusedShell,
          actions: ComposerActions(send: {})
        ).makeView(in: values),
      ])
  }

  private static var refusedShell: ComposerViewState {
    var state = ComposerViewState(purpose: .session)
    state.mentions = ["src/app.swift"]
    state.shellHint = ComposerShellHint(
      refusal: "Shell commands can't include @mentions; remove them or drop the leading `!`.")
    return state
  }

  /// The Automations list with its Sort By menu beside the filter.
  static func automationsSorted(in values: NativeViewContext) -> NativeView {
    var actions = AutomationsActions()
    actions.filter = { _, _ in }
    actions.sort = { _ in }
    actions.clone = { _ in }
    actions.edit = { _ in }
    actions.create = {}
    return AutomationsView(state: PreviewData.automations, actions: actions).makeView(in: values)
  }
}
