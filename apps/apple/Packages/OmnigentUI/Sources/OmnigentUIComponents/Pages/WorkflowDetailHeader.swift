import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension WorkflowDetailView {
  func header(in context: NativeViewContext) -> NativeView {
    let compact = context.layoutWidth == .compact
    let bar = NativeStack(
      compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium,
      alignment: compact ? .fill : .start)
    let title = NativeStack(
      spacing: Theme.Spacing.small, alignment: .start,
      views: [context.pageHeading(state.name).named("workflow-detail-title")])
    if state.isDraft {
      title.append(inspectorBadge("Draft", in: context).named("workflow-detail-draft"))
    }
    if let owner = state.sharedBy {
      title.append(context.formDetail("Shared by \(owner)").named("workflow-detail-owner"))
    }
    bar.append(title, share: compact ? 0 : 1)
    let strip = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let options = otherActions(in: context)
    if !compact {
      for option in options {
        if option.identifier == "workflow-detail-clone", state.isCloning {
          strip.append(inspectorSpinner())
        }
        let iconOnly =
          option.identifier != "workflow-detail-clone"
          && option.identifier != "workflow-detail-create-automation"
        let action = ContentAction(
          option.title, symbol: option.symbol, iconOnly: iconOnly, in: context, action: option.run)
        action.identify(option.identifier)
        action.isEnabled = context.isEnabled && option.enabled
        action.explain(option.help ?? option.title)
        strip.append(action.pageButton())
      }
    }
    if let run = actions.run {
      let action = ContentAction("Run", symbol: "play.fill", in: context, action: run)
      action.isEnabled = context.isEnabled && state.canRun
      action.explain(runHelp)
      strip.append(action.pageButton(primary: true).named("workflow-detail-run"))
    }
    if compact {
      let menu = contentMenu("More", symbol: "ellipsis.circle", in: context) {
        var entries = options.map(TabMenuEntry.action)
        if entries.count > 1, options.last?.identifier == "workflow-detail-delete" {
          entries.insert(.divider, at: entries.count - 1)
        }
        return entries
      }
      strip.append(menu.named("workflow-detail-more"))
    }
    bar.append(strip)
    return bar
  }

  private var runHelp: String {
    if state.isDraft { return "Save a plan before running it." }
    if state.hasUnsavedPlan { return "Save the plan before running it." }
    return "Run this workflow"
  }

  private func otherActions(in context: NativeViewContext) -> [TabMenuEntry.Item] {
    var items: [TabMenuEntry.Item] = []
    let compact = context.layoutWidth == .compact
    let owner = !state.isReadOnly
    if let edit = actions.editPlan {
      items.append(
        .init(
          title: "Edit plan with agent", symbol: "pencil", identifier: "workflow-detail-edit",
          help: owner ? nil : WorkflowOwnerOnly.edit, enabled: owner, run: edit))
    }
    if !compact, let deletion = deleteAction(in: context) { items.append(deletion) }
    if !compact, let shareAction { items.append(shareAction) }
    if let clone = actions.clone {
      items.append(
        .init(
          title: "Clone", symbol: "doc.on.doc", identifier: "workflow-detail-clone",
          enabled: !state.isCloning, run: clone))
    }
    if let create = actions.createAutomation, state.offersAutomations, owner {
      items.append(
        .init(
          title: "Create automation", symbol: "clock",
          identifier: "workflow-detail-create-automation",
          enabled: state.canRun, run: create))
    }
    if compact, let shareAction { items.append(shareAction) }
    if compact, let deletion = deleteAction(in: context) { items.append(deletion) }
    return items
  }

  private var shareAction: TabMenuEntry.Item? {
    let reason: String?
    if state.isReadOnly {
      reason = WorkflowOwnerOnly.share
    } else {
      switch state.share {
      case .disabled(let why): reason = why
      case .enabled: reason = nil
      case nil: return nil
      }
    }
    let share = actions.share
    return .init(
      title: "Share workflow", symbol: "square.and.arrow.up", identifier: "workflow-detail-share",
      help: reason, enabled: reason == nil && share != nil
    ) { share?() }
  }

  private func deleteAction(in context: NativeViewContext) -> TabMenuEntry.Item? {
    guard let action = actions.delete else { return nil }
    let name = state.name
    return .init(
      title: "Delete workflow", symbol: "trash", identifier: "workflow-detail-delete",
      help: state.isReadOnly ? WorkflowOwnerOnly.delete : nil, enabled: !state.isReadOnly
    ) {
      context.confirm(
        "Delete workflow?", message: "“\(name)” will be deleted. This cannot be undone.",
        accept: "Delete workflow", destructive: true, action: action)
    }
  }
}

enum WorkflowOwnerOnly {
  static let edit = "Only the workflow’s owner can edit it."
  static let share = "Only the workflow’s owner can share it."
  static let delete = "Only the workflow’s owner can delete it."
}
