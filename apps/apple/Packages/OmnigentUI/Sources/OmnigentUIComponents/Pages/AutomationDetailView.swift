import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The automation, launch configuration, and run history.
public struct AutomationDetailView {
  fileprivate let state: AutomationDetailState
  fileprivate let actions: AutomationDetailActions

  /// Pairs an automation snapshot with its available actions.
  public init(state: AutomationDetailState, actions: AutomationDetailActions) {
    (self.state, self.actions) = (state, actions)
  }

  /// Builds the automation detail page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationDetails()
    update(page, in: context)
    return page
  }

  /// Refreshes the displayed automation and its command palette actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? AutomationDetails else { return }
    page.show(self, in: context)
    context.pagePaletteActions(on: page) { [weak page] in
      page.flatMap { $0.input?.paletteActions(in: $0.context) } ?? []
    }
  }

  fileprivate func paletteActions(in context: NativeViewContext) -> [PagePaletteAction] {
    var toggle: (@MainActor () -> Void)?
    if let set = actions.setPaused { toggle = { set(!state.isPaused) } }
    var delete: (@MainActor () -> Void)?
    if actions.delete != nil { delete = { confirmDelete(in: context) } }
    return AutomationPaletteActions(
      id: state.id, name: state.name, paused: state.isPaused, trigger: state.isTrigger,
      editable: !state.isReadOnly && !state.isBusy, shareable: state.canShare,
      shareReason: state.shareDisabledReason, edit: actions.edit, runNow: actions.runNow,
      togglePaused: toggle, share: actions.share, delete: delete
    ).commands
  }

  private func confirmDelete(in context: NativeViewContext) {
    guard let delete = actions.delete, !state.isReadOnly, !state.isBusy else { return }
    AutomationStyle.confirmDelete(name: state.name, in: context, action: delete)
  }

  fileprivate func heading(in context: NativeViewContext) -> NativeView {
    let name = NativeStack.column(
      spacing: Theme.Spacing.extraSmall,
      [
        context.pageHeading(state.name).named("automation-detail-title"),
        state.sharedBy.map {
          context.formDetail("Shared by \($0)").named("automation-detail-owner")
        },
      ])
    let controls = buttons(in: context)
    let toggle: NativeView? = actions.setPaused.map { setPaused in
      let control = NativeToggle(
        isOn: !state.isPaused, label: state.isPaused ? "Resume automation" : "Pause automation",
        id: "automation-detail-active", onChange: { setPaused(!$0) })
      control.isEnabled = context.isEnabled && !state.isReadOnly && !state.isBusy
      if state.isReadOnly {
        control.setToolTip(state.isPaused ? OwnerOnlyReason.resume : OwnerOnlyReason.pause)
      }
      control.setSmallControlSize()
      return control
    }
    let status = NativeStack.row([
      toggle,
      inspectorBadge(
        state.isPaused ? "Paused" : "Active", tint: state.isPaused ? .secondary : .success,
        in: context
      ).named("automation-detail-state"),
    ])
    status.append(
      context.text(state.scheduleText, style: .callout, color: .secondaryText)
        .named("automation-detail-schedule"), share: 1)
    let compact = context.layoutWidth == .compact
    return NativeStack.column(
      spacing: Theme.Spacing.medium,
      [
        actions.back.map {
          context.backRow("Automations", id: "automation-detail-back", action: $0)
        },
        compact ? name : ContentPair(name, controls, minimumLeading: 170),
        compact ? controls : nil, status,
      ])
  }

  private func buttons(in context: NativeViewContext) -> NativeView {
    let enabled = !state.isBusy && !state.isReadOnly
    let shareReason = state.isReadOnly ? OwnerOnlyReason.share : state.shareDisabledReason
    let showShare =
      state.isReadOnly
      || state.canShare && (state.shareDisabledReason != nil || actions.share != nil)
    return NativeStack.row([
      showShare
        ? context.button(
          "Share automation", symbol: "square.and.arrow.up", iconOnly: true, style: .secondary,
          help: shareReason ?? "Share automation", id: "automation-detail-share",
          enabled: shareReason == nil && actions.share != nil
        ) { actions.share?() } : nil,
      actions.edit.map {
        context.button(
          "Edit automation", symbol: "pencil", iconOnly: true, style: .secondary,
          help: state.isReadOnly ? OwnerOnlyReason.edit : nil, id: "automation-detail-edit",
          enabled: enabled, action: $0)
      },
      actions.delete != nil
        ? context.button(
          "Delete automation", symbol: "trash", iconOnly: true, style: .secondary,
          help: state.isReadOnly ? OwnerOnlyReason.delete : nil, id: "automation-detail-delete",
          enabled: enabled
        ) { confirmDelete(in: context) } : nil,
      actions.runNow != nil && !state.isTrigger && state.isBusy ? NativeSpinner(size: .small) : nil,
      !state.isTrigger
        ? actions.runNow.map {
          context.button(
            state.isBusy ? "In progress" : "Run now", symbol: state.isBusy ? nil : "play.fill",
            style: .primary, help: state.isReadOnly ? OwnerOnlyReason.runNow : nil,
            id: "automation-detail-run-now", enabled: enabled, action: $0)
        } : nil,
    ])
  }

  fileprivate func origin(_ title: String, in context: NativeViewContext) -> NativeView {
    if let id = state.startsFromSessionID, let open = actions.openSession {
      return NativeStack.column([
        context.formHeading("Starts from"),
        NativeStack.row([
          context.button(title, id: "automation-detail-starts-from") { open(id) }
        ]),
        context.formDetail("Each run starts with a copy of this session’s history."),
      ])
    }
    return NativeStack.column([
      context.formHeading("Starts from"),
      context.formDetail(title).named("automation-detail-starts-from"),
    ])
  }

  fileprivate func configuration(in context: NativeViewContext) -> NativeView {
    let grid = context.pageGrid(state.configuration, columns: 2, spacing: Theme.Spacing.large) {
      field in
      let item = NativeStack.column(
        spacing: Theme.Spacing.tiny,
        [context.formDetail(field.label), reviewText(field.value, font: context.font(.body))])
      item.describeContent("\(field.label), \(field.value)")
      return item.named("automation-detail-config-\(field.label)")
    }
    if let note = state.configurationNote { grid.append(context.formDetail(note)) }
    return grid
  }
}

