public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Workflows owned by the caller and shared with them.
public struct WorkflowsView {
  fileprivate let state: WorkflowsViewState
  fileprivate let actions: WorkflowsActions

  /// Pairs the workflow list with its available actions.
  public init(state: WorkflowsViewState, actions: WorkflowsActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the workflows page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = WorkflowsPage(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Refreshes the displayed workflows and their actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? WorkflowsPage else { return }
    page.input = self
    page.show(in: context)
  }

  fileprivate func header(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: Theme.Spacing.large, alignment: .start)
    let intro = NativeStack(
      spacing: Theme.Spacing.extraSmall,
      views: [
        context.pageHeading("Workflows"),
        contentLabel(
          "Reusable step-by-step routines that agents can run for you.",
          font: context.font(.callout), color: .secondaryText),
      ])
    bar.append(intro, share: 1)
    if let create = actions.create {
      let new = ContentAction(
        "New workflow", symbol: "plus", iconOnly: context.layoutWidth == .compact, in: context
      ) {
        context.presentSheet("New workflow", showsDone: false) { sheet in
          NewWorkflowSheet(create: create, nameTaken: actions.nameTaken, close: sheet.dismiss)
            .makeView(in: sheet)
        }
      }
      new.explain("New workflow")
      bar.append(new.pageButton(primary: true).named("workflows-new"))
    }
    return bar
  }

  fileprivate func rowActions(_ row: WorkflowRowState) -> WorkflowRowView.Actions {
    let id = row.id
    var rowActions = WorkflowRowView.Actions()
    if let open = actions.open { rowActions.open = { open(id) } }
    if let run = actions.run { rowActions.run = { run(id) } }
    if let create = actions.createAutomation, state.offersAutomations, !row.isReadOnly {
      rowActions.createAutomation = { create(id) }
    }
    if let clone = actions.clone { rowActions.clone = { clone(id) } }
    if let delete = actions.delete, !row.isReadOnly { rowActions.delete = { delete(id) } }
    return rowActions
  }
}

private final class WorkflowsPage: AdaptivePage {
  var input: WorkflowsView?
  private let page = PageColumn(spacing: Theme.Spacing.large)
  private let header = NativeSlot()
  private let searchField = NativeSlot()
  private let error = NativeSlot()
  private let yours = WorkflowList(frame: .zero)
  private let shared = WorkflowList(frame: .zero)
  private var search = ""
  private var presented: WorkflowDeletePrompt?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(NativeScrollPane(content: page))
    for part in [header, searchField, error, yours, shared] { page.fields.append(part) }
    attachmentDidChange = { [weak self] attached in
      if attached { self?.showConfirmation() }
    }
  }

  override func render() {
    guard let input else { return }
    let state = input.state
    page.applyGutter(in: context)
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    header.content = input.header(in: context)
    searchField.isHidden = !state.hasAnyWorkflow && search.isEmpty
    let binding = NativeValue(
      get: { [weak self] in self?.search ?? "" },
      set: { [weak self] next in
        guard let self, self.search != next else { return }
        self.search = next
        self.input?.actions.search?(next)
      })
    searchField.mount(
      SearchField("Search workflows", text: binding, identifier: "workflows-search"), in: context)
    error.content = state.actionError.map {
      AutomationErrorBanner(message: $0, actionTitle: "Dismiss", action: input.actions.dismissError)
        .makeView(in: context)
    }
    error.isHidden = error.content == nil
    yours.show(state.yours, shared: false, source: input, in: context)
    if let list = state.shared {
      shared.show(list, shared: true, source: input, in: context)
    } else {
      shared.isHidden = true
    }
    showConfirmation()
    invalidateMeasurement()
  }

  private func showConfirmation() {
    guard let input, let prompt = input.state.deletePrompt else {
      presented = nil
      return
    }
    guard contentIsAttached, presented != prompt else { return }
    let cancel: @MainActor () -> Void = { [weak self] in self?.input?.actions.cancelDelete?() }
    let shown: Bool
    switch prompt {
    case .checking:
      presented = nil
      return
    case .ready:
      shown = context.confirm(
        prompt.automationsTitle ?? "Delete workflow?",
        message: prompt.message, accept: "Delete workflow", destructive: true, onCancel: cancel
      ) { [weak self] in
        guard let self, self.input?.state.deletePrompt == prompt else { return }
        self.input?.actions.confirmDelete?(prompt.id)
      }
    case .checkFailed:
      shown = context.confirm(
        "Couldn’t check which automations use this workflow.",
        message: "", accept: "Retry", onCancel: cancel
      ) { [weak self] in
        self?.input?.actions.retryDeleteCheck?()
      }
    }
    if shown { presented = prompt }
  }
}

private final class WorkflowList: NativeSlot {
  private let rows = RequestCardList<NativeSlot>(frame: .zero)

