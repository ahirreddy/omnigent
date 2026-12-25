import CoreGraphics
import Foundation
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
    (self.state, self.actions) = (state, actions)
  }

  /// Builds the workflows page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = WorkflowsPage()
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
    let title = NativeStack.column(
      spacing: Theme.Spacing.extraSmall,
      [
        context.pageHeading("Workflows"),
        context.text(
          "Reusable step-by-step routines that agents can run for you.", style: .callout,
          color: .secondaryText),
      ])
    let add = actions.create.map { create in
      context.button(
        "New workflow", symbol: "plus", iconOnly: context.layoutWidth == .compact,
        style: .primary, help: "New workflow", id: "workflows-new"
      ) {
        context.presentSheet("New workflow", showsDone: false) { sheet in
          NewWorkflowSheet(create: create, nameTaken: actions.nameTaken, close: sheet.dismiss)
            .makeView(in: sheet)
        }
      }
    }
    return NativeStack.spread(title, [add], spacing: Theme.Spacing.large, alignment: .start)
  }

  fileprivate func rowCard(_ row: WorkflowRowState, in context: NativeViewContext) -> NativeView {
    let id = row.id
    let lines = NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [
        context.text(row.name, style: .headline, lines: 1),
        row.isDraft
          ? context.formDetail("Draft · No saved plan").named("workflow-draft-\(id)") : nil,
        row.sharedBy.map { context.formDetail("Shared by \($0)").named("workflow-owner-\(id)") },
        context.text(row.description, style: .callout, color: .secondaryText, lines: 2),
      ])
    let entries = rowMenuEntries(row)
    let menu = contentMenu("Actions for \(row.name)", symbol: "ellipsis.circle", in: context) {
      entries
    }
    menu.explain("Actions")
    menu.isEnabled = context.isEnabled && !row.isBusy
    let open = context.pressable(
      lines, label: "\(row.name), \(row.description)", id: "workflow-\(id)"
    ) { actions.open?(id) }
    let card = NativeStack.spread(
      open, [row.isBusy ? NativeSpinner(size: .small) : nil], spacing: Theme.Spacing.medium,
      insets: .init(
        top: Theme.Spacing.medium, leading: Theme.Spacing.large, bottom: Theme.Spacing.medium,
        trailing: Theme.Spacing.small))
    card.append(menu.named("workflow-menu-\(id)"), fixed: Theme.Control.target)
    return PageCard(card, in: context) { _ in row.isBusy ? [] : entries }
  }

  private func rowMenuEntries(_ row: WorkflowRowState) -> [TabMenuEntry] {
    let id = row.id
    var menu: [TabMenuEntry] = [
      actions.run.map { run in
        .item("Run", symbol: "play", id: "workflow-run", enabled: !row.isDraft) { run(id) }
      },
      state.offersAutomations && !row.isReadOnly
        ? actions.createAutomation.map { create in
          .item(
            "Create automation", symbol: "clock", id: "workflow-create-automation",
            enabled: !row.isDraft
          ) { create(id) }
        } : nil,
      actions.clone.map { clone in
        .item("Clone", symbol: "doc.on.doc", id: "workflow-clone", enabled: !state.isCloning) {
          clone(id)
        }
      },
    ].compactMap(\.self)
    if let delete = actions.delete, !row.isReadOnly {
      if !menu.isEmpty { menu.append(.divider) }
      menu.append(.item("Delete", symbol: "trash", id: "workflow-delete") { delete(id) })
    }
    return menu
  }
}

private final class WorkflowsPage: ScrollPage {
  var input: WorkflowsView?
  private let header = NativeSlot(frame: .zero)
  private let searchField = NativeSlot(frame: .zero)
  private let error = NativeSlot(frame: .zero)
  private let yours = WorkflowList(frame: .zero)
  private let shared = WorkflowList(frame: .zero)
  private let search = NativeValue.local("")
  private var presented: WorkflowDeletePrompt?

  init() {
    super.init(spacing: Theme.Spacing.large)
    page.fields.set([header, searchField, error, yours, shared])
    attachmentDidChange = { [weak self] attached in if attached { self?.showConfirmation() } }
  }