private final class AutomationDetails: ScrollPage {
  private(set) var input: AutomationDetailView?
  private let expanded = NativeValue.local(false)
  private let rows = RequestCardList<AutomationRunContent>(frame: .zero)
  private let divider = contentDivider()
  private let history = NativeStack.column()

  init() {
    super.init(spacing: Theme.Spacing.extraLarge)
    rows.identify("automation-detail-runs")
  }

  func show(_ input: AutomationDetailView, in context: NativeViewContext) {
    if self.input?.state.id != input.state.id { expanded.value = false }
    self.input = input
    show(in: context)
  }

  override func renderContent() {
    guard let input else { return }
    let state = input.state
    let text = state.prompt.isEmpty && state.startsFrom != nil ? "None" : state.prompt
    showRuns(input)
    page.fields.set([
      input.heading(in: context),
      state.actionError.map { context.dismissibleError($0, dismiss: input.actions.dismissError) },
      state.startsFrom.map { input.origin($0, in: context) },
      NativeStack.column([
        context.formHeading(state.promptTitle),
        reviewText(text, font: context.font(.body)).named("automation-detail-prompt"),
      ]),
      contentDisclosure(
        "Configuration", identifier: "automation-detail-configuration", expanded: expanded,
        in: context
      ) { [context] in input.configuration(in: context) },
      divider, history,
    ])
  }

  private func showRuns(_ input: AutomationDetailView) {
    let state = input.state
    let body: NativeView
    if state.isLoadingRuns {
      body = context.loadingRow("Loading runs…", verticalPadding: Theme.Spacing.extraLarge)
    } else if let error = state.runsError {
      body = context.errorBanner(
        "Couldn’t load run history.", detail: error, actionTitle: "Retry",
        id: "automation-detail-runs-error", action: input.actions.retry)
    } else if state.runs.isEmpty {
      body = context.formDetail("No runs yet.").named("automation-detail-runs-empty")
    } else {
      rows.show(
        state.runs, make: { AutomationRunContent(frame: .zero) },
        update: { view, run in
          view.show(
            run: run, open: bindAction(run.sessionID, to: input.actions.openSession),
            openPullRequest: input.actions.openPullRequest, taskActions: input.actions.runTasks,
            in: context)
        })
      body = rows
    }
    history.set([
      context.formHeading("Runs"),
      state.showsSessionCostNote
        ? context.formDetail(
          "Session cost is each session’s current recorded total. Runs sharing a session show the same total. Separate sub-agent sessions are excluded."
        ) : nil,
      body,
    ])
  }
}

