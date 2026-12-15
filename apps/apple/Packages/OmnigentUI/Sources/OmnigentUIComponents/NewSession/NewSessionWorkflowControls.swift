public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Under the new-session heading while it runs or plans a saved workflow: whether the run starts
/// with the user reviewing the plan, and Cancel, which leaves the workflow.
public struct NewSessionWorkflowControls {
  private let reviewPlanFirst: NativeValue<Bool>?
  private let cancel: @MainActor () -> Void

  /// Creates the controls.
  /// - Parameters:
  ///   - reviewPlanFirst: A run's review choice; `nil` for a planning chat.
  ///   - cancel: Leaves the workflow for an ordinary new session.
  public init(reviewPlanFirst: NativeValue<Bool>?, cancel: @escaping @MainActor () -> Void) {
    self.reviewPlanFirst = reviewPlanFirst
    self.cancel = cancel
  }

  /// The controls.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
    if let reviewPlanFirst {
      stack.append(
        ContentToggle(
          "Review the plan before work starts", isOn: reviewPlanFirst,
          identifier: "new-session-workflow-review", in: context))
      stack.append(context.formDetail("The agent shows you its plan and waits for your approval."))
    }
    stack.append(
      ContentAction("Cancel", in: context, action: cancel).named("new-session-workflow-cancel"))
    return stack.named("new-session-workflow")
  }
}