  override func renderContent() {
    guard let input else { return }
    let state = input.state
    header.content = input.header(in: context)
    searchField.isHidden = !state.hasAnyWorkflow && search.value.isEmpty
    searchField.mount(
      SearchField(
        "Search workflows",
        text: search.onChange { [weak self] in self?.input?.actions.search?($0) },
        identifier: "workflows-search"), in: context)
    error.display(
      state.actionError.map { context.dismissibleError($0, dismiss: input.actions.dismissError) })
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
    switch prompt {
    case .checking:
      presented = nil
    case .ready:
      let shown = context.confirm(
        prompt.automationsTitle ?? "Delete workflow?", message: prompt.message,
        accept: "Delete workflow", destructive: true, onCancel: cancel
      ) { [weak self] in
        if let self, self.input?.state.deletePrompt == prompt {
          self.input?.actions.confirmDelete?(prompt.id)
        }
      }
      if shown { presented = prompt }
    case .checkFailed:
      let shown = context.confirm(
        "Couldn’t check which automations use this workflow.", message: "", accept: "Retry",
        onCancel: cancel
      ) { [weak self] in self?.input?.actions.retryDeleteCheck?() }
      if shown { presented = prompt }
    }
  }
}

private final class WorkflowList: NativeSlot {
  private let rows = RequestCardList<NativeSlot>(frame: .zero)

  func show(
    _ list: WorkflowListState, shared: Bool, source: WorkflowsView, in context: NativeViewContext
  ) {
    let actions = source.actions
    let body = NativeStack.column()
    if let error = list.loadError {
      let msg = shared ? "Couldn’t load the workflows shared with you." : "Couldn’t load workflows."
      body.append(
        context.errorBanner(
          msg, detail: error, actionTitle: "Retry",
          id: shared ? "workflows-shared-load-error" : "workflows-load-error",
          action: shared ? actions.retryShared : actions.retry))
    } else if list.isLoading && !shared {
      body.append(context.loadingRow("Loading workflows…"))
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
          update: { card, model in card.content = source.rowCard(model, in: context) })
        body.append(rows)
      } else if !shared,
        source.state.shared.map({ $0.rows.isEmpty && !$0.isLoading && !$0.hasMore }) ?? true
      {
        let empty =
          source.state.hasAnyWorkflow
          ? inspectorEmpty("No workflows found", symbol: "magnifyingglass", in: context)
          : inspectorCentered(
            contentIcon("flowchart", size: 34), context.formHeading("No workflows yet"),
            context.text(
              "Create a workflow to get started.", style: .callout, color: .secondaryText))
        body.append(empty.named("workflows-empty"))
      }
    }
    if list.hasMore, list.loadError == nil,
      let more = shared ? actions.loadMoreShared : actions.loadMore
    {
      body.append(
        context.loadMoreButton(
          shared ? "Load more shared workflows" : "Load more workflows",
          loading: list.isLoadingMore, id: shared ? nil : "workflows-more", action: more))
    }
    (content, isHidden) = (body, false)
  }
}

/// The planning chat beside a workflow's page.
public struct WorkflowPlannerPanel {
  private let title: String
  @NativeValue private var expanded: Bool
  private let openSession: (@MainActor () -> Void)?
  private let close: @MainActor () -> Void
  private let content: NativeView

  /// Configures the planning chat, its expansion binding, and session actions.
  public init(
    title: String, expanded: NativeValue<Bool>, openSession: (@MainActor () -> Void)?,
    close: @escaping @MainActor () -> Void, content: () -> NativeView
  ) {
    (self.title, _expanded, self.openSession, self.close, self.content) = (
      title, expanded, openSession, close, content()
    )
  }

  /// Builds the planner header and chat container.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = PlannerContent(frame: .zero)
    update(panel, in: context)
    return panel
  }

  /// Updates the planner content, header controls, and expansion state.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let panel = view as? PlannerContent else { return }
    (panel.chat.content, panel.bar.content) = (content, header(in: context))
  }

  private func header(in context: NativeViewContext) -> NativeView {
    let expansion = $expanded
    let expand: NativeView? =
      platformValue(mac: true, ios: false)
      ? ObservedContent(
        reading: { expansion.value },
        render: { open in
          context.button(
            open ? "Collapse planning chat" : "Expand planning chat",
            symbol: open
              ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            iconOnly: true, help: open ? "Collapse" : "Expand", id: "workflow-planner-expand"
          ) { expansion.value.toggle() }
        }) : nil
    let done = NativeButton(
      "Close planning chat", symbol: "xmark", role: .cancel, id: "workflow-planner-close",
      iconOnly: true, pressed: close)
    done.isEnabled = context.isEnabled
    done.setHelp("Close")
    return NativeStack.iconRow(
      contentIcon("bubble.left.and.text.bubble.right"), context.formHeading(title),
      trailing: [
        openSession.map {
          context.button(
            "Open planning session", symbol: "arrow.up.forward.app", iconOnly: true,
            help: "Open session", id: "workflow-planner-open-session", action: $0)
        },
        expand, done,
      ],
      spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium),
      alignment: .center)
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

/// The planning chat prompt shown before a planning session starts.
public struct WorkflowPlannerStart {
  private let start: @MainActor () -> Void

