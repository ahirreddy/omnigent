import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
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
  private let header = NativeSlot(frame: .zero)
  private let searchField = NativeSlot(frame: .zero)
  private let error = NativeSlot(frame: .zero)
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
          list.rows, make: { NativeSlot(frame: .zero) },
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
    if row.isBusy { card.append(NativeSpinner(size: .small)) }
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

// MARK: - WorkflowPlannerPanel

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
    let done = NativeButton(
      "Close planning chat", symbol: "xmark", role: .cancel, id: "workflow-planner-close",
      iconOnly: true, pressed: close)
    done.isEnabled = context.isEnabled
    done.setHelp("Close")
    bar.append(done)
    return bar
  }
}

private final class PlannerContent: NativeSlot {
  let bar = NativeSlot(frame: .zero)
  let chat = NativeSlot(frame: .zero)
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
    let slot = NativeSlot(frame: .zero)
    update(slot, in: context)
    return slot
  }

  /// Refreshes the prompt and the action that begins planning.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    let button = ContentAction("Start planning", in: context, action: start).pageButton(
      primary: true)
    let message = NativeLabel(
      "Describe what the workflow should do. The agent proposes its steps here, and Save plan keeps them.",
      font: context.font(.callout), secondary: true)
    message.align(.center)
    (view as? NativeSlot)?.content = inspectorCentered(
      contentIcon("bubble.left.and.text.bubble.right", size: 36),
      context.formHeading("Plan with an agent"), message, button.named("workflow-planner-start"))
  }
}

// MARK: - NewWorkflowSheet

/// Drafts save without steps and open with the planning chat.
struct NewWorkflowSheet {
  static let nameLimit = 80
  static let descriptionLimit = 2_000

  let create: (@MainActor (NewWorkflowDraft) async -> String?)?
  let nameTaken: (@MainActor (String) -> Bool)?
  let close: @MainActor () -> Void

  @Observable fileprivate final class Form {
    var draft = NewWorkflowDraft()
    var saving = false
    var error: String?
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let form = Form()
    let panel = PageSheet(
      "New workflow", action: "Create draft", identifier: "new-workflow-create",
      in: context, cancel: close, submit: { submit(form) })
    panel.identify("new-workflow-sheet")
    panel.fields.append(
      contentLabel(
        "Create a draft, then shape its plan with an agent beside the workflow.",
        font: context.font(.body), color: .secondaryText))
    let name = ContentField(
      "Name this workflow",
      text: NativeValue(
        get: { form.draft.name }, set: { form.draft.name = String($0.prefix(Self.nameLimit)) }),
      in: context)
    name.field.identify("new-workflow-name")
    name.focusWhenShown()
    panel.fields.append(name)
    panel.fields.append(
      ObservedContent {
        guard taken(form) else { return nil }
        return contentLabel(
          "You already have a workflow with this name.",
          font: context.font(.caption1), color: Theme.warning.resolve(in: context)
        ).named("new-workflow-name-taken")
      })
    panel.fields.append(contentLabel("What should it do?", font: context.font(.headline)))
    let detail = ContentField(
      "Run the test suite a few times, file an issue for each flaky test, and fix the clear ones",
      text: NativeValue(
        get: { form.draft.description },
        set: { form.draft.description = String($0.prefix(Self.descriptionLimit)) }),
      lines: 5...10, in: context)
    detail.identifyEditor("new-workflow-description")
    panel.fields.append(detail)
    panel.fields.append(
      ObservedContent {
        guard let error = form.error else { return nil }
        return contentCaption(
          error, symbol: "exclamationmark.triangle.fill", in: context,
          color: Theme.failure.resolve(in: context)
        ).named("new-workflow-error")
      })
    panel.validate { .init(enabled: canCreate(form), busy: form.saving) }
    return panel
  }

  private func taken(_ form: Form) -> Bool {
    let name = form.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !name.isEmpty && nameTaken?(name) == true
  }

  private func canCreate(_ form: Form) -> Bool {
    !form.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !form.draft.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !taken(form) && !form.saving && create != nil
  }

