import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The goal sheet's state (web `GoalDialog`, `CommandGoalDialog`).
nonisolated public struct GoalSheetState: Hashable, Sendable {
  /// How the session takes a goal.
  public enum Mode: Hashable, Sendable {
    /// Set, pause and clear through the server, with progress; `goal` is the current one.
    case managed(goal: ComposerGoal?)
    /// Started as a `/goal` message to `backend` ("Claude", "Codex").
    case command(backend: String, goal: ComposerGoal? = nil)
  }

  /// The mode.
  public var mode: Mode
  /// A request is in flight.
  public var isBusy: Bool
  /// The latest failure.
  public var errorMessage: String?
  /// The viewer can only read the goal.
  public var isReadOnly: Bool

  /// Creates a state.
  /// - Parameters:
  ///   - mode: Mode.
  ///   - isBusy: Busy.
  ///   - errorMessage: Failure.
  ///   - isReadOnly: Read-only.
  public init(
    mode: Mode, isBusy: Bool = false, errorMessage: String? = nil, isReadOnly: Bool = false
  ) {
    self.mode = mode
    self.isBusy = isBusy
    self.errorMessage = errorMessage
    self.isReadOnly = isReadOnly
  }

  /// The current goal the host reported.
  public var goal: ComposerGoal? {
    switch mode {
    case .managed(let goal), .command(_, let goal): goal
    }
  }
}

/// The goal sheet's actions.
public struct GoalSheetActions {
  /// Saves the objective and token cap, or starts the command goal.
  public var submit: @MainActor (String, UInt64?) -> Void
  /// Pauses (`false`) or resumes (`true`) a managed goal.
  public var setActive: (@MainActor (Bool) -> Void)?
  /// Clears a managed goal.
  public var clear: (@MainActor () -> Void)?
  /// Closes the sheet.
  public var dismiss: @MainActor () -> Void

  /// Creates actions.
  /// - Parameters:
  ///   - submit: Save or start.
  ///   - setActive: Pause or resume.
  ///   - clear: Clear.
  ///   - dismiss: Close.
  public init(
    submit: @escaping @MainActor (String, UInt64?) -> Void,
    setActive: (@MainActor (Bool) -> Void)? = nil, clear: (@MainActor () -> Void)? = nil,
    dismiss: @escaping @MainActor () -> Void
  ) {
    self.submit = submit
    self.setActive = setActive
    self.clear = clear
    self.dismiss = dismiss
  }
}