  /// Specifies how to start a planning session.
  public init(start: @escaping @MainActor () -> Void) { self.start = start }

  /// Builds the prompt shown before a planning session starts.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let slot = NativeSlot(frame: .zero)
    update(slot, in: context)
    return slot
  }

  /// Refreshes the prompt and the action that begins planning.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    let message = NativeLabel(
      "Describe what the workflow should do. The agent proposes its steps here, and Save plan keeps them.",
      font: context.font(.callout), secondary: true)
    message.align(.center)
    (view as? NativeSlot)?.content = inspectorCentered(
      contentIcon("bubble.left.and.text.bubble.right", size: 36),
      context.formHeading("Plan with an agent"), message,
      context.button("Start planning", style: .primary, id: "workflow-planner-start", action: start)
    )
  }
}

struct NewWorkflowSheet {
  static let nameLimit = 80
  static let descriptionLimit = 2_000
  let create: (@MainActor (NewWorkflowDraft) async -> String?)?
  let nameTaken: (@MainActor (String) -> Bool)?
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let draft = NativeValue.local(NewWorkflowDraft())
    let saving = NativeValue.local(false)
    let error = NativeValue<String?>.local(nil)
    func taken() -> Bool {
      let name = draft.value.name.trimmed
      return !name.isEmpty && nameTaken?(name) == true
    }
    func canCreate() -> Bool {
      !draft.value.name.trimmed.isEmpty && !draft.value.description.trimmed.isEmpty
        && !taken() && !saving.value && create != nil
    }
    let panel = PageSheet(
      "New workflow", action: "Create draft", identifier: "new-workflow-create",
      in: context, cancel: close
    ) {
      guard canCreate(), let create else { return }
      (saving.value, error.value) = (true, nil)
      let request = draft.value
      Task {
        let failure = await create(request)
        saving.value = false
        if let failure { error.value = failure } else { close() }
      }
    }
    panel.fields.set([
      context.text(
        "Create a draft, then shape its plan with an agent beside the workflow.",
        color: .secondaryText),
      context.textField(
        "Name this workflow", text: draft.name.prefixing(Self.nameLimit), id: "new-workflow-name",
        focus: true),
      ObservedContent {
        taken()
          ? context.formDetail(
            "You already have a workflow with this name.", color: Theme.warning.resolve(in: context)
          ).named("new-workflow-name-taken") : nil
      },
      context.text("What should it do?", style: .headline),
      context.textField(
        "Run the test suite a few times, file an issue for each flaky test, and fix the clear ones",
        text: draft.description.prefixing(Self.descriptionLimit), id: "new-workflow-description",
        lines: 5...10),
      ObservedContent {
        error.value.map {
          contentCaption(
            $0, symbol: "exclamationmark.triangle.fill", in: context,
            color: Theme.failure.resolve(in: context)
          ).named("new-workflow-error")
        }
      },
    ])
    panel.validate { .init(enabled: canCreate(), busy: saving.value) }
    return panel.named("new-workflow-sheet")
  }
}

struct RunWorkflowSheet {
  let source: WorkflowRunSource
  let close: @MainActor () -> Void
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    RunWorkflowContent(self, in: context)
  }
}

private final class RunWorkflowContent: NativeSlot {
  private let source: WorkflowRunSource
  private let close: @MainActor () -> Void
  private let context: NativeViewContext
  private let search = NativeValue.local("")
  private let text = NativeValue.local("")
  private let reviewPlanFirst = NativeValue.local(true)
  private let observation = NativeObservation()
  private let results = NativeSlot(frame: .zero)
  private var picking = false
  private var picked: WorkflowRowState?

  init(_ sheet: RunWorkflowSheet, in context: NativeViewContext) {
    (source, close, self.context) = (sheet.source, sheet.close, context)
    super.init(frame: .zero)
    identify("run-workflow-sheet")
    text.value = source.draft()
    attachmentDidChange = { [weak self] attached in
      guard attached else { return }
      self?.attachmentDidChange = nil
      self?.source.refresh()
    }
    observation.observe { [weak self] in self?.refreshChoices() }
  }

  private func refreshChoices() {
    let choices = source.choices(search.value)
    let showsPicker = choices.hasAny || choices.hasMore || !search.value.isEmpty
    if showsPicker {
      if !picking {
        let panel = PageSheet(
          "Run a workflow", action: platformValue(mac: "New workflow", ios: "New"),
          identifier: "run-workflow-describe", in: context, cancel: close,
          submit: { [weak self] in self?.choose(nil) })
        panel.fields.set([
          context.textField("Search workflows", text: search, id: "run-workflow-search"), results,
        ])
        content = panel
      }
      results.content = rows(choices)
    } else if picking || content == nil {
      content = details()
    }
    picking = showsPicker
  }