  private func submit(_ form: Form) {
    guard canCreate(form), let create else { return }
    form.saving = true
    form.error = nil
    let request = form.draft
    Task {
      let failure = await create(request)
      form.saving = false
      if let failure { form.error = failure } else { close() }
    }
  }
}

// MARK: - RunWorkflowSheet

struct RunWorkflowSheet {
  let source: WorkflowRunSource
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    RunWorkflowContent(self, in: context)
  }
}

private final class RunWorkflowContent: NativeSlot {
  @Observable fileprivate final class Form {
    var search = ""
    var text = ""
    var reviewPlanFirst = true
  }

  private let source: WorkflowRunSource
  private let close: @MainActor () -> Void
  private let context: NativeViewContext
  private let form = Form()
  private let observation = NativeObservation()
  private let results = NativeSlot(frame: .zero)
  private var picking = false
  private var picked: WorkflowRowState?

  init(_ sheet: RunWorkflowSheet, in context: NativeViewContext) {
    source = sheet.source
    close = sheet.close
    self.context = context
    super.init(frame: .zero)
    identify("run-workflow-sheet")
    form.text = source.draft()
    attachmentDidChange = { [weak self] attached in
      if attached {
        self?.attachmentDidChange = nil
        self?.source.refresh()
      }
    }
    observation.observe { [weak self] in self?.refreshChoices() }
  }

  private func refreshChoices() {
    let choices = source.choices(form.search)
    let showsPicker = choices.hasAny || choices.hasMore || !form.search.isEmpty
    if showsPicker {
      if !picking { content = picker() }
      results.content = rows(choices)
    } else if picking || content == nil {
      content = details()
    }
    picking = showsPicker
  }

  private func picker() -> NativeView {
    #if os(macOS)
      let action = "New workflow"
    #else
      let action = "New"
    #endif
    let panel = PageSheet(
      "Run a workflow", action: action, identifier: "run-workflow-describe",
      in: context, cancel: close, submit: { [weak self] in self?.choose(nil) })
    let query = ContentField(
      "Search workflows",
      text: NativeValue(
        get: { [form] in form.search }, set: { [form] in form.search = $0 }), in: context)
    query.field.identify("run-workflow-search")
    panel.fields.append(query)
    panel.fields.append(results)
    return panel
  }

  private func rows(_ choices: RunWorkflowChoices) -> NativeView {
    let list = NativeStack(spacing: Theme.Spacing.medium)
    if choices.rows.isEmpty {
      list.append(
        contentLabel("No matching workflows", font: context.font(.body), color: .secondaryText))
    }
    for row in choices.rows {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      line.append(contentIcon("flowchart"))
      let first = row.description.split(separator: "\n").first.map(String.init) ?? ""
      let about = row.sharedBy.map { "Shared by \($0) · \(first)" } ?? first
      let name = contentLabel(row.name, font: context.font(.body), lines: 1)
      let description = contentLabel(
        about, font: context.font(.caption1), color: .secondaryText, lines: 1)
      #if os(macOS)
        line.append(name, share: 1)
        line.append(description, share: 1)
      #else
        line.append(NativeStack(spacing: Theme.Spacing.tiny, views: [name, description]), share: 1)
      #endif
      let button = PressableContent(
        line, label: "\(row.name), \(about)", in: context
      ) { [weak self] in
        self?.choose(row)
      }
      button.button.identify("run-workflow-pick-\(row.id)")
      list.append(button)
    }
    if choices.hasMore, let more = source.loadMore {
      let button = ContentAction(
        choices.isLoadingMore ? "Loading…" : "Load more workflows",
        in: context, action: more)
      button.isEnabled = !choices.isLoadingMore && context.isEnabled
      list.append(button)
    }
    return list
  }

  private func choose(_ workflow: WorkflowRowState?) {
    observation.cancel()
    picked = workflow
    if workflow != nil {
      form.text = ""
    } else if !form.search.trimmingCharacters(in: .whitespaces).isEmpty {
      form.text = form.search
    }
    form.reviewPlanFirst = workflow == nil
    results.content = nil
    content = details()
  }