final class AutomationRunContent: NativeSlot {
  private let body = NativeStack()
  private let strip = NativeSlot()
  private let highlight = NativeSlot()
  private let hover = NativeSlot()
  private var hoverTracker: NativeHoverTracker?
  private var highlighted = false
  private var opensSession = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    let background = NativeLayoutView(frame: .zero)
    background.addSubview(highlight)
    background.addSubview(hover)
    (body.backdrop, content, hover.isHidden) = (background, body, true)
    hoverTracker = onHover { [weak self] inside in
      guard let self else { return }
      hover.isHidden = !inside || !opensSession
    }
  }

  func show(
    run: AutomationRunRow, open: (@MainActor () -> Void)?,
    openPullRequest: (@MainActor (URL) -> Void)?, taskActions: WorkflowDetailActions,
    in context: NativeViewContext
  ) {
    opensSession = open != nil
    let tasks = run.tasks.flatMap { $0.steps.isEmpty ? nil : $0 }
    let detailInsets = ContentInsets(
      leading: 40, bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium)
    let errorView =
      run.failureReason != nil
      ? run.errorDetail.map { detail -> NativeView in
        let text = reviewText(detail, font: context.font(.callout), color: .secondaryText)
        text.identify("automation-run-detail-\(run.id)")
        return NativeStack(insets: detailInsets, views: [text])
      } : nil
    let stripView: NativeView?
    if let tasks {
      let config = WorkflowRunStrip(run: tasks, actions: taskActions)
      strip.mountOrUpdate(
        make: { config.makeView(in: context) }, update: { config.update($0, in: context) })
      stripView = NativeStack(insets: detailInsets, views: [strip])
    } else {
      strip.content = nil
      stripView = nil
    }
    body.set([
      header(
        run: run, open: open, openPullRequest: openPullRequest, tasks: tasks,
        taskActions: taskActions, in: context),
      errorView, stripView,
    ])
    hover.content = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.medium)
    highlight.content = ThemeBackdrop(
      .card(tint: .warning.opacity(0.18)), in: context, radius: Theme.Radius.medium)
    let fade = highlighted && !run.isHighlighted && !context.accessibilityReduceMotion
    highlighted = run.isHighlighted
    if fade { highlight.fadeOut(duration: 1.2) } else { highlight.setOpacity(highlighted ? 1 : 0) }
  }

  private func header(
    run: AutomationRunRow, open: (@MainActor () -> Void)?,
    openPullRequest: (@MainActor (URL) -> Void)?, tasks: WorkflowRunRowState?,
    taskActions: WorkflowDetailActions, in context: NativeViewContext
  ) -> NativeView {
    let compact = context.layoutWidth == .compact
    let bar = NativeStack(
      compact ? .vertical : .horizontal, spacing: compact ? 0 : Theme.Spacing.small,
      alignment: compact ? .fill : .start)
    let row = NativeStack.iconRow(
      SizedContent(indicator(run.indicator, in: context), width: 20, height: 20),
      summary(run, in: context), insets: .init(Theme.Spacing.small),
      alignment: run.failureReason == nil ? .center : .start)
    let primary: NativeView =
      open.map {
        context.pressable(row, label: run.timestamp, id: "automation-run-\(run.id)", action: $0)
      } ?? row.named("automation-run-\(run.id)")
    bar.append(primary, share: compact ? 0 : 1)
    let prMenu = run.pullRequestSummary.flatMap { prSummary -> NativeView? in
      guard !run.pullRequests.isEmpty else { return nil }
      let menu = contentMenu(prSummary, symbol: "arrow.triangle.pull", iconOnly: false, in: context)
      {
        run.pullRequests.map { item in
          let title =
            "\(item.number) \(item.title) — \(item.status) · \(item.repository) · \(item.origin)"
          return .item(title) { openPullRequest?(item.url) }
        }
      }
      menu.describeContent("\(prSummary). Show pull requests")
      return menu.named("automation-run-prs-\(run.id)")
    }
    if prMenu != nil || tasks != nil {
      bar.append(
        NativeStack.row(
          insets: .init(
            top: compact ? 0 : Theme.Spacing.small, leading: compact ? 40 : 0,
            trailing: Theme.Spacing.small),
          [
            prMenu,
            tasks.map { workflowRunControls(run: $0, actions: taskActions, in: context) },
          ]))
    }
    return bar
  }

  private func summary(_ run: AutomationRunRow, in context: NativeViewContext) -> NativeView {
    let values: [NativeView] = [
      context.text(run.timestamp, style: .callout),
      run.duration.map { context.text($0, style: .callout, color: .secondaryText) },
      run.sessionCost.map {
        context.text($0, style: .callout, color: .secondaryText)
          .named("automation-run-cost-\(run.id)")
      },
      !run.needsApproval
        ? run.statusLabel.map { context.text($0, style: .callout, color: .secondaryText) } : nil,
    ].compactMap(\.self)
    let warning = Theme.warning.resolve(in: context)
    let statusView = run.statusText.map { status -> NativeView in
      let label = context.text(
        "\(status.label): \(status.text)", style: .callout,
        color: status.isFailure ? warning : .secondaryText, lines: 1)
      label.explain(status.text)
      return label.named("automation-run-status-text-\(run.id)")
    }
    return NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [
        FlowLayout(spacing: Theme.Spacing.small, views: values),
        run.needsApproval
          ? context.text("Session needs approval · Open to review", style: .callout, color: warning)
            .named("automation-run-approval-\(run.id)") : nil,
        statusView,
        run.failureReason.map { reason in
          let prefix = run.failureStage.map { "\($0) · " } ?? ""
          return context.text(prefix + reason, style: .callout, color: .secondaryText)
        },
      ])
  }

  private func indicator(
    _ kind: AutomationRunRow.Indicator, in context: NativeViewContext
  ) -> NativeView {
    let pair: (NativeView, String) =
      switch kind {
      case .failed: (contentIcon("exclamationmark.triangle.fill", color: .systemRed), "Failed")
      case .skipped: (contentIcon("calendar.badge.minus"), "Skipped")
      case .inFlight: (NativeSpinner(size: .mini), "In progress")
      case .sessionRunning: (NativeSpinner(size: .mini), "Session still running")
      case .unread:
        (contentIcon("circle.fill", size: 8, color: Theme.unread.resolve(in: context)), "Unread")
      case .completed, .queued:
        (
          contentIcon(
            "circle.fill", size: 8, color: NativeColor.secondaryText.withAlphaComponent(0.4)),
          kind == .completed ? "Completed" : "Queued"
        )
      }
    pair.0.explain(pair.1)
    pair.0.describeContent(pair.1)
    return pair.0
  }
}