/// Sets, pauses or clears the session's goal, or starts a `/goal` on harnesses that take it as a
/// command.
public struct GoalSheet {
  fileprivate let state: GoalSheetState
  fileprivate let actions: GoalSheetActions
  /// Presents the current goal and its available controls.
  public init(state: GoalSheetState, actions: GoalSheetActions) {
    self.state = state
    self.actions = actions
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
  private let objective: NativeValue<String>
  private let budget: NativeValue<String>
  private let heading = NativeSlot(frame: .zero)
  private let objectiveField: ContentField
  private let budgetField: ContentField
  private let details = NativeSlot(frame: .zero)
  private let buttons = NativeSlot(frame: .zero)
  private let budgetRow: NativeView

  init(_ next: GoalSheet, in context: NativeViewContext) {
    input = next
    objective = .local(next.state.goal?.objective ?? "")
    budget = .local(next.state.goal?.tokenBudget.map(String.init) ?? "")
    let title: String
    if case .command = next.state.mode { title = "Keep working until" } else { title = "Objective" }
    objectiveField = ContentField(title, text: objective, lines: 2...6, in: context)
    budgetField = ContentField("No limit", text: budget, in: context)
    budgetRow = ContentPair(contentLabel("Token budget", font: context.font(.body)), budgetField)
    super.init(frame: .zero)
    identify("goal-sheet")
    objectiveField.identifyEditor("goal-objective")
    budgetField.identifyEditor("goal-token-budget")
    #if os(iOS)
      budgetField.field.keyboardType = .numberPad
    #endif
    let fields = NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.extraLarge),
      views: [heading, objectiveField, budgetRow, details])
    let page = NativeStack(spacing: Theme.Spacing.medium)
    page.append(NativeScrollPane(content: fields), share: 1)
    page.append(
      NativeStack(
        insets: .init(
          leading: Theme.Spacing.extraLarge,
          bottom: Theme.Spacing.extraLarge, trailing: Theme.Spacing.extraLarge), views: [buttons]))
    content = page
    apply(next, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: GoalSheet, in context: NativeViewContext) {
    let old = state.goal
    input = next
    if objective.value == old?.objective ?? "" { objective.value = state.goal?.objective ?? "" }
    if budget.value == old?.tokenBudget.map(String.init) ?? "" {
      budget.value = state.goal?.tokenBudget.map(String.init) ?? ""
    }
    let editable = !state.isReadOnly && context.isEnabled
    objectiveField.setEditable(editable)
    budgetField.setEditable(editable)
    if case .managed = state.mode { budgetRow.isHidden = false } else { budgetRow.isHidden = true }
    heading.content = contentLabel(title, font: context.font(.title3, weight: .semibold))
    let status = NativeStack(spacing: Theme.Spacing.small)
    if let goal = state.goal {
      status.append(
        ContentPair(
          context.formDetail("Status"),
          contentLabel(goal.statusLabel, font: context.font(.body))))
      if case .managed = state.mode, !goal.usage.isEmpty {
        status.append(
          ContentPair(
            context.formDetail("Used"), contentLabel(goal.usage, font: context.font(.body))))
      }
    }
    if let error = state.errorMessage {
      status.append(
        contentCaption(
          error, symbol: "exclamationmark.triangle", in: context,
          color: Theme.failure.resolve(in: context)))
    }
    details.content = status
    details.isHidden = status.subviews.isEmpty
    buttons.content = controls(in: context)
  }

  private func controls(in context: NativeViewContext) -> NativeView {
    let actions = input.actions
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    let values = context.setting(\.isEnabled, !state.isBusy && context.isEnabled)
    if let goal = state.goal, !state.isReadOnly {
      if let clear = actions.clear {
        row.append(ContentAction("Clear Goal", in: values, action: clear))
      }
      if let setActive = actions.setActive, goal.canPause || goal.canResume {
        row.append(
          ContentAction(goal.canPause ? "Pause" : "Resume", in: values) {
            setActive(!goal.canPause)
          })
      }
    }
    row.appendSpace()
    if state.isBusy { row.append(inspectorSpinner(compact: true)) }
    let cancel = ContentAction("Cancel", in: context, action: actions.dismiss)
    #if os(macOS)
      cancel.keyEquivalent = "\u{1b}"
    #endif
    row.append(cancel)
    row.append(
      ObservedContent(
        reading: { [weak self] in self?.canSubmit ?? false },
        render: { [weak self] enabled in
          guard let self else { return nil }
          let button = ContentAction(
            self.submitTitle, in: values.setting(\.isEnabled, values.isEnabled && enabled)
          ) { [weak self] in
            guard let self, self.canSubmit else { return }
            self.input.actions.submit(self.objective.value, self.tokenBudget)
          }
          #if os(macOS)
            button.isBordered = true
            button.bezelStyle = .push
            button.keyEquivalent = "\r"
          #endif
          return button.named("goal-submit")
        }))
    return row
  }

  private var tokenBudget: UInt64? {
    UInt64(budget.value.trimmingCharacters(in: .whitespaces).replacing(",", with: ""))
  }

  private var budgetIsValid: Bool {
    budget.value.trimmingCharacters(in: .whitespaces).isEmpty || tokenBudget != nil
  }

  private var canSubmit: Bool {
    !state.isBusy && !state.isReadOnly && budgetIsValid
      && !objective.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// The sheet.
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