  private func details() -> NativeView {
    let title = picked.map { "Run \($0.name)" } ?? "Run a workflow"
    let panel = PageSheet(
      title, action: "Run workflow", identifier: "run-workflow-run", in: context,
      cancel: close, submit: { [weak self] in self?.submit() })
    let about = contentLabel(
      picked?.description
        ?? "The agent turns your description into a plan and works through it step by step. Follow along in the Tasks tab.",
      font: context.font(.body), color: .secondaryText, lines: picked == nil ? 0 : 3)
    about.explain(picked?.description)
    panel.fields.append(about.named("run-workflow-about"))
    panel.fields.append(
      contentLabel(picked == nil ? "Description" : "Details", font: context.font(.headline)))
    let prompt =
      picked == nil ? "Add retries to the uploader, with tests" : "Anything specific to this run"
    let editor = ContentField(
      prompt,
      text: NativeValue(
        get: { [form] in form.text }, set: { [form] in form.text = $0 }), lines: 5...10, in: context
    )
    editor.identifyEditor("run-workflow-text")
    panel.fields.append(editor)
    editor.focusWhenShown()
    panel.fields.append(
      ContentToggle(
        "Review the plan before work starts",
        isOn: NativeValue(
          get: { [form] in form.reviewPlanFirst }, set: { [form] in form.reviewPlanFirst = $0 }),
        identifier: "run-workflow-review", in: context))
    panel.fields.append(
      contentLabel(
        "The agent shows you its plan and waits for your approval.",
        font: context.font(.caption1), color: .secondaryText))
    panel.fields.append(
      ObservedContent { [source, context] in
        source.blockedReason().map {
          contentLabel($0, font: context.font(.caption1), color: .secondaryText)
        }
      })
    panel.validate { [weak self] in
      guard let self else { return .init(enabled: false) }
      let blocked = self.source.blockedReason()
      return .init(
        enabled: (self.picked != nil || !self.trimmed.isEmpty) && blocked == nil, reason: blocked)
    }
    return panel
  }

  private var trimmed: String { form.text.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func submit() {
    guard source.blockedReason() == nil, picked != nil || !trimmed.isEmpty else { return }
    source.run(
      RunWorkflowRequest(
        description: trimmed, reviewPlanFirst: form.reviewPlanFirst, savedWorkflowID: picked?.id))
    close()
  }
}

/// Save the session's plan under a name prefilled from the plan.
struct SaveWorkflowSheet {
  let source: WorkflowSaveSource
  let close: @MainActor () -> Void

  @Observable fileprivate final class Name {
    var value = ""
    var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let name = Name()
    name.value = String(source.initialName.prefix(NewWorkflowSheet.nameLimit))
    let panel = PageSheet(
      "Save as workflow", action: "Save workflow", identifier: "save-workflow-save",
      in: context, cancel: close
    ) {
      guard !name.trimmed.isEmpty, source.blockedReason() == nil else { return }
      source.save(name.trimmed)
      close()
    }
    panel.identify("save-workflow-sheet")
    panel.fields.append(
      contentLabel(
        "The agent saves this plan as a workflow you can run again from Run a workflow. It leaves out the details that change from run to run.",
        font: context.font(.body), color: .secondaryText))
    let field = ContentField(
      "Triage flaky tests",
      text: NativeValue(
        get: { name.value },
        set: { name.value = String($0.prefix(NewWorkflowSheet.nameLimit)) }), in: context)
    field.field.identify("save-workflow-name")
    field.focusWhenShown()
    panel.fields.append(field)
    panel.fields.append(
      ObservedContent {
        source.blockedReason().map {
          contentLabel($0, font: context.font(.caption1), color: .secondaryText)
        }
      })
    panel.validate {
      let blocked = source.blockedReason()
      return .init(enabled: !name.trimmed.isEmpty && blocked == nil, reason: blocked)
    }
    return panel
  }
}