  private func rows(_ choices: RunWorkflowChoices) -> NativeView {
    let items: [NativeView?] =
      choices.rows.isEmpty
      ? [context.text("No matching workflows", color: .secondaryText)]
      : choices.rows.map { row in
        let first = row.description.split(separator: "\n").first.map(String.init) ?? ""
        let about = row.sharedBy.map { "Shared by \($0) · \(first)" } ?? first
        let name = context.text(row.name, lines: 1)
        let desc = context.text(about, style: .caption1, color: .secondaryText, lines: 1)
        let line = NativeStack.row([contentIcon("flowchart")])
        if platformValue(mac: true, ios: false) {
          line.append(name, share: 1)
          line.append(desc, share: 1)
        } else {
          line.append(NativeStack.column(spacing: Theme.Spacing.tiny, [name, desc]), share: 1)
        }
        return context.pressable(
          line, label: "\(row.name), \(about)", id: "run-workflow-pick-\(row.id)"
        ) { [weak self] in self?.choose(row) }
      }
    let more =
      choices.hasMore
      ? source.loadMore.map {
        context.loadMoreButton("Load more workflows", loading: choices.isLoadingMore, action: $0)
      } : nil
    return NativeStack.column(spacing: Theme.Spacing.medium, items + [more])
  }

  private func choose(_ workflow: WorkflowRowState?) {
    observation.cancel()
    picked = workflow
    if workflow != nil {
      text.value = ""
    } else if !search.value.trimmingCharacters(in: .whitespaces).isEmpty {
      text.value = search.value
    }
    (reviewPlanFirst.value, results.content, content) = (workflow == nil, nil, details())
  }

  private func details() -> NativeView {
    let panel = PageSheet(
      picked.map { "Run \($0.name)" } ?? "Run a workflow", action: "Run workflow",
      identifier: "run-workflow-run", in: context, cancel: close,
      submit: { [weak self] in self?.submit() })
    let about = context.text(
      picked?.description
        ?? "The agent turns your description into a plan and works through it step by step. Follow along in the Tasks tab.",
      color: .secondaryText, lines: picked == nil ? 0 : 3)
    about.explain(picked?.description)
    panel.fields.set([
      about.named("run-workflow-about"),
      context.text(picked == nil ? "Description" : "Details", style: .headline),
      context.textField(
        picked == nil ? "Add retries to the uploader, with tests" : "Anything specific to this run",
        text: text, id: "run-workflow-text", lines: 5...10, focus: true),
      ContentToggle(
        "Review the plan before work starts", isOn: reviewPlanFirst,
        identifier: "run-workflow-review", in: context),
      context.formDetail("The agent shows you its plan and waits for your approval."),
      ObservedContent { [source, context] in
        source.blockedReason().map { context.formDetail($0) }
      },
    ])
    panel.validate { [weak self] in
      guard let self else { return .init(enabled: false) }
      let blocked = source.blockedReason()
      return .init(
        enabled: (picked != nil || !text.value.trimmed.isEmpty) && blocked == nil, reason: blocked)
    }
    return panel
  }

  private func submit() {
    let trimmed = text.value.trimmed
    guard source.blockedReason() == nil, picked != nil || !trimmed.isEmpty else { return }
    source.run(
      RunWorkflowRequest(
        description: trimmed, reviewPlanFirst: reviewPlanFirst.value, savedWorkflowID: picked?.id))
    close()
  }
}

struct SaveWorkflowSheet {
  let source: WorkflowSaveSource
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let name = NativeValue.local(String(source.initialName.prefix(NewWorkflowSheet.nameLimit)))
    let panel = PageSheet(
      "Save as workflow", action: "Save workflow", identifier: "save-workflow-save",
      in: context, cancel: close
    ) {
      guard !name.value.trimmed.isEmpty, source.blockedReason() == nil else { return }
      source.save(name.value.trimmed)
      close()
    }
    panel.fields.set([
      context.text(
        "The agent saves this plan as a workflow you can run again from Run a workflow. It leaves out the details that change from run to run.",
        color: .secondaryText),
      context.textField(
        "Triage flaky tests", text: name.prefixing(NewWorkflowSheet.nameLimit),
        id: "save-workflow-name", focus: true),
      ObservedContent { source.blockedReason().map { context.formDetail($0) } },
    ])
    panel.validate {
      let blocked = source.blockedReason()
      return .init(enabled: !name.value.trimmed.isEmpty && blocked == nil, reason: blocked)
    }
    return panel.named("save-workflow-sheet")
  }
}