/// Read-access share state for an automation or saved workflow.
nonisolated public struct AutomationShareState: Hashable, Sendable {
  /// What is shared.
  public enum Subject: Hashable, Sendable {
    /// An automation whose run sessions are shared.
    case automation
    /// A saved workflow shared for viewing, running, and copying.
    case workflow
  }

  /// One grantee.
  public struct Person: Hashable, Sendable, Identifiable {
    /// Grantee identifier or email sent to the server.
    public var id: String
    /// Display name.
    public var name: String
    /// Creates a person.
    public init(id: String, name: String) { (self.id, self.name) = (id, name) }
  }

  /// Recipients with read access.
  public var people: [Person]
  /// Whether the automation continues one session whose shares are replaced on each run.
  public var continuesSession: Bool
  /// Whether the recipient list is loading.
  public var isLoading: Bool
  /// Whether a share update is in flight.
  public var isSaving: Bool
  /// Last load or mutation error message.
  public var errorMessage: String?
  /// Whether an automation or workflow is being shared.
  public var subject: Subject

  /// Creates the share state.
  public init(
    people: [Person] = [], continuesSession: Bool = false, isLoading: Bool = false,
    isSaving: Bool = false, errorMessage: String? = nil, subject: Subject = .automation
  ) {
    (self.subject, self.people, self.continuesSession) = (subject, people, continuesSession)
    (self.isLoading, self.isSaving, self.errorMessage) = (isLoading, isSaving, errorMessage)
  }
}

/// Sheet managing read-access sharing for an automation or workflow.
public struct AutomationShareSheet {
  fileprivate let state: AutomationShareState
  fileprivate let add: @MainActor (String) -> Void
  fileprivate let remove: @MainActor (String) -> Void
  fileprivate let done: @MainActor () -> Void

