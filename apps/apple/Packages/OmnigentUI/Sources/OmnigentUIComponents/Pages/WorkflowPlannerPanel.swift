public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The planning chat beside a workflow's page.
public struct WorkflowPlannerPanel {
  private let title: String
  @NativeValue private var expanded: Bool
  private let openSession: (@MainActor () -> Void)?
  private let close: @MainActor () -> Void
  private let content: NativeView

  /// Configures the planning chat, its expansion binding and session actions.
  public init(
    title: String, expanded: NativeValue<Bool>, openSession: (@MainActor () -> Void)?,
    close: @escaping @MainActor () -> Void, content: () -> NativeView
  ) {
    self.title = title
    _expanded = expanded
    self.openSession = openSession
    self.close = close
    self.content = content()
  }

  /// Builds the planner header and chat container.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = PlannerContent(frame: .zero)
    update(panel, in: context)
    return panel
  }

  /// Updates the planner content, header controls and expansion state.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let panel = view as? PlannerContent else { return }
    panel.chat.content = content
    panel.bar.content = header(in: context)
  }

  private func header(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium))
    bar.append(contentIcon("bubble.left.and.text.bubble.right"))
    bar.append(context.formHeading(title), share: 1)
    if let openSession {
      let button = ContentAction(
        "Open planning session", symbol: "arrow.up.forward.app", iconOnly: true,
        in: context, action: openSession)
      button.explain("Open session")
      bar.append(button.named("workflow-planner-open-session"))
    }
    #if os(macOS)
      let expansion = $expanded
      bar.append(
        ObservedContent(
          reading: { expansion.value },
          render: { isExpanded in
            let button = ContentAction(
              isExpanded ? "Collapse planning chat" : "Expand planning chat",
              symbol: isExpanded
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
              iconOnly: true, in: context
            ) { expansion.value.toggle() }
            button.explain(isExpanded ? "Collapse" : "Expand")
            return button.named("workflow-planner-expand")
          }))
    #endif
    let done = ContentAction(
      "Close planning chat", symbol: "xmark", iconOnly: true, in: context, action: close)
    done.explain("Close")
    #if os(macOS)
      done.keyEquivalent = "\u{1b}"
    #endif
    bar.append(done.named("workflow-planner-close"))
    return bar
  }
}

private final class PlannerContent: NativeSlot {
  let bar = NativeSlot()
  let chat = NativeSlot()
  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(views: [bar, contentDivider()])
    stack.append(chat, share: 1)
    content = stack
  }
}

/// The planning chat before it exists.
public struct WorkflowPlannerStart {
  private let start: @MainActor () -> Void

  /// Specifies how to start a planning session.
  public init(start: @escaping @MainActor () -> Void) {
    self.start = start
  }

  /// Builds the prompt shown before a planning session starts.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let slot = NativeSlot()
    update(slot, in: context)
    return slot
  }

  /// Refreshes the prompt and the action that begins planning.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    let button = ContentAction("Start planning", in: context, action: start).pageButton(
      primary: true)
    let message = contentLabel(
      "Describe what the workflow should do. The agent proposes its steps here, and Save plan keeps them.",
      font: context.font(.callout), color: .secondaryText)
    #if os(macOS)
      message.alignment = .center
    #else
      message.textAlignment = .center
    #endif
    (view as? NativeSlot)?.content = inspectorCentered(
      contentIcon("bubble.left.and.text.bubble.right", size: 36),
      context.formHeading("Plan with an agent"), message, button.named("workflow-planner-start"))
  }
}
