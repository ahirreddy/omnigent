import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// State for the session goal sheet.
nonisolated public struct GoalSheetState: Hashable, Sendable {
  /// How the session takes a goal.
  public enum Mode: Hashable, Sendable {
    /// Set, pause and clear through the server, with progress.
    case managed(goal: ComposerGoal?)
    /// Started as a `/goal` message to `backend`.
    case command(backend: String, goal: ComposerGoal? = nil)
  }
  /// How the goal is managed.
  public var mode: Mode
  /// Whether a request is in flight.
  public var isBusy: Bool
  /// The latest failure message, if any.
  public var errorMessage: String?
  /// Whether the viewer can only read the goal.
  public var isReadOnly: Bool
  /// Creates goal sheet state.
  public init(
    mode: Mode, isBusy: Bool = false, errorMessage: String? = nil, isReadOnly: Bool = false
  ) {
    (self.mode, self.isBusy) = (mode, isBusy)
    (self.errorMessage, self.isReadOnly) = (errorMessage, isReadOnly)
  }
  /// The current goal reported by the host.
  public var goal: ComposerGoal? {
    switch mode {
    case .managed(let goal), .command(_, let goal): goal
    }
  }
}
/// Actions invoked by ``GoalSheet``.
public struct GoalSheetActions {
  /// Saves the objective and token cap, or starts the command goal.
  public var submit: @MainActor (String, UInt64?) -> Void
  /// Pauses (`false`) or resumes (`true`) a managed goal.
  public var setActive: (@MainActor (Bool) -> Void)?
  /// Clears a managed goal.
  public var clear: (@MainActor () -> Void)?
  /// Closes the sheet.
  public var dismiss: @MainActor () -> Void
  /// Creates goal sheet actions.
  public init(
    submit: @escaping @MainActor (String, UInt64?) -> Void,
    setActive: (@MainActor (Bool) -> Void)? = nil, clear: (@MainActor () -> Void)? = nil,
    dismiss: @escaping @MainActor () -> Void
  ) {
    (self.submit, self.setActive, self.clear, self.dismiss) = (submit, setActive, clear, dismiss)
  }
}
/// Sets, pauses or clears the session's goal, or starts a `/goal` command.
public struct GoalSheet {
  fileprivate let state: GoalSheetState
  fileprivate let actions: GoalSheetActions
  /// Presents the current goal and its available controls.
  public init(state: GoalSheetState, actions: GoalSheetActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Mounts the native goal form.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    GoalForm(self, in: context)
  }
  /// Receives provider updates without replacing user edits.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? GoalForm)?.apply(self, in: context)
  }
}
private final class GoalForm: NativeSlot {
  private var input: GoalSheet
  private var state: GoalSheetState { input.state }
  private let (objective, budget): (NativeValue<String>, NativeValue<String>)
  private let (heading, details, buttons) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (objectiveField, budgetField): (ContentField, ContentField)
  private let budgetRow: NativeView
  init(_ next: GoalSheet, in ctx: NativeViewContext) {
    input = next
    objective = .local(next.state.goal?.objective ?? "")
    budget = .local(next.state.goal?.tokenBudget.map(String.init) ?? "")
    let prompt = if case .command = next.state.mode { "Keep working until" } else { "Objective" }
    objectiveField = ContentField(prompt, text: objective, lines: 2...6, in: ctx)
    budgetField = ContentField("No limit", text: budget, in: ctx)
    budgetRow = ContentPair(ctx.text("Token budget"), budgetField)
    super.init(frame: .zero)
    identify("goal-sheet")
    objectiveField.identifyEditor("goal-objective")
    budgetField.identifyEditor("goal-token-budget")
    budgetField.setComposerKeyboard(url: false)
    let pad = Gap.extraLarge
    let fields = vCol(Gap.large, insets: .init(pad), [heading, objectiveField, budgetRow, details])
    let page = vCol(Gap.medium)
    page.append(NativeScrollPane(content: fields), share: 1)
    page.append(
      NativeStack(insets: .init(leading: pad, bottom: pad, trailing: pad), views: [buttons]))
    content = page
    apply(next, in: ctx)
  }
  func apply(_ next: GoalSheet, in ctx: NativeViewContext) {
    let old = state.goal
    input = next
    let nextObj = state.goal?.objective ?? ""
    let nextCap = state.goal?.tokenBudget.map(String.init) ?? ""
    if objective.value == old?.objective ?? "" { objective.value = nextObj }
    if budget.value == old?.tokenBudget.map(String.init) ?? "" { budget.value = nextCap }
    let editable = !state.isReadOnly && ctx.isEnabled
    objectiveField.setEditable(editable)
    budgetField.setEditable(editable)
    budgetRow.isHidden = if case .managed = state.mode { false } else { true }
    heading.content = ctx.text(title, style: .title3, weight: .semibold)
    let status = vCol()
    if let goal = state.goal {
      status.append(ContentPair(ctx.formDetail("Status"), ctx.text(goal.statusLabel)))
      if case .managed = state.mode, !goal.usage.isEmpty {
        status.append(ContentPair(ctx.formDetail("Used"), ctx.text(goal.usage)))
      }
    }
    if let err = state.errorMessage {
      status.append(ctx.note(err, "exclamationmark.triangle", color: ctx.tint(Theme.failure)))
    }
    (details.content, details.isHidden) = (status, status.subviews.isEmpty)
    buttons.content = controls(in: ctx)
  }
  private func controls(in ctx: NativeViewContext) -> NativeView {
    let actions = input.actions
    let row = hRow(Gap.medium)
    let values = ctx.setting(\.isEnabled, !state.isBusy && ctx.isEnabled)
    if let goal = state.goal, !state.isReadOnly {
      if let clear = actions.clear { row.append(values.actionButton("Clear Goal", action: clear)) }
      if let setActive = actions.setActive, goal.canPause || goal.canResume {
        let label = goal.canPause ? "Pause" : "Resume"
        row.append(values.actionButton(label) { setActive(!goal.canPause) })
      }
    }
    row.appendSpace()
    if state.isBusy { row.append(inspectorSpinner(compact: true)) }
    let cancel = NativeButton("Cancel", role: .cancel, pressed: actions.dismiss)
    cancel.isEnabled = ctx.isEnabled
    row.append(cancel)
    row.append(
      observing(
        { [weak self] in self?.canSubmit ?? false },
        { [weak self] ok in
          guard let self else { return nil }
          let btn = NativeButton(submitTitle, role: .primary, id: "goal-submit") { [weak self] in
            if let self, canSubmit { input.actions.submit(objective.value, tokenBudget) }
          }
          btn.isEnabled = values.isEnabled && ok
          return btn
        }))
    return row
  }
  private var tokenBudget: UInt64? { UInt64(budget.value.trimmedSpaces.replacing(",", with: "")) }
  private var canSubmit: Bool {
    !state.isBusy && !state.isReadOnly && (budget.value.trimmedSpaces.isEmpty || tokenBudget != nil)
      && !objective.value.trimmed.isEmpty
  }
  private var title: String {
    switch state.mode {
    case .managed(let goal): goal == nil ? "Set a goal" : "Goal"
    case .command(let backend, let goal):
      goal == nil ? "Start a \(backend) goal" : "\(backend) goal"
    }
  }
  private var submitTitle: String {
    switch state.mode {
    case .managed(let goal): goal == nil ? "Set Goal" : "Update Goal"
    case .command(_, let goal): goal == nil ? "Start Goal" : "Update Goal"
    }
  }
}