  /// Creates the share sheet for an automation or workflow.
  public init(
    state: AutomationShareState, add: @escaping @MainActor (String) -> Void,
    remove: @escaping @MainActor (String) -> Void, done: @escaping @MainActor () -> Void
  ) {
    (self.state, self.add, self.remove, self.done) = (state, add, remove, done)
  }

  /// Creates the read-access controls for an automation or workflow.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationShareContent(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Refreshes the list of recipients and available sharing actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? AutomationShareContent)?.show(self, in: context)
  }

  fileprivate var explanation: String {
    switch state.subject {
    case .automation: "Each run\u{2019}s session is shared with the people below, with Read access."
    case .workflow:
      "The people below can view this workflow, run it and make a copy. Their runs stay private."
    }
  }
}

private final class AutomationShareContent: NativeSlot {
  private let sheet = InspectorFormSheet(frame: .zero)
  private let person = NativeValue.local("")
  private var input: AutomationShareSheet?
  private var editor: ContentField?
  private var add: ContentAction?
  private let validation = NativeObservation()
  private let people = NativeSlot()
  private let error = NativeSlot()
  private let descriptionBox = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = sheet
    identify("automation-share-sheet")
  }

  func show(_ model: AutomationShareSheet, in context: NativeViewContext) {
    input = model
    if editor == nil { prepare(in: context) }
    let state = model.state
    sheet.title(
      state.subject == .workflow ? "Share this workflow" : "Share this automation", in: context)
    descriptionBox.content = NativeStack.column([
      context.text(model.explanation, color: .secondaryText),
      state.continuesSession
        ? context.formDetail(
          "Sharing it replaces the shares on the session it continues with this list, including people added there by hand, even at Edit or Manage. The owner and General access are kept."
        ) : nil,
    ])
    people.content = list(model, in: context)
    error.display(
      state.errorMessage.map { reviewText($0, font: context.font(.body), color: .systemRed) })
    let bar = InspectorFormSheet.strip()
    bar.appendSpace()
    bar.append(
      InspectorFormSheet.action(
        "Done", id: "automation-share-done", primary: true, in: context, perform: model.done))
    sheet.actions.content = bar
    editor?.setEditable(context.isEnabled && !state.isSaving)
    validation.bind(
      { [person] in person.value.trimmed },
      update: { [weak self] text in
        self?.add?.isEnabled = context.isEnabled && !state.isSaving && !text.isEmpty
      })
    invalidateMeasurement()
  }

  private func prepare(in context: NativeViewContext) {
    let field = context.textField(
      "alice@example.com", text: person, id: "automation-share-add-person", label: "Add people",
      verbatim: true)
    field.setEmailInput()
    field.onSubmit = { [weak self] in self?.submit() }
    let button = context.button("Add", style: .secondary, id: "automation-share-add") {
      [weak self] in self?.submit()
    }
    sheet.fields.set([
      descriptionBox,
      context.cardSection("People", [people, NativeStack.spread(field, [button])]),
      error,
    ])
    (editor, add) = (field, button)
  }

  private func list(_ model: AutomationShareSheet, in context: NativeViewContext) -> NativeView {
    let status: NativeView? =
      model.state.isLoading
      ? context.loadingRow("Loading…", verticalPadding: 0)
      : (model.state.people.isEmpty ? context.formDetail("No grants yet.") : nil)
    let rows: [NativeView?] = model.state.people.map { person in
      NativeStack.iconRow(
        AuthorAvatar(name: person.name).makeView(in: context),
        NativeStack.column(
          spacing: Theme.Spacing.tiny,
          [
            context.text(person.name),
            person.name != person.id ? context.formDetail(person.id) : nil,
          ]),
        trailing: [
          context.formDetail("Read"),
          context.button(
            "Remove access", symbol: "xmark.circle", iconOnly: true,
            id: "automation-share-remove-\(person.id)"
          ) { model.remove(person.id) },
        ],
        spacing: Theme.Spacing.small, alignment: .center)
    }
    return NativeStack.column([status] + rows)
  }

  private func submit() {
    guard let input, !input.state.isSaving, !person.value.trimmed.isEmpty else { return }
    input.add(person.value)
    person.value = ""
  }
}