  func show(
    _ list: WorkflowListState, shared: Bool, source: WorkflowsView, in context: NativeViewContext
  ) {
    let body = NativeStack(spacing: Theme.Spacing.small)
    let actions = source.actions
    let more = shared ? actions.loadMoreShared : actions.loadMore
    if let error = list.loadError {
      let message =
        shared ? "Couldn’t load the workflows shared with you." : "Couldn’t load workflows."
      let banner = AutomationErrorBanner(
        message: message, detail: error, actionTitle: "Retry",
        action: shared ? actions.retryShared : actions.retry)
      body.append(
        banner.makeView(in: context).named(
          shared ? "workflows-shared-load-error" : "workflows-load-error"))
    } else if list.isLoading && !shared {
      body.append(AutomationLoadingRow(title: "Loading workflows…").makeView(in: context))
    } else if shared && list.rows.isEmpty && !list.hasMore {
      isHidden = true
      return
    } else {
      if shared {
        body.identify("workflows-shared")
        body.append(context.formHeading("Shared with you"))
      }
      if !list.rows.isEmpty {
        rows.identify(shared ? nil : "workflows-list")
        rows.show(
          list.rows, make: { NativeSlot() },
          update: { card, model in
            let config = WorkflowRowView(
              row: model, actions: source.rowActions(model), isCloning: source.state.isCloning)
            card.content = config.makeView(in: context)
          })
        body.append(rows)
      } else if !shared,
        source.state.shared.map({ $0.rows.isEmpty && !$0.isLoading && !$0.hasMore }) ?? true
      {
        body.append(emptyState(source.state.hasAnyWorkflow, in: context).named("workflows-empty"))
      }
    }
    if list.hasMore, list.loadError == nil, let more {
      let title = shared ? "Load more shared workflows" : "Load more workflows"
      let button = ContentAction(list.isLoadingMore ? "Loading…" : title, in: context, action: more)
      button.isEnabled = context.isEnabled && !list.isLoadingMore
      if !shared { button.identify("workflows-more") }
      body.append(button)
    }
    content = body
    isHidden = false
  }

  private func emptyState(_ hasAny: Bool, in context: NativeViewContext) -> NativeView {
    if hasAny {
      return inspectorEmpty("No workflows found", symbol: "magnifyingglass", in: context)
    }
    return inspectorCentered(
      contentIcon("flowchart", size: 34), context.formHeading("No workflows yet"),
      contentLabel(
        "Create a workflow to get started.", font: context.font(.callout), color: .secondaryText))
  }
}

struct WorkflowRowView {
  struct Actions {
    var open: (@MainActor () -> Void)?
    var run: (@MainActor () -> Void)?
    var createAutomation: (@MainActor () -> Void)?
    var clone: (@MainActor () -> Void)?
    var delete: (@MainActor () -> Void)?
  }

  let row: WorkflowRowState
  let actions: Actions
  var isCloning = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let lines = NativeStack(spacing: Theme.Spacing.tiny)
    lines.append(contentLabel(row.name, font: context.font(.headline), lines: 1))
    if row.isDraft {
      lines.append(context.formDetail("Draft · No saved plan").named("workflow-draft-\(row.id)"))
    }
    if let owner = row.sharedBy {
      lines.append(context.formDetail("Shared by \(owner)").named("workflow-owner-\(row.id)"))
    }
    lines.append(
      contentLabel(row.description, font: context.font(.callout), color: .secondaryText, lines: 2))
    let card = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(
        top: Theme.Spacing.medium, leading: Theme.Spacing.large,
        bottom: Theme.Spacing.medium, trailing: Theme.Spacing.small))
    let open = PressableContent(
      lines, label: [row.name, row.description].joined(separator: ", "), in: context
    ) {
      actions.open?()
    }
    open.button.identify("workflow-\(row.id)")
    card.append(open, share: 1)
    if row.isBusy { card.append(inspectorSpinner()) }
    let menu = contentMenu("Actions for \(row.name)", symbol: "ellipsis.circle", in: context) {
      entries
    }
    menu.explain("Actions")
    menu.isEnabled = context.isEnabled && !row.isBusy
    card.append(menu.named("workflow-menu-\(row.id)"), fixed: Theme.Control.target)
    return PageCard(card, in: context) { _ in row.isBusy ? [] : entries }
  }

  var entries: [TabMenuEntry] {
    var menu: [TabMenuEntry] = []
    if let run = actions.run {
      menu.append(
        .action(
          .init(
            title: "Run", symbol: "play", identifier: "workflow-run", enabled: !row.isDraft,
            run: run)))
    }
    if let create = actions.createAutomation {
      menu.append(
        .action(
          .init(
            title: "Create automation", symbol: "clock", identifier: "workflow-create-automation",
            enabled: !row.isDraft, run: create)))
    }
    if let clone = actions.clone {
      menu.append(
        .action(
          .init(
            title: "Clone", symbol: "doc.on.doc", identifier: "workflow-clone", enabled: !isCloning,
            run: clone)))
    }
    if let delete = actions.delete {
      if !menu.isEmpty { menu.append(.divider) }
      menu.append(
        .action(.init(title: "Delete", symbol: "trash", identifier: "workflow-delete", run: delete))
      )
    }
    return menu
  }
}
