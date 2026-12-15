import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SandboxStatusPanel {
  let state: SandboxStatusState
  let actions: SandboxStatusActions
  let model: SandboxPanelModel

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    header.append(contentIcon("shippingbox", size: 20))
    header.append(SandboxStatusMark(mark: state.mark).makeView(in: context))
    header.append(contentLabel(state.title, font: context.font(.headline)), share: 1)
    stack.append(header)
    if let profile = state.profile {
      stack.append(context.formDetail("Profile: \(profile)").named("sandbox-panel-profile"))
    }
    appendDetails(to: stack, in: context)
    if let perform = actions.perform, !state.operations.isEmpty {
      stack.append(contentDivider())
      stack.append(
        ObservedContent {
          let operations = NativeStack(.vertical, spacing: Theme.Spacing.medium)
          for operation in state.operations {
            operations.append(
              SandboxOperationRow(
                operation: operation, isTurnRunning: state.isTurnRunning,
                model: model, perform: perform
              ).makeView(in: context))
          }
          if let failure = model.failure {
            operations.append(
              contentCaption(
                failure, symbol: "exclamationmark.triangle.fill", in: context,
                color: Theme.failure.resolve(in: context), selectable: true
              ).named("sandbox-operation-error"))
          }
          return operations
        })
    }
    return stack.named("sandbox-panel")
  }

  private func appendDetails(to stack: NativeStack, in context: NativeViewContext) {
    func row(
      _ title: String, _ text: String, _ identifier: String, color: NativeColor = .primaryText
    ) {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
      line.append(
        contentLabel(title, font: context.font(.callout), color: .secondaryText), fixed: 82)
      line.append(
        contentLabel(text, font: context.font(.callout), color: color, selectable: true)
          .named("sandbox-panel-\(identifier)"), share: 1)
      stack.append(line)
    }
    row("State", state.statusLine, "state")
    if let details = state.details {
      row("Needs you", details, "details", color: Theme.attention.resolve(in: context))
    }
    if let error = state.error {
      row("Error", error, "error", color: Theme.failure.resolve(in: context))
    }
    row("Host", state.host.label, "host")
    row("Agent", state.runner.label, "agent")
    if let hint = state.hint { stack.append(context.formDetail(hint)) }
  }
}

private struct SandboxOperationRow {
  let operation: SandboxStatusState.Operation
  let isTurnRunning: Bool
  let model: SandboxPanelModel
  let perform: @MainActor (String) async -> String?

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
    let key = "sandbox-operation-\(operation.id)"
    let button = ContentAction(operation.title, in: context) {
      guard operation.unavailableReason == nil, model.runningID == nil else { return }
      model.request(operation, isTurnRunning: isTurnRunning, perform: perform)
    }
    if model.confirmingID == operation.id {
      column.append(
        contentLabel("A turn is running. \(operation.title) ends it.", font: context.font(.callout))
      )
      let cancel = ContentAction("Cancel", in: context) { model.cancelConfirmation() }
      column.append(
        NativeStack(
          .horizontal, spacing: Theme.Spacing.small,
          views: [button.named("\(key)-confirm"), cancel.named("\(key)-cancel")]))
    } else {
      button.isEnabled = operation.unavailableReason == nil && model.runningID == nil
      button.explain(operation.unavailableReason ?? operation.help)
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
      if model.runningID == operation.id { line.append(LiveIndicator.makeView(in: context)) }
      line.append(button.named(key))
      column.append(line)
      column.append(
        context.formDetail(operation.unavailableReason ?? operation.help).named("\(key)-note"))
    }
    return column
  }
}
